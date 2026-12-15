> [!WARNING]
> Work in progress. The protocol layer is a careful port of Gadgetbridge and is tested against a simulated watch, but real-hardware testing is just starting. See [docs/E2E_TESTING.md](docs/E2E_TESTING.md).

# Hybrid HR Bridge

An iOS companion app for Fossil and Skagen **Hybrid HR** watches, built on the protocol reverse-engineered by [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge). It also includes a toolchain for **building and installing your own watch apps**.

## Features

✅ means implemented and tested against the simulated watch. Real-hardware results are tracked in [docs/E2E_TESTING.md](docs/E2E_TESTING.md).

| Area | Status |
|---|---|
| Pair, authenticate (AES key), on-watch confirmation, auto-reconnect, background BLE | ✅ |
| Activity sync: steps, heart rate, calories, workouts; charts and history; Apple Health export | ✅ |
| Time, units, step goal, vibration, inactivity reminder, workout detection | ✅ |
| Install / uninstall / open apps, switch watchfaces, download `.wapp` from watch | ✅ |
| Button assignments, alarms (with optional iPhone backup alarm, iOS 26), quick replies | ✅ |
| Siri and Shortcuts: alarms, find watch, open an app, sync | ✅ |
| Notifications: icons and filters, test notifications, incoming calls (CallKit) | ✅ (app notifications go through iOS ANCS, see below) |
| Music controls ↔ Apple Music | ✅ |
| Weather (Open-Meteo, no API key), calendar events, "ring my phone" | ✅ |
| Commute app | Destinations only; it answers "no route yet" (no routing source) |
| **Custom apps**: `hrtool init/check/emulate/test/dev/build/install`, Mac emulator, Wi-Fi dev server | ✅ |
| Demo Mode: the whole app running against a simulated watch | ✅ |

> **About notifications:** iOS doesn't let third-party apps read other apps' notifications. Turn on *Settings ▸ Bluetooth ▸ ⓘ (your watch) ▸ Share System Notifications*, and the watch reads them directly from iOS over ANCS.

## Repository layout

```
FossilKit/                Swift package (iOS 17+ / macOS 14+), no UI
  Sources/FossilKit       protocol: crypto, file transfer, requests, payloads, .wapp, images, activity parser
  Sources/FossilBLE       CoreBluetooth transport
  Sources/FossilSimulator a simulated Hybrid HR (watch side of the protocol) used by tests and Demo Mode
  Sources/AppEmulator     runs a watch app's app.js on the Mac (firmware model, layout renderer, linter)
  Sources/hrtool          CLI for building, testing and installing custom watch apps
  Tests/                  unit and end-to-end tests, including byte-for-byte checks against the Fossil-HR-SDK packer
hybridHRBridge/           SwiftUI app (iOS 18+) on top of FossilKit
apps/                     example watch apps with emulator tests (World Clock, Glance)
tools/                    build-jerry-snapshot.sh (JerryScript 2.1 compiler for watch apps)
docs/                     protocol spec, e2e checklist, custom-app guide
```

## Getting started

1. **Get your watch key** (16 bytes, used once per watch). See [Gadgetbridge's guide to getting the key](https://gadgetbridge.org/basics/pairing/fossil-server/). If the watch is already paired with Gadgetbridge, copy the key from its device settings, or with ADB:
   ```bash
   adb shell "run-as nodomain.freeyourgadget.gadgetbridge cat /data/data/nodomain.freeyourgadget.gadgetbridge/shared_prefs/DEVICE_[MAC_ADDRESS].xml" | grep authkey
   ```
   Without a key you can still connect, install apps, send notifications and use music controls.
2. **Build and run** on an iPhone (open `hybridHRBridge/hybridHRBridge.xcodeproj` in Xcode, select your device, then Run). In the simulator, choose **Try Demo Mode**.
3. Unpair the watch from the Fossil/Skagen app, tap **Scan**, pick the watch, paste the key, then **Connect**.

```bash
# Tests
cd FossilKit && swift test
cd hybridHRBridge && xcodebuild test -project hybridHRBridge.xcodeproj -scheme hybridHRBridge \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

## Building your own watch app

```bash
cd FossilKit && swift build -c release
mkdir -p ~/.local/bin && cp .build/release/hrtool ~/.local/bin/
../tools/build-jerry-snapshot.sh         # once: builds jerry-snapshot (JerryScript v2.1.0)

hrtool init myApp --title "My App"       # app.js, layout, icons, tests, Makefile
hrtool emulate myApp                     # run it on the Mac (keys t/m/b; screen shown inline)
hrtool test myApp                        # scripted tests in myApp/tests/*.hrtest
hrtool dev myApp                         # every save: check → test → build → install → open on the watch
```

Example apps (World Clock, Glance) with tests are in [apps/](apps); `make -C apps` checks, tests and builds them all.

Turn on the dev server in the app under *Settings ▸ Developer ▸ Dev Server*; it shows the address and token. The full guide is in [docs/CUSTOM_APPS.md](docs/CUSTOM_APPS.md).

## References

- [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge): `service/devices/qhybrid` is the source of truth for the protocol.
- [Fossil-HR-SDK](https://github.com/dakhnod/Fossil-HR-SDK): app format, runtime API, example apps.
- [docs/PROTOCOL_SPECIFICATION.md](docs/PROTOCOL_SPECIFICATION.md)

## License

For educational and interoperability purposes. Not affiliated with Gadgetbridge, Fossil or Skagen.
