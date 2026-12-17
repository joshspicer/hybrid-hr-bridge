import Foundation

/// Current conditions at one airport, from the aviationweather.gov Data API (no key needed):
///   GET https://aviationweather.gov/api/data/metar?ids=KPAE&format=json
/// Fields below are the ones seen in a real response (2026-12-15, KPAE):
///   icaoId, obsTime (unix s), fltCat ("VFR"/"MVFR"/"IFR"/"LIFR"), rawOb, wdir (degrees true or "VRB"),
///   wspd, wgst (kt), visib (statute miles, number or "10+"), clouds [{cover, base (ft AGL)}], altim (hPa:
///   1014), temp and dewp (°C, decimals: 3.3).
/// An unknown station answers HTTP 204 with no body.
struct AviationReport: Codable, Equatable, Sendable {
    var airport: String
    var observed: Date
    var category: String
    var raw: String
    var windDirection: Int?     // nil = variable or calm
    var windSpeed: Int?
    var windGust: Int?
    var visibility: Double?     // statute miles (10+ → 10)
    var ceiling: Int?           // lowest BKN/OVC/OVX layer, ft AGL; nil = none
    var ceilingCover: String?   // that layer's cover ("BKN", "OVC", "OVX" = sky obscured)
    var fetched: Date
    var altimeter: Double?      // hPa
    var temperature: Double?    // °C
    var dewpoint: Double?       // °C
    var trend: AviationTrend?   // the TAF's next category change (AviationForecast)

    /// "A2994": the altimeter setting in inches of mercury, as US METARs write it.
    var altimeterText: String? { altimeter.map { String(format: "A%04d", Int(($0 * 0.0295300 * 100).rounded())) } }
    /// "05/M02": temperature and dew point in whole °C, M for minus, as a METAR writes them.
    var temperatureText: String? {
        func c(_ v: Double) -> String { let r = Int(v.rounded()); return (r < 0 ? "M" : "") + String(format: "%02d", abs(r)) }
        guard let temperature else { return nil }
        return c(temperature) + "/" + (dewpoint.map(c) ?? "")
    }

    /// What the watchface needs to ask for new reports on time (the text is in `FacePills.airport`).
    var watchJSON: [String: Any] { ["apt": airport, "obs": Int(observed.timeIntervalSince1970)] }

    /// The ceiling as a METAR writes it ("OVC008"; an obscured sky is "VV002"), or with no ceiling the
    /// visibility when that's what keeps the airport below VFR ("2SM", "1/2SM"). Empty otherwise.
    var ceilingText: String {
        if let ceiling {
            let cover = ceilingCover == "OVX" ? "VV" : ceilingCover ?? "CIG" // CIG: saved before covers were kept
            return cover + String(format: "%03d", ceiling / 100)
        }
        if category != "VFR", let visibility, visibility <= 5 { return Self.visibilityText(visibility) + "SM" }
        return ""
    }

    /// Statute miles as a METAR writes them: quarters below 3 ("1 1/2"), whole miles above, "M1/4" below ¼.
    static func visibilityText(_ miles: Double) -> String {
        if miles < 0.25 { return "M1/4" }
        let quarters = miles < 3 ? Int((miles * 4).rounded(.down)) : Int(miles.rounded(.down)) * 4
        let whole = quarters / 4, part = ["", "1/4", "1/2", "3/4"][quarters % 4]
        return whole == 0 ? part : part.isEmpty ? "\(whole)" : "\(whole) \(part)"
    }
}

enum AviationWeather {
    enum Failure: LocalizedError {
        case noReport(String)
        case badResponse(Int)
        var errorDescription: String? {
            switch self {
            case .noReport(let id): "No current report for \(id)"
            case .badResponse(let code): "aviationweather.gov answered HTTP \(code)"
            }
        }
    }

    /// ICAO identifiers are 4 letters or digits ("KPAE", "CYVR"). A 3-letter US identifier ("PAE") gets the K.
    static func normalized(_ airport: String) -> String? {
        var id = airport.trimmingCharacters(in: .whitespaces).uppercased()
        guard id.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        if id.count == 3, id.allSatisfy(\.isLetter) { id = "K" + id }
        return id.count == 4 ? id : nil
    }

    static func fetch(_ airport: String) async throws -> AviationReport {
        var c = URLComponents(string: "https://aviationweather.gov/api/data/metar")!
        c.queryItems = [URLQueryItem(name: "ids", value: airport), URLQueryItem(name: "format", value: "json")]
        var request = URLRequest(url: c.url!, timeoutInterval: 20)
        request.setValue("HybridHRBridge/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 204 || data.isEmpty { throw Failure.noReport(airport) }
        guard status == 200 else { throw Failure.badResponse(status) }
        guard let first = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]])?.first else {
            throw Failure.noReport(airport)
        }
        return parse(first, fetched: Date())
    }

    /// The lowest BKN/OVC/OVX layer of a METAR's or TAF period's `clouds`.
    static func ceilingLayer(_ m: [String: Any]) -> [String: Any]? {
        ((m["clouds"] as? [[String: Any]]) ?? [])
            .filter { ["BKN", "OVC", "OVX"].contains($0["cover"] as? String ?? "") && $0["base"] is NSNumber }
            .min { ($0["base"] as! NSNumber).intValue < ($1["base"] as! NSNumber).intValue }
    }

    /// `visib`: a number, or "10+" / "6+" (METAR / TAF).
    static func visibility(_ m: [String: Any]) -> Double? {
        (m["visib"] as? NSNumber)?.doubleValue
            ?? (m["visib"] as? String).flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "+"))) }
    }

    static func parse(_ m: [String: Any], fetched: Date) -> AviationReport {
        func int(_ key: String) -> Int? { (m[key] as? NSNumber)?.intValue }
        let layer = ceilingLayer(m)
        let ceiling = (layer?["base"] as? NSNumber)?.intValue
        let visibility = visibility(m)
        let category = (m["fltCat"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? flightCategory(ceiling: ceiling, visibility: visibility)
        return AviationReport(
            airport: m["icaoId"] as? String ?? "",
            observed: Date(timeIntervalSince1970: (m["obsTime"] as? NSNumber)?.doubleValue ?? fetched.timeIntervalSince1970),
            category: category, raw: m["rawOb"] as? String ?? "",
            windDirection: int("wdir"), windSpeed: int("wspd"), windGust: int("wgst"),
            visibility: visibility, ceiling: ceiling, ceilingCover: layer?["cover"] as? String, fetched: fetched,
            altimeter: (m["altim"] as? NSNumber)?.doubleValue, temperature: (m["temp"] as? NSNumber)?.doubleValue,
            dewpoint: (m["dewp"] as? NSNumber)?.doubleValue)
    }

    /// Flight categories as aviationweather.gov defines them, used only if the API leaves fltCat out:
    /// LIFR ceiling < 500 ft or visibility < 1 SM; IFR < 1000 / < 3; MVFR ≤ 3000 / ≤ 5; else VFR.
    static func flightCategory(ceiling: Int?, visibility: Double?) -> String {
        let c = ceiling ?? .max, v = visibility ?? 10
        if c < 500 || v < 1 { return "LIFR" }
        if c < 1000 || v < 3 { return "IFR" }
        if c <= 3000 || v <= 5 { return "MVFR" }
        return "VFR"
    }
}
