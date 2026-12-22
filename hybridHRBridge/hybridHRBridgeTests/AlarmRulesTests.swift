import Testing
import Foundation
import FossilKit
@testable import hybridHRBridge

/// The watch's alarm rules (AppModel.normalize): 5 enabled slots, one-shot ring dates.
struct AlarmRulesTests {
    private let now = Date(timeIntervalSince1970: 1_797_000_000)
    private func five() -> [WatchAlarm] { (0..<5).map { WatchAlarm(hour: 6 + $0, minute: 0, repeatWeekdays: [2]) } }

    @Test func sixthNewAlarmIsTurnedOff() throws {
        let previous = five()
        let added = WatchAlarm(hour: 12, minute: 0, repeatWeekdays: [3])
        let (out, trimmed) = AppModel.normalize(previous + [added], previous: previous, now: now)
        #expect(trimmed)
        #expect(out.filter(\.enabled).count == 5)
        #expect(out.last?.enabled == false)          // the new one, not an existing alarm
        #expect(out.prefix(5).allSatisfy { $0.enabled })
    }

    @Test func enablingAnOldAlarmKeepsTheOthers() throws {
        var previous = five()
        previous.insert(WatchAlarm(hour: 5, minute: 0, repeatWeekdays: [2], enabled: false), at: 0)
        var edited = previous
        edited[0].enabled = true
        let (out, trimmed) = AppModel.normalize(edited, previous: previous, now: now)
        #expect(trimmed)
        #expect(out[0].enabled == false)
        #expect(out.dropFirst().allSatisfy { $0.enabled })
    }

    @Test func withinLimitNothingChanges() throws {
        let list = five()
        let (out, trimmed) = AppModel.normalize(list, previous: [], now: now)
        #expect(!trimmed)
        #expect(out == list)
    }

    @Test func oneShotGetsNextRingDate() throws {
        let a = WatchAlarm(hour: 7, minute: 30)
        let (out, _) = AppModel.normalize([a], previous: [], now: now)
        let date = try #require(out[0].oneShotDate)
        #expect(date > now && date.timeIntervalSince(now) <= 86_400)
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        #expect(c.hour == 7 && c.minute == 30)
    }

    @Test func oneShotDateClearedWhenRepeatingOrOff() throws {
        var a = WatchAlarm(hour: 7, minute: 30)
        a.oneShotDate = now
        var repeating = a; repeating.repeatWeekdays = [2]
        var off = a; off.enabled = false
        let (out, _) = AppModel.normalize([repeating, off], previous: [a, a], now: now)
        #expect(out.allSatisfy { $0.oneShotDate == nil })
    }

    @Test func editedTimeRestampsOneShot() throws {
        var a = WatchAlarm(hour: 7, minute: 30)
        a.oneShotDate = now.addingTimeInterval(3_600)
        var moved = a; moved.hour = 9
        let (out, _) = AppModel.normalize([moved], previous: [a], now: now)
        let c = Calendar.current.dateComponents([.hour], from: try #require(out[0].oneShotDate))
        #expect(c.hour == 9)
    }
}

/// Settings written by older builds must keep loading as new fields are added.
struct SettingsMigrationTests {
    @Test func olderSettingsKeepPairedWatchAndValues() throws {
        let old = #"{"knownWatch":{"id":"00000000-0000-0000-0000-00000000D3E0","name":"My HR","isDemo":false},"stepGoal":7000,"watch":{"quickReplies":["On my way"]}}"#
        let s = try #require(AppSettings.decode(Data(old.utf8)))
        #expect(s.knownWatch?.name == "My HR")
        #expect(s.stepGoal == 7000)
        #expect(s.watch.quickReplies == ["On my way"])
        #expect(s.watch.buttons == ButtonLayout())      // nested default filled in
        #expect(s.pendingWatchSettings.isEmpty)
        #expect(s.autoReconnect)
    }

    @Test func configurationItemsFollowSettings() throws {
        var s = AppSettings()
        s.vibrationStrength = 60 // not a value the watch accepts
        let items = AppModel.configurationItems(s)
        #expect(items.contains(.vibrationStrength(75)))
        #expect(items.contains(.dailyStepGoal(Int32(s.stepGoal))))
    }
}

/// Editing a watch setting queues the right group for the watch (sent when connected).
@MainActor struct WatchSettingsQueueTests {
    @Test func editsQueueTheirGroup() throws {
        let model = AppModel.shared
        let original = model.settings
        defer {
            model.settings = original
            model.settings.pendingWatchSettings = original.pendingWatchSettings
        }
        model.settings.pendingWatchSettings = []
        model.settings.stepGoal += 500
        #expect(model.settings.pendingWatchSettings == [.configuration])
        model.settings.watch.buttons.topShort = "timerApp"
        #expect(model.settings.pendingWatchSettings == [.configuration, .preferences])
        model.settings.pendingWatchSettings = []
        model.settings.weatherEnabled.toggle() // phone-side only
        #expect(model.settings.pendingWatchSettings.isEmpty)
    }

    @Test func connectingSendsTheAppsVibration() async throws {
        let model = AppModel.shared
        let original = model.settings
        await model.disconnect()
        model.settings.vibrationStrength = 100 // the simulated watch starts at 75
        model.settings.pendingWatchSettings = []
        await model.connect(KnownWatch(id: UUID(), name: "Demo", isDemo: true))
        let onWatch = try await model.watch?.readConfiguration().vibrationStrength
        await model.disconnect()
        model.settings = original
        model.settings.pendingWatchSettings = original.pendingWatchSettings
        #expect(onWatch == 100)
    }

    @Test func appNamesReadNaturally() throws {
        #expect(WatchAppName.display("ringPhoneApp") == "Find Phone")
        #expect(WatchAppName.display("DefaultWatchface") == "Default Watchface")
        #expect(WatchAppName.display("myCoolApp") == "My Cool")
        #expect(WatchAppName.display("hello_world") == "Hello world")
    }
}
