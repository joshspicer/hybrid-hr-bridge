import Foundation
import BackgroundTasks
import UIKit
import FossilKit

/// Background work:
/// * **App refresh** (`<bundle>.refresh`): iOS wakes the app every so often; if the watch is in
///   range we sync time, queued alarms, weather, calendar and activity (→ Apple Health).
/// * **Continued processing** (`<bundle>.install.<n>`, iOS 26): an install started in the app keeps
///   running with a system progress UI if you leave the app.
/// Bluetooth itself already wakes the app for watch events (bluetooth-central + state restoration).
enum BackgroundWork {
    static let refreshID = (Bundle.main.bundleIdentifier ?? "com.joshspicer.hybridHRBridge") + ".refresh"
    static let installPrefix = (Bundle.main.bundleIdentifier ?? "com.joshspicer.hybridHRBridge") + ".install."

    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        // Airport weather may ask for 15 minutes; iOS still decides when it actually runs.
        let aviation = AppModel.shared.settings.aviation
        let minutes = aviation.enabled ? min(30, aviation.refreshMinutes) : 30
        request.earliestBeginDate = Date().addingTimeInterval(Double(minutes * 60))
        do {
            try BGTaskScheduler.shared.submit(request)
            log.debug("Background", "refresh scheduled (not before \(request.earliestBeginDate!.formatted(date: .omitted, time: .shortened)))")
        } catch {
            // Expected in the Simulator (BGTaskSchedulerErrorDomain 1 = unavailable).
            log.debug("Background", "couldn't schedule refresh: \(error.localizedDescription)")
        }
    }

    /// Runs from `.backgroundTask(.appRefresh(…))`. Returns when done or when iOS cancels the task.
    static func refresh() async {
        let model = AppModel.shared
        scheduleRefresh() // keep the chain going
        let started = Date()
        log.info("Background", "app refresh started (link: \(model.link))")
        guard model.settings.knownWatch?.isDemo == false else { return }
        model.expireOneShotAlarms()
        guard await model.ensureConnected(timeout: 20) else {
            log.info("Background", "watch not in range — nothing to do")
            return
        }
        if model.authenticated {
            await model.syncTime(quiet: true) // also catches time-zone and DST changes while connected
            if model.settings.alarmsPendingSync { await model.syncAlarms(quiet: true) }
            if model.settings.weatherEnabled { await model.sendWeather(quiet: true) }
            if model.settings.calendarEnabled { await model.services.calendar.push(quiet: true) }
            await model.fetchActivity(quiet: true)
            FocusStatus.refresh(model)
            if model.faceInstalled { await model.refreshAviationWeather() }
            await model.updateWatchFace()
        }
        log.info("Background", String(format: "app refresh finished in %.1fs%@", Date().timeIntervalSince(started),
                                      Task.isCancelled ? " (iOS ended it early)" : ""))
    }

    // MARK: Continued processing (iOS 26)

    /// Wraps a long-running foreground operation so it can finish in the background, showing
    /// system progress. `progress` receives a callback to report fraction complete (0…1).
    static func continued<T>(_ title: String, subtitle: String,
                             _ body: (_ progress: @escaping (Double) -> Void) async throws -> T) async throws -> T {
        guard #available(iOS 26.0, *) else { return try await body { _ in } }
        let id = installPrefix + UUID().uuidString.prefix(8)
        let box = ContinuedTaskBox()
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
            task.progress.totalUnitCount = 100
            task.expirationHandler = { log.warning("Background", "\(title): iOS stopped background time") }
            box.attach(task)
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
        request.strategy = .fail // only run now, never queued for later
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            log.debug("Background", "continued processing unavailable: \(error.localizedDescription)")
        }
        do {
            let result = try await body { box.update($0) }
            box.finish(success: true)
            return result
        } catch {
            box.finish(success: false)
            throw error
        }
    }
}

/// Holds the continued-processing task, which iOS may hand over slightly after work started.
@available(iOS 26.0, *)
private final class ContinuedTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: BGContinuedProcessingTask?
    private var fraction = 0.0
    private var done: Bool?

    func attach(_ t: BGContinuedProcessingTask) {
        lock.lock(); task = t; let f = fraction; let d = done; lock.unlock()
        t.progress.completedUnitCount = Int64(f * 100)
        if let d { t.setTaskCompleted(success: d) }
    }

    func update(_ f: Double) {
        lock.lock(); fraction = f; let t = task; lock.unlock()
        t?.progress.completedUnitCount = Int64(min(1, max(0, f)) * 100)
    }

    func finish(success: Bool) {
        lock.lock(); done = success; let t = task; lock.unlock()
        t?.setTaskCompleted(success: success)
    }
}
