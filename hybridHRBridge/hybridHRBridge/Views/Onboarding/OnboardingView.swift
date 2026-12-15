import SwiftUI
import FossilKit
import FossilBLE

/// First run: find the watch, enter its key, connect. Demo Mode needs no hardware.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var found: [DiscoveredWatch] = []
    @State private var scanning = false
    @State private var scanError: String?
    @State private var selected: DiscoveredWatch?
    @State private var scanTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "applewatch.radiowaves.left.and.right").font(.system(size: 44)).foregroundStyle(.tint)
                        Text("Pair your Hybrid HR").font(.title2.bold())
                        Text("Unpair the watch from the Fossil/Skagen app first. Keep it close to the phone — only one phone can be connected at a time.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    ForEach(found) { w in
                        Button { selected = w } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(w.name).font(.headline)
                                    Text(w.alreadyConnected ? "Connected to this iPhone" : "Signal \(w.rssi) dBm")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    if found.isEmpty {
                        HStack {
                            if scanning { ProgressView().padding(.trailing, 6) }
                            Text(scanning ? "Looking for watches…" : (scanError ?? "No watches found yet"))
                                .foregroundStyle(scanError == nil ? Color.secondary : Color.red)
                        }
                    }
                } header: {
                    HStack {
                        Text("Nearby watches")
                        Spacer()
                        Button(scanning ? "Stop" : "Scan") { scanning ? stopScan() : startScan() }.font(.caption.bold())
                    }
                }

                Section {
                    Button {
                        Task { await model.pair(.demo, key: nil) }
                    } label: {
                        Label("Try Demo Mode", systemImage: "play.rectangle")
                    }
                    .accessibilityIdentifier("demoMode")
                } footer: {
                    Text("Demo Mode runs a simulated watch inside the app so you can explore every screen, install apps and sync activity without hardware.")
                }
            }
            .navigationTitle("Hybrid HR Bridge")
            .sheet(item: $selected) { watch in
                KeyEntrySheet(watch: watch, initialKey: Self.launchKey) { key in
                    stopScan()
                    selected = nil
                    Task { await model.pair(KnownWatch(id: watch.id, name: watch.name), key: key) }
                }
            }
            .onDisappear { stopScan() }
        }
    }

    /// Debug builds only: `-watchKey <hex or base64>` pre-fills the key sheet, so a first run on a
    /// test watch can be launched from the Mac (`xcrun devicectl device process launch … -watchKey …`).
    /// Launch arguments live in the volatile argument domain, so nothing is persisted.
    private static var launchKey: String {
        #if DEBUG
        UserDefaults.standard.string(forKey: "watchKey") ?? ""
        #else
        ""
        #endif
    }

    private func startScan() {
        scanError = nil
        scanning = true
        scanTask = Task {
            do {
                let stream = try await model.bluetooth().scan()
                for await w in stream {
                    if let i = found.firstIndex(where: { $0.id == w.id }) { found[i] = w } else { found.append(w) }
                }
            } catch {
                scanError = error.localizedDescription
            }
            scanning = false
        }
    }

    private func stopScan() {
        model.bluetooth().stopScan()
        scanTask?.cancel()
        scanning = false
    }
}

/// The 16-byte key authenticates the phone to the watch (needed for activity, time, settings and notifications config).
struct KeyEntrySheet: View {
    let watch: DiscoveredWatch
    var initialKey: String = ""
    let onConnect: (Data?) -> Void
    @State private var keyText = ""
    @Environment(\.dismiss) private var dismiss

    private var parsed: Data? { KeyStore.parse(keyText) }
    private var isValid: Bool { keyText.isEmpty || parsed != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. 0x0123456789abcdef0123456789abcdef", text: $keyText, axis: .vertical)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("keyField")
                    if !isValid {
                        Text("The key is 32 hex characters (16 bytes), or the secretKey from the Fossil server.").font(.caption).foregroundStyle(.red)
                    }
                } header: {
                    Text("Watch key")
                } footer: {
                    Text("""
                    Get it once via Gadgetbridge (gadgetbridge.org ▸ Pairing ▸ Fossil server), or copy it from a watch already paired with Gadgetbridge. It is stored in the Keychain.

                    Without a key the app can still install apps, show notifications and control music, but can't sync activity, set the time or change settings.
                    """)
                }
                if let parsed {
                    Section { LabeledContent("Parsed", value: parsed.hex).font(.caption.monospaced()) }
                }
            }
            .navigationTitle(watch.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") { onConnect(parsed) }.disabled(!isValid)
                }
            }
            .onAppear { keyText = initialKey }
        }
        .presentationDetents([.medium, .large])
    }
}
