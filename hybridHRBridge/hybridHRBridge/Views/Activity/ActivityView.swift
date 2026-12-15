import SwiftUI
import Charts
import FossilKit

struct ActivityView: View {
    @Environment(AppModel.self) private var model
    @State private var day = Calendar.current.startOfDay(for: Date())

    var body: some View {
        // activityRevision makes the view re-read the store after a sync.
        let _ = model.activityRevision
        let week = model.activity.lastDays(7)
        let samples = model.activity.samples(on: day)
        let summary = model.activity.summary(for: day)

        List {
            Section("Last 7 days") {
                Chart(week) { d in
                    BarMark(x: .value("Day", d.day, unit: .day), y: .value("Steps", d.steps))
                        .foregroundStyle(Calendar.current.isDate(d.day, inSameDayAs: day) ? Color.orange : Color.orange.opacity(0.45))
                    if model.settings.stepGoal > 0 {
                        RuleMark(y: .value("Goal", model.settings.stepGoal))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(.secondary)
                    }
                }
                .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.narrow)) } }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onTapGesture { location in
                                let x = location.x - geo[proxy.plotFrame!].origin.x
                                if let date: Date = proxy.value(atX: x) { day = Calendar.current.startOfDay(for: date) }
                            }
                    }
                }
                .frame(height: 160)
            }

            Section(day.formatted(date: .complete, time: .omitted)) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    StatTile(title: "Steps", value: summary.steps.formatted(), systemImage: "shoeprints.fill", tint: .orange)
                    StatTile(title: "Calories", value: summary.calories.formatted(), systemImage: "flame.fill", tint: .pink)
                    StatTile(title: "Active", value: "\(summary.activeMinutes) min", systemImage: "figure.run", tint: .green)
                    StatTile(title: "Avg HR", value: summary.averageHR.map { "\($0) bpm" } ?? "—", systemImage: "heart.fill", tint: .red)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            let hr = samples.filter(\.hasHeartRate)
            if !hr.isEmpty {
                Section("Heart rate") {
                    Chart(hr, id: \.timestamp) { s in
                        LineMark(x: .value("Time", s.date), y: .value("BPM", s.heartRate))
                            .interpolationMethod(.monotone).foregroundStyle(.red)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 150)
                }
            }

            if !samples.isEmpty {
                Section("Steps by hour") {
                    Chart(hourly(samples), id: \.0) { hour, steps in
                        BarMark(x: .value("Hour", hour, unit: .hour), y: .value("Steps", steps)).foregroundStyle(.orange)
                    }
                    .frame(height: 120)
                }
            }

            if samples.isEmpty {
                ContentUnavailableView("No activity for this day", systemImage: "figure.stand",
                                       description: Text("Sync from the watch to pull its stored activity. The watch deletes it once the phone has it."))
            }

            if !model.activity.workouts.isEmpty {
                Section("Workouts (this session)") {
                    ForEach(model.activity.workouts, id: \.self) { w in
                        LabeledContent(String(describing: w.kind), value: "\(w.start.formatted(date: .abbreviated, time: .shortened)) · \(Int(w.end.timeIntervalSince(w.start) / 60)) min")
                    }
                }
            }
        }
        .navigationTitle("Activity")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await model.fetchActivity() } } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                    .disabled(!model.isConnected || !model.authenticated)
            }
        }
        .refreshable { await model.fetchActivity() }
    }

    private func hourly(_ samples: [ActivitySample]) -> [(Date, Int)] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: samples) { cal.dateInterval(of: .hour, for: $0.date)!.start }
        return groups.map { ($0.key, $0.value.reduce(0) { $0 + $1.stepCount }) }.sorted { $0.0 < $1.0 }
    }
}
