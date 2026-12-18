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

    /// Fossil's field order: C4 display config and C3 vibration pattern after PRIORITY, before the icon.
    func testDisplayAndVibeFields() {
        let f = NotificationFilter(packageName: "x", iconName: "a", packageCRC: 0x11223344, displayed: true, vibePattern: 2)
        let expected: String = ["1900", "040444332211", "800100", "c101ff", "c40101", "c30102", "8205ff00026100"].joined()
        XCTAssertEqual(NotificationFilter.encode([f]).map { String(format: "%02x", $0) }.joined(), expected)
    }
}
