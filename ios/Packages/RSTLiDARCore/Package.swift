// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RSTLiDARCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v14)
    ],
    products: [
        .library(name: "RSTLiDARCore", targets: ["RSTLiDARCore"])
    ],
    targets: [
        .target(
            name: "RSTLiDARCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "RSTLiDARCoreTests",
            dependencies: ["RSTLiDARCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
