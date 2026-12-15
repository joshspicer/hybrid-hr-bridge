import SwiftUI

/// In-app summary of the custom-app workflow (full guide: docs/CUSTOM_APPS.md).
struct BuildAppGuideView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                Text("Watch apps are JavaScript (ES5) compiled to a JerryScript 2.1 snapshot and packed with layouts and 2-bit icons into a .wapp file. `hrtool` (in the repo's FossilKit package) does all of it on your Mac.")
                    .font(.callout)
            }
            step(1, "Install the tools (once)", """
            cd FossilKit && swift build -c release
            mkdir -p ~/.local/bin && cp .build/release/hrtool ~/.local/bin/
            ../tools/build-jerry-snapshot.sh
            """)
            step(2, "Create an app", "hrtool init myApp --title \"My App\"\ncd myApp && $EDITOR app.js")
            step(3, "Try it on your Mac", "hrtool emulate .     # buttons: t m b\nhrtool test .        # tests/*.hrtest")
            step(4, "Run it on your watch", "export HR_PHONE=\(model.services.devServer.url ?? "http://<iphone-ip>:\(model.settings.devServerPort)")\nexport HR_TOKEN=\(model.settings.devServerEnabled ? model.settings.devServerToken : "<token>")\nhrtool dev .         # reinstalls on every save")
            Section {
                if model.settings.devServerEnabled {
                    Label("Dev Server is on", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("Turn on the Dev Server") {
                        model.settings.devServerEnabled = true
                        model.services.applySettings()
                    }
                }
            } footer: {
                Text("Or build it with `hrtool build .`, AirDrop the .wapp to your iPhone and pick it with Apps ▸ +. Open it from the watch's app menu, or assign it to a button under Watch ▸ Buttons. Examples are in the repo's apps/ folder.")
            }
        }
        .navigationTitle("Build your own app")
    }

    private func step(_ n: Int, _ title: String, _ code: String) -> some View {
        Section("\(n). \(title)") {
            Text(code)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
