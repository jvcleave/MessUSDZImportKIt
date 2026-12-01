import Foundation
import MessUSDZImportKit
import Testing

struct USDBinaryLayerTests
{
    @Test
    func writesCrateFromAsyncCodeWithBothEntryPoints() async throws
    {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let layer = "#usda 1.0\n(defaultPrim = \"Human\")\ndef Xform \"Human\" {}\n"
        let synchronousDestination = workspace.appendingPathComponent("Synchronous.usdc")
        try USDBinaryLayer.write(layer, to: synchronousDestination)
        #expect(try Data(contentsOf: synchronousDestination).starts(with: "PXR-USDC".utf8))

        let destination = workspace.appendingPathComponent("Human.usdc")
        try await USDBinaryLayer.writeAsync(layer, to: destination)
        let bytes = try Data(contentsOf: destination)
        #expect(bytes.starts(with: "PXR-USDC".utf8))
        await #expect(throws: USDZImportError.self) { try await USDBinaryLayer.writeAsync(layer, to: destination) }
        #expect(try Data(contentsOf: destination) == bytes)
    }
}
