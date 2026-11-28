// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RifloMac",
    defaultLocalization: "tr",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Riflo", targets: ["RifloMac"])
    ],
    dependencies: [
        .package(path: "../RifloKit"),
        .package(path: "../RifloMedia"),
        .package(path: "../RifloCore")
    ],
    targets: [
        .executableTarget(
            name: "RifloMac",
            dependencies: [
                .product(name: "RifloKit", package: "RifloKit"),
                .product(name: "RifloCore", package: "RifloCore"),
                .product(name: "RifloMedia", package: "RifloMedia")
            ]
        ),
        .executableTarget(
            name: "RifloE2EHarness",
            dependencies: [.product(name: "RifloCore", package: "RifloCore"), "RifloMedia"]
        ),
        .testTarget(
            name: "RifloMacTests",
            dependencies: [.product(name: "RifloCore", package: "RifloCore")]
        )
    ]
)
