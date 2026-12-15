import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import FossilKit

public struct RenderedFrame {
    public let layout: String
    public let image: CGImage
    /// Every string drawn, in drawing order (handy for assertions).
    public let texts: [String]
    /// Every icon drawn (image_name after placeholders), in drawing order.
    public let images: [String]
    public let warnings: [String]

    public func png() -> Data {
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}

/// Draws a `layout_parser_json` layout (SDK DOCUMENTATION.md "Layout") on a 240×240 round screen.
///
/// An approximation for fast iteration: node types, placeholders (`"#name"` → layout_info), absolute
/// placement, visibility and colours (0 black … 3 white) follow the SDK docs; fonts, the exact look of
/// `wapp_template` / `option_menu`, and flow layout inside containers are our best guess.
/// The watch hands are drawn in orange on top, since apps move them to point at things.
struct LayoutRenderer {
    let project: AppProject
    static let size = 240
    static let scale = 2

    private final class Canvas {
        let ctx: CGContext
        var texts: [String] = []
        var images: [String] = []
        var warnings: [String] = []
        init(_ ctx: CGContext) { self.ctx = ctx }
    }

    func render(info: [String: Any], hands: (hour: Double, minute: Double)) -> RenderedFrame {
        let name = info["json_file"] as? String ?? ""
        let px = Self.size * Self.scale
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(px))
        ctx.scaleBy(x: CGFloat(Self.scale), y: -CGFloat(Self.scale)) // 240-unit, y-down
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let canvas = Canvas(ctx)

        ctx.setFillColor(gray(1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: 0, y: 0, width: 240, height: 240))
        ctx.clip()
        ctx.setFillColor(gray(0))
        ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 240))

        if let nodes = project.layout(named: name) {
            let resolved = nodes.map { resolve($0, info, canvas) as? [String: Any] ?? $0 }
            let screen = CGRect(x: 0, y: 0, width: 240, height: 240)
            for root in resolved where root["parent_id"] == nil { draw(root, in: screen, all: resolved, canvas) }
        } else {
            canvas.warnings.append("layout file “\(name)” not found in build/files/layout")
        }
        ctx.restoreGState()
        drawHands(hands, ctx)
        return RenderedFrame(layout: name, image: ctx.makeImage()!, texts: canvas.texts, images: canvas.images, warnings: canvas.warnings)
    }

    // MARK: Tree

    /// Replaces "#key" strings with layout_info[key].
    private func resolve(_ value: Any, _ info: [String: Any], _ canvas: Canvas) -> Any {
        if let s = value as? String, s.hasPrefix("#") {
            let key = String(s.dropFirst())
            if let v = info[key] { return v }
            canvas.warnings.append("placeholder #\(key) has no value in layout_info")
            return ""
        }
        if let d = value as? [String: Any] { return d.mapValues { resolve($0, info, canvas) } }
        if let a = value as? [Any] { return a.map { resolve($0, info, canvas) } }
        return value
    }

    private func draw(_ node: [String: Any], in parent: CGRect, all: [[String: Any]], _ canvas: Canvas) {
        guard truthy(node["visible"], default: true) else { return }
        let rect = frame(of: node, in: parent)
        let inverted = truthy(node["inversion"], default: false)
        let type = node["type"] as? String ?? "?"
        switch type {
        case "container": break
        case "solid":
            canvas.ctx.setFillColor(color(node["color"], 3, inverted))
            canvas.ctx.fill(rect)
        case "text", "text_page":
            let text = string(node["text"])
            let size = number(node["ppem"]) ?? 18
            let align = number(parentNode(node, all)?["cross_alignment"]) ?? 0
            // Hardware: a text node with no color is black (invisible on a dark face); text_page defaults to white.
            drawText(text, in: rect, size: size, color: color(node["color"], type == "text" ? 0 : 3, inverted), align: Int(align), wrap: type == "text_page", canvas)
        case "image":
            drawIcon(string(node["image_name"]), at: rect, canvas)
        case "wapp_template":
            drawTemplate(node, rect, canvas)
        case "option_menu":
            drawMenu(node, rect, canvas)
        case "content_table":
            let rows = node["contents"] as? [[String: Any]] ?? []
            for (i, row) in rows.enumerated() {
                let r = CGRect(x: rect.minX, y: rect.minY + CGFloat(i) * 30, width: rect.width, height: 28)
                drawIcon(string(row["icon"]), at: CGRect(x: r.minX + 4, y: r.minY + 2, width: 24, height: 24), canvas)
                drawText(string(row["text_low"]), in: r.offsetBy(dx: 34, dy: 4), size: 16, color: gray(3), align: 0, wrap: false, canvas)
            }
        default:
            canvas.ctx.setStrokeColor(CGColor(red: 1, green: 0.3, blue: 0.3, alpha: 1))
            canvas.ctx.setLineDash(phase: 0, lengths: [3, 3])
            canvas.ctx.stroke(rect)
            canvas.ctx.setLineDash(phase: 0, lengths: [])
            canvas.warnings.append("node type “\(type)” isn't drawn by the emulator yet")
        }
        guard let id = node["id"].flatMap(number) else { return }
        let children = all.filter { $0["parent_id"].flatMap(number) == id }
        for child in children where isAbsolute(child) { draw(child, in: rect, all: all, canvas) }
        // Relative children flow top to bottom (Gadgetbridge's apps stack text this way), placed by the
        // container's main_alignment; cross_alignment is applied when the text is drawn.
        let flow = children.filter { !isAbsolute($0) }.map { ($0, flowHeight($0)) }
        let total = flow.reduce(0) { $0 + $1.1 }
        var y = rect.minY + [0, (rect.height - total) / 2, rect.height - total][min(2, max(0, Int(number(node["main_alignment"]) ?? 0)))]
        for (child, h) in flow {
            draw(child, in: CGRect(x: rect.minX, y: y, width: rect.width, height: h), all: all, canvas)
            y += h
        }
    }

    /// A relative node's height: its dimension if it has one, else a text line of ascent + descent.
    private func flowHeight(_ node: [String: Any]) -> CGFloat {
        if let h = number((node["dimension"] as? [String: Any])?["height"]) { return CGFloat(h) }
        let ppem = number(node["ppem"]) ?? 18
        return CGFloat((number(node["ascent"]) ?? ppem) + (number(node["descent"]) ?? ppem / 4))
    }

    private func frame(of node: [String: Any], in parent: CGRect) -> CGRect {
        let dim = node["dimension"] as? [String: Any] ?? [:]
        let place = node["placement"] as? [String: Any] ?? [:]
        let w = number(dim["width"]) ?? parent.width, h = number(dim["height"]) ?? parent.height
        guard isAbsolute(node) else { return CGRect(x: parent.minX, y: parent.minY, width: w, height: h) }
        return CGRect(x: parent.minX + (number(place["left"]) ?? 0), y: parent.minY + (number(place["top"]) ?? 0), width: w, height: h)
    }

    private func isAbsolute(_ node: [String: Any]) -> Bool {
        let place = node["placement"] as? [String: Any]
        return place == nil || place?["type"] as? String != "relative"
    }

    private func parentNode(_ node: [String: Any], _ all: [[String: Any]]) -> [String: Any]? {
        guard let pid = node["parent_id"].flatMap(number) else { return nil }
        return all.first { $0["id"].flatMap(number) == pid }
    }

    // MARK: Widgets (approximate looks)

    private func drawTemplate(_ node: [String: Any], _ rect: CGRect, _ canvas: Canvas) {
        let header = string(node["header_icon"])
        if !header.isEmpty {
            let r = CGRect(x: rect.midX - 7, y: rect.minY + 10, width: 14, height: 14)
            drawIcon(header, at: r, canvas)
            if truthy(node["is_header_selected"], default: false) {
                canvas.ctx.setStrokeColor(gray(3)); canvas.ctx.setLineWidth(1.5)
                canvas.ctx.stroke(r.insetBy(dx: -5, dy: -5))
            }
        }
        let titleIcon = string(node["title_icon"])
        if !titleIcon.isEmpty { drawIcon(titleIcon, at: CGRect(x: rect.midX - 12, y: rect.minY + 44, width: 24, height: 24), canvas) }
        drawText(string(node["title_string"]), in: CGRect(x: rect.minX + 20, y: rect.minY + 80, width: rect.width - 40, height: 40),
                 size: 22, color: gray(3), align: 1, wrap: false, canvas)
    }

    private func drawMenu(_ node: [String: Any], _ rect: CGRect, _ canvas: Canvas) {
        let options = (node["options"] as? [Any] ?? []).map(string)
        let selected = Int(number(node["option_selected"]) ?? -1)
        guard !options.isEmpty else { return }
        let index = selected >= 0 && selected < options.count ? selected : 0
        let row = CGRect(x: rect.minX + 30, y: rect.midY - 15, width: rect.width - 60, height: 30)
        if selected >= 0 {
            canvas.ctx.setFillColor(gray(3))
            canvas.ctx.addPath(CGPath(roundedRect: row, cornerWidth: 15, cornerHeight: 15, transform: nil))
            canvas.ctx.fillPath()
        }
        drawText(options[index], in: row.offsetBy(dx: 0, dy: 5), size: 18, color: selected >= 0 ? gray(0) : gray(3), align: 1, wrap: false, canvas)
        if options.count > 1 {
            let more = "\(index + 1)/\(options.count)"
            drawText(more, in: CGRect(x: rect.minX, y: row.maxY + 4, width: rect.width, height: 14), size: 10, color: gray(2), align: 1, wrap: false, canvas)
        }
    }

    private func drawIcon(_ name: String, at rect: CGRect, _ canvas: Canvas) {
        guard !name.isEmpty else { return }
        canvas.images.append(name)
        guard let icon = project.icon(named: name), let cg = icon.cgImage() else {
            canvas.warnings.append("icon “\(name)” not found in build/files/icons")
            return
        }
        let r = CGRect(x: rect.minX, y: rect.minY, width: CGFloat(icon.width), height: CGFloat(icon.height))
        canvas.ctx.saveGState()
        canvas.ctx.translateBy(x: r.minX, y: r.maxY)
        canvas.ctx.scaleBy(x: 1, y: -1)
        canvas.ctx.interpolationQuality = .none
        canvas.ctx.draw(cg, in: CGRect(origin: .zero, size: r.size))
        canvas.ctx.restoreGState()
    }

    private func drawText(_ text: String, in rect: CGRect, size: Double, color: CGColor, align: Int, wrap: Bool, _ canvas: Canvas) {
        guard !text.isEmpty else { return }
        canvas.texts.append(text)
        let font = CTFontCreateWithName("Helvetica Neue" as CFString, CGFloat(size), nil)
        let attrs: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font,
                                                    .init(kCTForegroundColorAttributeName as String): color]
        let lines: [String] = wrap ? wrapLines(text, width: rect.width, font: font) : [text]
        var y = rect.minY + CTFontGetAscent(font)
        for l in lines {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: l, attributes: attrs))
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            let x = align == 1 ? rect.midX - w / 2 : align == 2 ? rect.maxX - w : rect.minX
            canvas.ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, canvas.ctx)
            y += CTFontGetAscent(font) + CTFontGetDescent(font) + 2
        }
    }

    private func wrapLines(_ text: String, width: CGFloat, font: CTFont) -> [String] {
        var lines: [String] = [], current = ""
        for word in text.split(separator: " ") {
            let candidate = current.isEmpty ? String(word) : current + " " + word
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: candidate, attributes: [.init(kCTFontAttributeName as String): font]))
            if CTLineGetTypographicBounds(line, nil, nil, nil) > width, !current.isEmpty { lines.append(current); current = String(word) } else { current = candidate }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    private func drawHands(_ hands: (hour: Double, minute: Double), _ ctx: CGContext) {
        let c = CGPoint(x: 120, y: 120)
        ctx.setStrokeColor(CGColor(red: 1, green: 0.55, blue: 0.1, alpha: 0.9))
        ctx.setLineCap(.round)
        for (angle, length, width) in [(hands.hour, 55.0, 4.0), (hands.minute, 88.0, 2.5)] {
            let rad = (angle - 90) * .pi / 180
            ctx.setLineWidth(width)
            ctx.move(to: c)
            ctx.addLine(to: CGPoint(x: c.x + cos(rad) * length, y: c.y + sin(rad) * length))
            ctx.strokePath()
        }
        ctx.setFillColor(CGColor(red: 1, green: 0.55, blue: 0.1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 116, y: 116, width: 8, height: 8))
    }

    // MARK: Values

    /// Screen colours 0…3 → black … white (snake example: colour 3 blocks on a black screen).
    private func color(_ v: Any?, _ fallback: Int, _ inverted: Bool) -> CGColor {
        let c = Int(number(v) ?? Double(fallback))
        return gray(inverted ? 3 - c : c)
    }
    /// Levels 0…3. On a real watch level 2 text was barely visible on black, so it's drawn dim here too
    /// (level 1 hasn't been seen on hardware; it's kept proportionally dimmer).
    private func gray(_ level: Int, alpha: CGFloat = 1) -> CGColor {
        let v: CGFloat = [0, 0.15, 0.3, 1][max(0, min(3, level))]
        return CGColor(red: v, green: v, blue: v, alpha: alpha)
    }
    private func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }
    private func string(_ v: Any?) -> String {
        switch v { case let s as String: s; case let n as NSNumber: n.stringValue; case nil: ""; default: "\(v!)" }
    }
    private func truthy(_ v: Any?, default d: Bool) -> Bool {
        switch v { case let b as Bool: b; case let n as NSNumber: n.boolValue; case let s as String: s == "true" || s == "1"; default: d }
    }
}
