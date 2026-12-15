# Watch apps

Apps for the Hybrid HR, each a standard Fossil-HR-SDK project (`app.js` + `build/`), with emulator tests.

| App | What it does | Phone side |
|---|---|---|
| [worldclock](worldclock) | While open, the physical hands show another time zone (top/bottom to switch, middle to keep). | Optional: push DST-correct offsets as `worldclockApp._.config.zones`. |
| [glance](glance) | A page of lines from the phone: next calendar event, next alarm, steps, battery. Middle press refreshes. | `AppModel+AppRequests.swift` answers its `glance_refresh` request. |

## Work on an app

```bash
hrtool emulate apps/glance          # try it on the Mac: t/m/b press, T/M/B hold, w = +1 s, q quit
hrtool test apps/glance             # tests/*.hrtest in the emulator
hrtool dev apps/glance              # every save: check → test → build → install → open on the watch
make -C apps                        # check, test and build everything
make -C apps new NAME=pomodoro FROM=glance
```

`hrtool dev` installs through the iPhone app's dev server: export `HR_PHONE` and `HR_TOKEN` from *Settings ▸ Developer*.
See [docs/CUSTOM_APPS.md](../docs/CUSTOM_APPS.md) for the full guide.

## shortcut: watch buttons that run iPhone Shortcuts

`shortcut/` is shipped inside the iPhone app (`make -C shortcut bundle` copies it there after a change).
When a button is set to **Run a Shortcut** (Watch ▸ Buttons), the iPhone app installs a copy named for
that button (`shortcut1App` … `shortcut6App`: top press, top hold, middle press, middle hold, bottom
press, bottom hold), labels it with the shortcut's name and binds the button to it. A press opens the
copy, which sends `{"type":"shortcut_run","app":"shortcut6App"}`; the phone runs the shortcut and answers
with a status line. iOS only lets an app start a shortcut while it's in front, so otherwise the phone
shows a notification to tap. See `hybridHRBridge/App/AppModel+Shortcuts.swift`.
