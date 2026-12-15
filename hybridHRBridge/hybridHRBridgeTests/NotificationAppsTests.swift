import Testing
@testable import hybridHRBridge

/// Bundle IDs typed in Settings ▸ Notifications ▸ Apps (NotificationApps.clean).
struct NotificationAppsTests {
    @Test func acceptsBundleIDs() {
        #expect(NotificationApps.clean("  com.example.app\n") == "com.example.app")
        #expect(NotificationApps.clean("org.whispersystems.signal") == "org.whispersystems.signal")
    }

    @Test func rejectsOtherText() {
        #expect(NotificationApps.clean("Slack") == nil)
        #expect(NotificationApps.clean("com.example app") == nil)
        #expect(NotificationApps.clean("") == nil)
    }

    @Test func catalogueHasNoDuplicates() {
        #expect(Set(NotificationApps.catalogue.map(\.id)).count == NotificationApps.catalogue.count)
        #expect(NotificationApps.name("com.apple.MobileSMS") == "Messages")
    }
}
