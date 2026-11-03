import Foundation
import MessUSDZImportKit

actor InspectFiles: USDZFileAccess
{
    func withTemporaryDirectory<Result: Sendable>(_ operation: @Sendable (URL) async throws -> Result) async throws -> Result
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("USDZPose-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await operation(directory)
    }

    func readData(_ url: URL, maximumBytes: Int) throws -> Data
    {
        guard let stream = InputStream(url: url) else { throw USDZImportError.sourceUnavailable }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true
        {
            try Task.checkCancellation()
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw USDZImportError.sourceUnavailable }
            if count == 0 { return data }
            guard count <= maximumBytes - data.count else { throw USDZImportError.capacityExceeded }
            data.append(buffer, count: count)
        }
    }
}

@main
struct USDZInspect
{
    static func main() async
    {
        let maps = CommandLine.arguments.contains("--maps")
        let importer = USDZImporter(fileAccess: InspectFiles(), limits: maps ? .maps : .standard)
        var failed = false
        var partial = false
        for argument in CommandLine.arguments.dropFirst() where argument != "--maps"
        {
            let url = URL(fileURLWithPath: argument)
            do
            {
                let result = try await importer.importFile(url)
                let meshes = result.nodes.reduce(0) { $0 + $1.parts.count }
                let label = result.completeness == .complete ? "COMPLETE" : "PARTIAL"
                partial = partial || result.completeness == .partial
                print(
                    "\(label) \(url.lastPathComponent): \(result.nodes.count) nodes, \(meshes) meshes, \(result.materials.count) resolved materials, \(result.unresolvedMaterials.count) unresolved materials, \(result.images.count) textures, \(result.vertexCount) vertices, \(result.triangleCount) triangles"
                )
                print("  Preserved double-sided mesh parts: \(result.nodes.flatMap(\.parts).filter(\.isDoubleSided).count); import issues: \(result.issues.count)")
                printIssues(result.issues)
            }
            catch let failure as USDZImportFailure
            {
                failed = true
                print("ERROR \(url.lastPathComponent) [\(failure.stage.rawValue)]: \(failure.localizedDescription)")
                printIssues(failure.issues)
            }
            catch
            {
                failed = true
                print("ERROR \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if CommandLine.arguments.count == 1 { print("Usage: usdz-inspect [--maps] <file.usdz> [file.usdz ...]") }
        if failed { exit(1) }
        if partial { exit(2) }
    }

    private static func printIssues(_ issues: [USDZImportIssue])
    {
        for issue in issues
        {
            print("  \(issue.disposition.rawValue) [\(issue.stage.rawValue)] \(issue.sourcePath): \(issue.reason.localizedDescription)")
        }
    }
}
