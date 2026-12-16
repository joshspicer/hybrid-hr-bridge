import Foundation
import Testing
@testable import hybridHRBridge

/// The face's left weather pill: spells of rain or snow in Open-Meteo's 15-minute forecast.
struct RainWindowTests {
    let t0 = Date(timeIntervalSince1970: 1_797_400_800) // a slot boundary
    func at(_ slot: Int) -> Date { t0.addingTimeInterval(Double(slot) * 900) }
    func slots(_ mm: [Double], snow: [Double] = []) -> [RainSlot] {
        mm.indices.map { RainSlot(start: at($0), mm: mm[$0], snowCm: $0 < snow.count ? snow[$0] : 0) }
    }

    @Test func rainLaterThenStops() {
        let w = WeatherService.rainWindows(slots([0, 0, 0.4, 0.6, 0, 0, 0]), now: t0)
        #expect(w == [RainWindow(start: at(2), end: at(4))])
    }

    @Test func oneDrySlotDoesNotEndAShower() {
        // Seen in a real response (Seattle, 2026-12-16): 0.4, 0.1, 0.6, then dry.
        let w = WeatherService.rainWindows(slots([0.6, 0.4, 0, 0.6, 0, 0]), now: t0.addingTimeInterval(60))
        #expect(w == [RainWindow(start: t0, end: at(4))])
    }

    @Test func laterShowersComeToo() {
        // Three spells; the face moves on to the next once one ends, without the phone.
        let w = WeatherService.rainWindows(slots([0.5, 0, 0, 0.3, 0, 0, 0.2, 0, 0, 0.9, 0, 0]), now: t0)
        #expect(w.map(\.start) == [t0, at(3), at(6)]) // at most three
        #expect(w.map(\.end) == [at(1), at(4), at(7)])
    }

    @Test func stillFallingAtTheEndAndNone() {
        #expect(WeatherService.rainWindows(slots([0, 0.2, 0.3, 0.5]), now: t0) == [RainWindow(start: at(1), end: nil)])
        #expect(WeatherService.rainWindows(slots([0, 0.05, 0]), now: t0).isEmpty) // under 0.1 mm isn't rain
    }

    @Test func snow() {
        // All snow: about 0.7 cm per mm. Mostly rain with a little wet snow: rain.
        #expect(WeatherService.rainWindows(slots([0.4, 0.4, 0, 0], snow: [0.28, 0.28]), now: t0).first?.snow == true)
        #expect(WeatherService.rainWindows(slots([0.9, 0.9, 0, 0], snow: [0.1, 0]), now: t0).first?.snow == false)
    }

    @Test func slotsAlreadyOverAreSkipped() {
        // Rain ended at t0 + 15 min; it's t0 + 20 min, so there's none ahead.
        #expect(WeatherService.rainWindows(slots([0.5, 0, 0, 0]), now: t0.addingTimeInterval(1200)).isEmpty)
    }

    @Test func skyWordsFitThePill() {
        #expect(WeatherService.watchText(wmo: 2) == "PT CLDY")
        #expect(WeatherService.watchText(wmo: 81) == "RAIN")
        #expect(WeatherService.watchText(wmo: 99) == "STORM")
        #expect(WeatherService.watchText(wmo: 7) == "")
    }
}
