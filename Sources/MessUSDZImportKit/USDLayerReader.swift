import Dispatch
import Foundation
import MessUSDNative
import MessUSDTBB

public enum USDLayerReader
{
    /// Read a composed local USD layer as USDA. Keep the source accessible until this returns.
    public static func flattenedText(sourceURL: URL, maximumBytes: Int) async throws -> Data
    {
        try await read
        { resourcePath in
            var result = MUSDFlatten(sourceURL.path, resourcePath, maximumBytes)
            defer { MUSDRelease(result) }
            return try takeText(&result)
        }
    }

    static func prepare(sourceURL: URL, geometryURL: URL, limits: USDZImportLimits, requiresCompactMocapScenes: Bool) async throws -> (Data, Set<String>)
    {
        try await read
        { resourcePath in
            var status = MUSDMocapAccepted
            var result = requiresCompactMocapScenes
                ? MUSDPrepareCheckingMocap(sourceURL.path, resourcePath, geometryURL.path, limits.maximumStageBytes, limits.maximumGeometryFileBytes, &status)
                : MUSDPrepare(sourceURL.path, resourcePath, geometryURL.path, limits.maximumStageBytes, limits.maximumGeometryFileBytes)
            defer { MUSDRelease(result) }
            if status == MUSDMocapRequiresReexport { throw USDZImportError.requiresMocapSceneReexport }
            if status == MUSDMocapUnsupportedVersion { throw USDZImportError.unsupportedContent("unrecognized Creator MOCAP SCENE version") }
            let text = try takeText(&result)
            let bakedPaths = Set(result.bakedMeshPaths.map { String(cString: $0).split(separator: "\n").map(String.init) } ?? [])
            return (text, bakedPaths)
        }
    }

    private static func read<Value: Sendable>(_ operation: @escaping @Sendable (String) throws -> Value) async throws -> Value
    {
        try Task.checkCancellation()
        guard let resources = Bundle.module.url(forResource: "USDResources", withExtension: nil)
        else { throw USDZImportError.nativeReaderFailure("Bundled USD schema resources are missing.") }
        let resourcePath = resources.path
        // OpenUSD waits for Default-QoS oneTBB workers during composition and teardown.
        let result: Result<Value, Error> = await withCheckedContinuation
        { continuation in
            DispatchQueue.global(qos: .default).async(qos: .default, flags: .enforceQoS)
            {
                continuation.resume(returning: Result { try operation(resourcePath) })
            }
        }
        try Task.checkCancellation()
        return try result.get()
    }

    private static func takeText(_ result: inout MUSDResult) throws -> Data
    {
        if let error = result.error { throw USDZImportError.nativeReaderFailure(String(cString: error)) }
        guard let bytes = result.data else { throw USDZImportError.nativeReaderFailure("The native reader returned no data.") }
        result.data = nil
        return Data(bytesNoCopy: bytes, count: result.size, deallocator: .free)
    }
}
