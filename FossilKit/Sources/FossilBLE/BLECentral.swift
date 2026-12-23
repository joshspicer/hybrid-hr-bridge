import Foundation
@preconcurrency import CoreBluetooth
import FossilKit

/// A watch seen while scanning (or already connected to the system).
public struct DiscoveredWatch: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    /// True when found via `retrieveConnectedPeripherals` (already linked to iOS, not advertising).
    public let alreadyConnected: Bool

    public init(id: UUID, name: String, rssi: Int, alreadyConnected: Bool) {
        self.id = id; self.name = name; self.rssi = rssi; self.alreadyConnected = alreadyConnected
    }
}

public enum BLEError: LocalizedError {
    case bluetoothUnavailable(CBManagerState)
    case peripheralNotFound
    case connectionFailed(String)
    case missingCharacteristics([String])

    public var errorDescription: String? {
        switch self {
        case .bluetoothUnavailable(.poweredOff): return "Bluetooth is off. Turn it on in Control Center or iPhone Settings."
        case .bluetoothUnavailable(.unauthorized): return "This app isn't allowed to use Bluetooth. Allow it in iPhone Settings."
        case .bluetoothUnavailable: return "Bluetooth isn't available right now."
        case .peripheralNotFound: return "Watch not found. Keep it close and awake."
        case .connectionFailed(let s): return "Connection failed: \(s)"
        case .missingCharacteristics(let c): return "The watch is missing expected characteristics: \(c.joined(separator: ", "))"
        }
    }
}

/// Owns the CBCentralManager: scanning, connecting and reconnecting.
/// All CoreBluetooth callbacks run on one private serial queue.
public final class BLECentral: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    public static let fossilService = CBUUID(string: "3dda0001-957f-7d4a-34a6-74696673696d")
    /// Advertised names of Fossil / Skagen hybrids (QHybridCoordinator.getSupportedType matches on these too).
    public static let namePrefixes = ["Hybrid HR", "Fossil", "Skagen", "HR ", "Q "]

    let queue = DispatchQueue(label: "FossilBLE.central")
    private var manager: CBCentralManager!
    private var stateWaiters: [CheckedContinuation<Void, Error>] = []
    private var scanContinuation: AsyncStream<DiscoveredWatch>.Continuation?
    private var connecting: [UUID: CheckedContinuation<CBPeripheral, Error>] = [:]
    private var transports: [UUID: BLETransport] = [:]
    private var peripherals: [UUID: CBPeripheral] = [:]

    /// Called (on the BLE queue) when a connected watch disconnects unexpectedly.
    public var onDisconnect: (@Sendable (UUID, Error?) -> Void)?
    /// Called (on the BLE queue) when iOS starts or stops sharing its notifications with a watch (ANCS).
    public var onANCSAuthorization: (@Sendable (UUID, Bool) -> Void)?
    /// Bluetooth came back on (e.g. toggled off and on): iOS reconnects a bonded watch by itself within
    /// seconds (seen in an HCI trace, docs/ANCS_TRACE_FINDINGS.md), so a reconnect should start now.
    public var onPoweredOn: (@Sendable () -> Void)?
    /// Connect attempts that failed while asking for ANCS, per watch: after two, connect without it.
    private var ancsFailures: [UUID: Int] = [:]

    /// - Parameter restoreIdentifier: enables CoreBluetooth state restoration (background reconnects on iOS).
    public init(restoreIdentifier: String? = nil) {
        super.init()
        var options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: true]
        #if os(iOS)
        if let restoreIdentifier { options[CBCentralManagerOptionRestoreIdentifierKey] = restoreIdentifier }
        #endif
        manager = CBCentralManager(delegate: self, queue: queue, options: options)
    }

    public var state: CBManagerState { queue.sync { manager.state } }

    /// Waits until Bluetooth is powered on (or throws if it is unavailable).
    public func waitUntilPoweredOn() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                switch self.manager.state {
                case .poweredOn: c.resume()
                case .unknown, .resetting: self.stateWaiters.append(c)
                default: c.resume(throwing: BLEError.bluetoothUnavailable(self.manager.state))
                }
            }
        }
    }

    /// Scans for hybrids. Watches already connected to iOS are reported first.
    /// The stream ends when `stopScan()` is called.
    public func scan() async throws -> AsyncStream<DiscoveredWatch> {
        try await waitUntilPoweredOn()
        let (stream, continuation) = AsyncStream<DiscoveredWatch>.makeStream()
        queue.async {
            self.scanContinuation?.finish()
            self.scanContinuation = continuation
            let services = [Self.fossilService, CBUUID(string: "180A")]
            for p in self.manager.retrieveConnectedPeripherals(withServices: services) {
                self.peripherals[p.identifier] = p
                continuation.yield(DiscoveredWatch(id: p.identifier, name: p.name ?? "Hybrid watch", rssi: 0, alreadyConnected: true))
            }
            // The HR doesn't always advertise its service UUID, so scan broadly and filter by name/service.
            self.manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
        return stream
    }

    public func stopScan() {
        queue.async {
            self.manager.stopScan()
            self.scanContinuation?.finish()
            self.scanContinuation = nil
        }
    }

    /// Connects to a watch by its CoreBluetooth identifier and prepares the GATT transport.
    /// - Parameter timeout: nil keeps the connection request pending until the watch is in range —
    ///   free on iOS, and the right choice for background reconnection (iOS wakes the app on connect).
    public func connect(_ id: UUID, timeout: TimeInterval? = 20) async throws -> BLETransport {
        let started = Date()
        try await waitUntilPoweredOn()
        let peripheral: CBPeripheral = try await withCheckedThrowingContinuation { c in
            queue.async {
                guard let p = self.peripherals[id] ?? self.manager.retrievePeripherals(withIdentifiers: [id]).first else {
                    c.resume(throwing: BLEError.peripheralNotFound)
                    return
                }
                self.peripherals[id] = p
                // A newer connect supersedes a pending one (e.g. user taps Connect during reconnection).
                if let superseded = self.connecting.removeValue(forKey: id) {
                    FossilLog.debug("BLE", "superseding a pending connect request")
                    superseded.resume(throwing: FossilError.cancelled)
                }
                self.connecting[id] = c
                FossilLog.info("BLE", "connecting to \(p.name ?? id.uuidString) (state \(Self.describe(p.state)), timeout \(timeout.map { "\(Int($0))s" } ?? "none"))")
                self.manager.connect(p, options: self.connectOptions(id))
                guard let timeout else { return }
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    if let pending = self.connecting.removeValue(forKey: id) {
                        self.manager.cancelPeripheralConnection(p)
                        pending.resume(throwing: BLEError.connectionFailed("timed out"))
                    }
                }
            }
        }
        FossilLog.info("BLE", String(format: "link up after %.1fs, setting up GATT", Date().timeIntervalSince(started)))
        let transport = BLETransport(peripheral: peripheral, queue: queue)
        queue.sync { transports[id] = transport }
        do {
            try await transport.discover()
        } catch {
            FossilLog.error("BLE", "GATT setup failed: \(error.localizedDescription)")
            disconnect(id)
            throw error
        }
        FossilLog.info("BLE", String(format: "ready %.1fs after connect request", Date().timeIntervalSince(started)))
        return transport
    }

    /// The watch shows iPhone notifications by reading ANCS from iOS itself (our own test notification
    /// goes over Fossil's protocol instead, which is why it works without this). iOS only shares ANCS with
    /// an accessory connected with CBConnectPeripheralOptionRequiresANCS (iOS 13): it then pairs with the
    /// watch and asks the user once, and Settings ▸ Bluetooth ▸ ⓘ gets Share System Notifications.
    /// Seen on hardware 2026-12-16: connected without it, no iPhone notification reached the watch.
    func connectOptions(_ id: UUID) -> [String: Any]? {
        #if os(iOS)
        if ancsFailures[id, default: 0] < 2 { return [CBConnectPeripheralOptionRequiresANCS: true] }
        FossilLog.warning("BLE", "connecting without asking for notification sharing (two attempts with it failed)")
        #endif
        return nil
    }

    /// Whether iOS shares its notifications with this watch (nil: unknown, or not on iOS).
    public func ancsAuthorized(_ id: UUID) -> Bool? {
        #if os(iOS)
        return queue.sync { peripherals[id]?.ancsAuthorized }
        #else
        return nil
        #endif
    }

    public func disconnect(_ id: UUID) {
        queue.async {
            if let p = self.peripherals[id] { self.manager.cancelPeripheralConnection(p) }
        }
    }

    static func describe(_ s: CBManagerState) -> String {
        switch s {
        case .poweredOn: return "on"
        case .poweredOff: return "off"
        case .unauthorized: return "not allowed for this app (Settings ▸ Privacy ▸ Bluetooth)"
        case .unsupported: return "unsupported on this device"
        case .resetting: return "resetting"
        default: return "unknown"
        }
    }

    static func describe(_ s: CBPeripheralState) -> String {
        switch s {
        case .connected: return "connected"
        case .connecting: return "connecting"
        case .disconnecting: return "disconnecting"
        default: return "disconnected"
        }
    }

    // MARK: CBCentralManagerDelegate (BLE queue)

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        FossilLog.info("BLE", "Bluetooth is \(Self.describe(central.state))")
        guard central.state != .unknown, central.state != .resetting else { return }
        let waiters = stateWaiters
        stateWaiters.removeAll()
        for w in waiters {
            if central.state == .poweredOn { w.resume() } else { w.resume(throwing: BLEError.bluetoothUnavailable(central.state)) }
        }
        if central.state == .poweredOn {
            onPoweredOn?()
        } else {
            // iOS sends no didDisconnectPeripheral when Bluetooth powers off (seen on hardware 2026-12-17: the
            // app kept showing "connected" and never reconnected), so report the drop here.
            let lost = transports
            transports.removeAll()
            for (id, t) in lost {
                let error = BLEError.bluetoothUnavailable(central.state)
                FossilLog.warning("BLE", "link lost: Bluetooth is \(Self.describe(central.state))")
                t.linkLost(error)
                onDisconnect?(id, error)
            }
            // Commands only work while powered on, and peripherals can become invalid (CBCentralManager.h):
            // fail pending connects instead of leaving them waiting forever, and retrieve afresh next time.
            let pending = connecting
            connecting.removeAll()
            peripherals.removeAll()
            for (_, c) in pending { c.resume(throwing: BLEError.bluetoothUnavailable(central.state)) }
        }
    }

    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        for p in (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]) ?? [] {
            FossilLog.info("BLE", "restored peripheral \(p.name ?? p.identifier.uuidString)")
            peripherals[p.identifier] = p
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        guard services.contains(Self.fossilService) || Self.namePrefixes.contains(where: { name.hasPrefix($0) }) else { return }
        peripherals[peripheral.identifier] = peripheral
        scanContinuation?.yield(DiscoveredWatch(id: peripheral.identifier, name: name.isEmpty ? "Hybrid watch" : name,
                                                rssi: RSSI.intValue, alreadyConnected: false))
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        #if os(iOS)
        FossilLog.info("BLE", "connected \(peripheral.name ?? ""); iPhone notifications \(peripheral.ancsAuthorized ? "shared" : "not shared") with it (ANCS)")
        ancsFailures[peripheral.identifier] = 0
        #else
        FossilLog.info("BLE", "connected \(peripheral.name ?? "")")
        #endif
        connecting.removeValue(forKey: peripheral.identifier)?.resume(returning: peripheral)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        FossilLog.error("BLE", "failed to connect: \(error.map(BLETransport.describe) ?? "unknown error")")
        ancsFailures[peripheral.identifier, default: 0] += 1
        connecting.removeValue(forKey: peripheral.identifier)?
            .resume(throwing: BLEError.connectionFailed(error?.localizedDescription ?? "unknown error"))
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        FossilLog.warning("BLE", "disconnected \(peripheral.name ?? ""): \(error.map(BLETransport.describe) ?? "by request")")
        connecting.removeValue(forKey: peripheral.identifier)?
            .resume(throwing: BLEError.connectionFailed(error?.localizedDescription ?? "disconnected"))
        transports.removeValue(forKey: peripheral.identifier)?.linkLost(error)
        onDisconnect?(peripheral.identifier, error)
    }

    #if os(iOS)
    public func centralManager(_ central: CBCentralManager, didUpdateANCSAuthorizationFor peripheral: CBPeripheral) {
        FossilLog.info("BLE", "iPhone notifications now \(peripheral.ancsAuthorized ? "shared" : "not shared") with \(peripheral.name ?? "the watch") (ANCS)")
        onANCSAuthorization?(peripheral.identifier, peripheral.ancsAuthorized)
    }
    #endif
}
