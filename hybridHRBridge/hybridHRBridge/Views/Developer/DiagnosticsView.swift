import SwiftUI
import FossilKit
import FossilBLE
import Combine

/// Link health at a glance: what's connected, how well it's working, what failed last.
struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var stats: LinkStats.Snapshot?
    @State private var shareURL: URL?
    @State private var making = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        List {
            Section("Link") {
                LabeledContent("State", value: model.phase.label)
                if let since = model.connectedSince {
                    LabeledContent("Connected for") { Text(since, style: .relative) }
                }
                LabeledContent("Connections", value: "\(model.connectCount)")
                LabeledContent("Unexpected drops", value: "\(model.dropCount)")
                if let r = model.lastDropReason { LabeledContent("Last drop", value: r).foregroundStyle(.orange) }
                if let rssi = model.rssi {
                    LabeledContent("Signal (when connected)", value: "\(rssi) dBm · \(Self.quality(rssi))")
                }
                LabeledContent("Authenticated", value: model.authenticated ? "yes" : "no")
            }
            if let s = stats {
                Section("Traffic this connection") {
                    LabeledContent("Packets sent / received", value: "\(s.packetsSent) / \(s.packetsReceived)")
                    LabeledContent("Bytes sent / received", value: "\(Self.bytes(s.bytesSent)) / \(Self.bytes(s.bytesReceived))")
                    LabeledContent("Requests OK", value: "\(s.requestsOK)")
                    LabeledContent("Requests failed", value: "\(s.requestsFailed)")
                        .foregroundStyle(s.requestsFailed > 0 ? .orange : .primary)
                    if let e = s.lastError { LabeledContent("Last failure", value: e).foregroundStyle(.red) }
                }
            }
            Section("Log") {
                LabeledContent("Errors / warnings", value: "\(log.counts[.error, default: 0]) / \(log.counts[.warning, default: 0])")
                LabeledContent("Session file", value: FlightRecorder.shared.sessionFile.lastPathComponent).font(.caption)
            }
            Section {
                Button {
                    making = true
                    shareURL = try? DiagnosticsBundle.make(model: model)
                    making = false
                } label: {
                    Label(making ? "Preparing…" : "Share diagnostics bundle", systemImage: "archivebox")
                }
                Button("Add marker to log", systemImage: "mappin.and.ellipse") { log.mark("checkpoint from Diagnostics") }
            } footer: {
                Text("The bundle has the last 5 session logs (every BLE packet, decoded), crash and hang reports, raw activity files and a summary. It includes notification text and health data, so only share it with people you trust. The watch key is never logged.")
            }
        }
        .navigationTitle("Diagnostics")
        .onReceive(timer) { _ in stats = model.watch?.linkStats }
        .onAppear { stats = model.watch?.linkStats }
        .refreshable { model.rssi = await model.bleTransport?.readRSSI() }
        .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
    }

    static func bytes(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }

    static func quality(_ rssi: Int) -> String {
        rssi >= -60 ? "excellent" : rssi >= -70 ? "good" : rssi >= -80 ? "fair" : "weak"
    }
}

/// Every protocol request as a span: name, duration, outcome. Slow or failed steps stand out.
struct RequestTimelineView: View {
    private struct Span: Identifiable {
        let id: Int
        let name: String
        let start: Date
        let duration: Double
        let error: String?
    }

    private var spans: [Span] {
        log.entries.compactMap { r in
            guard r.kind == .request, let d = r.dur, let id = r.reqId else { return nil }
            return Span(id: id, name: r.req ?? "?", start: r.t.addingTimeInterval(-d), duration: d, error: r.err)
        }.reversed()
    }

    var body: some View {
        let all = spans
        let longest = max(all.map(\.duration).max() ?? 1, 0.001)
        List {
            if all.isEmpty { Text("No requests yet. Connect to a watch.").foregroundStyle(.secondary) }
            ForEach(all) { s in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Image(systemName: s.error == nil ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(s.error == nil ? .green : .red)
                        Text(s.name).font(.callout.monospaced())
                        Spacer()
                        Text("\(Int(s.duration * 1000)) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    GeometryReader { g in
                        Capsule().fill(s.error == nil ? Color.accentColor.opacity(0.6) : .red.opacity(0.6))
                            .frame(width: max(3, g.size.width * s.duration / longest))
                    }
                    .frame(height: 4)
                    HStack {
                        Text(LogRecord.timeFormatter.string(from: s.start))
                        Text("#\(s.id)")
                        if let e = s.error { Text(e).foregroundStyle(.red).lineLimit(2) }
                    }
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Requests")
    }
}

/// Session logs from earlier launches (also in Files ▸ On My iPhone ▸ Hybrid HR Bridge ▸ Logs).
struct LogSessionsView: View {
    @State private var sessions: [URL] = []
    @State private var shareURL: URL?

    var body: some View {
        List(sessions, id: \.self) { url in
            NavigationLink {
                SessionLogView(url: url)
            } label: {
                VStack(alignment: .leading) {
                    Text(url.deletingPathExtension().lastPathComponent).font(.callout.monospaced())
                    Text(size(url)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .swipeActions { Button("Share", systemImage: "square.and.arrow.up") { shareURL = url } }
        }
        .navigationTitle("Sessions")
        .onAppear { FlightRecorder.shared.flush(); sessions = FlightRecorder.shared.sessions() }
        .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
    }

    private func size(_ url: URL) -> String {
        let n = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}

struct SessionLogView: View {
    let url: URL
    @State private var records: [LogRecord] = []
    @State private var showPackets = false
    @State private var search = ""
    @State private var selected: LogRecord?

    var body: some View {
        let shown = records.filter { (showPackets || $0.kind != .packet) && (search.isEmpty || $0.line.localizedCaseInsensitiveContains(search)) }
        List(shown.suffix(5000)) { r in
            LogRow(record: r).onTapGesture { selected = r }
        }
        .listStyle(.plain)
        .searchable(text: $search)
        .toolbar { Toggle(isOn: $showPackets) { Image(systemName: "antenna.radiowaves.left.and.right") } }
        .navigationTitle(url.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .task { records = await Task.detached { FlightRecorder.decodeSession(url) }.value }
        .sheet(item: $selected) { LogDetailView(record: $0) { _ in } }
    }
}
