import Foundation
@testable import MessUSDZImportKit
import Testing

private actor FixtureFiles: USDZFileAccess
{
    func readData(_ url: URL, maximumBytes: Int) throws -> Data
    {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url)
        guard data.count <= maximumBytes else { throw USDZImportError.capacityExceeded }
        return data
    }
}

struct USDZImporterTests
{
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
        actor CorruptFiles: USDZFileAccess
        {
            func readData(_: URL, maximumBytes _: Int) -> Data { Data("invalid archive".utf8) }
        }
        do
        {
            _ = try await USDZImporter(fileAccess: CorruptFiles()).importFile(URL(fileURLWithPath: "/corrupt.usdz"))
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
