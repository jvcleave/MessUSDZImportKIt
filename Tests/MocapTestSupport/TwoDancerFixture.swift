import Foundation
import MessUSDZImportKit

/// A five-frame recording with reordered detections and a track that leaves and returns.
/// The hand-authored reference layer and expected playback are independent of the exporter.
public enum TwoDancerFixture
{
    public typealias Detection = (trackID: UInt64, x: Float)

    public struct Pose: Equatable, Sendable
    {
        public let x: Float
        public let visible: Bool

        init(_ x: Float, _ visible: Bool)
        {
            self.x = x
            self.visible = visible
        }
    }

    public static let frameRate: Float = 4
    // One ID above the range of exactly representable consecutive Double integers.
    private static let returning: UInt64 = 9_007_199_254_740_993
    public static let frames: [[Detection]] = [
        [(9, 0), (returning, 10)],
        [(returning, 11), (9, 1)],
        [(9, 2)],
        [(9, 3)],
        [(returning, 14), (9, 4)],
    ]
    public static let expected: [UInt64: [Pose]] = [
        9: [.init(0, true), .init(1, true), .init(2, true), .init(3, true), .init(4, true)],
        returning: [.init(10, true), .init(11, true), .init(11, false), .init(11, false), .init(14, true)],
    ]

    /// Packages the reference layer as a real USDZ with a binary root layer.
    public static func referenceArchive() async throws -> Data
    {
        guard let source = Bundle.module.url(forResource: "two-dancers", withExtension: "usda")
        else { throw CocoaError(.fileNoSuchFile) }
        let layer = try String(contentsOf: source, encoding: .utf8)
        return try await FixtureFiles().withTemporaryDirectory
        { directory in
            let url = directory.appendingPathComponent("two-dancers.usdz")
            try USDZLayerArchive.write(layer: layer, images: [], workspace: directory, destination: url)
            return try Data(contentsOf: url)
        }
    }

    /// Reads through the production importer and samples each bound rig by its authored ID.
    public static func sampledPlayback(of archive: Data) async throws -> [UInt64: [Pose]]
    {
        let files = FixtureFiles()
        return try await files.withTemporaryDirectory
        { directory in
            let url = directory.appendingPathComponent("recording.usdz")
            try archive.write(to: url)
            let importer = USDZImporter(fileAccess: files, requiresCompactMocapScenes: true)
            let scene = try await importer.importFile(url, includeSkeletalAnimation: true)
            let bindings = Set(scene.nodes.flatMap(\.parts).compactMap { $0.skin?.skeletonPath })
            guard bindings == Set(scene.skeletalRigs.keys), let clock = USDZMocapFrameClock(rigs: scene.skeletalRigs.values)
            else { throw USDZImportError.operationFailed("Expected skinned geometry bound to each animated rig.") }
            var playback: [UInt64: [Pose]] = [:]
            for (path, rig) in scene.skeletalRigs
            {
                guard let visibility = rig.visibility, let id = visibility.trackID, playback[id] == nil
                else { throw USDZImportError.operationFailed("Missing or duplicate track identity at " + path) }
                playback[id] = try frames.indices.map
                { frame in
                    let time = clock.sampleTime(at: Double(frame) / Double(frameRate))
                    guard let root = rig.rootTranslation(at: time)
                    else { throw USDZImportError.operationFailed("Missing root pose at " + path) }
                    return Pose(root.x, visibility.isVisible(at: time))
                }
            }
            return playback
        }
    }
}

private struct FixtureFiles: USDZFileAccess
{
    func readData(_ url: URL, maximumBytes: Int) throws -> Data
    {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximumBytes
        else { throw USDZImportError.capacityExceeded }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maximumBytes else { throw USDZImportError.capacityExceeded }
        return data
    }

    func withTemporaryDirectory<Result: Sendable>(
        _ operation: @Sendable (URL) async throws -> Result
    ) async throws -> Result
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await operation(directory)
    }
}
