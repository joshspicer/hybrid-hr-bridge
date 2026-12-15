import XCTest
import FossilKit
@testable import AppEmulator

/// The app emulator (hrtool emulate/test): firmware model, rendering, scripts, linter.
final class EmulatorTests: XCTestCase {
    private var dir: URL!

    /// A tiny app in the SDK project layout: counts middle presses, ticks a timer, persists `count`.
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("emu-\(UUID().uuidString)")
        let files = dir.appendingPathComponent("build/files")
        for sub in ["layout", "icons", "display_name", "code"] {
            try FileManager.default.createDirectory(at: files.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try #"{"identifier": "tinyApp", "version": "2.1.0.0"}"#.write(to: dir.appendingPathComponent("build/app.json"), atomically: true, encoding: .utf8)
        try "Tiny".write(to: files.appendingPathComponent("display_name/display_name"), atomically: true, encoding: .utf8)
        try #"""
        [{"id":0,"type":"container","dimension":{"width":240,"height":240},"placement":{"type":"absolute","left":0,"top":0},"visible":true},
         {"id":1,"parent_id":0,"type":"text","text":"#label","ppem":20,"color":3,"dimension":{"width":240,"height":30},"placement":{"type":"absolute","left":0,"top":100},"visible":true},
         {"id":2,"parent_id":0,"type":"solid","color":3,"dimension":{"width":10,"height":10},"placement":{"type":"absolute","left":"#x","top":50},"visible":"#show"}]
        """#.write(to: files.appendingPathComponent("layout/main"), atomically: true, encoding: .utf8)
        try #"""
        return {
            node_name: '', manifest: { timers: ['tick'] }, persist: { version: 1, data: ['count'] }, config: {},
            count: 0, ticks: 0,
            handler: function (event, response) { this.sm._(event, response) },
            draw: function (response) {
                response.draw = {}
                response.draw[this.node_name] = { layout_function: 'layout_parser_json',
                    layout_info: { json_file: 'main', label: localization_snprintf('n=%02d t=%d', this.count, this.ticks), x: 20, show: this.count > 1 } }
            },
            global: function (self, sm, event, response) {
                if (event.type === 'system_state_update' && event.de && event.le === 'visible') sm.d('main')
                if (event.type === 'top_hold') response.action = { type: 'go_home' }
            },
            states: function (state, phase) {
                if (state === 'main' && phase === 'entry') return function (self, response) {
                    response.move = { h: 90, m: 180, is_relative: false }
                    start_timer(self.node_name, 'tick', 1000)
                    self.draw(response)
                }
                if (state === 'main' && phase === 'during') return function (self, sm, event, response) {
                    if (event.type === 'middle_short_press_release') { self.count++; save_node_persist(self.node_name); req_data(self.node_name, '"type": "log", "data": ' + self.count, 1000, true) }
                    else if (is_this_timer_expired(event, self.node_name, 'tick')) { self.ticks++; start_timer(self.node_name, 'tick', 1000) }
                    else if (event.type === 'node_config_update') { self.count = self.config.start }
                    else return
                    self.draw(response)
                }
            },
            init: function () { this.sm = new state_machine(this, this.global, this.states, undefined, 'background') }
        }
        """#.write(to: dir.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func emulator(persist: URL? = nil) throws -> AppEmulator {
        try AppEmulator(project: AppProject(directory: dir), startDate: Date(timeIntervalSince1970: 1_797_400_800), persistence: persist)
    }

    func testOpenDrawsAndMovesHands() throws {
        let e = try emulator()
        e.open()
        XCTAssertEqual(e.frame?.texts, ["n=00 t=0"])
        XCTAssertEqual(e.hands.hour, 90); XCTAssertEqual(e.hands.minute, 180)
        XCTAssertTrue(e.errors.isEmpty, "\(e.errors)")
        XCTAssertEqual(e.frame?.image.width, 480)
    }

    func testButtonsTimersRequestsAndExit() throws {
        let e = try emulator()
        e.open()
        e.press(.middle); e.press(.middle)
        e.advance(ms: 3500)
        XCTAssertEqual(e.frame?.texts, ["n=02 t=3"])
        XCTAssertEqual(e.requests.count, 2)
        XCTAssertEqual(e.requests.last?.type, "log")
        e.press(.top, hold: true)
        XCTAssertFalse(e.isOpen)
    }

    func testPersistenceSurvivesRestart() throws {
        let file = dir.appendingPathComponent("persist.json")
        let first = try emulator(persist: file)
        first.open(); first.press(.middle); first.press(.middle); first.press(.middle)
        let second = try emulator(persist: file)
        second.open()
        XCTAssertEqual(second.frame?.texts, ["n=03 t=0"])
    }

    func testScriptAndConfigPush() throws {
        let e = try emulator()
        let steps = try EmulatorStep.parseScript("""
        # comment; with a semicolon
        open; press middle
        expect text "n=01"
        expect request log
        config start=7
        expect value count=7
        expect text "n=07 t=0"
        expect hands 90 180
        """).steps
        XCTAssertEqual(e.run(steps), [])
        let failing = try EmulatorStep.parseScript("expect text \"nope\"; expect no-request").steps
        XCTAssertEqual(e.run(failing).count, 1, "missing text fails; no new request passes")
    }

    func testTokenizerKeepsJSONAndQuotedText() {
        XCTAssertEqual(EmulatorStep.tokenize(#"expect text "Counter 1""#), ["expect", "text", "Counter 1"])
        XCTAssertEqual(EmulatorStep.tokenize(#"config zones=[["Home",-480]] t="a b""#), ["config", #"zones=[["Home",-480]]"#, #"t="a b""#])
    }

    func testScriptParsingEdgeCases() throws {
        // ';' inside quotes stays in one step; \" is a literal quote; bad directives and hand values are errors.
        let steps = try EmulatorStep.parseScript(#"expect text "a; b"; expect text "say \"hi\"""#).steps
        XCTAssertEqual(steps, [.expectText("a; b", present: true), .expectText(#"say "hi""#, present: true)])
        XCTAssertThrowsError(try EmulatorStep.parseScript("@strat 2026-01-01 10:00"))
        XCTAssertThrowsError(try EmulatorStep.parseScript("expect hands up down"))
        let utc = try EmulatorStep.parseScript("@start 2026-12-14 12:00Z").start
        XCTAssertEqual(utc?.timeIntervalSince1970, 1_797_249_600)
    }

    func testGoBackSnprintfAndErrorsPerRun() throws {
        try """
        return { handler: function (e, r) {
            if (e.type === 'top_short_press_release') r.action = { type: 'go_back', Se: true }
            if (e.type === 'middle_short_press_release') this.s = localization_snprintf('%03d|%5.1f|%x|%s%%', -7, 2.5, 255, 'ok')
            if (e.type === 'bottom_short_press_release') nope()
        }, init: function () {} }
        """.write(to: dir.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
        let e = try emulator()
        e.open(); e.press(.middle)
        XCTAssertEqual(e.value("s") as? String, "-07|  2.5|ff|ok%")
        XCTAssertEqual(e.run([.press(.bottom, hold: false)]).count, 1)
        XCTAssertEqual(e.run([.expectOpen(true)]), [], "an error from an earlier run isn't reported again")
        e.press(.top)
        XCTAssertFalse(e.isOpen)
    }

    func testJavaScriptErrorsAreReported() throws {
        try "return { handler: function (e, r) { undefinedThing() }, init: function () {} }"
            .write(to: dir.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
        let e = try emulator()
        e.open()
        XCTAssertEqual(e.errors.count, 1)
        XCTAssertTrue(e.errors[0].text.contains("app.js:1"), e.errors[0].text)
    }

    func testLinterFindsCommonMistakes() throws {
        try "return { handler: function () { let x = () => 1; response.draw = { json_file: 'missing' } } }"
            .write(to: dir.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
        let findings = AppLinter.check(try AppProject(directory: dir)).filter { $0.level == .error }.map(\.message)
        XCTAssertTrue(findings.contains { $0.contains("let/const") }, "\(findings)")
        XCTAssertTrue(findings.contains { $0.contains("arrow") }, "\(findings)")
        XCTAssertTrue(findings.contains { $0.contains("“missing”") }, "\(findings)")
    }

    /// Both left a real watch with no face on 2026-12-14 while the emulator drew them fine.
    func testLinterFindsHardwareOnlyFailures() throws {
        try "return { handler: function (e) { var s = String(e).replace(/[\"]/g, ''); var n = 120 / 60 / 2 } }"
            .write(to: dir.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
        try #"[{"id":0,"type":"container"},{"id":40,"type":"text","parent_id":0,"color":3}]"#
            .write(to: dir.appendingPathComponent("build/files/layout/high"), atomically: true, encoding: .utf8)
        let findings = AppLinter.check(try AppProject(directory: dir)).filter { $0.level == .error }.map(\.message)
        XCTAssertTrue(findings.contains { $0.contains("regular expression") }, "\(findings)")
        XCTAssertTrue(findings.contains { $0.contains("“high”: node id 40") }, "\(findings)")
        XCTAssertEqual(findings.filter { $0.contains("regular expression") }.count, 1, "division isn't a regex")
    }
}
