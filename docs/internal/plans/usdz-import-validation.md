# Bound USDZ import validation

Keep MessScene USDZ imports within the existing 512 MiB validation budget while
preserving the starting pose, skeletal motion, visibility, and materials.
MessCharacterCreator writes sparse joint keys during hidden intervals.
MessUSDZImportKit omits sampled joint arrays from private validation after
baking the start pose.

## Implementation results

- The rebuilt arm64 bridge passed artifact verification and the 20 focused
  ImportKit tests. The macOS example built. The public layer reader still
  returns the authored joint samples. The animated fixture now also proves
  that playback succeeds with a validation budget below its public layer size.
- Creator's scene writer retargets each detection once, reuses its pose across
  gaps, and writes the original capture times. The 10 focused export tests
  include a single detection, hidden holds, and 48 independent textured
  RealityKit slots. The macOS Creator app built.
- The app-linked export used the original LISA capture generation, saved
  Eunice 03 Human and extracted original soundtrack. The new USDZ was
  69,929,433 bytes. All 14 members outside the root scene layer matched
  byte-for-byte. Validation with the production bridge used 294,654,398
  bytes on the fresh file and 294,591,416 bytes on the original. Both
  imported as complete, with 624 skinned parts and 48 rigs.
- On all 4,518 capture ticks the new file matched the original's sample clock,
  visibility and every visible joint matrix. Maximum absolute matrix-element
  difference on hidden rigs was 0.0000153. The importer counted 57,505,360
  bytes of rig data for the new export and 378,248,560 bytes for the original.
  These counts exclude mesh skins and host serialization.
- The first MessScene import of the re-export produced a 768,081,817-byte
  `animation.bin` and required a higher placement budget. With shared packed
  skins, a fresh import produced a 107,027,814-byte cache and placed under the
  standard 134,217,728-byte limit. All 624 surface bindings used 13 distinct
  skin buffers. Every rig field, skeleton binding and skin component matched
  the previous cache. The macOS Debug app built. The saved scene reopened
  and rendered 65 visible parts at frame 0 and 104 at frame 501.
- Creator now marks compact MOCAP SCENE exports with integer
  `mocapPoseSamplingVersion = 1`. MessScene rejected the original LISA before
  baking, reported its source filename, and left the library empty even at
  the maximum budget. The marked LISA export was 69,929,497 bytes. Its
  soundtrack and 13 other non-root members matched the earlier compact
  export byte for byte. All 48 rig records and 624 surface bindings matched.
  The marked file placed, saved, reopened and played under the standard budget.
- Creator's mounted gallery sampled the full 48-slot scene. MessScene's model
  library reopened the fresh export with 624 parts, 48 independent rigs and 12
  image resources. Using LISA's embedded camera, Metal rendered 65 visible parts
  at scene frame 0 and 104 at scene frame 501. Both images showed textured
  performers in different poses. A second framing based on scene bounds also
  produced different frames. The final exporter reproduced all 15 archive
  members from the playback check.

## Reproduction and baseline

Import the local Creator export
`/Volumes/MEDIA_LIBRARY/USDZ/LISA - SaWaDiKa FULL AUDIO Mocap Scene.usdz`
through the MessScene model library. The archive is 72,729,433 bytes. The bundled
OpenUSD bridge produces 1,393,647,030 bytes (1,329.1 MiB) of flattened validation
text after stripping default mesh points, normals, and face topology. This
exceeds the `.maps` validation budget and fails during `READING`. The
`pose.usdc` Crate version upgrade occurs earlier when the bridge writes geometry
for extraction.
[Native preparation](../../../Native/Bridge/MessUSDNative.cpp)
[Import limits](../../../Sources/MessUSDZImportKit/USDZImportLimits.swift)

| Field | Measured text size | Required for import validation |
| --- | ---: | --- |
| Joint rotations, translations, and scales | 1,048.1 MiB | Sampled-property presence wherever an animation diagnostic depends on it. The pose baker uses start-time values and Model I/O reads the full tracks from the source. |
| Skin joint indices and weights | 178.5 MiB | Authored binding, skinning method, and interpolation. The pose baker and Model I/O read the arrays directly. |
| UV coordinates | 83.5 MiB | Authored presence, interpolation, and equality with `st` when a material names an alternate set. Model I/O reads the coordinates. |
| Mocap confidence and detection flags | 9.3 MiB | Performer visibility comes from the authored `visibility` track. Confidence and detection values can stay in the source archive. |

These fields account for 1,319.5 MiB. The remaining 9.6 MiB is an estimate of
the payload before adding the compact facts.

## First changes for LISA

Implementation order for November 29, 2026:

1. Add scene-slot sampling in Creator's export module, reuse the capture bake
   and USDA animation writer, and verify hidden gaps and a single detection
   through the packaged RealityKit entry point.
2. Change the native validation traversal after pose baking in ImportKit,
   compare public flattening with a tightly budgeted animated import, then
   rebuild and verify the tracked arm64 frameworks.
3. Exercise the original and compact LISA archives with the rebuilt package,
   compare motion and visibility at capture ticks, and build the example and
   MessScene consumer. Record which host playback checks actually ran.

| LISA archive and reader | Archive bytes | Validation text | Package import with MessScene options |
| --- | ---: | ---: | --- |
| Current export and shipping bridge | 72,729,433 | 1,329.1 MiB | Exceeds 512 MiB |
| Current export and experimental import-only omission of joint samples | 72,729,433 | 280.9 MiB | Complete |
| Experimental compact export and shipping bridge | 69,929,957 | 427.4 MiB | Complete |

1. In Creator's multi-performer USDZ export, bake each detected pose and
   reuse it across a gap. Author every detected frame and the first and last
   frame of each hidden interval at their original capture times. Before a
   slot's first detection, use its first detected pose as today. Retain one
   pose key per capture tick on the first slot for readers that derive the
   scene clock from animation keys. Preserve confidence, detection, visibility,
   the root-scale fallback used by RealityKit, and the shared Human layer.
   The package's default reader accepts the v1 and v2 scene schemas. MessScene
   opts into a preflight check for the separate compact pose sampling marker.
2. In ImportKit's private `MUSDPrepare` path, after baking the start pose,
   omit only the time samples for `SkelAnimation.translations`,
   `rotations`, and `scales` from the validation layer. Preserve the public
   layer reader's output, the existing validation limits, and all mesh,
   skinning, UV, and material checks.
   [Native preparation](../../../Native/Bridge/MessUSDNative.cpp)
   [Public and internal layer readers](../../../Sources/MessUSDZImportKit/USDLayerReader.swift)

The compact archive experiment used the existing LISA export as its input.
Of 216,864 performer-frame slots, 191,503 were hidden. Removing both joint
channels at 187,350 interior frames where the pose was constant preserved
all 624 skinned parts, 48 animated rigs, 624 materials, and 12 decoded images
in the package import. The shared Human layer, textures, and audio matched
the original byte for byte. ImportKit's rig byte count fell from 360.7 MiB to
54.8 MiB. On all 4,518 capture ticks, the original and compact archives gave
the same sample time and visibility across all 48 rigs. Every visible joint
matrix matched exactly. The maximum absolute matrix-element difference while
hidden was 0.0000153. These comparisons used the experimental bridge to read
both archives. The shipping bridge also imported the compact archive on its own.

The priority playback consumers are Creator/RealityKit and MessScene.
BodyMeshProvider can receive its app-level check during its update.

## Further reductions if validation remains a bottleneck

1. **Add a compact payload to `MUSDPrepare`.** Derive it from the composed
   stage. Preserve the full stage for pose baking and retain the existing
   `flattenedText` behavior through `MUSDFlatten`. Keep the handoff internal to
   the package.
   [Native bridge](../../../Native/Bridge/MessUSDNative.cpp)
   [Swift bridge](../../../Sources/MessUSDZImportKit/USDLayerReader.swift)
2. **Pass the facts Swift needs to make the same decisions.** Omit the bulk
   fields listed above. Carry authored property presence, skinning and UV
   interpolation, and sampled-property presence where it drives mesh, transform,
   shader, or lens diagnostics. Compare the composed UV arrays in OpenUSD for the
   alternate-set check. Preserve authored visibility transitions, stage units and
   timing, hierarchy, material parameters and connections, camera lens values,
   Creator joint maps, provenance, and tagged face-region membership. Keep the
   source paths and dispositions of existing import issues.
   [Stage validator](../../../Sources/MessUSDZImportKit/USDStageReader.swift)
3. **Bound the handoff during construction.** Count the complete validation
   payload against `maximumStageBytes` as the bridge builds it. Use the
   existing explicit failure path when the payload exceeds the budget. Parse
   the returned bytes in Swift without copying the whole input into an array.
   Keep the source archive, prepared geometry, decoded payload, and texture
   checks in force.
   [Import limits](../../../Sources/MessUSDZImportKit/USDZImportLimits.swift)

## Verification and acceptance

- Rebuild the pinned arm64 native bridge, regenerate the XCFramework and
  `Native/versions.json`, and verify the source and artifact hashes. Run the
  focused package checks and build the macOS example and MessScene app.
  [Native rebuild procedure](../../../README.md#rebuilding-native-artifacts)
- Use focused fixtures to check that the same animated mesh, transform, shader,
  and lens properties produce the same issues. Verify matching and mismatched
  alternate UV sets, initially hidden performers, and explicit failure at the
  validation size limit. Exercise the existing pose, skeletal motion, material,
  region, and camera fixtures.
  [Importer tests](../../../Tests/MessUSDZImportKitTests/USDZImporterTests.swift)
- Import the exact LISA archive with the existing MessScene limits. Verify the
  starting pose, skeletal motion, performer visibility, and textured materials
  in playback. Re-export the same capture from Creator and compare its sampled
  poses and visibility on the capture clock, including disappearances and
  reappearances. Record the validation payload size and elapsed import time
  for each case. Completion requires the full import and playback check.
