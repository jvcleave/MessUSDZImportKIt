import Foundation
import MessUSDZImportKit

/// All explicit example-app file operations stay on this worker.
actor ExampleFiles: USDZFileAccess
{
    func withTemporaryDirectory<Result: Sendable>(_ operation: @Sendable (URL) async throws -> Result) async throws -> Result
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("USDZImports/" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await operation(directory)
    }

    func stage(_ sourceURL: URL) throws -> URL
    {
        let hasAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if hasAccess { sourceURL.stopAccessingSecurityScopedResource() } }
        let data = try readData(sourceURL, maximumBytes: 64 * 1024 * 1024)
        try Task.checkCancellation()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("USDZImports/" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(sourceURL.lastPathComponent)
        do
        {
            try data.write(to: destination, options: .atomic)
            return destination
        }
        catch
        {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func discard(_ url: URL)
    {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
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
