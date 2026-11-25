// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RifloIOS",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "RifloTouch", targets: ["RifloTouch"]),
        .library(name: "RifloClientUI", targets: ["RifloClientUI"])
    ],
    dependencies: [
        .package(path: "../RifloCore"),
        .package(path: "../RifloMedia")
    ],
    targets: [
        .target(name: "RifloTouch"),
        .target(
            name: "RifloClientUI",
            dependencies: [
                "RifloTouch",
                .product(name: "RifloCore", package: "RifloCore"),
                .product(name: "RifloMedia", package: "RifloMedia")
            ]
        ),
        .testTarget(name: "RifloTouchTests", dependencies: ["RifloTouch"])
    ]
)
