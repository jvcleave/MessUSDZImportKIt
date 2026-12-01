// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MessUSDZImportKit",
    platforms: [.macOS("15.6")],
    products: [
        .library(name: "MessUSDZImportKit", targets: ["MessUSDZImportKit"]),
        .library(name: "MessUSDZMocapTestSupport", targets: ["MessUSDZMocapTestSupport"]),
        .executable(name: "usdz-inspect", targets: ["USDZInspect"]),
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20"),
    ],
    targets: [
        .binaryTarget(name: "MessUSDNative", path: "Native/Artifacts/MessUSDNative.xcframework"),
        .binaryTarget(name: "MessUSDTBB", path: "Native/Artifacts/MessUSDTBB.xcframework"),
        .target(
            name: "MessUSDZImportKit",
            dependencies: ["MessUSDNative", "MessUSDTBB", .product(name: "ZIPFoundation", package: "ZIPFoundation")],
            resources: [.copy("Resources/USDResources"), .copy("Resources/ThirdPartyNotices")]
        ),
        .executableTarget(name: "USDZInspect", dependencies: ["MessUSDZImportKit"]),
        .target(name: "MessUSDZMocapTestSupport", dependencies: ["MessUSDZImportKit"], path: "Tests/MocapTestSupport", resources: [.copy("two-dancers.usda")]),
        .testTarget(name: "MessUSDZImportKitTests", dependencies: ["MessUSDZImportKit", "MessUSDZMocapTestSupport", .product(name: "ZIPFoundation", package: "ZIPFoundation")], resources: [.copy("Fixtures")]),
    ]
)
