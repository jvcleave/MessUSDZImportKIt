# MessUSDZImportKit and MessUSDZArchiveKit consumer revisions

December 15, 2026. The 1.3.0 rollout adds sparse single-Human garment corrections to the importer. Archive packaging is unchanged.

## MessUSDZImportKit consumers

| Consumer | Target revision | Verification |
| --- | --- | --- |
| MessSceneApp via MessSceneKit | Exact 1.3.0 | Reopen an imported scene, evaluate bounds and compare Metal positions and normals against Creator. |
| MESS | Via the pinned MessSceneApp submodule | Resolve the shared workspace with the same release and build both macOS apps. |
| MessCharacterCreator | Exact 1.3.0 | Check the binary writer, authored motion and exported wardrobe. Refresh SwiftPM, Xcode and FaceFitProbe resolutions. |
| FabricPerformer | Exact 1.1.0 | Deliberately unchanged for this rollout. Its mapped skeleton importer does not participate in the new Scene playback path. |

The older consumer snapshot also listed a separate MessCharacterCreatorApp checkout. The active Creator app is in MessCharacterCreator. No separate legacy project is included in this rollout.

## MessUSDZArchiveKit consumers

`MessCharacterCreator` and `MessEarthKit` both declare exact version `0.1.0`. Their SwiftPM and Xcode lockfiles resolve it to `e2a7701`, which matches the release tag. The writer streams staged files into the archive as stored ZIP members, with the root layer first and member payloads aligned to 64 bytes. [ArchiveKit 0.1.0](https://github.com/jvcleave/MessUSDZArchiveKit/tree/0.1.0), [Creator manifest](https://github.com/jvcleave/MessCharacterCreator/blob/00b18a22c9a3b3d7f1761b4431f9103ea3b7db51/Package.swift#L13), [EarthKit manifest](https://github.com/jvcleave/MessEarthKit/blob/8aebf4aceaaaa4300d907f7ed91a2635983c4e70/Package.swift#L14)

EarthKit calls `USDZArchiveWriter` from its USDZ exporter and its static GLB-to-USDZ converter. [EarthUSDZExporter](https://github.com/jvcleave/MessEarthKit/blob/8aebf4aceaaaa4300d907f7ed91a2635983c4e70/Sources/MessEarthKit/API/EarthUSDZExporter.swift#L262-L265), [EarthStaticGLBUSDZConverter](https://github.com/jvcleave/MessEarthKit/blob/8aebf4aceaaaa4300d907f7ed91a2635983c4e70/Sources/MessEarthKit/API/EarthStaticGLBUSDZConverter.swift#L194-L196)

### Creator USDZ export flow

1. `CharacterUSDZEncoder` authors the USD scene for character, motion clip, and motion capture scene exports. [CharacterUSDZEncoder](https://github.com/jvcleave/MessCharacterCreator/blob/00b18a22c9a3b3d7f1761b4431f9103ea3b7db51/Sources/MessCharacterCreatorKit/Export/CharacterUSDZEncoder.swift#L21-L106)
2. `CharacterUSDZArchive` calls ImportKit’s `USDBinaryLayer.writeAsync(_:to:)` to serialize the authored scene to a binary `.usdc` root layer and an optional shared `Human.usdc` layer. [ImportKit binary layer API](https://github.com/jvcleave/MessUSDZImportKIt/blob/bd127665e1928682911cd8cde3ffe727cb906843/Sources/MessUSDZImportKit/USDBinaryLayer.swift#L9)
3. ArchiveKit’s `USDZArchiveWriter` packages the layers and textures into the final `.usdz`. When a motion capture export includes source audio, Creator adds it as `audio/Source.m4a`. [Archive assembly](https://github.com/jvcleave/MessCharacterCreator/blob/00b18a22c9a3b3d7f1761b4431f9103ea3b7db51/Sources/MessCharacterCreatorKit/Export/CharacterUSDZArchive.swift#L44-L60)
