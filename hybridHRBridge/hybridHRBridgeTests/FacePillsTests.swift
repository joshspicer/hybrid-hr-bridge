import Foundation
import Testing
@testable import hybridHRBridge

/// At a Glance's scheduled pill texts (Services/FacePills.swift). The airport cases are the ones the face
/// tested before the text moved to the phone (widths measured on the watch, 2026-12-15).
struct FacePillsTests {
    @Test func airportLineFitsThePill() {
        #expect(FacePills.airportLine(category: "VFR", ceiling: "BKN045", wind: "27008", trend: "") == "VFR · BKN045 · 27008")
        #expect(FacePills.airportLine(category: "MVFR", ceiling: "OVC015", wind: "18012", trend: "") == "MVFR · OVC015 · 18012")
        // Too long: VFR drops the ceiling first, anything else the wind.
        #expect(FacePills.airportLine(category: "VFR", ceiling: "BKN045", wind: "27015G25", trend: "") == "VFR · 27015G25")
        #expect(FacePills.airportLine(category: "IFR", ceiling: "OVC008", wind: "16014G21", trend: "") == "IFR · OVC008")
        #expect(FacePills.airportLine(category: "VFR", ceiling: "", wind: "VRB03", trend: "") == "VFR · VRB03")
    }

    @Test func trendComesAfterTheCategory() {
        // The trend outranks the ceiling and wind: "MVFR · OVC015 > IFR 15Z" is ~141 px, over the 136.
        #expect(FacePills.airportLine(category: "MVFR", ceiling: "OVC015", wind: "18012", trend: "IFR 15Z") == "MVFR > IFR 15Z")
        #expect(FacePills.airportLine(category: "VFR", ceiling: "BKN045", wind: "27008", trend: "MVFR 0230Z") == "VFR > MVFR 0230Z")
        #expect(FacePills.airportLine(category: "IFR", ceiling: "OVC008", wind: "", trend: "VFR 18Z") == "IFR · OVC008 > VFR 18Z")
    }

    @Test func airportScheduleDropsTheTrendThenGoesStale() {
        var r = AviationWeather.parse(["icaoId": "KPAE", "obsTime": 1_000_000, "fltCat": "MVFR", "wdir": 180, "wspd": 12,
                                       "clouds": [["cover": "OVC", "base": 1500]]], fetched: Date())
        r.trend = AviationTrend(category: "IFR", at: Date(timeIntervalSince1970: 1_000_800)) // 14:00Z
        let s = FacePills.airport(r, id: "KPAE")
        #expect(s.map(\.at) == [0, 1_000_800, 1_003_300])
        #expect(s.map(\.text) == ["MVFR > IFR 14Z", "MVFR · OVC015 · 18012", "KPAE -"])
        #expect(FacePills.airport(nil, id: "KXXX").map(\.text) == ["NO DATA"])
    }

    @Test func tafTrendFromARealForecast() throws {
        // KPAE, 2026-12-16 23:37Z: OVC020 (MVFR), FM0200 BKN025, FM0600 SCT007 OVC020, FM0900 SCT015 OVC030,
        // FM1700 OVC020 — all MVFR, so no trend; with VFR now, the first change is the base period's MVFR.
        func p(_ from: Int, _ change: String?, _ clouds: [[String: Any]], visib: Any = "6+") -> [String: Any] {
            var m: [String: Any] = ["timeFrom": from, "visib": visib, "clouds": clouds]
            if let change { m["fcstChange"] = change }
            return m
        }
        let periods = [p(1_797_465_600, nil, [["cover": "OVC", "base": 2000]], visib: 6),
                       p(1_797_472_800, "FM", [["cover": "BKN", "base": 2500], ["cover": "OVC", "base": 3500]]),
                       p(1_797_487_200, "FM", [["cover": "SCT", "base": 700], ["cover": "OVC", "base": 2000]]),
                       p(1_797_490_000, "TEMPO", [["cover": "OVC", "base": 600]])]
        let before = Date(timeIntervalSince1970: 1_797_465_000)
        #expect(AviationForecast.trend(periods, current: "MVFR", now: before) == nil)
        #expect(AviationForecast.trend(periods, current: "VFR", now: before)?.text == "MVFR 00Z")
        // TEMPO groups don't count, and nothing beyond 6 hours does.
        #expect(AviationForecast.trend(periods, current: "MVFR", now: Date(timeIntervalSince1970: 1_797_473_000)) == nil)
    }

    @Test func altimeterAndTemperatures() {
        let r = AviationWeather.parse(["icaoId": "KPAE", "obsTime": 1, "altim": 1014, "temp": 5, "dewp": -2.4], fetched: Date())
        #expect(r.altimeterText == "A2994")
        #expect(r.temperatureText == "05/M02")
        #expect(FacePills.airportMore(r, id: "KPAE").first?.text == "KPAE · A2994 · 05/M02")
    }

    @Test func temperatureDropsTheSkyWhenItDoesNotFit() {
        #expect(FacePills.temperature("43°", sky: "CLOUDY", until: 9).map(\.text) == ["43° CLOUDY", ""])
        #expect(FacePills.temperature("31°", sky: "PT CLDY", until: 9).first?.text == "31° PT CLDY")
        #expect(FacePills.temperature("-12°", sky: "PT CLDY", until: 9).first?.text == "-12°")
    }

    @Test func rainSchedule() {
        let t = 1_800_000_000
        func d(_ s: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(t + s)) }
        let spells = [RainWindow(start: d(1800), end: d(1800 + 2 * 3600 + 900)),
                      RainWindow(start: d(5 * 3600), end: nil, snow: true)]
        let s = FacePills.rain(spells, until: t + 8 * 3600) { "T\($0 - t)" }
        #expect(s.first?.text == "RAIN T1800")
        #expect(s.map(\.text).contains("RAIN 3h") && s.map(\.text).contains("RAIN 10m"))
        #expect(s.contains { $0.at == t + 1800 + 2 * 3600 + 900 - 600 && $0.text == "RAIN 10m" })
        #expect(s.contains { $0.at == t + 2 * 3600 + 2700 && $0.text == "SNOW T18000" }) // straight after the rain
        #expect(s.suffix(2).map(\.text) == ["SNOW", ""])
        #expect(FacePills.rain([], until: t) { _ in "" }.map(\.text) == ["NO RAIN", ""])
        #expect(FacePills.rain(nil, until: t) { _ in "" }.isEmpty) // not known: no pill
    }

    @Test func countdownMatchesTheFace() {
        #expect(FacePills.countdown(7200 + 1) == "3h")
        #expect(FacePills.countdown(3600) == "1h")
        #expect(FacePills.countdown(3000) == "50m")
        #expect(FacePills.countdown(60) == "10m")
        #expect(FacePills.countdownChange(7201) == 1)
        #expect(FacePills.countdownChange(3000) == 600)
    }

    @Test func weekNumbers() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = Date(timeIntervalSince1970: 1_797_400_800) // Tue 2026-12-15 22:00 PST
        let s = FacePills.week(now: now, calendar: cal)
        #expect(s.map(\.text) == ["WK 51", "WK 52", "WK 53"])
        #expect(s[1].at == 1_797_840_000) // Mon 2026-12-21 00:00 PST
    }
}
