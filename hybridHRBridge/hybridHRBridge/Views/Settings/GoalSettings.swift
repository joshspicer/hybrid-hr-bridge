import SwiftUI
import FossilKit

/// Step goal, move reminder and workout detection. Saved to the watch automatically.
struct GoalSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Daily Step Goal") {
                Stepper(value: $model.settings.stepGoal, in: 1_000...50_000, step: 500) {
                    Text(model.settings.stepGoal.formatted()).font(.title3.weight(.semibold)).monospacedDigit()
                        .contentTransition(.numericText())
                }
            }

            Section {
                Toggle("Remind Me to Move", isOn: $model.settings.inactivity.enabled)
                if model.settings.inactivity.enabled {
                    Picker("After Sitting For", selection: $model.settings.inactivity.thresholdMinutes) {
                        ForEach([30, 45, 60, 90, 120, 180], id: \.self) { m in
                            Text(Duration.seconds(m * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))).tag(m)
                        }
                    }
                    DatePicker("From", selection: time(\.fromHour, \.fromMinute), displayedComponents: .hourAndMinute)
                    DatePicker("Until", selection: time(\.untilHour, \.untilMinute), displayedComponents: .hourAndMinute)
                }
            } header: {
                Text("Move Reminder")
            } footer: {
                Text("The watch vibrates when you've been still for a while.")
            }

            Section {
                NavigationLink { WorkoutDetectionSettings() } label: {
                    LabeledContent("Workout Detection", value: detected)
                }
            } footer: {
                WatchSyncFooter()
            }
        }
        .navigationTitle("Goals & Reminders")
        .animation(.default, value: model.settings.inactivity.enabled)
    }

    private var detected: String {
        let f = model.settings.fitness
        let on = [("Running", f.running), ("Cycling", f.biking), ("Walking", f.walking), ("Rowing", f.rowing)].filter { $0.1.enabled }.map(\.0)
        return on.isEmpty ? "Off" : on.count == 4 ? "All" : on.joined(separator: ", ")
    }

    /// Binds an hour/minute pair of the inactivity settings to a DatePicker.
    private func time(_ hour: WritableKeyPath<InactivityWarning, Int>, _ minute: WritableKeyPath<InactivityWarning, Int>) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: model.settings.inactivity[keyPath: hour],
                                      minute: model.settings.inactivity[keyPath: minute], second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                model.settings.inactivity[keyPath: hour] = c.hour ?? 0
                model.settings.inactivity[keyPath: minute] = c.minute ?? 0
            })
    }
}

struct WorkoutDetectionSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            activity("Running", "figure.run", $model.settings.fitness.running)
            activity("Cycling", "figure.outdoor.cycle", $model.settings.fitness.biking)
            activity("Walking", "figure.walk", $model.settings.fitness.walking)
            activity("Rowing", "figure.rower", $model.settings.fitness.rowing, footer: true)
        }
        .navigationTitle("Workout Detection")
        .animation(.default, value: model.settings.fitness)
    }

    private func activity(_ name: String, _ icon: String, _ a: Binding<FitnessRecognition.Activity>, footer: Bool = false) -> some View {
        Section {
            Toggle(isOn: a.enabled) { Label(name, systemImage: icon) }
            if a.wrappedValue.enabled {
                Stepper("Starts After \(a.wrappedValue.minutes) min", value: a.minutes, in: 1...30)
                Toggle("Ask Before Recording", isOn: a.askFirst)
            }
        } footer: {
            if footer { WatchSyncFooter(note: "The watch starts recording on its own once you've been moving for the time you set.") }
        }
    }
}

/// Vibration strength and units.
struct GeneralWatchSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Vibration") {
                // FossilWatchAdapter.setVibrationStrengthFromConfig: "Seems 0,50,75,100 are working".
                Picker("Vibration", selection: $model.settings.vibrationStrength) {
                    Text("Off").tag(0); Text("Low").tag(50); Text("Medium").tag(75); Text("High").tag(100)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section {
                Picker("Units", selection: $model.settings.watch.imperialUnits) {
                    Text("Metric").tag(false); Text("Imperial").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } header: {
                Text("Units")
            } footer: {
                WatchSyncFooter()
            }
        }
        .navigationTitle("Vibration & Units")
    }
}
