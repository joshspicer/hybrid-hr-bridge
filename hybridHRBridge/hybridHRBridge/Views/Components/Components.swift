import SwiftUI
import FossilKit

struct BusyBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let busy = model.busy {
            HStack(spacing: 10) {
                if let p = model.uploadProgress {
                    ProgressView(value: p).frame(width: 60)
                    Text("\(busy) · \(Int(p * 100))%")
                } else {
                    ProgressView()
                    Text(busy)
                }
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.thinMaterial, in: Capsule())
            .padding(.top, 4)
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityIdentifier("busyBanner")
        }
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let toast = model.toast {
            Label(toast.message, systemImage: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(toast.isError ? .white : .primary)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(toast.isError ? AnyShapeStyle(.red.gradient) : AnyShapeStyle(.regularMaterial),
                            in: RoundedRectangle(cornerRadius: 14))
                .shadow(radius: 6, y: 2)
                .padding(.horizontal).padding(.bottom, 70)
                .onTapGesture { model.toast = nil }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("toast")
        }
    }
}

/// Connection status: a colored dot and a short phrase.
struct LinkStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .animation(.default, value: text)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("linkStatus")
    }

    private var color: Color {
        switch model.link {
        case .connected: return model.authenticated ? .green : .orange
        case .connecting, .reconnecting: return .yellow
        case .failed: return .red
        case .idle: return .gray
        }
    }

    private var searching: String { model.bluetoothProblem == nil ? "Looking for your watch…" : "No Bluetooth" }

    private var text: String {
        switch model.link {
        case .connected:
            if case .waitingForWatchConfirmation = model.phase { return "Confirm on watch…" }
            return model.authenticated ? "Connected" : "Connected · limited"
        case .connecting:
            switch model.phase {
            case .waitingForWatchConfirmation: return "Press a button on the watch"
            case .disconnected: return searching // no Bluetooth link yet; this can wait until the watch is in range
            default: return "Connecting…"
            }
        case .reconnecting: return searching
        case .failed: return "Not connected"
        case .idle: return "Not connected"
        }
    }
}

/// Renders a watch 2-bit image (icon/background) for previews.
struct WatchImageView: View {
    let image: GrayImage
    var size: CGFloat = 44
    var background: Color = .black

    var body: some View {
        Group {
            if let cg = image.cgImage() {
                Image(decorative: cg, scale: 1).resizable().interpolation(.none)
            } else {
                Image(systemName: "questionmark.square.dashed").resizable()
            }
        }
        .scaledToFit()
        .frame(width: size, height: size)
        .background(background, in: RoundedRectangle(cornerRadius: size / 5))
    }
}

struct StatTile: View {
    let title: String
    let value: String
    let systemImage: String
    var tint: Color = .accentColor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage).font(.caption).foregroundStyle(tint)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

extension WatchPhase {
    var label: String {
        switch self {
        case .connecting: return "connecting"
        case .readingDeviceInfo: return "reading device info"
        case .authenticating: return "authenticating"
        case .waitingForWatchConfirmation: return "waiting for confirmation"
        case .initializing: return "initializing"
        case .ready(let auth): return auth ? "ready" : "ready (unauthenticated)"
        case .disconnected: return "disconnected"
        case .failed(let s): return "failed: \(s)"
        }
    }
}
