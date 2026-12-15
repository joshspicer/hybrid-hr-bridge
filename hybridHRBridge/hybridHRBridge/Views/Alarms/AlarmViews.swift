import SwiftUI
import FossilKit

/// Alarm list. Changes go to the watch automatically (see AppModel+Alarms).
struct AlarmSettings: View {
    @Environment(AppModel.self) private var model
    @State private var editing: WatchAlarm.ID?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                if model.settings.alarms.isEmpty {
                    Text("No alarms yet.").foregroundStyle(.secondary)
                }
                ForEach($model.settings.alarms) { $alarm in
                    NavigationLink {
                        AlarmEditor(alarm: $alarm)
                    } label: {
                        AlarmRow(alarm: $alarm)
                    }
                }
                .onDelete { model.settings.alarms.remove(atOffsets: $0) }
                Button("Add Alarm", systemImage: "plus") { add() }
            } header: {
                Text("\(model.activeAlarmCount) of \(WatchAlarm.maxActive) on")
            } footer: {
                AlarmSyncFooter()
            }
        }
        .navigationTitle("Alarms")
        .navigationDestination(item: $editing) { id in AlarmEditor(alarm: binding(id)) }
    }

    private func binding(_ id: WatchAlarm.ID) -> Binding<WatchAlarm> {
        Binding(get: { model.settings.alarms.first { $0.id == id } ?? WatchAlarm(hour: 7, minute: 0) },
                set: { new in
                    if let i = model.settings.alarms.firstIndex(where: { $0.id == id }) { model.settings.alarms[i] = new }
                })
    }

    private func add() {
        let alarm = WatchAlarm(hour: 7, minute: 0, repeatWeekdays: [2, 3, 4, 5, 6], enabled: model.activeAlarmCount < WatchAlarm.maxActive)
        model.settings.alarms.append(alarm)
        editing = alarm.id
    }
}

struct AlarmRow: View {
    @Binding var alarm: WatchAlarm
    var compact = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(alarm.timeText).font((compact ? Font.title3 : .title2).monospacedDigit()).foregroundStyle(alarm.enabled ? .primary : .secondary)
                HStack(spacing: 4) {
                    Text("\(alarm.title) · \(AlarmRow.days(alarm))")
                    if AppModel.shared.settings.phoneBackupAlarms.contains(alarm.id) { Image(systemName: "iphone.radiowaves.left.and.right") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Enabled", isOn: $alarm.enabled).labelsHidden()
        }
    }

    static func days(_ alarm: WatchAlarm) -> String {
        let d = alarm.repeatWeekdays
        if d.isEmpty {
            guard let date = alarm.oneShotDate else { return "Once" }
            return "Once, " + (Calendar.current.isDateInToday(date) ? "today" : Calendar.current.isDateInTomorrow(date) ? "tomorrow" : date.formatted(.dateTime.weekday(.wide)))
        }
        if d == [2, 3, 4, 5, 6] { return "Weekdays" }
        if d == [1, 7] { return "Weekends" }
        if d.count == 7 { return "Every day" }
        let symbols = Calendar.current.shortWeekdaySymbols
        return d.sorted().map { symbols[$0 - 1] }.joined(separator: " ")
    }
}

/// "Saved to watch" / "Waiting for watch" status under alarm lists.
struct AlarmSyncFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.settings.alarmsPendingSync {
                Label(model.isConnected ? "Sending to watch…" : "Will be sent when the watch connects",
                      systemImage: "clock.arrow.circlepath")
            } else if !model.settings.alarms.isEmpty {
                Label("On your watch", systemImage: "checkmark.circle")
            }
            Text("Changes are sent automatically. The watch keeps the whole list, so alarms set in another app are replaced. You can also say \u{201C}Set an alarm on my watch with Hybrid HR Bridge\u{201D}.")
        }
    }
}

struct AlarmEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var alarm: WatchAlarm
    @State private var permissionDenied = false

    var body: some View {
        Form {
            DatePicker("Time", selection: Binding(get: {
                Calendar.current.date(from: DateComponents(hour: alarm.hour, minute: alarm.minute)) ?? Date()
            }, set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                alarm.hour = c.hour ?? 0; alarm.minute = c.minute ?? 0
            }), displayedComponents: .hourAndMinute)
            .datePickerStyle(.wheel)
            Toggle("On", isOn: $alarm.enabled)
            Section("Repeat") {
                WeekdayPicker(days: $alarm.repeatWeekdays)
                HStack {
                    Button("Weekdays") { alarm.repeatWeekdays = [2, 3, 4, 5, 6] }
                    Button("Every day") { alarm.repeatWeekdays = Set(1...7) }
                    Button("Once") { alarm.repeatWeekdays = [] }
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
            if PhoneBackupAlarms.isSupported {
                Section {
                    Toggle("Also ring iPhone", isOn: Binding(
                        get: { model.settings.phoneBackupAlarms.contains(alarm.id) },
                        set: { on in Task { await setBackup(on) } }))
                    if model.settings.phoneBackupAlarms.contains(alarm.id) {
                        Picker("iPhone Rings", selection: Binding(
                            get: { PhoneBackupAlarms.delay(of: alarm, in: model.settings.phoneBackupDelays) },
                            set: { model.settings.phoneBackupDelays[alarm.id.uuidString] = $0 })) {
                            ForEach(PhoneBackupAlarms.delayChoices, id: \.self) { m in
                                Text(m == 0 ? "With the watch" : "\(m) minutes later").tag(m)
                            }
                        }
                    }
                } footer: {
                    Text(permissionDenied
                         ? "Allow alarms for Hybrid HR Bridge in Settings ▸ Apps to use iPhone backup alarms."
                         : backupFooter)
                }
            }
            Section {
                TextField("Title", text: Binding(get: { alarm.title }, set: { alarm.title = String($0.prefix(15)) }))
                TextField("Message", text: Binding(get: { alarm.message }, set: { alarm.message = String($0.prefix(50)) }))
            } header: {
                Text("Shown on the watch")
            } footer: {
                Text("Up to 15 characters for the title and 50 for the message (the watch's limits).")
            }
        }
        .navigationTitle(alarm.timeText)
    }

    private var backupFooter: String {
        let delay = PhoneBackupAlarms.delay(of: alarm, in: model.settings.phoneBackupDelays)
        guard model.settings.phoneBackupAlarms.contains(alarm.id), delay > 0 else {
            return "A system alarm rings this iPhone at the same time, even in Silent mode or Focus."
        }
        return "When the watch alarm goes off, your iPhone shows a countdown on the Lock Screen and rings at \(PhoneBackupAlarms.ringTime(alarm, delay: delay)), even in Silent mode or Focus. Tap I'm Up on the countdown to stop it for today."
    }

    private func setBackup(_ on: Bool) async {
        if on {
            guard await PhoneBackupAlarms.requestAuthorization() else { permissionDenied = true; return }
            model.settings.phoneBackupAlarms.insert(alarm.id)
        } else {
            model.settings.phoneBackupAlarms.remove(alarm.id)
        }
    }
}

/// Seven round day toggles, starting on the user's first weekday.
struct WeekdayPicker: View {
    @Binding var days: Set<Int>

    var body: some View {
        let cal = Calendar.current
        let order = (0..<7).map { (cal.firstWeekday - 1 + $0) % 7 + 1 }
        HStack {
            ForEach(order, id: \.self) { day in
                let on = days.contains(day)
                Button {
                    if on { days.remove(day) } else { days.insert(day) }
                } label: {
                    Text(cal.veryShortWeekdaySymbols[day - 1])
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: Circle())
                        .foregroundStyle(on ? .white : .primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(cal.weekdaySymbols[day - 1])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// Home card: one-tap toggles for the first few alarms, and the next one to ring.
struct AlarmsCard: View {
    @Environment(AppModel.self) private var model
    private let shown = 3

    var body: some View {
        @Bindable var model = model
        Section {
            ForEach($model.settings.alarms.prefix(shown)) { $alarm in AlarmRow(alarm: $alarm, compact: true) }
            NavigationLink { AlarmSettings() } label: {
                if model.settings.alarms.isEmpty {
                    Label("Add an Alarm", systemImage: "plus")
                } else {
                    Text(model.settings.alarms.count > shown ? "All \(model.settings.alarms.count) Alarms" : "Edit Alarms")
                }
            }
        } header: {
            HStack {
                Text("Alarms")
                Spacer()
                // Re-evaluated every 30 s: the text is formatted once, and nextAlarm changes when an alarm passes.
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    if model.settings.alarmsPendingSync {
                        Label("Not on your watch yet", systemImage: "clock.arrow.circlepath").textCase(nil)
                    } else if let next = model.nextAlarm {
                        Text("Next \(next.date, format: .relative(presentation: .named))").textCase(nil)
                    }
                }
            }
        }
    }
}
