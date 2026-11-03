import Foundation
import simd

/// Generates absent normals from each triangle without averaging coincident
/// vertices. Authored attributes stay attached to their original corners.
enum USDFlatMeshBuilder
{
    static func makeMesh(
        positions: [SIMD3<Float>],
        triangleIndices: [UInt32],
        textureCoordinates: [SIMD2<Float>]?,
        colors: [SIMD4<Float>]?,
        maximumVertexCount: Int,
        maximumDecodedBytes: Int,
        name: String
    ) throws -> USDZMesh
    {
        guard triangleIndices.count >= 3, triangleIndices.count.isMultiple(of: 3),
              triangleIndices.allSatisfy({ Int($0) < positions.count }),
              textureCoordinates.map({ $0.count == positions.count }) ?? true,
              colors.map({ $0.count == positions.count }) ?? true
        else { throw USDZImportError.invalidGeometry(name) }
        let bytesPerCorner = 36 + (textureCoordinates == nil ? 0 : 8) + (colors == nil ? 0 : 16)
        guard triangleIndices.count <= maximumVertexCount,
              triangleIndices.count <= maximumDecodedBytes / bytesPerCorner
        else { throw USDZImportError.capacityExceeded }

        var flatPositions: [SIMD3<Float>] = []
        var flatNormals: [SIMD3<Float>] = []
        var flatIndices: [UInt32] = []
        var flatCoordinates: [SIMD2<Float>]? = textureCoordinates == nil ? nil : []
        var flatColors: [SIMD4<Float>]? = colors == nil ? nil : []
        flatPositions.reserveCapacity(triangleIndices.count)
        flatNormals.reserveCapacity(triangleIndices.count)
        flatIndices.reserveCapacity(triangleIndices.count)
        flatCoordinates?.reserveCapacity(triangleIndices.count)
        flatColors?.reserveCapacity(triangleIndices.count)
        for triangleOffset in stride(from: 0, to: triangleIndices.count, by: 3)
        {
            if triangleOffset.isMultiple(of: 1024) { try Task.checkCancellation() }
            // Double precision keeps small valid faces usable without an
            // arbitrary area threshold or cancellation between opposite faces.
            let first = SIMD3<Double>(positions[Int(triangleIndices[triangleOffset])])
            let second = SIMD3<Double>(positions[Int(triangleIndices[triangleOffset + 1])])
            let third = SIMD3<Double>(positions[Int(triangleIndices[triangleOffset + 2])])
            let cross = simd_cross(second - first, third - first)
            let length = simd_length(cross)
            guard length.isFinite, length > 0 else { throw USDZImportError.invalidGeometry(name) }
            let normal = SIMD3<Float>(cross / length)
            for corner in triangleOffset ..< triangleOffset + 3
            {
                let sourceIndex = Int(triangleIndices[corner])
                flatIndices.append(UInt32(flatPositions.count))
                flatPositions.append(positions[sourceIndex])
                flatNormals.append(normal)
                if let textureCoordinates { flatCoordinates?.append(textureCoordinates[sourceIndex]) }
                if let colors { flatColors?.append(colors[sourceIndex]) }
            }
        }
        guard let mesh = USDZMesh(positions: flatPositions, normals: flatNormals, triangleIndices: flatIndices, textureCoordinates: flatCoordinates, colors: flatColors)
        else { throw USDZImportError.invalidGeometry(name) }
        return mesh
    }
}
