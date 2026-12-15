import Foundation
enum AlarmCommands {
    static let dayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    /// hrtool alarms [list] | add 07:30 [--days mon,tue|weekdays|daily] [--title Gym] | on|off <HH:MM|id|all> | clear
    static func run(_ args: Args) async throws {
        let phone = try InstallCommands.Phone(args)
        let verb = args.positional.first ?? "list"
        let target = args.positional.dropFirst().first
        let data: Data
        switch verb {
        case "list":
            data = try await phone.send("GET", "/alarms")
        case "add":
            guard let time = target else { throw CLIError("usage: hrtool alarms add 07:30 [--days mon,wed|weekdays|weekends|daily] [--title Gym]") }
            var query = [URLQueryItem(name: "time", value: time)]
            if let d = args.options["--days"] { query.append(.init(name: "days", value: try days(d))) }
            if let t = args.options["--title"] { query.append(.init(name: "title", value: t)) }
            data = try await phone.send("POST", "/alarms/add", query: query, timeout: 30)
        case "on", "off":
            guard let id = target else { throw CLIError("usage: hrtool alarms \(verb) <HH:MM | id | all>") }
            data = try await phone.send("POST", "/alarms/set", query: [.init(name: "id", value: id), .init(name: "on", value: verb == "on" ? "1" : "0")], timeout: 30)
        case "clear":
            data = try await phone.send("PUT", "/alarms", body: Data("[]".utf8), contentType: "application/json", timeout: 30)
        default:
            throw CLIError("unknown alarms command '\(verb)' (list, add, on, off, clear)")
        }
        try printAlarms(data)
    }

    static func days(_ spec: String) throws -> String {
        switch spec {
        case "weekdays": return "2,3,4,5,6"
        case "weekends": return "1,7"
        case "daily": return "1,2,3,4,5,6,7"
        default:
            return try spec.split(separator: ",").map { name -> String in
                guard let i = dayNames.firstIndex(of: String(name.prefix(3)).lowercased()) else { throw CLIError("unknown day '\(name)'") }
                return String(i + 1)
            }.joined(separator: ",")
        }
    }

    static func printAlarms(_ data: Data) throws {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let list = obj["alarms"] as? [[String: Any]] else {
            print(String(decoding: data, as: UTF8.self)); return
        }
        if list.isEmpty { print("no alarms") }
        for a in list {
            let h = a["hour"] as? Int ?? 0, m = a["minute"] as? Int ?? 0
            let d = (a["repeatWeekdays"] as? [Int] ?? []).sorted().map { dayNames[$0 - 1] }
            let on = a["enabled"] as? Bool ?? false
            print(String(format: "%@ %02d:%02d  %-14@ %@  %@", on ? "●" : "○", h, m, (a["title"] as? String ?? "") as NSString,
                         (d.isEmpty ? "once" : d.joined(separator: ",")) as NSString, (a["id"] as? String ?? "") as NSString))
        }
        if let next = obj["next"] as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            print("next: " + (f.date(from: next).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? next))
        }
        if let r = obj["result"] as? String, obj["pendingSync"] as? Bool == true || !r.hasPrefix("Saved to") { print(r) }
    }
}
