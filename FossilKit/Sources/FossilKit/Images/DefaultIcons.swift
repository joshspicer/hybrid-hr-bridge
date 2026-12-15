import Foundation

/// The four notification icons Gadgetbridge uploads in setNotificationConfigurations().
/// GB renders Material drawables; we draw equivalent 24×24 glyphs procedurally so FossilKit has no asset
/// dependency (and works on macOS / in tests). White on transparent, like the GB drawables.
public enum DefaultIcons {
    public static let incomingCallName = "icIncomingCall.icon"
    public static let missedCallName = "icMissedCall.icon"
    public static let messageName = "icMessage.icon"
    public static let genericName = "general_white.bin"

    public static var all: [NotificationIcon] {
        [
            NotificationIcon(fileName: incomingCallName, image: phone()),
            NotificationIcon(fileName: missedCallName, image: phone(missed: true)),
            NotificationIcon(fileName: messageName, image: message()),
            NotificationIcon(fileName: genericName, image: alertCircle()),
        ]
    }

    /// Simple vector canvas: pixels are "on" where a shape function returns true (4× supersampled).
    public static func render(_ size: Int = 24, _ inside: (Double, Double) -> Bool) -> GrayImage {
        var img = GrayImage(width: size, height: size, fill: 0, alpha: 0)
        for y in 0..<size {
            for x in 0..<size {
                var hits = 0
                for sy in 0..<2 { for sx in 0..<2 where inside(Double(x) + 0.25 + 0.5 * Double(sx), Double(y) + 0.25 + 0.5 * Double(sy)) { hits += 1 } }
                if hits >= 2 {
                    img.luminance[y * size + x] = 0xFF
                    img.alpha[y * size + x] = 0xFF
                }
            }
        }
        return img
    }

    static func ring(_ x: Double, _ y: Double, cx: Double, cy: Double, r: Double, w: Double) -> Bool {
        let d = ((x - cx) * (x - cx) + (y - cy) * (y - cy)).squareRoot()
        return abs(d - r) <= w / 2
    }

    static func segment(_ x: Double, _ y: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, w: Double) -> Bool {
        let dx = bx - ax, dy = by - ay
        let t = max(0, min(1, ((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy)))
        let px = ax + t * dx - x, py = ay + t * dy - y
        return (px * px + py * py).squareRoot() <= w / 2
    }

    /// Handset: two ear/mouth pads joined by a curved handle.
    static func phone(missed: Bool = false) -> GrayImage {
        render { x, y in
            let handle = ring(x, y, cx: 15, cy: 9, r: 10, w: 3.2) && x < 14 && y > 6
            let top = segment(x, y, 4, 5, 8, 2, w: 4)
            let bottom = segment(x, y, 16, 20, 20, 17, w: 4)
            let cross = missed && (segment(x, y, 14, 3, 21, 10, w: 2) || segment(x, y, 21, 3, 14, 10, w: 2))
            return handle || top || bottom || cross
        }
    }

    /// Speech bubble outline with a tail.
    static func message() -> GrayImage {
        render { x, y in
            let outline = (x >= 2 && x <= 22 && y >= 3 && y <= 17) && !(x > 4 && x < 20 && y > 5 && y < 15)
            let tail = segment(x, y, 6, 16, 4, 22, w: 2.4) || segment(x, y, 4, 22, 11, 16, w: 2.4)
            let lines = segment(x, y, 7, 8.5, 17, 8.5, w: 1.6) || segment(x, y, 7, 12, 14, 12, w: 1.6)
            return outline || tail || lines
        }
    }

    /// Circle with an exclamation mark (Material "alert-circle-outline").
    static func alertCircle() -> GrayImage {
        render { x, y in
            ring(x, y, cx: 12, cy: 12, r: 9.5, w: 2.4)
                || segment(x, y, 12, 6.5, 12, 13.5, w: 2.4)
                || ring(x, y, cx: 12, cy: 17, r: 0.6, w: 2.4)
        }
    }
}
