import SwiftUI
import FossilKit

/// The bundled At a Glance watchface on the Apps tab: install or use it, and its settings.
struct AtAGlanceSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Included Watchface") {
            // Each design is its own watch app, so switching is just selecting another face.
            ForEach(WatchFace.designs, id: \.name) { design in
                let installed = model.apps.contains { $0.name == design.name }
                let current = model.settings.selectedWatchface == design.name
                Button { Task { await model.useAtAGlanceFace(design.name) } } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(design.title).foregroundStyle(Color.primary)
                            Text(design.summary).font(.caption).foregroundStyle(Color.secondary)
                        }
                        Spacer()
                        if current { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        else { Text(installed ? "Use" : "Install").font(.callout) }
                    }
                }
                .disabled(!model.isConnected || current)
            }
            NavigationLink { AviationSettingsView() } label: {
                LabeledContent {
                    if let r = model.settings.aviationReport, model.settings.aviation.enabled {
                        Text("\(r.airport) \(r.category)").foregroundStyle(AviationSettingsView.color(r.category))
                    } else {
                        Text(model.settings.aviation.enabled ? model.settings.aviation.airport : "Off")
                    }
                } label: { Label("Airport Weather", systemImage: "airplane") }
            }
            NavigationLink { SecondZoneView() } label: {
                LabeledContent {
                    Text(SecondZone.city(model.settings.secondZone))
                } label: { Label("Second Time Zone", systemImage: "globe") }
            }
            NavigationLink { AtAGlanceGuideView() } label: { Label("About This Face", systemImage: "info.circle") }
        }
    }
}

/// How At a Glance works and what its status icons mean.
private struct AtAGlanceGuideView: View {
    var body: some View {
        List {
            Section {
                Text("Shows the date, the hour in UTC or another time zone, the weather, and your next calendar event. It redraws only when something changes, to save battery.")
                Text("Flick your wrist to refresh it. In Watch ▸ Buttons, a button can refresh it too, show a second line of details, or point the hands to the second time zone.")
            } footer: {
                Text("The local weather and your events need Weather and Calendar turned on in Settings.")
            }
            Section {
                ForEach(WatchFace.iconRules, id: \.name) { rule in Label(rule.title, systemImage: rule.symbol) }
            } header: {
                Text("Status Icons")
            } footer: {
                Text("For the moon, add the Hybrid HR Bridge filter to a Focus in iPhone Settings ▸ Focus.")
            }
        }
        .navigationTitle("At a Glance")
    }
}
