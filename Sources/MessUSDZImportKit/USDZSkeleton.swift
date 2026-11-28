import simd

/// The reference rig, with bone transforms measured in meters in skeleton space.
/// Joint order matches the source Skeleton's `joints` attribute.
public struct USDZSkeleton: Sendable
{
    public struct Joint: Sendable
    {
        public let path: String
        public let parent: Int?
        public let localReferenceTransform: simd_float4x4
        public let inverseBindTransform: simd_float4x4
    }

    /// Authored Skeleton custom data. The consumer defines the source joint domain.
    public struct JointMap: Sendable
    {
        public let version: Int
        public let sourceIndices: [Int]
    }

    /// The authored packed animation, if any. Reference transforms are independent of its samples.
    public let animationPath: String?
    /// Places the skeleton in the normalized, right-handed Y-up model.
    public let worldTransform: simd_float4x4
    public let joints: [Joint]
    public let coMotionJointMap: JointMap

    var byteCount: Int { joints.reduce(joints.count * 160) { $0 + $1.path.utf8.count } }
}
