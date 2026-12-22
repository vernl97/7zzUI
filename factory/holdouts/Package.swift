// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SevenZipHoldouts",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(path: "../../Packages/SevenZipCore")
    ],
    targets: [
        .testTarget(
            name: "HoldoutTests",
            dependencies: [
                .product(name: "SevenZipCore", package: "SevenZipCore"),
                .product(name: "SevenZipTestSupport", package: "SevenZipCore"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        )
    ]
)
