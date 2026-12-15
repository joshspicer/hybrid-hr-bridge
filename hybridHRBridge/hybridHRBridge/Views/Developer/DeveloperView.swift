import SwiftUI
import FossilKit

struct DeveloperView: View {
    @Environment(AppModel.self) private var model
    /// `-developerPage logs|diagnostics|requests|sessions` opens a page at launch (screenshots, UI tests).
    @State private var page: String? = UserDefaults.standard.string(forKey: "developerPage")

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                Toggle("Dev Server", isOn: $model.settings.devServerEnabled)
                    .onChange(of: model.settings.devServerEnabled) { model.services.applySettings() }
                    .accessibilityIdentifier("devServerToggle")
                if model.settings.devServerEnabled {
                    LabeledContent("Address", value: model.services.devServer.url ?? "no Wi-Fi address")
                        .textSelection(.enabled)
                    LabeledContent("Token", value: model.settings.devServerToken).font(.body.monospaced()).textSelection(.enabled)
                    Button("Copy hrtool command") {
                        UIPasteboard.general.string = "export HR_PHONE=\(model.services.devServer.url ?? "") HR_TOKEN=\(model.settings.devServerToken)"
                        model.show("Copied — paste in your Mac terminal, then `hrtool install app.wapp`")
                    }
                    Button("New token") {
                        model.settings.devServerToken = AppSettings.randomToken()
                        model.services.applySettings()
                    }
                }
            } header: {
                Text("Install from your Mac")
            } footer: {
                Text("Lets `hrtool install` push .wapp files over your local network. Keep the app open while installing. Requests need the token.")
            }

            Section("Tools") {
                NavigationLink { JSONConsoleView() } label: { Label("JSON console", systemImage: "curlybraces") }
                NavigationLink { FileBrowserView() } label: { Label("Download watch files", systemImage: "doc.badge.arrow.up") }
                NavigationLink { LogView() } label: { Label("Live log", systemImage: "list.bullet.rectangle") }
                NavigationLink { DiagnosticsView() } label: { Label("Diagnostics", systemImage: "stethoscope") }
                NavigationLink { RequestTimelineView() } label: { Label("Request timeline", systemImage: "chart.bar.xaxis") }
                NavigationLink { LogSessionsView() } label: { Label("Previous sessions", systemImage: "clock.arrow.circlepath") }
                if model.isDemo { NavigationLink { DemoControlsView() } label: { Label("Simulated watch", systemImage: "applewatch.side.right") } }
            }

            Section("Actions") {
                Button("Re-send watch setup (buttons, replies, notification icons)") { Task { await model.pushWatchPreferences() } }
                Button("Save configuration to watch") { Task { await model.applyFitnessSettings() } }
                Button("Set time") { Task { await model.syncTime() } }
                Button("Send weather") { Task { await model.sendWeather() } }
            }
            .disabled(!model.isConnected)

            if !model.recentEvents.isEmpty {
                Section("From the watch") {
                    ForEach(model.recentEvents.prefix(20), id: \.self) { Text($0).font(.caption.monospaced()) }
                }
            }

            Section("Connection") {
                LabeledContent("Phase", value: model.phase.label)
                LabeledContent("Authenticated", value: model.authenticated ? "yes" : "no")
                if let id = model.identity {
                    LabeledContent("Model", value: "\(id.modelName) (\(id.modelNumber))")
                    LabeledContent("Firmware", value: id.firmware.raw)
                    LabeledContent("Serial", value: id.serialNumber).textSelection(.enabled)
                    if let sec = id.securityVersion { LabeledContent("Security", value: sec) }
                    DisclosureGroup("File versions") {
                        ForEach(id.supportedFileVersions.keys.sorted(), id: \.self) { major in
                            LabeledContent(String(format: "0x%02X", major), value: String(format: "0x%04X", id.supportedFileVersions[major]!))
                                .font(.caption.monospaced())
                        }
                    }
                }
            }
        }
        .navigationTitle("Developer")
        .navigationDestination(item: $page) { page in
            switch page {
            case "diagnostics": DiagnosticsView()
            case "requests": RequestTimelineView()
            case "sessions": LogSessionsView()
            default: LogView()
            }
        }
    }
}

struct JSONConsoleView: View {
    @Environment(AppModel.self) private var model
    @State private var text = #"{"push":{"set":{"myApp._.config.greeting":"hi"}}}"#
    @State private var result: String?

    /// Built with FossilKit's WatchJSON helpers, which mirror Gadgetbridge's requests.
    private var samples: [(String, String)] {
        func str(_ o: [String: Any]) -> String { (try? WatchJSON.serialize(o)).map { String(decoding: $0, as: UTF8.self) } ?? "{}" }
        return [
            ("Start an app (startAppOnWatch)", str(WatchJSON.startApp("timerApp"))),
            ("Select watchface (SelectedThemePutRequest)", str(WatchJSON.selectTheme("DefaultWatchface"))),
            ("Config for your own app", str(WatchJSON.push(["myApp._.config.greeting": "hi"]))),
        ]
    }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text).font(.caption.monospaced()).frame(minHeight: 140)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } footer: {
                Text("Sent as a JsonPutRequest (raw put to the next 0x05xx handle). Custom apps receive `push.set` keys as `<app>._.config.*`.")
            }
            Section("Examples") {
                ForEach(samples, id: \.0) { s in Button(s.0) { text = s.1 } }
            }
            Button("Send") {
                Task {
                    do { try await model.sendJSON(text); result = "Sent ✓" } catch { result = error.localizedDescription }
                }
            }
            .disabled(!model.isConnected)
            if let result { Text(result).font(.footnote) }
        }
        .navigationTitle("JSON console")
    }
}

struct FileBrowserView: View {
    @Environment(AppModel.self) private var model
    @State private var handleText = "0B00"
    @State private var shareURL: URL?

    private let known: [(String, UInt16)] = [
        ("Device info", 0x0B00),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(known, id: \.1) { item in
                    Button("\(item.0) · \(String(format: "0x%04X", item.1))") { fetch(item.1) }
                }
            } footer: {
                Text("Downloads a raw (unencrypted) file with FileGetRequest, header included, so you can share it for debugging. Encrypted files such as configuration and activity can't be read this way.")
            }
            Section("Custom handle (hex)") {
                TextField("0B00", text: $handleText).font(.body.monospaced()).textInputAutocapitalization(.characters)
                Button("Download") { UInt16(handleText.replacingOccurrences(of: "0x", with: ""), radix: 16).map(fetch) }
            }
        }
        .disabled(!model.isConnected)
        .navigationTitle("Watch files")
        .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
    }

    private func fetch(_ handle: UInt16) {
        Task { shareURL = await model.download(handle: handle) }
    }
}
