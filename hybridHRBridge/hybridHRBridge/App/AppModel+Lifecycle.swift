import SwiftUI
import UIKit
import CoreBluetooth
import FossilKit

/// App lifecycle bookkeeping, and logging of the phone conditions that explain odd behaviour in the
/// field: background/foreground, Low Power Mode, thermal throttling, memory pressure, data protection
/// (locked phone → no Keychain), Bluetooth permission.
extension AppModel {
    /// Bluetooth is back on: restart a reconnect loop that is waiting out its backoff (up to a minute) so it
    /// tries now. Not one that is already connecting: restarting that connected twice (hardware, 2026-12-17).
    func bluetoothCameBack() {
        bluetoothProblem = nil
        guard let known = settings.knownWatch, reconnectTask != nil, case .reconnecting = link else { return }
        log.info("App", "Bluetooth is back on: reconnecting now")
        reconnectTask?.cancel()
        reconnectTask = nil
        scheduleReconnect(known)
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            log.info("Lifecycle", "foreground (link: \(link))")
            appActive = true
            updateLiveHeartRate()
            FocusStatus.refresh(self)
            Task { await updateWatchFace() } // e.g. a time-zone change while away
            setAviationPolling(true) // fetches now if due, then every refreshMinutes
            if settings.devServerEnabled { services.devServer.restart() }
            expireOneShotAlarms()
            if let known = settings.knownWatch, settings.autoReconnect, case .failed = link { Task { await connect(known) } }
        case .background:
            log.info("Lifecycle", "background (link: \(link))")
            appActive = false
            updateLiveHeartRate()
            setAviationPolling(false)
            BackgroundWork.scheduleRefresh()
            FlightRecorder.shared.flush() // the process may be suspended or killed from here on
        default:
            break
        }
    }

    /// Live heart rate streams about once a second, so it's on only while the dashboard shows it and the
    /// app is in the foreground; otherwise the watch would wake this app all day. Per-minute heart rate
    /// still arrives with every activity sync.
    func heartRateShown(_ shown: Bool) {
        heartRateOnScreen = shown
        updateLiveHeartRate()
    }

    /// Streams heart rate for 30 s. Subscribed, the watch reads its optical sensor and sends a value every
    /// second — 720 packets in 12 idle minutes with the dashboard open — so it's on demand only.
    func measureHeartRate() {
        liveHeartRateRequested = true
        zeroHeartRates = 0
        updateLiveHeartRate()
        liveHeartRateStop?.cancel()
        liveHeartRateStop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.stopMeasuringHeartRate("30 s up")
        }
    }

    func stopMeasuringHeartRate(_ reason: String) {
        guard liveHeartRateRequested else { return }
        log.info("App", "live heart rate stopped: \(reason)")
        liveHeartRateRequested = false
        liveHeartRateStop?.cancel()
        updateLiveHeartRate()
    }

    /// 0 bpm means the watch isn't on a wrist: stop after a few of those instead of streaming zeros.
    func heartRateReading(_ bpm: Int) {
        heartRate = bpm > 0 ? bpm : nil
        zeroHeartRates = bpm > 0 ? 0 : zeroHeartRates + 1
        if zeroHeartRates >= 8 { stopMeasuringHeartRate("the watch isn't being worn") }
    }

    private func updateLiveHeartRate() {
        let on = appActive && heartRateOnScreen && liveHeartRateRequested
        guard on != liveHeartRateWanted else { return }
        liveHeartRateWanted = on
        log.debug("App", "live heart rate \(on ? "on" : "off") (app \(appActive ? "in front" : "not in front"), card \(heartRateOnScreen ? "shown" : "hidden"))")
        if !on { heartRate = nil }
        Task { await watch?.setLiveHeartRate(on) }
    }

    /// One-time observers; called from init.
    func observeSystemConditions() {
        let nc = NotificationCenter.default
        let info = ProcessInfo.processInfo
        // applicationState is still .background here even for a tap on the icon, so it can't tell launches
        // apart: a "foreground" line follows a normal launch, a "[BLE] restored peripheral" line a Bluetooth wake.
        log.info("Lifecycle", "launch: Low Power Mode \(info.isLowPowerModeEnabled ? "on" : "off"), thermal \(Self.describe(info.thermalState))"
                 + ", Bluetooth permission \(Self.describe(CBManager.authorization))")
        nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            Self.note(.info, "Low Power Mode \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on — iOS may delay background work" : "off")")
        }
        nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            let s = ProcessInfo.processInfo.thermalState
            Self.note(.info, "thermal state \(Self.describe(s))")
        }
        nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            Self.note(.warning, "memory warning")
        }
        nc.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { _ in
            Self.note(.debug, "phone locked — protected data unavailable")
        }
        nc.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { _ in
            Self.note(.debug, "phone unlocked — protected data available")
        }
        nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            Self.note(.info, "terminating")
            FlightRecorder.shared.flush()
        }
    }

    /// Thread-safe logging for notification callbacks.
    nonisolated static func note(_ level: LogRecord.Level, _ message: String) {
        FlightRecorder.shared.record(level, .log, "Lifecycle", message)
    }

    nonisolated static func describe(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious (throttled)"
        case .critical: "critical (throttled)"
        @unknown default: "unknown"
        }
    }

    nonisolated static func describe(_ a: CBManagerAuthorization) -> String {
        switch a {
        case .allowedAlways: "allowed"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "not asked yet"
        @unknown default: "unknown"
        }
    }
}
