import Foundation
@testable import MessUSDZImportKit
import Testing

@Test func sparseTargetsStayOnTheirSceneRig() async throws
{
    func slot(_ name: String, _ first: String, _ last: String) -> String
    {
        let path = "/MocapScene/" + name
        let triangle = """
        uniform token subdivisionScheme = "none"
        int[] faceVertexCounts = [3]
        int[] faceVertexIndices = [0,1,2]
        point3f[] points = [(0,0,0),(1,0,0),(0,1,0)]
        normal3f[] normals = [(0,0,1),(0,0,1),(0,0,1)] (interpolation = "vertex")
        texCoord2f[] primvars:st = [(0,0),(1,0),(0,1)] (interpolation = "vertex")
        rel skel:skeleton = <\(path)/Rig>
        int[] primvars:skel:jointIndices = [0,0,0] (elementSize = 1; interpolation = "vertex")
        float[] primvars:skel:jointWeights = [1,1,1] (elementSize = 1; interpolation = "vertex")
        """
        let identity = "((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,0,1))"
        return """
        def SkelRoot "\(name)" {
            token visibility.timeSamples = {0: "inherited", 24: "inherited"}
            def Skeleton "Rig" (prepend apiSchemas = ["SkelBindingAPI"]) {
                uniform token[] joints = ["Root"]
                uniform matrix4d[] bindTransforms = [\(identity)]
                uniform matrix4d[] restTransforms = [\(identity)]
                rel skel:animationSource = <\(path)/Rig/Motion>
                def SkelAnimation "Motion" {
                    uniform token[] joints = ["Root"]
                    float3[] translations.timeSamples = {0: [(0,0,0)], 24: [(2,0,0)]}
                    quatf[] rotations = [(1,0,0,0)]
                    half3[] scales = [(1,1,1)]
                    uniform token[] blendShapes = ["up","down"]
                    float[] blendShapeWeights.timeSamples = {0: [\(first)], 24: [\(last)]}
                }
            }
            def Mesh "body" (prepend apiSchemas = ["SkelBindingAPI"]) {
                \(triangle)
            }
            def Mesh "head" (prepend apiSchemas = ["SkelBindingAPI"]) {
                \(triangle)
                uniform token[] skel:blendShapes = ["up","down"]
                rel skel:blendShapeTargets = [<\(path)/head/up>, <\(path)/head/down>]
                def BlendShape "up" {
                    uniform int[] pointIndices = [2]
                    uniform vector3f[] offsets = [(0,0.25,0)]
                    uniform vector3f[] normalOffsets = [(0,0,0)]
                }
                def BlendShape "down" {
                    uniform int[] pointIndices = [2]
                    uniform vector3f[] offsets = [(0,-0.25,0)]
                    uniform vector3f[] normalOffsets = [(0,0,0)]
                }
            }
        }
        """
    }
    let stage = """
    #usda 1.0
    (
        defaultPrim = "MocapScene"
        metersPerUnit = 1
        upAxis = "Y"
        startTimeCode = 0
        endTimeCode = 24
        timeCodesPerSecond = 24
    )
    def Xform "MocapScene" (customData = {int mocapSceneVersion = 2}) {
        \(slot("Mesh_01", "1,0", "0,1"))
        \(slot("Mesh_02", "0,1", "1,0"))
    }
    """
    let files = FixtureFiles()
    try await files.withTemporaryDirectory
    { folder in
        let url = folder.appending(path: "sample.usdz")
        try USDZLayerArchive.write(layer: stage, images: [], workspace: folder, destination: url)
        let result = try await USDZImporter(fileAccess: files).importFile(url, includeBlendShapeAnimation: true)
        let animation = try #require(try USDZBlendShapeAnimation(result))
        #expect(animation.surfaces.count == 2)
        for time in [0.0, 1.0, 0.5, 0.0]
        {
            let frames = try await animation.sample(at: time)
            for (surface, frame) in zip(animation.surfaces, frames)
            {
                let delta: Float = surface.id == "/MocapScene/Mesh_01/head" ? 0.25 : -0.25
                #expect(frame.vertices[2].position == SIMD3(Float(time * 2), 1 + delta * Float(1 - 2 * time), 0))
            }
        }
    }
}
