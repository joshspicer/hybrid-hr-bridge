import Foundation

/// A named blob in an asset file. Source: requests/fossil_hr/file/AssetFile.java
public struct AssetFile: Equatable, Sendable {
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }

    /// Name = uppercase hex of the big-endian CRC32 of the data (AssetFile(byte[]) + GB.hexdump).
    public init(data: Data) {
        let crc = CRC32.checksum(data)
        self.init(name: String(format: "%08X", crc), data: data)
    }

    /// Source: AssetFilePutRequest.prepareFileData — `[size u16][name][00][data]`, size = name + 1 + data.
    public static func encode(_ files: [AssetFile]) -> Data {
        var w = ByteWriter()
        for f in files {
            let name = Array(f.name.utf8)
            w.u16(UInt16(name.count + 1 + f.data.count))
            w.bytes(name)
            w.u8(0)
            w.bytes(f.data)
        }
        return w.data
    }
}

/// A watch-face background / widget image. Source: requests/fossil_hr/image/AssetImage(Factory).java
public struct AssetImage: Equatable, Sendable {
    public var file: AssetFile
    public var angle: Int
    public var distance: Int
    public var zIndex: Int

    /// AssetImageFactory.createAssetImage: RLE images must sit at distance > 0 (complications),
    /// raw 240×240 images at distance 0 (full background).
    public static func background(_ image: GrayImage) -> AssetImage {
        AssetImage(file: AssetFile(data: image.rawImage()), angle: 0, distance: 0, zIndex: 0)
    }

    public static func widget(_ image: GrayImage, angle: Int, distance: Int, zIndex: Int = 1) -> AssetImage {
        AssetImage(file: AssetFile(data: image.rleImage()), angle: angle, distance: distance, zIndex: zIndex)
    }

    /// AssetImage.toJsonObject
    public var json: [String: Any] {
        ["image_name": file.name, "pos": ["angle": angle, "distance": distance, "z_index": zIndex]]
    }
}
