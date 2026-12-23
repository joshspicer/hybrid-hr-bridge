import Foundation

/// The At a Glance face's scheduled pill texts (`config.pills`, apps/ataglance/README.md): per pill, a list
/// of (unix seconds, text) in time order. The face shows the last entry whose time has come, and "" hides
/// the pill, so countdowns, forecast trends and expiry happen on time with the phone away. Times are
/// derived from the data (a report, a forecast), never from "now", so the same data gives the same
/// schedule and `updateWatchFace` sends nothing new.
///
/// The watch can't measure text, so widths are estimated from glyph sizes measured on photos of the face
/// (2026-12-15, 13 ppem): most capitals and digits 7.3 px, M and W wider, spaces and dots narrow.
nonisolated enum FacePills {
    typealias Schedule = [(at: Int, text: String)]

    /// Text room inside the airport pill (150 − 2 × 6 padding, less 2) and the 84 px weather pills.
    static let wideRoom = 136.0, pillRoom = 70.0
    /// An airport report older than this shows "KPAE -" (METARs come hourly).
    static let reportMaxAge = 3300

    static func width(_ s: String) -> Double {
        s.reduce(0) { w, c in
            switch c {
            case " ", "°", "·", "I": w + 3.5
            case "/", "-", ">": w + 5
            case "M", "W": w + 9.5
            default: w + 7.3
            }
        }
    }

    /// As JSON for the face: [[unix seconds, text], …].
    static func json(_ s: Schedule) -> [[Any]] { s.map { [$0.at, $0.text] } }

    // MARK: Airport

    /// "VFR · BKN045 · 27008", with the forecast's next category change appended ("MVFR · OVC015 > IFR 15Z")
    /// until it happens, as many parts as fit: VFR drops the ceiling first (it rarely matters then),
    /// anything else the wind (the ceiling is why it isn't VFR); the trend goes after both. An old report
    /// reads "KPAE -" until a new one comes; no report, "NO DATA".
    static func airport(_ r: AviationReport?, id: String) -> Schedule {
        guard let r else { return [(0, "NO DATA")] }
        let observed = Int(r.observed.timeIntervalSince1970), stale = observed + reportMaxAge
        let wind = Runways.windText(r)
        var out: Schedule = []
        if let t = r.trend, Int(t.at.timeIntervalSince1970) < stale {
            out.append((0, airportLine(category: r.category, ceiling: r.ceilingText, wind: wind, trend: t.text)))
            out.append((Int(t.at.timeIntervalSince1970), airportLine(category: r.category, ceiling: r.ceilingText, wind: wind, trend: "")))
        } else {
            out.append((0, airportLine(category: r.category, ceiling: r.ceilingText, wind: wind, trend: "")))
        }
        out.append((stale, "\(id) -"))
        return out
    }

    static func airportLine(category: String, ceiling: String, wind: String, trend: String) -> String {
        let order = category == "VFR" ? [trend, wind, ceiling] : [trend, ceiling, wind]
        var keep = order.filter { !$0.isEmpty }
        func line() -> String {
            let parts = [category, ceiling, wind].filter { !$0.isEmpty && ($0 == category || keep.contains($0)) }
            let base = parts.joined(separator: " · ")
            return keep.contains(trend) && !trend.isEmpty ? base + " > " + trend : base
        }
        while !keep.isEmpty, width(line()) > wideRoom { keep.removeLast() }
        return line()
    }

    /// More Info: "KPAE · A2992 · 05/M02" (altimeter, temperature/dew point as a METAR writes them).
    static func airportMore(_ r: AviationReport?, id: String) -> Schedule {
        guard let r else { return [] }
        var parts = [id]
        if let a = r.altimeterText { parts.append(a) }
        if let t = r.temperatureText { parts.append(t) }
        return [(0, parts.joined(separator: " · ")), (Int(r.observed.timeIntervalSince1970) + reportMaxAge, "\(id) -")]
    }

    // MARK: Local weather

    /// Right of the hub: "43° CLOUDY", or "43°" if both don't fit, until `until` (then hidden: the phone
    /// has been away too long for it to be current).
    static func temperature(_ temp: String, sky: String, until: Int) -> Schedule {
        let both = sky.isEmpty ? temp : temp + " " + sky
        return [(0, width(both) <= pillRoom ? both : temp), (until, "")]
    }

    /// Left of the hub: for each spell of rain or snow, the time it starts ("RAIN 14:15"), then the time
    /// left in the event card's steps ("RAIN 2h", "RAIN 40m"; just "RAIN" with no end in the forecast), and
    /// "NO RAIN" after the last, until `until`. nil spells: not known, so nothing.
    static func rain(_ spells: [RainWindow]?, until: Int, clock: (Int) -> String) -> Schedule {
        guard let spells else { return [] }
        var out: Schedule = []
        var from = 0
        for w in spells {
            let start = Int(w.start.timeIntervalSince1970), word = w.snow ? "SNOW" : "RAIN"
            if start > from { out.append((from, "\(word) \(clock(start))")) }
            guard let end = w.end.map({ Int($0.timeIntervalSince1970) }) else {
                out.append((max(start, from), word))
                return out + [(until, "")]
            }
            var t = max(start, from)
            while t < end {
                out.append((t, "\(word) \(countdown(end - t))"))
                t += countdownChange(end - t)
            }
            from = end
        }
        out.append((from, "NO RAIN"))
        return out.filter { $0.at < until } + [(until, "")]
    }

    /// The face's event countdown steps (app.js `countdown`): whole hours rounded up, then 10 minutes.
    static func countdown(_ seconds: Int) -> String {
        let minutes = max(10, (seconds + 599) / 600 * 10)
        return seconds > 3600 ? "\((seconds + 3599) / 3600)h" : minutes >= 60 ? "1h" : "\(minutes)m"
    }

    /// Seconds until `countdown` changes.
    static func countdownChange(_ seconds: Int) -> Int {
        let step = seconds > 3600 ? 3600 : 600
        return seconds - ((seconds + step - 1) / step - 1) * step
    }

    // MARK: Date

    /// More Info on the date pill: "WK 51", the ISO week, changing each Monday (local) for three weeks.
    static func week(now: Date, calendar: Calendar) -> Schedule {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        guard let monday = iso.dateInterval(of: .weekOfYear, for: now)?.start else { return [] }
        return (0..<3).compactMap { k in
            iso.date(byAdding: .weekOfYear, value: k, to: monday).map {
                (k == 0 ? 0 : Int($0.timeIntervalSince1970), "WK \(iso.component(.weekOfYear, from: $0))")
            }
        }
    }
}
