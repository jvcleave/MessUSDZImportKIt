// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MessUSDZImportKit",
    platforms: [.macOS("15.6")],
    products: [
        .library(name: "MessUSDZImportKit", targets: ["MessUSDZImportKit"]),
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
        .testTarget(name: "MessUSDZImportKitTests", dependencies: ["MessUSDZImportKit", .product(name: "ZIPFoundation", package: "ZIPFoundation")], resources: [.copy("Fixtures")]),
    ]
)
