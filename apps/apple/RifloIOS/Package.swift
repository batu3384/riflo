// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RifloIOS",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "RifloTouch", targets: ["RifloTouch"])
    ],
    targets: [
        .target(name: "RifloTouch"),
        .testTarget(name: "RifloTouchTests", dependencies: ["RifloTouch"])
    ]
)
