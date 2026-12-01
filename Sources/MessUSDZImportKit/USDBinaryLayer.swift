import Dispatch
import Foundation
import MessUSDNative

/// Serializes an already-authored USD layer at a fresh, caller-owned destination.
public enum USDBinaryLayer
{
    /// Keeps the destination in use until OpenUSD finishes, including when the caller cancels.
    public static func writeAsync(_ layer: String, to destination: URL) async throws
    {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation
        { (continuation: CheckedContinuation<Void, any Error>) in
            // OpenUSD waits for Default-QoS oneTBB workers during crate export.
            DispatchQueue.global(qos: .default).async(qos: .default, flags: .enforceQoS)
            {
                continuation.resume(with: Result { try write(layer, to: destination) })
            }
        }
        try Task.checkCancellation()
    }

    /// Synchronous entry point for file workers already running at Default QoS.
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
