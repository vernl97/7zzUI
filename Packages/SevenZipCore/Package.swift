// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SevenZipCore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SevenZipCore", targets: ["SevenZipCore"]),
        .library(name: "SevenZipTestSupport", targets: ["SevenZipTestSupport"]),
    ],
    targets: [
        .target(
            name: "SevenZipCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .target(
            name: "SevenZipTestSupport",
            dependencies: ["SevenZipCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "SevenZipCoreTests",
            dependencies: ["SevenZipCore", "SevenZipTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
    ]
)
