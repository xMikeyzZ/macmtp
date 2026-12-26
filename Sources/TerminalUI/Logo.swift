import Foundation

/// The logo in two complete sizes. It is never cropped: a window that can't hold one size gets the next.
struct Logo {
    let art: [String]
    /// Where the light falls: H = highlighted character, B = highlighted on solid, F = solid.
    let light: [String]
    /// One blue per line, from bright letters to dark drips (256-color palette).
    let shades: [Int]

    var painted: [String] {
        guard Style.enabled else { return art.map { "  " + $0 } }
        return art.enumerated().map { y, line in
            let marks = y < light.count ? Array(light[y]) : []
            let blue = "38;5;\(shades[y])"
            return "  " + line.enumerated().map { x, c in
                switch x < marks.count ? marks[x] : " " {
                case "H": return Style.paint(String(c), "38;5;195")
                case "B": return Style.paint(String(c), "38;5;195;48;5;\(shades[y])")
                case "F": return Style.paint("█", blue)
                default: return c == " " ? " " : Style.paint(String(c), blue)
                }
            }.joined()
        }
    }

    static let large = Logo(art: """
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
""".components(separatedBy: "\n"), light: """
        B                 BFF                 B       B
 H      H    BBF        FH             H      H      H       H
 H      HF   H                         H      HF     H       H
 H      FF   B               FF        H      FF     B       BF
 B      F                 FFF          B      F
""".components(separatedBy: "\n"), shades: [45, 45, 39, 39, 33, 33, 27, 26, 25, 24])

    static let small = Logo(art: """
█▄ ▄█ ▄▀▀▄ ▄▀▀▀   █▄ ▄█ ▀▀█▀▀ █▀▀▄
█ ▀ █ █▀▀█ █      █ ▀ █   █   █▀▀
▓   ▓ ▓  ▓ ▀▄▄▄   ▓   ▓   ▓   ▓
░   ░ ░     ░     ░   ░   ░   ░
""".components(separatedBy: "\n"), light: """
H                 H       H   H
H     H    H      H
""".components(separatedBy: "\n"), shades: [45, 39, 33, 26])
}
