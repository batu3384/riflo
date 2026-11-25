// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RifloCore",
    platforms: [.macOS(.v14), .iOS(.v16)],
    products: [
        .library(name: "RifloCore", targets: ["RifloCore"])
    ],
    targets: [
        .systemLibrary(name: "CRiflo", path: "Sources/CRiflo"),
        .target(
            name: "RifloCore",
            dependencies: ["CRiflo"],
            linkerSettings: [
                .unsafeFlags(["-L../../../target/debug"], .when(platforms: [.macOS])),
                .linkedLibrary("riflo_ffi", .when(platforms: [.macOS])),
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../../../../../../target/debug"], .when(platforms: [.macOS]))
            ]
        )
    ]
)
