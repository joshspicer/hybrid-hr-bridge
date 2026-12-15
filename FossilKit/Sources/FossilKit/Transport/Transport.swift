import Foundation

/// GATT characteristics used by the Hybrid HR.
/// Source: QHybridSupport.initializeDevice (notifies 3dda0002…3dda0007), FossilWatchAdapter.onCharacteristicChanged.
public enum Characteristic: String, CaseIterable, Sendable, CustomStringConvertible {
    /// Connection parameters, pairing checks, generic "Request" writes.
    case control = "3dda0002-957f-7d4a-34a6-74696673696d"
    /// File operation commands / responses (put, get, lookup, verify, delete, close).
    case fileOperations = "3dda0003-957f-7d4a-34a6-74696673696d"
    /// Bulk file data in both directions.
    case fileData = "3dda0004-957f-7d4a-34a6-74696673696d"
    /// Authentication handshake, on-device confirmation, find-my-watch vibration.
    case authentication = "3dda0005-957f-7d4a-34a6-74696673696d"
    /// Asynchronous events from the watch (buttons, JSON requests from apps, music & call actions).
    case events = "3dda0006-957f-7d4a-34a6-74696673696d"
    /// Subscribed by Gadgetbridge; purpose unknown.
    case unknown7 = "3dda0007-957f-7d4a-34a6-74696673696d"
    /// Standard Heart Rate Measurement (service 180D).
    case heartRate = "00002a37-0000-1000-8000-00805f9b34fb"
    /// Standard Battery Level (service 180F).
    case batteryLevel = "00002a19-0000-1000-8000-00805f9b34fb"
    /// Device Information Service: model number / firmware / serial / software revisions.
    case modelNumber = "00002a24-0000-1000-8000-00805f9b34fb"
    case serialNumber = "00002a25-0000-1000-8000-00805f9b34fb"
    case firmwareRevision = "00002a26-0000-1000-8000-00805f9b34fb"
    case softwareRevision = "00002a28-0000-1000-8000-00805f9b34fb"

    public var uuid: String { rawValue }

    public static let serviceUUID = "3dda0001-957f-7d4a-34a6-74696673696d"
    public static let heartRateServiceUUID = "0000180d-0000-1000-8000-00805f9b34fb"
    public static let batteryServiceUUID = "0000180f-0000-1000-8000-00805f9b34fb"
    public static let deviceInfoServiceUUID = "0000180a-0000-1000-8000-00805f9b34fb"

    public var description: String {
        switch self {
        case .control: return "0002"
        case .fileOperations: return "0003"
        case .fileData: return "0004"
        case .authentication: return "0005"
        case .events: return "0006"
        case .unknown7: return "0007"
        case .heartRate: return "HR"
        case .batteryLevel: return "BAT"
        case .modelNumber: return "MODEL"
        case .serialNumber: return "SERIAL"
        case .firmwareRevision: return "FW"
        case .softwareRevision: return "SW"
        }
    }

    /// Characteristics whose notifications the protocol needs.
    public static let notifying: [Characteristic] = [.control, .fileOperations, .fileData, .authentication, .events, .unknown7]
    /// Characteristics that are read once on connect.
    public static let readable: [Characteristic] = [.firmwareRevision, .modelNumber, .serialNumber, .softwareRevision, .batteryLevel]
}

/// A single GATT write a request wants to perform.
public struct OutgoingWrite: Sendable, CustomStringConvertible {
    public let characteristic: Characteristic
    public let data: Data

    public init(_ characteristic: Characteristic, _ data: Data) {
        self.characteristic = characteristic
        self.data = data
    }

    public init(_ characteristic: Characteristic, _ bytes: [UInt8]) {
        self.init(characteristic, Data(bytes))
    }

    public var description: String { "→\(characteristic) \(data.count <= 32 ? data.hex : data.prefix(32).hex + "…(\(data.count))")" }
}

/// Inbound notification from the watch.
public struct WatchNotification: Sendable {
    public let characteristic: Characteristic
    public let value: Data
    public init(_ characteristic: Characteristic, _ value: Data) {
        self.characteristic = characteristic
        self.value = value
    }
}

/// Abstraction over a BLE link (CoreBluetooth on device, `SimulatedWatch` in tests / demo mode).
///
/// Implementations must deliver notifications **in order** through `notifications`.
public protocol WatchTransport: AnyObject, Sendable {
    /// Maximum payload of a single write (ATT MTU − 3). Gadgetbridge: `calcMaxWriteChunk(mtu)`.
    var maximumWriteLength: Int { get async }
    /// Performs a write. Implementations choose the GATT write type the characteristic supports
    /// (Android's default: write-without-response when the characteristic allows it) and apply flow control.
    func write(_ write: OutgoingWrite) async throws
    /// Reads a characteristic value once.
    func read(_ characteristic: Characteristic) async throws -> Data
    /// Ordered stream of notifications. Finishes when the link drops.
    var notifications: AsyncStream<WatchNotification> { get }
    /// Subscribes to the heart-rate characteristic (2a37) while `on`. Off by default to save battery.
    func setLiveHeartRate(_ on: Bool) async
}

