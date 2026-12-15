import SwiftUI
import FossilKit
import FossilSimulator

/// Drives the in-app simulated watch: fire the events a real watch would send.
struct DemoControlsView: View {
    @Environment(AppModel.self) private var model
    @State private var snapshot: SimulatedWatchState.Snapshot?

    var body: some View {
        Form {
            if let sim = model.simulator {
                Section("Watch → phone events") {
                    Button("Press top button") { Task { await sim.pressButton(0) } }
                    Button("Music: play/pause") { Task { await sim.musicControl(.playPause) } }
                    Button("Ring my phone") { Task { await sim.request(id: 42, ["ringMyPhone": ["action": "on"]]) } }
                    Button("Stop ringing") { Task { await sim.request(id: 43, ["ringMyPhone": ["action": "off"]]) } }
                    Button("Ask for weather") { Task { await sim.request(id: 44, ["weatherInfo": [:]]) } }
                    Button("Heart rate 72 bpm") { Task { await sim.heartRate(72) } }
                    Button("Record 60 min of activity") { Task { await sim.addActivity(minutes: 60); model.show("Added — now sync activity") } }
                }
                Section("Simulated watch state") {
                    if let s = snapshot {
                        LabeledContent("Watchface", value: s.activeWatchface)
                        LabeledContent("Installed custom apps", value: s.installedApps.keys.sorted().joined(separator: ", ").ifEmpty("none"))
                        if let n = s.lastNotification { LabeledContent("Last notification", value: "\(n.sender): \(n.message)") }
                        if let m = s.musicInfo { LabeledContent("Now playing", value: m.title) }
                        LabeledContent("JSON messages received", value: "\(s.json.count)")
                        DisclosureGroup("Watch log (\(s.log.count))") {
                            ForEach(Array(s.log.suffix(40).enumerated()), id: \.offset) { Text($0.element).font(.caption2.monospaced()) }
                        }
                    }
                    Button("Refresh") { snapshot = sim.state.snapshot }
                }
            } else {
                Text("Connect to the demo watch first.")
            }
        }
        .navigationTitle("Simulated watch")
        .onAppear { snapshot = model.simulator?.state.snapshot }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
