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

## Requirements and setup

- macOS 15.6 or newer; Xcode with Swift 6.2 or newer.
- Building the native artifacts requires CMake and Python 3.12 or newer.
- Regenerating the example project additionally requires Ruby's `xcodeproj` gem.
  The generated project is included; regeneration is normally unnecessary.
  Set `USDZ_EXAMPLE_DEVELOPMENT_TEAM` when regenerating to select your signing team.

From this repository:

```sh
python3 Scripts/fetch-native-sources.py
python3 Scripts/build-native.py --arch arm64
python3 Scripts/build-native.py --arch x86_64
python3 Scripts/package-native.py
```

Both architectures are required for the universal XCFrameworks. Builds and source
caches live under `$MESS_BUILD_CACHE_ROOT/MessUSDZImportKit/native`, or under
`~/Library/Developer/Xcode/DerivedData/MESS-LocalBuilds/MessUSDZImportKit/native`
when the variable is unset. Source downloads are pinned by revision and SHA-256.
Python and CMake are build-time dependencies only.

Generated XCFrameworks live in ignored `Native/Artifacts/`. A fresh checkout must
run the setup above before SwiftPM can resolve the local binary targets. Publishing
versioned binary release assets and switching the manifest to checksum-pinned
remote binary targets is a separate distribution step; no release has been made.
Schema resources and third-party licenses are included in the Swift resource bundle.
`package-native.py` refuses to overwrite existing distribution artifacts. To
rebuild them, move the existing XCFrameworks aside first; compiler caches can be reused.
Also move the previous `native/universal` packaging workspace aside in the
centralized cache. Packaging refuses to overlay its framework symlinks or overwrite
existing artifacts; pinned source and per-architecture compiler caches are reusable.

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

The script verifies matching signing teams, hardened runtime, both CPU
architectures, sandbox entitlements, bundled schema resources and relocatable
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
the byte limit before allocating an oversized payload. The file must remain
accessible and unchanged for the entire import: the native reader and Model I/O
also read the URL. Security-scoped access, staging, persistence, thumbnails,
rendering and external attribution such as Sketchfab metadata belong to the host.

Results use meters and a right-handed Y-up coordinate system. Root transforms
carry the source-axis conversion; local mesh positions and translations are
scaled into meters. UVs retain the source bottom-left origin; decoded straight-alpha
RGBA8 images use top-left row order. Consumers must account for these conventions.
Texture bindings preserve authored channel, wrap, color-space, UV-set, scale and
bias information. Image color space describes decoder output; the binding carries
authored sampling semantics. Embedded author/license fields are not a replacement
for a download provider's attribution metadata.

## Complete, partial and failed imports

`USDZImportResult.completeness` is `.complete` when nothing was omitted or left
unresolved, and `.partial` when `issues` records unsupported or invalid pieces.
Geometry is retained even when its material cannot be represented faithfully.
No substitute material or placeholder geometry is supplied.

- `materials` contains representable materials with successfully decoded textures.
- `unresolvedMaterials` contains authored material paths/names and their failure
  reasons, such as specular workflow, clearcoat or an invalid texture.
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

Skinned meshes and animated mesh attributes are skipped explicitly; pose baking
is not implemented. Independent static meshes can survive in the same file.
Transform animation is sampled at the source start time, with an issue stating
that animation was not imported. Cameras/lights and other recognized unsupported
scene components are reported; their usable transform hierarchy can remain.
Subdivision surfaces, left-handed meshes and unsupported geometry are also skipped.
Material subsets are matched to native mesh parts only when their authored binding
is unambiguous; otherwise geometry is retained with an unresolved assignment.

Unreadable files, corrupt archives/stages, invalid source metadata and global
resource limits still fail the import. An import with no usable triangle geometry
also fails, carrying its skipped-content ledger. This package provides CPU values;
it does not promise that a host renderer supports all retained values.

## Limits

Current bounded limits are 64 MiB source files, 32 MiB composed validation text,
4096 nodes, 128 hierarchy levels, 100,000 vertices per mesh and 600,000 indices per mesh part,
4096-pixel texture dimensions, 32 MiB per encoded texture and 256 MiB total
decoded geometry/texture data. Cancellation is checked between major stages and
inside Swift extraction loops; an active OpenUSD composition call completes
before cancellation can be observed.

Validation text omits default Mesh point, normal and topology arrays, which are
read directly from the original USDZ by Model I/O. UV arrays, material bindings,
attribute metadata and time samples remain available for authored validation.
This avoids rejecting compact binary stages solely because unused geometry
arrays expand into large text. The source file is unchanged, and geometry still
passes the same validation and payload limits.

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
