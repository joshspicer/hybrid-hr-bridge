import Foundation
import FossilKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ImageCommands {
    /// hrtool icon / background — same output as Fossil-HR-SDK tools/image_compress.py (rle / raw).
    static func convert(_ args: Args, background: Bool) throws {
        guard args.positional.count == 2 else { throw CLIError("usage: hrtool \(background ? "background" : "icon") <in.png> <out>") }
        let cg = try loadImage(url(args.positional[0]))
        // --size 24 (square) or --size 28x20 (the RLE header carries width and height separately).
        let dims = (args.options["--size"] ?? "").split(separator: "x").compactMap { Int($0) }
        let width = background ? 240 : dims.first ?? min(cg.width, 240)
        let height = background ? 240 : dims.count > 1 ? dims[1] : width
        guard let gray = GrayImage(cgImage: cg, width: width, height: height, invert: args.flags.contains("--invert")) else {
            throw CLIError("could not render image")
        }
        let out = background ? gray.rawImage() : gray.rleImage()
        try out.write(to: url(args.positional[1]))
        print("wrote \(args.positional[1]): \(width)×\(height) \(background ? "raw 2bpp background" : "RLE icon"), \(out.count) bytes")
    }

    /// Renders an RLE icon (a file, or a named icon inside a .wapp) to PNG for a quick look.
    static func preview(_ args: Args) throws {
        guard let input = args.positional.first, let output = args.options["-o"] else {
            throw CLIError("usage: hrtool preview <icon|file.wapp> [--name !icon_lg] -o out.png")
        }
        let data = try Data(contentsOf: url(input))
        var image: GrayImage?
        if let wapp = try? WappFile(data: data) {
            let name = args.options["--name"] ?? wapp.icons.first?.name ?? ""
            image = wapp.iconImage(named: name)
        } else {
            image = GrayImage.decodeRLE(data) ?? (data.count == 14_400 ? GrayImage.decodeRaw(data) : nil)
        }
        guard let image, let cg = image.cgImage() else { throw CLIError("not an RLE icon / raw background") }
        let dest = CGImageDestinationCreateWithURL(url(output) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { throw CLIError("could not write \(output)") }
        print("wrote \(output) (\(image.width)×\(image.height))")
    }

    static func loadImage(_ u: URL) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw CLIError("cannot read image \(u.path)") }
        return img
    }
}
