import XCTest
@testable import FossilKit

final class FormatTests: XCTestCase {
    var fixtures: URL { Bundle.module.url(forResource: "Fixtures", withExtension: nil)! }

    /// Our packer must produce byte-identical output to the Fossil-HR-SDK's tools/pack.py.
    func testPackMatchesSDKPackPy() throws {
        let golden = try Data(contentsOf: fixtures.appendingPathComponent("timerApp.golden.wapp"))
        let packed = try WappProject.pack(directory: fixtures.appendingPathComponent("timerApp")).encoded()
        XCTAssertEqual(packed.count, golden.count)
        XCTAssertEqual(packed, golden)
    }

    func testWappParseRoundTrip() throws {
        let golden = try Data(contentsOf: fixtures.appendingPathComponent("timerApp.golden.wapp"))
        let wapp = try WappFile(data: golden)
        XCTAssertEqual(wapp.identifier, "stopwatchApp")
        XCTAssertEqual(wapp.kind, .app)
        XCTAssertEqual(wapp.version, "2.4")
        XCTAssertEqual(wapp.icons.map(\.name), ["!icon_lg", "!icon_sm", "icHome", "icStopwatch", "icTimer"])
        XCTAssertFalse(wapp.isWatchface)
        XCTAssertEqual(wapp.encoded(), golden)
        XCTAssertNotNil(wapp.iconImage(named: "!icon_lg"))

        var corrupted = golden
        corrupted[100] ^= 0xFF
        XCTAssertThrowsError(try WappFile(data: corrupted)) // CRC32C mismatch
    }

    /// One app installed once per button: the copy is a valid .wapp under the new name.
    func testRenamedWappKeepsEverythingElse() throws {
        let wapp = try WappFile(data: Data(contentsOf: fixtures.appendingPathComponent("timerApp.golden.wapp")))
        let copy = try WappFile(data: wapp.renamed(to: "shortcut3App", title: "Lights").encoded())
        XCTAssertEqual(copy.identifier, "shortcut3App")
        XCTAssertEqual(copy.code.first?.data, wapp.code.first?.data)
        XCTAssertEqual(copy.icons, wapp.icons)
        XCTAssertEqual(copy.layout, wapp.layout)
        XCTAssertEqual(copy.version, wapp.version)
    }

    func testUnpackThenPackIsLossless() throws {
        let golden = try Data(contentsOf: fixtures.appendingPathComponent("timerApp.golden.wapp"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try WappProject.unpack(try WappFile(data: golden), to: dir)
        XCTAssertEqual(try WappProject.pack(directory: dir).encoded(), golden)
    }

    func testRLEImageRoundTrip() {
        var img = GrayImage(width: 24, height: 24, fill: 0, alpha: 0)
        for i in 0..<24 { img.luminance[i * 24 + i] = 0xFF; img.alpha[i * 24 + i] = 0xFF }
        let rle = img.rleImage()
        XCTAssertEqual(rle.prefix(2), Data([24, 24]))
        XCTAssertEqual(rle.suffix(2), Data([0xFF, 0xFF]))
        let decoded = GrayImage.decodeRLE(rle)
        XCTAssertEqual(decoded?.luminance.map { $0 >> 6 }, img.luminance.map { $0 >> 6 })
    }

    func testRawBackgroundIsRotatedTwoBitImage() {
        var img = GrayImage(width: 240, height: 240, fill: 0)
        img.luminance[0] = 0xFF // top-left pixel → last bits of the file
        let raw = img.rawImage()
        XCTAssertEqual(raw.count, 14_400)
        XCTAssertEqual(raw.last, 0x03)
        XCTAssertEqual(GrayImage.decodeRaw(raw).map { $0.luminance[0] >> 6 }, 3)
    }

    func testNotificationPayloadLayout() {
        let p = NotificationPayload.text(packageName: "com.apple.MobileSMS", sender: "Ann", message: "Hi", messageId: 7)
        XCTAssertEqual(p.u16LE(at: 0), UInt16(p.count))
        XCTAssertEqual(Array(p[2...9]), [10, 3, 0x02, 4, 4, 20, 4, 3])
        XCTAssertEqual(p.u32LE(at: 10), 7)
        XCTAssertEqual(p.u32LE(at: 14), CRC32.checksum("com.apple.MobileSMS\0"))
        let call = NotificationPayload.call(caller: "Bob", start: true, quickReplies: true)
        XCTAssertEqual(call[3], 1)          // incoming call
        XCTAssertEqual(call[4], 0x38)       // flags with quick replies
        XCTAssertEqual(call.u32LE(at: 14), 0xB759_0080)
    }

    func testLongNotificationTextIsTruncatedOnCharacterBoundary() {
        let p = NotificationPayload.text(packageName: "generic", sender: "x", message: String(repeating: "é", count: 400), messageId: 1)
        let msgLen = Int(p[9])
        XCTAssertLessThanOrEqual(msgLen, 251)
        XCTAssertEqual(p.last, 0)
        XCTAssertNotNil(String(data: p.subdata(in: (p.count - msgLen)..<(p.count - 1)), encoding: .utf8))
    }

    func testConfigurationRoundTrip() throws {
        let items: [ConfigItem] = [.dailyStepGoal(8000), .vibrationStrength(50), .units(imperial: true),
                                   .time(epochSeconds: 1_700_000_000, millis: 12, offsetMinutes: -300)]
        let payload = ConfigItem.encode(items)
        XCTAssertEqual(ConfigItem.parse(payload), items)
        let config = try WatchConfiguration(fileData: FileContainer.wrap(payload + ConfigItem.encode([.battery(voltageMillivolts: 3900, percentage: 80)]),
                                                                        handle: .configuration, version: 2))
        XCTAssertEqual(config.stepGoal, 8000)
        XCTAssertEqual(config.units, 13)
        XCTAssertEqual(config.battery?.percentage, 80)
        XCTAssertEqual(FitnessRecognition().encode().count, 30)
    }

    func testAlarmEncoding() {
        let alarm = WatchAlarm(hour: 7, minute: 30, repeatWeekdays: [2, 3, 4, 5, 6], title: "Work", message: "Get up")
        XCTAssertEqual(alarm.timeBytes, [0x80 | 0b0111110, 30 | 0x80, 7])
        let oneShot = WatchAlarm(hour: 6, minute: 5)
        XCTAssertEqual(oneShot.timeBytes, [0xFF, 5, 6])
        let file = WatchAlarm.encode([alarm, oneShot], fileVersion: 3)
        XCTAssertEqual(file.first, 0x00)
        XCTAssertEqual(Int(file.u16LE(at: 1)) + 3, 17 + 4 + 6)
    }

    func testWatchEventParsing() {
        XCTAssertEqual(WatchEvent.parseEvent(Data([0x01, 0x05, 0x00, 0x03])), .music(.next))
        XCTAssertEqual(WatchEvent.parseEvent(Data([0x01, 0x04, 0, 0x2A, 0, 0, 0, 0x02])), .dismissNotification(id: 0x2A))
        XCTAssertEqual(WatchEvent.parseEvent(Data([0x01, 0x04, 0, 0x05, 0, 0, 0, 0x03, 0x01])), .quickReply(callId: 5, choice: 1))
        XCTAssertEqual(WatchEvent.parseEvent(Data([0x01, 0x04, 0, 0, 0, 0, 0, 0x00])), .call(accept: true))
        let button = Data([0x01, 0x08, 0x07, 0, 0, 0, 0, 0, 0, 0x20, 0, 0])
        XCTAssertEqual(WatchEvent.parseEvent(button), .buttonPress(button: 2, index: 7))
        let json = Data([0x01, 0x01, 0x09]) + Data(#"{"req":{"id":12,"master._.config.app_status":{}}}"#.utf8)
        guard case .request(let req)? = WatchEvent.parseEvent(json) else { return XCTFail("not a request") }
        XCTAssertEqual(req.id, 12)
        XCTAssertEqual(req.kind, .appStatus)
    }

    /// Captured from a real watch right after connecting.
    func testWatchReplyEvent() {
        let captured = Data(hexString: "0201007b22726573223a7b226d61737465722e5f2e636f6e6669672e72657370223a7b7d7d7d")!
        XCTAssertEqual(WatchEvent.parseEvent(captured), .watchReply(#"{"res":{"master._.config.resp":{}}}"#))
    }

    /// Bytes captured from a real watch when a 15:24 one-shot alarm started and then stopped ringing.
    func testAlarmLogEvent() throws {
        let captured = Data(hexString: "010f040c00ec78206bff110f97f151dc0c02ec78206bff110f97f151dc0c00907a206bff180f5c47054e0c02907a206bff180f5c47054e")!
        guard case .alarmLog(let log)? = WatchEvent.parseEvent(captured) else { return XCTFail("not an alarm log") }
        XCTAssertEqual(log.map(\.state), [.ringing, .stopped, .ringing, .stopped])
        XCTAssertEqual(log.last?.hour, 15)
        XCTAssertEqual(log.last?.minute, 24)
        XCTAssertEqual(log.last?.time, Date(timeIntervalSince1970: 1_797_290_640))
        XCTAssertEqual(log.last?.tag, 0x4E05_475C)
        // Sent again after the watch restarted: same entries, byte 2 = 1.
        let replay = Data(hexString: "010f010c00ec78206bff110f97f151dc0c02ec78206bff110f97f151dc0c00907a206bff180f5c47054e0c02907a206bff180f5c47054e")!
        guard case .alarmLog(let again)? = WatchEvent.parseEvent(replay) else { return XCTFail("replay not an alarm log") }
        XCTAssertEqual(again, log)
        // Truncated or mis-sized data stays visible as unknown rather than half-decoded.
        XCTAssertEqual(WatchEvent.parseEvent(captured.dropLast()), .unknown(.events, captured.dropLast()))
    }

    func testAssetFileNameIsUppercaseCRC() {
        let file = AssetFile(data: Data("abc".utf8))
        XCTAssertEqual(file.name, String(format: "%08X", CRC32.checksum(Array("abc".utf8))))
        XCTAssertEqual(AssetFile.encode([file]).prefix(2), Data([UInt8(8 + 1 + 3), 0]))
    }

    func testDefaultIconsEncode() {
        let icons = DefaultIcons.all
        XCTAssertEqual(icons.map(\.fileName), ["icIncomingCall.icon", "icMissedCall.icon", "icMessage.icon", "general_white.bin"])
        let file = NotificationIcon.encode(icons)
        XCTAssertEqual(Int(file.u16LE(at: 0)), "icIncomingCall.icon".utf8.count + 3 + icons[0].rleData.count + 2)
    }
}
