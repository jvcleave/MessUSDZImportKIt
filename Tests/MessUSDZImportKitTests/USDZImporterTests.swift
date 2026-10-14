import Foundation
@testable import MessUSDZImportKit
import simd
import Testing

private actor FixtureFiles: USDZFileAccess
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
