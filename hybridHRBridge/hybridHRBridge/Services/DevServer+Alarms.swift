import Foundation
import FossilKit

/// Alarm endpoints, so alarms can be scripted from the Mac (`hrtool alarms …`).
extension DevServer {
    func alarms(_ req: HTTPRequest, _ model: AppModel) async throws -> HTTPResponse {
        switch (req.method, req.path) {
        case ("PUT", "/alarms"):
            model.settings.alarms = try JSONDecoder().decode([WatchAlarm].self, from: req.body)
        case ("POST", "/alarms/add"):
            let parts = (req.query["time"] ?? "").split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else {
                return .text(400, "pass ?time=HH:MM (24h), optional &days=1..7 (1 = Sunday) &title=…\n")
            }
            let days = Set((req.query["days"] ?? "").split(separator: ",").compactMap { Int($0) }.filter { (1...7).contains($0) })
            guard model.activeAlarmCount < WatchAlarm.maxActive else { return .text(409, "the watch already has \(WatchAlarm.maxActive) alarms on\n") }
            model.settings.alarms.append(WatchAlarm(hour: parts[0], minute: parts[1], repeatWeekdays: days,
                                                    title: String((req.query["title"] ?? "Alarm").prefix(15))))
        case ("POST", "/alarms/set"):
            let key = req.query["id"] ?? ""
            let on = req.query["on"] != "0"
            let matches = model.settings.alarms.indices.filter {
                key == "all" || model.settings.alarms[$0].id.uuidString == key.uppercased()
                    || String(format: "%02d:%02d", model.settings.alarms[$0].hour, model.settings.alarms[$0].minute) == key
            }
            guard !matches.isEmpty else { return .text(404, "no alarm matches \(key) (use an id, HH:MM or all)\n") }
            var alarms = model.settings.alarms
            matches.forEach { alarms[$0].enabled = on }
            model.settings.alarms = alarms
        default:
            break
        }
        let result: AppModel.AlarmSyncResult = req.method == "GET" ? .synced : await model.settleAlarms()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let list = (try? JSONSerialization.jsonObject(with: encoder.encode(model.settings.alarms))) ?? []
        return .json(["alarms": list, "pendingSync": model.settings.alarmsPendingSync,
                      "result": result.sentence, "next": model.nextAlarm.map { ISO8601Format.string(from: $0.date) } ?? NSNull()])
    }
}
