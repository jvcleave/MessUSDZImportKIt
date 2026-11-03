# USDZ compatibility check

Checked against the user's local files after explicit partial import was added.
The biplane, AR-15 and Beetle were rechecked after start-pose baking was added.
The original assets are not copied into this repository. Completeness describes
retained CPU data; it does not imply support by a host renderer.

| File | Result | Retained mesh parts | Unresolved materials | Omitted requirements |
| --- | --- | ---: | ---: | --- |
| BeetleFusca_Version_1.usdz | Partial | 23 | 0 | Four animated transforms sampled at the start-time pose |
| Angelica.usdz | Complete | 5 | 0 | None; RGB specular materials and glossiness retained |
| Telephone.usdz | Complete | 8 | 0 | None; eight double-sided flags retained |
| Western_Electric_500_Vintage_Rotary_Telephone.usdz | Complete | 26 | 0 | None; 26 double-sided flags retained |
| AR-15_assault_rifle_FBX.usdz | Complete | 132 | 0 | None; compact validation export preserves geometry and all double-sided flags |
| robot.usdz | Previous check failed; baking not rechecked | 0 | — | Earlier importer skipped all 12 skinned meshes |
| toy_biplane_realistic.usdz | Partial | 14 | 1 | Baked start pose; rig/animation omitted, clearcoat unresolved, one mesh has zero-length normals |

Beetle retains its previous 70 nodes, 4 materials, 20 textures,
36,172 vertices and 39,935 triangles. Its partial classification now explicitly
reports transform animation that the original static importer did not preserve.

Angelica was rechecked on November 2, 2026. It retains 24 hierarchy nodes,
88,956 vertices, 134,710 triangles, all five materials and 11 textures, with no
import issues. Constant and textured RGB specular reflectance are retained;
authored glossiness becomes roughness using `1 - glossiness`. Four mesh parts
retain their double-sided flag. The original model is not copied into the repo.

Both telephone models preserve their double-sided mesh flags and their supported
materials/textures. Telephone has 51,224 vertices, 69,606 triangles and two textures.
Western Electric has 106,506 vertices, 182,444 triangles and six textures.

The AR-15 file retains 436 nodes, 877,729 vertices, 1,248,471 triangles and
12 materials, with no textures or import issues. Its 21.2 MB binary USD scene
previously expanded to 90,836,742 bytes of validation text and hit the 32 MiB
ceiling. Omitting unused default mesh geometry arrays reduces validation text
to 290,491 bytes. Model I/O still reads original geometry; no source, geometry
or decoded-payload limit was raised.

The biplane retains 29 hierarchy nodes, 52,694 vertices and 26,136 triangles.
OpenUSD produces a verified start-pose bake for all 15 meshes. The existing strict
geometry validator then rejects propeller mesh `pCylinder23`, whose baked normals
contain zero-length values; its issue identifies vertex 101 in Model I/O's split
vertex data. The other 14 meshes remain usable. Its one clearcoat material is
returned unresolved with the authored path/name; MessScene applies its approved
named standard-material policy. The original archive is preserved.

The independent saved pose fixture verifies vertex and rigid skinning, skeleton
and mesh coordinate-space compensation, source units/time, face-varying normals,
UV/material preservation, skipped invalid joint indices and malformed animation,
unchanged source bytes
and temporary-workspace cleanup after both success and post-bake cancellation.

A reported material issue is the first reason that material could not be faithfully
represented. Resolving it may reveal additional unsupported inputs. Independent
static meshes survive alongside skipped content, as verified by the saved mixed
fixture. Only surviving geometry contributes to output bounds and counts.

## Authored map delivery

The locally generated `map-appearance.usdz` fixture checks standard constant
texture tint, raw vertex RGBA, unlit intent, source material factors, independent
repeat/mirror axes, none-mip intent and embedded opaque export metadata. It
imports completely. Source/decoded/image/mesh/index budgets fail explicitly when
lowered below this fixture's requirements. These checks do not recheck any of
the private assets listed above or establish a whole-region memory guarantee.

A local optimized Chicago export with normals omitted was checked on November 2,
2026. Model I/O's normal generator produced zero vectors on valid faces, causing
five entire meshes to be skipped. Triangle-derived flat normals now retain all
731,782 triangles, with 2,195,346 corner vertices and no import issues. The source
is not included in the repository. A separate isolated MessScene lifecycle check
verified native import, thumbnail rendering, library publication/reload, source
copy and scene placement. Its 793,413,866-byte saved JSON follows the same
imported-model reload policy as GLB/Earth.

A second Chicago export with 41 models, authored normals, 11,937,599 vertices,
4,005,105 triangles and 3,375 textures imports completely using the larger map
profile documented above. Native import, thumbnail rendering, publication,
reload, source copy and scene placement were verified together. The source is
447,803,869 bytes. The initial host JSON payload was 3,261,679,574 bytes; its
Debug command took 506 seconds and reported maximum RSS 15,218,409,472 bytes.
The model-library binary/source-image codec retains all geometry and original
image bytes in 494,706,753 bytes of prepared payload. Its final Debug check took
200.48 seconds including compilation and reported maximum RSS 7,198,621,696
bytes. The retained original is additional disk storage. These are measured
checks, not general memory/runtime guarantees. The 3 GiB native returned-payload
budget excludes native scratch, host serialization and GPU resources. The source
is not bundled.
