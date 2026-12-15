import Testing
import Foundation
import FossilKit
@testable import hybridHRBridge

@MainActor struct DevServerParsingTests {
    @Test func waitsForCompleteBody() {
        let head = "POST /install?x=1 HTTP/1.1\r\nAuthorization: Bearer abc\r\nContent-Length: 4\r\n\r\n"
        #expect(HTTPRequest(parsing: Data((head + "ab").utf8)) == nil)
        let req = HTTPRequest(parsing: Data((head + "abcd").utf8))
        #expect(req?.method == "POST")
        #expect(req?.path == "/install")
        #expect(req?.query["x"] == "1")
        #expect(req?.bearer == "abc")
        #expect(req?.body == Data("abcd".utf8))
    }

    @Test func waitsForHeaders() {
        #expect(HTTPRequest(parsing: Data("GET /status HTTP/1.1\r\nHost: x".utf8)) == nil)
    }

    @Test func responseHasLength() {
        let text = String(decoding: HTTPResponse.text(401, "no").encoded(), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 401 Unauthorized\r\n"))
        #expect(text.contains("Content-Length: 2\r\n"))
        #expect(text.hasSuffix("\r\n\r\nno"))
    }
}

@MainActor struct KeyParsingTests {
    @Test func acceptsGadgetbridgeFormats() {
        let expected = Data((0..<16).map { UInt8($0) })
        #expect(KeyStore.parse("0x000102030405060708090a0b0c0d0e0f") == expected)
        #expect(KeyStore.parse("00 01 02 03 04 05 06 07 08 09 0A 0B 0C 0D 0E 0F") == expected)
        #expect(KeyStore.parse("`000102030405060708090a0b0c0d0e0f`\n") == expected)
    }

    @Test func acceptsFossilServerSecretKey() {
        // base64 of bytes 0…31, as in the server's {"secretKey": "…"}; the watch key is the first 16.
        let expected = Data((0..<16).map { UInt8($0) })
        #expect(KeyStore.parse("\"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=\"") == expected)
        #expect(KeyStore.parse("AAECAwQFBgcICQoLDA0ODw==") == nil) // 16 bytes of base64: not the server format
    }

    @Test func rejectsWrongLength() {
        #expect(KeyStore.parse("0x0001") == nil)
        #expect(KeyStore.parse("not hex at all, definitely not!!") == nil)
    }
}

@MainActor struct WeatherMappingTests {
    @Test func wmoCodes() {
        #expect(WeatherService.condition(wmo: 0, night: false) == .clearDay)
        #expect(WeatherService.condition(wmo: 0, night: true) == .clearNight)
        #expect(WeatherService.condition(wmo: 63, night: false) == .rain)
        #expect(WeatherService.condition(wmo: 73, night: false) == .snow)
        #expect(WeatherService.condition(wmo: 95, night: false) == .thunderstorm)
    }
}

@MainActor struct SettingsTests {
    @Test func roundTrips() throws {
        var s = AppSettings()
        s.alarms = [.init(hour: 6, minute: 30, repeatWeekdays: [2, 3])]
        s.knownWatch = .demo
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }
}

@MainActor
struct ShortcutButtonTests {
    @Test func slotNamesRoundTrip() {
        for p in ShortcutButtons.positions { #expect(ShortcutButtons.slot(of: ShortcutButtons.appName(p.slot)) == p.slot) }
        #expect(ShortcutButtons.slot(of: "glanceApp") == nil)
        #expect(ShortcutButtons.slot(of: "shortcutApp") == nil)
    }

    @Test func runURLEncodesTheNameAndCallsBack() throws {
        let url = try #require(ShortcutButtons.runURL("Lights & Fan", slot: 3))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.absoluteString.hasPrefix("shortcuts://x-callback-url/run-shortcut?"))
        #expect(items.first { $0.name == "name" }?.value == "Lights & Fan")
        #expect(items.first { $0.name == "x-success" }?.value == "hybridhrbridge://shortcut-result?slot=3&result=done")
    }

    @Test func bundledWatchAppIsValid() throws {
        let data = try #require(ShortcutButtons.bundled)
        let copy = try WappFile(data: WappFile(data: data).renamed(to: "shortcut5App", title: "Garage").encoded())
        #expect(copy.identifier == "shortcut5App")
        #expect(copy.displayTitle == "Garage")
    }
}
