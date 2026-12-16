import SwiftUI

/// Picks the At a Glance face's second time zone (its hour pill, and the hands for a button set to
/// "Show Second Time Zone"). UTC by default, as pilots use it.
struct SecondZoneView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var label = ""

    private var zones: [String] {
        let all = TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") && !$0.hasPrefix("Etc/") }
        guard !search.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(search.replacingOccurrences(of: " ", with: "_")) }
    }

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                row("", title: "UTC", detail: String(format: "Shown as %02dZ", Calendar.current.dateComponents(in: TimeZone(identifier: "UTC")!, from: Date()).hour ?? 0))
                if !model.settings.secondZone.isEmpty {
                    row(model.settings.secondZone, title: SecondZone.city(model.settings.secondZone), detail: preview)
                    LabeledContent("Label") {
                        TextField(SecondZone.label(model.settings.secondZone), text: $label)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .onSubmit(saveLabel)
                    }
                }
            } footer: {
                Text("The watch switches to daylight saving time by itself, even without your iPhone nearby.")
            }
            if search.isEmpty {
                Section("Popular") {
                    ForEach(SecondZone.popular, id: \.self) { id in row(id, title: SecondZone.city(id), detail: SecondZone.detail(id)) }
                }
            }
            Section(search.isEmpty ? "All Time Zones" : "Results") {
                ForEach(zones, id: \.self) { id in row(id, title: SecondZone.city(id), detail: SecondZone.detail(id)) }
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "City")
        .navigationTitle("Second Time Zone")
        .onAppear { label = model.settings.secondZoneLabel }
        .onDisappear(perform: saveLabel)
        .onChange(of: model.settings.secondZone) { Task { await model.updateWatchFace() } }
    }

    /// "LON 18 now".
    private var preview: String {
        let id = model.settings.secondZone
        guard let tz = SecondZone.zone(id) else { return "" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return String(format: "Shown as %@ %02d", SecondZone.label(id, custom: model.settings.secondZoneLabel), cal.component(.hour, from: Date()))
    }

    private func row(_ id: String, title: String, detail: String) -> some View {
        Button {
            model.settings.secondZone = id
            label = ""
            model.settings.secondZoneLabel = ""
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.settings.secondZone == id { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain) // a list of choices, not links
    }

    private func saveLabel() {
        let own = String(label.trimmingCharacters(in: .whitespaces).uppercased().prefix(3))
        guard own != model.settings.secondZoneLabel else { return }
        model.settings.secondZoneLabel = own
        Task { await model.updateWatchFace() }
    }
}
