# MessUSDZImportKit and MessUSDZArchiveKit consumer revisions

Local rollout as of November 30, 2026. `MessUSDZImportKit` reads USDZ and provides the OpenUSD bridge that Creator uses to write binary USD layers. Its sister package, `MessUSDZArchiveKit`, packages staged USD layers and assets into the final `.usdz` file.

## MessUSDZImportKit consumers

ImportKit `1.1.0` resolves to `bd127665e1928682911cd8cde3ffe727cb906843`. MessScene and MESS use that release commit through the MESS bundle’s local submodule. The two Creator projects and FabricPerformer declare exact version `1.1.0`. [ImportKit 1.1.0 release](https://github.com/jvcleave/MessUSDZImportKIt/releases/tag/1.1.0)

| Consumer | Importer revision | Dependency and verification |
| --- | --- | --- |
| MessScene via `MessSceneKit` | `bd12766` | The manifest uses `../../../../MessUSDZImportKit`. The local checkout and the staged MESS bundle gitlink point to the release commit. [MessSceneKit manifest](https://github.com/jvcleave/MessSceneApp/blob/dbbc7ac36463d07e9393e14aab04b8a749e049df/Packages/MessSceneKit/Package.swift#L39) |
| MessCharacterCreatorApp | `bd12766` | `Package.swift` declares exact `1.1.0`. The SwiftPM and Xcode lockfiles record the release revision. |
| MessCharacterCreator | `bd12766` | `Package.swift` declares exact `1.1.0`. The SwiftPM and Xcode lockfiles record the release revision. |
| JVC_FABRIC_PLUGINS via FabricPerformer | `bd12766` | `FabricPerformer.xcodeproj` declares exact `1.1.0`. The project and local Fabric workspace lockfiles record the release revision. |

The MESS app links the local `MessSceneKit` package, so it uses the same importer checkout as MessScene. [MESS app project](https://github.com/jvcleave/JVCDataMosh/blob/d7ae22e56102be774d8c14d1bfbe6ad736fabc3b/MessApp.xcodeproj/project.pbxproj#L1843-L1845)

EarthKit’s Swift package graph contains `MessGLBKit` and `MessUSDZArchiveKit`. EarthKit uses Apple’s Model I/O to write `.usdc` geometry layers and read geometry from its USDZ exports. [EarthKit lockfile](https://github.com/jvcleave/MessEarthKit/blob/8aebf4aceaaaa4300d907f7ed91a2635983c4e70/Package.resolved), [Geometry writer](https://github.com/jvcleave/MessEarthKit/blob/8aebf4aceaaaa4300d907f7ed91a2635983c4e70/Sources/MessEarthKit/Tiles/EarthUSDZGeometry.swift#L33), [Export reader](https://github.com/jvcleave/MessEarthKit/blob/8aebf4aceaaaa4300d907f7ed91a2635983c4e70/Sources/MessEarthKit/API/EarthUSDZExportReader.swift#L91)

For supported static GLB imports, MessScene calls EarthKit to write a USDZ and then calls ImportKit from `SceneCanonicalGLBImport` to read that archive. [MessScene conversion](https://github.com/jvcleave/MessSceneApp/blob/a49c3530c14cb9314ff4c99cc9d74fc8f5389720/Packages/MessSceneKit/Sources/MessSceneEditor/Models/SceneEarthCaptureModelImporter.swift#L314-L326), [MessScene import](https://github.com/jvcleave/MessSceneApp/blob/a49c3530c14cb9314ff4c99cc9d74fc8f5389720/Packages/MessSceneKit/Sources/MessSceneEditor/Models/SceneCanonicalGLBImport.swift#L18)

## MessUSDZArchiveKit consumers

`MessCharacterCreator` and `MessEarthKit` both declare exact version `0.1.0`. Their SwiftPM and Xcode lockfiles resolve it to `e2a7701`, which matches the release tag. The writer streams staged files into the archive as stored ZIP members, with the root layer first and member payloads aligned to 64 bytes. [ArchiveKit 0.1.0](https://github.com/jvcleave/MessUSDZArchiveKit/tree/0.1.0), [Creator manifest](https://github.com/jvcleave/MessCharacterCreator/blob/00b18a22c9a3b3d7f1761b4431f9103ea3b7db51/Package.swift#L13), [EarthKit manifest](https://github.com/jvcleave/MessEarthKit/blob/8aebf4aceaaaa4300d907f7ed91a2635983c4e70/Package.swift#L14)

EarthKit calls `USDZArchiveWriter` from its USDZ exporter and its static GLB-to-USDZ converter. [EarthUSDZExporter](https://github.com/jvcleave/MessEarthKit/blob/8aebf4aceaaaa4300d907f7ed91a2635983c4e70/Sources/MessEarthKit/API/EarthUSDZExporter.swift#L262-L265), [EarthStaticGLBUSDZConverter](https://github.com/jvcleave/MessEarthKit/blob/8aebf4aceaaaa4300d907f7ed91a2635983c4e70/Sources/MessEarthKit/API/EarthStaticGLBUSDZConverter.swift#L194-L196)

### Creator USDZ export flow

1. `CharacterUSDZEncoder` authors the USD scene for character, motion clip, and motion capture scene exports. [CharacterUSDZEncoder](https://github.com/jvcleave/MessCharacterCreator/blob/00b18a22c9a3b3d7f1761b4431f9103ea3b7db51/Sources/MessCharacterCreatorKit/Export/CharacterUSDZEncoder.swift#L21-L106)
2. `CharacterUSDZArchive` calls ImportKit’s `USDBinaryLayer.writeAsync(_:to:)` to serialize the authored scene to a binary `.usdc` root layer and an optional shared `Human.usdc` layer. [ImportKit binary layer API](https://github.com/jvcleave/MessUSDZImportKIt/blob/bd127665e1928682911cd8cde3ffe727cb906843/Sources/MessUSDZImportKit/USDBinaryLayer.swift#L9)
3. ArchiveKit’s `USDZArchiveWriter` packages the layers and textures into the final `.usdz`. When a motion capture export includes source audio, Creator adds it as `audio/Source.m4a`. [Archive assembly](https://github.com/jvcleave/MessCharacterCreator/blob/00b18a22c9a3b3d7f1761b4431f9103ea3b7db51/Sources/MessCharacterCreatorKit/Export/CharacterUSDZArchive.swift#L44-L60)
