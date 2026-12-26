import Foundation

let banner = """
 ███▄ ▄█▀█▓  ▄▄▄        ▄█▄  ▄         ███▄ ▄█▀█▓ ▄▄▄█▄███▓  ██▒███
▓██▒▀█▀ ██▒ ▒▄▀ █▄     ▓ █▀ ▀█        ▓██▒▀█▀ ██▒ ▓  ██▒ ▓▒ ▓██░  ██▓
▓██    ▓█ ░ ▒██  ▀█▄   ▒▓█    ▄       ▓██    ▓█ ░ ▒ ▓██░ ▒░ ▓██░ ██▓▒
▒██    ▒    ░▄█▄▄▄▄██  ▒▒▒▄ ▄  ▒      ▒██    ▒    ░ ▓▄█▓ ░  ▒▄ ▄█▒▓ ▒
▒▄█▒   ░ █▒  ▓█   ▓██▒ ▒ ▒   ▀ ░      ▒▄█▒   ░ █▒   ▒██▒ ░  ▒██▒ ░  ░
░ ▒░   ░  ░  ▒▒   ▓▒█░ ░ ░▒ ▓  ░      ░ ▒░   ░  ░   ▒ ░░    ▒▓▒░ ░  ░
░  ░      ░   ▒   ▒▒ ░   ░  ▒         ░  ░      ░     ░     ░▒ ░
░      ░      ░   ▒    ░              ░      ░      ░       ░░
       ░          ░  ░ ░ ░                   ░
                       ░
""".components(separatedBy: "\n")

/// Where the light falls on the logo: H = highlighted character, B = highlighted on solid, F = solid.
private let bannerLight = """
        B                 BFF                 B       B
 H      H    BBF        FH             H      H      H       H
 H      HF   H                         H      HF     H       H
 H      FF   B               FF        H      FF     B       BF
 B      F                 FFF          B      F
""".components(separatedBy: "\n")

let bannerWidth = 72
var paintedBanner: [String] {
    guard Style.enabled else { return banner.map { " " + $0 } }
    return banner.enumerated().map { y, line in
        let shade = [45, 45, 39, 39, 33, 33, 27, 26, 25, 24][y]
        let light = y < bannerLight.count ? Array(bannerLight[y]) : []
        var out = " "
        for (x, c) in line.enumerated() {
            switch x < light.count ? light[x] : " " {
            case "H": out += Style.paint(String(c), "38;5;195")
            case "B": out += Style.paint(String(c), "38;5;195;48;5;\(shade)")
            case "F": out += Style.paint("█", "38;5;\(shade)")
            default: out += c == " " ? " " : Style.paint(String(c), "38;5;\(shade)")
            }
        }
        return out
    }
}

enum Style: String {
    case dim = "2", bold = "1", inverse = "7", accent = "38;5;39", good = "32", bad = "31"
    static let enabled = isatty(1) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
        && ProcessInfo.processInfo.environment["TERM"] != "dumb"

    static func paint(_ s: String, _ code: String) -> String { enabled ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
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
    return String(repeating: "█", count: full) + String(repeating: "░", count: width - full)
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

    /// The logo, sized by the window alone so that it is the same on every screen.
    private static var logo: [String] {
        let (rows, cols) = size
        guard cols >= bannerWidth, rows >= 22 else { return ["  " + Style.accent("macmtp")] }
        // The last five lines are only the drips; small windows need that space for the list.
        return rows >= 34 ? paintedBanner : Array(paintedBanner.prefix(5))
    }

    /// Everything above the content: logo and the current place.
    static func header(_ path: [String]) -> [String] {
        [""] + logo + ["", "  " + Style.bold(fit(path.joined(separator: " › "), size.cols - 4)), ""]
    }

    /// Draws a complete screen: header, content, and the key hints on the last line.
    static func draw(_ path: [String], _ body: [String], hints: String = "") {
        let head = header(path), room = max(0, size.rows - head.count - 1)
        let content = body.prefix(room) + Array(repeating: "", count: max(0, room - body.count))
        let lines = head + content + ["  " + Style.dim(fit(hints, size.cols - 4))]
        draw(lines: lines)
    }

    static func draw(lines: [String]) {
        // Line wrapping is off meanwhile, so a long line is cut instead of pushing the layout down.
        print("\u{1B}[r\u{1B}[?7l\u{1B}[H" + lines.map { "\u{1B}[K" + $0 }.joined(separator: "\n") + "\u{1B}[?7h", terminator: "")
        fflush(stdout)
    }

    /// Like `draw`, but `work` can print below `body`. Only that area scrolls; header and hints stay in place.
    static func scrolling<T>(_ path: [String], _ body: [String], hints: String, _ work: () throws -> T) rethrows -> T {
        draw(path, body, hints: hints)
        let first = min(header(path).count + body.count + 1, max(1, size.rows - 2))
        print("\u{1B}[\(first);\(max(first + 1, size.rows - 1))r\u{1B}[\(first);1H", terminator: "")
        fflush(stdout)
        defer { print("\u{1B}[r", terminator: ""); fflush(stdout) }
        return try work()
    }

    /// Replaces the key hints without moving the cursor.
    static func hints(_ text: String) {
        print("\u{1B}7\u{1B}[\(size.rows);1H  " + Style.dim(fit(text, size.cols - 4)) + "\u{1B}[K\u{1B}8", terminator: "")
        fflush(stdout)
    }
}
