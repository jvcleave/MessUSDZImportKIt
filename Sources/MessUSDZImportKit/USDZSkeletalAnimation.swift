import Foundation
import simd

/// Joint transforms are in meters. The mesh bind vertices and the joint palette
/// use skeleton space. The skeleton's placement converts that space to Y-up.
public struct USDZSkeletalRig: Codable, Sendable
{
    /// Set to true on a binary property-list encoder to store sample buffers contiguously.
    /// Ordinary rig encoding keeps its existing field representation.
    public static let encodePackedSamples = CodingUserInfoKey(rawValue: "MessUSDZImportKit.packedSamplesV1")!

    struct Transform: Codable, Sendable
    {
        let x: SIMD4<Float>
        let y: SIMD4<Float>
        let z: SIMD4<Float>
        let w: SIMD4<Float>

        init(_ matrix: simd_float4x4)
        {
            (x, y, z, w) = matrix.columns
        }

        var matrix: simd_float4x4 { simd_float4x4(columns: (x, y, z, w)) }
        var isValid: Bool
        {
            let determinant = simd_determinant(matrix)
            return [x, y, z, w].allSatisfy(USDZSkeletalRig.isFinite)
                && x.w == 0 && y.w == 0 && z.w == 0 && w.w == 1
                && determinant.isFinite && determinant != 0
        }
    }

    struct Joint: Codable, Sendable
    {
        let parent: Int?
        let track: Int?
        let restTransform: Transform
        let inverseBindTransform: Transform
    }

    struct Channel: Codable, Sendable
    {
        /// Seconds relative to the authored stage start.
        let times: [TimeInterval]
        /// Sample-major values in the animation's joint order. Rotations are xyzw.
        let values: [SIMD4<Float>]
        let holdsSamples: Bool

        private enum CodingKeys: CodingKey { case times, values, holdsSamples, timesLE, valuesLE }

        init(times: [TimeInterval], values: [SIMD4<Float>], holdsSamples: Bool)
        {
            self.times = times
            self.values = values
            self.holdsSamples = holdsSamples
        }

        init(from decoder: Decoder) throws
        {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            holdsSamples = try fields.decode(Bool.self, forKey: .holdsSamples)
            if fields.contains(.valuesLE)
            {
                let clock = try fields.decode(Data.self, forKey: .timesLE)
                let samples = try fields.decode(Data.self, forKey: .valuesLE)
                let frameCount = clock.count / MemoryLayout<Double>.stride
                let vectorCount = samples.count / MemoryLayout<SIMD4<Float>>.stride
                guard clock.count.isMultiple(of: MemoryLayout<Double>.stride), (1 ... 16384).contains(frameCount),
                      samples.count.isMultiple(of: MemoryLayout<SIMD4<Float>>.stride),
                      vectorCount.isMultiple(of: frameCount), (1 ... 512).contains(vectorCount / frameCount)
                else { throw USDZImportError.invalidSourceMetadata }
                times = Self.unpack(clock, as: Double.self)
                values = Self.unpack(samples, as: SIMD4<Float>.self)
            }
            else
            {
                times = try fields.decode([TimeInterval].self, forKey: .times)
                values = try fields.decode([SIMD4<Float>].self, forKey: .values)
            }
        }

        func encode(to encoder: Encoder) throws
        {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(holdsSamples, forKey: .holdsSamples)
            if encoder.userInfo[USDZSkeletalRig.encodePackedSamples] as? Bool == true
            {
                try fields.encode(times.withUnsafeBytes { Data($0) }, forKey: .timesLE)
                try fields.encode(values.withUnsafeBytes { Data($0) }, forKey: .valuesLE)
            }
            else
            {
                try fields.encode(times, forKey: .times)
                try fields.encode(values, forKey: .values)
            }
        }

        // All supported macOS architectures store Float64 and SIMD4<Float32> little endian.
        private static func unpack<T: BitwiseCopyable>(_ data: Data, as: T.Type) -> [T]
        {
            [T](unsafeUninitializedCapacity: data.count / MemoryLayout<T>.stride)
            { buffer, count in
                _ = data.copyBytes(to: UnsafeMutableRawBufferPointer(buffer))
                count = buffer.count
            }
        }

        func interval(_ time: TimeInterval, trackCount: Int) -> (first: Int, last: Int, fraction: Float)
        {
            var lower = 0
            var upper = times.count - 1
            if time <= times[lower] { return (0, 0, 0) }
            if time >= times[upper] { return (upper * trackCount, upper * trackCount, 0) }
            while upper - lower > 1
            {
                let middle = (lower + upper) / 2
                if times[middle] <= time { lower = middle }
                else { upper = middle }
            }
            if holdsSamples { return (lower * trackCount, lower * trackCount, 0) }
            return (lower * trackCount, upper * trackCount, Float((time - times[lower]) / (times[upper] - times[lower])))
        }

        func sample(_ interval: (first: Int, last: Int, fraction: Float), track: Int) -> SIMD4<Float>
        {
            simd_mix(values[interval.first + track], values[interval.last + track], SIMD4(repeating: interval.fraction))
        }

        func isValid(trackCount: Int) -> Bool
        {
            (1 ... 16384).contains(times.count) && values.count == times.count * trackCount
                && times.allSatisfy(\.isFinite) && zip(times, times.dropFirst()).allSatisfy(<)
                && values.allSatisfy(USDZSkeletalRig.isFinite)
        }
    }

    public let animationPath: String
    public let duration: TimeInterval
    public let visibility: USDZRigVisibility?
    let placement: Transform
    let joints: [Joint]
    let trackCount: Int
    let translations: Channel
    let rotations: Channel
    let scales: Channel

    public var worldTransform: simd_float4x4 { placement.matrix }
    public var jointCount: Int { joints.count }
    public var translationKeyTimes: [TimeInterval] { translations.times }
    public var rotationKeyTimes: [TimeInterval] { rotations.times }

    /// Whether the first root joint has a changing translation.
    public var hasRootMotion: Bool
    {
        guard let track = joints.first?.track else { return false }
        let first = translations.values[track]
        return stride(from: track + trackCount, to: translations.values.count, by: trackCount)
            .contains { translations.values[$0] != first }
    }

    /// Samples the first root joint's authored translation in skeleton space.
    public func rootTranslation(at seconds: TimeInterval) -> SIMD3<Float>?
    {
        guard seconds.isFinite, let track = joints.first?.track else { return nil }
        let interval = translations.interval(seconds, trackCount: trackCount)
        let value = translations.sample(interval, track: track)
        return SIMD3(value.x, value.y, value.z)
    }

    public var hasRootRotation: Bool
    {
        guard let track = joints.first?.track else { return false }
        let first = rotations.values[track]
        return stride(from: track + trackCount, to: rotations.values.count, by: trackCount)
            .contains { rotations.values[$0] != first && rotations.values[$0] != -first }
    }

    /// The first root joint's local rotation, on the same clock as skinning.
    public func rootRotation(at seconds: TimeInterval) -> simd_quatf?
    {
        guard seconds.isFinite, let track = joints.first?.track else { return nil }
        let sample = rotations.interval(seconds, trackCount: trackCount)
        return simd_slerp(
            simd_quatf(vector: rotations.values[sample.first + track]),
            simd_quatf(vector: rotations.values[sample.last + track]),
            sample.fraction
        )
    }

    /// Used when admitting persisted skeletal payloads on a document worker.
    public var isValid: Bool
    {
        duration.isFinite && duration > 0 && placement.isValid
            && (1 ... 512).contains(jointCount) && (1 ... jointCount).contains(trackCount)
            && joints.enumerated().allSatisfy
            { index, joint in
                (joint.parent.map { (0 ..< index).contains($0) } ?? true)
                    && (joint.track.map { (0 ..< trackCount).contains($0) } ?? true)
                    && joint.restTransform.isValid && joint.inverseBindTransform.isValid
            }
            && translations.isValid(trackCount: trackCount)
            && rotations.isValid(trackCount: trackCount)
            && (visibility?.isValid ?? true)
            && scales.isValid(trackCount: trackCount)
            && rotations.values.allSatisfy { abs(simd_length_squared($0) - 1) < 0.001 }
            && scales.values.allSatisfy { $0.x > 0 && $0.y > 0 && $0.z > 0 }
    }

    /// The bind-palette order used by mesh influences and local pose samples.
    public struct JointReference: Sendable
    {
        public let parent: Int?
        public let localReferenceTransform: simd_float4x4
        public let inverseBindTransform: simd_float4x4
    }

    /// Read once when preparing a motion binding. Parents precede their children.
    public var jointReferences: [JointReference]
    {
        joints.map { JointReference(parent: $0.parent, localReferenceTransform: $0.restTransform.matrix, inverseBindTransform: $0.inverseBindTransform.matrix) }
    }

    /// Parent-relative transforms before hierarchy evaluation, inverse binds or world placement.
    public func localJointTransforms(at seconds: TimeInterval) throws -> [simd_float4x4]
    {
        guard seconds.isFinite else { throw USDZImportError.invalidSourceMetadata }
        let translation = translations.interval(seconds, trackCount: trackCount)
        let rotation = rotations.interval(seconds, trackCount: trackCount)
        let scale = scales.interval(seconds, trackCount: trackCount)
        var transforms: [simd_float4x4] = []
        transforms.reserveCapacity(jointCount)
        for joint in joints
        {
            var matrix = joint.restTransform.matrix
            if let track = joint.track
            {
                let p = translations.sample(translation, track: track)
                let q = simd_slerp(simd_quatf(vector: rotations.values[rotation.first + track]), simd_quatf(vector: rotations.values[rotation.last + track]), rotation.fraction)
                let s = scales.sample(scale, track: track)
                matrix = simd_float4x4(q)
                matrix.columns.0 *= s.x
                matrix.columns.1 *= s.y
                matrix.columns.2 *= s.z
                matrix.columns.3 = SIMD4(p.x, p.y, p.z, 1)
            }
            transforms.append(matrix)
        }
        return transforms
    }

    /// Samples local TRS first and evaluates the hierarchy before applying inverse binds.
    public func jointMatrices(at seconds: TimeInterval) throws -> [simd_float4x4]
    {
        var transforms = try localJointTransforms(at: seconds)
        for (index, joint) in joints.enumerated()
        {
            if let parent = joint.parent { transforms[index] = transforms[parent] * transforms[index] }
        }
        for index in joints.indices { transforms[index] = transforms[index] * joints[index].inverseBindTransform.matrix }
        return transforms
    }

    private enum CodingKeys: String, CodingKey
    {
        case animationPath, duration, placement, joints, trackCount, translations, rotations, scales, visibility
    }

    init(animationPath: String, duration: TimeInterval, placement: Transform, joints: [Joint], trackCount: Int, translations: Channel, rotations: Channel, scales: Channel, visibility: USDZRigVisibility? = nil)
    {
        self.animationPath = animationPath
        self.duration = duration
        self.visibility = visibility
        self.placement = placement
        self.joints = joints
        self.trackCount = trackCount
        self.translations = translations
        self.rotations = rotations
        self.scales = scales
    }

    public init(from decoder: Decoder) throws
    {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        animationPath = try values.decode(String.self, forKey: .animationPath)
        duration = try values.decode(TimeInterval.self, forKey: .duration)
        visibility = try values.decodeIfPresent(USDZRigVisibility.self, forKey: .visibility)
        placement = try values.decode(Transform.self, forKey: .placement)
        joints = try values.decode([Joint].self, forKey: .joints)
        trackCount = try values.decode(Int.self, forKey: .trackCount)
        translations = try values.decode(Channel.self, forKey: .translations)
        rotations = try values.decode(Channel.self, forKey: .rotations)
        scales = try values.decode(Channel.self, forKey: .scales)
        guard isValid else { throw USDZImportError.invalidSourceMetadata }
    }

    var byteCount: Int
    {
        joints.count * 160 + [translations, rotations, scales].reduce(0)
        { $0 + $1.times.count * 8 + $1.values.count * 16 } + (visibility?.byteCount ?? 0)
    }

    private static func isFinite(_ value: SIMD4<Float>) -> Bool
    {
        value.x.isFinite && value.y.isFinite && value.z.isFinite && value.w.isFinite
    }
}

public struct USDZMeshSkin: Codable, Sendable
{
    public struct Influence: Codable, Sendable
    {
        public let joint: UInt32
        public let weight: Float

        public init(joint: UInt32, weight: Float)
        {
            self.joint = joint
            self.weight = weight
        }
    }

    public let skeletonPath: String
    public let positions: [SIMD3<Float>]
    public let normals: [SIMD3<Float>]
    public let influencesPerVertex: Int
    public let influences: [Influence]
    public let blendShapes: USDZBlendShapeTrack?

    public init(skeletonPath: String, positions: [SIMD3<Float>], normals: [SIMD3<Float>], influencesPerVertex: Int, influences: [Influence], blendShapes: USDZBlendShapeTrack? = nil)
    {
        self.skeletonPath = skeletonPath
        self.positions = positions
        self.normals = normals
        self.influencesPerVertex = influencesPerVertex
        self.influences = influences
        self.blendShapes = blendShapes
    }

    var byteCount: Int { positions.count * 32 + influences.count * 8 + (blendShapes?.byteCount ?? 0) }

    public func isValid(jointCount: Int) -> Bool
    {
        guard (blendShapes?.minimumVertexCount ?? 0) <= positions.count,
              (1 ... 32).contains(influencesPerVertex),
              positions.count <= Int.max / influencesPerVertex, normals.count == positions.count,
              influences.count == positions.count * influencesPerVertex,
              positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }),
              normals.allSatisfy({ abs(simd_length_squared($0) - 1) < 0.001 })
        else { return false }
        for offset in stride(from: 0, to: influences.count, by: influencesPerVertex)
        {
            var weight: Float = 0
            for influence in influences[offset ..< offset + influencesPerVertex]
            {
                guard Int(influence.joint) < jointCount, influence.weight.isFinite, influence.weight >= 0 else { return false }
                weight += influence.weight
            }
            if abs(weight - 1) > 0.001 { return false }
        }
        return true
    }
}
