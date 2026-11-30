# MessUSDZImportKit

A macOS Swift package that imports local USDZ files into immutable CPU geometry,
hierarchy, material, texture and source-metadata values. A sandboxed SwiftUI
example reports progress, complete or partial results, and failures with their failed stage.
Every partial result lists skipped geometry and unresolved material requirements.

The native reader is built from pinned OpenUSD 26.08 and oneTBB 2022.2.0 sources.
It runs in process through a narrow C bridge; the application does not invoke
`usdcat`, Python, developer tools or externally installed USD libraries at runtime.
Model I/O handles geometry extraction inside a worker actor. Native objects never
escape the package.

To read the Creator capture camera independently of the performers, call
`try await USDLayerReader.mocapSourceCamera(sourceURL:)`. It opens
`/MocapScene/SourceCamera` and its ancestors, returning the centered perspective
lens, world transform and clipping in Y-up meters, and source pixel dimensions.
The host keeps the file accessible during the call.

## Requirements and quick start

- Apple Silicon Mac running macOS 15.6 or newer; Xcode with Swift 6.2 or newer.
- The arm64 native XCFrameworks, headers, schemas and dependency licenses are
  included in Git. No CMake, Python, native source cache or separate binary
  download is required to build the package or example. Authenticate to the
  private repository through your usual Git access.

Clone the repository and open the included example project in Xcode, or build
the package directly:

```sh
git clone https://github.com/jvcleave/MessUSDZImportKIt.git
cd MessUSDZImportKIt
swift build --scratch-path "$HOME/Library/Developer/Xcode/DerivedData/MESS-LocalBuilds/MessUSDZImportKit/swiftpm"
```

The source files and binaries are versioned together. `Native/versions.json`
records the source and artifact SHA-256 hashes, pinned dependency revisions,
architecture and deployment target. Normal SwiftPM resolution uses the included
local artifacts; no Git LFS setup or private release-asset authentication is needed.

## Encode an authored USD layer

`USDBinaryLayer.write(_:to:)` serializes an authored USDA layer as a USDC
file through bundled OpenUSD. Call it on a file worker with a fresh staged
destination. The caller supplies texture assets and publishes any final package.

## Rebuilding native artifacts

Only maintainers changing native code need CMake and Python 3.12 or newer. The
optional example-project generator additionally requires Ruby's `xcodeproj` gem.
Set `USDZ_EXAMPLE_DEVELOPMENT_TEAM` when regenerating to select your signing team.
Before repackaging, move the existing `Native/Artifacts` directory aside so it is
preserved for review. From this repository:

```sh
python3 Scripts/fetch-native-sources.py
python3 Scripts/build-native.py --arch arm64
python3 Scripts/package-native.py
python3 Scripts/verify-native-artifacts.py
```

The distribution contains arm64 only. Builds and source
caches live under `$MESS_BUILD_CACHE_ROOT/MessUSDZImportKit/native`, or under
`~/Library/Developer/Xcode/DerivedData/MESS-LocalBuilds/MessUSDZImportKit/native`
when the variable is unset. Source downloads are pinned by revision and SHA-256.
Python and CMake are build-time dependencies only.

Generated XCFrameworks live in tracked `Native/Artifacts/`; commit matching native
sources, artifact files and `Native/versions.json` together. Packaging checks that
the source/header hashes match the inputs recorded when the framework was linked.
Schema resources and third-party licenses are included in the Swift resource bundle.
`package-native.py` refuses to overwrite existing distribution artifacts. To
rebuild them, move the existing XCFrameworks aside first; compiler caches can be reused.

## Example app

Open `Examples/USDZImportExample/USDZImportExample.xcodeproj`, select
`USDZImportExample` and run on My Mac. Choose **Import USDZ…** to select a file.
The app shows each import stage and supports cooperative cancellation. Complete
imports show node, mesh, resolved/unresolved material, texture, vertex and triangle
counts. Partial imports show the same summary with an orange status and a list of
issues, each naming the source path, affected content and reason. Failures show
the failed stage and retain any skipped-content issues collected before failure.

The app copies the selected file into its sandbox's temporary directory while
security-scoped access is active, imports that stable copy off the main actor,
and removes it afterward. It declares USDZ as a supported document type and
accepts files opened through Finder as well.

The example uses App Sandbox and user-selected read-only file access. SwiftPM
embeds the two native frameworks and the schema/license resource bundle. The
frameworks depend only on bundled code and public macOS system libraries. Select
your development team in Xcode for normal development or distribution signing.
The verified local archive uses Apple Development signing for the app and both
frameworks. Ad-hoc signing is insufficient for this hardened-runtime example
because library validation requires a trusted signing team. App Store distribution
signing, metadata and submission have not been performed.

For a repeatable signed archive, use the same signing inputs as
[TextEngineTool's archive workflow](https://github.com/jvcleave/TextEngineTool/blob/main/Apps/TextEngineToolApp/Scripts/archive-app.sh):

```sh
SIGN_IDENTITY='Apple Development: Your Name (CERTIFICATE_ID)' \
DEVELOPMENT_TEAM='YOUR_TEAM_ID' Scripts/archive-example.sh
```

The script verifies matching signing teams, hardened runtime, arm64 architecture,
sandbox entitlements, bundled schema resources and relocatable
library dependencies. It does not export, notarize, upload or publish anything.

## Package use

```swift
import MessUSDZImportKit

let importer = USDZImporter(fileAccess: hostFiles)
let result = try await importer.importFile(managedUSDZURL) { stage in
    // Cross to the host's UI actor when updating presentation state.
}
```

The host supplies `USDZFileAccess.readData(_:maximumBytes:)`, which must enforce
the byte limit before allocating an oversized payload, and
`withTemporaryDirectory(_:)`, which supplies an empty writable directory and
removes it after the operation returns or throws, including cancellation. The
native reader may write a transient `pose.usdc` there for geometry extraction.
The source file must remain accessible and unchanged for the entire import:
the native reader and Model I/O
also read the URL. Security-scoped access, staging, persistence, thumbnails,
rendering and external attribution such as Sketchfab metadata belong to the host.

Hosts that generate a self-contained USDA layer can package it with
`USDZLayerArchive.write(layer:images:workspace:destination:)`. Reference each
image as `./textures/imageN.png` or `./textures/imageN.jpg`, using its zero-based
position in the supplied image array. The bundled OpenUSD library writes a
binary root layer and embeds the original image bytes. Supply a fresh private
workspace on the destination volume, clean it up on return or failure, and
choose a new destination file. The caller owns source-format interpretation.

Results use meters and a right-handed Y-up coordinate system. Root transforms
carry the source-axis conversion; local mesh positions and translations are
scaled into meters. UVs retain the source bottom-left origin; decoded straight-alpha
RGBA8 images use top-left row order. Consumers must account for these conventions.
Texture bindings preserve authored channel, independent horizontal/vertical wrap,
color-space, UV-set, scale and
bias information. Image color space describes decoder output; the binding carries
authored sampling semantics. Embedded author/license fields are not a replacement
for a download provider's attribution metadata.

Hosts preparing geometry-only or material-factor copies can pass
`loadTextureImages: false` to `importFile`. Geometry, material scalar values and
authored map bindings remain available, while `images` is empty and the explicit
RGBA image-decoding stage does no pixel work. The host must omit image-map
rendering for that result. Source/stage validation, geometry extraction, units,
visibility and existing admission budgets remain in effect. The default is
`true`, retaining the ordinary texture validation and decoding behavior.

Each decoded `USDZImage` also retains its original archive bytes in `encodedData`
so hosts can persist JPEG/PNG content without recompression or raw-pixel JSON.
The decoded-payload budget covers geometry and RGBA samples; source encodings
remain additional storage. ImageIO temporaries are released after each image.
Unpremultiplied RGB/RGBX channel expansion uses vectorized byte operations;
color samples are not color-converted or premultiplied.

USD Preview Surface materials retain either metallic values or RGB specular
reflectance. `USDZMaterial.specularColor` is non-nil for the specular workflow;
hosts must honor that value and any `specularColor` texture binding. Authored
specular glossiness is expressed as roughness using `1 - glossiness`, retaining
texture channel, color space, wrapping and the transformed reader scale/bias.
Conflicting authored roughness and glossiness are reported as unresolved. Meshes and materials use an authored USD `displayName` when available.
Material bindings use the composed prim path, so two materials can share a
display label. Marked unlit materials retain an authored scalar metallic value
for editing while the shader continues to use its zero-specular response.

Meshes retain optional raw RGBA vertex colors, including USD display opacity.
Material `usesVertexColors`/`usesVertexOpacity` flags indicate whether the standard
shader graph consumes those values; incidental display colors must not tint an
explicit material. Missing normals are generated from triangle winding as flat
corner normals on the geometry worker, preserving UVs and colors when vertices
are split. Authored invalid normals and zero-area faces remain explicit geometry
issues. A texture binding's `generatesMipmaps` records optional exporter sampling
intent (default linear mips), independently of its wrap axes.

The reader supports standard display-color/opacity primvar readers and the
factor-scaled `earthDiffuseColor` and `earthOpacity` contract emitted
by MessEarthKit. Its textured meshes use a constant standard scale; the optional
`messEarthKit:vertexColorScale` marker is checked against source colors and the
material factor so hosts can omit/reinstate colors without double application.
Dynamic texture scale/bias connections are rejected because these USD inputs are
interface-only. A validated zero-diffuse/specular unlit surface retains
`isUnlit`; hosts use its emission as the unlit base appearance. Raw vertex colors
and original material factors (`sourceColorFactor` when available) remain separate,
including when a host explicitly omits texture images. The optional root
`messEarthKitExport` JSON marker is retained as bounded opaque
`exportMetadataJSON`; hosts interpret its geographic/optimization contract.
No EarthKit dependency is required. Unsupported graphs remain explicit issues.

## Complete, partial and failed imports

`USDZImportResult.completeness` is `.complete` when the requested work has no
unresolved content, and `.partial` when `issues` records unsupported or invalid pieces.
Explicitly opting out of texture pixel loading does not create a partial-import
issue and does not validate those image payloads.
Geometry is retained even when its material cannot be represented faithfully.
No substitute material or placeholder geometry is supplied.

- `materials` contains representable material metadata. Its textures are decoded
  under the default import mode; map bindings remain metadata when pixel loading
  is explicitly disabled.
- `unresolvedMaterials` contains authored material paths/names and their failure
  reasons, such as clearcoat or an invalid texture.
- `USDZMeshPart.materialPath` can refer to either material collection. It is `nil`
  when a safe assignment or UV contract could not be established; an issue identifies
  the affected mesh. Hosts must resolve these requirements before rendering.
- `USDZMeshPart.isDoubleSided` preserves the authored flag. Hosts must honor it.
- `issues` identifies the failed stage, source path, disposition and reason for
  each unresolved material, skipped mesh/subtree or scene feature.
- Failure remains a thrown `USDZImportFailure`. Its `issues` retains diagnostics
  gathered before failure. Cancellation remains `CancellationError`.

Unrepresentable material workflows or corrupt textures do not discard valid
geometry. Invalid meshes are skipped individually; invalid parent transforms or
native instances skip their subtree because child transforms cannot be preserved
safely. Ancestor nodes remain available to support the surviving hierarchy.
Bounds and geometry counts cover only surviving mesh parts.

Mesh labels use the authored USD `displayName` or the mesh prim name.
`USDZMeshPart.displayName` adds a part ordinal when several imported parts
come from one mesh. Use `USDZNode.sourcePath` and `USDZMeshPart.name` to relate
diagnostics to the source and the native part.

Skeletal meshes with valid bindings are baked by bundled OpenUSD at the authored
start time. A temporary USD geometry stage freezes verified deformed points,
normals and rigid transforms; Model I/O then extracts static values. Validation
and textures still come from the original archive, which is never rewritten.
Malformed bound animation is rejected instead of falling back to a rest pose.
Issues report that the rig and animation were omitted. Unbakeable meshes,
blend-shape deformation and other animated mesh attributes are skipped explicitly.
Independent usable meshes can survive in the same file.

Hosts can pass `includeSkeletalAnimation: true` to retain classic linear
vertex-weighted skeletal clips with bind positions, normals and joint influences.
Each matching mesh part has a `skin` and its geometry describes the first pose in
skeleton space. Use the corresponding rig's `worldTransform` for those parts and
sample `jointMatrices(at:)` in seconds relative to the authored stage start.
Rigid bindings, other skinning methods and unsupported vertex layouts retain the
static extraction policy and are reported through the issue ledger.
For Creator MOCAP SCENE versions 1 and 2, each retained rig can carry held
`visibility` samples on the same clock as its joint matrices. Sample these
before drawing linked mesh parts. A zero root scale on a hidden slot is
represented by visibility while the returned joint matrices stay invertible.
For capture-frame playback, build one `USDZMocapFrameClock` from the scene's rigs
and pass its selected time to pose, root-motion and visibility sampling for each slot.

`USDZMocapSceneFormat` defines the root, slot names, version markers and track
attributes for Creator exports. A tracked slot keeps the same `visibility.trackID`
for the entire recording. During a gap the performer is hidden and holds its
last pose until it returns. Detector-only slots follow detection rank and omit the ID.
Exporter tests can link the `MessUSDZMocapTestSupport` product to compare a
packaged export against the independent five-frame `TwoDancerFixture`.

Pass `includeMappedSkeletons: true` to retain the bind mesh, reference rig and
authored Skeleton `customData.coMotionJointMap` independently of a baked clip.
`skeletons` is keyed by the same source path as each mesh skin. A mapped part's
geometry uses skeleton space and the rig's `worldTransform`. The consuming app
validates the map version and interprets the source joint indices.
Pass `includeCameras: true` to retain centered perspective and orthographic
cameras. Each camera has an authored path and display name, a stage pose in
Y-up meters, projection, aspect ratio, and clipping distances. Camera pose is
sampled at the source start time. Animated lenses and off-center apertures are
reported as skipped. Without this option, camera prims are reported as skipped.
Transform animation is sampled at the source start time, with an issue stating
that animation was not imported. Lights and other recognized unsupported scene
components are reported; their usable transform hierarchy can remain.
Subdivision surfaces, left-handed meshes and unsupported geometry are also skipped.
Material subsets are matched to native mesh parts only when their authored binding
is unambiguous; otherwise geometry is retained with an unresolved assignment.

Unreadable files, corrupt archives/stages, invalid source metadata and global
resource limits still fail the import. An import with no usable triangle geometry
also fails, carrying its skipped-content ledger. This package provides CPU values;
it does not promise that a host renderer supports all retained values.

## Limits

`USDZImporter` accepts explicit `USDZImportLimits`. The
`.standard` default keeps the original policy; `.maps` is an explicit larger
payload budget. Hosts must bound staging before allocating source bytes.

Hosts can set `requiresCompactMocapScenes: true` to require Creator's compact
pose sampling marker on MOCAP SCENE imports. OpenUSD checks the composed
default prim before flattening or baking. A v1 scene or an unmarked v2 scene
fails at the stage-reading step with `requiresMocapSceneReexport`. The default
import policy continues to read earlier exports.

| Admission | Standard | Maps |
| --- | --- | --- |
| Source file | 64 MiB | 512 MiB |
| Composed validation text | 32 MiB | 512 MiB |
| Prepared geometry file | 256 MiB | 512 MiB |
| Nodes | 4,096 | 100,000 |
| Composed prims, including materials/shaders | 8,192 | 100,000 |
| Authored points per skinned mesh during pose baking | 200,000 | 200,000 |
| Extracted vertices per mesh | 100,000 | 2,000,000 |
| Indices per mesh part | 600,000 | 6,000,000 |
| Texture edge | 4,096 px | 8,192 px |
| Encoded image | 32 MiB | 128 MiB |
| Total returned geometry/base pixels | 256 MiB | 3 GiB |

Both retain 128 hierarchy levels. Image header dimensions and remaining decoded
budget are checked before pixel allocation. Admission failures fail the operation
instead of substituting materials or silently skipping an oversized mesh.
These are payload limits, not peak resident-memory guarantees. Native composition,
Model I/O graphs, Swift arrays, source staging, host serialization and GPU copies
can coexist. Cancellation is checked between stages and inside Swift loops;
an active native composition call completes before cancellation is observed.
The inspection CLI accepts `--maps` to opt into the same map budget.

Validation text omits default Mesh point, normal and topology arrays. After
baking the start pose, import preparation also omits the sampled joint rotations,
translations and scales on SkelAnimation prims. Model I/O reads animation from
the source USDZ. The validator keeps UV arrays, material bindings, attribute
metadata, performer visibility and sampled properties used for diagnostics.
`USDLayerReader.flattenedText` retains the joint samples for public layer reads.

This package does not depend on MessScene. In the MESS workspace, MessScene's
host adapter converts these values into scene resources and reports its own
material substitutions alongside the package's import issues.

## Verification

```sh
swift test --scratch-path "$HOME/Library/Developer/Xcode/DerivedData/MESS-LocalBuilds/MessUSDZImportKit/swiftpm"
swift run --scratch-path "$HOME/Library/Developer/Xcode/DerivedData/MESS-LocalBuilds/MessUSDZImportKit/swiftpm" usdz-inspect /path/to/model.usdz
```

The small saved fixtures independently exercise nondefault units/up-axis and
material extraction; a mixed complete/unsupported/corrupt model verifies partial
geometry, double-sided flags, unresolved materials, hierarchy and bounds.
Separate checks prove no-usable-geometry failures retain diagnostics, corrupt
archives fail, and cancellation never becomes a result. `usdz-inspect` accepts
multiple files, prints all import issues, and exits with 0 for all-complete imports,
2 when at least one is partial, or 1 when any import fails. See `docs/COMPATIBILITY.md` for the supplied corpus results.
