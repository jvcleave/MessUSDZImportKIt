import Foundation
import simd

public struct USDZTextureBinding: Sendable
{
    public struct Sample: Sendable, Equatable
    {
        /// Seconds relative to the authored stage start, on the skeletal clock.
        public let time: TimeInterval
        public let archivePath: String
    }

    /// Authored default, or the first sample for a texture without a default.
    public let archivePath: String
    public let samples: [Sample]

    /// USD asset values are held between keys. The caller owns looping.
    public func archivePath(at time: TimeInterval) -> String
    {
        guard !samples.isEmpty, time.isFinite else { return archivePath }
        var lower = 0
        var upper = samples.count
        while lower < upper
        {
            let middle = lower + (upper - lower) / 2
            if samples[middle].time <= time { lower = middle + 1 }
            else { upper = middle }
        }
        return samples[max(0, lower - 1)].archivePath
    }

    var referencedPaths: Set<String>
    {
        var paths = Set(samples.map(\.archivePath))
        paths.insert(archivePath)
        return paths
    }

    public let channel: String
    public let colorSpace: String
    public let wrap: String
    public let wrapT: String
    public let generatesMipmaps: Bool
    public let constantVertexColor: SIMD4<Float>?
    public let scalesVertexColors: Bool
    public let scale: SIMD4<Float>
    public let bias: SIMD4<Float>
    public let uvSet: String
}
