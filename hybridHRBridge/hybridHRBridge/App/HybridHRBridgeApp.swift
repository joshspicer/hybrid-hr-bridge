import SwiftUI
import UserNotifications
import FossilKit

@main
struct HybridHRBridgeApp: App {
    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        _ = LogManager.shared // route FossilKit logs before anything connects
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared // before launch finishes, to get the tap
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { url in
                    if url.scheme == "hybridhrbridge", url.host == "shortcut-result" {
                        Task { await model.handleShortcutResult(url) } // back from Shortcuts (x-callback)
                        return
                    }
                    // .wapp files shared to the app ("Open in Hybrid HR Bridge")
                    guard url.pathExtension.lowercased() == "wapp" else { return }
                    Task { await model.installFile(at: url) }
                }
                .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(phase) }
        }
        .backgroundTask(.appRefresh(BackgroundWork.refreshID)) { await BackgroundWork.refresh() }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    /// `-startTab apps` selects a tab at launch (screenshots / UI tests). `developer` opens Settings ▸ Developer.
    @State private var tab = { () -> String in
        let t = UserDefaults.standard.string(forKey: "startTab") ?? "watch"
        return t == "developer" ? "settings" : t
    }()

    var body: some View {
        Group {
            if model.settings.knownWatch == nil {
                OnboardingView()
            } else {
                TabView(selection: $tab) {
                    Tab("Watch", systemImage: "watch.analog", value: "watch") { NavigationStack { DashboardView() } }
                    Tab("Activity", systemImage: "figure.walk", value: "activity") { NavigationStack { ActivityView() } }
                    Tab("Apps", systemImage: "square.grid.2x2", value: "apps") { NavigationStack { AppsView() } }
                    Tab("Settings", systemImage: "gearshape", value: "settings") { NavigationStack { SettingsView() } }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { BusyBanner() }
        .overlay(alignment: .bottom) { ToastView() }
        .alert(model.ringingPhoneAlarm?.title ?? "Alarm", isPresented: Binding(
            get: { model.ringingPhoneAlarm != nil }, set: { _ in })) {
            Button(model.ringingPhoneAlarm?.ringsAt == nil ? "Stop" : "I'm Up") {
                if #available(iOS 26.0, *), let id = model.ringingPhoneAlarm?.id { PhoneAlarmScheduler.shared.stop(id) }
            }
        } message: {
            if let at = model.ringingPhoneAlarm?.ringsAt {
                Text("Your watch alarm went off. This iPhone rings at \(at) unless you're up.")
            } else {
                Text("iPhone backup alarm")
            }
        }
        .animation(.snappy, value: model.busy)
        .animation(.snappy, value: model.toast)
    }
}
