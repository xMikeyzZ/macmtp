import Brand

extension Logo {
    /// The logo as colored terminal lines.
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
}
