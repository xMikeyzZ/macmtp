// swift-tools-version:5.9
import PackageDescription

// Built and bundled by ../scripts/build-app.sh.
let package = Package(
    name: "MacMTP",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "macmtp", path: "..")],
    targets: [
        .executableTarget(name: "MacMTP", dependencies: [
            .product(name: "MTPKit", package: "macmtp"), .product(name: "Brand", package: "macmtp"),
        ]),
        .testTarget(name: "MacMTPTests", dependencies: ["MacMTP"]),
    ]
)
