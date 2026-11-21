import Foundation
import simd

public enum USDZSourceUpAxis: String, Sendable
{
    case x, y, z
}

public struct USDZSourceMetadata: Sendable
{
    public let metersPerUnit: Double
    public let upAxis: USDZSourceUpAxis
    public let sampleTime: TimeInterval
}

/// Bounds in meters in the normalized, right-handed Y-up coordinate system.
public struct USDZBounds: Sendable
{
    public let minimum: SIMD3<Float>
    public let maximum: SIMD3<Float>
}

/// CPU mesh data. Positions are in meters; UVs use the source's bottom-left origin.
public struct USDZMesh: Sendable
{
    public let positions: [SIMD3<Float>]
    public let normals: [SIMD3<Float>]
    public let triangleIndices: [UInt32]
    public let textureCoordinates: [SIMD2<Float>]?
    public let colors: [SIMD4<Float>]?
    public var vertexCount: Int { positions.count }
    var byteCount: Int { positions.count * 32 + triangleIndices.count * 4 + (textureCoordinates?.count ?? 0) * 8 + (colors?.count ?? 0) * 16 }

    init?(positions: [SIMD3<Float>], normals: [SIMD3<Float>], triangleIndices: [UInt32], textureCoordinates: [SIMD2<Float>]?, colors: [SIMD4<Float>]? = nil)
    {
        guard positions.count == normals.count,
              triangleIndices.allSatisfy({ Int($0) < positions.count }),
              textureCoordinates.map({ $0.count == positions.count }) ?? true,
              colors.map({ $0.count == positions.count && $0.allSatisfy { value in (0 ..< 4).allSatisfy { value[$0].isFinite && value[$0] >= 0 } } }) ?? true
        else { return nil }
        self.positions = positions
        self.normals = normals
        self.triangleIndices = triangleIndices
        self.textureCoordinates = textureCoordinates
        self.colors = colors
    }
}

public struct USDZMeshPart: Sendable
{
    /// The native part name used in source diagnostics.
    public let name: String
    /// The USD mesh label, with an ordinal when several parts share that mesh.
    public let displayName: String
    /// An authored binding may point to unresolvedMaterials. Nil means no safe binding was established.
    public let materialPath: String?
    public let isDoubleSided: Bool
    /// Start-pose geometry. For skinned parts this is in the rig's skeleton
    /// space, and uses the clip or skeleton's world transform instead of the
    /// node transform.
    public let geometry: USDZMesh
    public let skin: USDZMeshSkin?
}

public struct USDZNode: Identifiable, Sendable
{
    public let id: UUID
    public let parentID: UUID?
    public let name: String
    public let sourcePath: String
    public let attribution: [String]
    public let isEnabled: Bool
    public let localTransform: simd_float4x4
    public let parts: [USDZMeshPart]
}

public enum USDZImageColorSpace: String, Sendable
{
    case sRGB, raw
}

/// Straight-alpha RGBA8 pixels in top-left row order. Texture bindings carry authored color-space semantics.
public struct USDZImage: Sendable
{
    public let width: Int
    public let height: Int
    public let rgba8Data: Data
    public let colorSpace: USDZImageColorSpace
    /// Original archive image bytes for lossless host persistence.
    public let encodedData: Data
}

public enum USDZImportCompleteness: String, Sendable
{
    case complete, partial
}

public enum USDZImportIssueDisposition: String, Sendable
{
    case meshSkipped = "Mesh geometry skipped"
    case subtreeSkipped = "Subtree skipped"
    case sceneContentSkipped = "Scene feature not imported"
    case materialUnresolved = "Material unresolved"
}

public struct USDZImportIssue: Sendable
{
    public let stage: USDZImportStage
    public let sourcePath: String
    public let disposition: USDZImportIssueDisposition
    public let reason: USDZImportError
}

/// The authored material could not be represented faithfully. No substitute is supplied.
public struct USDZUnresolvedMaterial: Sendable
{
    public let path: String
    public let name: String
    public let reason: USDZImportError
}

/// CPU import values and an explicit ledger of skipped or unresolved content.
public struct USDZImportResult: Sendable
{
    public let sourceFileName: String
    /// The authored display name of the stage's default prim, when nonblank.
    public let defaultPrimDisplayName: String?
    public let title: String?
    public let author: String?
    public let license: String?
    public let exportMetadataJSON: Data?
    public let sourceMetadata: USDZSourceMetadata
    public let nodes: [USDZNode]
    public let cameras: [USDZCamera]
    public let skeletons: [String: USDZSkeleton]
    public let skeletalRigs: [String: USDZSkeletalRig]
    public let materials: [USDZMaterial]
    public let unresolvedMaterials: [USDZUnresolvedMaterial]
    public let issues: [USDZImportIssue]
    public var completeness: USDZImportCompleteness { issues.isEmpty ? .complete : .partial }
    public let images: [String: USDZImage]
    public let bounds: USDZBounds
    public let vertexCount: Int
    public let triangleCount: Int
}

public enum USDZImportStage: String, Sendable
{
    case reading = "Reading file"
    case stage = "Reading USD stage"
    case geometry = "Extracting geometry"
    case textures = "Decoding textures"
    case validating = "Validating model"
}

public struct USDZImportFailure: Error, LocalizedError, Sendable
{
    public let stage: USDZImportStage
    public let reason: USDZImportError
    public let issues: [USDZImportIssue]
    public var errorDescription: String? { reason.localizedDescription }
}

public enum USDZImportError: Error, LocalizedError, Sendable
{
    case unsupportedExtension
    case sourceUnavailable
    case invalidArchive
    case invalidSourceMetadata
    case emptyGeometry
    case nativeReaderFailure(String)
    case operationFailed(String)
    case unsupportedContent(String)
    case invalidGeometry(String)
    case invalidTransform(String)
    case invalidTexture(String)
    case capacityExceeded

    public var errorDescription: String?
    {
        switch self
        {
            case .unsupportedExtension: return "Import requires a local USDZ file."
            case .sourceUnavailable: return "The USDZ file could not be read."
            case .invalidArchive: return "The USDZ archive is corrupt or invalid."
            case .invalidSourceMetadata: return "The model has invalid source units or sample time."
            case .emptyGeometry: return "The model has no supported mesh geometry."
            case let .nativeReaderFailure(detail), let .operationFailed(detail): return detail
            case let .unsupportedContent(detail): return "Unsupported USD content: \(detail)"
            case let .invalidGeometry(name): return "Invalid mesh: \(name)"
            case let .invalidTransform(name): return "Invalid transform: \(name)"
            case let .invalidTexture(name): return "The texture could not be decoded: \(name)"
            case .capacityExceeded: return "The model exceeds the supported import capacity."
        }
    }
}

/// Host-owned I/O. The host keeps security-scoped access valid for the full import.
public protocol USDZFileAccess: Sendable
{
    func readData(_ url: URL, maximumBytes: Int) async throws -> Data
    /// Supplies an empty, writable directory for transient native geometry.
    /// Removes it after the operation returns or throws, including cancellation.
    func withTemporaryDirectory<Result: Sendable>(
        _ operation: @Sendable (URL) async throws -> Result
    ) async throws -> Result
}

struct USDNativeMeshPart: Sendable
{
    let name: String
    let materialName: String?
    let geometry: USDZMesh
    let skin: USDZMeshSkin?
}

struct USDNativeNode: Sendable
{
    let id: UUID
    let parentID: UUID?
    let name: String
    let nativePath: String
    let isEnabled: Bool
    let localTransform: simd_float4x4
    let parts: [USDNativeMeshPart]
}

struct USDGeometryExtraction: Sendable
{
    let sourceMetadata: USDZSourceMetadata
    let nodes: [USDNativeNode]
    let cameras: [USDZCamera]
    let skeletons: [String: USDZSkeleton]
    let skeletalRigs: [String: USDZSkeletalRig]
    let issues: [USDZImportIssue]
    let observedMeshPaths: Set<String>
    let bounds: USDZBounds
    let vertexCount: Int
    let triangleCount: Int
    let geometryByteCount: Int

    init(
        sourceMetadata: USDZSourceMetadata,
        nodes: [USDNativeNode],
        cameras: [USDZCamera],
        skeletons: [String: USDZSkeleton],
        skeletalRigs: [String: USDZSkeletalRig],
        issues: [USDZImportIssue],
        observedMeshPaths: Set<String>,
        minimum: SIMD3<Float>,
        maximum: SIMD3<Float>,
        vertexCount: Int,
        triangleCount: Int,
        geometryByteCount: Int
    )
    {
        self.sourceMetadata = sourceMetadata
        self.nodes = nodes
        self.cameras = cameras
        self.skeletons = skeletons
        self.skeletalRigs = skeletalRigs
        self.issues = issues
        self.observedMeshPaths = observedMeshPaths
        bounds = USDZBounds(minimum: minimum, maximum: maximum)
        self.vertexCount = vertexCount
        self.triangleCount = triangleCount
        self.geometryByteCount = geometryByteCount
    }
}
