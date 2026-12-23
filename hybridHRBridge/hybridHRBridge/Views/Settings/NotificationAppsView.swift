import SwiftUI
import FossilKit

/// Which iPhone apps may show notifications on the watch (NotificationApps). Saved automatically; each
/// change is sent to the watch as its notification filters.
struct NotificationAppsView: View {
    @Environment(AppModel.self) private var model
    @State private var custom = ""
    @FocusState private var typing: Bool

    private var chosen: [String] { model.settings.watch.notificationApps }
    private var others: [String] { chosen.filter { id in !NotificationApps.catalogue.contains { $0.id == id } } }

    var body: some View {
        List {
            Section {
                ForEach(NotificationApps.catalogue) { app in
                    Toggle(isOn: binding(app.id)) { Label(app.name, systemImage: app.symbol) }
                }
            } footer: {
                WatchSyncFooter(note: chosen.count > NotificationApps.suggestedLimit
                    ? "The watch may not keep more than \(NotificationApps.suggestedLimit) apps."
                    : "Your watch shows notifications only from the apps turned on here.")
            }
            Section {
                ForEach(others, id: \.self) { id in
                    Toggle(isOn: binding(id)) { Label(id, systemImage: "app.badge").font(.callout) }
                }
                TextField("Bundle ID, e.g. com.example.app", text: $custom)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($typing)
                    .submitLabel(.done)
                    .onSubmit(addCustom)
            } header: {
                Text("Other Apps")
            } footer: {
                Text("iOS doesn't let this app list your other apps. To add one that isn't above, look up its bundle ID online.")
            }
        }
        .navigationTitle("Notification Apps")
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { chosen.contains(id) }, set: { on in
            if on, !chosen.contains(id) { model.settings.watch.notificationApps.append(id) }
            if !on { model.settings.watch.notificationApps.removeAll { $0 == id } }
        })
    }

    private func addCustom() {
        guard let id = NotificationApps.clean(custom) else { return }
        if !chosen.contains(id) { model.settings.watch.notificationApps.append(id) }
        custom = ""
    }
}
