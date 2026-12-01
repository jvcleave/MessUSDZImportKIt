# MessUSDZImportKit

Import local USDZ files as immutable, `Sendable` Swift values for meshes, scene hierarchy, materials, textures, and metadata.

## Install

Requires Apple Silicon, macOS 15.6+, and Swift 6.2+. OpenUSD is bundled.
Add the repository by Git revision in Xcode or SwiftPM and link the `MessUSDZImportKit` product. [Package URL](https://github.com/jvcleave/MessUSDZImportKIt.git)

## Import

```swift
import Foundation
import MessUSDZImportKit

func importUSDZ(_ url: URL, fileAccess: any USDZFileAccess) async throws -> USDZImportResult {
    let importer = USDZImporter(fileAccess: fileAccess)
    return try await importer.importFile(url)
}
```

Implement `USDZFileAccess` to enforce `maximumBytes` while reading and provide a fresh temporary directory. Remove the directory after success, failure, or cancellation. Keep the source accessible and unchanged throughout the import, including any security-scoped access. [Example implementation](Examples/USDZImportExample/USDZImportExample/ExampleFiles.swift)

Imports default to the authored start pose with decoded textures. [Importer API](Sources/MessUSDZImportKit/USDZImporter.swift)

| `importFile` option | Effect |
| --- | --- |
| `loadTextureImages: false` | Keep material and texture bindings with an empty `images` dictionary. |
| `includeSkeletalAnimation: true` | Retain supported clips and skin weights. |
| `includeMappedSkeletons: true` | Retain bind meshes and mapped reference skeletons independently of clips. |
| `includeCameras: true` | Return supported cameras at the authored start time. |
| `progress` | Receive an async callback for each import stage. |

The importer uses `.standard` limits by default. Pass `.maps` for larger assets or supply custom limits. [USDZImportLimits](Sources/MessUSDZImportKit/USDZImportLimits.swift)

## Results

- Find mesh `parts` in `nodes`. Look up `materialPath` in `materials` or `unresolvedMaterials` by `path`, and each texture binding’s `archivePath` in `images`. The scene uses meters and a right-handed Y-up frame, with bottom-left UVs and top-left RGBA8 rows. [Result types](Sources/MessUSDZImportKit/USDZImportTypes.swift)
- Use `skin.skeletonPath` to find a rig or skeleton and apply its `worldTransform`. Sample a rig’s `jointMatrices(at:)` in seconds from the authored start. [Skeletal animation](Sources/MessUSDZImportKit/USDZSkeletalAnimation.swift)
- Check `completeness` and `issues` for skipped content or unresolved materials by source path. Region diagnostics appear in `regionIssues`. Failures, including files with no usable triangles, throw `USDZImportFailure` with the stage and collected issues. Cancellation throws `CancellationError`.

## Layer tools

- `USDLayerReader.flattenedText(sourceURL:maximumBytes:)` flattens a local USD layer to USDA bytes. [Source](Sources/MessUSDZImportKit/USDLayerReader.swift)
- For Creator exports, `USDLayerReader` exposes `playbackKind` for classification, `captureMetadata` for timing, slots, and the audio reference, and `mocapSourceCamera` for the source camera and pixel dimensions. [Reader API](Sources/MessUSDZImportKit/USDLayerReader.swift)
- `USDBinaryLayer.write(_:to:)` writes authored USDA to a fresh `.usdc` file. Use the async overload from async code. [Source](Sources/MessUSDZImportKit/USDBinaryLayer.swift)
- `USDZLayerArchive.write(layer:images:workspace:destination:)` packages authored USDA and PNG or JPEG images into USDZ. [Source](Sources/MessUSDZImportKit/USDZLayerArchive.swift)

`USDZMocapSceneFormat` defines the Creator capture format constants. Exporter tests can use the `MessUSDZMocapTestSupport` reference fixture. [Format](Sources/MessUSDZImportKit/USDZMocapSceneFormat.swift) · [Fixture](Tests/MocapTestSupport/TwoDancerFixture.swift)

[Example app](Examples/USDZImportExample/USDZImportExample.xcodeproj) · [`usdz-inspect` CLI](Sources/USDZInspect/main.swift)
