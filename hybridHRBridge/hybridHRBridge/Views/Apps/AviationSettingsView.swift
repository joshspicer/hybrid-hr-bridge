import SwiftUI

/// Airport weather for the At a Glance face: which airport, how often, refresh now, and the last report.
struct AviationSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var airport = ""
    @State private var refreshing = false
    @State private var result: String?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Show on Watchface", isOn: $model.settings.aviation.enabled)
                    .onChange(of: model.settings.aviation.enabled) { model.aviationSettingsChanged() }
                if model.settings.aviation.enabled {
                    LabeledContent("Airport") {
                        TextField("KPAE", text: $airport)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .onSubmit(saveAirport)
                    }
                    Picker("Update Every", selection: $model.settings.aviation.refreshMinutes) {
                        ForEach(AviationSettings.refreshChoices, id: \.self) { m in
                            Text(m < 60 ? "\(m) minutes" : m == 60 ? "hour" : "\(m / 60) hours").tag(m)
                        }
                    }
                    .onChange(of: model.settings.aviation.refreshMinutes) { model.aviationSettingsChanged() }
                    Button {
                        Task {
                            refreshing = true
                            result = await model.refreshAviationWeather(force: true)
                            refreshing = false
                        }
                    } label: {
                        HStack {
                            Text("Refresh Now")
                            Spacer()
                            if refreshing { ProgressView() }
                        }
                    }
                    .disabled(refreshing)
                }
            } footer: {
                Text("The At a Glance face asks this app for a new report at this interval, even while the app is in the background, and the watch updates only when the report changes. Once a report is more than 55 minutes old (reports come hourly), the face shows the airport and \"-\" and asks every few minutes until a new one arrives.")
            }

            if model.settings.aviation.enabled { report }
        }
        .navigationTitle("Airport Weather")
        .onAppear { airport = model.settings.aviation.airport }
        .onDisappear(perform: saveAirport)
    }

    @ViewBuilder private var report: some View {
        Section {
            if let error = result.flatMap({ _ in model.aviationError }) ?? model.aviationError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            if let r = model.settings.aviationReport {
                LabeledContent("Category") {
                    Text(r.category).font(.headline).foregroundStyle(Self.color(r.category))
                }
                LabeledContent("Observed") {
                    Text(r.observed, format: .relative(presentation: .named))
                }
                if let c = r.ceiling { LabeledContent("Ceiling", value: "\(c.formatted()) ft") }
                LabeledContent("Forecast", value: r.trend.map { "\($0.category) from \($0.text.split(separator: " ").last ?? "")" } ?? "No change in 6 hours")
                if let s = r.windSpeed {
                    LabeledContent("Wind", value: (r.windDirection.map { String(format: "%03d°", $0) } ?? "Variable")
                                   + " at \(s) kt" + (r.windGust.map { ", gusting \($0)" } ?? ""))
                }
                if let w = Runways.best(for: r, on: model.aviationRunwayEnds) {
                    LabeledContent("Best Runway", value: "\(w.end): \(w.headwind) kt head, \(w.crosswind) kt cross"
                                   + (w.gustCrosswind.map { $0 > w.crosswind ? " (gust \($0))" : "" } ?? ""))
                }
                Text(r.raw).font(.caption.monospaced()).textSelection(.enabled)
            } else if model.aviationError == nil {
                Text("No report yet").foregroundStyle(.secondary)
            }
        } header: {
            Text(model.settings.aviationReport?.airport ?? model.settings.aviation.airport)
        } footer: {
            Text("From aviationweather.gov. Not for flight planning; always get an official briefing.")
        }
    }

    private func saveAirport() {
        let id = AviationWeather.normalized(airport) ?? airport.uppercased()
        airport = id
        guard id != model.settings.aviation.airport else { return }
        model.settings.aviation.airport = id
        model.aviationSettingsChanged()
    }

    /// The usual chart colours: VFR green, MVFR blue, IFR red, LIFR magenta.
    static func color(_ category: String) -> Color {
        switch category {
        case "VFR": .green
        case "MVFR": .blue
        case "IFR": .red
        case "LIFR": .purple
        default: .secondary
        }
    }
}
