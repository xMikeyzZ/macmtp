import Brand
import SwiftUI

/// The logo of the command line tool, drawn cell by cell instead of with a font, so it has no gaps at any size.
struct LogoView: View {
    /// Runs down like paint once, as in the terminal. Stays still with Reduce Motion.
    var reveals = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    @State private var visible = 0

    private static let logo = Logo.large
    private static let art = logo.art.map(Array.init), light = logo.light.map(Array.init)
    private static let columns = art.map(\.count).max() ?? 1
    /// The terminal's blues, and slightly darker ones that hold up on white.
    private static let dark: [Int: UInt32] = [45: 0x00D7FF, 39: 0x00AFFF, 33: 0x0087FF, 27: 0x005FFF, 26: 0x005FD7, 25: 0x005FAF, 24: 0x005F87]
    private static let bright: [Int: UInt32] = [45: 0x009FEB, 39: 0x0087FF, 33: 0x0070EB, 27: 0x005FD7, 26: 0x0052BD, 25: 0x00479E, 24: 0x003C80]

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            let w = size.width / Double(Self.columns), h = size.height / Double(Self.art.count)
            let shades = scheme == .dark ? Self.dark : Self.bright
            let shine = Color(hex: scheme == .dark ? 0xD7FFFF : 0x7FD0FF)
            for (y, line) in Self.art.enumerated() where y < visible || !reveals || reduceMotion {
                let blue = Color(hex: shades[Self.logo.shades[y]] ?? 0x005FD7)
                for (x, c) in line.enumerated() {
                    func fill(_ color: Color, top: Double = 0, height: Double = 1, opacity: Double = 1) {
                        // Edges on whole pixels, so neighbouring cells meet without a seam.
                        let x0 = (Double(x) * w * scale).rounded() / scale, x1 = (Double(x + 1) * w * scale).rounded() / scale
                        let y0 = ((Double(y) + top) * h * scale).rounded() / scale, y1 = ((Double(y) + top + height) * h * scale).rounded() / scale
                        context.fill(Path(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)), with: .color(color.opacity(opacity)))
                    }
                    let mark = y < Self.light.count && x < Self.light[y].count ? Self.light[y][x] : " "
                    if mark == "B" || mark == "F" { fill(blue) }
                    if mark == "F" { continue }
                    let color = mark == " " ? blue : shine
                    switch c {
                    case "█": fill(color)
                    case "▓": fill(color, opacity: 0.75)
                    case "▒": fill(color, opacity: 0.5)
                    case "░": fill(color, opacity: 0.25)
                    case "▀": fill(color, height: 0.5)
                    case "▄": fill(color, top: 0.5, height: 0.5)
                    default: break
                    }
                }
            }
        }
        .aspectRatio(Double(Self.columns) / Double(Self.art.count * 2), contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("MacMTP")
        .accessibilityAddTraits(.isImage)
        .task {
            guard reveals else { return }
            for n in 1...Self.art.count {
                visible = n
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

struct AboutView: View {
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development" }

    var body: some View {
        VStack(spacing: 20) {
            LogoView().frame(width: 365)
            VStack(spacing: 4) {
                Text("MacMTP").font(.title2.weight(.semibold))
                Text("Version \(version)").foregroundStyle(.secondary)
            }
            Text("Copies files between a Mac and any MTP device.")
            VStack(spacing: 4) {
                Link("github.com/xMikeyzZ/macmtp", destination: URL(string: "https://github.com/xMikeyzZ/macmtp")!)
                Text("MIT License").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 40).padding(.top, 20).padding(.bottom, 32)
        .fixedSize()
    }
}
