import XCTest
@testable import FossilKit
import FossilSimulator

/// Drives the real request/session/HybridHRWatch stack against the simulated watch.
final class EndToEndTests: XCTestCase {
    private func connected(key: Data = SimulatedWatch.demoKey, mtu: Int = 244,
                           prefs: WatchPreferences = WatchPreferences()) async throws -> (HybridHRWatch, SimulatedWatch) {
        let sim = SimulatedWatch(maximumWriteLength: mtu)
        let watch = HybridHRWatch(transport: sim, secretKey: key, preferences: prefs)
        try await watch.connect()
        return (watch, sim)
    }

    func testConnectRunsGadgetbridgeInitialisation() async throws {
        var prefs = WatchPreferences()
        prefs.quickReplies = ["On my way", "Call you later"]
        let (watch, sim) = try await connected(prefs: prefs)

        let phase = await watch.phase
        XCTAssertEqual(phase, .ready(authenticated: true))
        let identity = await watch.identity
        XCTAssertEqual(identity.modelName, "Hybrid HR Collider")
        XCTAssertEqual(identity.firmware.short, "2.22")
        XCTAssertEqual(identity.supportedFileVersions[0x0C], 3)
        let apps = await watch.installedApps
        XCTAssertTrue(apps.contains { $0.name == "weatherApp" })
        let battery = await watch.configuration?.battery?.percentage
        XCTAssertEqual(battery, 87)

        let s = sim.state.snapshot
        XCTAssertTrue(s.authenticated)
        XCTAssertNotNil(s.notificationFilters, "filters must be accepted (correct file version + CRC)")
        XCTAssertNotNil(s.notificationIcons)
        XCTAssertNotNil(s.quickReplies)
        XCTAssertNotNil(s.config[0x0C], "time must be written through an encrypted put")
        XCTAssertEqual(s.config[0x10], Data([0x08, 0, 0, 0]))
        XCTAssertTrue(s.json.contains { $0.contains("master._.config.buttons") })
        XCTAssertFalse(s.log.contains { $0.contains("rejected") }, s.log.joined(separator: "\n"))
    }

    /// iPhone bundle IDs chosen in the app become filters after generic and call, keyed by CRC32.
    func testNotificationAppsBecomeFilters() async throws {
        var prefs = WatchPreferences()
        prefs.notificationApps = ["com.apple.MobileSMS", "com.tinyspeck.chatlyio"]
        let (_, sim) = try await connected(prefs: prefs)
        let filters = try XCTUnwrap(sim.state.snapshot.notificationFilters)
        let expected = NotificationFilter.encode([.generic, .call] + prefs.notificationApps.map {
            NotificationFilter(packageName: $0, iconName: DefaultIcons.genericName)
        })
        XCTAssertTrue(filters.range(of: expected) != nil || filters == expected, "filters on the watch: \(filters.count) bytes")
        var crc = NotificationPayload.packageCRC("com.apple.MobileSMS")
        XCTAssertNotNil(filters.range(of: Data(bytes: &crc, count: 4)), "Messages' CRC should be on the watch")
    }

    func testWrongKeyFallsBackToUnauthenticated() async throws {
        let (watch, sim) = try await connected(key: Data(repeating: 0x42, count: 16))
        let phase = await watch.phase
        XCTAssertEqual(phase, .ready(authenticated: false))
        XCTAssertNil(sim.state.snapshot.config[0x0C])
        XCTAssertNotNil(sim.state.snapshot.notificationFilters) // unencrypted setup still happens
        do {
            _ = try await watch.fetchActivity()
            XCTFail("expected notAuthenticated")
        } catch FossilError.notAuthenticated {}
    }

    func testSmallMTUStillTransfersFiles() async throws {
        if ProcessInfo.processInfo.environment["FOSSIL_TRACE"] != nil {
            FossilLog.handler = { level, cat, msg in print("[\(cat)] \(msg)") }
        }
        let (watch, sim) = try await connected(mtu: 20)
        try await watch.setMusicInfo(artist: "Artist", album: "Album", title: "A fairly long track title")
        XCTAssertEqual(sim.state.snapshot.musicInfo?.title, "A fairly long track title")
        let config = try await watch.readConfiguration()
        XCTAssertEqual(config.stepGoal, 10_000)
    }

    /// The watch's IV step is discovered by trial; whatever the step, and even after a false first guess
    /// (~1/256 per transfer), the CRC-verified fallback must recover the file.
    func testEncryptedGetFindsAnyIVSummand() async throws {
        for summand in [0x1E, 0x24, 0x2F] {
            let sim = SimulatedWatch(maximumWriteLength: 20, ivSummand: summand)
            let watch = HybridHRWatch(transport: sim, secretKey: SimulatedWatch.demoKey)
            try await watch.connect()
            for _ in 0..<20 {
                let config = try await watch.readConfiguration()
                XCTAssertEqual(config.battery?.percentage, 87)
            }
        }
    }

    /// A real watch sometimes reports a CRC mismatch for a big upload: it's sent once more, slower, and
    /// the pace goes back to normal afterwards. Two failures in a row are reported.
    func testDamagedUploadIsRetriedOnce() async throws {
        let (watch, sim) = try await connected()
        let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
        var wapp = try WappProject.pack(directory: fixtures.appendingPathComponent("timerApp"))
        wapp.code[0].name = "retryApp"
        await sim.corruptNextUploads(1)
        try await watch.install(wapp.encoded())
        XCTAssertNotNil(sim.state.snapshot.installedApps["retryApp"])
        let gap = await watch.session.fileDataGap
        XCTAssertEqual(gap, WatchSession.defaultFileDataGap)

        wapp.code[0].name = "brokenApp"
        await sim.corruptNextUploads(2)
        do {
            try await watch.install(wapp.encoded())
            XCTFail("two damaged uploads should fail")
        } catch FossilError.crcMismatch {}
        XCTAssertNil(sim.state.snapshot.installedApps["brokenApp"])
        let after = await watch.session.fileDataGap
        XCTAssertEqual(after, WatchSession.defaultFileDataGap)
    }

    func testInstallActivateAndUninstallApp() async throws {
        let (watch, sim) = try await connected()
        let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
        var wapp = try WappProject.pack(directory: fixtures.appendingPathComponent("timerApp"))
        wapp.code[0].name = "myTimerApp"
        var progressCalls = 0
        try await watch.install(wapp.encoded()) { _, _ in progressCalls += 1 }
        XCTAssertGreaterThan(progressCalls, 0)
        var apps = await watch.installedApps
        XCTAssertTrue(apps.contains { $0.name == "myTimerApp" && $0.version == "2.4" })
        XCTAssertNotNil(sim.state.snapshot.installedApps["myTimerApp"])

        try await watch.activateWatchface("myTimerApp")
        XCTAssertEqual(sim.state.snapshot.activeWatchface, "myTimerApp")

        try await watch.uninstall("myTimerApp")
        apps = await watch.installedApps
        XCTAssertFalse(apps.contains { $0.name == "myTimerApp" })
    }

    func testCorruptWappIsRejectedBeforeUpload() async throws {
        let (watch, _) = try await connected()
        do {
            try await watch.install(Data([0xFE, 0x15, 0x03, 0x00, 1, 2, 3]))
            XCTFail("expected an error")
        } catch {}
    }

    func testActivitySyncParsesAndDeletes() async throws {
        let (watch, sim) = try await connected()
        guard let result = try await watch.fetchActivity() else { return XCTFail("expected activity") }
        XCTAssertEqual(result.file.samples.count, 90)
        XCTAssertFalse(result.file.truncated)
        XCTAssertTrue(result.file.samples.allSatisfy { $0.wearingState == .wearing && $0.hasHeartRate })
        XCTAssertEqual(result.file.samples[1].timestamp - result.file.samples[0].timestamp, 60)
        XCTAssertEqual(result.file.spo2.first?.spo2, 97)
        let again = try await watch.fetchActivity()
        XCTAssertNil(again, "file must be deleted after a successful sync")
        await sim.addActivity(minutes: 15)
        let more = try await watch.fetchActivity()
        XCTAssertEqual(more?.file.samples.count, 15)
    }

    func testNotificationsAlarmsAndJSON() async throws {
        var prefs = WatchPreferences()
        prefs.notificationApps = ["com.apple.MobileSMS"]
        let (watch, sim) = try await connected(prefs: prefs)
        try await watch.showNotification(appIdentifier: "com.apple.MobileSMS", sender: "Ann", message: "Lunch?", id: 42)
        XCTAssertEqual(sim.state.snapshot.lastNotification?.message, "Lunch?")
        XCTAssertEqual(sim.state.snapshot.lastNotification?.title, "com.apple.MobileSMS")
        try await watch.setAlarms([WatchAlarm(hour: 7, minute: 0, repeatWeekdays: [2, 3, 4, 5, 6])])
        XCTAssertNotNil(sim.state.snapshot.alarmsFile)
        try await watch.sendJSON(string: #"{"push":{"set":{"customWatchFace._.config.start_app":"timerApp"}}}"#)
        XCTAssertTrue(sim.state.snapshot.json.last?.contains("start_app") == true)
    }

    /// setAlarms reads the file back; a different list (watch reset, another app) is detected.
    func testAlarmReadBack() async throws {
        let (watch, _) = try await connected()
        let gym = WatchAlarm(hour: 6, minute: 45, repeatWeekdays: [2, 4], title: "Gym")
        try await watch.setAlarms([gym])
        let matchesGym = try await watch.watchHasAlarms([gym])
        XCTAssertTrue(matchesGym)
        var later = gym
        later.minute = 50
        let matchesLater = try await watch.watchHasAlarms([later])
        XCTAssertFalse(matchesLater)
        let matchesNone = try await watch.watchHasAlarms([])
        XCTAssertFalse(matchesNone)
    }

    /// After a restart the watch has no alarm file (FIRMWARE_INTERNAL_ERROR_NOT_FOUND on hardware):
    /// that's an empty list, so enabled alarms on the phone are detected as missing and get resent.
    func testMissingAlarmFileMeansNoAlarms() async throws {
        let (watch, _) = try await connected()
        let empty = try await watch.watchHasAlarms([])
        XCTAssertTrue(empty)
        let gym = WatchAlarm(hour: 6, minute: 45, repeatWeekdays: [2], title: "Gym")
        let hasGym = try await watch.watchHasAlarms([gym])
        XCTAssertFalse(hasGym)
        var off = gym
        off.enabled = false
        let hasOnlyDisabled = try await watch.watchHasAlarms([off])
        XCTAssertTrue(hasOnlyDisabled) // disabled alarms aren't written
    }

    func testWatchRequestsAreAnsweredAutomatically() async throws {
        let (watch, sim) = try await connected()
        await watch.setWeatherProvider {
            WeatherReport(location: "Seattle", temperature: 12, high: 14, low: 8, condition: .rain, conditionText: "Rain")
        }
        let events = watch.events
        await sim.request(id: 77, ["master._.config.app_status": [:]])
        await sim.request(id: 78, ["weatherInfo": [:]])
        await sim.musicControl(.next)
        var seen: [WatchEvent] = []
        for await e in events {
            seen.append(e)
            if seen.count == 3 { break }
        }
        XCTAssertEqual(seen.last, .music(.next))
        let json = sim.state.snapshot.json
        XCTAssertTrue(json.contains { $0.contains("\"id\":77") && $0.contains("app_status") })
        XCTAssertTrue(json.contains { $0.contains("weatherApp._.config.locations") && $0.contains("Seattle") })
        // Rain and UV go only to a watch that asks for them (Gadgetbridge; a real watch rejected them unasked).
        XCTAssertFalse(json.contains { $0.contains("widgetChanceOfRain") || $0.contains("widgetUV") })
        await sim.request(id: 79, ["widgetChanceOfRain._.config.info": [:]])
        try await Task.sleep(for: .milliseconds(300))
        let after = sim.state.snapshot.json
        XCTAssertTrue(after.contains { $0.contains("widgetChanceOfRain._.config.info") })
        XCTAssertFalse(after.contains { $0.contains("widgetUV") })
        XCTAssertTrue(sim.state.snapshot.log.contains { $0.contains("phone → events 02050300") }, "music command must be echoed")
    }

    func testRequestsAreSerialised() async throws {
        let (watch, sim) = try await connected()
        // Fire many operations concurrently; the session must run them one at a time without interleaving.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<8 {
                group.addTask { try await watch.showNotification(sender: "S\(i)", message: "M\(i)", id: UInt32(i)) }
                group.addTask { try await watch.syncTime() }
            }
            try await group.waitForAll()
        }
        XCTAssertFalse(sim.state.snapshot.log.contains { $0.contains("rejected") })
    }

    func testActivityParserOnSyntheticNoHRVariant() throws {
        var w = ByteWriter()
        w.u16(0x0101); w.u16(22); w.u32(0); w.u32(1_700_000_000); w.u16(0); w.u16(0); w.u16(1)
        w.bytes([UInt8](repeating: 0, count: 34 - w.count)); w.u32(1_700_000_000)
        w.bytes([UInt8](repeating: 0, count: 44 - w.count))
        for _ in 0..<5 { w.bytes([20, 0x00, 0xFF, 0x45]) }
        w.u32(0)
        let file = try ActivityParser.parse(w.data)
        XCTAssertEqual(file.samples.count, 5)
        XCTAssertEqual(file.samples[0].stepCount, 20)
        XCTAssertEqual(file.samples[0].calories, 5)
        XCTAssertTrue(file.samples[0].isActive)
        XCTAssertEqual(file.samples[4].timestamp, 1_700_000_000 + 240)
    }
}
