import Foundation

/// The At a Glance face's second time zone (its hour pill): UTC by default, or any time zone.
///
/// The face gets the zone's offset now, when it next changes and what it changes to
/// (`TimeZone.nextDaylightSavingTimeTransition`), so it crosses a DST change correctly with the phone
/// away. The key is `customWatchFace._.config.tz2`; apps/ataglance/app.js `zone_text` draws it.
enum SecondZone {
    /// A short city code for the pill ("LON 18"); the abbreviation (BST/GMT) would change at DST.
    private static let codes: [String: String] = [
        "America/New_York": "NYC", "America/Los_Angeles": "LAX", "America/Chicago": "CHI", "America/Denver": "DEN",
        "America/Phoenix": "PHX", "America/Anchorage": "ANC", "Pacific/Honolulu": "HNL", "America/Sao_Paulo": "SAO",
        "America/Mexico_City": "MEX", "America/Toronto": "YYZ", "America/Vancouver": "YVR", "Europe/London": "LON",
        "Europe/Paris": "PAR", "Europe/Berlin": "BER", "Europe/Amsterdam": "AMS", "Europe/Zurich": "ZRH",
        "Asia/Tokyo": "TYO", "Asia/Seoul": "SEL", "Asia/Shanghai": "SHA", "Asia/Hong_Kong": "HKG",
        "Asia/Singapore": "SIN", "Asia/Kolkata": "IND", "Asia/Dubai": "DXB", "Australia/Sydney": "SYD",
        "Australia/Melbourne": "MEL", "Pacific/Auckland": "AKL",
    ]

    /// The cities with a code above, for the top of the picker, by name.
    static var popular: [String] { codes.keys.sorted { city($0) < city($1) } }

    /// "Europe · UTC+1" (the region and the offset now) for a picker row.
    static func detail(_ identifier: String, now: Date = Date()) -> String {
        guard let tz = zone(identifier) else { return "" }
        let s = tz.secondsFromGMT(for: now), h = abs(s) / 3600, m = abs(s) / 60 % 60
        let offset = s == 0 ? "UTC" : "UTC\(s < 0 ? "−" : "+")\(h)" + (m > 0 ? String(format: ":%02d", m) : "")
        let region = identifier.split(separator: "/").first.map(String.init) ?? ""
        return region.isEmpty ? offset : "\(region) · \(offset)"
    }

    /// "" means UTC.
    static func zone(_ identifier: String) -> TimeZone? { identifier.isEmpty ? nil : TimeZone(identifier: identifier) }

    /// "Z" for UTC; else a custom label, a known code, or the city's first three letters.
    static func label(_ identifier: String, custom: String = "") -> String {
        guard zone(identifier) != nil else { return "Z" }
        let own = custom.trimmingCharacters(in: .whitespaces).uppercased()
        if !own.isEmpty { return String(own.prefix(3)) }
        if let code = codes[identifier] { return code }
        let city = identifier.split(separator: "/").last.map(String.init) ?? identifier
        return String(city.replacingOccurrences(of: "_", with: "").prefix(3)).uppercased()
    }

    /// The city as people say it: "Los Angeles" from "America/Los_Angeles".
    static func city(_ identifier: String) -> String {
        guard !identifier.isEmpty else { return "UTC" }
        return (identifier.split(separator: "/").last.map(String.init) ?? identifier).replacingOccurrences(of: "_", with: " ")
    }

    /// The face's tz2 value.
    static func status(_ identifier: String, custom: String = "", now: Date = Date()) -> [String: Any] {
        guard let tz = zone(identifier) else { return ["label": "Z", "offset": 0] }
        var out: [String: Any] = ["label": label(identifier, custom: custom), "offset": tz.secondsFromGMT(for: now)]
        if let change = tz.nextDaylightSavingTimeTransition(after: now) {
            out["until"] = Int(change.timeIntervalSince1970)
            out["next"] = tz.secondsFromGMT(for: change.addingTimeInterval(1))
        }
        return out
    }
}
