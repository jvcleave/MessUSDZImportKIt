import CryptoKit
import Foundation
import simd

/// A named selection of triangle ordinals in one imported mesh part.
public struct USDZMeshRegion: Sendable
{
    public let id: String
    public let displayName: String
    public let triangleOrdinals: [Int]
}

/// Optional region data can be rejected independently of the mesh and its material.
public struct USDZRegionIssue: Sendable
{
    public enum Reason: Equatable, Sendable
    {
        case unsupportedVersion
        case invalidMembership
        case unmatchedTopology
    }

    public let sourcePath: String
    public let reason: Reason
}

struct USDMeshRegionPlan: Sendable
{
    let regions: [USDZMeshRegion]
    let triangleCount: Int
    let triangleSHA256: String

    func matches(_ geometry: USDZMesh, skin: USDZMeshSkin?) throws -> Bool
    {
        let positions = skin?.positions ?? geometry.positions
        guard positions.count == geometry.vertexCount, let coordinates = geometry.textureCoordinates else { return false }
        return try matches(positions: positions, coordinates: coordinates, indices: geometry.triangleIndices)
    }

    func matches(positions: [SIMD3<Float>], coordinates: [SIMD2<Float>], indices: [UInt32]) throws -> Bool
    {
        guard positions.count == coordinates.count, indices.count == triangleCount * 3,
              indices.allSatisfy({ Int($0) < positions.count })
        else { return false }
        var digest = SHA256()
        var bytes = Data()
        bytes.reserveCapacity(4096 * 20)
        for (ordinal, index) in indices.enumerated()
        {
            if ordinal.isMultiple(of: 4096) { try Task.checkCancellation() }
            let point = positions[Int(index)]
            let uv = coordinates[Int(index)]
            for value in [point.x, point.y, point.z, uv.x, uv.y]
            {
                var bits = (value == 0 ? 0 : value.bitPattern).littleEndian
                withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
            }
            if bytes.count >= 4096 * 20
            {
                digest.update(data: bytes)
                bytes.removeAll(keepingCapacity: true)
            }
        }
        digest.update(data: bytes)
        return digest.finalize().map { String(format: "%02x", $0) }.joined() == triangleSHA256
    }
}
