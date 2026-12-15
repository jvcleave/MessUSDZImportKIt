import Foundation
import simd

/// Sparse pre-skinning corrections. A key can combine two interpolated
/// targets and one full-weight residual. Linear seeks use at most six ranges.
public struct USDZBlendShapeTrack: Codable, Hashable, Sendable
{
    public struct Target: Codable, Hashable, Sendable
    {
        public let start: Int
        public let count: Int
        public let weight: Float
    }

    public struct Key: Codable, Hashable, Sendable
    {
        public let time: TimeInterval
        public let targets: [Target]

        init(time: TimeInterval, targets: [Target])
        {
            self.time = time
            self.targets = targets
        }

        // The earlier study saved one range per key, including empty rest keys.
        public init(from decoder: Decoder) throws
        {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            time = try values.decode(TimeInterval.self, forKey: .time)
            if values.contains(.targets) { targets = try values.decode([Target].self, forKey: .targets) }
            else
            {
                let legacy = try decoder.container(keyedBy: LegacyKeys.self)
                let start = try legacy.decode(Int.self, forKey: .start)
                let count = try legacy.decode(Int.self, forKey: .count)
                targets = count == 0 && start == 0 ? [] : [Target(start: start, count: count, weight: 1)]
            }
        }

        private enum LegacyKeys: CodingKey { case start, count }
    }

    /// Two float4s per changed vertex. Position.w holds its integer index.
    /// This is the same immutable buffer consumed by the Metal skinning pass.
    public let keys: [Key]
    public let offsets: Data
    public let minimumVertexCount: Int
    public var byteCount: Int
    {
        keys.reduce(offsets.count) { $0 + MemoryLayout<Key>.stride + $1.targets.count * MemoryLayout<Target>.stride }
    }

    public var maximumWeightSum: Float
    {
        keys.reduce(Float(1)) { max($0, $1.targets.reduce(Float(0)) { $0 + $1.weight }) }
    }

    init(keys: [Key], offsets: Data, minimumVertexCount: Int) throws
    {
        self.keys = keys
        self.offsets = offsets
        self.minimumVertexCount = minimumVertexCount
        guard isValid else { throw USDZImportError.invalidGeometry("blend shapes") }
    }

    private enum CodingKeys: CodingKey { case keys, offsets, minimumVertexCount }

    public init(from decoder: Decoder) throws
    {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            keys: values.decode([Key].self, forKey: .keys),
            offsets: values.decode(Data.self, forKey: .offsets),
            minimumVertexCount: values.decode(Int.self, forKey: .minimumVertexCount)
        )
    }

    private var isValid: Bool
    {
        guard (1 ... 2000000).contains(minimumVertexCount), keys.count <= USDSkeletalGeometryReader.maximumSamples,
              keys.first?.time == 0,
              offsets.count.isMultiple(of: 32), offsets.count <= 128 * 1024 * 1024 else { return false }
        var previous = -Double.infinity
        var checked = Set<Range<Int>>()
        var visited = 0
        for key in keys
        {
            guard key.time.isFinite, key.time > previous, key.targets.count <= 3,
                  key.targets.reduce(Float(0), { $0 + $1.weight }) <= 2 else { return false }
            previous = key.time
            for target in key.targets
            {
                guard target.weight.isFinite, target.weight > 0, target.weight <= 1,
                      target.start >= 0, target.count > 0, target.count <= min(minimumVertexCount, offsets.count / 32),
                      target.start <= offsets.count / 32 - target.count else { return false }
                let range = target.start ..< (target.start + target.count)
                guard checked.insert(range).inserted else { continue }
                visited += target.count
                guard visited <= offsets.count / 32 else { return false }
                var last = -1
                let valid = offsets.withUnsafeBytes
                { bytes in
                    for index in range
                    {
                        let p = bytes.loadUnaligned(fromByteOffset: index * 32, as: SIMD4<Float>.self)
                        let n = bytes.loadUnaligned(fromByteOffset: index * 32 + 16, as: SIMD4<Float>.self)
                        guard let vertex = Int(exactly: p.w), vertex > last, vertex < minimumVertexCount,
                              simd_length_squared(p).isFinite, simd_length_squared(n).isFinite, n.w == 0 else { return false }
                        last = vertex
                    }
                    return true
                }
                if !valid { return false }
            }
        }
        // Bounds preparation reads the entire packed buffer. Reject overlapping
        // ranges that would leave unvalidated records in the gaps.
        var next = 0
        for range in checked.sorted(by: { $0.lowerBound < $1.lowerBound })
        {
            guard range.lowerBound == next else { return false }
            next = range.upperBound
        }
        return next == offsets.count / 32
    }

    public func sample(at time: TimeInterval) -> [Target]
    {
        var low = 0
        var high = keys.count - 1
        if !time.isFinite || time <= 0 { return keys[0].targets }
        if time >= keys[high].time { return keys[high].targets }
        while high - low > 1
        {
            let middle = (low + high) / 2
            if keys[middle].time <= time { low = middle } else { high = middle }
        }
        let a = keys[low], b = keys[high]
        let fraction = Float((time - a.time) / (b.time - a.time))
        if fraction == 0 { return a.targets }
        if fraction == 1 { return b.targets }
        var result = [Target]()
        for (key, scale) in [(a, 1 - fraction), (b, fraction)]
        {
            for target in key.targets
            {
                result.append(Target(start: target.start, count: target.count, weight: target.weight * scale))
            }
        }
        return result
    }

    public func apply(at time: TimeInterval, positions: inout [SIMD3<Float>], normals: inout [SIMD3<Float>]) throws
    {
        guard positions.count >= minimumVertexCount, normals.count == positions.count else { throw USDZImportError.invalidGeometry("blend shape size") }
        let targets = sample(at: time)
        try offsets.withUnsafeBytes
        { bytes in
            for target in targets
            {
                let weight = target.weight
                for index in target.start ..< (target.start + target.count)
                {
                    if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                    let p = bytes.loadUnaligned(fromByteOffset: index * 32, as: SIMD4<Float>.self)
                    let n = bytes.loadUnaligned(fromByteOffset: index * 32 + 16, as: SIMD4<Float>.self)
                    let vertex = Int(p.w)
                    positions[vertex] += simd_make_float3(p) * weight
                    normals[vertex] += simd_make_float3(n) * weight
                }
            }
        }
    }
}
