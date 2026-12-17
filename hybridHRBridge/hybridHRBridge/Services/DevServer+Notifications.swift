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
                filters.append(NotificationFilter(packageName: e["label"] as? String ?? String(format: "%08X", crc),
                                                  iconName: e["icon"] as? String ?? DefaultIcons.genericName, packageCRC: crc))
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
            // AppIdentifier = this app's bundle ID. Body: {"title": "…", "body": "…"}.
            let obj = (try? JSONSerialization.jsonObject(with: req.body) as? [String: String]) ?? [:]
            let content = UNMutableNotificationContent()
            content.title = obj["title"] ?? "ANCS test"
            content.body = obj["body"] ?? "From the dev server"
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            try await UNUserNotificationCenter.current().add(request)
            return .text(200, "posted as \(Bundle.main.bundleIdentifier ?? "?")\n")
        default:
            return .text(404, "unknown\n")
        }
    }
}
