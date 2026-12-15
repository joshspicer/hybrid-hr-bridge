# Building custom apps for the Hybrid HR

Hybrid HR apps and watchfaces are **ES5 JavaScript** that the watch runs in **JerryScript 2.1**. They ship as a `.wapp` file containing:

- the compiled snapshot,
- JSON layouts,
- 2-bit greyscale icons,
- a display name,
- optional config.

`hrtool` (in `FossilKit/Sources/hrtool`) handles the whole pipeline. Its packer is checked byte-for-byte against the Fossil-HR-SDK's `pack.py` in the test suite.

The runtime API (events, `response.draw`, layouts, `req_data`) is documented in the [Fossil-HR-SDK](https://github.com/dakhnod/Fossil-HR-SDK) `DOCUMENTATION.md`. Its `examples/` (timer, snake, simple-menu) are the best references.

## One-time setup

```bash
cd FossilKit
swift build -c release
mkdir -p ~/.local/bin && cp .build/release/hrtool ~/.local/bin/
../tools/build-jerry-snapshot.sh   # clones JerryScript v2.1.0, builds jerry-snapshot into ~/.local/bin
```

The snapshot compiler **must be v2.1.0** (snapshot format version 24). A snapshot from any other version is rejected or crashes the app on the watch. `hrtool inspect` warns about this.

## The loop

```bash
hrtool init counter --title "Counter"   # → counter/{app.js, Makefile, tests/, build/…}
cd counter
hrtool emulate .                        # run it on the Mac: t/m/b press, T/M/B hold, w = +1 s, W = +1 min, q quit
hrtool test .                           # tests/*.hrtest in the emulator
hrtool check .                          # lint + compile with jerry-snapshot (catches ES2015 syntax, missing layouts…)
hrtool dev .                            # on every save: check → test → build → install → open it on the watch
```

`hrtool dev` installs through the iPhone app when `HR_PHONE` and `HR_TOKEN` are exported (*Settings ▸ Developer ▸ Dev Server*); without them it re-runs the emulator. The generated `Makefile` has `make check / test / run / dev / install`.

Start from an existing app instead of the counter with `hrtool init pomodoro --from apps/glance`: it copies the project and renames the identifier everywhere. [`apps/`](../apps) has two complete, tested examples:

- [worldclock](../apps/worldclock) moves the physical hands to another time zone.
- [glance](../apps/glance) asks the phone for data and shows the answer.

## The emulator

`hrtool emulate` and `hrtool test` run your **`app.js` source** in JavaScriptCore with a model of the firmware: the minified `state_machine` (`d`, `_`, `n`), `req_data`, timers, `now()`, `get_unix_time()`, `save_node_persist`, `localization_snprintf` and the `common` object. Each frame is drawn from your JSON layouts. The model follows the SDK's DOCUMENTATION.md and runs its timer, snake and simple-menu examples unmodified.

You get a timeline of events, draws, hand moves and requests, and a PNG of the screen. In iTerm2, WezTerm, VS Code, kitty and Ghostty the PNG shows inline. Persisted fields survive restarts in `.hremu/` (`--fresh` resets them).

Limits:

- It runs the source, not the snapshot. `hrtool check` (jerry-snapshot) is what proves the code compiles for the watch, and JavaScriptCore accepts ES2015+ that the watch rejects. The linter flags the usual cases.
- Rendering is approximate. Fonts, text wrapping and `content_table` are close but not pixel-exact; layout mistakes show up as dashed red boxes.
- Watch-only behaviour (notifications, other apps, real sensor values) is modelled lightly. Set `common` values in tests with `set hr_bpm=70`.

### Placing text (checked on a real watch)

Don't give a `text` node a `dimension` or an absolute `placement`. On a Gen 6 Hybrid (firmware VA0.0.3.0r.v21), a 240-wide text node placed at `left: 0` drew clipped off the left edge. Do what Gadgetbridge's own watch apps do ([fossil-hr-gbapps](https://codeberg.org/Freeyourgadget/fossil-hr-gbapps), e.g. `navigationApp/build/files/layout/nav_layout`): put the text in a container and let the container place it.

```json
{ "id": 1, "parent_id": 0, "type": "container", "direction": 1, "main_alignment": 0, "cross_alignment": 1,
  "dimension": { "type": "rigid", "width": 240, "height": 80 }, "placement": { "type": "absolute", "left": 0, "top": 125 } },
{ "id": 2, "parent_id": 1, "type": "text", "text": "#time", "ppem": 36, "ascent": 36, "color": 3,
  "placement": { "type": "relative" } }
```

- `cross_alignment` 1 centers each line horizontally. Relative children stack top to bottom.
- `ascent` works as the line's height above the baseline, so a larger value pushes the line down.
- `hrtool check` warns about absolutely placed text. `text_page` (wrapped text) does take a `dimension` and an absolute `placement`, as in Gadgetbridge's `menu_layout`.

`apps/worldclock` uses this layout and has been checked on the watch.

### Test scripts (`tests/*.hrtest`)

One step per line (or `;`-separated); `#` starts a comment.

```text
@start 2026-12-14 12:00Z        virtual clock (Z = UTC, otherwise local time)
open | close
press top|middle|bottom         short press (…_press + …_short_press_release)
hold  top|middle|bottom         long press (…_hold + …_long_press_release)
wait 500ms | 2s | 1m            advance the clock; timers fire in order
event flick_away                any other event type
config key=<json>               like the phone pushing <app>._.config.key, then node_config_update
set hr_bpm=70                   change a `common` value
expect text "…" | no-text "…"   something on screen contains / doesn't contain it
expect request [type]           the app called req_data (since the last check)
expect no-request
expect hands 270 90             hand angles in degrees from 12
expect value count=3            a field on your app object, compared as JSON
expect open | closed
snapshot name.png               save the screen to .hremu/
```

A failing test prints the failed expectation, the last timeline entries and a PNG of the screen at that moment.

Use an identifier ending in `App` for apps (like the stock `timerApp`, `weatherApp`). The phone app lists every other name as a watchface.

## Getting the app onto the watch

| Way | Command / action |
|---|---|
| Wi-Fi (fastest) | `hrtool install app.wapp --phone http://<iphone>:8080 --token <t>` |
| Files / AirDrop | Save the `.wapp` to Files, then use *Apps ▸ +* in the iPhone app |
| Straight from the Mac over Bluetooth | `hrtool install app.wapp --ble [--device "Hybrid HR"] [--key <hex>]`. The watch must not be connected to the phone. |

Once installed, open it from the watch's app launcher, assign it to a button (*Settings ▸ Buttons*), or start it with *Apps ▸ ⋯ ▸ Open on watch*.

## Talking to your app from the phone

Anything pushed as `{"push":{"set":{"<appName>._.config.<key>": value}}}` reaches your app as a config update. Try it from *Settings ▸ Developer ▸ JSON console*, or run:

```bash
hrtool json '{"push":{"set":{"counterApp._.config.start":5}}}'
```

When your app calls `req_data(node, '"type": "my_thing"', timeout, true)`, the watch sends `{"req":{"id":N,"type":"my_thing"}}` to the phone. The app logs it under *Settings ▸ Developer ▸ From the watch*, with the raw JSON.

To answer it, add a case to [`AppModel+AppRequests.swift`](../hybridHRBridge/hybridHRBridge/App/AppModel+AppRequests.swift). Reply with `{"res":{"id":N,"set":{"myApp._.config.key": value}}}`; this is the same shape Gadgetbridge uses for commuteApp. Your app then receives a `node_config_update`. The glance example does exactly this.

## Other hrtool commands

```text
hrtool check dir                        lint + ES5 compile check
hrtool emulate dir [--do "open; press middle"] [-o screen.png] [--start "2026-12-14 07:00"] [--fresh]
hrtool test dir                         run tests/*.hrtest
hrtool dev dir [--emulate]              watch files; rebuild, test, install, open on every save
hrtool inspect app.wapp                 sections, sizes, icon dimensions, snapshot version, CRC check
hrtool unpack app.wapp dir              extract to the SDK's build/ layout (round-trips with pack)
hrtool pack dir -o app.wapp             pack an SDK-style build/ folder
hrtool icon in.png out --size 24        PNG → 2-bit RLE icon
hrtool background in.png out            PNG → 240×240 raw background image
hrtool preview file -o out.png          RLE icon, raw image, or a .wapp's icon → PNG
hrtool status | scan | sync             dev-server status; BLE scan; BLE time+activity sync
```

## Icon rules (from the SDK)

- `!icon_lg` and `!icon_sm` are 44×44 (the app-menu icon).
- `icHome` is 14×14.
- Other icons are normally 24×24.
- Pixels are 2-bit grey plus 2-bit alpha. Draw white on transparent.
