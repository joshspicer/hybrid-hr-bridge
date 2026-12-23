import Testing
import Foundation
@testable import hybridHRBridge

/// The face's second time zone (SecondZone → app.js zone_text).
struct SecondZoneTests {
    @Test func utcIsZ() {
        #expect(SecondZone.status("")["label"] as? String == "Z")
        #expect(SecondZone.label("") == "Z")
    }

    /// London on 2026-03-01: GMT now, BST (+3600) after the last Sunday of March, 01:00 UTC.
    @Test func londonCarriesItsNextChange() throws {
        let now = Date(timeIntervalSince1970: 1_772_323_200) // 2026-03-01 00:00 UTC
        let s = SecondZone.status("Europe/London", now: now)
        #expect(s["label"] as? String == "LON")
        #expect(s["offset"] as? Int == 0)
        #expect(s["until"] as? Int == 1_774_746_000) // 2026-03-29 01:00 UTC
        #expect(s["next"] as? Int == 3600)
    }

    @Test func labels() {
        #expect(SecondZone.label("Asia/Tokyo") == "TYO")
        #expect(SecondZone.label("America/Argentina/Buenos_Aires") == "BUE")
        #expect(SecondZone.label("Asia/Tokyo", custom: " home ") == "HOM")
        #expect(SecondZone.city("America/Los_Angeles") == "Los Angeles")
    }

    /// No DST: no change to carry.
    @Test func tokyoHasNoChange() {
        let s = SecondZone.status("Asia/Tokyo")
        #expect(s["offset"] as? Int == 32_400)
        #expect(s["until"] == nil)
    }

    @Test func pickerDetail() {
        let winter = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01
        #expect(SecondZone.detail("Europe/London", now: winter) == "Europe · UTC")
        #expect(SecondZone.detail("Asia/Tokyo", now: winter) == "Asia · UTC+9")
        #expect(SecondZone.detail("Asia/Kolkata", now: winter) == "Asia · UTC+5:30")
        #expect(SecondZone.detail("America/New_York", now: winter) == "America · UTC−5")
        #expect(SecondZone.popular.first == "Europe/Amsterdam")
    }
}
