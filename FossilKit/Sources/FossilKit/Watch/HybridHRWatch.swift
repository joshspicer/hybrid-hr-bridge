import Foundation

/// Static facts about the connected watch (Device Information Service + DEVICE_INFO file).
public struct WatchIdentity: Sendable, Equatable {
    public var modelNumber = ""
    public var serialNumber = ""
    public var firmware = FirmwareVersion("")
    public var softwareRevision = ""
    public var securityVersion: String?
    public var supportedFileVersions: [UInt8: UInt16] = [:]
    public var modelName: String { WatchModel.name(for: modelNumber) }
}

/// Where the connection sequence currently is. Mirrors the GBDevice.State transitions in FossilHRWatchAdapter.
public enum WatchPhase: Sendable, Equatable {
    case connecting
    case readingDeviceInfo
    case authenticating
    /// Firmware ≥ 2.22 asks the wearer to confirm the phone by pressing a button on the watch.
    case waitingForWatchConfirmation
    case initializing
    case ready(authenticated: Bool)
    case disconnected
    case failed(String)
}

/// User-facing settings pushed to the watch during initialisation.
public struct WatchPreferences: Codable, Sendable, Equatable {
    public var imperialUnits = false
    /// Canned replies for calls (QuickReplyConfigurationPutRequest). Empty disables quick replies.
    public var quickReplies: [String] = []
    /// Button bindings; only apps that are installed are sent (FossilHRWatchAdapter.overwriteButtons).
    public var buttons = ButtonLayout()
    /// Bundle identifiers that get their own notification filter entry (otherwise "generic" is used).
    public var notificationApps: [String] = []
    /// When true, run CheckDeviceNeedsConfirmation / ConfirmOnDevice on firmware ≥ 2.22
    /// (Gadgetbridge pref `enable_on_device_confirmation`, default true).
    public var confirmOnWatch = true
    public init() {}
}

public struct ButtonLayout: Codable, Sendable, Equatable {
    // Defaults from FossilHRWatchAdapter.overwriteButtons.
    public var topShort = "weatherApp"
    public var topLong = "weatherApp"
    public var middleShort = "commuteApp"
    public var middleLong = "launcherApp" // firmware ≥ 3.0 only
    public var bottomShort = "musicApp"
    public var bottomLong = "musicApp"
    public init() {}

    /// Button choices that are actions of the At a Glance face, not watch apps (apps/ataglance/app.js
    /// open_assigned). Only a custom face gets them; the watch's own button setup skips them.
    public static let faceActions: Set<String> = ["faceRefresh", "faceZone", "faceMore"]

    /// The watch only accepts installed apps for a button (overwriteButtons), so a factory default the
    /// watch doesn't have leaves that button dead. Seen on hardware (fw VA0.0.3.0r.v21): no weatherApp or
    /// commuteApp, so top and middle did nothing, while launcherApp (the main menu) and
    /// notificationsPanelApp were installed. This swaps such defaults for those two; anything the user
    /// chose is kept.
    public func fillingDeadDefaults(installed: Set<String>) -> ButtonLayout {
        guard !installed.isEmpty else { return self }
        let defaults = ButtonLayout()
        let slots: [(WritableKeyPath<ButtonLayout, String>, [String])] = [
            (\.topShort, ["notificationsPanelApp"]), (\.topLong, ["notificationsPanelApp"]),
            (\.middleShort, ["launcherApp", "notificationsPanelApp"]), (\.middleLong, ["launcherApp", "notificationsPanelApp"]),
            (\.bottomShort, ["notificationsPanelApp"]), (\.bottomLong, ["notificationsPanelApp"]),
        ]
        var out = self
        for (slot, replacements) in slots where self[keyPath: slot] == defaults[keyPath: slot] && !installed.contains(self[keyPath: slot]) {
            if let r = replacements.first(where: installed.contains) { out[keyPath: slot] = r }
        }
        return out
    }

    public func assignments(firmware: FirmwareVersion) -> [ButtonAssignment] {
        let single = firmware.isKnown && firmware < FirmwareVersion(major: 2, minor: 19) ? "single_click" : "short_press_release"
        var list = [
            ButtonAssignment(event: "top_\(single)", appName: topShort),
            ButtonAssignment(event: "top_hold", appName: topLong),
            ButtonAssignment(event: "middle_\(single)", appName: middleShort),
        ]
        if firmware >= FirmwareVersion(major: 3, minor: 0) {
            list.append(ButtonAssignment(event: "middle_hold", appName: middleLong))
        }
        list.append(ButtonAssignment(event: "bottom_\(single)", appName: bottomShort))
        list.append(ButtonAssignment(event: "bottom_hold", appName: bottomLong))
        return list
    }
}

/// High-level API for a Fossil / Skagen Hybrid HR. One instance per connection.
///
/// The connection sequence follows FossilHRWatchAdapter.initialize():
/// MTU → app list → DEVICE_INFO (file versions) → VerifyPrivateKey → (fw ≥ 2.22) confirm on watch →
/// notification icons + filters → quick replies → units → read config → set time → buttons.
public actor HybridHRWatch {
    public nonisolated let session: WatchSession
    public private(set) var identity = WatchIdentity()
    public private(set) var phase: WatchPhase = .connecting
    public private(set) var authenticated = false
    public private(set) var installedApps: [InstalledApp] = []
    public private(set) var configuration: WatchConfiguration?
    /// When `configuration` was last read from the watch.
    public private(set) var configurationReadAt: Date?
    public var preferences: WatchPreferences

    /// Events after HybridHRWatch has done its own automatic handling (acks etc.).
    public nonisolated let events: AsyncStream<WatchEvent>
    private let eventContinuation: AsyncStream<WatchEvent>.Continuation
    public nonisolated let phases: AsyncStream<WatchPhase>
    private let phaseContinuation: AsyncStream<WatchPhase>.Continuation

    /// Supplies weather when a watch app asks for it (weatherInfo / widget requests).
    public var weatherProvider: (@Sendable () async -> WeatherReport?)?
    /// Last call notification, so quick replies can be matched (FossilHRWatchAdapter.currentCallSpec).
    var activeCall: String?
    private var eventTask: Task<Void, Never>?
    /// Last heart rate traced; the watch notifies about once a second, so only changes are logged.
    private var lastTracedHeartRate: Int?

    public init(transport: WatchTransport, secretKey: Data?, preferences: WatchPreferences = WatchPreferences()) {
        // Every link is traced (packets with protocol decode, request spans, counters).
        session = WatchSession(transport: transport as? TracingTransport ?? TracingTransport(transport))
        session.context.secretKey = secretKey
        self.preferences = preferences
        (events, eventContinuation) = AsyncStream<WatchEvent>.makeStream()
        (phases, phaseContinuation) = AsyncStream<WatchPhase>.makeStream(bufferingPolicy: .bufferingNewest(16))
    }

    public func setWeatherProvider(_ provider: (@Sendable () async -> WeatherReport?)?) { weatherProvider = provider }
    public func setPreferences(_ p: WatchPreferences) { preferences = p }

    private func setPhase(_ p: WatchPhase) {
        phase = p
        phaseContinuation.yield(p)
        FossilLog.info("Watch", "phase → \(p)")
        FossilTrace.emit(.phase("\(p)"))
    }

    // MARK: - Connection sequence

    /// Runs the full Gadgetbridge initialisation. Returns when the watch is ready (or throws).
    public func connect() async throws {
        await session.start()
        startEventLoop()
        do {
            setPhase(.readingDeviceInfo)
            try await readIdentity()
            _ = try? await refreshApps()
            try await readDeviceInfoFile()

            if identity.firmware.isDummy {
                FossilLog.warning("Watch", "Dummy firmware (\(identity.firmware.raw)) — skipping initialisation like Gadgetbridge")
                setPhase(.ready(authenticated: false))
                return
            }

            setPhase(.authenticating)
            authenticated = await authenticate()
            var confirmed = authenticated
            if authenticated, preferences.confirmOnWatch, identity.firmware >= FirmwareVersion(major: 2, minor: 22) {
                confirmed = try await confirmOnWatch()
            }
            setPhase(.initializing)
            try await initializeAfterConfirmation(authenticated: authenticated && confirmed)
            setPhase(.ready(authenticated: authenticated))
        } catch {
            setPhase(.failed(error.localizedDescription))
            throw error
        }
    }

    public func disconnect() async {
        await session.close()
        eventTask?.cancel()
        setPhase(.disconnected)
        eventContinuation.finish()
        phaseContinuation.finish()
    }

    /// Called by the transport owner when the BLE link drops.
    public func linkLost() async {
        await session.close()
        setPhase(.disconnected)
    }

    private func readIdentity() async throws {
        func string(_ c: Characteristic) async -> String {
            guard let d = try? await session.read(c) else { return "" }
            return String(decoding: d.prefix { $0 != 0 }, as: UTF8.self)
        }
        identity.modelNumber = await string(.modelNumber)
        identity.serialNumber = await string(.serialNumber)
        identity.firmware = FirmwareVersion(await string(.firmwareRevision))
        identity.softwareRevision = await string(.softwareRevision)
        FossilLog.info("Watch", "\(identity.modelName) (\(identity.modelNumber)) fw \(identity.firmware.raw) serial \(identity.serialNumber)")
    }

    /// GetDeviceInfoRequest — must run before any wrapped put, it tells us each handle's file version.
    private func readDeviceInfoFile() async throws {
        let file = try await session.perform(FileGetRequest(.deviceInfo))
        let info = try DeviceInfoFile(payload: FileContainer.unwrap(file))
        identity.supportedFileVersions = info.supportedFileVersions
        identity.securityVersion = info.securityVersion
        session.context.supportedFileVersions = info.supportedFileVersions
        FossilLog.info("Watch", "file versions: " + info.supportedFileVersions.sorted { $0.key < $1.key }
            .map { String(format: "%02x→%d", $0.key, $0.value) }.joined(separator: " "))
    }

    private func authenticate() async -> Bool {
        guard session.context.secretKey != nil else {
            FossilLog.warning("Watch", "No secret key set — continuing unauthenticated (limited features)")
            return false
        }
        do {
            try await session.perform(VerifyPrivateKeyRequest())
            return true
        } catch {
            FossilLog.error("Watch", "Authentication failed: \(error.localizedDescription)")
            return false
        }
    }

    /// FossilHRWatchAdapter.confirmOnWatch + pairToWatch
    private func confirmOnWatch() async throws -> Bool {
        let needs = try await session.perform(CheckDeviceNeedsConfirmationRequest())
        guard needs else { return true }
        setPhase(.waitingForWatchConfirmation)
        let ok = (try? await session.perform(ConfirmOnDeviceRequest())) ?? false
        guard ok else {
            FossilLog.warning("Watch", "Connection was not confirmed on the watch")
            return false
        }
        let paired = try await session.perform(DevicePairingRequest(perform: false))
        if !paired {
            let result = try await session.perform(DevicePairingRequest(perform: true))
            FossilLog.info("Watch", "watch pairing result: \(result)")
        }
        return true
    }

    /// FossilHRWatchAdapter.initializeAfterWatchConfirmation
    private func initializeAfterConfirmation(authenticated: Bool) async throws {
        await step("notification config") { try await self.pushNotificationConfiguration() }
        await step("quick replies") { try await self.pushQuickReplies() }
        if authenticated {
            await step("units") { try await self.setUnits(imperial: self.preferences.imperialUnits) }
            await step("read settings") { _ = try await self.readConfiguration() }
            await step("set time") { try await self.syncTime() }
        }
        await step("buttons") { try await self.pushButtons() }
    }

    /// Runs one initialisation step; failures are logged, not fatal (Gadgetbridge queues them independently).
    private func step(_ name: String, _ body: () async throws -> Void) async {
        do { try await body() } catch {
            FossilLog.error("Watch", "init step '\(name)' failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Low-level helpers used by the feature extensions

    func requireAuth() throws {
        guard authenticated else { throw FossilError.notAuthenticated }
    }

    /// Uploads a file, retrying once, more slowly, if the watch says it arrived damaged. On hardware a
    /// 21 KB upload sometimes ends in a CRC mismatch, and the next write right after it in MISS_PACKET;
    /// the watch keeps nothing from a failed upload, so sending the whole file again is safe.
    func put(_ handle: WatchFileHandle, _ payload: Data, mode: FilePutRequest.Mode = .wrapped, progress: ((Int, Int) -> Void)? = nil) async throws {
        do {
            try await putOnce(handle, payload, mode: mode, progress: progress)
        } catch let error where Self.isDamagedUpload(error) {
            FossilLog.warning("FileTransfer", "\(handle) upload failed (\(error.localizedDescription)); sending it again, slower")
            try? await session.perform(FileCloseRequest(handle)) // the watch leaves a failed upload open
            try? await Task.sleep(nanoseconds: 2_000_000_000) // seen right after connecting, while the watch is busy
            let gap = await session.fileDataGap
            await session.setFileDataGap(gap * 2)
            do { try await putOnce(handle, payload, mode: mode, progress: progress) } catch {
                await session.setFileDataGap(gap)
                if Self.isDamagedUpload(error) { try? await session.perform(FileCloseRequest(handle)) }
                throw error
            }
            await session.setFileDataGap(gap)
        }
    }

    static func isDamagedUpload(_ error: Error) -> Bool {
        switch error {
        case FossilError.crcMismatch: true
        case FossilError.watchStatus(_, ResultCode.missPacket.rawValue): true
        default: false
        }
    }

    private func putOnce(_ handle: WatchFileHandle, _ payload: Data, mode: FilePutRequest.Mode, progress: ((Int, Int) -> Void)?) async throws {
        let req = FilePutRequest(handle: handle, data: payload, mode: mode)
        req.onProgress = progress
        if mode == .encrypted {
            try requireAuth()
            try await session.performEncrypted(req)
        } else {
            try await session.perform(req)
        }
    }

    func setInstalledApps(_ apps: [InstalledApp]) { installedApps = apps }
    func setConfiguration(_ c: WatchConfiguration) { configuration = c; configurationReadAt = Date() }
    func emit(_ e: WatchEvent) {
        switch e {
        case .heartbeat: break
        case .heartRate(let bpm):
            if bpm != lastTracedHeartRate { lastTracedHeartRate = bpm; FossilTrace.emit(.event("\(e)")) }
        default: FossilTrace.emit(.event("\(e)"))
        }
        eventContinuation.yield(e)
    }

    /// Link counters (packets, bytes, request outcomes) for diagnostics.
    public nonisolated var linkStats: LinkStats.Snapshot? { session.stats?.snapshot }

    /// Live heart rate (about one reading a second) only while it's on screen; off saves both batteries.
    public nonisolated func setLiveHeartRate(_ on: Bool) async { await session.transport.setLiveHeartRate(on) }

    private func startEventLoop() {
        guard eventTask == nil else { return }
        let stream = session.unsolicited
        eventTask = Task { [weak self] in
            for await n in stream {
                guard let self, let event = WatchEvent.parse(n) else { continue }
                await self.handle(event)
            }
        }
    }
}
