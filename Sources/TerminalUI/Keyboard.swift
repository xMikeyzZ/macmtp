import Foundation

/// Thrown on q or Ctrl-C so that open connections are closed on the way out.
public struct Quit: Error {}

enum Key: Equatable { case char(Character), up, down, left, right, pageUp, pageDown, enter, escape, backspace, resized, other }

enum Keyboard {
    private static func byte() throws -> UInt8 {
        var b: UInt8 = 0
        while true {
            let n = read(0, &b, 1)
            if n == 1 { break }
            if n < 0, errno == EINTR { continue }
            throw Quit()
        }
        if b == 3 || b == 4 { throw Quit() } // Ctrl-C, Ctrl-D
        return b
    }

    static func waiting(milliseconds: Int32 = 30) -> Bool {
        var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
        return poll(&p, 1, milliseconds) > 0
    }

    static func discardInput() { tcflush(0, TCIFLUSH) }

    /// Waits for a key. With `drawnFor`, also returns `.resized` once the window no longer has that size.
    static func key(drawnFor size: (rows: Int, cols: Int)? = nil) throws -> Key {
        if let size { while !waiting(milliseconds: 100) { if Screen.size != size { return .resized } } }
        let b = try byte()
        switch b {
        case 10, 13: return .enter
        case 127, 8: return .backspace
        case 27:
            guard waiting() else { return .escape }
            let kind = try byte()
            guard kind == 0x5B || kind == 0x4F else { return .other }
            var parameters = "", last = try byte()
            while !(0x40...0x7E).contains(last) { parameters.append(Character(UnicodeScalar(last))); last = try byte() }
            switch (last, parameters) {
            case (0x41, _): return .up
            case (0x42, _): return .down
            case (0x43, _): return .right
            case (0x44, _): return .left
            case (0x7E, "5"): return .pageUp
            case (0x7E, "6"): return .pageDown
            default: return .other
            }
        default: return (32..<127).contains(b) ? .char(Character(UnicodeScalar(b))) : .other
        }
    }

    /// Reads one line of any length; nil if Esc was pressed.
    static func line() throws -> String? {
        print("\u{1B}[?25h> ", terminator: "")
        fflush(stdout)
        defer { print("\u{1B}[?25l"); fflush(stdout) }
        var bytes: [UInt8] = []
        while true {
            let b = try byte()
            switch b {
            case 10, 13: return String(decoding: bytes, as: UTF8.self)
            case 27:
                guard waiting() else { return nil }
                while waiting() { if (0x40...0x7E).contains(try byte()), !waiting() { break } }
            case 127, 8:
                guard !bytes.isEmpty else { continue }
                // Drop a whole UTF-8 character, not just its last byte.
                while let l = bytes.popLast(), l & 0xC0 == 0x80 {}
                print("\u{8} \u{8}", terminator: "")
            default:
                guard b >= 32 else { continue }
                bytes.append(b)
                putchar(Int32(b))
            }
            fflush(stdout)
        }
    }
}

/// Splits dragged-in paths the way a shell would: backslash escapes, quotes, spaces between files.
public func splitPaths(_ line: String) -> [String] {
    var out: [String] = [], word = "", started = false, escaped = false
    var quote: Character?
    for c in line {
        if escaped { word.append(c); escaped = false; continue }
        if let q = quote {
            if c == q { quote = nil } else if c == "\\", q == "\"" { escaped = true } else { word.append(c) }
            continue
        }
        switch c {
        case "\\": escaped = true; started = true
        case "'", "\"": quote = c; started = true
        case " ", "\t": if started { out.append(word); word = ""; started = false }
        default: word.append(c); started = true
        }
    }
    if started { out.append(word) }
    return out.map { ($0 as NSString).expandingTildeInPath }
}
