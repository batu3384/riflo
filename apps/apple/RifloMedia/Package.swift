// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RifloMedia",
    platforms: [.macOS(.v14), .iOS(.v16)],
    products: [
        .library(name: "RifloMedia", targets: ["RifloMedia"])
    ],
    targets: [
        .target(
            name: "CSharpEncoder",
            path: "Sources/CSharpEncoder",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I/opt/homebrew/include"], .when(platforms: [.macOS]))
            ],
            linkerSettings: [
                .unsafeFlags(["/opt/homebrew/lib/libx264.a"], .when(platforms: [.macOS]))
            ]
        ),
        .target(name: "RifloMedia", dependencies: ["CSharpEncoder"]),
        .testTarget(name: "RifloMediaTests", dependencies: ["RifloMedia", "CSharpEncoder"])
    ]
)
