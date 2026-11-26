// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RifloKit",
    defaultLocalization: "tr",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "RifloKit", targets: ["RifloKit"]),
        .library(name: "RifloTouch", targets: ["RifloTouch"])
    ],
    dependencies: [
        .package(path: "../RifloCore"),
        .package(path: "../RifloMedia")
    ],
    targets: [
        .target(name: "RifloTouch"),
        .target(
            name: "RifloKit",
            dependencies: [
                "RifloTouch",
                .product(name: "RifloCore", package: "RifloCore"),
                .product(name: "RifloMedia", package: "RifloMedia")
            ]
        ),
        .testTarget(name: "RifloTouchTests", dependencies: ["RifloTouch"]),
        .testTarget(name: "RifloKitTests", dependencies: ["RifloKit"])
    ]
)
