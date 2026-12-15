import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Draws the face's frame images listed in art/frames.json (written by art/layouts.py) at 4× as PNGs:
//   swift art/shapes.swift <out dir>     then   hrtool icon <out>/<name>.png build/files/icons/<name> --size WxH
// A "blank" entry is a transparent image of the same size, which app.js names to hide a frame.
// One small image per frame rather than one full-screen image: ~57 600 pixels to draw on every redraw
// made the watch sluggish returning to the face (2026-12-14).
struct Frame: Decodable { let name: String; let w: Int; let h: Int; let r: Int; let blank: Bool? }

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let frames = try JSONDecoder().decode([Frame].self, from: Data(contentsOf: here.appendingPathComponent("frames.json")))
let out = URL(fileURLWithPath: CommandLine.arguments[1])

for f in frames {
    let (w, h) = (f.w * 4, f.h * 4)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if f.blank != true {
        ctx.setStrokeColor(.white)
        ctx.setLineWidth(8)
        let radius = CGFloat(f.r * 4 - 4)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 4, y: 4, width: w - 8, height: h - 8),
                           cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.strokePath()
    }
    let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent("\(f.name).png") as CFURL,
                                               UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    print("\(f.name) \(f.w)x\(f.h)")
}
