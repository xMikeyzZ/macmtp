// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "macmtp",
    platforms: [.macOS(.v12)],
    targets: [
        .target(name: "MTPKit", linkerSettings: [.linkedFramework("IOUSBHost"), .linkedFramework("IOKit")]),
        .target(name: "TerminalUI", dependencies: ["MTPKit"]),
        .executableTarget(name: "macmtp", dependencies: ["MTPKit", "TerminalUI"]),
        .executableTarget(name: "selftest", dependencies: ["MTPKit", "TerminalUI"]),
    ]
)
