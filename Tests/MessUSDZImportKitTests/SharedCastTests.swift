import Foundation
@testable import MessUSDZImportKit
import Testing

/// The large capture is a local regression input. No recording is distributed.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MESS_CREATOR_TRACKED_USDZ"] != nil))
func importsTrackedCastWithoutExpandingHuman() async throws
{
    let path = try #require(ProcessInfo.processInfo.environment["MESS_CREATOR_TRACKED_USDZ"])
    let importer = USDZImporter(fileAccess: FixtureFiles(), limits: .maps, requiresCompactMocapScenes: true, shareMocapGeometry: true)
    let result = try await importer.importFile(URL(fileURLWithPath: path), includeSkeletalAnimation: true, includeCameras: true)
    let parts = result.nodes.flatMap(\.parts)
    let rigs = result.skeletalRigs
    let clock = try #require(USDZMocapFrameClock(rigs: rigs.values))
    #expect(result.issues.isEmpty)
    #expect(result.cameras.map(\.path) == ["/MocapScene/SourceCamera"])
    #expect(Set(rigs.values.compactMap { $0.visibility?.trackID }).count == 131)
    #expect(Set(parts.compactMap { $0.skin?.skeletonPath }) == Set(rigs.keys))
    let shared = Dictionary(grouping: parts, by: \.sharedBindGeometryID)
    #expect(!shared.isEmpty)
    for (id, group) in shared
    {
        #expect(id != nil)
        #expect(group.count == rigs.count)
        #expect(Set(group.compactMap { $0.skin?.skeletonPath }) == Set(rigs.keys))
    }
    let visible = (0 ..< 2008).map
    { frame in
        let time = clock.sampleTime(at: Double(frame) / 25)
        return rigs.values.filter { $0.visibility?.isVisible(at: time) == true }.count
    }
    #expect(visible.first == 5)
    #expect(visible.max() == 23)
    let meshes = shared.values.compactMap(\.first)
    let bytes = meshes.reduce(0) { $0 + $1.geometry.byteCount + ($1.skin?.byteCount ?? 0) }
    let animation = rigs.values.reduce(0) { $0 + $1.byteCount }
    print("Surfaces \(parts.count), shared meshes \(meshes.count), geometry plus skin bytes \(bytes), rig bytes \(animation), peak frame \(visible.firstIndex(of: 23) ?? -1)")
}

@Test func sharesOnlyUnmodifiedHumanReferences() async throws
{
    let files = FixtureFiles()
    try await files.withTemporaryDirectory
    { directory in
        let identity = "((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,0,1))"
        let human = """
        #usda 1.0
        def SkelRoot "Human" {
            def Skeleton "Rig" (prepend apiSchemas = ["SkelBindingAPI"]) {
                uniform token[] joints = ["Root"]
                uniform matrix4d[] bindTransforms = [\(identity)]
                uniform matrix4d[] restTransforms = [\(identity)]
            }
            def Mesh "Body" (prepend apiSchemas = ["SkelBindingAPI"]) {
                uniform token subdivisionScheme = "none"
                point3f[] points = [(0,0,0),(1,0,0),(0,1,0)]
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0,1,2]
                normal3f[] normals = [(0,0,1),(0,0,1),(0,0,1)] (interpolation = "vertex")
                int[] primvars:skel:jointIndices = [0,0,0] (elementSize = 1; interpolation = "vertex")
                float[] primvars:skel:jointWeights = [1,1,1] (elementSize = 1; interpolation = "vertex")
                rel skel:skeleton = </Human/Rig>
            }
        }
        """
        try USDBinaryLayer.write(human, to: directory.appendingPathComponent("Human.usdc"))
        func slot(_ n: Int, edit: String = "") -> String
        {
            """
            def SkelRoot "Mesh_0\(n)" (prepend references = @Human.usdc@</Human>) {
                custom uint64 mocap:trackID = \(n)
                token visibility.timeSamples = {0: "inherited"}
                \(edit)
                over "Rig" {
                    rel skel:animationSource = </MocapScene/Mesh_0\(n)/Rig/Motion>
                    def SkelAnimation "Motion" {
                        uniform token[] joints = ["Root"]
                        float3[] translations.timeSamples = {0: [(0,0,0)], 1: [(\(n),0,0)]}
                        quatf[] rotations = [(1,0,0,0)]
                        half3[] scales = [(1,1,1)]
                    }
                }
            }
            """
        }
        for (index, edit) in ["", "over \"Body\" {\n uniform bool doubleSided = true\n }"].enumerated()
        {
            let scene = """
            #usda 1.0
            (
                defaultPrim = "MocapScene"
                startTimeCode = 0
                endTimeCode = 1
            )
            def Xform "MocapScene" (customData = {
                int mocapSceneVersion = 2
                int mocapPoseSamplingVersion = 1
            }) {
                \(slot(1))
                \(slot(2, edit: edit))
            }
            """
            let source = directory.appendingPathComponent("scene-\(index).usdc")
            try USDBinaryLayer.write(scene, to: source)
            let result = try await USDStageReader().read(
                sourceURL: source, geometryURL: directory.appendingPathComponent("pose-\(index).usdc"),
                limits: .standard, requiresCompactMocapScenes: true, includeSkeletalAnimation: true, shareMocapGeometry: true
            )
            #expect(result.sharedCast?.slotCount == (edit.isEmpty ? 2 : nil))
            #expect(result.meshes.count == (edit.isEmpty ? 1 : 2))
        }
    }
}
