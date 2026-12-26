import AppKit
import Brand

enum Style: String {
    /// Blue means "selected" or "in progress", green "done", red "failed"; everything else stays in the terminal's own color.
    case dim = "2", bold = "1", accent = "38;5;33", good = "32", bad = "31"
    static let enabled = isatty(1) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
        && ProcessInfo.processInfo.environment["TERM"] != "dumb"

    static func paint(_ s: String, _ code: String) -> String { enabled ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
    /// White on the logo's blue (6.4:1). Without colors it must still be visible, so it falls back to reverse video.
    static func selected(_ s: String) -> String { enabled ? paint(s, "1;38;5;231;48;5;25") : "\u{1B}[7m\(s)\u{1B}[0m" }
    func callAsFunction(_ s: String) -> String { Self.paint(s, rawValue) }
}

func fit(_ s: String, _ width: Int) -> String {
    s.count <= width ? s : width < 2 ? "" : String(s.prefix(width - 1)) + "…"
}

func pad(_ s: String, _ width: Int) -> String {
    let t = fit(s, width)
    return t + String(repeating: " ", count: max(0, width - t.count))
}

func bar(_ fraction: Double, _ width: Int) -> String {
    let full = Int((min(max(fraction, 0), 1) * Double(width)).rounded())
    return String(repeating: "━", count: full) + String(repeating: "─", count: width - full)
}

struct Hint {
    let key: String, label: String
    init(_ key: String, _ label: String) { self.key = key; self.label = label }
    var width: Int { key.count + 1 + label.count }
}

private var original = termios()

/// Full-screen terminal mode; whatever was on screen before comes back on exit.
enum Screen {
    static var size: (rows: Int, cols: Int) {
        var w = winsize()
        guard ioctl(1, TIOCGWINSZ, &w) == 0, w.ws_col > 0, w.ws_row > 0 else { return (24, 80) }
        return (Int(w.ws_row), Int(w.ws_col))
    }

    static func enter() {
        tcgetattr(0, &original)
        setKeys(signals: false)
        print("\u{1B}[?1049h\u{1B}[?25l", terminator: "")
        fflush(stdout)
        for s in [SIGINT, SIGTERM, SIGHUP] {
            signal(s) { code in
                // Only async-signal-safe calls in here.
                tcsetattr(0, TCSANOW, &original)
                _ = write(1, "\u{1B}[r\u{1B}[?25h\u{1B}[?1049l", 17)
                _exit(128 + code)
            }
        }
    }

    static func leave() {
        print("\u{1B}[r\u{1B}[?25h\u{1B}[?1049l", terminator: "")
        fflush(stdout)
        tcsetattr(0, TCSADRAIN, &original)
    }

    /// Unbuffered input. Ctrl-C arrives as a key, except during transfers (`signals`), where it has to stop at once.
    /// This also avoids the terminal's 1024-byte line limit, which a handful of dragged-in paths would exceed.
    static func setKeys(signals: Bool) {
        var t = original
        t.c_lflag &= ~tcflag_t(ICANON | ECHO)
        if !signals { t.c_lflag &= ~tcflag_t(ISIG) }
        tcsetattr(0, TCSADRAIN, &t)
    }

    /// Logo, sized by the window alone so that it is the same on every screen, with air around it if there is room.
    private static var masthead: [String] {
        let (rows, cols) = size
        if cols >= 73, rows >= 24 { return rows >= 28 ? [""] + Logo.large.painted + [""] : Logo.large.painted }
        if cols >= 38, rows >= 14 { return rows >= 18 ? [""] + Logo.small.painted + [""] : Logo.small.painted }
        return ["  " + Style.accent("macmtp")]
    }

    /// Everything above the content: logo and the current place.
    static func header(_ path: [String]) -> [String] {
        // When the path is too long, its end matters most: that is where you are.
        var parts = path
        while parts.count > 2, parts.joined(separator: " › ").count > size.cols - 4 {
            parts.remove(at: parts[1] == "…" ? 2 : 1)
            if parts[1] != "…" { parts.insert("…", at: 1) }
            if parts.count == 3 { break }
        }
        return masthead + ["  " + Style.bold(fit(parts.joined(separator: " › "), size.cols - 4)), ""]
    }

    private static func line(_ hints: [Hint]) -> String {
        "  " + hints.map { Style.bold($0.key) + " " + Style.dim($0.label) }.joined(separator: "   ")
    }

    /// Draws a complete screen: header, content, and the key hints on the last line.
    static func draw(_ path: [String], _ body: [String], hints: [Hint] = []) {
        let head = header(path), room = max(0, size.rows - head.count - 1)
        draw(lines: head + body.prefix(room) + Array(repeating: "", count: max(0, room - body.count)) + [line(hints)])
    }

    /// The one bit of motion: at launch the logo runs down like paint, in under half a second.
    /// Any key skips it, and it stays still if Reduce Motion is on.
    static func reveal() {
        guard Style.enabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let lines = masthead
        for n in 1...lines.count {
            draw(lines: lines.prefix(n) + Array(repeating: "", count: max(0, size.rows - n)))
            if Keyboard.waiting(milliseconds: 35) { return }
        }
    }

    static func draw(lines: [String]) {
        // Line wrapping is off meanwhile, so a long line is cut instead of pushing the layout down.
        print("\u{1B}[r\u{1B}[?7l\u{1B}[H" + lines.map { "\u{1B}[K" + $0 }.joined(separator: "\n") + "\u{1B}[?7h", terminator: "")
        fflush(stdout)
    }

    /// Like `draw`, but `work` can print below `body`. Only that area scrolls; header and hints stay in place.
    static func scrolling<T>(_ path: [String], _ body: [String], hints: [Hint], _ work: () throws -> T) rethrows -> T {
        draw(path, body, hints: hints)
        let first = min(header(path).count + body.count + 1, max(1, size.rows - 2))
        print("\u{1B}[\(first);\(max(first + 1, size.rows - 1))r\u{1B}[\(first);1H", terminator: "")
        fflush(stdout)
        defer { print("\u{1B}[r", terminator: ""); fflush(stdout) }
        return try work()
    }

    /// Replaces the key hints without moving the cursor.
    static func hints(_ hints: [Hint]) {
        print("\u{1B}7\u{1B}[\(size.rows);1H" + line(hints) + "\u{1B}[K\u{1B}8", terminator: "")
        fflush(stdout)
    }
}
