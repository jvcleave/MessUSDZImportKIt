# MessUSDZImportKit

Import local USDZ files as immutable, `Sendable` Swift values for meshes, scene hierarchy, materials, textures, and metadata.

## Install

Requires Apple Silicon, macOS 15.6+, and Swift 6.2+. OpenUSD is bundled.
Add the package in Xcode or SwiftPM with a minimum version of `1.4.0` and link the `MessUSDZImportKit` product. [Package URL](https://github.com/jvcleave/MessUSDZImportKIt.git)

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

## Optional export member on main

Pass `exportMember: USDZExportMember(name: "paths.usda", maximumBytes: limit)`
to the importer to retrieve one root file from an archive with export
metadata. `result.exportMemberData` is available even with image loading
disabled. Missing metadata or a missing member yields nil. Duplicate entries,
invalid checksums and oversized payloads fail import. The caller validates
the declaration and content. This API is newer than 1.5.0.

## Results

- Find mesh `parts` in `nodes`. Look up `materialPath` in `materials` or `unresolvedMaterials` by `path`, and each texture binding’s `archivePath` in `images`. The scene uses meters and a right-handed Y-up frame, with bottom-left UVs and top-left RGBA8 rows. [Result types](Sources/MessUSDZImportKit/USDZImportTypes.swift)
- Use `skin.skeletonPath` to find a rig or skeleton and apply its `worldTransform`. Sample a rig’s `jointMatrices(at:)` in seconds from the authored start. [Skeletal animation](Sources/MessUSDZImportKit/USDZSkeletalAnimation.swift)
- For a time-sampled UsdUVTexture file, use `binding.archivePath(at: seconds)` with the same stage-relative time as the pose. Samples hold until the next key, including when seeking backward. The caller controls looping. `binding.archivePath` retains the authored default or the first member if no default exists. With image loading enabled, every distinct referenced member is decoded under the shared pixel budget. An unreadable frame makes the material unresolved. [Texture binding](Sources/MessUSDZImportKit/USDZTextureBinding.swift)
- Check `completeness` and `issues` for skipped content or unresolved materials by source path. Region diagnostics appear in `regionIssues`. Failures, including files with no usable triangles, throw `USDZImportFailure` with the stage and collected issues. Cancellation throws `CancellationError`.

## Shared tracked captures in 1.4.0

For animated playback, initialize `USDZImporter` with `shareMocapGeometry: true` and request `includeSkeletalAnimation: true`. The importer verifies compact tracked Creator references before flattening. It prepares one Human and retains all slot rigs, camera data when requested, track IDs and visibility. Unique mesh data and rig data share the existing import budgets.

Parts with the same non-nil `sharedBindGeometryID` in a result share immutable geometry, material bindings and skin weights. Their geometry and bounds use the bind pose. Evaluate each part through its own `skin.skeletonPath` from the first frame, using `USDZMocapFrameClock` to sample poses and visibility together. Vertex and triangle counts describe prepared geometry. Logical parts remain individually addressable in `nodes`.

Static imports, detector-rank scenes, differing references, mesh or material overrides and per-slot facial targets use the ordinary import path.

## Local joint motion in 1.5.0

Read `rig.jointReferences` once when binding a different skeleton. Each entry
contains its parent index, local reference transform and inverse bind transform.
`try rig.localJointTransforms(at: seconds)` returns the sampled parent-relative
pose in that same order, including unanimated joints. Apply parent transforms
before inverse binds and keep the rig's world placement separate. Use the same
capture clock and visibility as the original rig. These accessors work with
existing encoded rigs and require no additional source files.

## Photo Heads and animated clothing in 1.3.1

Creator's Baked Animation and MOCAP SCENE exports can contain animated Photo Heads. Each scene slot binds its own facial weights to its rig. Use `includeBlendShapeAnimation: true` to retain animation only when sparse targets are present. This avoids loading all joint tracks for a scene with no sparse animation.

[USDZBlendShapeAnimation](Sources/MessUSDZImportKit/USDZBlendShapeAnimation.swift) prepares supported textured meshes on a worker. Call `sample(at:)` with the same time as the joint animation. The resulting vertex positions and normals are in skeleton space. Apply each surface's rig placement once, and follow its slot visibility.

For a Creator single-Human clip, enable `includeSkeletalAnimation`. Each supported garment may have a [sparse correction track](Sources/MessUSDZImportKit/USDZBlendShapeTrack.swift) on `skin.blendShapes`. At each seek, copy the original bind positions and normals, call `track.apply(at:positions:normals:)` in seconds, then apply the joint transforms and normalize the final normals. Applying offsets to the previous frame would accumulate deformation.

For GPU playback, `sample(at:)` returns up to six weighted ranges in the packed offsets. Each record contains a position delta with the bind vertex index in its fourth component, then a normal delta. Both are four-component floats. Use `maximumWeightSum` when deriving conservative bounds.

Support is specific to Creator rigs at `/Human/Rig` and `/MocapScene/Mesh_XX/Rig`, with sparse indexed position and normal offsets, identity geometry binding, Y up, meters and start time zero. Selecting triangles remaps those offsets to the compacted vertices and preserves the key times. General blend shape rigs and in-betweens are outside this profile. Inspect import issues before accepting a partial result. Existing joint-only animations have no correction track.

## Layer tools

- `USDLayerReader.flattenedText(sourceURL:maximumBytes:)` flattens a local USD layer to USDA bytes. [Source](Sources/MessUSDZImportKit/USDLayerReader.swift)
- For Creator exports, `USDLayerReader` exposes `playbackKind` for classification, `captureMetadata` for timing, slots, and the audio reference, and `mocapSourceCamera` for the source camera and pixel dimensions. [Reader API](Sources/MessUSDZImportKit/USDLayerReader.swift)
- `USDBinaryLayer.write(_:to:)` and `writeAsync(_:to:)` write authored USDA to a fresh `.usdc` file. [Source](Sources/MessUSDZImportKit/USDBinaryLayer.swift)
- `USDZLayerArchive.write(layer:images:workspace:destination:)` packages authored USDA and PNG or JPEG images into USDZ. [Source](Sources/MessUSDZImportKit/USDZLayerArchive.swift)

`USDZMocapSceneFormat` defines the Creator capture format constants. Exporter tests can use the `MessUSDZMocapTestSupport` reference fixture. [Format](Sources/MessUSDZImportKit/USDZMocapSceneFormat.swift) · [Fixture](Tests/MocapTestSupport/TwoDancerFixture.swift)

[Example app](Examples/USDZImportExample/USDZImportExample.xcodeproj) · [`usdz-inspect` CLI](Sources/USDZInspect/main.swift)
