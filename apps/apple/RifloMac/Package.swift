// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RifloMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "RifloMac", targets: ["RifloMac"]),
        .library(name: "RifloCore", targets: ["RifloCore"])
    ],
    dependencies: [
        .package(path: "../RifloMedia")
    ],
    targets: [
        .systemLibrary(name: "CRiflo", path: "Sources/CRiflo"),
        .target(
            name: "RifloCore",
            dependencies: ["CRiflo"],
            linkerSettings: [
                .unsafeFlags(["-L../../../target/debug"]),
                .linkedLibrary("riflo_ffi"),
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../../../../../../target/debug"])
            ]
        ),
        .executableTarget(
            name: "RifloMac",
            dependencies: ["RifloCore", "RifloMedia"]
        ),
        .executableTarget(
            name: "RifloE2EHarness",
            dependencies: ["RifloCore", "RifloMedia"]
        )
    ]
)
