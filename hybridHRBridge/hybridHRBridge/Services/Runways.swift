import Foundation

/// An airport's runways, from the aviationweather.gov Data API:
///   GET https://aviationweather.gov/api/data/airport?ids=KPAE&format=json
/// Seen in a real response (2026-12-14, KPAE): "runways": [{"id": "16L/34R", "dimension": "3004x75",
/// "surface": "A", "alignment": 180}, {"id": "16R/34L", "dimension": "9010x150", "alignment": 179}].
/// `alignment` is a true heading (runway 16 at KPAE, magnetic variation 16° E, reads 179–180), the same
/// reference as METAR winds, so the two compare directly.
struct RunwayEnd: Codable, Equatable, Sendable {
    var name: String    // "16R"
    var heading: Int    // degrees true
    var length: Int     // feet, 0 if unknown
}

struct AirportRunways: Codable, Equatable, Sendable {
    var airport: String
    var ends: [RunwayEnd]
}

/// The runway end with the most headwind, and the wind's components along and across it (knots).
struct RunwayWind: Equatable, Sendable {
    var end: String
    var headwind: Int
    var crosswind: Int
    var gustCrosswind: Int?

    /// "16R X4", or "16R X4G7" when the gust's crosswind is higher.
    var watchText: String {
        var s = "\(end) X\(crosswind)"
        if let g = gustCrosswind, g > crosswind { s += "G\(g)" }
        return s
    }
}

enum Runways {
    static func fetch(_ airport: String) async throws -> AirportRunways {
        var c = URLComponents(string: "https://aviationweather.gov/api/data/airport")!
        c.queryItems = [URLQueryItem(name: "ids", value: airport), URLQueryItem(name: "format", value: "json")]
        var request = URLRequest(url: c.url!, timeoutInterval: 20)
        request.setValue("HybridHRBridge/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, !data.isEmpty,
              let first = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]])?.first else {
            return AirportRunways(airport: airport, ends: [])
        }
        return AirportRunways(airport: airport, ends: parse(first["runways"] as? [[String: Any]] ?? []))
    }

    /// Both ends of each runway. Helipads and runways without a heading are skipped.
    static func parse(_ runways: [[String: Any]]) -> [RunwayEnd] {
        runways.flatMap { r -> [RunwayEnd] in
            guard let id = r["id"] as? String, let alignment = (r["alignment"] as? NSNumber)?.intValue
                    ?? (r["alignment"] as? String).flatMap({ Int($0) }) else { return [] }
            let length = (r["dimension"] as? String)?.split(separator: "x").first.flatMap { Int($0) } ?? 0
            return id.split(separator: "/").compactMap { end -> RunwayEnd? in
                guard let number = Int(end.prefix { $0.isNumber }), (1...36).contains(number) else { return nil }
                // The alignment is given for one end; pick whichever of it and its reciprocal is nearer
                // the end's number (a runway's number is its magnetic heading ÷ 10, so within ~30°).
                let reciprocal = (alignment + 180) % 360
                let heading = angle(alignment, number * 10) <= angle(reciprocal, number * 10) ? alignment : reciprocal
                return RunwayEnd(name: String(end), heading: heading, length: length)
            }
        }
    }

    /// The end most into the wind; between ends equally aligned (parallels), the longer.
    /// nil for calm or variable wind, or no runways.
    static func best(for report: AviationReport, on ends: [RunwayEnd]) -> RunwayWind? {
        guard let direction = report.windDirection, let speed = report.windSpeed, speed > 0, !ends.isEmpty else { return nil }
        func components(_ e: RunwayEnd, _ kt: Int) -> (head: Double, cross: Double) {
            let a = Double(direction - e.heading) * .pi / 180
            return (Double(kt) * cos(a), abs(Double(kt) * sin(a)))
        }
        let best = ends.max { a, b in
            let ha = components(a, speed).head, hb = components(b, speed).head
            return abs(ha - hb) < 0.5 ? a.length < b.length : ha < hb
        }!
        let c = components(best, speed)
        return RunwayWind(end: best.name, headwind: Int(c.head.rounded()), crosswind: Int(c.cross.rounded()),
                          gustCrosswind: report.windGust.map { Int(components(best, $0).cross.rounded()) })
    }

    /// METAR-style wind for the watch: "17012G21", "VRB03", "CALM".
    static func windText(_ r: AviationReport) -> String {
        guard let speed = r.windSpeed else { return "" }
        if speed == 0 { return "CALM" }
        let dir = r.windDirection.map { String(format: "%03d", $0) } ?? "VRB"
        return dir + String(format: "%02d", speed) + (r.windGust.map { "G\($0)" } ?? "")
    }

    private static func angle(_ a: Int, _ b: Int) -> Int { let d = abs(a - b) % 360; return min(d, 360 - d) }
}
