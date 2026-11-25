// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RifloMedia",
    platforms: [.macOS(.v14), .iOS(.v16)],
    products: [
        .library(name: "RifloMedia", targets: ["RifloMedia"])
    ],
    targets: [
        .target(name: "RifloMedia"),
        .testTarget(name: "RifloMediaTests", dependencies: ["RifloMedia"])
    ]
)
