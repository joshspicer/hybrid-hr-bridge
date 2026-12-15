import Testing
import Foundation
import FossilKit
@testable import hybridHRBridge

@MainActor struct LoggingTests {
    private func record(_ level: LogRecord.Level, _ kind: LogRecord.Kind, cat: String = "BLE", msg: String = "hello") -> LogRecord {
        LogRecord(seq: 1, t: Date(timeIntervalSince1970: 1_797_000_000.123), level: level, kind: kind, cat: cat, msg: msg,
                  dir: kind == .packet ? "tx" : nil, ch: kind == .packet ? "0003" : nil, hex: kind == .packet ? "02ff15" : nil)
    }

    @Test func jsonlRoundTripKeepsMilliseconds() throws {
        let r = record(.info, .packet)
        let data = FlightRecorder.shared.encode(r)
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601WithFractionalSeconds
        let back = try d.decode(LogRecord.self, from: data)
        #expect(back == r)
        #expect(String(decoding: data, as: UTF8.self).contains(".123Z"))
    }

    @Test func filterDefaultsHidePacketsAndTrace() {
        let f = LogFilter(query: [:])
        #expect(!f.matches(record(.trace, .packet)))
        #expect(!f.matches(record(.trace, .log)))
        #expect(f.matches(record(.debug, .log)))
    }

    @Test func filterOptions() {
        let f = LogFilter(query: ["level": "warning", "packets": "1", "cat": "App,BLE", "grep": "HELLO"])
        #expect(f.matches(record(.trace, .packet)))                   // packets bypass the level
        #expect(!f.matches(record(.info, .log)))
        #expect(f.matches(record(.error, .log)))
        #expect(!f.matches(record(.error, .log, cat: "Request")))
        #expect(!f.matches(record(.error, .log, msg: "bye")))
        #expect(LogFilter(query: ["level": "error"]).matches(record(.info, .marker)))  // markers always show
    }

    @Test func traceEventsBecomeRecords() async throws {
        let recorder = FlightRecorder.shared
        let tag = UUID().uuidString
        recorder.record(.requestFinished(id: 7, name: "FileGet \(tag)", duration: 0.25, error: "timed out"))
        recorder.flush()
        let r = try #require(recorder.recent(limit: 50).last { $0.req == "FileGet \(tag)" })
        #expect(r.level == .warning)
        #expect(r.kind == .request)
        #expect(r.reqId == 7)
        #expect(r.err == "timed out")
        #expect(r.dur == 0.25)
    }

    @Test func hexDumpLayout() {
        #expect(LogDetailView.hexDump("000102030405060708") == "0000  00 01 02 03 04 05 06 07\n0008  08")
    }
}
