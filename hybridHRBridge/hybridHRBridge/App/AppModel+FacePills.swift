import Foundation
import FossilKit

/// What At a Glance shows in its pills and, with no event left today, its card: built here as schedules
/// (`FacePills`) so the face changes them on time by itself. apps/ataglance/README.md has the format.
extension AppModel {
    /// 14:30 or 2:30, as the phone shows times.
    var faceHour24: Bool { !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a") }

    /// The face's `pills`: each key's schedule, and "<key>2" for More Info. Missing keys hide the pill.
    func facePills() -> [String: Any] {
        var pills: [String: FacePills.Schedule] = ["date2": FacePills.week(now: Date(), calendar: .current)]
        let a = settings.aviation
        if a.enabled, let id = AviationWeather.normalized(a.airport) {
            pills["wx"] = FacePills.airport(aviationReport(for: id), id: id)
            pills["wx2"] = FacePills.airportMore(aviationReport(for: id), id: id)
        }
        let weather = services.weather
        if settings.weatherEnabled, let report = weather.lastReport, let at = weather.lastFetched {
            // Hidden two to four hours after the fetch (2-hour steps, so this changes at most that often):
            // past that the phone has been away too long for the weather to be current.
            let step = 7200, until = Int(at.timeIntervalSince1970) / step * step + 2 * step
            pills["temp"] = FacePills.temperature("\(report.temperature)°", sky: weather.lastSky, until: until)
            pills["temp2"] = [(0, "H\(report.high) L\(report.low)"), (until, "")]
            pills["rain"] = FacePills.rain(weather.lastRain, until: until) { faceClock($0) }
            pills["rain2"] = [(0, "RAIN \(report.rainChance)%"), (until, "")]
        }
        return pills.mapValues(FacePills.json)
    }

    /// The face's `sun`: sunrises and sunsets as events ({start, title}) for its card, today's included
    /// (the face skips past ones, and the same fetch gives the same list, so nothing is resent).
    func faceSunEvents() -> [[String: Any]] {
        guard settings.weatherEnabled else { return [] }
        return services.weather.lastSun.prefix(8).map {
            ["start": Int($0.at.timeIntervalSince1970), "title": $0.sunrise ? "Sunrise" : "Sunset"]
        }
    }

    /// "14:15", or "2:15" with a 12-hour clock: the local time of unix seconds `t`, as the face writes it.
    func faceClock(_ t: Int) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(t)))
        let h = c.hour ?? 0, m = c.minute ?? 0
        return faceHour24 ? String(format: "%02d:%02d", h, m) : "\((h + 11) % 12 + 1):" + String(format: "%02d", m)
    }
}
