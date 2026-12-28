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
    /// Original vertex ordinals within this mesh node's native vertex table.
    public enum VertexCorrespondence: Sendable
    {
        case nativeOrder
        case remapped([UInt32])
    }

    public let vertexCorrespondence: VertexCorrespondence
    /// The native part name used in source diagnostics.
    public let name: String
    /// The USD mesh label, with an ordinal when several parts share that mesh.
    public let displayName: String
    /// An authored binding may point to unresolvedMaterials. Nil means no safe binding was established.
    public let materialPath: String?
    public let isDoubleSided: Bool
    /// Equal IDs within one result identify the same immutable bind mesh and
    /// vertex influences. Each skin still names its own skeleton.
    public internal(set) var sharedBindGeometryID: UUID?
    /// Start pose, or bind pose when sharedBindGeometryID is present.
    /// For skinned parts this is in the rig's skeleton
    /// space, and uses the clip or skeleton's world transform instead of the
    /// node transform.
    public let geometry: USDZMesh
    public let skin: USDZMeshSkin?
    public let regions: [USDZMeshRegion]

    /// Compacts one selection into an independently editable part. Source
    /// vertex channels and bind weights retain their correspondence.
    public func selectingTriangles(_ ordinals: [Int], displayName: String) throws -> Self
    {
        guard !ordinals.isEmpty, ordinals.count <= geometry.triangleIndices.count / 3
        else { throw USDZImportError.invalidGeometry(name) }
        var sourceVertices: [Int] = []
        var selectedIndices: [UInt32] = []
        var remap: [UInt32: UInt32] = [:]
        selectedIndices.reserveCapacity(ordinals.count * 3)
        for (index, ordinal) in ordinals.enumerated()
        {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard (0 ..< geometry.triangleIndices.count / 3).contains(ordinal)
            else { throw USDZImportError.invalidGeometry(name) }
            let first = ordinal * 3
            for sourceIndex in geometry.triangleIndices[first ..< first + 3]
            {
                if let index = remap[sourceIndex] { selectedIndices.append(index) }
                else
                {
                    let index = UInt32(sourceVertices.count)
                    remap[sourceIndex] = index
                    sourceVertices.append(Int(sourceIndex))
                    selectedIndices.append(index)
                }
            }
        }

        guard let selectedGeometry = USDZMesh(
            positions: sourceVertices.map { geometry.positions[$0] },
            normals: sourceVertices.map { geometry.normals[$0] },
            triangleIndices: selectedIndices,
            textureCoordinates: geometry.textureCoordinates.map { values in sourceVertices.map { values[$0] } },
            colors: geometry.colors.map { values in sourceVertices.map { values[$0] } }
        )
        else { throw USDZImportError.invalidGeometry(name) }

        let selectedSkin: USDZMeshSkin?
        if let skin
        {
            guard skin.blendShapes == nil else { throw USDZImportError.unsupportedContent("partial blend shape mesh") }
            let lanes = skin.influencesPerVertex
            guard skin.positions.count == geometry.vertexCount, skin.normals.count == geometry.vertexCount,
                  (1 ... 32).contains(lanes), skin.influences.count == geometry.vertexCount * lanes
            else { throw USDZImportError.invalidGeometry(name) }
            var influences: [USDZMeshSkin.Influence] = []
            influences.reserveCapacity(sourceVertices.count * lanes)
            for (ordinal, index) in sourceVertices.enumerated()
            {
                if ordinal.isMultiple(of: 1024) { try Task.checkCancellation() }
                let start = index * lanes
                influences.append(contentsOf: skin.influences[start ..< start + lanes])
            }
            selectedSkin = USDZMeshSkin(
                skeletonPath: skin.skeletonPath,
                positions: sourceVertices.map { skin.positions[$0] },
                normals: sourceVertices.map { skin.normals[$0] },
                influencesPerVertex: lanes,
                influences: influences
            )
        }
        else { selectedSkin = nil }
        try Task.checkCancellation()
        let correspondence: VertexCorrespondence
        switch vertexCorrespondence
        {
            case .nativeOrder: correspondence = .remapped(sourceVertices.map(UInt32.init))
            case let .remapped(ordinal): correspondence = .remapped(sourceVertices.map { ordinal[$0] })
        }
        return Self(
            vertexCorrespondence: correspondence,
            name: name,
            displayName: displayName,
            materialPath: materialPath,
            isDoubleSided: isDoubleSided,
            geometry: selectedGeometry,
            skin: selectedSkin,
            regions: []
        )
    }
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
    /// Source interpretation for texture bindings that specify `auto`.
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
    /// The requested root member, if the stage has export metadata and the member exists.
    public let exportMemberData: Data?
    public let sourceMetadata: USDZSourceMetadata
    public let nodes: [USDZNode]
    public let cameras: [USDZCamera]
    public let skeletons: [String: USDZSkeleton]
    public let skeletalRigs: [String: USDZSkeletalRig]
    public let materials: [USDZMaterial]
    public let unresolvedMaterials: [USDZUnresolvedMaterial]
    public let issues: [USDZImportIssue]
    public let regionIssues: [USDZRegionIssue]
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
    case requiresMocapSceneReexport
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
            case .requiresMocapSceneReexport: return "This MOCAP SCENE uses an older export format. Re-export it from MessCharacterCreator."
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
    let vertexCorrespondence: USDZMeshPart.VertexCorrespondence
    let name: String
    let materialName: String?
    let geometry: USDZMesh
    let skin: USDZMeshSkin?
    let frozenRegionMatches: Bool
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
