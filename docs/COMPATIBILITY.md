# USDZ compatibility check

Checked against the user's six local files after explicit partial import was added.
The original assets are not copied into this repository. Completeness describes
retained CPU data; it does not imply support by a host renderer.

| File | Result | Retained mesh parts | Unresolved materials | Omitted requirements |
| --- | --- | ---: | ---: | --- |
| BeetleFusca_Version_1.usdz | Partial | 23 | 0 | Four animated transforms sampled at the start-time pose |
| Angelica.usdz | Partial | 5 | 5 | Specular material workflow; geometry and double-sided flags retained |
| Telephone.usdz | Complete | 8 | 0 | None; eight double-sided flags retained |
| Western_Electric_500_Vintage_Rotary_Telephone.usdz | Complete | 26 | 0 | None; 26 double-sided flags retained |
| AR-15_assault_rifle_FBX.usdz | Complete | 132 | 0 | None; compact validation export preserves geometry and all double-sided flags |
| robot.usdz | Failed: no usable geometry | 0 | — | All 12 skinned meshes require pose baking; skeletal metadata reported |
| toy_biplane_realistic.usdz | Failed: no usable geometry | 0 | — | All 15 skinned meshes require pose baking; clearcoat and skeletal metadata reported |

Beetle retains its previous 70 nodes, 4 materials, 20 textures,
36,172 vertices and 39,935 triangles. Its partial classification now explicitly
reports transform animation that the original static importer did not preserve.

Angelica retains 24 hierarchy nodes, 88,956 vertices and 134,710 triangles.
Its five authored material bindings remain attached to the geometry and refer to
unresolved material descriptors. No substitute material or appearance is invented.

Both telephone models preserve their double-sided mesh flags and their supported
materials/textures. Telephone has 51,224 vertices, 69,606 triangles and two textures.
Western Electric has 106,506 vertices, 182,444 triangles and six textures.

The AR-15 file retains 436 nodes, 877,729 vertices, 1,248,471 triangles and
12 materials, with no textures or import issues. Its 21.2 MB binary USD scene
previously expanded to 90,836,742 bytes of validation text and hit the 32 MiB
ceiling. Omitting unused default mesh geometry arrays reduces validation text
to 290,491 bytes. Model I/O still reads original geometry; no source, geometry
or decoded-payload limit was raised.

Robot and biplane fail with `emptyGeometry` after collecting path-specific issues,
so the example can show why every mesh was skipped. The input files are not being
classified as corrupt; an animated/skinned mesh needs a baked pose or a separate
skinning implementation before it can safely become static geometry.

A reported material issue is the first reason that material could not be faithfully
represented. Resolving it may reveal additional unsupported inputs. Independent
static meshes survive alongside skipped content, as verified by the saved mixed
fixture. Only surviving geometry contributes to output bounds and counts.
