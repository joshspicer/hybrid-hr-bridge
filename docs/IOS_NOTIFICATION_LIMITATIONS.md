# iPhone notifications on the watch: current status

**Not working yet (2026-12-22).** The latest fix is waiting for a test on the real watch.

The watch reads notifications from iOS itself over ANCS, once **Share System Notifications** is on for it in
iPhone Settings ▸ Bluetooth. An iOS app can't read other apps' notifications, so this is the only route.

## What is known

| Step | Status |
|---|---|
| iOS offers each notification to the watch over ANCS | Works (Bluetooth trace, 2026-12-17) |
| The watch fetches the app, title and text | Works (same trace) |
| The watch shows it | **Doesn't happen** |
| Notifications this app sends over Fossil's protocol (Send a Test Notification) | Work |

The watch keeps an allow list of apps, the notification filters (0x0C00). Our entries had the wrong key and
lacked two fields that Fossil's own app always writes. `NotificationFilter.app` now writes Fossil's format.

Evidence, packet by packet, and the next tests: [ANCS_TRACE_FINDINGS.md](ANCS_TRACE_FINDINGS.md).

## Things to know

- The app connects with `CBConnectPeripheralOptionRequiresANCS`, which makes iOS offer to share
  notifications (`BLECentral.connectOptions`).
- `CBPeripheral.ancsAuthorized` can't be trusted: on hardware it read false with the toggle on
  (2026-12-16), and other developers
  [report the same](https://www.anycodings.com/1questions/960555/cbperipheralancsauthorized-info-is-unreliable).
  The app shows it only as a hint.
- Notifications need to show on the Lock Screen, which is what Fossil's app asked for too
  ([Fossil Hybrid FAQ](https://support.fossilgroup.com/s/article/Hybrid-FAQ-1624595813884)).

Earlier research, partly disproved since: [NOTIFICATION_RESEARCH.md](NOTIFICATION_RESEARCH.md).
