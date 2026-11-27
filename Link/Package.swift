// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Link",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "Link", targets: ["Link"]),
        .executable(name: "linktool", targets: ["linktool"]),
    ],
    targets: [
        .target(name: "Link", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "linktool", dependencies: ["Link"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "LinkTests", dependencies: ["Link"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
