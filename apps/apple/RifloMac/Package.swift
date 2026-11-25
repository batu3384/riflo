// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RifloMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "RifloMac", targets: ["RifloMac"])
    ],
    dependencies: [
        .package(path: "../RifloMedia"),
        .package(path: "../RifloCore")
    ],
    targets: [
        .executableTarget(
            name: "RifloMac",
            dependencies: [.product(name: "RifloCore", package: "RifloCore"), "RifloMedia"]
        ),
        .executableTarget(
            name: "RifloE2EHarness",
            dependencies: [.product(name: "RifloCore", package: "RifloCore"), "RifloMedia"]
        )
    ]
)
