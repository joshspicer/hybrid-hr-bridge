import Foundation

/// Single-key input and inline images for `hrtool emulate`.
enum Terminal {
    /// Runs `body` with line buffering, echo and signals off (Ctrl-C arrives as a key, so the terminal is
    /// always restored); output processing stays on, so "\n" still works.
    static func raw(_ body: () -> Void) {
        var original = termios()
        tcgetattr(STDIN_FILENO, &original)
        var raw = original
        raw.c_lflag &= ~tcflag_t(ICANON | ECHO | ISIG)
        tcsetattr(STDIN_FILENO, TCSANOW, &raw)
        defer { tcsetattr(STDIN_FILENO, TCSANOW, &original) }
        body()
    }

    static func readKey() -> Character? {
        var byte: UInt8 = 0
        guard read(STDIN_FILENO, &byte, 1) == 1 else { return nil }
        return Character(UnicodeScalar(byte))
    }

    enum ImageProtocol { case iterm, kitty, none }

    /// iTerm2's inline images (also WezTerm, VS Code) or the kitty graphics protocol (kitty, Ghostty).
    static var imageProtocol: ImageProtocol {
        let env = ProcessInfo.processInfo.environment
        guard isatty(STDOUT_FILENO) == 1, env["HR_NO_IMAGES"] == nil else { return .none }
        switch env["TERM_PROGRAM"] {
        case "iTerm.app", "WezTerm", "vscode": return .iterm
        case "ghostty": return .kitty
        default: return env["TERM"] == "xterm-kitty" ? .kitty : .none
        }
    }

    static func showImage(_ png: Data, fallbackPath: String) {
        let b64 = png.base64EncodedString()
        switch imageProtocol {
        case .iterm:
            print("\u{1B}]1337;File=inline=1;width=24;preserveAspectRatio=1:\(b64)\u{07}")
        case .kitty:
            var chunks = stride(from: 0, to: b64.count, by: 4096).map { i -> String in
                let start = b64.index(b64.startIndex, offsetBy: i)
                return String(b64[start..<(b64.index(start, offsetBy: 4096, limitedBy: b64.endIndex) ?? b64.endIndex)])
            }
            let first = chunks.removeFirst()
            var out = "\u{1B}_Gf=100,a=T,c=24,m=\(chunks.isEmpty ? 0 : 1);\(first)\u{1B}\\"
            for (i, c) in chunks.enumerated() { out += "\u{1B}_Gm=\(i == chunks.count - 1 ? 0 : 1);\(c)\u{1B}\\" }
            print(out)
        case .none:
            print("  screen → \(fallbackPath)")
        }
    }
}
