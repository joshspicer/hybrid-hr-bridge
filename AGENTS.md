# AGENTS.md

Rules and guidelines for AI agents working on this repository.

## Project Overview

An iOS app (SwiftUI) for Fossil/Skagen Hybrid HR watches over Bluetooth Low Energy, plus a toolchain for building custom watch apps. The protocol is a port of [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge)'s `qhybrid` implementation.

## Architecture

```
FossilKit/                       Swift package: all protocol logic, no UI, testable on macOS
├── Sources/FossilKit/
│   ├── Core/          Bytes (LE reader/writer, hex), CRC32/CRC32C, AES (CBC/CTR), errors, FossilLog
│   ├── Transport/     WatchTransport protocol + Characteristic UUIDs
│   ├── Session/       WatchSession: serial request queue (one request in flight, like GB's queue)
│   ├── Requests/      One type per GB request: auth, file get/put/lookup/delete, encrypted variants
│   ├── Payloads/      Config items, alarms, notifications, JSON messages, assets, device info
│   ├── Apps/          .wapp container (WappFile), SDK project packing, installed-app list
│   ├── Images/        2-bit RLE/raw images, default notification icons
│   ├── Activity/      ActivityFileParser port (version 22)
│   ├── Events/        Watch → phone events on 3dda0006
│   └── Watch/         HybridHRWatch actor: GB init sequence + every feature as an async method
├── Sources/FossilBLE/           CoreBluetooth central + WatchTransport implementation
├── Sources/FossilSimulator/     Simulated watch (watch side of the protocol): tests + Demo Mode
├── Sources/AppEmulator/         Runs app.js in JavaScriptCore with a firmware model + layout renderer, linter, .hrtest
├── Sources/hrtool/              CLI: init/check/emulate/test/dev/build/pack/inspect/icon/install/simulate
└── Tests/FossilKitTests/        Unit + end-to-end tests against FossilSimulator, SDK golden file

apps/                            Example watch apps (SDK layout + tests/*.hrtest); `make -C apps`
hybridHRBridge/hybridHRBridge/   SwiftUI app
├── App/        AppModel (@Observable; connection lifecycle, events), actions, persistence
│   └── Logging/  FlightRecorder (os.Logger + session JSONL + live subscribers), LogManager, Diagnostics
├── Services/   Weather, music, calls, calendar, find-phone, DevServer (HTTP for hrtool)
├── Views/      Onboarding, Dashboard, Activity, Apps, Settings, Developer, Components
```

The app never builds protocol bytes itself. It calls `HybridHRWatch` methods, and anything protocol-level belongs in FossilKit with a test.

## Key Technical Details

- Service `3dda0001-957f-7d4a-34a6-74696673696d`. Characteristics:
  - 0002: connection parameters
  - 0003: file operations
  - 0004: file data
  - 0005: auth
  - 0006: events
- All integers are **little-endian**. File container: 12-byte header + payload + CRC32 trailer.
- Auth: AES-128-CBC, zero IV. Encrypted files use AES-CTR with an IV built from the phone and watch randoms (`EncryptedIV`). **File versions come from the watch's DEVICE_INFO**; never hard-code them.
- Watch status 5 is `VERIFICATION_FAIL` (bad CRC/version/length), not an auth error.

## Rules

### Ground everything in a primary source
ALWAYS CROSS-REFERENCE A RELIABLE PRIMARY SOURCE BEFORE ANY CHANGE. Don't guess or make up protocol values. Add a comment naming the source (e.g. `// FossilHRWatchAdapter.overwriteButtons`).

- **Gadgetbridge**: submodule `external/Gadgetbridge/`. Key path: `app/src/main/java/nodomain/freeyourgadget/gadgetbridge/service/devices/qhybrid/`.
- **Fossil-HR-SDK**: https://github.com/dakhnod/Fossil-HR-SDK, for the app format, runtime API and examples.
- If GB only *reads* a value (e.g. HR measurement mode 0x0E), don't write it.

### Test with the simulator
- New protocol features get a test in `FossilKit/Tests`. Where needed, teach `FossilSimulator` the watch side, following GB's expectations.
- When a real watch behaves differently from the simulator, fix the simulator too and add a fixture.

### Build before done
Features that don't compile aren't finished. Run all three:

```bash
cd FossilKit && swift test
cd hybridHRBridge && xcodebuild -project hybridHRBridge.xcodeproj -scheme hybridHRBridge \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
cd hybridHRBridge && xcodebuild test -project hybridHRBridge.xcodeproj -scheme hybridHRBridge \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'   # includes a Demo Mode UI test
```

UI conventions: the Watch tab is the everyday screen (status, quick actions, alarms, watch settings); Settings holds phone-side features, the watch's details and Developer. Watch settings have no Save buttons: edits to `settings` are queued per group (`AppModel+WatchSync.swift`: configuration vs. preferences) and pushed about a second later, or on the next connection; `WatchSyncFooter` shows when something is waiting. New settings fields need no migration: `AppSettings.decode` merges stored JSON over the defaults.

Launch arguments for automation: `-demoMode YES` (simulated watch), `-startTab watch|activity|apps|settings|developer` (developer opens Settings ▸ Developer), `-openPage buttons|notifications|replies|goals|workouts|general|alarms|about` (opens a watch-settings page on the Watch tab), and `-devServerToken <t>` (enables the HTTP dev server on :8080).

If a physical iPhone is connected, deploy and test live. [docs/E2E_TESTING.md](docs/E2E_TESTING.md) is the hardware checklist.

### Logging
See [docs/LOGGING.md](docs/LOGGING.md). In short:
- Packets, request spans, phases and events are traced automatically (`FossilTrace`, `TracingTransport`, `PacketDecoder`). Don't hand-log packets. To explain a new opcode, teach `PacketDecoder` and add a case to `TraceTests.testDecoderExplainsKnownFrames`.
- In FossilKit, use `FossilLog.debug/info/warning/error(category, message)`. In the app, use `log.info("Category", "…")` and `log.mark("…")` for markers.
- Everything goes to the always-on flight recorder: unified logging (Console.app), `Documents/Logs/*.jsonl`, the in-app viewer, and `hrtool logs -f`.
- Log the start, completion and failure of every operation, with durations, sizes, handles and status codes.
- Never log the watch key, auth randoms or tokens.

### Code organization
- **Maximum 400 lines per file** (target 200–300). Split by responsibility and use `Type+Feature.swift` extensions.
- One primary type per file. Feature folders use PascalCase.
- The app target uses `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so mark background-callable code `nonisolated`.
- The watch secret key lives in the Keychain (`KeyStore`), never in UserDefaults.

## Common Tasks

**New request type**
1. Find the Java class in GB (`requests/fossil_hr/…`) and note its file name.
2. Implement it in `FossilKit/Sources/FossilKit/Requests` or `Payloads`.
3. Expose it as a method on `HybridHRWatch` (`HybridHRWatch+Features.swift`).
4. Make the simulator accept it.
5. Test it.
6. Call it from `AppModel+Actions.swift` and add UI.

**New watch → phone event**: parse it in `Events/WatchEvent.swift`, auto-respond in `HybridHRWatch.handle(_:)` if GB does, and surface it in `AppModel.handle(_:)`.

**New file handle**: add it to `Requests/FileHandle.swift` with the GB `FileHandle.java` value.

**New watch app or emulator change**: apps live in `apps/<name>` (SDK layout + `tests/*.hrtest`). Run `make -C apps` (check + emulator tests + build). Firmware behaviour in `AppEmulator/FirmwareRuntime.swift` must come from the Fossil-HR-SDK `DOCUMENTATION.md` or its examples; cite which. To give an app phone data, answer its `req_data` type in `App/AppModel+AppRequests.swift`.
