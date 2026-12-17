import Foundation

/// The next flight category change in an airport's TAF, for the face's airport pill ("MVFR > IFR 15Z").
///   GET https://aviationweather.gov/api/data/taf?ids=KPAE&format=json
/// Fields seen in a real response (2026-12-16, KPAE): fcsts [{timeFrom, timeTo (unix s), fcstChange (nil
/// for the base period, "FM", "BECMG", "TEMPO", "PROB"), visib (number or "6+"), clouds [{cover, base}]}].
struct AviationTrend: Codable, Equatable, Sendable {
    var category: String
    var at: Date

    /// "IFR 15Z", or "IFR 1530Z" off the hour: the time in UTC, as a TAF writes it.
    var text: String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let c = utc.dateComponents([.hour, .minute], from: at)
        let time = c.minute == 0 ? String(format: "%02d", c.hour ?? 0) : String(format: "%02d%02d", c.hour ?? 0, c.minute ?? 0)
        return "\(category) \(time)Z"
    }
}

nonisolated enum AviationForecast {
    /// How far ahead a change counts: about a flight's planning window.
    static let horizon: TimeInterval = 6 * 3600

    static func fetch(_ airport: String) async throws -> [[String: Any]] {
        var c = URLComponents(string: "https://aviationweather.gov/api/data/taf")!
        c.queryItems = [URLQueryItem(name: "ids", value: airport), URLQueryItem(name: "format", value: "json")]
        var request = URLRequest(url: c.url!, timeoutInterval: 20)
        request.setValue("HybridHRBridge/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty,
              let first = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]])?.first else { return [] }
        return first["fcsts"] as? [[String: Any]] ?? []
    }

    /// The first change to a category other than `current` that starts within the horizon. Only the
    /// forecast's main line counts (its base period, FM and BECMG groups): TEMPO and PROB groups are
    /// passing conditions, and "IFR 15Z" would read as a change that lasts.
    static func trend(_ periods: [[String: Any]], current: String, now: Date) -> AviationTrend? {
        let main = periods.filter { ["FM", "BECMG", nil].contains($0["fcstChange"] as? String) }
            .compactMap { p -> (Date, String)? in
                guard let from = (p["timeFrom"] as? NSNumber)?.doubleValue else { return nil }
                let ceiling = (AviationWeather.ceilingLayer(p)?["base"] as? NSNumber)?.intValue
                return (Date(timeIntervalSince1970: from),
                        AviationWeather.flightCategory(ceiling: ceiling, visibility: AviationWeather.visibility(p)))
            }
            .sorted { $0.0 < $1.0 }
        guard let change = main.first(where: { $0.0 > now && $0.0 <= now.addingTimeInterval(horizon) && $0.1 != current })
        else { return nil }
        return AviationTrend(category: change.1, at: change.0)
    }
}
