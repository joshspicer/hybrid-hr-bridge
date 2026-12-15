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
        case .bluetoothUnavailable(let s): return "Bluetooth is unavailable (state \(s.rawValue)). Check Settings › Bluetooth and the app's permission."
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
                self.manager.connect(p, options: nil)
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
        if central.state != .poweredOn {
            for (_, t) in transports { t.linkLost(BLEError.bluetoothUnavailable(central.state)) }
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
        FossilLog.info("BLE", "connected \(peripheral.name ?? "")")
        connecting.removeValue(forKey: peripheral.identifier)?.resume(returning: peripheral)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        FossilLog.error("BLE", "failed to connect: \(error.map(BLETransport.describe) ?? "unknown error")")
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
}
