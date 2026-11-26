// swift-tools-version: 6.0
import PackageDescription
import Foundation

let rustProfile = ProcessInfo.processInfo.environment["RIFLO_RUST_PROFILE"] ?? "debug"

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
                .unsafeFlags(["-L../../../target/\(rustProfile)"], .when(platforms: [.macOS])),
                .linkedLibrary("riflo_ffi", .when(platforms: [.macOS])),
                .linkedFramework("SystemConfiguration", .when(platforms: [.macOS]))
            ]
        )
    ]
)
