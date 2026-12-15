# Logging and live debugging

Everything the app and the protocol do goes through one **flight recorder** (`App/Logging/FlightRecorder.swift`). It is always on, so when something goes wrong with a real watch the evidence is already there. You don't have to reproduce the problem with a verbose switch turned on.

The design borrows from tools that already work well:

| Idea | Taken from |
| --- | --- |
| Always-on file log, one-tap "share log", privacy warning | Gadgetbridge (*Write log files*, *Share log*) |
| One log per session, markers you add while testing, levels including protocol traffic | nRF Logger |
| `os.Logger` subsystem/categories, so you can stream live in Console.app | Apple unified logging |
| Decode every packet in protocol terms, attributed to the request that sent it | Wireshark-style dissectors |
| Crash and hang reports from the field | MetricKit |

## What is recorded

Every record has `seq`, `t` (ms precision), `level` (trace, debug, info, warning, error), `kind`, `cat` and `msg`:

| kind | What it is |
| --- | --- |
| `log` | Normal app or protocol messages, e.g. `[BLE] GATT ready — max write 244 B …` |
| `packet` | Every BLE write, notification and read: direction, characteristic (`0002`…`0007`, `HR`, `FW`…), full hex, a decoded summary (`file put init 0x15FE 2822 B`, `auth result: SUCCESS`, `transfer done 0x0800 status=VERIFICATION_FAIL`), and the request that owned the link (`req`, `reqId`) |
| `request` | Start and finish of each protocol request, with duration and error (`✘ FileEncryptedGet CONFIGURATION(0x0800) 15000 ms — timed out`) |
| `phase` | Connection phase changes (`readingDeviceInfo` → `authenticating` → `ready`) |
| `event` | Watch-initiated events (button presses, music commands, app requests) |
| `marker` | A note you add while testing (`📍 pressing top button now`) |

The recorder writes to four places:

1. **Unified logging**: subsystem `com.joshspicer.hybridHRBridge`, one category per `cat`. Messages are `.public`, because secrets are never logged.
2. **Session files**: `Documents/Logs/session-YYYYMMDD-HHMMSS.jsonl`, one per launch. The newest 20 are kept, each capped at 40 MB. You can see them in *Files ▸ On My iPhone ▸ Hybrid HR Bridge ▸ Logs*. Writes are buffered and flushed every second.
3. **In-app viewer**: a ring buffer of the last 15k records.
4. **Live subscribers**: the dev server's `/logs/stream`.

FossilKit stays UI-agnostic. It emits text logs through `FossilLog` and structured events through `FossilTrace`. `TracingTransport` wraps every link (BLE or simulator), so packets are captured the same way everywhere. `hrtool --trace` uses the same events on the Mac.

## Watching a live session

### From the Mac, over Wi-Fi (recommended)

Enable *Settings ▸ Developer ▸ Dev Server* in the app and tap *Copy hrtool command*, then:

```bash
export HR_PHONE=http://<iphone-ip>:8080 HR_TOKEN=<token>
hrtool logs -f                       # live, colored; reconnects if the app backgrounds
hrtool logs -f --packets             # …plus every BLE packet, decoded
hrtool logs -f --level warning       # only problems
hrtool logs -f --cat BLE,Request     # selected categories
hrtool logs -f --grep 0x0800 --packets --bytes   # follow one file handle, with full hex
hrtool logs -f --json | jq .         # raw JSONL records
hrtool mark "pressing top button"    # drop a marker into the timeline
```

`curl` works too:

```bash
curl -N -H "Authorization: Bearer $HR_TOKEN" "$HR_PHONE/logs/stream?packets=1&backlog=100"
```

Query parameters: `level`, `packets=1`, `cat=A,B`, `grep`, `since=<seq>`, `format=jsonl`, `backlog=N` (stream only), `lines=N` (`/logs` only).

### From the Mac, over USB (Console.app)

Plug the iPhone into the Mac, open **Console.app**, select the iPhone, click *Start*, and filter with `subsystem:com.joshspicer.hybridHRBridge`. To see packet records, also choose *Action ▸ Include Debug Messages*. This works even when Wi-Fi is not available, and it shows iOS's own Bluetooth messages in the same window (filter `process:bluetoothd`).

### On the phone

*Developer* tab:

- **Live log** has filters (level, category, packets), search, *Follow*, and markers (📍). Tap a row to see the full hex dump and decode, then *Show everything in this request*.
- **Request timeline** lists every protocol request with its duration and outcome. Slow or failed steps stand out.
- **Diagnostics** shows connection count, unexpected drops and the last drop reason, RSSI (pull to refresh), packets, bytes and request counters, and the last failure.
- **Previous sessions** opens or shares the log of an earlier launch, e.g. the one that crashed.

## Diagnostics bundle

*Diagnostics ▸ Share diagnostics bundle*, or `hrtool diag -o bundle.zip`, produces a zip containing:

- `logs/`: the last 5 session JSONL files
- `metrickit/`: crash, hang and CPU/disk-exception reports (MetricKit delivers them on the next launch)
- `activity-raw/`: the last 5 raw activity files (for parser repros)
- `summary.json`: app and iOS version, device model, watch identity and firmware, link counters, recent failures, and settings (dev-server token redacted)
- `recent.txt`: the last 3000 lines as text

Read it on the Mac:

```bash
hrtool decode logs/session-…jsonl                  # all non-packet records + summary of failures
hrtool decode logs/session-…jsonl --level warning
hrtool decode logs/session-…jsonl --req 42         # every packet of request #42
hrtool decode logs/session-…jsonl --packets --grep 15fe
hrtool decode --hex 030200 --ch 0005 --rx          # explain one raw packet → "auth result: SUCCESS"
```

## When you need lower-level capture

The flight recorder sees what CoreBluetooth hands the app. If you suspect something below that (connection parameters, MTU exchange, the link dropping, or ANCS notifications that the app never sees), capture HCI traffic:

1. Install Apple's **Bluetooth logging profile** on the iPhone (from the Apple developer site, *Profiles and Logs*) and reboot.
2. Option A: on a Mac with Xcode's *Additional Tools*, open **PacketLogger** and choose *File ▸ New iOS Trace* with the phone connected by USB. You get live HCI and ATT traffic, with ANCS decoded.
3. Option B: reproduce the problem, trigger a sysdiagnose (both volume buttons + side button for about 1 s), and open the `bluetoothd-hci-*.pklg` from the sysdiagnose in PacketLogger.
4. To use Wireshark: in PacketLogger, *File ▸ Export ▸ btsnoop*. `idevicebtlogger` (libimobiledevice) can also stream HCI to a pcap.

If PacketLogger captures zero packets, reinstall the profile and reboot. That is a known issue.

Payloads on `3dda0003` and `3dda0004` are readable as-is. Encrypted file contents (configuration, activity) are AES-CTR and only make sense in the app's own log, where they are decoded.

## Privacy

As Gadgetbridge warns about its logs, **these logs contain personal data**: notification text, calendar titles, heart rate and step data, and the watch's serial number. The watch key is never logged. If you add logging, keep it that way: don't log `secretKey`, decrypted auth randoms, or dev-server tokens. Session files stay on the phone until you share them. Share bundles only with people you trust.

## Adding logging

- FossilKit: `FossilLog.info("Category", "…")`. Protocol traffic is already traced, so don't log packets by hand.
- App: `log.info("Category", "…")`, `log.warning`, `log.error`, `log.debug`. Use `log.mark` for markers.
- Pick an existing category if one fits (`App`, `BLE`, `Watch`, `Auth`, `FileTransfer`, `Apps`, `Activity`, `JSON`, `Event`, `DevServer`, `Weather`).
- Log the *why* alongside the *what*: durations, status codes, sizes and handles. A log line should be enough to tell what happened without reproducing it.
