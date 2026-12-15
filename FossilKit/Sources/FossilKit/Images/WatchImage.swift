import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// 8-bit luminance + alpha image, the platform-neutral input for every watch image format.
public struct GrayImage: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// Row-major, top-left origin.
    public var luminance: [UInt8]
    public var alpha: [UInt8]

    public init(width: Int, height: Int, luminance: [UInt8], alpha: [UInt8]? = nil) {
        precondition(luminance.count == width * height)
        self.width = width
        self.height = height
        self.luminance = luminance
        self.alpha = alpha ?? [UInt8](repeating: 0xFF, count: width * height)
    }

    public init(width: Int, height: Int, fill: UInt8 = 0, alpha: UInt8 = 0xFF) {
        self.init(width: width, height: height, luminance: .init(repeating: fill, count: width * height),
                  alpha: .init(repeating: alpha, count: width * height))
    }

    /// Per-pixel 2-bit grey (bits 0-1) and inverted 2-bit alpha (bits 2-3).
    /// Source: ImageConverter.get2BitsRLEImageBytes / Fossil-HR-SDK image_compress.py
    func notificationPixels() -> [UInt8] {
        (0..<(width * height)).map { i in
            (luminance[i] >> 6) | (~(alpha[i] >> 4) & 0b1100)
        }
    }

    /// Self-describing RLE image `[width][height][count, pixel]…[FF FF]` used for app icons, widgets
    /// and other assets. (GB's encodeToRLEImage writes height first; images are square in practice.)
    public func rleImage() -> Data {
        var d = Data([UInt8(width), UInt8(height)])
        d.append(RLE.encode(notificationPixels()))
        d.append(contentsOf: [0xFF, 0xFF])
        return d
    }

    /// 2 bits per pixel, 4 pixels per byte, stored bottom-right → top-left (rotated 180°).
    /// Used for 240×240 watchface backgrounds (14 400 bytes). Source: ImageConverter.encodeToRawImage
    public func rawImage() -> Data {
        var out = [UInt8](repeating: 0, count: (width * height + 3) / 4)
        var i = 0
        for y in stride(from: height - 1, through: 0, by: -1) {
            for x in stride(from: width - 1, through: 0, by: -1) {
                let grey = luminance[y * width + x] & 0xC0
                out[i / 4] |= grey >> UInt8((i % 4) * 2)
                i += 1
            }
        }
        return Data(out)
    }

    /// Decodes a self-describing RLE image (for previews). Source: ImageConverter.decodeFromRLEImage
    public static func decodeRLE(_ data: Data) -> GrayImage? {
        guard data.count >= 2 else { return nil }
        let w = Int(data.byte(0)), h = Int(data.byte(1))
        guard w > 0, h > 0 else { return nil }
        var img = GrayImage(width: w, height: h, fill: 0, alpha: 0)
        var p = 0
        var i = 2
        while i + 1 < data.count, p < w * h {
            let count = Int(data.byte(i)), px = data.byte(i + 1)
            if count == 0xFF && px == 0xFF { break }
            for _ in 0..<count where p < w * h {
                img.luminance[p] = [0, 85, 170, 255][Int(px & 0b11)]
                img.alpha[p] = 0xFF - [0, 85, 170, 255][Int((px >> 2) & 0b11)]
                p += 1
            }
            i += 2
        }
        return img
    }

    /// Decodes a raw 2bpp image. Source: ImageConverter.decodeFromRAWImage
    public static func decodeRaw(_ data: Data, width: Int = 240, height: Int = 240) -> GrayImage? {
        guard data.count * 4 == width * height else { return nil }
        var img = GrayImage(width: width, height: height)
        var p = width * height - 1
        for byte in data {
            for shift in stride(from: 6, through: 0, by: -2) {
                img.luminance[p] = [0, 85, 170, 255][Int((byte >> UInt8(shift)) & 0b11)]
                p -= 1
            }
        }
        return img
    }
}

/// Run-length encoding: `[count ≤ 255][value]` pairs. Source: encoder/RLEEncoder.java
public enum RLE {
    public static func encode(_ data: [UInt8]) -> Data {
        guard var last = data.first else { return Data() }
        var out = Data(capacity: data.count)
        var count = 1
        for b in data.dropFirst() {
            if b == last && count < 255 {
                count += 1
            } else {
                out.append(UInt8(count)); out.append(last)
                last = b
                count = 1
            }
        }
        out.append(UInt8(count)); out.append(last)
        return out
    }
}

#if canImport(CoreGraphics)
public extension GrayImage {
    /// Renders a CGImage into a grey + alpha buffer of the given size (aspect-fit, centred).
    init?(cgImage: CGImage, width: Int, height: Int, invert: Bool = false) {
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ok: Bool = rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            let scale = min(Double(width) / Double(cgImage.width), Double(height) / Double(cgImage.height))
            let w = Double(cgImage.width) * scale, h = Double(cgImage.height) * scale
            ctx.draw(cgImage, in: CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var lum = [UInt8](repeating: 0, count: width * height)
        var alpha = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let a = rgba[i * 4 + 3]
            alpha[i] = a
            guard a > 0 else { continue }
            // un-premultiply
            let r = Int(rgba[i * 4]) * 255 / Int(a), g = Int(rgba[i * 4 + 1]) * 255 / Int(a), b = Int(rgba[i * 4 + 2]) * 255 / Int(a)
            let v = UInt8(clamping: (r + g + b) / 3)
            lum[i] = invert ? 255 - v : v
        }
        self.init(width: width, height: height, luminance: lum, alpha: alpha)
    }

    /// Produces a CGImage for previews (white-on-transparent where alpha is low).
    func cgImage() -> CGImage? {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let a = alpha[i]
            let v = UInt8(Int(luminance[i]) * Int(a) / 255)
            rgba[i * 4] = v; rgba[i * 4 + 1] = v; rgba[i * 4 + 2] = v; rgba[i * 4 + 3] = a
        }
        let data = Data(rgba) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
#endif
