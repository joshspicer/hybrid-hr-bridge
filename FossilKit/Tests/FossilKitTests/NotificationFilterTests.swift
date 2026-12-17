import XCTest
@testable import FossilKit

final class NotificationFilterTests: XCTestCase {
    /// The filter file the watch accepted on 2026-12-17 (HCI trace, docs/ANCS_TRACE_FINDINGS.md), entries
    /// only: generic, call, then Messages, Signal, WhatsApp, Messenger, Phone.
    func testEncodingMatchesTheFileTheWatchAccepted() {
        let captured = "23000404d3a14f96800100c101ff8215ff001267656e6572616c5f77686974652e62696e0051000404800059b7800100c101ff82170200146963496e636f6d696e6743616c6c2e69636f6e0040001269634d697373656443616c6c2e69636f6e00bd00146963496e636f6d696e6743616c6c2e69636f6e0023000404d9d0203f800100c101ff8215ff001267656e6572616c5f77686974652e62696e00230004048fdae5f4800100c101ff8215ff001267656e6572616c5f77686974652e62696e00230004044db9ea8f800100c101ff8215ff001267656e6572616c5f77686974652e62696e002300040491b69111800100c101ff8215ff001267656e6572616c5f77686974652e62696e002300040458cb36eb800100c101ff8215ff001267656e6572616c5f77686974652e62696e00"
        let apps = ["com.apple.MobileSMS", "org.whispersystems.signal", "net.whatsapp.WhatsApp", "com.facebook.Messenger", "com.apple.mobilephone"]
        let filters = [NotificationFilter.generic, .call] + apps.map { NotificationFilter(packageName: $0, iconName: "general_white.bin") }
        XCTAssertEqual(NotificationFilter.encode(filters).map { String(format: "%02x", $0) }.joined(), captured)
    }

    /// PACKAGE_NAME (0x01) before the CRC, APP_DISPLAY_NAME (0x81) after GROUP_ID; length covers them.
    func testNameFields() {
        let f = NotificationFilter(packageName: "x", iconName: "", packageCRC: 0x11223344, nameField: "ab", displayNameField: "C")
        let expected: String = ["1500", "0103616200", "040444332211", "800100", "81024300", "c101ff"].joined()
        XCTAssertEqual(NotificationFilter.encode([f]).map { String(format: "%02x", $0) }.joined(), expected)
        let bare = NotificationFilter(packageName: "x", iconName: "", packageCRC: 1, nameField: "ab", nulTerminated: false)
        XCTAssertEqual(Array(NotificationFilter.encode([bare]).prefix(6)), [0x10, 0x00, 0x01, 0x02, 0x61, 0x62])
    }
}
