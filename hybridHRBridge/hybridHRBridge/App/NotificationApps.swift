import Foundation

/// iPhone apps whose notifications the watch may show (Settings ▸ Notifications ▸ Apps).
///
/// iOS hands notifications to the watch itself over ANCS once Share System Notifications is on: Fossil's
/// own iOS app worked that way (it asked for notifications to show on the Lock Screen, which is what ANCS
/// shares). The watch also keeps an allow list of apps, the notification filters (0x0C00), and Fossil's
/// app let you pick which apps are on it. Our list held only "generic" and "call", which would explain
/// why no iPhone app's notifications appeared. Each app here becomes a filter keyed by the CRC32 of its
/// bundle ID, as Gadgetbridge keys Android package names (NotificationFilterPutHRRequest). A Bluetooth
/// trace disproved that the watch matches ANCS app identifiers this way: with com.apple.MobileSMS listed,
/// the watch fetched an iMessage over ANCS and didn't show it (docs/ANCS_TRACE_FINDINGS.md).
///
/// iOS doesn't let an app list the other apps installed, so this is a catalogue plus custom bundle IDs.
enum NotificationApps {
    struct App: Identifiable, Hashable { let id: String; let name: String; let symbol: String }

    static let catalogue: [App] = [
        App(id: "com.apple.MobileSMS", name: "Messages", symbol: "message.fill"),
        App(id: "com.apple.mobilephone", name: "Phone", symbol: "phone.fill"),
        App(id: "com.apple.mobilemail", name: "Mail", symbol: "envelope.fill"),
        App(id: "com.apple.mobilecal", name: "Calendar", symbol: "calendar"),
        App(id: "com.apple.reminders", name: "Reminders", symbol: "checklist"),
        App(id: "com.apple.facetime", name: "FaceTime", symbol: "video.fill"),
        App(id: "com.apple.findmy", name: "Find My", symbol: "location.fill"),
        App(id: "com.apple.Home", name: "Home", symbol: "house.fill"),
        App(id: "net.whatsapp.WhatsApp", name: "WhatsApp", symbol: "bubble.left.and.bubble.right.fill"),
        App(id: "org.whispersystems.signal", name: "Signal", symbol: "bubble.left.fill"),
        App(id: "ph.telegra.Telegraph", name: "Telegram", symbol: "paperplane.fill"),
        App(id: "com.facebook.Messenger", name: "Messenger", symbol: "bubble.right.fill"),
        App(id: "com.tinyspeck.chatlyio", name: "Slack", symbol: "number"),
        App(id: "com.microsoft.skype.teams", name: "Teams", symbol: "person.3.fill"),
        App(id: "com.hammerandchisel.discord", name: "Discord", symbol: "gamecontroller.fill"),
        App(id: "com.google.Gmail", name: "Gmail", symbol: "envelope.badge.fill"),
        App(id: "com.microsoft.Office.Outlook", name: "Outlook", symbol: "envelope.open.fill"),
        App(id: "com.burbn.instagram", name: "Instagram", symbol: "camera.fill"),
    ]

    /// Fossil's app allowed 13 apps at first; with generic and call taking two filters, 11 are left.
    /// Past that the watch may run out of room (unconfirmed).
    static let suggestedLimit = 11

    /// A bundle ID as typed: trimmed, and plausible (letters, digits, dots, dashes; at least one dot).
    static func clean(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = t.contains(".") && t.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }
        return ok ? t : nil
    }
}
