import Foundation

/// Admission budgets for explicit source bytes and returned geometry/base pixels.
/// Native composition/Model I/O scratch and host GPU copies are additional work.
public struct USDZImportLimits: Equatable, Sendable
{
    public var maximumSourceBytes: Int
    public var maximumDecodedBytes: Int
    public var maximumVerticesPerMesh: Int
    public var maximumIndicesPerPart: Int
    public var maximumTextureDimension: Int
    public var maximumEncodedTextureBytes: Int
    public var maximumStageBytes: Int
    public var maximumGeometryFileBytes: Int
    public var maximumNodes: Int
    public var maximumStagePrims: Int

    public static let standard = Self()
    public static let maps = Self(
        maximumSourceBytes: 512 * 1024 * 1024,
        maximumDecodedBytes: 3 * 1024 * 1024 * 1024,
        maximumVerticesPerMesh: 2000000,
        maximumIndicesPerPart: 6000000,
        maximumTextureDimension: 8192,
        maximumEncodedTextureBytes: 128 * 1024 * 1024,
        maximumStageBytes: 512 * 1024 * 1024,
        maximumGeometryFileBytes: 512 * 1024 * 1024,
        maximumNodes: 100000,
        maximumStagePrims: 100000
    )

    public init(
        maximumSourceBytes: Int = 64 * 1024 * 1024,
        maximumDecodedBytes: Int = 256 * 1024 * 1024,
        maximumVerticesPerMesh: Int = 100000,
        maximumIndicesPerPart: Int = 600000,
        maximumTextureDimension: Int = 4096,
        maximumEncodedTextureBytes: Int = 32 * 1024 * 1024,
        maximumStageBytes: Int = 32 * 1024 * 1024,
        maximumGeometryFileBytes: Int = 256 * 1024 * 1024,
        maximumNodes: Int = 4096,
        maximumStagePrims: Int = 8192
    )
    {
        self.maximumSourceBytes = maximumSourceBytes; self.maximumDecodedBytes = maximumDecodedBytes
        self.maximumVerticesPerMesh = maximumVerticesPerMesh; self.maximumIndicesPerPart = maximumIndicesPerPart
        self.maximumTextureDimension = maximumTextureDimension; self.maximumEncodedTextureBytes = maximumEncodedTextureBytes
        self.maximumStageBytes = maximumStageBytes; self.maximumGeometryFileBytes = maximumGeometryFileBytes
        self.maximumNodes = maximumNodes
        self.maximumStagePrims = maximumStagePrims
    }

    var isValid: Bool
    {
        maximumSourceBytes > 0 && maximumDecodedBytes > 0 && maximumVerticesPerMesh >= 3
            && maximumVerticesPerMesh <= Int(UInt32.max) && maximumIndicesPerPart >= 3
            && maximumIndicesPerPart <= Int(UInt32.max) && maximumTextureDimension > 0
            && maximumTextureDimension <= 32768 && maximumEncodedTextureBytes > 0
            && maximumStageBytes > 0 && maximumGeometryFileBytes > 0 && maximumNodes > 0 && maximumStagePrims > 0
    }
}
