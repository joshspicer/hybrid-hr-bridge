import SwiftUI
import UniformTypeIdentifiers
import FossilKit

extension UTType {
    static let wapp = UTType(filenameExtension: "wapp", conformingTo: .data) ?? .data
}

struct AppsView: View {
    @Environment(AppModel.self) private var model
    @State private var importing = false
    @State private var pending: PendingInstall?
    @State private var shareURL: URL?

    struct PendingInstall: Identifiable {
        let id = UUID()
        let data: Data
        let wapp: WappFile
    }

    var body: some View {
        List {
            let faces = model.apps.filter(\.isWatchface)
            let apps = model.apps.filter { !$0.isWatchface }
            if model.apps.isEmpty {
                ContentUnavailableView(model.isConnected ? "No Apps" : "Not Connected", systemImage: "square.grid.2x2",
                                       description: Text(model.isConnected ? "Pull down to refresh." : "Connect your watch to see what's installed."))
                    .bareRow()
            } else {
                Section("Watchfaces") { ForEach(faces) { row($0) } }
                Section("Apps") { ForEach(apps) { row($0) } }
            }
            AtAGlanceSection()
            Section {
                NavigationLink { BuildAppGuideView() } label: { SettingLabel("Build Your Own", icon: "wand.and.stars", color: .purple) }
            } footer: {
                Text("Tap a watchface to use it, or an app to open it on the watch. Install .wapp files with +, from Files or AirDrop, or from your Mac with `hrtool install`.")
            }
        }
        .navigationTitle("Apps")
        .refreshable { await model.refreshApps() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { importing = true } label: { Label("Install", systemImage: "plus") }
                    .disabled(!model.isConnected)
                    .accessibilityIdentifier("installApp")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.wapp, .data]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                pending = PendingInstall(data: data, wapp: try WappFile(data: data))
            } catch {
                model.show("Not a valid .wapp: \(error.localizedDescription)", error: true)
            }
        }
        .sheet(item: $pending) { p in
            WappDetailView(wapp: p.wapp, size: p.data.count) {
                pending = nil
                Task { do { try await model.install(p.data) } catch { model.show("Install failed: \(error.localizedDescription)", error: true) } }
            }
        }
        .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
    }

    private func row(_ app: InstalledApp) -> some View {
        Button {
            Task { app.isWatchface ? await model.activate(app) : await model.start(app) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: app.isWatchface ? "clock.fill" : WatchAppName.icon(app.name))
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background((app.isWatchface ? Color.indigo : Color.accentColor).gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(WatchAppName.display(app.name)).foregroundStyle(Color.primary)
                Spacer()
                Text(app.version).font(.caption).foregroundStyle(Color.secondary)
            }
        }
        .disabled(!model.isConnected)
        .contextMenu {
            if app.isWatchface {
                Button("Set as watchface", systemImage: "checkmark.circle") { Task { await model.activate(app) } }
            } else {
                Button("Open on watch", systemImage: "play") { Task { await model.start(app) } }
            }
            Button("Download .wapp", systemImage: "square.and.arrow.down") {
                Task { shareURL = await model.downloadApp(app) }
            }
            Button("Uninstall", systemImage: "trash", role: .destructive) { Task { await model.uninstall(app) } }
        }
        .swipeActions {
            Button("Uninstall", role: .destructive) { Task { await model.uninstall(app) } }
            if app.isWatchface {
                Button("Activate") { Task { await model.activate(app) } }.tint(.blue)
            }
        }
    }
}

/// Shows what's inside a .wapp before installing it.
struct WappDetailView: View {
    let wapp: WappFile
    let size: Int
    let onInstall: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        if let icon = wapp.iconImage(named: "!icon_lg") ?? wapp.icons.lazy.compactMap({ wapp.iconImage(named: $0.name) }).first {
                            WatchImageView(image: icon, size: 64)
                        }
                        VStack(alignment: .leading) {
                            Text(wapp.displayTitle).font(.title3.bold())
                            Text("\(wapp.identifier) · v\(wapp.version)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Contents") {
                    LabeledContent("Kind", value: wapp.isWatchface ? "Watchface" : "App")
                    LabeledContent("Code", value: wapp.code.map(\.name).joined(separator: ", "))
                    LabeledContent("Layouts", value: "\(wapp.layout.count)")
                    LabeledContent("Icons", value: "\(wapp.icons.count)")
                }
                if !wapp.icons.isEmpty {
                    Section("Icons") {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(wapp.icons, id: \.name) { e in
                                    if let img = wapp.iconImage(named: e.name) {
                                        VStack { WatchImageView(image: img, size: 44); Text(e.name).font(.caption2) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Install app")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Install") { onInstall() }.accessibilityIdentifier("confirmInstall") }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

/// The bundled At a Glance watchface: install/use it, and what its status icons mean.
private struct AtAGlanceSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("At a Glance").font(.headline)
                Text("The date, the hour in UTC (or another time zone), airport weather and your next calendar event, with status icons underneath. Redraws only when something changes, to save battery. Flick your wrist to refresh it; a button can refresh it too, or point the hands to the second time zone (Watch ▸ Buttons).")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(WatchFace.iconRules, id: \.name) { rule in
                Label(rule.title, systemImage: rule.symbol).font(.footnote)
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
            // Each design is its own watch app, so switching is just selecting another face.
            ForEach(WatchFace.designs, id: \.name) { design in
                let installed = model.apps.contains { $0.name == design.name }
                let current = model.settings.selectedWatchface == design.name
                Button { Task { await model.useAtAGlanceFace(design.name) } } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(design.title)
                            Text(design.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if current { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        else { Text(installed ? "Use" : "Install").font(.callout) }
                    }
                }
                .disabled(!model.isConnected || current)
            }
        } header: {
            Text("Included Watchface")
        } footer: {
            Text("Calendar events need Calendar on in Settings. For the moon, add the Hybrid HR Bridge filter to a Focus in iPhone Settings ▸ Focus.")
        }
    }
}
