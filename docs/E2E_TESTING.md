# Real-hardware test plan

Everything below passes against `FossilSimulator` (the simulated watch used by `swift test` and Demo Mode). This list covers what only a real watch can confirm, in the order to try it. **If a step fails, the steps after it usually fail too**, so stop at the first failure and look at the log.

## Setup

1. Unpair the watch from the Fossil/Skagen app (and from Gadgetbridge, if used). Only one phone can be connected at a time.
2. In iOS *Settings ▸ Bluetooth*, "Forget" any old pairing with the watch.
3. Build to the iPhone from Xcode. In the app, turn on *Settings ▸ Developer ▸ Dev Server*. Logging is always on, with every packet recorded and decoded.
4. On the Mac, follow the log live while testing (details in [LOGGING.md](LOGGING.md)):
   ```bash
   export HR_PHONE=http://<iphone-ip>:8080 HR_TOKEN=<token>   # "Copy hrtool command" in the app
   hrtool logs -f --packets            # everything, decoded
   hrtool mark "step 7: set time"      # bookmark each checklist step
   ```
   Without Wi-Fi, use Console.app over USB with the filter `subsystem:com.joshspicer.hybridHRBridge`.
5. When something fails, run `hrtool diag -o step-N.zip` right away. The zip has the session logs, crash reports and raw activity.

## Checklist

| # | Step | Expect | If it fails, look at |
|---|---|---|---|
| 1 | Scan | Watch appears (name "Hybrid HR…", or "connected to this iPhone" if iOS already holds it) | `BLECentral.scan` filters: name prefixes and the 3dda0001 service |
| 2 | Connect **without** a key | Connected, not authenticated. Apps list loads. | GATT discovery (`BLETransport`: missing characteristics error), MTU, `listApplications` lookup 0x15 |
| 3 | Device info | Model + firmware shown in Settings ▸ (your watch) and Settings ▸ Developer ▸ Connection; file versions listed | `DeviceInfo` parser, file 0x0B00 |
| 4 | Install a `.wapp` (`hrtool install` with the SDK's timer example) | Progress bar → "Installed", app appears | Watch status code in the log: `VERIFICATION_FAIL` = CRC or file version, `SIZE_OVER_LIMIT` = too big |
| 5 | Test notification | Appears on the watch with generic icon | 0x0701 icons and 0x0C00 filters pushed? (filters must be set before play) |
| 6 | Set the key (Settings ▸ Change watch key), reconnect | **Watch vibrates and asks to confirm** (fw ≥ 2.22). Press a button. → "Connected" (green) | `AuthenticationRequest`, `[03 02 status]` reply. Status 5 = wrong key. Turn off *Ask for confirmation on watch* to isolate. |
| 7 | Set time | Watch hands move to the correct time | Encrypted put to 0x0800: IV / AES-CTR. Log shows `FilePut … crc32` then status. |
| 8 | Pull to refresh on the dashboard | Battery % and steps appear | **Encrypted get**: log line `IV summand` (0x1E–0x2F). If there's a CRC mismatch, see the note in `FileGet.swift`. |
| 9 | Sync activity | "Synced N minutes". Charts fill. Raw file saved in Files ▸ Hybrid HR Bridge ▸ activity-raw | `ActivityParser`. Keep the `.bin`: it reproduces offline (`ActivityParser.parse(data)`). |
| 10 | Watch ▸ Goals & Reminders: goal 8000; Vibration & Units: High (saves on its own, log shows `[Settings] saved to watch: configuration`) | Watch's wellness app shows the new goal | Config item encodings (`Configuration.swift`) |
| 11 | Alarms ▸ add one 2 min ahead ▸ Save | Watch vibrates on time | Alarm file version (0x0A) |
| 12 | Watch ▸ Buttons ▸ Top press = Timer (saves on its own) | Top button opens timer | `master._.config.buttons` JSON; fw < 2.19 uses `single_click` |
| 13 | Apps ▸ tap a watchface | Face changes | `themeApp._.config.selected_theme` |
| 14 | Music: play in Apple Music, toggle *Music controls* | Title on the watch music app; play/pause from the watch works | 0x0400 music info, events `[02 05 cmd]` echo |
| 15 | Find my watch | Watch vibrates until a button press | ConfirmOnDevice (fw ≥ 2.22) |
| 16 | Ring-my-phone app on the watch | Phone plays a beep | `ringMyPhone` JSON request |
| 17 | Weather (allow location) | Watch weather app shows the city + temperature | `weatherInfo` request → response JSON |
| 18 | Walk away and come back | Reconnects automatically (status "Reconnecting…") | `BLECentral.onDisconnect`, state restoration |
| 19 | Kill the app, leave the watch in range | iOS relaunches the app in the background on reconnect | Background mode `bluetooth-central`, restore identifier |
| 20 | Notifications from other apps | Turn on *Share System Notifications* in iOS Bluetooth settings | ANCS is handled by the watch firmware, not this app |
| 21 | `hrtool dev apps/worldclock` (HR_PHONE/HR_TOKEN set), then press bottom twice on the watch | App installs and opens by itself; hands jump to New York time | `startApp` JSON; if the hands don't move, the emulator's `response.move` model is wrong |
| 22 | `hrtool install` glance, open it on the watch | "Asking your phone..." then your next event / alarm / steps | Log line `AppRequest glanceApp asked for data`. If it's logged but the watch keeps waiting, the `res.set` reply doesn't reach custom apps |
| 23 | Compare the watch with `hrtool emulate apps/glance` | Same text, roughly the same layout | Emulator layout guesses (`LayoutRenderer`); note differences in docs/CUSTOM_APPS.md |

## Things that are guesses until confirmed on hardware

- **Write type.** We use write-without-response wherever a characteristic offers it, which matches Android's default for such characteristics (what Gadgetbridge gets). If file transfers stall, try `.withResponse` in `BLETransport.write`.
- **Bonding/ANCS.** iOS may show a pairing dialog the first time an encrypted characteristic is touched; accept it.
- **Packet pacing.** Without-response writes wait on `canSendWriteWithoutResponse`. Large installs (~50 KB) are the stress test.
- **Activity parser on firmware other than v22.** Raw files are saved so they can become test fixtures.

## Turning a failure into a test

1. Save the raw bytes: the raw activity file, or the packets of the failing request (`hrtool decode session.jsonl --req <id> --bytes`).
2. Add them under `FossilKit/Tests/FossilKitTests/Fixtures/`.
3. Teach `FossilSimulator` the watch behaviour you saw, if it differs, so the regression stays covered.
