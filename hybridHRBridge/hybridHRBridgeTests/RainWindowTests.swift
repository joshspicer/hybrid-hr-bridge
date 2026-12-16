import Foundation
import Testing
@testable import hybridHRBridge

/// The face's rain pill: when rain starts and stops in Open-Meteo's 15-minute precipitation.
struct RainWindowTests {
    let t0 = Date(timeIntervalSince1970: 1_797_400_800) // a slot boundary
    func slots(_ mm: [Double]) -> [(start: Date, mm: Double)] {
        mm.enumerated().map { (start: t0.addingTimeInterval(Double($0.offset) * 900), mm: $0.element) }
    }

    @Test func rainLaterThenStops() {
        let w = WeatherService.rainWindow(slots([0, 0, 0.4, 0.6, 0, 0, 0]), now: t0)
        #expect(w == RainWindow(start: t0.addingTimeInterval(1800), end: t0.addingTimeInterval(3600)))
    }

    @Test func oneDrySlotDoesNotEndAShower() {
        // Seen in a real response (Seattle, 2026-12-16): 0.4, 0.1, 0.6, then dry.
        let w = WeatherService.rainWindow(slots([0.6, 0.4, 0, 0.6, 0, 0]), now: t0.addingTimeInterval(60))
        #expect(w == RainWindow(start: t0, end: t0.addingTimeInterval(3600)))
    }

    @Test func stillRainingAtTheEndAndNoRain() {
        #expect(WeatherService.rainWindow(slots([0.2, 0.3, 0.5]), now: t0)?.end == nil)
        #expect(WeatherService.rainWindow(slots([0, 0.05, 0]), now: t0) == nil) // under 0.1 mm isn't rain
    }

    @Test func slotsAlreadyOverAreSkipped() {
        // Rain ended at t0 + 15 min; it's t0 + 20 min, so there's none ahead.
        #expect(WeatherService.rainWindow(slots([0.5, 0, 0, 0]), now: t0.addingTimeInterval(1200)) == nil)
    }
}
