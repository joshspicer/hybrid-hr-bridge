import Foundation

/// JSON messages exchanged with the watch's JerryScript runtime.
///
/// Phone → watch: raw (unwrapped) file put to handle 0x05XX with a rolling index (JsonPutRequest.java).
///   * `{"push": {"set": {...}}}` — unsolicited configuration
///   * `{"res": {"id": N, "set": {...}}}` — answer to a request from the watch
/// Watch → phone: arrives on 3dda0006 as `[xx][01][eventId][json…]` containing `{"req": {"id": N, ...}}`.
public enum WatchJSON {
    public static func push(_ set: [String: Any]) -> [String: Any] { ["push": ["set": set]] }

    public static func response(id: Int, _ set: [String: Any]) -> [String: Any] { ["res": ["id": id, "set": set]] }

    public static func serialize(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: - Builders mirroring Gadgetbridge requests

    /// SelectedThemePutRequest
    public static func selectTheme(_ name: String) -> [String: Any] {
        push(["themeApp._.config.selected_theme": name])
    }

    /// FossilHRWatchAdapter.startAppOnWatch
    public static func startApp(_ name: String) -> [String: Any] {
        push(["customWatchFace._.config.start_app": name])
    }

    /// ButtonConfigurationPutRequest. The firmware's own faces act on `master._.config.buttons`; a custom
    /// watchface gets the presses itself and opens apps from its `button_assignments` config
    /// (Gadgetbridge's fossil-hr-watchface, open_source_watchface.js handle_physical_event), so both are set.
    /// `face` also reaches a custom face, which handles presses itself while it shows (Gadgetbridge's
    /// open_source_watchface.js reads button_assignments); it can hold actions of the face, not apps.
    public static func buttons(_ assignments: [ButtonAssignment], face: [ButtonAssignment]? = nil) -> [String: Any] {
        func list(_ a: [ButtonAssignment]) -> [[String: String]] { a.map { ["button_evt": $0.event, "name": $0.appName] } }
        return push(["master._.config.buttons": list(assignments), "customWatchFace._.config.button_assignments": list(face ?? assignments)])
    }

    /// ConfirmAppStatusRequest — the watch asks for `master._.config.app_status` after app changes.
    public static func confirmAppStatus(requestId: Int) -> [String: Any] {
        response(id: requestId, ["master._.config.app_status": ["message": "", "type": "success"]])
    }

    /// Ring-my-phone acknowledgement.
    public static func ringMyPhone(requestId: Int, on: Bool) -> [String: Any] {
        response(id: requestId, ["ringMyPhone": ["result": on ? "on" : "off"]])
    }

    /// CommuteConfigPutRequest
    public static func commuteDestinations(_ items: [String]) -> [String: Any] {
        push(["commuteApp._.config.destinations": items])
    }

    /// SetCommuteMenuMessage
    public static func commuteMessage(_ message: String, finished: Bool) -> [String: Any] {
        push(["commuteApp._.config.commute_info": ["message": message, "type": finished ? "end" : "in_progress"]])
    }

    /// ImagesSetRequest
    public static func backgrounds(_ images: [[String: Any]]) -> [String: Any] {
        push(["watchFace._.config.backgrounds": images])
    }

    /// WidgetsPutRequest (firmware < 2.20 only)
    public static func widgets(_ widgets: [[String: Any]]) -> [String: Any] {
        push(["watchFace._.config.comps": widgets])
    }

    /// FossilHRWatchAdapter.onSetNavigationInfo
    public static func navigation(distance: String, eta: String, instruction: String, nextAction: Int, autoForeground: Bool, vibrate: Bool) -> [String: Any] {
        push(["navigationApp._.config.info": [
            "distance": distance, "eta": eta, "instruction": instruction,
            "nextAction": nextAction, "autoFg": autoForeground, "vibrate": vibrate,
        ]])
    }

    /// FossilHRWatchAdapter.handleSetMenuStructure
    public static func menuStructure(_ structure: [String: Any]) -> [String: Any] {
        push(["customWatchFace._.config.menu_structure": structure])
    }

    /// FossilHRWatchAdapter.onSendCalendar
    public static func calendar(_ events: [CalendarEventInfo], targetApp: String = "customWatchFace") -> [String: Any] {
        let items: [[String: Any]] = events.map { e in
            ["id": e.id, "title": e.title, "desc": e.description, "start": e.start, "end": e.end, "reminders": e.reminders]
        }
        return ["res": ["set": ["\(targetApp)._.config.events": items]]]
    }
}

public struct ButtonAssignment: Equatable, Codable, Sendable {
    /// e.g. "top_short_press_release", "top_hold", "middle_short_press_release", "bottom_hold".
    /// Firmware < 2.19 uses "single_click" instead of "short_press_release".
    public var event: String
    /// Watch app name, e.g. "weatherApp", "musicApp", "workoutApp".
    public var appName: String
    public init(event: String, appName: String) { self.event = event; self.appName = appName }
}

public struct CalendarEventInfo: Sendable {
    public var id: Int
    public var title: String
    public var description: String
    public var start: Int
    public var end: Int
    public var reminders: [Int]
    public init(id: Int, title: String, description: String, start: Int, end: Int, reminders: [Int]) {
        self.id = id; self.title = title; self.description = description; self.start = start; self.end = end; self.reminders = reminders
    }
}

/// Weather payloads. Source: FossilHRWatchAdapter.onSendWeather / onSendChanceOfRain / onSendUVIndex.
public struct WeatherReport: Sendable {
    /// Watch condition ids (getIconForConditionCode).
    public enum Condition: Int, Sendable, CaseIterable {
        case clearDay = 0, clearNight = 1, cloudy = 2, partlyCloudyDay = 3, partlyCloudyNight = 4
        case rain = 5, snow = 6, snow2 = 7, thunderstorm = 8, cloudy2 = 9, windy = 10
    }

    public struct Day: Sendable {
        public var weekday: String // "Sun"… "Sat"
        public var condition: Condition
        public var high: Int
        public var low: Int
        public init(weekday: String, condition: Condition, high: Int, low: Int) {
            self.weekday = weekday; self.condition = condition; self.high = high; self.low = low
        }
    }

    public var location: String
    public var temperature: Int
    public var high: Int
    public var low: Int
    public var condition: Condition
    public var conditionText: String
    public var rainChance: Int
    public var uvIndex: Int
    public var celsius: Bool
    public var forecast: [Day]

    public init(location: String, temperature: Int, high: Int, low: Int, condition: Condition, conditionText: String,
                rainChance: Int = 0, uvIndex: Int = 0, celsius: Bool = true, forecast: [Day] = []) {
        self.location = location; self.temperature = temperature; self.high = high; self.low = low
        self.condition = condition; self.conditionText = conditionText; self.rainChance = rainChance
        self.uvIndex = uvIndex; self.celsius = celsius; self.forecast = forecast
    }

    /// What a weather send covers. Gadgetbridge sends conditions + forecast (onSendWeather) on its own,
    /// but chance of rain and UV only when the watch asks (onSendChanceOfRain / onSendUVIndex are called
    /// from the request handler only). Pushed unasked, the rain widget update came back VERIFICATION_FAIL
    /// on a real watch (fw VA0.0.3.0r.v21) whose face had no rain widget.
    public enum Part: Sendable { case conditions, chanceOfRain, uvIndex }

    func messages(_ part: Part = .conditions, now: Date = Date()) -> [[String: Any]] {
        let ts = Int(now.timeIntervalSince1970)
        switch part {
        case .chanceOfRain:
            return [["res": ["set": ["widgetChanceOfRain._.config.info": ["alive": ts + 900, "rain": rainChance]]]]]
        case .uvIndex:
            return [["res": ["set": ["widgetUV._.config.info": ["alive": ts + 900, "uv": uvIndex]]]]]
        case .conditions:
            break
        }
        let unit = celsius ? "c" : "f"
        let current: [String: Any] = WatchJSON.response(id: 0, ["weatherInfo": [
            "alive": ts + 3600, "unit": unit, "temp": temperature, "cond_id": condition.rawValue,
        ]])
        let week: [[String: Any]] = forecast.prefix(3).map { ["day": $0.weekday, "cond_id": $0.condition.rawValue, "high": $0.high, "low": $0.low] }
        let day: [[String: Any]] = [0, 0, 0].map { ["hour": $0, "cond_id": 0, "temp": 0] }
        let app: [String: Any] = WatchJSON.response(id: 0, ["weatherApp._.config.locations": [[
            "alive": ts + 3600, "city": location, "unit": unit, "temp": temperature,
            "high": high, "low": low, "rain": rainChance, "uv": uvIndex, "message": conditionText,
            "cond_id": condition.rawValue, "forecast_day": day, "forecast_week": week,
        ]]])
        return [current, app]
    }

    /// OpenWeatherMap condition code → watch icon. Source: FossilHRWatchAdapter.getIconForConditionCode
    public static func condition(openWeatherCode code: Int, isNight: Bool) -> Condition {
        switch code {
        case 800, 951: return isNight ? .clearNight : .clearDay
        case 801..<900: return isNight ? .partlyCloudyNight : .partlyCloudyDay
        case 300..<400, 500..<600: return .rain
        case 700..<732, 741, 751, 761, 762, 771: return .cloudy
        case 781: return .windy
        case 200..<300: return .thunderstorm
        case 600...602: return .snow
        case 611...622: return .rain
        case 906: return .rain
        case 907..<957, 905, 900, 901, 902, 962: return .windy
        default: return isNight ? .clearNight : .clearDay
        }
    }
}
