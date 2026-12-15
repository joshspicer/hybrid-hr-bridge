import Foundation

/// One minute of activity. Source: Gadgetbridge `parser/ActivityEntry.java`.
public struct ActivitySample: Codable, Hashable, Sendable {
    public enum WearingState: UInt8, Codable, Sendable { case wearing = 0, notWearing = 1, unknown = 2 }

    public var timestamp: Int  // unix seconds
    public var stepCount: Int = 0
    public var heartRate: Int = 0
    public var heartRateQuality: Int = 0
    public var calories: Int = 0
    public var isActive = false
    public var variability: Int = 0
    public var maxVariability: Int = 0
    public var wearingState: WearingState = .wearing

    public var date: Date { Date(timeIntervalSince1970: TimeInterval(timestamp)) }
    /// Gadgetbridge treats 0 and 255 as "no reading".
    public var hasHeartRate: Bool { heartRate > 0 && heartRate < 255 }
}

public struct SpO2Sample: Codable, Hashable, Sendable {
    public var timestamp: Int
    public var spo2: Int
}

public struct WorkoutSummary: Codable, Hashable, Sendable {
    /// Source: ActivityFileParser 0xE0 attribute 9 switch.
    public enum Kind: UInt8, Codable, Sendable {
        case activity = 0, running = 1, cycling = 2, treadmill = 3, crossTrainer = 4, weightlifting = 5
        case training = 6, walking = 8, rowingMachine = 9, hiking = 0x0C, spinning = 0x0D
    }
    public var kind: Kind
    public var start: Date
    public var end: Date
    public var raw: Data
}

public struct ActivityFile: Sendable {
    public var samples: [ActivitySample] = []
    public var spo2: [SpO2Sample] = []
    public var workouts: [WorkoutSummary] = []
    public var fileId: UInt16 = 0
    /// True if parsing hit the end of the data unexpectedly (Gadgetbridge silently drops the rest too).
    public var truncated = false
}

/// Port of Gadgetbridge `parser/ActivityFileParser.java` (file version 22).
/// Kept deliberately close to the Java control flow, including its quirks, so diffs stay easy to audit.
public final class ActivityParser {
    private var heartRateQuality = 0
    private var wearingState: ActivitySample.WearingState = .wearing
    private var currentTimestamp = 0
    private var currentSample: ActivitySample?
    private var result = ActivityFile()
    private var buf = Cursor(Data())

    public init() {}

    public static func parse(_ file: Data) throws -> ActivityFile {
        try ActivityParser().parseFile(file)
    }

    public func parseFile(_ file: Data) throws -> ActivityFile {
        let file = Data(file)
        guard file.count >= 56 else { throw FossilError.invalidFile("activity file too short (\(file.count) bytes)") }
        let version = file.u16LE(at: 2)
        guard version == 22 else { throw FossilError.invalidFile("activity file version \(version), 22 required") }
        currentTimestamp = Int(Int32(bitPattern: file.u32LE(at: 8)))
        result.fileId = file.u16LE(at: 16)
        buf = Cursor(file)
        do {
            if Self.isNoHrVariant(file) { try parseNoHrVariant(file) } else { try parseHrVariant() }
        } catch FossilError.truncated {
            // Java would throw BufferUnderflowException here; keep everything parsed so far.
            FossilLog.warning("Activity", "Activity file ended mid-record; keeping \(result.samples.count) samples")
            result.truncated = true
        }
        return result
    }

    /// Byte 52 is a marker byte in the HR variant and never one in the no-HR (step only) variant.
    static func isNoHrVariant(_ file: Data) -> Bool {
        ![0xCE, 0xC2, 0xE2, 0xE0, 0xDD, 0xD6, 0xCB, 0xCC, 0xCF].contains(file.byte(52))
    }

    private func parseNoHrVariant(_ file: Data) throws {
        currentTimestamp = Int(Int32(bitPattern: file.u32LE(at: 34)))
        var pos = 44
        while pos <= file.count - 4 {
            let varLo = Int(file.byte(pos)), varHi = Int(file.byte(pos + 1))
            let hrByte = file.byte(pos + 2), flags = Int(file.byte(pos + 3))
            if hrByte != 0xFF { break }
            var entry = ActivitySample(timestamp: currentTimestamp)
            parseVariability(varLo, varHi, &entry)
            entry.isActive = flags & 0x40 == 0x40
            entry.calories = flags & 0x3F
            result.samples.append(entry)
            currentTimestamp += 60
            pos += 4
        }
    }

    private func parseHrVariant() throws {
        buf.position = 52
        finishCurrentPacket()
        while buf.position < buf.capacity - 4 {
            let next = try buf.get()
            switch next {
            case 0xCE:
                parseWearByte(try buf.get())
                let f1 = try buf.get(), f2 = try buf.get()
                if f1 == 0xE2, f2 == 0x04 {
                    currentTimestamp = Int(Int32(bitPattern: try buf.u32()))
                    try buf.skip(2) // duration
                    try buf.skip(2) // minutes offset
                } else if f1 == 0xD3 { // workout related
                    let infoB = try buf.bytes(2)
                    let v1 = try buf.get()
                    let v2 = try buf.peek(0)
                    if v1 == 0xDF {
                        try buf.skip(1)
                        if infoB[0] == 0x08 { try buf.skip(11) }
                        else if !Self.elemValidFlags(try buf.peek(4)) { try buf.skip(3) }
                    } else if v1 == 0xE2, v2 == 0x04 {
                        try buf.skip(13)
                        if !Self.elemValidFlags(try buf.peek(0)) { try buf.skip(3) }
                    } else if !Self.elemValidFlags(try buf.peek(4)) {
                        try buf.skip(1)
                    }
                } else if f1 == 0xCF || f1 == 0xDF {
                    continue
                } else if f1 == 0xD6 {
                    result.spo2.append(SpO2Sample(timestamp: currentTimestamp, spo2: Int(try buf.get())))
                    try buf.skip(3)
                } else if f1 == 0xFE, f2 == 0xFE {
                    if try buf.peek(0) == 0xFE { try buf.skip(1) }
                } else if Self.elemValidFlags(try buf.peek(2)) {
                    try readSampleTail(lower: Int(f1), higher: Int(f2))
                    continue
                }
                if buf.position > buf.capacity - 4 { continue }
                let lo = Int(try buf.get()), hi = Int(try buf.get())
                try readSampleTail(lower: lo, higher: hi)
            case 0xC2:
                try buf.skip(3)
            case 0xE2:
                try buf.skip(9)
                if !Self.elemValidFlags(try buf.peek(0)) { try buf.skip(6) }
            case 0xE0:
                try parseWorkout()
            case 0xDD:
                try buf.skip(20)
            case 0xD6:
                try buf.skip(1)
                result.spo2.append(SpO2Sample(timestamp: currentTimestamp, spo2: Int(try buf.get())))
            case 0xCB, 0xCC, 0xCF:
                try buf.skip(1)
            default:
                break
            }
        }
    }

    /// Variability bytes already consumed; reads heart rate + calories and closes the sample.
    private func readSampleTail(lower: Int, higher: Int) throws {
        var sample = currentSample ?? ActivitySample(timestamp: currentTimestamp)
        parseVariability(lower, higher, &sample)
        sample.heartRate = Int(try buf.get())
        let calories = Int(try buf.get())
        sample.isActive = calories & 0x40 == 0x40
        sample.calories = calories & 0x3F
        currentSample = sample
        finishCurrentPacket()
    }

    private func parseWorkout() throws {
        var raw = Data()
        var kind = WorkoutSummary.Kind.activity
        var duration = 0
        for _ in 0..<14 {
            let attributeId = try buf.get()
            let size = try buf.get()
            let info = try buf.bytes(Int(size))
            raw.append(attributeId); raw.append(size); raw.append(info)
            if attributeId == 2, info.count >= 4 { duration = Int(Int32(bitPattern: info.u32LE(at: 0))) }
            if attributeId == 9, let first = info.first, let k = WorkoutSummary.Kind(rawValue: first) { kind = k }
        }
        result.workouts.append(WorkoutSummary(
            kind: kind,
            start: Date(timeIntervalSince1970: TimeInterval(currentTimestamp - duration)),
            end: Date(timeIntervalSince1970: TimeInterval(currentTimestamp)),
            raw: raw))
    }

    static func elemValidFlags(_ value: UInt8) -> Bool {
        [0xCE, 0xDD, 0xCB, 0xCC, 0xCF, 0xD6, 0xE2].contains(value)
    }

    private func parseVariability(_ lower: Int, _ higher: Int, _ s: inout ActivitySample) {
        if lower & 0b1 == 0b1 {
            s.maxVariability = (higher & 0b11) * 25 + 1
            s.stepCount = lower & 0b1110
            if lower & 0b1000_0000 == 0b1000_0000 {
                let factor = (lower >> 4) & 0b111
                s.variability = 512 + factor * 64 + ((higher >> 2) & 0b111111)
            } else {
                s.variability = ((lower & 0b0111_0000) << 2) | ((higher >> 2) & 0b111111)
            }
        } else {
            s.stepCount = lower & 0b1111_1110
            s.variability = higher * higher * 64
            s.maxVariability = 10000
        }
    }

    private func parseWearByte(_ arg: UInt8) {
        switch (arg & 0b0001_1000) >> 3 {
        case 0: wearingState = .notWearing
        case 1: wearingState = .wearing
        default: wearingState = .unknown
        }
        heartRateQuality = Int((arg & 0b1110_0000) >> 5)
    }

    private func finishCurrentPacket() {
        if var sample = currentSample {
            sample.timestamp = currentTimestamp
            sample.heartRateQuality = heartRateQuality
            sample.wearingState = wearingState
            currentTimestamp += 60
            result.samples.append(sample)
        }
        currentSample = ActivitySample(timestamp: currentTimestamp)
    }
}

/// Minimal java.nio.ByteBuffer stand-in (relative get + absolute peek), throwing on underflow.
private struct Cursor {
    let data: Data
    var position = 0
    var capacity: Int { data.count }

    init(_ data: Data) { self.data = Data(data) }

    mutating func get() throws -> UInt8 {
        guard position < data.count else { throw FossilError.truncated("activity @\(position)") }
        defer { position += 1 }
        return data[position]
    }
    func peek(_ offset: Int) throws -> UInt8 {
        let i = position + offset
        guard i >= 0, i < data.count else { throw FossilError.truncated("activity peek @\(i)") }
        return data[i]
    }
    mutating func u32() throws -> UInt32 {
        let b = try bytes(4)
        return b.u32LE(at: 0)
    }
    mutating func bytes(_ n: Int) throws -> Data {
        guard position + n <= data.count else { throw FossilError.truncated("activity @\(position)+\(n)") }
        defer { position += n }
        return data.subdata(in: position..<(position + n))
    }
    mutating func skip(_ n: Int) throws { _ = try bytes(n) }
}
