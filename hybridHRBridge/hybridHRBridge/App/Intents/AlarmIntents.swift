import AppIntents
import FossilKit

struct WatchAlarmEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Watch Alarm"
    static let defaultQuery = WatchAlarmQuery()

    let id: UUID
    let time: String
    let title: String
    let days: String
    let enabled: Bool

    init(_ a: WatchAlarm) {
        id = a.id; time = a.timeText; title = a.title; days = AlarmRow.days(a); enabled = a.enabled
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(time) \(title)", subtitle: "\(days)\(enabled ? "" : " · off")")
    }
}

struct WatchAlarmQuery: EntityQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [WatchAlarmEntity] {
        AppModel.shared.settings.alarms.filter { identifiers.contains($0.id) }.map(WatchAlarmEntity.init)
    }

    @MainActor func suggestedEntities() async throws -> [WatchAlarmEntity] {
        AppModel.shared.settings.alarms.map(WatchAlarmEntity.init)
    }
}

struct SetWatchAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Watch Alarm"
    static let description = IntentDescription("Adds an alarm to your Fossil watch. Leave Repeat empty for a one-time alarm.")

    @Parameter(title: "Time", requestValueDialog: "What time?")
    var time: Date

    @Parameter(title: "Repeat on", default: [])
    var days: [WeekdayOption]

    @Parameter(title: "Label", default: "Alarm")
    var label: String

    static var parameterSummary: some ParameterSummary {
        Summary("Set watch alarm at \(\.$time)") { \.$days; \.$label }
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<WatchAlarmEntity> {
        let model = AppModel.shared
        guard model.settings.knownWatch != nil else { throw IntentError.noWatch }
        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
        let alarm = WatchAlarm(hour: c.hour ?? 7, minute: c.minute ?? 0, repeatWeekdays: Set(days.map(\.rawValue)),
                               title: String(label.prefix(15)), enabled: model.activeAlarmCount < WatchAlarm.maxActive)
        log.info("Intent", "Set Watch Alarm \(alarm.timeText) \(days.map(\.rawValue))")
        guard alarm.enabled else {
            throw IntentError.failed("your watch already has \(WatchAlarm.maxActive) alarms on. Turn one off first")
        }
        model.settings.alarms.append(alarm)
        let saved = model.settings.alarms.first { $0.id == alarm.id } ?? alarm
        let result = await model.settleAlarms()
        return .result(value: WatchAlarmEntity(saved), dialog: "Alarm set for \(saved.timeText), \(AlarmRow.days(saved).lowercased()). \(result.sentence)")
    }
}

struct ToggleWatchAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Watch Alarm On or Off"

    @Parameter(title: "Alarm") var alarm: WatchAlarmEntity
    @Parameter(title: "State", default: .on) var state: OnOff

    static var parameterSummary: some ParameterSummary { Summary("Turn \(\.$alarm) \(\.$state)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        guard let i = model.settings.alarms.firstIndex(where: { $0.id == alarm.id }) else { throw IntentError.notFound("that alarm") }
        if state == .on, !model.settings.alarms[i].enabled, model.activeAlarmCount >= WatchAlarm.maxActive {
            throw IntentError.failed("your watch already has \(WatchAlarm.maxActive) alarms on")
        }
        log.info("Intent", "Turn alarm \(alarm.time) \(state.rawValue)")
        model.settings.alarms[i].enabled = state == .on
        let result = await model.settleAlarms()
        return .result(dialog: "\(alarm.time) alarm is \(state.rawValue). \(result.sentence)")
    }
}

struct SetAllWatchAlarmsIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn All Watch Alarms On or Off"
    static let description = IntentDescription("Handy for holidays: turns every watch alarm off, or back on (up to 5).")

    @Parameter(title: "State", default: .off) var state: OnOff

    static var parameterSummary: some ParameterSummary { Summary("Turn all watch alarms \(\.$state)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        log.info("Intent", "Turn all alarms \(state.rawValue)")
        var alarms = model.settings.alarms
        var on = 0
        for i in alarms.indices {
            let enable = state == .on && on < WatchAlarm.maxActive
            alarms[i].enabled = enable
            if enable { on += 1 }
        }
        model.settings.alarms = alarms
        let result = await model.settleAlarms()
        return .result(dialog: state == .on ? "Turned on \(on) watch alarm\(on == 1 ? "" : "s"). \(result.sentence)"
                                            : "All watch alarms are off. \(result.sentence)")
    }
}

struct DeleteWatchAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "Delete Watch Alarm"

    @Parameter(title: "Alarm") var alarm: WatchAlarmEntity

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        log.info("Intent", "Delete alarm \(alarm.time)")
        model.settings.alarms.removeAll { $0.id == alarm.id }
        let result = await model.settleAlarms()
        return .result(dialog: "Deleted the \(alarm.time) alarm. \(result.sentence)")
    }
}

struct NextWatchAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Next Watch Alarm"

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Date?> {
        let model = AppModel.shared
        model.expireOneShotAlarms()
        guard let next = model.nextAlarm else { return .result(value: nil, dialog: "You have no watch alarms on.") }
        let when = next.date.formatted(.relative(presentation: .named))
        return .result(value: next.date, dialog: "Your next watch alarm is \(next.alarm.timeText) (\(next.alarm.title)), \(when).")
    }
}
