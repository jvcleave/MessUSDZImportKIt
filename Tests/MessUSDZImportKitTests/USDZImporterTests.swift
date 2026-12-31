import Foundation
@testable import MessUSDZImportKit
import MessUSDZMocapTestSupport
import simd
import Testing

actor FixtureFiles: USDZFileAccess
{
    private let replacementData: Data?
    private(set) var lastDirectory: URL?

    init(replacementData: Data? = nil)
    {
        self.replacementData = replacementData
    }

    func withTemporaryDirectory<Result: Sendable>(_ operation: @Sendable (URL) async throws -> Result) async throws -> Result
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("USDZFixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        lastDirectory = directory
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await operation(directory)
    }

    func readData(_ url: URL, maximumBytes: Int) throws -> Data
    {
        try Task.checkCancellation()
        let data = try replacementData ?? Data(contentsOf: url)
        guard data.count <= maximumBytes else { throw USDZImportError.capacityExceeded }
        return data
    }
}

struct USDZImporterTests
{
    @Test func readsTwoDancerReferenceArchive() async throws
    {
        let archive = try await TwoDancerFixture.referenceArchive()
        let playback = try await TwoDancerFixture.sampledPlayback(of: archive)
        #expect(playback == TwoDancerFixture.expected)
    }

    @Test func projectsOnlyCapturePlaybackFields() async throws
    {
        let archive = try await TwoDancerFixture.referenceArchive()
        try await FixtureFiles().withTemporaryDirectory
        { directory in
            let url = directory.appendingPathComponent("tracks.usdz")
            try archive.write(to: url)
            #expect(try await USDLayerReader.playbackKind(sourceURL: url) == .captureScene)
            let bytes = try await USDLayerReader.captureMetadata(sourceURL: url, maximumBytes: 4096)
            let layer = String(decoding: bytes, as: UTF8.self)
            #expect(layer.contains("mocap:trackID = 9007199254740993"))
            #expect(layer.contains("2: None"))
            #expect(layer.contains("timeCodesPerSecond = 4"))
            #expect(!layer.contains("SkelAnimation"))
            #expect(!layer.contains("def Mesh"))
            await #expect(throws: USDZImportError.self)
            {
                try await USDLayerReader.captureMetadata(sourceURL: url, maximumBytes: bytes.count - 1)
            }
        }
    }

    @Test func stagePrimBudgetCountsOpenAncestorsAndAcceptsExactLimit() async throws
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("USDZPrimBudget-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("stage.usda")
        try Data("""
        #usda 1.0
        (metersPerUnit = 1
        upAxis = "Y")
        def Xform "Root" {
            def Xform "Child" {
            }
        }
        """.utf8).write(to: source)
        let reader = USDStageReader()
        let geometry = directory.appendingPathComponent("pose.usdc")
        do
        {
            _ = try await reader.read(sourceURL: source, geometryURL: geometry, limits: USDZImportLimits(maximumStagePrims: 1))
            Issue.record("The child must count while its parent is still being parsed")
        }
        catch USDZImportError.capacityExceeded {}
        _ = try await reader.read(sourceURL: source, geometryURL: geometry, limits: USDZImportLimits(maximumStagePrims: 2))
    }

    @Test(arguments: [(1, false), (2, false), (2, true)])
    func importsInitiallyAbsentMocapSlotWithBlockedConfidence(version: Int, compact: Bool) async throws
    {
        let namespace = version == 1 ? "comotion" : "mocap"
        let layer = """
        #usda 1.0
        (
            defaultPrim = "MocapScene"
            metersPerUnit = 1
            upAxis = "Y"
            startTimeCode = 0
            endTimeCode = 24
            timeCodesPerSecond = 30
        )
        def Xform "MocapScene" (
            customData = {
                int mocapSceneVersion = \(version)
                \(compact ? "int mocapPoseSamplingVersion = 1" : "")
            }
        )
        {
            def SkelRoot "Mesh_01"
            {
                custom int \(namespace):bodySlot = 1
                \(compact ? "custom uint64 mocap:trackID = None" : "")
                custom bool \(namespace):hasDetection.timeSamples = { 0: false, 2: true, 23: false }
                custom float \(namespace):confidence.timeSamples = { 0: None, 2: 0.9, 23: None }
                token visibility.timeSamples = { 0: "invisible", 2: "inherited", 23: "invisible" }
                def Skeleton "Rig" (prepend apiSchemas = ["SkelBindingAPI"])
                {
                    uniform token[] joints = ["root"]
                    uniform matrix4d[] bindTransforms = [((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,0,1))]
                    uniform matrix4d[] restTransforms = [((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,0,1))]
                    rel skel:animationSource = </MocapScene/Mesh_01/Rig/Motion>
                    def SkelAnimation "Motion"
                    {
                        uniform token[] joints = ["root"]
                        float3[] translations.timeSamples = { 0: [(0,0,0)], 2: [(1,0,0)], 24: [(2,0,0)] }
                        quatf[] rotations = [(1,0,0,0)]
                        half3[] scales.timeSamples = { 0: [(0,0,0)], 1: [(0,0,0)], 2: [(1,1,1)], 22: [(1,1,1)], 23: [(0,0,0)], 24: [(0,0,0)] }
                    }
                }
                def Mesh "Body" (prepend apiSchemas = ["SkelBindingAPI"])
                {
                    uniform token subdivisionScheme = "none"
                    point3f[] points = [(0,0,0), (1,0,0), (0,1,0)]
                    int[] faceVertexCounts = [3]
                    int[] faceVertexIndices = [0,1,2]
                    normal3f[] normals = [(0,0,1), (0,0,1), (0,0,1)] (interpolation = "vertex")
                    int[] primvars:skel:jointIndices = [0,0,0] (interpolation = "vertex"
                        elementSize = 1)
                    float[] primvars:skel:jointWeights = [1,1,1] (interpolation = "vertex"
                        elementSize = 1)
                    rel skel:skeleton = </MocapScene/Mesh_01/Rig>
                }
            }
        }
        """
        let files = FixtureFiles()
        try await files.withTemporaryDirectory
        { directory in
            let url = directory.appendingPathComponent("MocapScene.usdz")
            try USDZLayerArchive.write(layer: layer, images: [], workspace: directory, destination: url)
            if !compact
            {
                let strict = USDZImporter(fileAccess: files, requiresCompactMocapScenes: true)
                do
                {
                    _ = try await strict.importFile(url)
                    Issue.record("Expected the earlier Creator export to require re-export")
                }
                catch let failure as USDZImportFailure
                {
                    #expect(failure.stage == .stage)
                    guard case .requiresMocapSceneReexport = failure.reason else { throw failure }
                }
            }
            let importer = USDZImporter(fileAccess: files, requiresCompactMocapScenes: compact)
            let result = try await importer.importFile(url, includeSkeletalAnimation: true)
            let rig = try #require(result.skeletalRigs["/MocapScene/Mesh_01/Rig"])
            let visibility = try #require(rig.visibility)
            #expect(visibility.trackID == nil)
            let clock = try #require(USDZMocapFrameClock(rigs: result.skeletalRigs.values))
            // Frame 2 makes the slot visible and moves its root. A render tick
            // between capture frames must sample both from the same side of the cut.
            let before = clock.sampleTime(at: 1.5 / 30)
            let after = clock.sampleTime(at: 2.5 / 30)
            #expect(!visibility.isVisible(at: before))
            #expect(visibility.isVisible(at: after))
            #expect(clock.sampleTime(at: (2.0 / 30).nextDown) == before)
            #expect(clock.sampleTime(at: 2 / 30) == after)
            #expect(try rig.jointMatrices(at: before) == rig.jointMatrices(at: 1 / 30))
            #expect(try rig.jointMatrices(at: after) == rig.jointMatrices(at: 2 / 30))
            #expect(rig.rootTranslation(at: after) == SIMD3(1, 0, 0))
            #expect(!visibility.isVisible(at: 0))
            #expect(!visibility.isVisible(at: (2.0 / 30).nextDown))
            #expect(visibility.isVisible(at: 2 / 30))
            #expect(visibility.isVisible(at: (23.0 / 30).nextDown))
            #expect(!visibility.isVisible(at: 23 / 30))
            #expect(try abs(simd_determinant(rig.jointMatrices(at: 0)[0]) - 1) < 0.0001)
            #expect(result.nodes.first { $0.sourcePath == "/MocapScene/Mesh_01" }?.isEnabled == true)
            let staticResult = try await importer.importFile(url)
            #expect(staticResult.nodes.first { $0.sourcePath == "/MocapScene/Mesh_01" }?.isEnabled == false)
        }
    }

    @Test func subsetBindingsStayWithTheirMeshAncestors() async throws
    {
        try await FixtureFiles().withTemporaryDirectory
        { directory in
            let source = directory.appendingPathComponent("bindings.usda")
            try Data("""
            #usda 1.0
            def Xform "City"
            {
                rel material:binding = </Base>
                def Mesh "Tower"
                {
                    uniform token subdivisionScheme = "none"
                    def GeomSubset "Roof"
                    {
                        rel material:binding = </Roof>
                    }
                    def Scope "Facade"
                    {
                        rel material:binding = </Glass>
                        def GeomSubset "Windows" {}
                    }
                }
                def Mesh "Tower2"
                {
                    uniform token subdivisionScheme = "none"
                    def GeomSubset "Other" {}
                }
            }
            def Material "Base" {}
            def Material "Roof" {}
            def Material "Glass" {}
            """.utf8).write(to: source)
            let stage = try await USDStageReader().read(sourceURL: source, geometryURL: directory.appendingPathComponent("geometry.usdc"), limits: .standard)
            #expect(stage.meshes["/City/Tower"]?.materialPaths == ["/Base", "/Glass", "/Roof"])
            #expect(stage.meshes["/City/Tower2"]?.materialPaths == ["/Base"])
        }
    }

    @Test func readsQuotedMultilineMeshCreditsFromComposedLayer() async throws
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("USDZCredits-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("credits.usda")
        try Data(#"""
        #usda 1.0
        def Mesh "Fitted" (
            customData = {
                string[] attribution = ["Creator", 'Credit "A"', '''License
        The "Work" includes [surface] and (rig).
        End of notice.''']
            }
        )
        {
        }
        """#.utf8).write(to: source)
        let stage = try await USDStageReader().read(
            sourceURL: source,
            geometryURL: directory.appendingPathComponent("geometry.usdc"),
            limits: USDZImportLimits(),
            includeMappedSkeletons: true
        )
        #expect(stage.meshAttributions["/Fitted"] == ["Creator", "Credit \"A\"", "License\nThe \"Work\" includes [surface] and (rig).\nEnd of notice."])
    }

    @Test func readsSignedJointMapFromComposedSkeletonMetadata() async throws
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("USDZJointMap-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("stage.usda")
        try Data("""
        #usda 1.0
        def SkelRoot "Human"
        {
            def Skeleton "Rig" (
                customData = {
                    dictionary unrelated = {
                        dictionary coMotionJointMap = {
                            int version = 99
                            int[] sourceIndices = [10]
                        }
                    }
                    dictionary coMotionJointMap = {
                        int version = 1
                        int[] sourceIndices = [-1, 0, 16]
                    }
                }
            )
            {
                uniform token[] joints = ["root", "root/pelvis", "root/pelvis/shoulder"]
            }
        }
        """.utf8).write(to: source)
        let stage = try await USDStageReader().read(
            sourceURL: source,
            geometryURL: directory.appendingPathComponent("pose.usdc"),
            limits: .standard,
            includeMappedSkeletons: true
        )
        let map = try #require(stage.jointMaps["/Human/Rig"])
        #expect(map.version == 1)
        #expect(map.sourceIndices == [-1, 0, 16])
    }

    @Test func compactMaterialSelectionRetainsNativeVertexOrdinals() throws
    {
        let geometry = try #require(USDZMesh(
            positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0)],
            normals: Array(repeating: SIMD3(0, 0, 1), count: 4),
            triangleIndices: [0, 1, 2, 1, 3, 2],
            textureCoordinates: nil
        ))
        let offsets: [SIMD4<Float>] = [
            SIMD4(1, 0, 0, 0), .zero,
            SIMD4(2, 0, 0, 2), SIMD4(0, 1, 0, 0),
            SIMD4(3, 0, 0, 3), SIMD4(1, 0, 0, 0),
        ]
        let track = try USDZBlendShapeTrack(
            keys: [
                .init(time: 0, targets: [.init(start: 0, count: 1, weight: 1)]),
                .init(time: 1, targets: [.init(start: 1, count: 2, weight: 0.5)]),
                .init(time: 2, targets: [.init(start: 1, count: 2, weight: 1)]),
            ],
            offsets: offsets.withUnsafeBytes { Data($0) },
            minimumVertexCount: 4
        )
        let part = USDZMeshPart(
            vertexCorrespondence: .remapped([8, 2, 3, 5]),
            name: "Panel",
            displayName: "Panel",
            materialPath: nil,
            isDoubleSided: false,
            geometry: geometry,
            skin: USDZMeshSkin(
                skeletonPath: "/Human/Rig",
                positions: geometry.positions,
                normals: geometry.normals,
                influencesPerVertex: 1,
                influences: Array(repeating: .init(joint: 0, weight: 1), count: 4),
                blendShapes: track
            ),
            regions: []
        )
        let material = try part.selectingTriangles([1], displayName: "Right")
        guard case let .remapped(ids) = material.vertexCorrespondence
        else
        {
            Issue.record("Expected the compact material selection to carry source ordinals")
            return
        }
        #expect(ids == [2, 5, 3])
        #expect(material.geometry.positions == [geometry.positions[1], geometry.positions[3], geometry.positions[2]])
        let selection = try #require(material.skin?.blendShapes)
        #expect(selection.sample(at: 0).isEmpty)
        #expect(selection.offsets.count == 64)
        for time in [0.5, 1, 1.5, 2, 0]
        {
            var positions = geometry.positions, normals = geometry.normals
            try track.apply(at: time, positions: &positions, normals: &normals)
            var compact = material.geometry.positions, compactNormals = material.geometry.normals
            try selection.apply(at: time, positions: &compact, normals: &compactNormals)
            #expect(compact == [1, 3, 2].map { positions[$0] })
            #expect(compactNormals == [1, 3, 2].map { normals[$0] })
        }
    }

    @Test func generatesFlatNormalsForSmallOpposingFacesAndPreservesCornerAttributes() throws
    {
        let positions: [SIMD3<Float>] = [.zero, SIMD3(0.0001, 0, 0), SIMD3(0, 0.0001, 0), SIMD3(0, -0.0001, 0)]
        let coordinates: [SIMD2<Float>] = [.zero, SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)]
        let colors: [SIMD4<Float>] = [SIMD4(1, 0, 0, 1), SIMD4(0, 1, 0, 0.5), SIMD4(0, 0, 1, 0.25), SIMD4(1, 1, 1, 0)]
        let indices: [UInt32] = [0, 1, 2, 0, 1, 3]
        let mesh = try USDFlatMeshBuilder.makeMesh(positions: positions, triangleIndices: indices, textureCoordinates: coordinates, colors: colors, maximumVertexCount: 6, maximumDecodedBytes: 360, name: "Opposing faces")
        #expect(mesh.normals == [SIMD3(0, 0, 1), SIMD3(0, 0, 1), SIMD3(0, 0, 1), SIMD3(0, 0, -1), SIMD3(0, 0, -1), SIMD3(0, 0, -1)])
        #expect(mesh.triangleIndices == [0, 1, 2, 3, 4, 5])
        #expect(mesh.positions == indices.map { positions[Int($0)] })
        #expect(mesh.textureCoordinates == indices.map { coordinates[Int($0)] })
        #expect(mesh.colors == indices.map { colors[Int($0)] })
    }

    @Test func flatNormalsRejectDegenerateFacesAndBoundExpandedVertices() throws
    {
        let positions: [SIMD3<Float>] = [.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0)]
        do
        {
            _ = try USDFlatMeshBuilder.makeMesh(positions: positions, triangleIndices: [0, 1, 0], textureCoordinates: nil, colors: nil, maximumVertexCount: 3, maximumDecodedBytes: 108, name: "Degenerate face")
            Issue.record("A zero-area face has no geometric normal")
        }
        catch let error as USDZImportError
        {
            guard case .invalidGeometry = error else { throw error }
        }
        do
        {
            _ = try USDFlatMeshBuilder.makeMesh(positions: positions, triangleIndices: [0, 1, 2, 0, 2, 1], textureCoordinates: nil, colors: nil, maximumVertexCount: 5, maximumDecodedBytes: 216, name: "Expanded faces")
            Issue.record("Generated corner vertices must respect the mesh admission limit")
        }
        catch let error as USDZImportError
        {
            guard case .capacityExceeded = error else { throw error }
        }
    }

    @Test func resolvesEmbeddedImagesWithRedundantPathSeparators() async throws
    {
        let source = try #require(Bundle.module.url(forResource: "map-appearance", withExtension: "usdz", subdirectory: "Fixtures"))
        let url = URL(fileURLWithPath: source.deletingLastPathComponent().path + "//" + source.lastPathComponent)
        let result = try await USDZImporter(fileAccess: FixtureFiles(), limits: .maps).importFile(url)
        #expect(result.completeness == .complete && !result.images.isEmpty)
    }

    @Test func exportMemberIsBoundedAndIndependentOfTextureLoading() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "map-appearance", withExtension: "usdz", subdirectory: "Fixtures"))
        func read(_ name: String, limit: Int) async throws -> Data?
        {
            let request = USDZExportMember(name: name, maximumBytes: limit)
            let importer = USDZImporter(fileAccess: FixtureFiles(), limits: .maps, exportMember: request)
            return try await importer.importFile(url, loadTextureImages: false).exportMemberData
        }
        let member = try #require(try await read("model1.usda", limit: 2297))
        #expect(member.count == 2297 && member.starts(with: Data("#usda".utf8)))
        #expect(try await read("absent.usda", limit: 1) == nil)
        do
        {
            _ = try await read("model1.usda", limit: 2296)
            Issue.record("Oversized member admitted")
        }
        catch let failure as USDZImportFailure
        {
            guard case .capacityExceeded = failure.reason else { throw failure }
        }
    }

    @Test func preservesExportedMapColorsOpacityUnlitAndSampler() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "map-appearance", withExtension: "usdz", subdirectory: "Fixtures"))
        let result = try await USDZImporter(fileAccess: FixtureFiles(), limits: .maps).importFile(url)
        #expect(result.completeness == .complete && result.triangleCount == 2)
        let material = try #require(result.materials.first)
        #expect(material.isUnlit && material.usesVertexColors && material.usesVertexOpacity)
        #expect(material.baseColor == .zero && material.emission == SIMD3<Float>(repeating: 1))
        #expect(material.sourceColorFactor == SIMD4<Float>(0.8, 0.6, 0.4, 0.7))
        let binding = try #require(material.maps["emissiveColor"])
        #expect(binding.wrap == "repeat" && binding.wrapT == "mirror" && binding.generatesMipmaps == false)
        #expect(binding.scale == SIMD4<Float>(0.8, 0.6, 0.4, 0.7) && binding.scalesVertexColors)
        let mesh = try #require(result.nodes.flatMap(\.parts).first?.geometry)
        let colors = try #require(mesh.colors)
        #expect(Set(colors) == Set([SIMD4<Float>(0.25, 0.5, 0.5, 0.75)]))
        #expect(result.images[binding.archivePath]?.rgba8Data.count == 6 * 4 * 4)
        let metadata = try #require(result.exportMetadataJSON)
        let object = try #require(JSONSerialization.jsonObject(with: metadata) as? [String: Any])
        #expect(object["formatVersion"] as? Int == 1 && object["sourceTriangleCount"] as? Int == 2)

        for limits in [USDZImportLimits(maximumSourceBytes: 100), USDZImportLimits(maximumDecodedBytes: 300), USDZImportLimits(maximumVerticesPerMesh: 3), USDZImportLimits(maximumTextureDimension: 4), USDZImportLimits(maximumIndicesPerPart: 3), USDZImportLimits(maximumStagePrims: 1)]
        {
            do
            {
                _ = try await USDZImporter(fileAccess: FixtureFiles(), limits: limits).importFile(url)
                Issue.record("Map admission must fail instead of substituting materials or dropping geometry")
            }
            catch let failure as USDZImportFailure
            {
                guard case .capacityExceeded = failure.reason else { Issue.record("Expected capacity failure: \(failure.reason)"); continue }
            }
        }
    }

    @Test func preservesSpecularColorsAndConvertsGlossinessReaderMath() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "specular", withExtension: "usdz", subdirectory: "Fixtures"))
        let result = try await USDZImporter(fileAccess: FixtureFiles()).importFile(url)
        #expect(result.completeness == .complete)
        let constant = try #require(result.materials.first { $0.name == "ConstantSpecular" })
        #expect(constant.specularColor == SIMD3<Float>(0.16, 0.04, 0.01))
        #expect(constant.metallic == 0)
        #expect(constant.roughness == 0.25)
        let textured = try #require(result.materials.first { $0.name == "TexturedSpecular" })
        #expect(textured.specularColor == SIMD3<Float>(repeating: 1))
        let gloss = try #require(textured.maps["roughness"])
        #expect(gloss.scale == SIMD4<Float>(-0.5, -0.5, -0.5, -1))
        #expect(gloss.bias == SIMD4<Float>(0.9, 0.9, 0.9, 1))
        #expect(gloss.channel == "r")
        #expect(textured.maps["specularColor"]?.channel == "rgb")
        #expect(result.images["sample.png"]?.rgba8Data == Data([64, 128, 192, 255]))
        let metallic = try #require(result.materials.first { $0.name == "Metallic" })
        #expect(metallic.specularColor == nil)
        #expect(metallic.metallic == 0.7)
    }

    @Test func bakesStartPoseWithoutChangingSourceOrKeepingWorkspace() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "posed-skinning", withExtension: "usdz", subdirectory: "Fixtures"))
        let original = try Data(contentsOf: url)
        let files = FixtureFiles()
        let result = try await USDZImporter(fileAccess: files).importFile(url)
        #expect(result.triangleCount == 2)
        #expect(result.sourceMetadata.sampleTime == 1)
        #expect(result.issues.contains { $0.sourcePath == "/Root/InvalidWeights" && $0.disposition == .meshSkipped })
        #expect(result.issues.contains { $0.sourcePath == "/Root/InvalidAnimation" && $0.disposition == .meshSkipped })
        #expect(result.issues.contains { $0.sourcePath == "/Root/Weighted" && $0.disposition == .sceneContentSkipped })
        let weighted = try #require(result.nodes.first { $0.sourcePath == "/Root/Weighted" })
        let rigid = try #require(result.nodes.first { $0.sourcePath == "/Root/Rigid" })
        func worldTransform(_ node: USDZNode) -> simd_float4x4
        {
            if let parentID = node.parentID, let parent = result.nodes.first(where: { $0.id == parentID })
            { return worldTransform(parent) * node.localTransform }
            return node.localTransform
        }
        // Independently computed: rotate 90 degrees about Y, translate 3 in
        // skeleton space, then add Rig's 2 and Root's 5; finally scale by 0.5.
        for (node, expected) in [
            (weighted, [SIMD3<Float>(2.5, 2.5, 0), SIMD3<Float>(2.5, 2.5, -0.5), SIMD3<Float>(2.5, 3, 0)]),
            (rigid, [SIMD3<Float>(3.5, 2.5, 0), SIMD3<Float>(3.5, 2.5, -0.5), SIMD3<Float>(3.5, 3, 0)]),
        ]
        {
            let part = try #require(node.parts.first)
            #expect(part.materialPath == "/Root/Blue")
            let transform = worldTransform(node)
            let positions = part.geometry.positions.map
            { position in
                let world = transform * SIMD4<Float>(position, 1)
                return SIMD3<Float>(world.x, world.y, world.z)
            }
            #expect(positions.count == expected.count)
            #expect(expected.allSatisfy { point in positions.contains { simd_distance($0, point) < 0.0001 } })
        }
        let part = try #require(weighted.parts.first)
        #expect(part.geometry.normals.allSatisfy { simd_distance($0, SIMD3<Float>(1, 0, 0)) < 0.0001 })
        let coordinates = try #require(part.geometry.textureCoordinates)
        let transform = worldTransform(weighted)
        for (point, uv) in [
            (SIMD3<Float>(2.5, 2.5, 0), SIMD2<Float>(0, 0)),
            (SIMD3<Float>(2.5, 2.5, -0.5), SIMD2<Float>(1, 0)),
            (SIMD3<Float>(2.5, 3, 0), SIMD2<Float>(0, 1)),
        ]
        {
            let index = try #require(part.geometry.positions.firstIndex
            { position in
                let world = transform * SIMD4<Float>(position, 1)
                return simd_distance(SIMD3<Float>(world.x, world.y, world.z), point) < 0.0001
            })
            #expect(coordinates[index] == uv)
        }
        #expect(try Data(contentsOf: url) == original)
        let directory = try #require(await files.lastDirectory)
        #expect(FileManager.default.fileExists(atPath: directory.path) == false)
    }

    @Test
    func interpolatesDisjointShapeTargetsAndRejectsInvalidRanges() throws
    {
        let values: [SIMD4<Float>] = [
            SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0),
            SIMD4(0, 0, 2, 2), SIMD4(1, 0, 0, 0),
        ]
        let data = values.withUnsafeBytes { Data($0) }
        let track = try USDZBlendShapeTrack(
            keys: [
                .init(time: 0, targets: [.init(start: 0, count: 1, weight: 1)]),
                .init(time: 2, targets: [.init(start: 1, count: 1, weight: 1)]),
            ],
            offsets: data,
            minimumVertexCount: 3
        )
        var points = [SIMD3<Float>](repeating: .zero, count: 3)
        var normals = points
        try track.apply(at: 0.5, positions: &points, normals: &normals)
        #expect(points == [SIMD3(0.75, 0, 0), .zero, SIMD3(0, 0, 0.5)])
        #expect(normals == [SIMD3(0, 0.75, 0), .zero, SIMD3(0.25, 0, 0)])
        #expect(throws: USDZImportError.self)
        {
            try USDZBlendShapeTrack(keys: track.keys, offsets: data, minimumVertexCount: 2)
        }
        #expect(throws: USDZImportError.self)
        {
            let invalid = USDZBlendShapeTrack.Target(start: Int.max, count: 1, weight: 1)
            return try USDZBlendShapeTrack(keys: [.init(time: 0, targets: [invalid])], offsets: data, minimumVertexCount: 3)
        }
    }

    @Test
    func blendsAnchorsAndResidualThroughReopenAndSeek() throws
    {
        let values: [SIMD4<Float>] = [
            SIMD4(2, 0, 0, 0), .zero, SIMD4(0, 4, 0, 0), .zero, SIMD4(0, 0, 1, 0), SIMD4(0, 1, 0, 0),
        ]
        let data = values.withUnsafeBytes { Data($0) }
        let targets: [USDZBlendShapeTrack.Target] = [
            .init(start: 0, count: 1, weight: 0.25),
            .init(start: 1, count: 1, weight: 0.75),
            .init(start: 2, count: 1, weight: 1),
        ]
        let initial = USDZBlendShapeTrack.Key(time: 0, targets: [])
        let track = try USDZBlendShapeTrack(
            keys: [initial, .init(time: 1, targets: targets)],
            offsets: data,
            minimumVertexCount: 1
        )
        let reopened = try JSONDecoder().decode(USDZBlendShapeTrack.self, from: JSONEncoder().encode(track))
        var points = [SIMD3<Float>.zero]
        var normals = points
        try reopened.apply(at: 0.5, positions: &points, normals: &normals)
        #expect(points == [SIMD3(0.25, 1.5, 0.5)])
        #expect(normals == [SIMD3(0, 0.5, 0)])
        #expect(throws: USDZImportError.self)
        {
            try USDZBlendShapeTrack(keys: [.init(time: 0, targets: targets + targets)], offsets: data, minimumVertexCount: 1)
        }
    }

    @Test
    func rejectsOverlappingTargetRangesEvenWhenTheirSizesAddUp() throws
    {
        let values: [SIMD4<Float>] = [
            .zero, .zero, SIMD4(0, 0, 0, 1), .zero, SIMD4(0, 0, 0, .nan), .zero,
        ]
        let data = values.withUnsafeBytes { Data($0) }
        let keys: [USDZBlendShapeTrack.Key] = [
            .init(time: 0, targets: [.init(start: 0, count: 2, weight: 1)]),
            .init(time: 1, targets: [.init(start: 1, count: 1, weight: 1)]),
        ]
        #expect(throws: USDZImportError.self)
        {
            try USDZBlendShapeTrack(keys: keys, offsets: data, minimumVertexCount: 2)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MESS_SEATED_USDZ"] != nil))
    func retainsCreatorSeatedPanels() async throws
    {
        struct Sample: Decodable
        {
            let id: String
            let seconds: Double
            let positions: [SIMD3<Float>]
            let normals: [SIMD3<Float>]
        }

        let directory = try #require(ProcessInfo.processInfo.environment["MESS_SEATED_USDZ"])
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        let source = folder.appending(path: "Seated.usdz")
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: folder.appending(path: "Creator.json")))
        let reader = USDZImporter(fileAccess: FixtureFiles(), limits: .maps)
        let result = try await reader.importFile(source, includeSkeletalAnimation: true, includeMappedSkeletons: true)
        #expect(result.issues.isEmpty)
        let rig = try #require(result.skeletalRigs["/Human/Rig"])
        #expect(!samples.isEmpty)
        for sample in samples
        {
            let suffix = sample.id.replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: ".", with: "_")
            let node = try #require(result.nodes.first { $0.sourcePath.hasSuffix(suffix) })
            let skin = try #require(node.parts.first?.skin)
            let shapes = try #require(skin.blendShapes)
            var points = skin.positions
            var normals = skin.normals
            try shapes.apply(at: sample.seconds, positions: &points, normals: &normals)
            let matrices = try rig.jointMatrices(at: sample.seconds)
            try #require(points.count == sample.positions.count && normals.count == sample.normals.count)
            var distance: Float = 0
            var normalError: Float = 0
            for i in points.indices
            {
                var p = SIMD4<Float>.zero
                var n = SIMD4<Float>.zero
                let start = i * skin.influencesPerVertex
                for link in skin.influences[start ..< start + skin.influencesPerVertex] where link.weight > 0
                {
                    let matrix = matrices[Int(link.joint)]
                    p += matrix * SIMD4(points[i], 1) * link.weight
                    n += matrix * SIMD4(normals[i], 0) * link.weight
                }
                distance = max(distance, simd_distance(simd_make_float3(p), sample.positions[i]))
                normalError = max(normalError, simd_distance(simd_normalize(simd_make_float3(n)), sample.normals[i]))
            }
            #expect(distance < 0.00001)
            #expect(normalError < 0.0001)
        }
    }

    @Test func retainsAuthoredSkeletalMotionWithBindGeometry() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "posed-skinning", withExtension: "usdz", subdirectory: "Fixtures"))
        var limits = USDZImportLimits.standard
        let publicLayer = try await USDLayerReader.flattenedText(sourceURL: url, maximumBytes: limits.maximumStageBytes)
        #expect(String(decoding: publicLayer, as: UTF8.self).contains("translations.timeSamples"))
        // Only private validation can fit this budget. Playback still needs both translation keys.
        limits.maximumStageBytes = publicLayer.count - 1
        let result = try await USDZImporter(fileAccess: FixtureFiles(), limits: limits).importFile(url, includeSkeletalAnimation: true)
        let weighted = try #require(result.nodes.first { $0.sourcePath == "/Root/Weighted" }?.parts.first)
        let skin = try #require(weighted.skin)
        let rig = try #require(result.skeletalRigs[skin.skeletonPath])
        #expect(USDZMocapFrameClock(rigs: result.skeletalRigs.values) == nil)
        let origin = try #require(skin.positions.firstIndex(of: .zero))
        let start = rig.worldTransform * SIMD4(weighted.geometry.positions[origin], 1)
        #expect(simd_distance(start, SIMD4<Float>(2.5, 2.5, 0, 1)) < 0.0001)
        #expect(rig.duration == 1)
        let midpoint = try #require(rig.jointMatrices(at: 0.5).first)
        let world: SIMD4<Float> = rig.worldTransform * (midpoint * SIMD4(skin.positions[origin], 1))
        #expect(simd_distance(world, SIMD4<Float>(9.25, 2.5, 0, 1)) < 0.0001)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        for packed in [false, true]
        {
            encoder.userInfo[USDZSkeletalRig.encodePackedSamples] = packed
            let data = try encoder.encode(rig)
            let restored = try PropertyListDecoder().decode(USDZSkeletalRig.self, from: data)
            let references = restored.jointReferences
            let local = try restored.localJointTransforms(at: 0.5)
            let palette = try rig.jointMatrices(at: 0.5)
            #expect(try restored.jointMatrices(at: 0.5) == palette)
            #expect(references.count == rig.jointCount)
            #expect(local.count == rig.jointCount)
            var global: [simd_float4x4] = []
            for (index, joint) in references.enumerated()
            {
                let parent = joint.parent.map { global[$0] } ?? matrix_identity_float4x4
                global.append(parent * local[index])
                #expect(global[index] * joint.inverseBindTransform == palette[index])
                #expect(joint.localReferenceTransform == rig.joints[index].restTransform.matrix)
            }
            #expect(throws: USDZImportError.self) { try restored.localJointTransforms(at: .nan) }
            var fields = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            var translations = try #require(fields["translations"] as? [String: Any])
            #expect((translations["valuesLE"] is Data) == packed)
            if packed
            {
                translations["valuesLE"] = Data([0])
                fields["translations"] = translations
                let truncated = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
                #expect(throws: USDZImportError.self) { try PropertyListDecoder().decode(USDZSkeletalRig.self, from: truncated) }
            }
        }
        #expect(result.issues.contains { $0.sourcePath == "/Root/Weighted" } == false)
        #expect(result.nodes.first { $0.sourcePath == "/Root/Rigid" }?.parts.first?.skin == nil)
    }

    @Test func cancellationAfterBakingRemovesPreparedGeometry() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "posed-skinning", withExtension: "usdz", subdirectory: "Fixtures"))
        let files = FixtureFiles()
        let task = Task
        {
            try await USDZImporter(fileAccess: files).importFile(url)
            { stage in
                if stage == .geometry { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do
        {
            _ = try await task.value
            Issue.record("Cancellation after baking must not publish a model")
        }
        catch is CancellationError {}
        let directory = try #require(await files.lastDirectory)
        #expect(FileManager.default.fileExists(atPath: directory.path) == false)
    }

    @Test(arguments: [1, 2, 3, 4])
    func preservesOptionalFaceRegionsInBinaryArchive(_ scenario: Int) async throws
    {
        let version = scenario == 2 ? 9 : 1
        let ordinal = scenario == 3 ? 2 : 1
        let digest = scenario == 4 ? String(repeating: "0", count: 64) : "f6519a72bd5e1da82035b3cd1f61f2c8b64d5457b859468add894912c66ef84a"
        let layer = """
        #usda 1.0
        (
            defaultPrim = "Human"
            metersPerUnit = 1
            upAxis = "Y"
        )
        def Xform "Human"
        {
            def Mesh "body" (
                prepend apiSchemas = ["MaterialBindingAPI"]
                customData = {
                    dictionary creator = {
                        int regionVersion = \(version)
                        int triangleCount = 2
                        string triangleSHA256 = "\(digest)"
                    }
                }
            )
            {
                uniform token subdivisionScheme = "none"
                int[] faceVertexCounts = [3, 3]
                int[] faceVertexIndices = [0, 1, 2, 0, 2, 3]
                point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)]
                normal3f[] normals = [(0, 0, 1), (0, 0, 1), (0, 0, 1), (0, 0, 1)] (
                    interpolation = "vertex"
                )
                texCoord2f[] primvars:st = [(0, 0), (1, 0), (1, 1), (0, 1)] (
                    interpolation = "vertex"
                )
                rel material:binding = </Human/Base>
                def GeomSubset "Face" (
                    displayName = "Face"
                    customData = {
                        dictionary creator = {
                            string regionID = "skin.face"
                        }
                    }
                )
                {
                    uniform token elementType = "face"
                    uniform token familyName = "creatorRegions"
                    int[] indices = [\(ordinal)]
                }
            }
            def Material "Base"
            {
                token outputs:surface.connect = </Human/Base/Preview.outputs:surface>
                def Shader "Preview"
                {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor = (0.38, 0.24, 0.12)
                    token outputs:surface
                }
            }
        }
        """
        let files = FixtureFiles()
        try await files.withTemporaryDirectory
        { directory in
            let url = directory.appendingPathComponent("Human.usdz")
            try USDZLayerArchive.write(layer: layer, images: [], workspace: directory, destination: url)
            let result = try await USDZImporter(fileAccess: files).importFile(url)
            let body = try #require(result.nodes.first { $0.sourcePath == "/Human/body" })
            #expect(body.parts.count == 1)
            let part = try #require(body.parts.first)
            #expect(part.materialPath == "/Human/Base")
            #expect(part.geometry.triangleIndices.count == 6)
            if scenario == 1
            {
                let face = try #require(part.regions.first)
                #expect(part.regions.count == 1)
                #expect(face.id == "skin.face")
                #expect(face.displayName == "Face")
                #expect(face.triangleOrdinals == [1])
                #expect(result.regionIssues.isEmpty)
            }
            else
            {
                #expect(part.regions.isEmpty)
                let reason: USDZRegionIssue.Reason
                switch scenario
                {
                    case 2: reason = .unsupportedVersion
                    case 3: reason = .invalidMembership
                    default: reason = .unmatchedTopology
                }
                #expect(result.regionIssues.map(\.reason) == [reason])
            }
        }
    }

    @Test func normalizesAuthoredUnitsAndAxis() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "triangle", withExtension: "usdz", subdirectory: "Fixtures"))
        let result = try await USDZImporter(fileAccess: FixtureFiles()).importFile(url)
        #expect(result.completeness == .complete)
        #expect(result.triangleCount == 1)
        #expect(abs(result.bounds.maximum.x - 1) < 0.0001)
        #expect(abs(result.bounds.minimum.z + 2) < 0.0001)
        #expect(result.materials.first?.baseColor == SIMD3<Float>(0.8, 0.1, 0.1))
    }

    @Test func partialImportPreservesGeometryAndReportsRecoverableLosses() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "mixed", withExtension: "usdz", subdirectory: "Fixtures"))
        let result = try await USDZImporter(fileAccess: FixtureFiles()).importFile(url)
        #expect(result.completeness == .partial)
        #expect(result.triangleCount == 3)
        let parts = result.nodes.flatMap(\.parts)
        let doubleSided = try #require(parts.first { $0.materialPath == "/Root/Materials/Red" })
        #expect(doubleSided.isDoubleSided)
        #expect(parts.contains { $0.materialPath == "/Root/Materials/Coat" })
        #expect(result.unresolvedMaterials.contains { $0.path == "/Root/Materials/Coat" })
        #expect(result.issues.contains { $0.stage == .textures && $0.sourcePath == "/Root/Materials/Broken" && $0.disposition == .materialUnresolved })
        #expect(Set(result.materials.map(\.path)).isDisjoint(with: Set(result.unresolvedMaterials.map(\.path))))
        #expect(result.issues.contains { $0.sourcePath == "/Root/Skinned" && $0.disposition == .meshSkipped })
        #expect(result.issues.contains { $0.stage == .geometry && $0.sourcePath == "/Root/BadNormals" && $0.disposition == .meshSkipped })
        #expect(result.issues.contains { $0.sourcePath == "/Root" && $0.disposition == .sceneContentSkipped })
        #expect(abs(result.bounds.minimum.x - 10) < 0.0001)
        #expect(abs(result.bounds.maximum.x - 15) < 0.0001)
        let nodeIDs = Set(result.nodes.map(\.id))
        #expect(result.nodes.compactMap(\.parentID).allSatisfy { nodeIDs.contains($0) })
    }

    @Test func readsMocapCameraWithoutMeshAtComposedWorldPose() async throws
    {
        let layer = """
        #usda 1.0
        (
            defaultPrim = "MocapScene"
            upAxis = "Y"
            metersPerUnit = 0.5
        )
        def Xform "MocapScene" {
            double3 xformOp:translate = (2, 4, 6)
            float xformOp:rotateY = 90
            uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:rotateY"]
            def Camera "SourceCamera" {
                float focalLength = 50
                float horizontalAperture = 200
                float verticalAperture = 100
                float2 clippingRange = (0.02, 100)
                custom int2 mocap:sourceResolution = (800, 400)
                double3 xformOp:translate = (0, 0, 4)
                uniform token[] xformOpOrder = ["xformOp:translate"]
            }
        }
        """
        try await FixtureFiles().withTemporaryDirectory
        { directory in
            let url = directory.appending(path: "Camera.usdz")
            try USDZLayerArchive.write(layer: layer, images: [], workspace: directory, destination: url)
            let (camera, resolution) = try await USDLayerReader.mocapSourceCamera(sourceURL: url)
            #expect(resolution == SIMD2(800, 400))
            #expect(simd_length(camera.worldTransform.columns.3 - SIMD4(3, 2, 3, 1)) < 0.0001)
            #expect(simd_length(camera.worldTransform.columns.2 - SIMD4(1, 0, 0, 0)) < 0.0001)
            guard case let .perspective(fov) = camera.projection else { Issue.record("Expected perspective"); return }
            #expect(abs(fov - 90) < 0.0001)
            #expect(camera.aspectRatio == 2 && camera.nearClipMeters == 0.01 && camera.farClipMeters == 50)

            let missing = directory.appending(path: "Missing.usda")
            try layer.replacingOccurrences(of: "SourceCamera", with: "AnotherCamera").write(to: missing, atomically: true, encoding: .utf8)
            await #expect(throws: USDZImportError.self) { try await USDLayerReader.mocapSourceCamera(sourceURL: missing) }
        }
    }

    @Test func retainsCameraPoseAndLensInBinarySkinnedArchive() async throws
    {
        let fixture = try #require(Bundle.module.url(forResource: "posed-skinning", withExtension: "usda", subdirectory: "Fixtures"))
        var layer = try String(contentsOf: fixture, encoding: .utf8)
        let closingBrace = try #require(layer.lastIndex(of: "}"))
        layer.insert(contentsOf: """
            def Camera "SourceCamera" (displayName = "Source Camera")
            {
                float focalLength = 50
                float horizontalAperture = 200
                float verticalAperture = 100
                float2 clippingRange = (0.02, 100)
                double3 xformOp:translate = (2, 3, 4)
                uniform token[] xformOpOrder = ["xformOp:translate"]
            }
            def Camera "OffCenter"
            {
                float horizontalApertureOffset = 2
            }

        """, at: closingBrace)
        let authoredLayer = layer
        let files = FixtureFiles()
        try await files.withTemporaryDirectory
        { directory in
            let url = directory.appendingPathComponent("Human.usdz")
            try USDZLayerArchive.write(layer: authoredLayer, images: [], workspace: directory, destination: url)
            let result = try await USDZImporter(fileAccess: files).importFile(url, includeSkeletalAnimation: true, includeCameras: true)
            #expect(result.cameras.map(\.path) == ["/Root/SourceCamera"])
            let camera = try #require(result.cameras.first)
            #expect(camera.name == "Source Camera")
            #expect(camera.worldTransform.columns.3 == SIMD4<Float>(1, 4, 2, 1))
            guard case let .perspective(verticalFieldOfView) = camera.projection
            else
            {
                Issue.record("The source camera should be perspective")
                return
            }
            #expect(abs(verticalFieldOfView - 90) < 0.0001)
            #expect(camera.aspectRatio == 2)
            #expect(camera.nearClipMeters == 0.01)
            #expect(camera.farClipMeters == 50)
            #expect(result.issues.contains { $0.sourcePath == camera.path } == false)
            #expect(result.issues.contains { $0.sourcePath == "/Root/OffCenter" && $0.disposition == .sceneContentSkipped })
        }
    }

    @Test func texturePixelOmissionRetainsBindingsWithoutDecodingCorruptImage() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "mixed", withExtension: "usdz", subdirectory: "Fixtures"))
        let result = try await USDZImporter(fileAccess: FixtureFiles()).importFile(url, loadTextureImages: false)
        #expect(result.images.isEmpty)
        let material = try #require(result.materials.first { $0.path == "/Root/Materials/Broken" })
        #expect(material.maps["diffuseColor"]?.archivePath == "textures/broken.png")
        #expect(result.nodes.flatMap(\.parts).contains { $0.materialPath == material.path })
        #expect(result.issues.contains { $0.stage == .textures } == false)
        #expect(result.issues.contains { $0.sourcePath == "/Root/Skinned" && $0.disposition == .meshSkipped })
    }

    @Test func noUsableGeometryFailsAndRetainsIssues() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "all-skinned", withExtension: "usdz", subdirectory: "Fixtures"))
        do
        {
            _ = try await USDZImporter(fileAccess: FixtureFiles()).importFile(url)
            Issue.record("An import with no usable geometry must fail")
        }
        catch let failure as USDZImportFailure
        {
            guard case .emptyGeometry = failure.reason
            else { Issue.record("Unexpected reason: \(failure.reason)"); return }
            #expect(failure.issues.contains { $0.sourcePath == "/Root/Skinned" && $0.disposition == .meshSkipped })
        }
    }

    @Test func corruptArchiveReportsReadingFailure() async throws
    {
        do
        {
            _ = try await USDZImporter(fileAccess: FixtureFiles(replacementData: Data("invalid archive".utf8))).importFile(URL(fileURLWithPath: "/corrupt.usdz"))
            Issue.record("Corrupt archives must fail")
        }
        catch let failure as USDZImportFailure
        {
            #expect(failure.stage == .reading)
            guard case .invalidArchive = failure.reason
            else { Issue.record("Unexpected reason: \(failure.reason)"); return }
        }
    }

    @Test func cancellationRemainsCancellation() async throws
    {
        let url = try #require(Bundle.module.url(forResource: "triangle", withExtension: "usdz", subdirectory: "Fixtures"))
        let task = Task
        {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await USDZImporter(fileAccess: FixtureFiles()).importFile(url)
        }
        do
        {
            _ = try await task.value
            Issue.record("Cancelled imports must not publish success")
        }
        catch is CancellationError {}
    }
}
