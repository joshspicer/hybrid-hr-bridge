import Foundation

// Feature operations. Each method names the Gadgetbridge method it mirrors.
public extension HybridHRWatch {

    // MARK: JSON

    /// JsonPutRequest: raw put of UTF-8 JSON to 0x05XX (rolling index).
    func sendJSON(_ object: [String: Any]) async throws {
        try await sendJSON(data: WatchJSON.serialize(object))
    }

    /// FossilHRWatchAdapter.pushConfigJson — newlines are stripped like Gadgetbridge does.
    func sendJSON(string: String) async throws {
        try await sendJSON(data: Data(string.replacingOccurrences(of: "\n", with: "").utf8))
    }

    func sendJSON(data: Data) async throws {
        FossilLog.debug("JSON", "→ \(String(decoding: data, as: UTF8.self))")
        try await put(session.context.nextJsonHandle(), data, mode: .raw)
    }

    // MARK: Time & configuration (encrypted CONFIGURATION file)

    /// FossilHRWatchAdapter.setTime
    func syncTime(_ date: Date = Date(), timeZone: TimeZone = .current) async throws {
        try await writeConfiguration([.timeNow(date, timeZone: timeZone)])
    }

    /// ConfigurationPutRequest (FileEncryptedPutRequest on the HR).
    func writeConfiguration(_ items: [ConfigItem]) async throws {
        try await put(.configuration, ConfigItem.encode(items), mode: .encrypted)
    }

    /// ConfigurationGetRequest = VerifyPrivateKey → FileLookup(0x08) → FileEncryptedGet(resolved handle).
    @discardableResult
    func readConfiguration() async throws -> WatchConfiguration {
        try requireAuth()
        let file = try await session.transaction { s -> Data in
            try await s.run(VerifyPrivateKeyRequest())
            let handle = try await s.run(FileLookupRequest(major: WatchFileHandle.configuration.major)) ?? .configuration
            return try await s.run(FileEncryptedGetRequest(handle))
        }
        let config = try WatchConfiguration(fileData: file)
        setConfiguration(config)
        if let b = config.battery { FossilLog.info("Watch", "battery \(b.percentage)% (\(b.voltageMillivolts) mV)") }
        return config
    }

    func setUnits(imperial: Bool) async throws { try await writeConfiguration([.units(imperial: imperial)]) }
    func setStepGoal(_ steps: Int) async throws { try await writeConfiguration([.dailyStepGoal(Int32(steps))]) }
    /// 0…100. FossilHRWatchAdapter.setVibrationStrength
    func setVibrationStrength(_ strength: Int) async throws {
        try await writeConfiguration([.vibrationStrength(UInt8(clamping: strength))])
    }
    func setInactivityWarning(_ warning: InactivityWarning) async throws { try await writeConfiguration([.inactivityWarning(warning)]) }
    func setFitnessRecognition(_ fitness: FitnessRecognition) async throws { try await writeConfiguration([.fitness(fitness)]) }
    /// 0 = off, 1 = continuous, 2 = low power (DeviceSettingsPreferenceConst hr measurement mode).
    func setHeartRateMode(_ mode: UInt8) async throws { try await writeConfiguration([.heartRateMeasurementMode(mode)]) }

    // MARK: Activity

    /// onFetchActivityData: lookup → encrypted get → parse → delete the file from the watch.
    /// Returns nil when there is nothing new.
    func fetchActivity(deleteAfterRead: Bool = true) async throws -> (file: ActivityFile, raw: Data)? {
        try requireAuth()
        guard let handle = try await session.perform(FileLookupRequest(major: WatchFileHandle.activityFile.major)) else {
            FossilLog.info("Activity", "No activity data to sync")
            return nil
        }
        let raw: Data
        do {
            raw = try await session.performEncrypted(FileEncryptedGetRequest(handle))
        } catch FossilError.crcMismatch {
            // Seen on a real watch (fw VA0.0.3.0r.v21): a just-cleared activity file grew during the read
            // (get-init announced 88 bytes, the done packet 94), so its CRC covers data we never got.
            // Gadgetbridge just fails here; one more read picks up the settled file.
            FossilLog.info("Activity", "activity file changed while reading it; reading it again")
            raw = try await session.performEncrypted(FileEncryptedGetRequest(handle))
        }
        let parsed = try ActivityParser.parse(raw)
        FossilLog.info("Activity", "parsed \(parsed.samples.count) samples, \(parsed.spo2.count) SpO2, \(parsed.workouts.count) workouts")
        if deleteAfterRead { try await session.perform(FileDeleteRequest(handle)) }
        return (parsed, raw)
    }

    // MARK: Apps

    /// ApplicationsListRequest: lookup(APP_CODE) → plain get on the resolved handle.
    @discardableResult
    func refreshApps() async throws -> [InstalledApp] {
        let apps: [InstalledApp] = try await session.transaction { s in
            guard let handle = try await s.run(FileLookupRequest(major: WatchFileHandle.appCode.major)) else { return [] }
            return try InstalledApp.parseList(try await s.run(FileGetRequest(handle)))
        }
        setInstalledApps(apps)
        FossilLog.info("Apps", "installed: " + apps.map { "\($0.name) \($0.version)" }.joined(separator: ", "))
        return apps
    }

    /// onInstallApp → uploadFileIncludesHeader: the .wapp already carries handle, header and CRC.
    func install(_ wapp: Data, progress: ((Int, Int) -> Void)? = nil) async throws {
        let file = try WappFile(data: wapp) // validates before we touch the watch
        FossilLog.info("Apps", "installing \(file.identifier) \(file.version) (\(wapp.count) bytes)")
        try await put(.appCode, wapp, mode: .raw, progress: progress)
        try await refreshApps()
    }

    /// uninstallApp: FileDelete(0x15 << 8 | app handle)
    func uninstall(_ name: String) async throws {
        guard let app = installedApps.first(where: { $0.name == name }) else { throw FossilError.appNotInstalled(name) }
        try await session.perform(FileDeleteRequest(app.handle))
        try await refreshApps()
    }

    /// SelectedThemePutRequest
    func activateWatchface(_ name: String) async throws { try await sendJSON(WatchJSON.selectTheme(name)) }

    /// startAppOnWatch
    func startApp(_ name: String) async throws { try await sendJSON(WatchJSON.startApp(name)) }

    /// FileGetRawRequest on any handle (downloadFile). Returns the whole file including the 12-byte header.
    func downloadFile(_ handle: WatchFileHandle) async throws -> Data {
        try await session.perform(FileGetRequest(handle))
    }

    // MARK: Buttons

    /// overwriteButtons: only apps installed on the watch (plus the built-in workoutApp) are sent.
    func pushButtons(_ layout: ButtonLayout? = nil) async throws {
        if let layout { preferences.buttons = layout }
        let names = Set(installedApps.map(\.name))
        let all = preferences.buttons.assignments(firmware: identity.firmware)
        let available = all.filter { names.contains($0.appName) || ($0.appName == "workoutApp" && !names.isEmpty) }
        let face = all.filter { available.contains($0) || ButtonLayout.faceActions.contains($0.appName) }
        try await sendJSON(WatchJSON.buttons(available, face: face))
    }

    // MARK: Notifications

    /// setNotificationConfigurations: icons to 0x0701, then filters to 0x0C00.
    func pushNotificationConfiguration(extraIcons: [NotificationIcon] = [], filters extra: [NotificationFilter]? = nil) async throws {
        try await put(.assetNotificationImages, NotificationIcon.encode(DefaultIcons.all + extraIcons))
        let appFilters = extra ?? preferences.notificationApps.map {
            NotificationFilter(packageName: $0, iconName: DefaultIcons.genericName)
        }
        try await put(.notificationFilter, NotificationFilter.encode([.generic, .call] + appFilters))
    }

    /// setQuickRepliesConfiguration: reply icon to 0x0703 and messages to 0x1300.
    func pushQuickReplies(_ replies: [String]? = nil) async throws {
        if let replies { preferences.quickReplies = replies }
        guard !preferences.quickReplies.isEmpty else { return }
        let icon = DefaultIcons.all.first { $0.fileName == DefaultIcons.messageName }!
        try await put(.assetReplyImages, NotificationIcon.encode([icon]))
        try await put(.replyMessages, QuickReplies.encode(preferences.quickReplies))
    }

    /// PlayTextNotificationRequest. `appIdentifier` must match a filter entry (or "generic").
    func showNotification(appIdentifier: String = "generic", sender: String, message: String, id: UInt32) async throws {
        let known = appIdentifier == "generic" || preferences.notificationApps.contains(appIdentifier)
        let pkg = known ? appIdentifier : "generic"
        try await put(.notificationPlay, NotificationPayload.text(packageName: pkg, sender: sender, message: message, messageId: id))
    }

    /// DismissTextNotificationRequest
    func dismissNotification(id: UInt32) async throws {
        try await put(.notificationPlay, NotificationPayload.dismiss(messageId: id))
    }

    /// PlayCallNotificationRequest (start = true shows the call, false removes it).
    func showIncomingCall(from caller: String) async throws {
        activeCall = caller
        try await put(.notificationPlay, NotificationPayload.call(caller: caller, start: true, quickReplies: !preferences.quickReplies.isEmpty))
    }

    func endCall() async throws {
        activeCall = nil
        try await put(.notificationPlay, NotificationPayload.call(caller: "", start: false, quickReplies: false))
    }

    // MARK: Music

    /// MusicInfoSetRequest
    func setMusicInfo(artist: String, album: String, title: String) async throws {
        try await put(.musicInfo, MusicInfo.encode(artist: artist, album: album, title: title))
    }

    /// MusicControlRequest — [02 05 cmd 00] on 3dda0006, no response.
    func sendMusicCommand(_ command: MusicPhoneCommand) async throws {
        try await session.perform(FireAndForgetRequest("MusicControl", .events, [0x02, 0x05, command.rawValue, 0x00]))
    }

    func setMusicPlaying(_ playing: Bool) async throws { try await sendMusicCommand(playing ? .setPlaying : .setPaused) }

    // MARK: Alarms, weather, calendar, misc

    /// AlarmsSetRequest, then a read-back: success means the watch now holds exactly these alarms.
    /// (A real watch serves back the alarm file it was sent: 0x0A00 v3, checked on fw VA0.0.3.0r.v21.)
    func setAlarms(_ alarms: [WatchAlarm]) async throws {
        let version = session.context.fileVersion(for: .alarms)
        try await put(.alarms, WatchAlarm.encode(alarms, fileVersion: version))
        guard try await watchHasAlarms(alarms) else {
            throw FossilError.unexpectedResponse("the watch's alarm list doesn't match what was sent")
        }
    }

    /// Whether the watch's alarm file holds exactly `alarms` (enabled ones, as `setAlarms` writes them).
    /// Used after writing, and on connect to catch a watch that was reset or changed by another app.
    func watchHasAlarms(_ alarms: [WatchAlarm]) async throws -> Bool {
        let version = session.context.fileVersion(for: .alarms)
        let onWatch: Data
        do {
            onWatch = try FileContainer.unwrap(try await downloadFile(.alarms))
        } catch FossilError.watchStatus(_, ResultCode.firmwareInternalErrorNotFound.rawValue) {
            // Seen on hardware after the watch restarted: no alarm file means no alarms.
            onWatch = Data()
        }
        let matches = onWatch == WatchAlarm.encode(alarms, fileVersion: version)
        if !matches { FossilLog.warning("Alarms", "watch holds a different alarm list (\(onWatch.count) bytes on the watch)") }
        return matches
    }

    /// onSendWeather, or onSendChanceOfRain / onSendUVIndex when the watch asked for that part.
    /// The weather app's locations go only to a watch that has weatherApp installed: without it the watch
    /// rejects them with VERIFICATION_FAIL (seen on every connect, fw VA0.0.3.0r.v21), like a push to a
    /// missing widget (docs/PROTOCOL_SPECIFICATION.md §10).
    func sendWeather(_ report: WeatherReport, _ part: WeatherReport.Part = .conditions) async throws {
        let hasWeatherApp = installedApps.contains { $0.name == "weatherApp" }
        for message in report.messages(part) {
            let forApp = ((message["res"] as? [String: Any])?["set"] as? [String: Any])?["weatherApp._.config.locations"] != nil
            if forApp && !hasWeatherApp && !installedApps.isEmpty { continue }
            try await sendJSON(message)
        }
    }

    /// onSendCalendar
    func sendCalendar(_ events: [CalendarEventInfo]) async throws { try await sendJSON(WatchJSON.calendar(events)) }

    /// onSetNavigationInfo
    func sendNavigation(distance: String, eta: String, instruction: String, nextAction: Int, vibrate: Bool = true) async throws {
        try await sendJSON(WatchJSON.navigation(distance: distance, eta: eta, instruction: instruction,
                                                nextAction: nextAction, autoForeground: true, vibrate: vibrate))
    }

    /// CommuteConfigPutRequest / SetCommuteMenuMessage
    func setCommuteDestinations(_ items: [String]) async throws { try await sendJSON(WatchJSON.commuteDestinations(items)) }
    func sendCommuteMessage(_ message: String, finished: Bool) async throws {
        try await sendJSON(WatchJSON.commuteMessage(message, finished: finished))
    }

    /// AssetFilePutRequest(ASSET_BACKGROUND_IMAGES) + ImagesSetRequest. Pass a 240×240 image for a full background.
    func setBackground(_ images: [AssetImage]) async throws {
        var unique: [AssetFile] = []
        for img in images where !unique.contains(where: { $0.name == img.file.name }) { unique.append(img.file) }
        if !unique.isEmpty { try await put(.assetBackgroundImages, AssetFile.encode(unique)) }
        try await sendJSON(WatchJSON.backgrounds(images.map(\.json)))
    }

    /// onFindDevice: ConfirmOnDeviceRequest makes the watch vibrate until a button is pressed (fw ≥ 2.22).
    /// Returns true when the wearer pressed the button.
    @discardableResult
    func findWatch() async throws -> Bool {
        guard identity.firmware >= FirmwareVersion(major: 2, minor: 22) || !identity.firmware.isKnown else {
            throw FossilError.unsupported("find watch needs firmware 2.22 or newer")
        }
        return (try? await session.perform(ConfirmOnDeviceRequest())) ?? false
    }

    func readBattery() async throws -> Int? {
        let d = try await session.read(.batteryLevel)
        return d.first.map(Int.init)
    }
}

// MARK: - Automatic handling of watch events

extension HybridHRWatch {
    func handle(_ event: WatchEvent) async {
        do {
            switch event {
            case .request(let req):
                try await answer(req)
            case .music(let cmd):
                // handleMusicRequest echoes the command back to the watch.
                if let echo = MusicPhoneCommand(rawValue: cmd.rawValue) { try await sendMusicCommand(echo) }
            case .call:
                // handleCallRequest: dismiss the call UI on the watch.
                try await endCall()
            case .quickReply(let callId, let choice):
                guard activeCall != nil, Int(choice) < preferences.quickReplies.count else { break }
                try await session.perform(FireAndForgetRequest("QuickReplyConfirmation", .events,
                                                               [0x02, 0x04, callId, 0x00, 0x00, 0x00, 0x03, 0x00]))
            default:
                break
            }
        } catch {
            FossilLog.error("Event", "handling \(event) failed: \(error.localizedDescription)")
        }
        emit(event)
    }

    private func answer(_ req: WatchRequest) async throws {
        switch req.kind {
        case .appStatus:
            try await sendJSON(WatchJSON.confirmAppStatus(requestId: req.id))
        case .ringMyPhone(let on):
            try await sendJSON(WatchJSON.ringMyPhone(requestId: req.id, on: on))
        case .weather, .chanceOfRain, .uvIndex:
            if let provider = weatherProvider, let report = await provider() {
                try await sendWeather(report, req.kind == .chanceOfRain ? .chanceOfRain : req.kind == .uvIndex ? .uvIndex : .conditions)
            } else {
                FossilLog.info("Event", "no weather data available — ignoring request")
            }
        default:
            break // logged by the event trace; the app answers app-specific requests
        }
    }
}
