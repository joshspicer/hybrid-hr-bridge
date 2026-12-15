

### Watch App Ideas
- [ ] GMT hand on the eink watch face that shows a second timezone


### Phone App Ideas
- [ ] Escalating backup alarms (AlarmKit). Today `PhoneBackupAlarms` rings the iPhone at the same time as
      the watch. Instead: the watch alarm goes off as scheduled, and AlarmKit queues an iPhone alarm for
      N minutes later (configurable per alarm). If the watch alarm is dismissed in time, cancel the iPhone one.
      Open questions to settle first:
      - Does the watch report a dismissal or snooze over BLE? Check Gadgetbridge before assuming an event exists.
      - If it doesn't, could the phone spot the dismissal on its next connection (for example from the
        alarm file or the activity data)?
      - iOS may not wake the app in time to cancel. If the cancel can't be guaranteed, the iPhone alarm still
        rings, so it only fails "safe" (loud). Is that acceptable?
