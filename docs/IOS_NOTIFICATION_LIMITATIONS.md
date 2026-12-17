# iOS Notification Architecture for Fossil Hybrid HR

## Update (2026-12-16): tested on hardware, still not working

- **The watch shows notifications sent through Fossil's protocol.** Send a Test Notification appears on the
  watch (NOTIFICATION_PLAY, package "generic"), so the display, the filters' "generic" entry and the
  watch's alerting work, even with the built-in Notifications app gone.
- **iPhone apps' notifications still don't appear**, with Share System Notifications on and the apps chosen
  in Notifications ▸ Apps (filters keyed by CRC32 of the bundle ID). So either the watch doesn't match ANCS
  app identifiers that way, or its ANCS client isn't reading iOS at all.
- The app now connects with `CBConnectPeripheralOptionRequiresANCS` and shows `ancsAuthorized` on the
  Notifications screen (`BLECentral.connectOptions`).
- **Next:** an HCI trace (PacketLogger, [docs/LOGGING.md](LOGGING.md)) while a text arrives. If the watch
  never subscribes to ANCS's Notification Source, its ANCS client is off. If it subscribes and asks for the
  notification's attributes, ANCS works and the allow list is what's wrong.

## Update (2026-12-15): a likely cause (since tested: see above)

- **ANCS is the watch's job.** The watch reads ANCS from the iPhone, so it never had to *expose* an ANCS
  service. "Watch doesn't expose ANCS service" (below) is not evidence against it.
- **Fossil's own iOS app delivered notifications.** It asked for them to show on the Lock Screen, which is
  what ANCS shares ([Fossil Hybrid FAQ](https://support.fossilgroup.com/s/article/Hybrid-FAQ-1624595813884)).
- **The watch keeps an allow list.** Fossil's app let you pick which apps notify (at first up to 13,
  [Android Police](https://www.androidpolice.com/2019/12/19/fossil-just-fixed-the-biggest-problem-with-its-hybrid-hr-smartwatch/)).
  Our filters (0x0C00) held only "generic" and "call".

Settings ▸ Notifications ▸ Apps now puts the chosen apps' bundle IDs on that list (`NotificationApps.swift`),
keyed by CRC32 as Gadgetbridge keys package names. If notifications appear after that, this page can go.

## ⚠️ Earlier status: Notifications Not Working (Reason Unknown)

> **2026-12-17:** a Bluetooth trace narrows this down: iOS delivers every notification to the watch over ANCS and the watch fetches it, then doesn't show it. See [ANCS_TRACE_FINDINGS.md](ANCS_TRACE_FINDINGS.md).

After extensive testing, we were unable to get notifications to display on the watch. We don't know why. This document describes what we tried and what we observed. See [NOTIFICATION_RESEARCH.md](NOTIFICATION_RESEARCH.md) for detailed protocol research.

## What We Know For Certain

1. **iOS shows "Share System Notifications" toggle** for the watch in Bluetooth settings
2. **`peripheral.ancsAuthorized` returns `true`** after enabling the toggle
3. **Notifications don't appear on the watch** despite the above
4. **The proprietary protocol data is accepted** - watch returns success code `0x05` ("file written/applied")
5. **Notifications still don't display** even when proprietary protocol succeeds

## What We Don't Know

- Whether the watch actually supports ANCS (we haven't proven or disproven this)
- Why enabling "Share System Notifications" doesn't result in notifications appearing
- Why the proprietary Fossil protocol succeeds but doesn't display anything
- What Gadgetbridge does differently on Android that makes it work

## Our Theories (Unproven)

### Theory 1: Watch Doesn't Implement ANCS Client
The watch might not actually implement an ANCS client, meaning iOS's "Share System Notifications" toggle does nothing useful. The toggle might appear for any bonded BLE device regardless of actual ANCS support.

**Evidence for:** Watch doesn't expose ANCS service UUID when we scan its services.
**Evidence against:** Why would iOS show the toggle if it doesn't work?

### Theory 2: ANCS Works But Needs Additional Setup
ANCS might be supported but require additional configuration on the watch side (via the proprietary protocol) that we haven't discovered.

**Evidence for:** Gadgetbridge sends notification filter configuration before ANCS would work.
**Evidence against:** We tried uploading filters and they were accepted, but still nothing displayed.

### Theory 3: Missing Watchface/Widget
The watch might require a specific watchface with a notification widget enabled for notifications to display.

**Evidence for:** Gadgetbridge code checks `isNotificationWidgetVisible()`.
**Evidence against:** We haven't tested this - it's speculation.

### Theory 4: Icon Dependencies
The watch might require notification icons to be uploaded before displaying notifications. Our icon uploads consistently fail with error code `0x02` ("OPERATION_IN_PROGRESS").

**Evidence for:** Gadgetbridge uploads icons as part of notification setup.
**Evidence against:** Filters uploaded successfully without icons, theoretically should work.

## What We Can Observe

### ANCS Authorization Status

iOS does report ANCS authorization via CoreBluetooth:

```swift
// CBPeripheral property (iOS 13+)
let authorized = peripheral.ancsAuthorized

// CBCentralManagerDelegate callback
func centralManager(_ central: CBCentralManager, 
                    didUpdateANCSAuthorizationFor peripheral: CBPeripheral)
```

Our app monitors this. It reports `true` after enabling "Share System Notifications", but notifications still don't appear. This could mean:
- ANCS isn't actually supported despite the property being true
- ANCS is supported but something else is missing
- We have a bug somewhere

### The Toggle Exists

1. Go to **iOS Settings → Bluetooth**
2. Tap the **(i)** next to your watch
3. **"Share System Notifications"** toggle is present

Enabling this alone doesn't make notifications work in our testing.

## What Our App Actually Provides (Working Features)

These features DO work:
- ✅ Device discovery and connection
- ✅ Secret key authentication
- ✅ Battery status monitoring
- ✅ Activity data sync (steps, heart rate, calories)
- ✅ Time synchronization
- ✅ Watch app installation (.wapp files)
- ✅ Debug logging

This does NOT work (yet):
- ❌ Notifications (ANCS or proprietary) - reason unknown

## Platform Comparison

| Feature | iOS | Android (Gadgetbridge) |
|---------|-----|------------------------|
| System notifications | ❌ Not working (unknown why) | ✅ Works |
| Proprietary protocol | Data accepted, not displayed | ✅ Works |

## Next Steps for Investigation

1. **Sniff Gadgetbridge traffic** - Capture working Android → watch communication with Wireshark
2. **Test with notification widget** - Try a watchface that explicitly has notification support
3. **Compare firmware versions** - Check if behavior varies by firmware
4. **Try different watch models** - Test on Fossil HR vs Skagen Hybrid
5. **Deep dive ANCS** - Investigate if we need to do something on the app side for ANCS to work

## References

- [NOTIFICATION_RESEARCH.md](NOTIFICATION_RESEARCH.md) - Detailed protocol documentation
- [ANCS Specification](https://developer.apple.com/library/archive/documentation/CoreBluetooth/Reference/AppleNotificationCenterServiceSpecification/) - Apple's official docs
- [Gadgetbridge Fossil HR Wiki](https://codeberg.org/Freeyourgadget/Gadgetbridge/wiki/Fossil-Hybrid-HR) - Works on Android

## Conclusion

We don't have a working solution for notifications. The watch accepts all our protocol messages with success codes, but nothing displays. We have theories but haven't proven or disproven any of them. Further investigation needed.

Later the same day, with 07d56c9 re-reading it after authentication and on the Notifications screen,
`ancsAuthorized` still read false with Share System Notifications on. Developers report the property is
unreliable, stuck at true or at false either way ([forum thread](https://www.anycodings.com/1questions/960555/cbperipheralancsauthorized-info-is-unreliable)),
which fits it having read true in earlier testing while nothing displayed. The Notifications screen now
shows it as a grey hint rather than a warning. The open question is whether the watch reads ANCS at all;
a PacketLogger trace of the iPhone (Bluetooth logging profile) will show it. Planned, not done yet.
