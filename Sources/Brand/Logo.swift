import Foundation

/// The logo in two complete sizes. It is never cropped: a window that can't hold one size gets the next.
public struct Logo {
    public let art: [String]
    /// Where the light falls: H = highlighted character, B = highlighted on solid, F = solid.
    public let light: [String]
    /// One blue per line, from bright letters to dark drips (256-color palette).
    public let shades: [Int]

    public static let large = Logo(art: """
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

    public static let small = Logo(art: """
█▄ ▄█ ▄▀▀▄ ▄▀▀▀   █▄ ▄█ ▀▀█▀▀ █▀▀▄
█ ▀ █ █▀▀█ █      █ ▀ █   █   █▀▀
▓   ▓ ▓  ▓ ▀▄▄▄   ▓   ▓   ▓   ▓
░   ░ ░     ░     ░   ░   ░   ░
""".components(separatedBy: "\n"), light: """
H                 H       H   H
H     H    H      H
""".components(separatedBy: "\n"), shades: [45, 39, 33, 26])
}
