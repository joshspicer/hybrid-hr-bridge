import Foundation
import CoreLocation
import FossilKit

/// Weather for the watch's weather app and complications.
/// Uses Open-Meteo (free, no API key). Coordinates are rounded to 2 decimals (~1 km) before leaving the phone.
@MainActor
final class WeatherService: NSObject, CLLocationManagerDelegate {
    var useFahrenheit = false
    private let manager = CLLocationManager()
    private var locationWaiters: [CheckedContinuation<CLLocation?, Never>] = []
    private var cached: (report: WeatherReport, at: Date)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
    }

    var authorizationStatus: CLAuthorizationStatus { manager.authorizationStatus }
    /// The last report fetched, without fetching (for the watchface's temperature pill).
    var lastReport: WeatherReport? { cached?.report }
    /// When the last report was fetched.
    var lastFetched: Date? { cached?.at }
    /// Rain and snow in the next 12 hours, from the last fetch (the watchface's left pill). nil: unknown
    /// (no 15-minute forecast came); empty: none.
    private(set) var lastRain: [RainWindow]?
    /// The current sky in a word or two for the watchface ("PT CLDY"; `watchText`).
    private(set) var lastSky = ""
    /// Sunrises and sunsets from the last fetch, today and the next three days (the face's card).
    private(set) var lastSun: [SunEvent] = []

    func requestPermission() { manager.requestWhenInUseAuthorization() }

    /// Current report, cached for 30 minutes unless `refresh`.
    func currentReport(refresh: Bool = false) async -> WeatherReport? {
        if !refresh, let cached, Date().timeIntervalSince(cached.at) < 1800 { return cached.report }
        guard let location = await currentLocation() else { return cached?.report }
        do {
            let (report, rain, sky, sun) = try await fetch(location)
            cached = (report, Date())
            lastRain = rain
            lastSky = sky
            lastSun = sun
            return report
        } catch {
            log.warning("Weather", "fetch failed: \(error.localizedDescription)")
            return cached?.report
        }
    }

    private func currentLocation() async -> CLLocation? {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: return nil
        default: break
        }
        if let loc = manager.location, Date().timeIntervalSince(loc.timestamp) < 3600 { return loc }
        return await withCheckedContinuation { c in
            locationWaiters.append(c)
            manager.requestLocation()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        Task { @MainActor in self.resolve(loc) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.resolve(nil) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if manager.authorizationStatus == .denied { self.resolve(nil) }
        }
    }

    private func resolve(_ location: CLLocation?) {
        let waiters = locationWaiters
        locationWaiters.removeAll()
        waiters.forEach { $0.resume(returning: location) }
    }

    // MARK: Open-Meteo

    private struct Response: Decodable {
        struct Current: Decodable { let temperature_2m: Double; let weather_code: Int; let is_day: Int; let uv_index: Double? }
        struct Daily: Decodable {
            let time: [String]; let weather_code: [Int]
            let temperature_2m_max: [Double]; let temperature_2m_min: [Double]
            let precipitation_probability_max: [Int?]?
            let sunrise: [String]?, sunset: [String]?   // local times, "2026-12-16T07:55"
        }
        struct Minutely: Decodable { let time: [String]; let precipitation: [Double?]; let snowfall: [Double?]? }
        let current: Current
        let daily: Daily
        let minutely_15: Minutely?    // 15-minute slots from the current one, local times ("2026-12-16T14:15")
        let utc_offset_seconds: Int?
    }

    private func fetch(_ location: CLLocation) async throws -> (WeatherReport, [RainWindow]?, String, [SunEvent]) {
        let lat = (location.coordinate.latitude * 100).rounded() / 100
        let lon = (location.coordinate.longitude * 100).rounded() / 100
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: "\(lat)"), .init(name: "longitude", value: "\(lon)"),
            .init(name: "current", value: "temperature_2m,weather_code,is_day,uv_index"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset"),
            .init(name: "minutely_15", value: "precipitation,snowfall"), .init(name: "forecast_minutely_15", value: "48"),
            .init(name: "timezone", value: "auto"), .init(name: "forecast_days", value: "4"),
            .init(name: "temperature_unit", value: useFahrenheit ? "fahrenheit" : "celsius"),
        ]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        let r = try JSONDecoder().decode(Response.self, from: data)
        let city = (try? await CLGeocoder().reverseGeocodeLocation(location).first?.locality) ?? "Here"
        let isNight = r.current.is_day == 0
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_US_POSIX")
        weekday.dateFormat = "EEE"
        let forecast: [WeatherReport.Day] = r.daily.time.indices.dropFirst().prefix(3).map { i in
            let name = dayFormatter.date(from: r.daily.time[i]).map { weekday.string(from: $0) } ?? "?"
            return .init(weekday: name, condition: Self.condition(wmo: r.daily.weather_code[i], night: false),
                         high: Int(r.daily.temperature_2m_max[i].rounded()), low: Int(r.daily.temperature_2m_min[i].rounded()))
        }
        let condition = Self.condition(wmo: r.current.weather_code, night: isNight)
        let slotTime = DateFormatter()
        slotTime.locale = Locale(identifier: "en_US_POSIX")
        slotTime.timeZone = TimeZone(secondsFromGMT: r.utc_offset_seconds ?? 0)
        slotTime.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let slots: [RainSlot]? = r.minutely_15.map { m in
            m.time.indices.compactMap { i in
                slotTime.date(from: m.time[i]).map {
                    RainSlot(start: $0, mm: (i < m.precipitation.count ? m.precipitation[i] : nil) ?? 0,
                             snowCm: (m.snowfall.flatMap { i < $0.count ? $0[i] : nil }) ?? 0)
                }
            }
        }
        let report = WeatherReport(
            location: city, temperature: Int(r.current.temperature_2m.rounded()),
            high: Int((r.daily.temperature_2m_max.first ?? r.current.temperature_2m).rounded()),
            low: Int((r.daily.temperature_2m_min.first ?? r.current.temperature_2m).rounded()),
            condition: condition, conditionText: Self.text(wmo: r.current.weather_code),
            rainChance: (r.daily.precipitation_probability_max?.first ?? nil) ?? 0,
            uvIndex: Int((r.current.uv_index ?? 0).rounded()), celsius: !useFahrenheit, forecast: forecast)
        let sun = (zip(r.daily.sunrise ?? [], r.daily.sunset ?? [])).flatMap { rise, set in
            [slotTime.date(from: rise).map { SunEvent(at: $0, sunrise: true) }, slotTime.date(from: set).map { SunEvent(at: $0, sunrise: false) }]
        }.compactMap { $0 }
        return (report, slots.map { Self.rainWindows($0, now: Date()) }, Self.watchText(wmo: r.current.weather_code), sun)
    }

    /// The first `limit` spells of rain or snow in Open-Meteo's 15-minute forecast (`minutely_15`,
    /// checked against the live API 2026-12-16: precipitation in mm, snowfall in cm). A slot with 0.1 mm or
    /// more (the API's smallest step) is wet; a spell ends at the first dry half hour, so one dry slot in a
    /// shower doesn't end it. `end` nil: still falling when the forecast ends. Snow: its snowfall is at least
    /// a third of the water (Open-Meteo gives about 0.7 cm of snow per mm when it's all snow).
    nonisolated static func rainWindows(_ slots: [RainSlot], now: Date, limit: Int = 3) -> [RainWindow] {
        let ahead = slots.filter { $0.start.addingTimeInterval(900) > now }
        var out: [RainWindow] = []
        var from = 0
        while out.count < limit, let first = ahead.indices.dropFirst(from).first(where: { ahead[$0].mm >= 0.1 }) {
            let end = ahead.indices.dropFirst(first + 1).first { j in
                ahead[j].mm < 0.1 && (j + 1 == ahead.count || ahead[j + 1].mm < 0.1)
            }
            let spell = ahead[first..<(end ?? ahead.count)]
            let water = spell.reduce(0) { $0 + $1.mm }, snow = spell.reduce(0) { $0 + $1.snowCm }
            out.append(RainWindow(start: ahead[first].start, end: end.map { ahead[$0].start }, snow: snow > 0 && snow >= water / 3))
            guard let end else { break }
            from = end + 1
        }
        return out
    }

    /// The sky in a word or two for the watchface's temperature pill ("43° PT CLDY"), capitals like the
    /// rest of the face. Empty for codes it doesn't know.
    nonisolated static func watchText(wmo: Int) -> String {
        switch wmo {
        case 0: return "CLEAR"
        case 1, 2: return "PT CLDY"
        case 3: return "CLOUDY"
        case 45, 48: return "FOG"
        case 51...57: return "DRIZZLE"
        case 61...67, 80...82: return "RAIN"
        case 71...77, 85, 86: return "SNOW"
        case 95...99: return "STORM"
        default: return ""
        }
    }

    /// WMO weather interpretation code → watch icon.
    static func condition(wmo: Int, night: Bool) -> WeatherReport.Condition {
        switch wmo {
        case 0: return night ? .clearNight : .clearDay
        case 1, 2: return night ? .partlyCloudyNight : .partlyCloudyDay
        case 3, 45, 48: return .cloudy
        case 51...67, 80...82: return .rain
        case 71...77, 85, 86: return .snow
        case 95...99: return .thunderstorm
        default: return .cloudy
        }
    }

    static func text(wmo: Int) -> String {
        switch wmo {
        case 0: return "Clear"
        case 1, 2: return "Partly cloudy"
        case 3: return "Cloudy"
        case 45, 48: return "Fog"
        case 51...57: return "Drizzle"
        case 61...67, 80...82: return "Rain"
        case 71...77, 85, 86: return "Snow"
        case 95...99: return "Thunderstorm"
        default: return "—"
        }
    }
}

/// A spell of rain or snow: when it starts (earlier, if it's falling now) and stops (nil: not in the forecast).
nonisolated struct RainWindow: Equatable, Sendable { var start: Date; var end: Date?; var snow = false }

/// A sunrise or sunset (Open-Meteo `daily=sunrise,sunset`).
nonisolated struct SunEvent: Equatable, Sendable { var at: Date; var sunrise: Bool }

/// One 15-minute slot of Open-Meteo's forecast.
nonisolated struct RainSlot: Sendable { var start: Date; var mm: Double; var snowCm = 0.0 }
