import Foundation
import MessUSDNative

/// Serializes an already-authored USD layer. Call from a file worker.
public enum USDBinaryLayer
{
    /// The caller owns the fresh destination, its workspace, and error cleanup.
    public static func write(_ layer: String, to destination: URL) throws
    {
        try Task.checkCancellation()
        guard let resources = Bundle.module.url(forResource: "USDResources", withExtension: nil),
              destination.isFileURL, destination.pathExtension.lowercased() == "usdc",
              !layer.utf8.contains(0), !FileManager.default.fileExists(atPath: destination.path)
        else { throw USDZImportError.operationFailed("Invalid USD layer encoding inputs.") }
        let result = MUSDWriteBinaryLayer(layer, resources.path, destination.path)
        defer { MUSDRelease(result) }
        if let error = result.error { throw USDZImportError.nativeReaderFailure(String(cString: error)) }
        try Task.checkCancellation()
    }
}
