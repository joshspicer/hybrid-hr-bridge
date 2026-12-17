import Foundation
import UserNotifications
import FossilKit

/// Notification experiments, scripted from the Mac (docs/ANCS_TRACE_FINDINGS.md): the watch drops
/// notifications that reach it over ANCS, though a filter entry keyed CRC32(bundle ID) works for ones
/// sent over Fossil's protocol. These find the key the watch derives from an ANCS AppIdentifier.
extension DevServer {
    func notificationLab(_ req: HTTPRequest, _ model: AppModel) async throws -> HTTPResponse {
        switch req.path {
        case "/notify/filters":
            // Body: [{"crc": "0x3F20D0D9" or 1059115225, "icon": "icMessage.icon", "label": "…"}, …].
            // Replaces the watch's filters with generic, call and these; ?keep=1 also keeps the apps
            // chosen in Settings. Settings are untouched, so the next settings save restores the normal list.
            let entries = (try JSONSerialization.jsonObject(with: req.body) as? [[String: Any]]) ?? []
            var filters: [NotificationFilter] = []
            for e in entries {
                let crc: UInt32? = (e["crc"] as? NSNumber).map { $0.uint32Value }
                    ?? (e["crc"] as? String).flatMap { UInt32($0.replacingOccurrences(of: "0x", with: ""), radix: 16) }
                guard let crc else { return .text(400, "each entry needs a crc (number or hex string)\n") }
                // Optional "name" (PACKAGE_NAME 0x01), "display" (APP_DISPLAY_NAME 0x81), "nul": false.
                filters.append(NotificationFilter(packageName: e["label"] as? String ?? String(format: "%08X", crc),
                                                  iconName: e["icon"] as? String ?? DefaultIcons.genericName, packageCRC: crc,
                                                  nameField: e["name"] as? String, displayNameField: e["display"] as? String,
                                                  nulTerminated: e["nul"] as? Bool ?? true))
            }
            if req.query["keep"] == "1" {
                filters += model.settings.watch.notificationApps.map {
                    NotificationFilter(packageName: $0, iconName: DefaultIcons.genericName)
                }
            }
            guard let w = model.watch, model.isConnected else { throw FossilError.notConnected }
            try await w.pushNotificationConfiguration(filters: filters)
            let list = filters.map { String(format: "%08X %@", $0.packageCRC, $0.packageName) }.joined(separator: "\n")
            log.info("DevServer", "notification filters set to generic, call and \(filters.count) more")
            return .text(200, "filters: generic, call, then\n\(list)\n")
        case "/notify/local":
            // Posts an ordinary iOS notification from this app; iOS passes it to the watch over ANCS with
            // AppIdentifier = this app's bundle ID. Body: {"title": "…", "body": "…"}; ?delay=60 has iOS post it
            // that many seconds later, so the phone can be locked (the dev server stops while suspended).
            let obj = (try? JSONSerialization.jsonObject(with: req.body) as? [String: String]) ?? [:]
            let delay = req.query["delay"].flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil }
            let content = UNMutableNotificationContent()
            content.title = obj["title"] ?? "ANCS test"
            content.body = obj["body"] ?? "From the dev server"
            content.sound = .default
            let trigger = delay.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger)
            try await UNUserNotificationCenter.current().add(request)
            let when = delay.map { "in \(Int($0))s" } ?? "now"
            return .text(200, "posting \(when) as \(Bundle.main.bundleIdentifier ?? "?")\n")
        case "/notify/config":
            // Read-only: the watch's configuration file (authenticated FileEncryptedGet), every item, known or not.
            guard let w = model.watch else { return .text(409, "watch not connected\n") }
            let config = try await w.readConfiguration()
            let lines = config.items.map { item -> String in
                if case .unknown(let id, let content) = item {
                    return String(format: "0x%04X unknown ", id) + content.map { String(format: "%02x", $0) }.joined()
                }
                return String(format: "0x%04X ", item.id) + String(describing: item)
            }
            return .text(200, lines.joined(separator: "\n") + "\n")
        case "/notify/status":
            // What iOS says about this app's notifications: settings, pending and delivered.
            let center = UNUserNotificationCenter.current()
            let s = await center.notificationSettings()
            let pending = await center.pendingNotificationRequests()
            let delivered = await center.deliveredNotifications()
            func v(_ x: UNNotificationSetting) -> String { ["notSupported", "disabled", "enabled"][min(Int(x.rawValue), 2)] }
            let lines = [
                "authorization \(s.authorizationStatus.rawValue) (2 = authorized)",
                "alert \(v(s.alertSetting)), lockScreen \(v(s.lockScreenSetting)), notificationCenter \(v(s.notificationCenterSetting))",
                "sound \(v(s.soundSetting)), timeSensitive \(v(s.timeSensitiveSetting)), scheduledDelivery \(v(s.scheduledDeliverySetting))",
                "alertStyle \(s.alertStyle.rawValue) (0 none, 1 banner, 2 alert), previews \(s.showPreviewsSetting.rawValue) (0 always)",
                "pending: " + pending.map { "\($0.identifier.prefix(8)) \($0.content.title)" }.joined(separator: ", "),
                "delivered: " + delivered.map { "\($0.request.content.title) at \($0.date.formatted(date: .omitted, time: .standard))" }.joined(separator: ", "),
            ]
            return .text(200, lines.joined(separator: "\n") + "\n")
        default:
            return .text(404, "unknown\n")
        }
    }
}
