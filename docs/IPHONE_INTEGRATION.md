# iPhone integration

How the app connects the watch to iOS features, what runs in the background, and how it keeps the
watch and the app in agreement. Code paths are under `hybridHRBridge/hybridHRBridge/`.

## Siri, Shortcuts and the Action button

`App/Intents/` exposes App Intents. iOS runs them in the app's process, launching it in the background if
needed; `IntentSupport.watch(_:)` connects to the watch first.

| Intent | What it does |
| --- | --- |
| Set Watch Alarm, Turn Watch Alarm On or Off, Turn All Watch Alarms On or Off, Delete Watch Alarm, Get Next Watch Alarm | Edit the watch's alarm list (`AlarmIntents.swift`) |
| Find My Watch | Vibrates the watch |
| Sync Watch | Activity sync, time, weather, calendar |
| Get Watch Battery Level | Returns the battery percentage |
| Send Notification to Watch | Shows text on the watch |
| Open App on Watch, Set Watchface | Opens an installed app, or switches the watchface |

Siri phrases are listed in `WatchIntents.swift` (`AppShortcutsProvider`). Every phrase must name the app.

### Watch buttons that run Shortcuts

A watch button can only open a watch *app*, so the app ships `apps/shortcut` and installs a renamed copy
per button: `shortcut1App` … `shortcut6App` (top press, top hold, middle press, middle hold, bottom press,
bottom hold). A press opens that copy, which asks the phone to run the shortcut named for that button in
Watch ▸ Buttons (`AppModel+Shortcuts.swift`).

- **App on screen:** the shortcut runs at once, through the Shortcuts URL scheme
  (`shortcuts://x-callback-url/run-shortcut`). The x-callback brings the result back to
  `hybridhrbridge://shortcut-result`, and the watch shows "Done", "Cancelled" or "The shortcut failed".
- **App not on screen:** iOS doesn't let an app start a shortcut from the background, so the phone shows
  a notification. Tapping it runs the shortcut, and the watch says to unlock the iPhone and tap it.

### Buttons set to apps the watch doesn't have

The watch only accepts installed apps for a button (Gadgetbridge's `overwriteButtons` filters the same
way), so a button set to anything else does nothing. Some watches don't have the factory defaults
(Weather, Commute). On connect, a button still on a default the watch lacks is moved to the notification
panel (`notificationsPanelApp`, top and bottom) or the main menu (`launcherApp`, middle);
`ButtonLayout.fillingDeadDefaults`. Buttons the user chose are left alone, and Watch ▸ Buttons warns under
any button whose app is missing.

**A cut-off app install can erase the built-in apps.** Seen on a real watch on 2026-12-14 (fw VA0.0.3.0r.v21):
the link dropped 10 s into a 41 KB `APP_CODE` (0x15FE) upload. After reconnecting, the app list (0x15FD) was
empty: the main menu, notification panel, weather, music, Alexa and the rest were gone, and only the apps
this app reinstalls came back. Gadgetbridge's wiki says the stock apps install only through the official
app and can't be redistributed ([Fossil Hybrid HR](https://codeberg.org/Freeyourgadget/Gadgetbridge/wiki/Fossil-Hybrid-HR)),
so there's nothing to restore them from here. When none of them is left, the app logs a warning on connect and
Watch ▸ Buttons explains it.

A finished install can drop an app too, so the cause may be the watch's app storage and not only the
disconnect. On 2026-12-15, with ataGlance (35 KB), ataGlanceSplit (35 KB), an 8 KB calibration face and three
5 KB shortcuts installed, reinstalling ataGlance completed cleanly, yet the app list that came back no longer
had ataGlanceSplit. Reinstalling it after removing the calibration face brought the list back to all five.
Keep test apps small and remove them when done.

## Focus

`App/Intents/FocusFilter.swift` is a Focus filter. You add it to a Focus in Settings ▸ Focus ▸ (Focus) ▸
Add Filter ▸ Hybrid HR Bridge. iOS runs it in the background when that Focus turns on or off, and the app
sets the moon icon on the watchface.

Reading Focus status directly (`INFocusStatusCenter`) needs the Communication Notifications entitlement,
which is meant for messaging apps.

## Watchface: At a Glance

`apps/ataglance` shows pills for the date and the UTC hour, then an airport's flight category and best
runway, a two-line card with the next calendar event, and a row of status icons. It comes in designs
(`WatchFace.designs`: "At a Glance" joins category and runway in one pill, "At a Glance Split" uses two),
each its own watch app so each stays small; all read the same config, so switching needs nothing resent.
They're bundled in the app and installed from Apps ▸ Included Watchface (`AppModel+WatchFace.swift`).

The phone sends everything again (`refreshFaceData`) when a design is selected (a face starts from its
defaults), on pull to refresh on the Dashboard or Apps tab, and when you flick your wrist: the face spins
its hands once, redraws fully and sends `{"type":"face_refresh"}` (at most once a minute), the event
Gadgetbridge's open-source face uses for the same gesture.

The watch keeps time itself:

- the hands come from `enable_time_telling`;
- the date and UTC hour come from `get_unix_time` and the phone's UTC offset;
- calendar events go out as a list with start times, so the face moves to the next event when one starts,
  without the phone.

The phone sends only what it alone knows, and only when it changes:

| Icon | Shown when | Sent |
| --- | --- | --- |
| alarm | An alarm is on **and the watch confirmed the list** (read back after every write) | After each alarm sync |
| focus | A Focus with the filter is on | From the Focus filter |
| rain | Today's chance of rain is 50% or more | After each weather fetch |
| phone_low | iPhone battery under 20% and unplugged | On battery changes while the app is awake |
| no_phone | The watch can't reach the app (`get_common().app_status`) | Decided on the watch |

To add an icon:

1. Draw it into `apps/ataglance/build/files/icons` (`hrtool icon`).
2. Map its name in `icon_images` in `app.js`.
3. Add a rule in `faceIcons()`.

Older faces skip names they don't know.

### Airport weather

The face's flight pill shows the category (VFR / MVFR / IFR / LIFR) and the best runway with its crosswind
("16R X5G7"), or the wind when it's variable or calm. A report more than 55 minutes old shows "-", decided on
the watch. The phone fetches when the interval is up and also about 65 minutes after the last observation
(when the next hourly report should be out), then every 5 minutes until it appears. Set it up in Apps ▸ Included Watchface ▸ Airport Weather: the airport (default KPAE; "PAE" becomes
"KPAE"), how often to check, and Refresh Now. The screen also shows the ceiling, the wind and the raw METAR.

- Data: the [aviationweather.gov Data API](https://aviationweather.gov/data/api/) (`/api/data/metar?ids=…&format=json`),
  no key. Its `fltCat` is used; if missing, the category is computed from ceiling and visibility.
- When: at the chosen interval while the app is open; on connect; in background app refresh (iOS decides, so
  it may be less often). The watch gets it only when something changed.
- Staleness: the face shows "-" for a report more than 55 minutes old by itself, so it can't look current
  after the phone stops updating it.

### Second time zone and button actions

The hour pill shows UTC ("14Z") or a zone chosen in Apps ▸ At a Glance ▸ Second Time Zone ("LON 18",
`SecondZone.swift`). The phone sends `tz2`: the offset now, the time of its next DST change and the offset
after it (`TimeZone.nextDaylightSavingTimeTransition`), so the face switches on time with the phone away.

Watch ▸ Buttons offers two actions of the face besides apps: **Refresh Face** (the same as a wrist flick) and
**Second Time Zone on Hands** (the hands show that zone's time for 6 seconds). They're the names
`faceRefresh` and `faceZone` in `customWatchFace._.config.button_assignments`, which only the custom face
receives (`ButtonLayout.faceActions`); the watch's own button setup never sees them, as it would skip them.

### Calibrating text position

`make calibrate` in `apps/ataglance` builds `build/ataGlanceCal.wapp`: pills whose text is moved −4…+5 px,
each labelled with its shift. Install it with `hrtool install … --phone … --token …`, select it, and set
`TEXT_DY` in `art/layouts.py` to the shift that looks centred. Then `make bundle`.

## iPhone backup alarms

An alarm can also ring the iPhone (Alarms ▸ an alarm ▸ Also ring iPhone), through AlarmKit
(`Services/PhoneBackupAlarms.swift`). By default it escalates: when the watch alarm goes off, the iPhone shows
a countdown Live Activity with an **I'm Up** button (`BackupAlarmWidget`), and rings with the system alarm
when it ends, 5 minutes later (2, 10 or 15 also offered; or with the watch). I'm Up stops only today's
ring; a repeating alarm stays scheduled. The watch doesn't report a dismissal (Gadgetbridge has no such
event), so the countdown is how you say you're up.

AlarmKit with a schedule and a pre-alert countdown starts the countdown at the scheduled time and rings
when it ends (checked on the iOS 26.3 simulator), so the iPhone alarm is scheduled at the watch alarm's
time with a pre-alert of the delay. The metadata type and the I'm Up intent live in `BackupAlarmShared`,
built into both the app and the extension.

## Apple Health

With Settings ▸ Apple Health on, each activity sync writes to Health (`Services/HealthSync.swift`):

- per-minute steps and heart rate;
- workouts.

Samples carry the watch as their device, so Health can tell them apart from iPhone data.

## Background behaviour and battery

- **Bluetooth state restoration** (`bluetooth-central`): iOS keeps the connection and relaunches the
  app when the watch sends something (a button, a notification action, a request from a watch app).
- **App refresh** (`BackgroundWork.refresh`, about every 30 minutes, iOS's choice): runs time sync,
  pending alarms, weather, calendar, activity sync and the watchface status.
- **Heart rate** is live only on request: tapping it on the dashboard subscribes for 30 seconds (it also
  stops after 8 zero readings, when the watch isn't worn). Subscribed, the watch sends a reading about
  once a second and probably keeps its optical sensor on; 12 idle minutes cost 720 packets. The watch keeps its
  subscriptions between connections, so the app turns it off explicitly on every connection.
- **The log file** is written about a second after something is logged, not on a fixed timer.
- **Location** is a single low-accuracy fix per weather fetch, and the weather is cached for 30 minutes.

## Keeping the app and the watch in agreement

- **Alarms:** after every write the app reads the alarm file back and compares it byte for byte. It
  also compares on every connection, so a watch reset or another app's changes are corrected. Until the
  watch confirms, the app shows "Not on your watch yet".
- **Watch settings:** queued per group and marked saved only when the watch acknowledges the write. An
  edit made while a send is in flight stays queued.
- **Uploads:** every file carries a CRC32 that the watch checks. File data is paced one packet per 30 ms
  (15 ms, as Android sends it, still corrupted uploads right after connecting). A damaged upload is
  closed on the watch and sent once more, more slowly.
- **The watchface:** the app bundles At a Glance and, on connect, installs it again whenever the bundled
  build differs from the one on the watch, then reselects it if it's the active face.
