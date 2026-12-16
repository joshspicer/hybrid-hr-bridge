import Foundation
import Testing
@testable import hybridHRBridge

/// Built from a real aviationweather.gov response (KPAE, 2026-12-15 00:53Z).
struct AviationWeatherTests {
    static let captured = """
    {"icaoId":"KPAE","obsTime":1797295980,"wdir":160,"wspd":14,"wgst":21,"visib":"10+",
     "rawOb":"METAR KPAE 150053Z 16014G21KT 10SM BKN007 OVC016 09/08 A2999 RMK AO2 SLP157 T00940083",
     "clouds":[{"cover":"BKN","base":700},{"cover":"OVC","base":1600}],"fltCat":"IFR"}
    """

    @Test func parsesARealReport() throws {
        let json = try #require(JSONSerialization.jsonObject(with: Data(Self.captured.utf8)) as? [String: Any])
        let r = AviationWeather.parse(json, fetched: Date())
        #expect(r.airport == "KPAE")
        #expect(r.category == "IFR")
        #expect(r.ceiling == 700) // lowest broken or overcast layer
        #expect(r.visibility == 10)
        #expect(r.windDirection == 160 && r.windSpeed == 14 && r.windGust == 21)
        #expect(r.observed == Date(timeIntervalSince1970: 1_797_295_980))
        #expect(r.watchJSON(runways: [])["cat"] as? String == "IFR")
        #expect(r.watchJSON(runways: [])["ceil"] as? String == "BKN007")
    }

    /// The face's ceiling slot: the METAR layer, or the visibility when that alone keeps it below VFR.
    @Test func ceilingText() {
        func report(_ cat: String, _ clouds: [[String: Any]], visib: Any = "10+") -> AviationReport {
            AviationWeather.parse(["icaoId": "KPAE", "obsTime": 1, "fltCat": cat, "visib": visib, "clouds": clouds], fetched: Date())
        }
        #expect(report("MVFR", [["cover": "FEW", "base": 800], ["cover": "OVC", "base": 1500]]).ceilingText == "OVC015")
        #expect(report("LIFR", [["cover": "OVX", "base": 200]], visib: 0.25).ceilingText == "VV002")
        #expect(report("VFR", [["cover": "SCT", "base": 4000]]).ceilingText == "")
        #expect(report("IFR", [], visib: 2).ceilingText == "2SM")
        #expect(report("LIFR", [], visib: 0.5).ceilingText == "1/2SM")
        #expect(AviationReport.visibilityText(1.5) == "1 1/2")
        #expect(AviationReport.visibilityText(0.1) == "M1/4")
        #expect(AviationReport.visibilityText(4) == "4")
    }

    @Test func variableWindAndNoCategory() throws {
        let json: [String: Any] = ["icaoId": "KSEA", "obsTime": 1, "wdir": "VRB", "wspd": 3, "visib": 4,
                                   "clouds": [["cover": "SCT", "base": 2000], ["cover": "OVC", "base": 3500]]]
        let r = AviationWeather.parse(json, fetched: Date())
        #expect(r.windDirection == nil)
        #expect(r.ceiling == 3500)
        #expect(r.category == "MVFR") // computed: visibility 4 SM
    }

    @Test func categoryRules() {
        #expect(AviationWeather.flightCategory(ceiling: nil, visibility: 10) == "VFR")
        #expect(AviationWeather.flightCategory(ceiling: 3000, visibility: 10) == "MVFR")
        #expect(AviationWeather.flightCategory(ceiling: 999, visibility: 10) == "IFR")
        #expect(AviationWeather.flightCategory(ceiling: 2000, visibility: 0.5) == "LIFR")
    }

    /// KPAE's runways as aviationweather.gov returned them (2026-12-14).
    static let kpaeRunways: [[String: Any]] = [["id": "16L/34R", "dimension": "3004x75", "surface": "A", "alignment": 180],
                                               ["id": "16R/34L", "dimension": "9010x150", "surface": "A", "alignment": 179],
                                               ["id": "H1", "dimension": "60x60", "surface": "C", "alignment": "-"]]

    @Test func runwayEndsAndBestRunway() throws {
        let ends = Runways.parse(Self.kpaeRunways)
        #expect(ends.map(\.name) == ["16L", "34R", "16R", "34L"]) // the helipad is skipped
        #expect(ends.first { $0.name == "34L" }?.heading == 359)
        let json = try #require(JSONSerialization.jsonObject(with: Data(Self.captured.utf8)) as? [String: Any])
        let report = AviationWeather.parse(json, fetched: Date()) // 160° at 14 kt, gusting 21
        let w = try #require(Runways.best(for: report, on: ends))
        #expect(w.end == "16R")            // 16L and 16R are parallel: the longer wins
        #expect(w.headwind == 13)          // 14 cos 19°
        #expect(w.crosswind == 5)          // 14 sin 19°
        #expect(w.gustCrosswind == 7)      // 21 sin 19°
        #expect(w.watchText == "16R X5G7")
        #expect(Runways.windText(report) == "16014G21")
        #expect(report.watchJSON(runways: ends)["xw"] as? String == "16R X5G7")
    }

    @Test func windFromTheNorthPicks34() throws {
        let ends = Runways.parse(Self.kpaeRunways)
        var r = AviationWeather.parse(["icaoId": "KPAE", "obsTime": 1, "wdir": 330, "wspd": 10], fetched: Date())
        #expect(Runways.best(for: r, on: ends)?.end == "34L")
        #expect(Runways.best(for: r, on: ends)?.crosswind == 5) // 10 sin 29°
        r.windDirection = nil // variable: no best runway
        #expect(Runways.best(for: r, on: ends) == nil)
        #expect(Runways.windText(r) == "VRB10")
        r.windSpeed = 0
        #expect(Runways.windText(r) == "CALM")
    }

    @Test func airportIdentifiers() {
        #expect(AviationWeather.normalized(" kpae ") == "KPAE")
        #expect(AviationWeather.normalized("PAE") == "KPAE")
        #expect(AviationWeather.normalized("CYVR") == "CYVR")
        #expect(AviationWeather.normalized("KP-E") == nil)
        #expect(AviationWeather.normalized("KPAEX") == nil)
    }
}
