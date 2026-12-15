import Foundation
import AVFoundation
import MediaPlayer
import CallKit
import EventKit
import UserNotifications
import UIKit
import FossilKit

/// Phone-side integrations that feed the watch.
@MainActor
final class PhoneServices {
    weak var model: AppModel? {
        didSet {
            let linked: [any ModelLinked] = [music, findPhone, calls, calendar, devServer]
            linked.forEach { $0.model = model }
        }
    }
    let weather = WeatherService()
    let music = MusicBridge()
    let findPhone = FindPhone()
    let calls = CallAlerts()
    let calendar = CalendarSync()
    let devServer = DevServer()
    let health = HealthSync()

    func applySettings() {
        guard let s = model?.settings else { return }
        weather.useFahrenheit = s.weatherUseFahrenheit
        music.setEnabled(s.musicBridgeEnabled)
        calls.setEnabled(s.callAlertsEnabled)
        if s.devServerEnabled { devServer.start(port: s.devServerPort, token: s.devServerToken) } else { devServer.stop() }
    }
}

protocol ModelLinked: AnyObject {
    var model: AppModel? { get set }
}

// MARK: - Music

/// Bridges the watch's music app to the Apple Music app (MPMusicPlayerController.systemMusicPlayer —
/// the only player iOS lets third-party apps control). Other players can't be controlled from iOS apps.
@MainActor
final class MusicBridge: ModelLinked {
    weak var model: AppModel?
    private let player = MPMusicPlayerController.systemMusicPlayer
    private var observers: [NSObjectProtocol] = []

    func setEnabled(_ on: Bool) {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        guard on else { player.endGeneratingPlaybackNotifications(); return }
        player.beginGeneratingPlaybackNotifications()
        let nc = NotificationCenter.default
        for name in [Notification.Name.MPMusicPlayerControllerNowPlayingItemDidChange, .MPMusicPlayerControllerPlaybackStateDidChange] {
            observers.append(nc.addObserver(forName: name, object: player, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.pushNowPlaying() }
            })
        }
        Task { await pushNowPlaying() }
    }

    func pushNowPlaying() async {
        guard let model, model.settings.musicBridgeEnabled, let w = model.watch, model.isConnected else { return }
        let item = player.nowPlayingItem
        try? await w.setMusicInfo(artist: item?.artist ?? "", album: item?.albumTitle ?? "", title: item?.title ?? "Not playing")
        try? await w.setMusicPlaying(player.playbackState == .playing)
    }

    /// Watch → phone commands (the watch already got its echo from HybridHRWatch).
    func handle(_ command: MusicWatchCommand) {
        model?.remember("music: \(command)")
        guard model?.settings.musicBridgeEnabled == true else { return }
        switch command {
        case .playPause: player.playbackState == .playing ? player.pause() : player.play()
        case .next: player.skipToNextItem()
        case .previous: player.skipToPreviousItem()
        case .volumeUp, .volumeDown: break // iOS offers no public API to change system volume
        }
    }
}

// MARK: - Find my phone

/// Rings the phone when the watch's "ring my phone" app asks (FossilHRWatchAdapter ringMyPhone).
@MainActor
final class FindPhone: ModelLinked {
    weak var model: AppModel?
    private(set) var ringing = false
    private var player: AVAudioPlayer?

    func set(ringing on: Bool) {
        on ? start() : stop()
    }

    func start() {
        guard !ringing else { return }
        ringing = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(data: Self.beep())
        player?.numberOfLoops = -1
        player?.volume = 1
        player?.play()
        let content = UNMutableNotificationContent()
        content.title = "Your watch is looking for this phone"
        content.sound = .defaultCritical
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "findphone", content: content, trigger: nil))
        model?.show("Ringing — your watch is looking for this phone")
    }

    func stop() {
        ringing = false
        player?.stop()
        player = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["findphone"])
    }

    /// 0.4 s two-tone beep + 0.6 s silence as a 16-bit mono WAV.
    static func beep() -> Data {
        let rate = 22_050
        var samples = [Int16]()
        for i in 0..<rate {
            let t = Double(i) / Double(rate)
            let on = t < 0.4
            let f = t < 0.2 ? 1_760.0 : 1_320.0
            samples.append(on ? Int16(sin(2 * .pi * f * t) * 20_000) : 0)
        }
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples.count * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(samples.count * 2))
        samples.forEach { u16(UInt16(bitPattern: $0)) }
        return d
    }
}

// MARK: - Calls

/// Shows incoming calls on the watch using CXCallObserver. iOS doesn't expose the caller,
/// so the watch shows "Incoming call". (The watch may also show calls via ANCS when bonded.)
@MainActor
final class CallAlerts: NSObject, ModelLinked, CXCallObserverDelegate {
    weak var model: AppModel?
    private var observer: CXCallObserver?

    func setEnabled(_ on: Bool) {
        if on, observer == nil {
            let o = CXCallObserver()
            o.setDelegate(self, queue: .main)
            observer = o
        } else if !on {
            observer = nil
        }
    }

    nonisolated func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        let incoming = !call.isOutgoing && !call.hasConnected && !call.hasEnded
        Task { @MainActor in
            guard let w = self.model?.watch, self.model?.isConnected == true else { return }
            if incoming { try? await w.showIncomingCall(from: "Incoming call") } else { try? await w.endCall() }
        }
    }
}

// MARK: - Calendar

/// Sends upcoming events to watchfaces that show a calendar (FossilHRWatchAdapter.onSendCalendar).
@MainActor
final class CalendarSync: ModelLinked {
    weak var model: AppModel?
    private let store = EKEventStore()

    func push(quiet: Bool = false) async {
        guard (try? await store.requestFullAccessToEvents()) == true else {
            if !quiet { model?.show("Calendar access denied", error: true) }
            return
        }
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(48 * 3600), calendars: nil)
        // FossilHRWatchAdapter.onSendCalendar defaults: 5 events, title/desc ≤ 40 chars, reminders as absolute unix seconds.
        let events = store.events(matching: predicate).filter { !$0.isAllDay }.sorted { $0.startDate < $1.startDate }.prefix(5)
        let info = events.enumerated().map { i, e in
            CalendarEventInfo(id: i, title: String((e.title ?? "").prefix(40)), description: String((e.location ?? "").prefix(40)),
                              start: Int(e.startDate.timeIntervalSince1970), end: Int(e.endDate.timeIntervalSince1970),
                              reminders: (e.alarms ?? []).map { a in
                                  Int((a.absoluteDate ?? e.startDate.addingTimeInterval(a.relativeOffset)).timeIntervalSince1970)
                              })
        }
        await model?.perform("Send calendar", quiet: quiet) { try await $0.sendCalendar(Array(info)) }
    }
}
