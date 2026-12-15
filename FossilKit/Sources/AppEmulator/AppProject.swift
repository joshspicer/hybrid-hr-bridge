import Foundation
import FossilKit

/// An SDK-style app project on disk: `app.js` next to `build/app.json` and `build/files/{layout,icons,display_name,…}`
/// (the layout `hrtool init` creates and the Fossil-HR-SDK examples use).
public struct AppProject {
    public let directory: URL
    public let buildDirectory: URL
    public let identifier: String
    public let version: String
    public let source: String
    public let displayName: String?
    /// Layout files by name, raw bytes (parsed on use so `check` can report bad JSON).
    public let layoutFiles: [String: Data]
    public let iconFiles: [String: Data]
    /// Watchface: the manifest's kind is 1 (version "1.x.y.0"), as Gadgetbridge's faces are packed.
    public var isWatchface: Bool { version.hasPrefix("1.") }

    public init(directory: URL) throws {
        let fm = FileManager.default
        self.directory = directory
        let nested = directory.appendingPathComponent("build")
        buildDirectory = fm.fileExists(atPath: nested.appendingPathComponent("app.json").path) ? nested : directory
        let manifestURL = buildDirectory.appendingPathComponent("app.json")
        guard let data = try? Data(contentsOf: manifestURL) else {
            throw EmulatorError("no build/app.json in \(directory.path) — is this an app project? (`hrtool init` creates one)")
        }
        let manifest = try JSONDecoder().decode(WappProject.Manifest.self, from: data)
        identifier = manifest.identifier
        version = manifest.version
        let sourceURL = directory.appendingPathComponent("app.js")
        guard let source = try? String(contentsOf: sourceURL, encoding: .utf8) else {
            throw EmulatorError("no app.js in \(directory.path)")
        }
        self.source = source
        let files = buildDirectory.appendingPathComponent("files")
        func read(_ sub: String) -> [String: Data] {
            let dir = files.appendingPathComponent(sub)
            let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            var out: [String: Data] = [:]
            for n in names where !n.hasPrefix(".") { out[n] = try? Data(contentsOf: dir.appendingPathComponent(n)) }
            return out
        }
        layoutFiles = read("layout")
        iconFiles = read("icons")
        displayName = read("display_name")["display_name"].map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    public func layout(named name: String) -> [[String: Any]]? {
        guard let data = layoutFiles[name] else { return nil }
        return (try? JSONSerialization.jsonObject(with: data.prefix { $0 != 0 })) as? [[String: Any]]
    }

    public func icon(named name: String) -> GrayImage? {
        iconFiles[name].flatMap { GrayImage.decodeRLE($0) }
    }
}
