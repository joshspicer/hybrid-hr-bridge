import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// White shapes on transparent, drawn at 80×80 (downscaled to 20×20 by `hrtool icon --size 20`).
let size = 80
func icon(_ name: String, _ draw: (CGContext) -> Void) {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1) // y down
    ctx.setFillColor(.white); ctx.setStrokeColor(.white)
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    draw(ctx)
    let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("\(name).png")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}

// Alarm clock: ring + two bells + hands + feet.
icon("icAlarm") { c in
    c.setLineWidth(9)
    c.strokeEllipse(in: CGRect(x: 14, y: 18, width: 52, height: 52))
    c.move(to: CGPoint(x: 40, y: 30)); c.addLine(to: CGPoint(x: 40, y: 45)); c.addLine(to: CGPoint(x: 51, y: 52)); c.strokePath()
    c.addArc(center: CGPoint(x: 15, y: 15), radius: 11, startAngle: .pi * 0.25, endAngle: .pi * 1.25, clockwise: true); c.fillPath()
    c.addArc(center: CGPoint(x: 65, y: 15), radius: 11, startAngle: .pi * 1.75, endAngle: .pi * 0.75, clockwise: false); c.fillPath()
    c.setLineWidth(7)
    c.move(to: CGPoint(x: 22, y: 66)); c.addLine(to: CGPoint(x: 14, y: 76)); c.strokePath()
    c.move(to: CGPoint(x: 58, y: 66)); c.addLine(to: CGPoint(x: 66, y: 76)); c.strokePath()
}
// Moon (Focus): a disc with an offset disc cut out.
icon("icFocus") { c in
    c.addEllipse(in: CGRect(x: 8, y: 8, width: 64, height: 64)); c.fillPath()
    c.setBlendMode(.clear)
    c.addEllipse(in: CGRect(x: 26, y: 0, width: 56, height: 56)); c.fillPath()
}
// Umbrella (rain likely today).
icon("icRain") { c in
    c.move(to: CGPoint(x: 4, y: 40))
    c.addArc(center: CGPoint(x: 40, y: 40), radius: 36, startAngle: .pi, endAngle: 0, clockwise: false)
    c.closePath(); c.fillPath()
    c.setLineWidth(8)
    c.move(to: CGPoint(x: 40, y: 40)); c.addLine(to: CGPoint(x: 40, y: 66))
    c.addArc(center: CGPoint(x: 31, y: 66), radius: 9, startAngle: 0, endAngle: .pi, clockwise: false); c.strokePath()
}
// Phone with a low battery bar.
icon("icPhoneLow") { c in
    c.setLineWidth(7)
    c.addPath(CGPath(roundedRect: CGRect(x: 20, y: 6, width: 40, height: 68), cornerWidth: 8, cornerHeight: 8, transform: nil)); c.strokePath()
    c.fill(CGRect(x: 30, y: 56, width: 20, height: 9))
}
// Phone not connected: a phone with a slash.
icon("icNoPhone") { c in
    c.setLineWidth(7)
    c.addPath(CGPath(roundedRect: CGRect(x: 20, y: 6, width: 40, height: 68), cornerWidth: 8, cornerHeight: 8, transform: nil)); c.strokePath()
    c.setLineWidth(9)
    c.move(to: CGPoint(x: 6, y: 74)); c.addLine(to: CGPoint(x: 74, y: 6)); c.strokePath()
}
