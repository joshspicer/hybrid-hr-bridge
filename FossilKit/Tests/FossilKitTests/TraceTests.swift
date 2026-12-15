import XCTest
@testable import FossilKit
import FossilSimulator

/// Thread-safe sink for trace events.
private final class TraceSink: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [TraceEvent] = []
    func add(_ e: TraceEvent) { lock.lock(); events.append(e); lock.unlock() }
    var all: [TraceEvent] { lock.lock(); defer { lock.unlock() }; return events }
    var packets: [PacketTrace] { all.compactMap { if case .packet(let p) = $0 { return p }; return nil } }
}

final class TraceTests: XCTestCase {
    private var sink = TraceSink()

    override func setUp() {
        sink = TraceSink()
        let s = sink
        FossilTrace.handler = { s.add($0) }
    }

    override func tearDown() { FossilTrace.handler = nil }

    func testEveryPacketOfARealSessionDecodes() async throws {
        let sim = SimulatedWatch()
        let watch = HybridHRWatch(transport: sim, secretKey: SimulatedWatch.demoKey)
        try await watch.connect()
        _ = try await watch.fetchActivity()
        try await watch.showNotification(sender: "A", message: "B", id: 1)
        let wapp = try Data(contentsOf: Bundle.module.url(forResource: "timerApp.golden", withExtension: "wapp", subdirectory: "Fixtures")!)
        try await watch.install(wapp)
        await watch.disconnect()

        let packets = sink.packets
        XCTAssertGreaterThan(packets.count, 50)
        // Commands, responses and auth frames must decode to a known meaning, never a raw fallback.
        let control = packets.filter { ["0002", "0003", "0005"].contains($0.characteristic) }
        let unknown = control.filter { $0.summary.contains("file op 0x") || $0.summary.contains("response type") || $0.summary.contains("auth op") || $0.summary.contains("auth reply") }
        XCTAssertTrue(unknown.isEmpty, unknown.map { "\($0.direction) \($0.characteristic) \($0.data.hex) → \($0.summary)" }.joined(separator: "\n"))
        XCTAssertTrue(packets.contains { $0.summary == "auth result: SUCCESS" })
        // Auth randoms never reach the trace: challenge/response frames keep only their header.
        let authFrames = packets.filter { $0.characteristic == "0005" && $0.summary.contains("secret bytes not logged") }
        XCTAssertEqual(authFrames.count, 3 * packets.filter { $0.summary == "auth result: SUCCESS" }.count)
        XCTAssertTrue(authFrames.allSatisfy { $0.data.count == 3 })
        XCTAssertTrue(packets.contains { $0.summary.hasPrefix("file put init 0x15FE") })
        XCTAssertTrue(packets.contains { $0.summary.hasPrefix("transfer done") && $0.summary.contains("status=SUCCESS") })
        // Packets on the request channels are attributed to the request that owned the link.
        XCTAssertTrue(control.allSatisfy { $0.requestName != nil }, "unattributed control packets")
    }

    func testRequestSpansBalanceAndCountersAddUp() async throws {
        let sim = SimulatedWatch()
        let watch = HybridHRWatch(transport: sim, secretKey: SimulatedWatch.demoKey)
        try await watch.connect()
        await watch.disconnect()

        var open = Set<Int>()
        var finished = 0
        for e in sink.all {
            switch e {
            case .requestStarted(let id, _): open.insert(id)
            case .requestFinished(let id, _, let d, let err):
                XCTAssertNotNil(open.remove(id), "finish without start: \(id)")
                XCTAssertGreaterThanOrEqual(d, 0)
                XCTAssertNil(err)
                finished += 1
            default: break
            }
        }
        XCTAssertTrue(open.isEmpty)
        let stats = try XCTUnwrap(watch.linkStats)
        XCTAssertEqual(stats.requestsOK, finished)
        XCTAssertEqual(stats.requestsFailed, 0)
        XCTAssertEqual(stats.packetsSent, sink.packets.filter { $0.direction == .tx }.count)
        XCTAssertTrue(sink.all.contains { if case .phase(let p) = $0 { return p.contains("ready") }; return false })
    }

    func testFailedRequestIsTracedWithError() async throws {
        let sim = SimulatedWatch()
        let watch = HybridHRWatch(transport: sim, secretKey: Data(repeating: 0xAA, count: 16))
        try await watch.connect() // wrong key → continues unauthenticated
        let failed = sink.all.contains {
            if case .requestFinished(_, let name, _, let err) = $0 { return name.contains("VerifyPrivateKey") && err != nil }
            return false
        }
        XCTAssertTrue(failed)
        XCTAssertEqual(watch.linkStats?.requestsFailed, 1)
    }

    func testUploadProgressIsIncrementalAndComplete() async throws {
        let sim = SimulatedWatch(maximumWriteLength: 20)
        let watch = HybridHRWatch(transport: sim, secretKey: SimulatedWatch.demoKey)
        try await watch.connect()
        let wapp = try Data(contentsOf: Bundle.module.url(forResource: "timerApp.golden", withExtension: "wapp", subdirectory: "Fixtures")!)
        let progress = TraceSinkInts()
        try await watch.install(wapp) { sent, total in progress.add(sent, total) }
        let values = progress.values
        XCTAssertGreaterThan(values.count, 10, "progress should be reported per packet")
        XCTAssertEqual(values, values.sorted(), "monotonic")
        XCTAssertEqual(values.last, progress.total)
    }

    func testDecoderExplainsKnownFrames() {
        let d = PacketDecoder()
        XCTAssertEqual(d.describe(.tx, .fileOperations, Data([0x02, 0xFF, 0x01])), "file lookup major 0x01")
        XCTAssertEqual(d.describe(.tx, .fileOperations, Data([0x0B, 0x00, 0x01])), "file delete 0x0100")
        XCTAssertEqual(d.describe(.rx, .fileOperations, Data([0x8B, 0x00, 0x01, 0x05])), "deleted 0x0100 status=VERIFICATION_FAIL")
        XCTAssertEqual(d.describe(.rx, .authentication, Data([0x03, 0x02, 0x00])), "auth result: SUCCESS")
        XCTAssertEqual(d.describe(.rx, .heartRate, Data([0x00, 72])), "heart rate 72 bpm")
        XCTAssertEqual(d.describe(.read, .firmwareRevision, Data("DN1.0.2.22r.v5".utf8)), "FW = \"DN1.0.2.22r.v5\"")
        XCTAssertEqual(d.describe(.rx, .control, Data([0xEE])), "control reply ee (1 B)")
    }
}

private final class TraceSinkInts: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Int] = []
    private(set) var total = 0
    func add(_ v: Int, _ t: Int) { lock.lock(); _values.append(v); total = t; lock.unlock() }
    var values: [Int] { lock.lock(); defer { lock.unlock() }; return _values }
}

/// A request that never gets an answer — must fail by inactivity timeout, not hang.
private final class SilentRequest: FossilRequest {
    var timeout: TimeInterval { 0.2 }
    func start(_ c: SessionContext) throws -> RequestStep<Void> { .pending([OutgoingWrite(.control, [0xEE])]) }
    func handle(_ n: WatchNotification, _ c: SessionContext) throws -> RequestStep<Void> { .wait }
}

final class TimeoutTests: XCTestCase {
    func testSilentRequestTimesOut() async throws {
        let sim = SimulatedWatch()
        let session = WatchSession(transport: TracingTransport(sim))
        await session.start()
        let started = Date()
        do {
            try await session.perform(SilentRequest())
            XCTFail("should time out")
        } catch FossilError.timeout {
            XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        }
        // The link is still usable afterwards.
        let fw = try await session.read(.firmwareRevision)
        XCTAssertFalse(fw.isEmpty)
    }
}
