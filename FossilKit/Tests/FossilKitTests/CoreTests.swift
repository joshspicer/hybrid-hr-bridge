import XCTest
@testable import FossilKit

final class CoreTests: XCTestCase {
    func testChecksumVectors() {
        let check = Array("123456789".utf8)
        XCTAssertEqual(CRC32.checksum(check), 0xCBF4_3926)
        XCTAssertEqual(CRC32C.checksum(check), 0xE306_9283)
    }

    func testByteWriterReaderRoundTrip() throws {
        var w = ByteWriter()
        w.u8(0xAB); w.u16(0x1234); w.u32(0xDEAD_BEEF); w.i16(-2); w.cString("hi")
        XCTAssertEqual(w.data.hex, "ab3412efbeaddefeff686900")
        var r = ByteReader(w.data)
        XCTAssertEqual(try r.u8(), 0xAB)
        XCTAssertEqual(try r.u16(), 0x1234)
        XCTAssertEqual(try r.u32(), 0xDEAD_BEEF)
        XCTAssertEqual(try r.i16(), -2)
        XCTAssertEqual(try r.string(3), "hi")
        XCTAssertThrowsError(try r.u8())
    }

    func testHexParsing() {
        XCTAssertEqual(Data(hexString: "0x00 01:ff")?.hex, "0001ff")
        XCTAssertNil(Data(hexString: "abc"))
    }

    func testAESCBCRoundTripAndCTRSymmetry() throws {
        let key = Data(hexString: "000102030405060708090a0b0c0d0e0f")!
        let block = Data((0..<16).map { UInt8($0 * 3) })
        XCTAssertEqual(try AES.cbcDecrypt(try AES.cbcEncrypt(block, key: key), key: key), block)
        // FIPS-197 C.1 vector (single block, zero IV CBC == ECB).
        let plain = Data(hexString: "00112233445566778899aabbccddeeff")!
        XCTAssertEqual(try AES.cbcEncrypt(plain, key: key).hex, "69c4e0d86a7b0430d8cdb78070b4c55a")
        let iv = Data(count: 16)
        let msg = Data("hello hybrid hr, this is longer than a block".utf8)
        XCTAssertEqual(try AES.ctr(try AES.ctr(msg, key: key, iv: iv), key: key, iv: iv), msg)
    }

    func testIVConstructionMatchesGadgetbridge() throws {
        let phone = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let watch = Data([9, 10, 11, 12, 13, 14, 15, 16])
        let iv = try EncryptedIV.base(phoneRandom: phone, watchRandom: watch)
        // iv[2..7] = phone[0..5], iv[9..15] = watch[0..6], then iv[7]++
        XCTAssertEqual(iv.hex, "00000102030405070009" + "0a0b0c0d0e0f")
        XCTAssertEqual(EncryptedIV.increment(iv, by: 0x1F).suffix(4).hex, "0c0d0e2e")
        XCTAssertEqual(EncryptedIV.increment(Data(repeating: 0xFF, count: 16), by: 1).suffix(4).hex, "00000000")
    }

    func testFileContainerWrap() throws {
        let wrapped = FileContainer.wrap(Data([0xAA, 0xBB]), handle: .alarms, version: 3)
        XCTAssertEqual(wrapped.prefix(12).hex, "000a0300" + "00000000" + "02000000")
        XCTAssertEqual(wrapped.suffix(4), withUnsafeBytes(of: CRC32C.checksum([0xAA, 0xBB]).littleEndian) { Data($0) })
        XCTAssertEqual(try FileContainer.unwrap(wrapped), Data([0xAA, 0xBB]))
        // REPLY_MESSAGES uses a special offset field (QuickReplyConfigurationPutRequest).
        XCTAssertEqual(FileContainer.wrap(Data(), handle: .replyMessages, version: 2).subdata(in: 4..<8).hex, "00000d00")
    }

    func testFirmwareVersionParsing() {
        let fw = FirmwareVersion("DN1.0.2.20r.v5")
        XCTAssertEqual(fw.short, "2.20")
        XCTAssertTrue(fw >= FirmwareVersion(major: 2, minor: 19))
        XCTAssertTrue(fw < FirmwareVersion(major: 2, minor: 22))
        XCTAssertEqual(FirmwareVersion("IV0.0.3.0r.v3").short, "3.0")
        XCTAssertTrue(FirmwareVersion("DN1.0.2.20r.prod").isDummy)
        XCTAssertEqual(WatchModel.name(for: "DN.1.0"), "Hybrid HR Collider")
    }

    func testButtonLayoutDependsOnFirmware() {
        let layout = ButtonLayout()
        let old = layout.assignments(firmware: FirmwareVersion("DN1.0.2.18r.v1")).map(\.event)
        XCTAssertEqual(old, ["top_single_click", "top_hold", "middle_single_click", "bottom_single_click", "bottom_hold"])
        let new = layout.assignments(firmware: FirmwareVersion("DN1.0.3.0r.v1")).map(\.event)
        XCTAssertTrue(new.contains("middle_hold"))
        XCTAssertTrue(new.contains("top_short_press_release"))
    }

    /// Last night's watch: no weatherApp or commuteApp, so those defaults become the notification panel
    /// and the main menu; a button the user set (bottom, a shortcut copy) stays as it is.
    func testDeadDefaultButtonsGetBuiltInApps() {
        var layout = ButtonLayout()
        layout.bottomShort = "shortcut5App"
        let installed: Set<String> = ["launcherApp", "musicApp", "notificationsPanelApp", "ringPhoneApp", "shortcut5App"]
        let fixed = layout.fillingDeadDefaults(installed: installed)
        XCTAssertEqual(fixed.topShort, "notificationsPanelApp")
        XCTAssertEqual(fixed.topLong, "notificationsPanelApp")
        XCTAssertEqual(fixed.middleShort, "launcherApp")
        XCTAssertEqual(fixed.middleLong, "launcherApp")
        XCTAssertEqual(fixed.bottomShort, "shortcut5App")
        XCTAssertEqual(fixed.bottomLong, "musicApp")
        XCTAssertEqual(ButtonLayout().fillingDeadDefaults(installed: []), ButtonLayout()) // app list not known yet
    }

    /// Face actions (apps/ataglance open_assigned) go to the custom face only, never to the watch's setup.
    func testFaceActionsReachOnlyTheFace() throws {
        let master = [ButtonAssignment(event: "top_hold", appName: "weatherApp")]
        let face = master + [ButtonAssignment(event: "bottom_hold", appName: "faceZone")]
        let push = try XCTUnwrap((WatchJSON.buttons(master, face: face)["push"] as? [String: Any])?["set"] as? [String: Any])
        XCTAssertEqual((push["master._.config.buttons"] as? [[String: String]])?.map { $0["name"] }, ["weatherApp"])
        XCTAssertEqual((push["customWatchFace._.config.button_assignments"] as? [[String: String]])?.map { $0["name"] }, ["weatherApp", "faceZone"])
    }
}
