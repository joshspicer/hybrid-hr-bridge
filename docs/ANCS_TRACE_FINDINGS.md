# ANCS on the Skagen Gen 6 Hybrid: what a Bluetooth trace shows

Findings from an iPhone Bluetooth HCI trace (PacketLogger, Apple's Bluetooth logging profile), 2026-12-17.
Every claim here cites the packet it rests on (record numbers are from the saved trace,
`ancs-trace-3.pklg`, kept off the repo because it holds personal notification text). Decoders:
[tools/bt-trace](../tools/bt-trace/README.md).

**Headline: the watch is a full ANCS client, and iOS delivers every notification to it.** The watch
fetched the test iMessage's app, title and text within 0.25 s, and then did not show it. The gap is on
the watch, not in iOS, pairing or "Share System Notifications". This corrects
[NOTIFICATION_RESEARCH.md](NOTIFICATION_RESEARCH.md), which concluded the watch has no ANCS client (it
looked for the ANCS service on the watch; ANCS is served by the iPhone and the watch is the client).

## Setup

| | |
|---|---|
| iPhone | iPhone19,2, iOS 27.3 (24C69), Apple N1 Bluetooth chip, BT host MobileBluetooth-2702.6 (trace header notes) |
| Watch | Skagen Gen 6 Hybrid, public address, bonded. DIS: manufacturer "Misfit", model "VA.0.0", FW rev "VA0.0.3.0r.v21", HW rev "VA.B0.A0", SW rev "4.0" |
| Watch radio | LMP 8 (Bluetooth 4.2), company 0x0060 (RivieraWaves), subversion 0x0329 (Read Remote Version, rec 12396); LE data length 251 |
| App | Hybrid HR Bridge TestFlight build from next-features, with Messages, Phone, WhatsApp, Signal and Messenger on in Settings ▸ Notifications ▸ Apps |
| Test | Bluetooth toggled off/on in Settings at ~06:01:36; app relaunched at ~06:03; iMessages received at 06:05:20 and 06:05:43; Do Not Disturb off. The watch did not buzz or show anything. |

## 1. Reconnect: iOS brings the watch back on its own; our app did not follow

| Time | Rec | Event |
|---|---|---|
| 06:01:36.654 | 11753 | Phone disconnects the watch (Bluetooth turned off) |
| 06:01:46.594 | 12330 | iOS reconnects: LE Connection Complete, phone central, handle 0x0401 |
| 06:01:46.626 → 06:01:47.073 | 12353, 12393 | LE Enable Encryption; Encryption Change v2 (event 0x59) status 0, on. Existing bond reused, **no SMP pairing** |
| 06:01:47–06:01:52 | | Watch discovers the phone's GATT, subscribes to ANCS, AMS and CTS (sections 2–4) |
| 06:03:03.424 | 23042 | Our app first touches the link (discovers the Fossil service), only after the user relaunched it |

So for ~77 s the watch was connected, encrypted and receiving ANCS while the app showed it as
disconnected. iOS keeps a bonded ANCS accessory connected regardless of apps. After Bluetooth comes back
on, `BLECentral.centralManagerDidUpdateState` does nothing, and the reconnect loop (backoff to 60 s) did
never picked the link up. The app's own log of that window (diagnostics bundle, session
20261216-160858) shows why: "Bluetooth is off" at 06:01:37 and "on" at 06:01:45, then **no disconnect
at all**. The app still showed `link: connected` while every command failed with "Watch is not
connected" (06:02:39–06:02:58). iOS sends no `didDisconnectPeripheral` when Bluetooth powers off, and
`BLECentral` closed the transport without telling the app, so no reconnect ever started. Fixed: on
power-off it reports the drop (`onDisconnect`), fails pending connects and drops cached peripherals
(`CBCentralManager.h`: commands only while powered on; peripherals can become invalid); on power-on
(`onPoweredOn`) the reconnect loop retries at once instead of after its backoff.
**Verified on hardware** (build 110, ce8c6ec, app in the background): Bluetooth off at 06:36:49.565, the
app logs the drop at once; on again at 06:36:58.247; watch connected 06:36:59.125 and authenticated
06:37:06.093, 8 s later, without opening the app.

## 2. The watch is an ANCS client

Discovery of the phone's database by the watch (recs 12421–13390):

- Finds CTS (0x1805) by Find By Type Value, then ANCS (`7905F431-…`) at 0x0028–0x0031 and AMS
  (`89D3502B-…`) at 0x0032–0x003D. (Handles differ per connection: another peer saw ANCS at
  0x0019–0x0022 earlier, rec 3302.)
- ANCS characteristics (rec 13267): Control Point 0x002A (props 0x88: write, extended),
  Notification Source 0x002D (notify), Data Source 0x0030 (notify).
- Subscribes **Data Source first** (CCCD 0x0031 = 0x0001, rec 13365), then Notification Source (CCCD
  0x002E = 0x0001, rec 13389), the order Apple's ANCS spec recommends.
- iOS immediately sends the 13 notifications already in Notification Center (recs 13401–13428):
  EventID Added, flags Silent | PreExisting | NegativeAction, UIDs 0–12.
- The watch then asks for details of **every** one, in turn (recs 13505–14142), so it processes
  pre-existing notifications too (and shows none of them, as flagged Silent).

The watch's Get Notification Attributes request, identical every time
(`00 <UID u32> 00 05 06 07 01 6B00 02 6B00 03 FA00`):

| ID | Attribute | Max length |
|---|---|---|
| 0 | AppIdentifier | |
| 5 | Date | |
| 6 | PositiveActionLabel | |
| 7 | NegativeActionLabel | |
| 1 | Title | 107 |
| 2 | Subtitle | 107 |
| 3 | Message | 250 |

It doesn't ask for MessageSize (4). After each, it sends Get App Attributes (command 1) for the
AppIdentifier, asking for DisplayName (0), e.g. `com.apple.MobileSMS` → "Messages" (rec 29783).

## 3. The test iMessage was delivered and fetched, then not shown

| Time | Rec | Direction | PDU |
|---|---|---|---|
| 06:05:20.001 | 29715 | phone → watch | Notification Source `00 10 04 05 0D000000`: Added, flags NegativeAction (not silent), category 4 Social, count 5, UID 13 |
| 06:05:20.223 | 29752 | watch → phone | L2CAP Connection Parameter Update request: 70–100 ms, latency 0 (the watch wakes the link) |
| 06:05:20.224 | 29756 | watch → phone | Get Notification Attributes, UID 13 (as above) |
| 06:05:20.226 | 29759 | phone → watch | Data Source: AppIdentifier `com.apple.MobileSMS`, date, title, message (100 bytes) |
| 06:05:20.493 | 29781 | watch → phone | Get App Attributes `com.apple.MobileSMS` |
| 06:05:20.495 | 29783 | phone → watch | DisplayName "Messages" |
| 06:05:43 | 30968–31122 | both | Second iMessage, UID 14: same sequence |

The watch then sends nothing on the Fossil service: no event or request to the app (recs 29715–31233).

## 4. AMS and CTS: the watch also uses Apple Media Service and Current Time

- **AMS** (recs 13444–13589): writes Entity Update 0x0038 = `02 00 02` (Track: Artist, Title) and
  `00 00 01 02` (Player: Name, PlaybackInfo, Volume); iOS answers "Music", "0,,", "0.625". So native
  media info and control may be possible through iOS itself, with no app.
- **CTS**: subscribes to Current Time 0x0024 (rec 12881), reads it (`EA07 0C 11 06 01 32 04 …`:
  2026-12-17 06:01:50, Thursday) and Local Time Information 0x0027 (`E0 00`: UTC−8:00, no DST).
  The watch can set its own time from the iPhone.

## 5. The filter our app sends: Messages is on it, so CRC32(bundle ID) is not the key

At 06:03:09–06:03:10 (icons recs 23268–23299, filters recs 23308–23335) the app put the icons (0x0701, 735 bytes) and filters
(0x0C00, 321 bytes). Reassembled with `fileput.py`, the 0x0C00 file has seven entries (Gadgetbridge
`NotificationFilterPutHRRequest` layout: `04` package CRC, `80` group, `C1` priority, `82` icon):

| Package CRC | Matches |
|---|---|
| 0x964FA1D3 | `generic` |
| 0xB7590080 | `call` (Gadgetbridge's fixed call CRC) |
| 0x3F20D0D9 | CRC32(`com.apple.MobileSMS`) |
| 0xF4E5DA8F | CRC32(`org.whispersystems.signal`) |
| 0x8FEAB94D | CRC32(`net.whatsapp.WhatsApp`) |
| 0x1191B691 | CRC32(`com.facebook.Messenger`) |
| 0xEB36CB58 | CRC32(`com.apple.mobilephone`) |

That filter was on the watch 2 minutes before the iMessage, whose AppIdentifier was exactly
`com.apple.MobileSMS`. **So the watch does not match an ANCS AppIdentifier against plain CRC32 of the
bundle ID.** (Section 9: the key also covers the trailing NUL.)

## What this rules out, and what is left

Ruled out: iOS not sharing (it shares everything); the watch lacking ANCS; encryption or bonding
problems; Do Not Disturb; the notification being silent or pre-existing.

Open hypotheses for why the watch drops it, each testable:

1. The ANCS path matches filters by another key: CRC32 of the display name ("Messages"), of a
   lowercased or truncated bundle ID, a different hash, or the ANCS category. Test: put extra filter
   entries for each candidate key and send an iMessage.
2. The watch needs a setting that turns ANCS display on (an iOS mode flag in the configuration file
   0x0800, or a Fossil-app-specific file). Fossil's iOS app may set it; Gadgetbridge (Android) never
   would.
3. The filter is matched, but the entry needs a field the Android format lacks, or the icon must exist.
   Rounds M1 and M2 (section 6) tested hash variants and text fields: none matched.
4. ~~Control~~ **Done, 06:32:38:** a proprietary-protocol notification (PlayTextNotification, as
   Gadgetbridge sends) tagged `com.apple.MobileSMS` (dev server `POST /notify`) **is shown** (text;
   whether it buzzed was not recorded). So the filter entry is valid and only the ANCS path drops the notification. In that path the
   app sends the package CRC itself; on the ANCS path the watch has to derive a key from the
   AppIdentifier on its own, and that key is evidently not zlib CRC32 of the identifier.

## 6. Key-finding rounds (07:00, same day)

Each round put a filter, then a real iMessage was sent to the locked phone (traces ancs-trace-6/7).

| Round | Filter entries for `com.apple.MobileSMS` | iOS forwarded? | Watch fetched attributes? | Shown? |
|---|---|---|---|---|
| Our app (local notification, 06:48) | 9 hash variants of our bundle ID | **No**: iOS delivered it on the phone but sent no ANCS event | n/a | no |
| M1, 06:56:35 | CRC32, CRC32+NUL, lowercase, JAMCRC, byte-swapped, CRC-32C, MPEG-2, BZIP2, init-0 | yes (06:56:45, 06:57:02, 06:57:14) | yes, all | no |
| M2, 07:00:33 | text fields `01` PACKAGE_NAME and/or `81` APP_DISPLAY_NAME ("Messages"), with and without NUL | yes (07:01:09, 07:01:14) | yes, all | no |

- M2's field IDs come from Gadgetbridge `NotificationFilterPutRequest.PacketID` (defined, never sent).
  The watch accepted the file (put status 0) and stored it byte for byte (read back from 0x0C00).
- After each fetch the watch only asks for a faster connection (L2CAP 0x12: 70–100 ms, latency 0).
  No Fossil-protocol traffic follows, so whatever it decides happens on the watch.
- Chess and USPS notifications (07:02, 07:11, not in any filter) were fetched the same way.
- **Our own app's notifications are not forwarded over ANCS at all**, so tests must use another app.
- Conclusion: guessing filter keys is not converging. No further hash rounds; the next steps must come
  from data on the watch or a documented source.

## 7. What the watch's own files say (read-only, 07:29)

- **Configuration 0x0800** (authenticated `FileEncryptedGet`): **vibration strength 0 (off)**, while
  the app's saved setting is 75. The app only writes configuration when a setting changes, so 75 was
  likely never written. A silent watch makes an on-screen-only notification easy to miss; this must be
  ruled out before anything else (set vibration in the app, read 0x0800 back, send an iMessage).
  Since then the app sends its vibration setting on connect whenever the watch's differs
  (`AppModel.syncWatchSettingsOnConnect`).
- The items Gadgetbridge does not name are in Fossil's `DeviceConfigKey`; none is a switch:
  0x01 biometric profile, 0x04/0x05 daily calories and goal, 0x06/0x07 active minutes and goal, 0x08 daily
  distance, 0x0B do-not-disturb schedule, 0x0F daily sleep, 0x11 second time zone offset, 0x12 current heart
  rate, 0x15 cycling cadence, 0x16 sleep goal, 0x17/0x18 task tracking goal and value.
  `VibeStrengthConfig` confirms 0 = OFF, 50 = LOW, 75 = MEDIUM, 100 = HIGH.
- **Device info 0x0B00**: item 0x0C lists the configuration IDs the firmware supports (exactly the
  ones above); item 0x0A gives file-format versions, notification filter **2.0**, which matches the
  header we write. Nothing in it names ANCS or a phone platform.

## 8. Fossil's own filter format (decompiled Skagen Smartwatches 5.1.20)

Source: the official Android app `com.skagen.connected` 5.1.20 (25771), bundle from APKMirror, 123,222,053
bytes, SHA-256 `ea74f2be…6eac`; every APK in it is signed by the same certificate
(O=Skagen, CN=Fossil, 2016, SHA-256 `C5:22:F2:94…:9B:D7`). Decompiled with jadx 1.5.7; never installed or
run. The watch protocol lives in Fossil's Java SDK `com.fossil.blesdk`; the UI is Flutter.

`NotificationFilterFileFormat` writes each 0x0C00 entry as `u16 length` then fields in this order:

| ID | Field | Value |
|---|---|---|
| `04` | app bundle CRC | CRC32 of the package name **plus a trailing NUL** (`NotificationFilter(String)`) |
| `80` | group id | 1 byte |
| `02` | sender | text, only if set (a per-contact filter) |
| `C1` | priority | 1 byte, default 255 |
| `C2` | hand movement | 10 bytes: hour, minute, sub-eye degrees, duration, ? |
| `C4` | **display config** | `DisplayConfigType`: 0 NO_DISPLAYED, 1 DISPLAYED |
| `C3` | **vibration pattern** | `NotificationVibePattern`: 0 auto, 1 call, 2 text, 3 email, 4 other apps, 5/6/7 one/two/three short, 8 one long, 9 none |
| `82` | icon config | per-type icon mask + names, as Gadgetbridge |

- "All notifications" is `AllNotificationFilter`: bundle `bundleId.all`, **no CRC field**, priority 255.
- The app's `setNotificationFiltering` (Flutter bridge) always sets display config and a vibration
  pattern on every app entry. Gadgetbridge sends neither, and neither did we.
- Fields `01` and `81` (round M2) do not appear in Fossil's format.
- Working hypothesis (not tested): the ANCS path consults the matched entry's display config (and vibration), and
  an entry without `C4` is not displayed. Test A used the proprietary play-notification command, which
  does not. Next test: entries with CRC32+NUL, `C4 01`, `C3 02` for Messages.

## 9. Offline analysis, 2026-12-22 (no watch; traces 3 and 7 plus the SDK)

**The app key includes the NUL: independent proof.** Gadgetbridge hard-codes `B7590080` as the package
CRC for calls, without explanation. It is exactly `CRC32("com.apple.mobilephone\0")`, the iPhone's Phone
app in the key format of section 8. So the firmware's world contains iOS bundle IDs hashed with the NUL,
and our entries (plain CRC32, as Gadgetbridge hashes Android packages) had the wrong key. Plain keys work
for notifications the phone plays itself only because filter and notification agree.

| Bundle ID | plain CRC32 (ours until now) | with NUL (Fossil) |
|---|---|---|
| com.apple.MobileSMS | 3F20D0D9 | **2D32A52D** |
| com.apple.mobilephone | EB36CB58 | **B7590080** |

The NUL alone is not enough: round M1 had `2D32A52D` on the watch and nothing was shown. M1 lacked `C4`
and `C3`, the only other difference from Fossil's entries that we know of. Its icon (`icMessage.icon`)
was on the watch, since the app uploads it with every filter push, so M1 was a fair test of the key.

**Dropped, not shown silently.** At 06:32:51 the watch's notification list was cleared and it sent three
dismissals (event 04, action 2): message IDs `EEF5EE16`, `80707A70`, `EC6D20E3`. They are exactly the three
notifications the phone had played (06:22:42, 06:22:58, 06:32:38). The iMessage of 06:05:20 is not among
them, and no trace has a single ANCS Perform Notification Action (command 02) from the watch, against 108
Get Notification Attributes. So ANCS notifications most likely never reached the list. Vibration being
off is then not the explanation for them, though it is still a fault to fix.

**Events on 3dda0006** are `[op][type][seq][data]`; op 1 = request, 2 = notify (`AsyncOperationCode`).
Types (`AsyncEventType`): 01 JSON, 02 heartbeat, 03 connection parameters, 04 app notification (0 accept,
1 reject, 2 dismiss, 3 reply), 05 music, 06 background sync, 07 service change, 08 micro app, 09
authentication request, 0B time sync, 0C battery, 0D encrypted data, 0F alarm sync, 10 watch-app sync, 11
watch-app event.

- `0106 seq 06 00FF02 00FF01`, which we logged as unknown, is a **background sync request**: get files 02FF
  (hardware log) and 01FF (activity). Now decoded as `WatchEvent.backgroundSync`.
- Fossil's SDK has an acknowledgement: `[02][type][seq]` written to 0006, followed by the event's own data
  for types 06 and 0F. We send none, and the watch repeats both events with a new `seq` on every
  reconnect. That fits, but the code that decides when to acknowledge did not decompile, so this is not
  implemented.

**Commands to keep away from** (device-config writes on 0002, from `DeviceConfigOperationCode`):
CLEAN_UP_DEVICE (`02 F1 23 00 01 00 00 00`) and the legacy OTA enter/reset commands (`02 F1 08`, `02 F1 0A`).
By their names they reset the watch or its firmware state; their effect is untested and must stay so. The
app has no code that sends them. It can send REQUEST_PAIRING (`02 16`), as Gadgetbridge does, but only after
the user confirms the connection on the watch and the watch then reports it is not paired
(`HybridHRWatch.confirmOnWatch`). Trace 7 has no such write.

**What the Android app can't tell us:** the iPhone filter builder is in shared Dart code
(`diana_notification_config_transferable_builder_unit.dart`; the strings include `iOSAncsAuthorized`,
`com.apple.mobilephone`, `com.apple.facetime`, `com.apple.mobilecal`, `com.apple.mobilemail`). It is
compiled to native code, and `strings` shows names, not logic.

**App change:** `NotificationFilter.app` now writes Fossil's form: key with NUL, `C4 01`, `C3`. Phone is no
longer listed twice, because `call` already has its key. **Not yet confirmed on hardware.**

Tests, in order:

1. Install the new build, pick Messages under Notifications, lock the phone, receive an iMessage.
2. Phone the iPhone. The call entry has always had the right key but gained `C4`/`C3` only now, so if calls
   already showed on the old build, `C4` is not required and the cause is elsewhere.

## Other observations

- Watch connection parameters: asks for 70–100 ms interval, latency 0, timeout 6 s while active
  (L2CAP signalling 0x12), then latency 4 when idle; the phone accepts each (0x13 result 0) and settles
  on 90 ms. The watch drops latency to 0 before each ANCS fetch.
- MTU: phone asks 527, watch answers 512 (recs 12400, 12422).
- An Apple device named "goldfinch" (random address CE:D6:…) connects to the phone every ~13 s for
  ~1 s, reads services and name, and disconnects (recs 1783–3572). Unrelated to the watch.
- The `wx_refresh` request from the face (rec 3911, Fossil 0006 notification) got its reply in 0.2 s
  and the face config 1.3 s later, with the app in the background: the face's wake-up path works.
