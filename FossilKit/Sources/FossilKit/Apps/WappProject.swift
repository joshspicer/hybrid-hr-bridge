import Foundation

/// Packs and unpacks Fossil-HR-SDK project directories.
///
/// Layout (identical to the SDK's `build/` directory consumed by tools/pack.py):
/// ```
/// <dir>/app.json                 {"identifier": "myApp", "version": "2.1.0.0"}
/// <dir>/files/code/<identifier>  JerryScript 2.1 snapshot (jerry-snapshot generate)
/// <dir>/files/icons/*            RLE images (e.g. !icon_sm, !icon_lg)
/// <dir>/files/layout/*           JSON layouts
/// <dir>/files/display_name/*     e.g. display_name ("My App")
/// <dir>/files/config/*           JSON configuration
/// ```
/// `version` octets: [kind (1 = watchface, 2 = app), major, minor, extra]. Files in each folder are
/// packed in sorted order, like pack.py does.
public enum WappProject {
    public struct Manifest: Codable, Sendable {
        public var identifier: String
        public var version: String
        public init(identifier: String, version: String) { self.identifier = identifier; self.version = version }
    }

    public static let sections = ["code", "icons", "layout", "display_name", "config"]

    public static func pack(directory: URL) throws -> WappFile {
        let fm = FileManager.default
        let manifestURL = directory.appendingPathComponent("app.json")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        let octets = manifest.version.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count >= 3 else { throw FossilError.invalidFile("app.json version must look like 2.1.0.0 (kind.major.minor.0)") }

        func entries(_ name: String) throws -> [WappFile.Entry] {
            let dir = directory.appendingPathComponent("files").appendingPathComponent(name)
            guard fm.fileExists(atPath: dir.path) else { return [] }
            return try fm.contentsOfDirectory(atPath: dir.path)
                .filter { !$0.hasPrefix(".") }
                .sorted()
                .map { WappFile.Entry(name: $0, data: try Data(contentsOf: dir.appendingPathComponent($0))) }
        }

        var code = try entries("code")
        guard !code.isEmpty else { throw FossilError.invalidFile("files/code is empty — compile app.js with jerry-snapshot first") }
        // pack.py takes the first sorted code file as identifier; make sure that is the manifest's identifier.
        if let idx = code.firstIndex(where: { $0.name == manifest.identifier }), idx != 0 {
            code.insert(code.remove(at: idx), at: 0)
        }
        var wapp = WappFile(versionMajor: octets[1], versionMinor: octets[2], code: code,
                            icons: try entries("icons"), layout: try entries("layout"),
                            displayName: try entries("display_name"), config: try entries("config"))
        wapp.kindByte = octets[0]
        wapp.versionExtra = octets.count > 3 ? octets[3] : 0
        return wapp
    }

    public static func unpack(_ wapp: WappFile, to directory: URL) throws {
        let fm = FileManager.default
        let files = directory.appendingPathComponent("files")
        let groups: [(String, [WappFile.Entry])] = [("code", wapp.code), ("icons", wapp.icons), ("layout", wapp.layout),
                                                    ("display_name", wapp.displayName), ("config", wapp.config)]
        for (name, list) in groups {
            let dir = files.appendingPathComponent(name)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for e in list { try e.data.write(to: dir.appendingPathComponent(e.name)) }
        }
        let manifest = Manifest(identifier: wapp.identifier,
                                version: "\(wapp.kindByte).\(wapp.versionMajor).\(wapp.versionMinor).\(wapp.versionExtra)")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(manifest).write(to: directory.appendingPathComponent("app.json"))
    }
}
