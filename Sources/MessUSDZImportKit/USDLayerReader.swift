import Dispatch
import Foundation
import simd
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

    /// Read only the Creator source camera at the start of the composed stage.
    /// The caller keeps the local file accessible for the duration of the read.
    public static func mocapSourceCamera(sourceURL: URL) async throws -> (camera: USDZCamera, resolution: SIMD2<Int32>)
    {
        try await read { resources in
            var value = MUSDMocapCamera()
            let result = MUSDReadMocapCamera(sourceURL.path, resources, &value)
            defer { MUSDRelease(result) }
            if let error = result.error { throw USDZImportError.nativeReaderFailure(String(cString: error)) }
            let transform = withUnsafeBytes(of: value.worldTransform) { $0.loadUnaligned(as: simd_float4x4.self) }
            let camera = USDZCamera(
                path: USDZMocapSceneFormat.rootPath + "/SourceCamera", name: "SourceCamera",
                worldTransform: transform, projection: .perspective(verticalFieldOfViewDegrees: value.verticalFovDegrees),
                aspectRatio: value.aspectRatio, nearClipMeters: value.nearMeters, farClipMeters: value.farMeters
            )
            return (camera, SIMD2(value.width, value.height))
        }
    }

    public enum PlaybackKind: Sendable { case rigged, animated, captureScene }

    /// Classify a local export by its composed capture root or bound joint animation.
    public static func playbackKind(sourceURL: URL) async throws -> PlaybackKind
    {
        try await inspectPlayback(sourceURL, includeMetadata: false, maximumBytes: 1).0
    }

    /// Canonical USDA containing only the capture clock, slot attributes and source
    /// audio reference. The host keeps the local USDZ accessible during the read.
    public static func captureMetadata(sourceURL: URL, maximumBytes: Int) async throws -> Data
    {
        let (_, metadata) = try await inspectPlayback(sourceURL, includeMetadata: true, maximumBytes: maximumBytes)
        guard let metadata else { throw USDZImportError.unsupportedContent("missing MOCAP SCENE root") }
        return metadata
    }

    private static func inspectPlayback(_ url: URL, includeMetadata: Bool, maximumBytes: Int) async throws -> (PlaybackKind, Data?)
    {
        guard maximumBytes > 0 else { throw USDZImportError.capacityExceeded }
        return try await read
        { resources in
            var kind = MUSDStaticModel
            var result = MUSDInspectPlayback(url.path, resources, maximumBytes, includeMetadata ? 1 : 0, &kind)
            defer { MUSDRelease(result) }
            if let error = result.error { throw USDZImportError.nativeReaderFailure(String(cString: error)) }
            switch kind
            {
                case MUSDStaticModel: return (.rigged, nil)
                case MUSDSkeletalAnimation: return (.animated, nil)
                case MUSDCaptureScene: return (.captureScene, includeMetadata ? try takeText(&result) : nil)
                default: throw USDZImportError.invalidSourceMetadata
            }
        }
    }

    static func prepare(sourceURL: URL, geometryURL: URL, limits: USDZImportLimits, requiresCompactMocapScenes: Bool, shareMocapGeometry: Bool) async throws -> (Data, Set<String>, USDSharedCast?)
    {
        try await read
        { resourcePath in
            var status = MUSDMocapAccepted
            let castURL = geometryURL.deletingLastPathComponent().appendingPathComponent("cast.usdc")
            var slotCount = 0
            var result = withUnsafeMutablePointer(to: &status)
            { pointer in
                if shareMocapGeometry
                {
                    return MUSDPrepareAnimated(sourceURL.path, resourcePath, geometryURL.path, limits.maximumStageBytes, limits.maximumGeometryFileBytes, requiresCompactMocapScenes ? pointer : nil, castURL.path, &slotCount)
                }
                if requiresCompactMocapScenes
                { return MUSDPrepareCheckingMocap(sourceURL.path, resourcePath, geometryURL.path, limits.maximumStageBytes, limits.maximumGeometryFileBytes, pointer) }
                return MUSDPrepare(sourceURL.path, resourcePath, geometryURL.path, limits.maximumStageBytes, limits.maximumGeometryFileBytes)
            }
            defer { MUSDRelease(result) }
            if status == MUSDMocapRequiresReexport { throw USDZImportError.requiresMocapSceneReexport }
            if status == MUSDMocapUnsupportedVersion { throw USDZImportError.unsupportedContent("unrecognized Creator MOCAP SCENE version") }
            let text = try takeText(&result)
            let bakedPaths = Set(result.bakedMeshPaths.map { String(cString: $0).split(separator: "\n").map(String.init) } ?? [])
            return (text, bakedPaths, slotCount > 0 ? USDSharedCast(url: castURL, slotCount: slotCount) : nil)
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
