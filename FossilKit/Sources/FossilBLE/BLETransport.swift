import Foundation
@preconcurrency import CoreBluetooth
import FossilKit

/// CoreBluetooth implementation of `WatchTransport` for one connected watch.
///
/// * Write type follows Android's default, which Gadgetbridge relies on: write-without-response when the
///   characteristic supports it, otherwise write-with-response. Without-response writes respect
///   `canSendWriteWithoutResponse` flow control so large uploads don't overrun the radio queue.
/// * Notifications are delivered in callback order on the BLE queue.
/// * iOS can't request an MTU (Gadgetbridge asks for 512); we use what iOS negotiated.
public final class BLETransport: NSObject, WatchTransport, CBPeripheralDelegate, @unchecked Sendable {
    public let peripheral: CBPeripheral
    public let notifications: AsyncStream<WatchNotification>
    private let continuation: AsyncStream<WatchNotification>.Continuation
    private let queue: DispatchQueue

    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var discoveryContinuation: CheckedContinuation<Void, Error>?
    private var pendingServices = 0
    private var pendingReads: [CBUUID: [CheckedContinuation<Data, Error>]] = [:]
    private var pendingWrites: [CBUUID: [CheckedContinuation<Void, Error>]] = [:]
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []
    private var closed = false
    /// Required notifying characteristics whose subscription iOS hasn't confirmed yet. Discovery only
    /// completes once this is empty — otherwise the first request's replies could be dropped.
    private var pendingNotify: Set<CBUUID> = []
    private var characteristicsDiscovered = false
    private var stallStart: Date?
    private var stallCount = 0

    static let requiredNotifying: Set<CBUUID> = Set(
        [Characteristic.control, .fileOperations, .fileData, .authentication, .events].map { CBUUID(string: $0.uuid) })

    static let services: [CBUUID] = [BLECentral.fossilService, CBUUID(string: "180A"), CBUUID(string: "180F"), CBUUID(string: "180D")]

    init(peripheral: CBPeripheral, queue: DispatchQueue) {
        self.peripheral = peripheral
        self.queue = queue
        (notifications, continuation) = AsyncStream<WatchNotification>.makeStream()
        super.init()
        peripheral.delegate = self
    }

    public var identifier: UUID { peripheral.identifier }
    public var name: String { peripheral.name ?? "Hybrid watch" }

    public var maximumWriteLength: Int {
        get async { queue.sync { peripheral.maximumWriteValueLength(for: .withoutResponse) } }
    }

    // MARK: Discovery

    func discover() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                self.discoveryContinuation = c
                self.peripheral.discoverServices(Self.services)
                // Never hang on a watch that doesn't finish discovery / subscription.
                self.queue.asyncAfter(deadline: .now() + 15) {
                    guard self.discoveryContinuation != nil else { return }
                    let pending = self.pendingNotify.map { Characteristic(cbuuid: $0)?.description ?? $0.uuidString }
                    FossilLog.error("BLE", "GATT setup timed out (services left: \(self.pendingServices), notifications unconfirmed: \(pending))")
                    self.finishDiscovery(BLEError.connectionFailed("GATT setup timed out"))
                }
            }
        }
        let (noResp, withResp) = queue.sync {
            (peripheral.maximumWriteValueLength(for: .withoutResponse), peripheral.maximumWriteValueLength(for: .withResponse))
        }
        FossilLog.info("BLE", "GATT ready — max write \(noResp) B without response, \(withResp) B with response (ATT MTU ≈ \(noResp + 3))")
    }

    private func finishDiscovery(_ error: Error?) {
        guard let c = discoveryContinuation else { return }
        discoveryContinuation = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { return finishDiscovery(BLEError.connectionFailed("service discovery: \(Self.describe(error))")) }
        let services = peripheral.services ?? []
        FossilLog.debug("BLE", "services: \(services.map(\.uuid.uuidString).joined(separator: ", "))")
        guard services.contains(where: { $0.uuid == BLECentral.fossilService }) else {
            return finishDiscovery(BLEError.missingCharacteristics(["service 3dda0001"]))
        }
        pendingServices = services.count
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error { FossilLog.warning("BLE", "characteristic discovery for \(service.uuid) failed: \(Self.describe(error))") }
        // Heart rate (2a37) is off unless asked for: subscribed, the watch notifies about once a second,
        // which wakes this app in the background and keeps both radios busy. Gadgetbridge leaves it off
        // too (QHybridSupport.initializeDevice: the 2a37 notify is commented out). See setLiveHeartRate.
        let wanted = Set(Characteristic.notifying.map { CBUUID(string: $0.uuid) })
        let hr = CBUUID(string: Characteristic.heartRate.uuid)
        for c in service.characteristics ?? [] {
            characteristics[c.uuid] = c
            let name = Characteristic(cbuuid: c.uuid)?.description ?? c.uuid.uuidString
            let writeType = c.properties.contains(.writeWithoutResponse) ? "→ writes without response"
                : c.properties.contains(.write) ? "→ writes with response" : ""
            FossilLog.debug("BLE", "\(name) props=[\(Self.describe(c.properties))] \(writeType)")
            if wanted.contains(c.uuid), c.properties.contains(.notify) || c.properties.contains(.indicate) {
                if Self.requiredNotifying.contains(c.uuid) { pendingNotify.insert(c.uuid) }
                peripheral.setNotifyValue(true, for: c)
            } else if c.uuid == hr, c.properties.contains(.notify) {
                // A bonded watch keeps its subscriptions between connections (seen on hardware: heart
                // rate kept arriving with nothing subscribed). Turning it on makes CoreBluetooth write
                // the descriptor; didUpdateNotificationStateFor then turns it off unless it's wanted.
                peripheral.setNotifyValue(true, for: c)
            }
        }
        pendingServices -= 1
        guard pendingServices == 0 else { return }
        let required: [Characteristic] = [.control, .fileOperations, .fileData, .authentication, .events]
        let missing = required.filter { characteristics[CBUUID(string: $0.uuid)] == nil }.map(\.uuid)
        if !missing.isEmpty { return finishDiscovery(BLEError.missingCharacteristics(missing)) }
        characteristicsDiscovered = true
        completeDiscoveryIfReady()
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let name = Characteristic(cbuuid: characteristic.uuid)?.description ?? characteristic.uuid.uuidString
        if let error {
            FossilLog.error("BLE", "enabling notifications on \(name) failed: \(Self.describe(error))")
            if Self.requiredNotifying.contains(characteristic.uuid) {
                return finishDiscovery(BLEError.connectionFailed("notifications on \(name): \(Self.describe(error))"))
            }
            return
        }
        FossilLog.debug("BLE", "notifications \(characteristic.isNotifying ? "on" : "off") for \(name)")
        if characteristic.uuid == CBUUID(string: Characteristic.heartRate.uuid), characteristic.isNotifying != liveHeartRate {
            peripheral.setNotifyValue(liveHeartRate, for: characteristic)
        }
        pendingNotify.remove(characteristic.uuid)
        completeDiscoveryIfReady()
    }

    private func completeDiscoveryIfReady() {
        guard characteristicsDiscovered, pendingNotify.isEmpty else { return }
        finishDiscovery(nil)
    }

    public func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        FossilLog.warning("BLE", "watch invalidated services: \(invalidatedServices.map(\.uuid.uuidString)) — reconnect if requests stall")
    }

    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        let waiters = rssiWaiters
        rssiWaiters.removeAll()
        waiters.forEach { $0.resume(returning: error == nil ? RSSI.intValue : nil) }
    }

    private var rssiWaiters: [CheckedContinuation<Int?, Never>] = []

    /// Live heart rate on or off: only while someone is looking at it (per-minute heart rate arrives
    /// with the activity sync anyway).
    public func setLiveHeartRate(_ on: Bool) async {
        queue.async {
            FossilLog.debug("BLE", "live heart rate \(on ? "wanted" : "not wanted")")
            self.liveHeartRate = on
            guard !self.closed, let c = self.characteristics[CBUUID(string: Characteristic.heartRate.uuid)],
                  c.properties.contains(.notify) else { return } // applied when discovery finds it
            self.peripheral.setNotifyValue(on, for: c)
        }
    }
    /// Wanted heart-rate subscription state (BLE queue).
    private var liveHeartRate = false

    /// Current signal strength (dBm), for diagnostics.
    public func readRSSI() async -> Int? {
        await withCheckedContinuation { c in
            queue.async {
                guard !self.closed else { return c.resume(returning: nil) }
                self.rssiWaiters.append(c)
                self.peripheral.readRSSI()
            }
        }
    }

    static func describe(_ p: CBCharacteristicProperties) -> String {
        var out: [String] = []
        if p.contains(.read) { out.append("read") }
        if p.contains(.write) { out.append("write") }
        if p.contains(.writeWithoutResponse) { out.append("writeNoResp") }
        if p.contains(.notify) { out.append("notify") }
        if p.contains(.indicate) { out.append("indicate") }
        return out.joined(separator: ",")
    }

    /// Includes the CoreBluetooth / ATT error code — far more useful than the localized text alone.
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.localizedDescription) [\(ns.domain) \(ns.code)]"
    }

    // MARK: WatchTransport

    public func write(_ w: OutgoingWrite) async throws {
        let uuid = CBUUID(string: w.characteristic.uuid)
        let characteristic: CBCharacteristic = try queue.sync {
            guard !closed else { throw FossilError.notConnected }
            guard let c = characteristics[uuid] else { throw BLEError.missingCharacteristics([w.characteristic.uuid]) }
            return c
        }
        if characteristic.properties.contains(.writeWithoutResponse) {
            try await waitUntilReadyForWriteWithoutResponse(w.characteristic)
            try queue.sync {
                guard !closed else { throw FossilError.notConnected }
                peripheral.writeValue(w.data, for: characteristic, type: .withoutResponse)
            }
        } else {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                queue.async {
                    guard !self.closed else { return c.resume(throwing: FossilError.notConnected) }
                    self.pendingWrites[uuid, default: []].append(c)
                    self.peripheral.writeValue(w.data, for: characteristic, type: .withResponse)
                }
            }
        }
    }

    private func waitUntilReadyForWriteWithoutResponse(_ ch: Characteristic) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                if self.closed { return c.resume(throwing: FossilError.notConnected) }
                if self.peripheral.canSendWriteWithoutResponse { return c.resume() }
                if self.stallStart == nil { self.stallStart = Date() }
                self.stallCount += 1
                self.readyWaiters.append(c)
            }
        }
    }

    public func read(_ characteristic: Characteristic) async throws -> Data {
        let uuid = CBUUID(string: characteristic.uuid)
        return try await withCheckedThrowingContinuation { c in
            queue.async {
                guard !self.closed else { return c.resume(throwing: FossilError.notConnected) }
                guard let ch = self.characteristics[uuid] else {
                    return c.resume(throwing: BLEError.missingCharacteristics([characteristic.uuid]))
                }
                self.pendingReads[uuid, default: []].append(c)
                self.peripheral.readValue(for: ch)
            }
        }
    }

    // MARK: CBPeripheralDelegate (BLE queue)

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let value = characteristic.value ?? Data()
        if var waiting = pendingReads[characteristic.uuid], !waiting.isEmpty {
            let c = waiting.removeFirst()
            pendingReads[characteristic.uuid] = waiting
            if let error { c.resume(throwing: error) } else { c.resume(returning: value) }
            return
        }
        if let error {
            FossilLog.warning("BLE", "notification error on \(characteristic.uuid): \(Self.describe(error))")
            return
        }
        guard let ch = Characteristic(cbuuid: characteristic.uuid) else {
            FossilLog.debug("BLE", "value from unknown characteristic \(characteristic.uuid): \(value.hex)")
            return
        }
        continuation.yield(WatchNotification(ch, value))
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard var waiting = pendingWrites[characteristic.uuid], !waiting.isEmpty else { return }
        let c = waiting.removeFirst()
        pendingWrites[characteristic.uuid] = waiting
        if let error {
            FossilLog.error("BLE", "write to \(Characteristic(cbuuid: characteristic.uuid)?.description ?? "?") failed: \(Self.describe(error))")
            c.resume(throwing: BLEError.connectionFailed("write failed: \(Self.describe(error))"))
        } else {
            c.resume()
        }
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if let start = stallStart {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if ms >= 250 { FossilLog.debug("BLE", "radio queue full for \(ms) ms (\(stallCount) waits) — flow control working") }
            stallStart = nil
            stallCount = 0
        }
        let waiters = readyWaiters
        readyWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    /// Called by BLECentral on the BLE queue when the link drops.
    func linkLost(_ error: Error?) {
        guard !closed else { return }
        closed = true
        finishDiscovery(error ?? FossilError.notConnected)
        for (_, list) in pendingReads { list.forEach { $0.resume(throwing: FossilError.notConnected) } }
        for (_, list) in pendingWrites { list.forEach { $0.resume(throwing: FossilError.notConnected) } }
        readyWaiters.forEach { $0.resume(throwing: FossilError.notConnected) }
        rssiWaiters.forEach { $0.resume(returning: nil) }
        pendingReads.removeAll(); pendingWrites.removeAll(); readyWaiters.removeAll(); rssiWaiters.removeAll()
        continuation.finish()
    }
}

extension Characteristic {
    private static let byCBUUID: [CBUUID: Characteristic] =
        Dictionary(uniqueKeysWithValues: Characteristic.allCases.map { (CBUUID(string: $0.uuid), $0) })

    init?(cbuuid: CBUUID) {
        guard let match = Self.byCBUUID[cbuuid] else { return nil }
        self = match
    }
}
