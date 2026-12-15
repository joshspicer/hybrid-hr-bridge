import SwiftUI

/// Live flight-recorder viewer: level / category / packet filters, search, follow mode, markers,
/// tap-through to packet detail and "everything in this request".
struct LogView: View {
    @Environment(AppModel.self) private var model
    @State private var minLevel: LogRecord.Level = .debug
    @State private var showPackets = false
    @State private var category: String?
    @State private var requestFilter: Int?
    @State private var search = ""
    @State private var follow = true
    @State private var selected: LogRecord?
    @State private var markerText = ""
    @State private var askingMarker = false
    @State private var shareURL: URL?

    private var filtered: [LogRecord] {
        let all = log.entries
        let result = all.filter { r in
            if let requestFilter { return r.reqId == requestFilter }
            if r.kind == .packet { if !showPackets { return false } } else if r.level < minLevel { return false }
            if let category, r.cat != category { return false }
            if !search.isEmpty, !r.line.localizedCaseInsensitiveContains(search) { return false }
            return true
        }
        return Array(result.suffix(3000))
    }

    var body: some View {
        let rows = filtered
        ScrollViewReader { proxy in
            List {
                if let requestFilter {
                    Button("Showing request #\(requestFilter) only — tap to clear", systemImage: "xmark.circle") { self.requestFilter = nil }
                        .font(.caption)
                }
                ForEach(rows) { r in
                    LogRow(record: r)
                        .contentShape(Rectangle())
                        .onTapGesture { selected = r }
                        .listRowInsets(EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8))
                        .id(r.seq)
                }
            }
            .listStyle(.plain)
            .searchable(text: $search, prompt: "Filter (text, handle, hex…)")
            .onChange(of: rows.last?.seq) { _, last in
                guard follow, let last else { return }
                proxy.scrollTo(last, anchor: .bottom)
            }
            .onAppear { if let last = rows.last?.seq { proxy.scrollTo(last, anchor: .bottom) } }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Toggle(isOn: $follow) { Label("Follow", systemImage: "arrow.down.to.line") }.toggleStyle(.button)
                Toggle(isOn: $showPackets) { Label("Packets", systemImage: "antenna.radiowaves.left.and.right") }.toggleStyle(.button)
                Spacer()
                Text("\(rows.count) shown").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .controlSize(.small)
            .padding(.horizontal).padding(.vertical, 6)
            .background(.bar)
        }
        .navigationTitle("Logs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { askingMarker = true } label: { Image(systemName: "mappin.and.ellipse") }
                    .accessibilityLabel("Add marker")
                filterMenu
                shareMenu
            }
        }
        .sheet(item: $selected) { r in
            LogDetailView(record: r) { reqId in selected = nil; requestFilter = reqId; showPackets = true }
        }
        .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        .alert("Add marker", isPresented: $askingMarker) {
            TextField("What are you about to do?", text: $markerText)
            Button("Add") { log.mark(markerText); markerText = "" }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Markers make it easy to find the moment in the log later (e.g. \"pressing top button now\").")
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("Minimum level", selection: $minLevel) {
                ForEach(LogRecord.Level.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            Toggle("BLE packets", isOn: $showPackets)
            Picker("Category", selection: $category) {
                Text("All categories").tag(String?.none)
                ForEach(log.categories, id: \.self) { Text($0).tag(String?.some($0)) }
            }
            Button("Clear view", systemImage: "trash", role: .destructive) { log.clear() }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
    }

    private var shareMenu: some View {
        Menu {
            Button("Diagnostics bundle (.zip)", systemImage: "archivebox") {
                shareURL = try? DiagnosticsBundle.make(model: model)
            }
            Button("This session's log (.jsonl)", systemImage: "doc.text") {
                FlightRecorder.shared.flush()
                shareURL = FlightRecorder.shared.sessionFile
            }
            Button("Copy shown lines", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = filtered.map(\.line).joined(separator: "\n")
                model.show("Copied \(filtered.count) lines")
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
    }
}

struct LogRow: View {
    let record: LogRecord

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Rectangle().fill(color).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(LogRecord.timeFormatter.string(from: record.t)).foregroundStyle(.secondary)
                    Text(tag).fontWeight(.semibold).foregroundStyle(color)
                }
                .font(.system(size: 10, design: .monospaced))
                Text(record.msg)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(record.level >= .warning ? color : .primary)
                    .lineLimit(record.kind == .packet ? 2 : 6)
                if let hex = record.hex {
                    Text(hex).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    private var tag: String {
        switch record.kind {
        case .packet:
            let arrow = record.dir == "tx" ? "→" : record.dir == "read" ? "⇠" : "←"
            return "\(arrow)\(record.ch ?? "")" + (record.req.map { " ‹\($0)›" } ?? "")
        case .marker: return "MARKER"
        default: return record.cat
        }
    }

    private var color: Color {
        switch record.kind {
        case .marker: return .purple
        case .packet: return record.dir == "tx" ? .blue : .teal
        case .phase: return .indigo
        case .event: return .orange
        default:
            switch record.level {
            case .error: return .red
            case .warning: return .orange
            case .info: return .green
            default: return .gray
            }
        }
    }
}

struct LogDetailView: View {
    let record: LogRecord
    let showRequest: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(record.msg).font(.body.monospaced()).textSelection(.enabled)
                }
                Section("Details") {
                    LabeledContent("Time", value: ISO8601Format.string(from: record.t))
                    LabeledContent("Level", value: record.level.rawValue)
                    LabeledContent("Kind", value: record.kind.rawValue)
                    LabeledContent("Category", value: record.cat)
                    if let dir = record.dir { LabeledContent("Direction", value: dir) }
                    if let ch = record.ch { LabeledContent("Characteristic", value: ch) }
                    if let req = record.req { LabeledContent("Request", value: "\(req) #\(record.reqId ?? 0)") }
                    if let d = record.dur { LabeledContent("Duration", value: "\(Int(d * 1000)) ms") }
                    if let e = record.err { LabeledContent("Error", value: e).foregroundStyle(.red) }
                    LabeledContent("Sequence", value: "\(record.seq)")
                }
                if let hex = record.hex, !hex.isEmpty {
                    Section("Bytes (\(hex.count / 2))") {
                        Text(Self.hexDump(hex)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        Button("Copy hex", systemImage: "doc.on.doc") { UIPasteboard.general.string = hex }
                    }
                }
                if let id = record.reqId {
                    Button("Show everything in this request", systemImage: "line.3.horizontal.decrease") { showRequest(id) }
                }
                Button("Copy line", systemImage: "doc.on.doc") { UIPasteboard.general.string = record.line }
            }
            .navigationTitle(record.kind == .packet ? "Packet" : "Log entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }

    /// "0000  02 ff 01 …" — 8 bytes per line fits a phone screen in monospace.
    static func hexDump(_ hex: String) -> String {
        let bytes = stride(from: 0, to: hex.count, by: 2).map { i -> String in
            let start = hex.index(hex.startIndex, offsetBy: i)
            return String(hex[start..<hex.index(start, offsetBy: min(2, hex.count - i))])
        }
        return stride(from: 0, to: bytes.count, by: 8).map { off in
            String(format: "%04x  ", off) + bytes[off..<min(off + 8, bytes.count)].joined(separator: " ")
        }.joined(separator: "\n")
    }
}
