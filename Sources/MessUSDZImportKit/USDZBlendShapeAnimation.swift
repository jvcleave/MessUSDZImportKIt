import Foundation
import simd

/// Validated Creator surfaces that need sparse deformation before skinning.
/// The host owns placement and visibility. Each sample is in skeleton space.
public struct USDZBlendShapeAnimation: Sendable
{
    public struct Surface: Sendable
    {
        public let id: String
        public let indices: [UInt32]
        public let uv: [SIMD2<Float>]
        public let rig: USDZSkeletalRig
        let skin: USDZMeshSkin
        let shapes: USDZBlendShapeTrack
    }

    @frozen public struct Vertex: Sendable
    {
        public let position: SIMD3<Float>
        public let normal: SIMD3<Float>
    }

    public struct Frame: Sendable
    {
        public let vertices: [Vertex]
        public let minimum: SIMD3<Float>
        public let maximum: SIMD3<Float>
    }

    public let surfaces: [Surface]

    /// Prepare off the main actor. Only the affected surfaces and their rigs are retained.
    public init?(_ result: USDZImportResult) throws
    {
        var surfaces = [Surface]()
        for node in result.nodes
        {
            for part in node.parts
            {
                guard let skin = part.skin, let shapes = skin.blendShapes else { continue }
                try Task.checkCancellation()
                guard node.parts.count == 1, case .nativeOrder = part.vertexCorrespondence,
                      let uv = part.geometry.textureCoordinates, uv.count == skin.positions.count,
                      let rig = result.skeletalRigs[skin.skeletonPath], rig.isValid,
                      skin.isValid(jointCount: rig.jointCount)
                else { throw USDZImportError.unsupportedContent("animated surface at " + node.sourcePath) }
                surfaces.append(Surface(id: node.sourcePath, indices: part.geometry.triangleIndices, uv: uv, rig: rig, skin: skin, shapes: shapes))
            }
        }
        guard !surfaces.isEmpty else { return nil }
        self.surfaces = surfaces
    }

    /// Results follow surface order. Sample absolute time so reverse seeks are independent.
    @concurrent public func sample(at time: TimeInterval) async throws -> [Frame]
    {
        try Task.checkCancellation()
        return try surfaces.map
        { surface in
            let palette = try surface.rig.jointMatrices(at: time)
            let normals = palette.map
            { matrix in
                simd_float3x3(
                    simd_make_float3(matrix.columns.0),
                    simd_make_float3(matrix.columns.1),
                    simd_make_float3(matrix.columns.2)
                ).inverse.transpose
            }
            let skin = surface.skin
            var points = skin.positions
            var directions = skin.normals
            try surface.shapes.apply(at: time, positions: &points, normals: &directions)
            var vertices = [Vertex]()
            vertices.reserveCapacity(points.count)
            var minimum = SIMD3<Float>(repeating: .infinity)
            var maximum = -minimum
            for index in points.indices
            {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                let start = index * skin.influencesPerVertex
                let point = SIMD4(points[index], 1)
                var position = SIMD4<Float>.zero
                var normal = SIMD3<Float>.zero
                for lane in start ..< (start + skin.influencesPerVertex)
                {
                    let influence = skin.influences[lane]
                    let joint = Int(influence.joint)
                    position += (palette[joint] * point) * influence.weight
                    normal += (normals[joint] * directions[index]) * influence.weight
                }
                let xyz = simd_make_float3(position)
                let direction = simd_normalize(normal)
                guard simd_length_squared(xyz).isFinite, simd_length_squared(direction).isFinite
                else
                {
                    throw USDZImportError.invalidGeometry(surface.id)
                }
                vertices.append(Vertex(position: xyz, normal: direction))
                minimum = simd_min(minimum, xyz)
                maximum = simd_max(maximum, xyz)
            }
            return Frame(vertices: vertices, minimum: minimum, maximum: maximum)
        }
    }
}
