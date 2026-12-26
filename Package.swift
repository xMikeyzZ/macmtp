// swift-tools-version:5.9
import PackageDescription

// The command line tool and everything it shares with the app. The app itself needs a newer macOS than
// the tool, and a package can only have one minimum version, so it lives in its own package in App/.
let package = Package(
    name: "macmtp",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "macmtp", targets: ["macmtp"]),
        .library(name: "MTPKit", targets: ["MTPKit"]),
        .library(name: "Brand", targets: ["Brand"]),
    ],
    targets: [
        .target(name: "MTPKit", linkerSettings: [.linkedFramework("IOUSBHost"), .linkedFramework("IOKit")]),
        .target(name: "Brand"),
        .target(name: "TerminalUI", dependencies: ["MTPKit", "Brand"]),
        .executableTarget(name: "macmtp", dependencies: ["MTPKit", "TerminalUI"]),
        .executableTarget(name: "selftest", dependencies: ["MTPKit", "TerminalUI"]),
    ]
)
