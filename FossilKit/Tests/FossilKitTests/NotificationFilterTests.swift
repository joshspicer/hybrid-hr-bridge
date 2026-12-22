import XCTest
@testable import FossilKit

final class NotificationFilterTests: XCTestCase {
    /// The filter file the watch accepted on 2026-12-17 (HCI trace, docs/ANCS_TRACE_FINDINGS.md), entries
    /// only: generic, call, then Messages, Signal, WhatsApp, Messenger, Phone.
    func testEncodingMatchesTheFileTheWatchAccepted() {
        let captured = "23000404d3a14f96800100c101ff8215ff001267656e6572616c5f77686974652e62696e0051000404800059b7800100c101ff82170200146963496e636f6d696e6743616c6c2e69636f6e0040001269634d697373656443616c6c2e69636f6e00bd00146963496e636f6d696e6743616c6c2e69636f6e0023000404d9d0203f800100c101ff8215ff001267656e6572616c5f77686974652e62696e00230004048fdae5f4800100c101ff8215ff001267656e6572616c5f77686974652e62696e00230004044db9ea8f800100c101ff8215ff001267656e6572616c5f77686974652e62696e002300040491b69111800100c101ff8215ff001267656e6572616c5f77686974652e62696e002300040458cb36eb800100c101ff8215ff001267656e6572616c5f77686974652e62696e00"
        let apps = ["com.apple.MobileSMS", "org.whispersystems.signal", "net.whatsapp.WhatsApp", "com.facebook.Messenger", "com.apple.mobilephone"]
        // As sent then: plain CRC32 keys (no NUL), no display or vibration fields.
        let call = NotificationFilter(packageName: "call", iconName: "icIncomingCall.icon", packageCRC: NotificationPayload.callPackageCRC)
        let filters = [NotificationFilter.generic, call] + apps.map {
            NotificationFilter(packageName: $0, iconName: "general_white.bin", packageCRC: CRC32.checksum($0))
        }
        XCTAssertEqual(NotificationFilter.encode(filters).map { String(format: "%02x", $0) }.joined(), captured)
    }

    /// Gadgetbridge's unexplained call key is the iPhone Phone app's bundle ID in Fossil's key format.
    func testAppKeyIncludesTrailingNUL() {
        XCTAssertEqual(NotificationPayload.packageCRC("com.apple.mobilephone"), NotificationPayload.callPackageCRC)
        XCTAssertEqual(NotificationPayload.packageCRC("com.apple.MobileSMS"), 0x2D32_A52D)
        XCTAssertEqual(NotificationPayload.packageCRC("generic"), 0x964F_A1D3)
    }

    func testListDisplaysEveryAppAndHasOnePhoneEntry() {
        let list = NotificationFilter.list(apps: ["com.apple.MobileSMS", "com.apple.mobilephone", "net.whatsapp.WhatsApp"])
        XCTAssertEqual(list.map(\.packageName), ["generic", "call", "com.apple.MobileSMS", "net.whatsapp.WhatsApp"])
        XCTAssertTrue(list.dropFirst().allSatisfy { $0.displayed == true && $0.vibePattern != nil })
        XCTAssertEqual(Set(list.map(\.packageCRC)).count, list.count)
    }

    /// Fossil's field order: C4 display config and C3 vibration pattern after PRIORITY, before the icon.
    func testDisplayAndVibeFields() {
        let f = NotificationFilter(packageName: "x", iconName: "a", packageCRC: 0x11223344, displayed: true, vibePattern: 2)
        let expected: String = ["1900", "040444332211", "800100", "c101ff", "c40101", "c30102", "8205ff00026100"].joined()
        XCTAssertEqual(NotificationFilter.encode([f]).map { String(format: "%02x", $0) }.joined(), expected)
    }

    /// Captured from the watch on 2026-12-17: it asks for the hardware log and activity files.
    func testBackgroundSyncRequest() {
        XCTAssertEqual(WatchEvent.parseEvent(Data([0x01, 0x06, 0x61, 0x06, 0x00, 0xFF, 0x02, 0x00, 0xFF, 0x01])),
                       .backgroundSync(seq: 0x61, handles: [0x02FF, 0x01FF]))
        XCTAssertEqual(WatchEvent.parseEvent(Data([0x01, 0x06, 0x61, 0x06, 0x00])), .unknown(.events, Data([0x01, 0x06, 0x61, 0x06, 0x00])))
    }
}
