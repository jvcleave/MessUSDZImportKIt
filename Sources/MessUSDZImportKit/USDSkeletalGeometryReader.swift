import Foundation
import ModelIO
import simd

/// Reads bind data in the same vertex order as the original Model I/O mesh.
/// The composed stage has already verified the mesh's authored start pose.
struct USDSkeletalGeometryReader
{
    let asset: MDLAsset
    let basis: simd_float4x4
    let unitScale: Float
    let start: TimeInterval
    let includeAnimation: Bool
    let jointMaps: [String: USDZSkeleton.JointMap]
    let mocapVisibility: [String: USDZRigVisibility]
    private struct PreparedRig
    {
        let skeleton: USDZSkeleton?
        let animation: USDZSkeletalRig?
        let worldTransform: simd_float4x4
        let byteCount: Int
        let startMatrices: [simd_float4x4]
        let startNormals: [simd_float4x4]
    }

    struct ReferencePose
    {
        let skin: USDZMeshSkin
        let positions: [SIMD3<Float>]
        let normals: [SIMD3<Float>]
        let worldTransform: simd_float4x4
        let rigBytes: Int
    }

    private var preparedRigs: [String: PreparedRig] = [:]
    private var rejectedMaps = Set<String>()
    private(set) var issues: [USDZImportIssue] = []
    var rigs: [String: USDZSkeletalRig] { preparedRigs.compactMapValues(\.animation) }
    var skeletons: [String: USDZSkeleton] { preparedRigs.compactMapValues(\.skeleton) }

    static let maximumJoints = 512
    static let maximumInfluences = 32
    static let maximumSamples = 16384

    init(asset: MDLAsset, basis: simd_float4x4, unitScale: Float, start: TimeInterval, includeAnimation: Bool, jointMaps: [String: USDZSkeleton.JointMap], mocapVisibility: [String: USDZRigVisibility])
    {
        self.asset = asset
        self.basis = basis
        self.unitScale = unitScale
        self.start = start
        self.includeAnimation = includeAnimation
        self.jointMaps = jointMaps
        self.mocapVisibility = mocapVisibility
    }

    mutating func readReferencePose(_ mesh: MDLMesh, positions: [SIMD3<Float>], normals: [SIMD3<Float>], remainingBytes: Int, blendShapes: USDZBlendShapeTrack? = nil) throws -> ReferencePose?
    {
        guard let binding = mesh.components.first(where: { $0 is MDLAnimationBindComponent }) as? MDLAnimationBindComponent,
              let skeleton = binding.skeleton
        else { return nil }
        let skeletonPath = skeleton.path
        let duration = asset.endTime - start
        var map = jointMaps[skeletonPath]
        if let source = map, source.sourceIndices.count != skeleton.jointPaths.count
        {
            if rejectedMaps.insert(skeletonPath).inserted
            {
                issues.append(USDZImportIssue(
                    stage: .geometry,
                    sourcePath: skeletonPath,
                    disposition: .sceneContentSkipped,
                    reason: .unsupportedContent("Skeleton joint map count does not match its joints")
                ))
            }
            map = nil
        }
        let skeletonBinding = skeleton.components.first(where: { $0 is MDLAnimationBindComponent }) as? MDLAnimationBindComponent
        let packed = (binding.jointAnimation ?? skeletonBinding?.jointAnimation) as? MDLPackedJointAnimation
        var animation: MDLPackedJointAnimation?
        if includeAnimation, duration.isFinite, duration > 0, let packed,
           [packed.translations.timeSampleCount, packed.rotations.timeSampleCount, packed.scales.timeSampleCount].contains(where: { $0 > 1 })
        { animation = packed }
        guard animation != nil || map != nil else { return nil }

        let indexAttribute = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeJointIndices)
        let weightAttribute = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeJointWeights)
        guard let indices = indexAttribute, let weights = weightAttribute,
              indices.format.rawValue & ~0xFF == MDLVertexFormat.uShort.rawValue & ~0xFF,
              weights.format.rawValue & ~0xFF == MDLVertexFormat.float.rawValue & ~0xFF,
              normals.count == positions.count
        else { throw USDZImportError.unsupportedContent("skeletal vertex attribute format") }
        let laneCount = Int(indices.format.rawValue & 0xFF)
        guard (1 ... Self.maximumInfluences).contains(laneCount),
              Int(weights.format.rawValue & 0xFF) == laneCount,
              Self.fits(indices, byteCount: laneCount * 2, count: positions.count),
              Self.fits(weights, byteCount: laneCount * 4, count: positions.count)
        else { throw USDZImportError.invalidGeometry(mesh.name) }
        let bytesPerVertex = 32 + laneCount * 8
        guard positions.count <= remainingBytes / (32 + bytesPerVertex) else { throw USDZImportError.capacityExceeded }
        let vertexBytes = positions.count * (32 + bytesPerVertex)
        let paths = skeleton.jointPaths
        guard (1 ... Self.maximumJoints).contains(paths.count) else { throw USDZImportError.capacityExceeded }
        let jointIndices = try Self.indicesByPath(paths)
        let remapping = try (binding.jointPaths ?? paths).map
        { path in
            guard let index = jointIndices[path] else { throw USDZImportError.invalidGeometry(mesh.name) }
            return UInt32(index)
        }
        let columns = binding.geometryBindTransform.columns
        let geomBind = normalizedTransform(simd_float4x4(columns: (SIMD4<Float>(columns.0), SIMD4<Float>(columns.1), SIMD4<Float>(columns.2), SIMD4<Float>(columns.3))))
        guard Self.isInvertible(geomBind) else { throw USDZImportError.invalidTransform(mesh.name) }
        var initialPositions = positions
        var initialNormals = normals
        if let blendShapes
        {
            guard let split = mesh.path.lastIndex(of: "/"),
                  blendShapes.minimumVertexCount <= positions.count, normals.count == positions.count,
                  geomBind == matrix_identity_float4x4, skeletonPath == String(mesh.path[..<split]) + "/Rig",
                  !includeAnimation || animation != nil else { throw USDZImportError.unsupportedContent("blend shape rig") }
            guard blendShapes.byteCount <= remainingBytes - vertexBytes else { throw USDZImportError.capacityExceeded }
            if includeAnimation { try blendShapes.apply(at: 0, positions: &initialPositions, normals: &initialNormals) }
        }
        let inverseBindNormal = simd_transpose(simd_inverse(geomBind))
        let prepared: PreparedRig
        let rigBytes: Int
        if let existing = preparedRigs[skeletonPath]
        {
            guard existing.animation?.animationPath == animation?.name
            else { throw USDZImportError.unsupportedContent("multiple animation bindings on one skeleton") }
            prepared = existing
            rigBytes = 0
        }
        else
        {
            prepared = try prepareRig(
                skeleton,
                map: map,
                animationPath: packed?.name,
                animation: animation,
                jointIndices: jointIndices,
                duration: duration,
                remainingBytes: remainingBytes - vertexBytes - (blendShapes?.byteCount ?? 0)
            )
            rigBytes = prepared.byteCount
        }
        var bindPositions: [SIMD3<Float>] = []
        var bindNormals: [SIMD3<Float>] = []
        var posedPositions: [SIMD3<Float>] = []
        var posedNormals: [SIMD3<Float>] = []
        var influences: [USDZMeshSkin.Influence] = []
        bindPositions.reserveCapacity(positions.count)
        bindNormals.reserveCapacity(positions.count)
        posedPositions.reserveCapacity(positions.count)
        posedNormals.reserveCapacity(positions.count)
        influences.reserveCapacity(positions.count * laneCount)
        for vertex in positions.indices
        {
            if vertex.isMultiple(of: 1024) { try Task.checkCancellation() }
            let position = geomBind * SIMD4(positions[vertex], 1)
            let transformedNormal = inverseBindNormal * SIMD4(normals[vertex], 0)
            let normal = SIMD3(transformedNormal.x, transformedNormal.y, transformedNormal.z)
            let length = simd_length(normal)
            guard Self.isFinite(position), length.isFinite, length > 0
            else { throw USDZImportError.invalidGeometry(mesh.name) }
            let bindNormal = SIMD4(normal / length, 0)
            bindPositions.append(SIMD3(position.x, position.y, position.z))
            bindNormals.append(SIMD3(bindNormal.x, bindNormal.y, bindNormal.z))
            var total: Float = 0
            var posedPosition = SIMD4<Float>.zero
            var posedNormal = SIMD4<Float>.zero
            for lane in 0 ..< laneCount
            {
                let joint = Int(indices.dataStart.loadUnaligned(fromByteOffset: vertex * indices.stride + lane * 2, as: UInt16.self))
                let weight = weights.dataStart.loadUnaligned(fromByteOffset: vertex * weights.stride + lane * 4, as: Float.self)
                guard remapping.indices.contains(joint), weight.isFinite, weight >= 0 else { throw USDZImportError.invalidGeometry(mesh.name) }
                let mapped = remapping[joint]
                influences.append(.init(joint: mapped, weight: weight))
                if weight > 0
                {
                    let startPoint = blendShapes == nil ? position : SIMD4(initialPositions[vertex], 1)
                    let startNormal = blendShapes == nil ? bindNormal : SIMD4(initialNormals[vertex], 0)
                    posedPosition += (prepared.startMatrices[Int(mapped)] * startPoint) * weight
                    posedNormal += (prepared.startNormals[Int(mapped)] * startNormal) * weight
                }
                total += weight
            }
            // USD skinning sums authored weights. Keep the same values and
            // require normalized influences for a shared scene-space palette.
            guard abs(total - 1) <= 0.001 else { throw USDZImportError.invalidGeometry(mesh.name) }
            let direction = SIMD3(posedNormal.x, posedNormal.y, posedNormal.z)
            let posedLength = simd_length(direction)
            guard Self.isFinite(posedPosition), posedLength.isFinite, posedLength > 0
            else { throw USDZImportError.invalidGeometry(mesh.name) }
            posedPositions.append(SIMD3(posedPosition.x, posedPosition.y, posedPosition.z))
            posedNormals.append(direction / posedLength)
        }
        preparedRigs[skeletonPath] = prepared
        let skin = USDZMeshSkin(skeletonPath: skeletonPath, positions: bindPositions, normals: bindNormals, influencesPerVertex: laneCount, influences: influences, blendShapes: includeAnimation ? blendShapes : nil)
        return ReferencePose(skin: skin, positions: posedPositions, normals: posedNormals, worldTransform: prepared.worldTransform, rigBytes: rigBytes)
    }

    /// A masked slot has no MDLMesh to drive readReferencePose. Resolve its
    /// own animation from the skeleton and charge it to the same decode budget.
    mutating func readSharedRigs(_ cast: USDSharedCast, remainingBytes: Int) throws -> Int
    {
        let template = USDSharedCast.template + "/Rig"
        guard mocapVisibility.count == cast.slotCount, preparedRigs[template]?.animation != nil,
              Set(mocapVisibility.values.compactMap(\.trackID)).count == cast.slotCount,
              let reference = asset.object(atPath: template) as? MDLSkeleton
        else { throw USDZImportError.invalidGeometry(template) }
        var bytes = 0
        for slot in mocapVisibility.keys.sorted() where slot != USDSharedCast.template
        {
            try Task.checkCancellation()
            let path = slot + "/Rig"
            guard let skeleton = asset.object(atPath: path) as? MDLSkeleton,
                  skeleton.jointPaths == reference.jointPaths,
                  let binding = skeleton.components.first(where: { $0 is MDLAnimationBindComponent }) as? MDLAnimationBindComponent,
                  let animation = binding.jointAnimation as? MDLPackedJointAnimation,
                  animation.name == path + "/Motion"
            else { throw USDZImportError.invalidGeometry(path) }
            let rig = try prepareRig(
                skeleton, map: jointMaps[path], animationPath: animation.name, animation: animation,
                jointIndices: Self.indicesByPath(skeleton.jointPaths), duration: asset.endTime - start,
                remainingBytes: remainingBytes - bytes
            )
            preparedRigs[path] = rig
            bytes += rig.byteCount
        }
        return bytes
    }

    private func prepareRig(
        _ skeleton: MDLSkeleton,
        map: USDZSkeleton.JointMap?,
        animationPath: String?,
        animation: MDLPackedJointAnimation?,
        jointIndices: [String: Int],
        duration: TimeInterval,
        remainingBytes: Int
    ) throws -> PreparedRig
    {
        let rest = skeleton.jointRestTransforms.float4x4Array
        let bind = skeleton.jointBindTransforms.float4x4Array
        guard rest.count == jointIndices.count, bind.count == jointIndices.count
        else { throw USDZImportError.invalidGeometry(skeleton.name) }
        guard jointIndices.count * 160 <= remainingBytes else { throw USDZImportError.capacityExceeded }
        var joints: [USDZSkeleton.Joint] = []
        for (index, path) in skeleton.jointPaths.enumerated()
        {
            var parentPath = path
            var parent: Int?
            while parent == nil, let slash = parentPath.lastIndex(of: "/")
            {
                parentPath = String(parentPath[..<slash])
                parent = jointIndices[parentPath]
            }
            let restTransform = normalizedTransform(rest[index])
            let bindTransform = normalizedTransform(bind[index])
            guard parent.map({ $0 < index }) ?? true, Self.isInvertible(restTransform), Self.isInvertible(bindTransform)
            else { throw USDZImportError.invalidGeometry(skeleton.name) }
            var inverseBind = simd_inverse(bindTransform)
            // Inverting a valid affine matrix can round the homogeneous 1.
            inverseBind.columns.0.w = 0
            inverseBind.columns.1.w = 0
            inverseBind.columns.2.w = 0
            inverseBind.columns.3.w = 1
            guard Self.isInvertible(inverseBind) else { throw USDZImportError.invalidTransform(skeleton.name) }
            joints.append(.init(path: path, parent: parent, localReferenceTransform: restTransform, inverseBindTransform: inverseBind))
        }
        var worldTransform = matrix_identity_float4x4
        var current: MDLObject? = skeleton
        var depth = 0
        while let object = current
        {
            guard depth < 128 else { throw USDZImportError.capacityExceeded }
            if let local = object.transform
            {
                guard let matrix = local.localTransform?(atTime: start) else { throw USDZImportError.invalidTransform(skeleton.name) }
                worldTransform = matrix * worldTransform
                if local.resetsTransform { break }
            }
            current = object.parent
            depth += 1
        }
        worldTransform = basis * normalizedTransform(worldTransform)
        guard Self.isInvertible(worldTransform) else { throw USDZImportError.invalidTransform(skeleton.name) }
        let reference = map.map { USDZSkeleton(animationPath: animationPath, worldTransform: worldTransform, joints: joints, coMotionJointMap: $0) }
        if let reference, reference.byteCount > remainingBytes { throw USDZImportError.capacityExceeded }
        let clip = try animation.map
        {
            try makeClip(
                $0,
                joints: joints,
                jointIndices: jointIndices,
                worldTransform: worldTransform,
                duration: duration,
                remainingBytes: remainingBytes - (reference?.byteCount ?? 0),
                visibility: skeleton.path.lastIndex(of: "/").flatMap { mocapVisibility[String(skeleton.path[..<$0])] }
            )
        }
        var palette: [simd_float4x4] = []
        if let clip { palette = try clip.jointMatrices(at: 0) }
        else
        {
            var transforms: [simd_float4x4] = []
            for joint in joints
            {
                let parent = joint.parent.map { transforms[$0] } ?? matrix_identity_float4x4
                let transform = parent * joint.localReferenceTransform
                transforms.append(transform)
                palette.append(transform * joint.inverseBindTransform)
            }
        }
        guard palette.allSatisfy(Self.isInvertible) else { throw USDZImportError.invalidTransform(skeleton.name) }
        return PreparedRig(
            skeleton: reference,
            animation: clip,
            worldTransform: worldTransform,
            byteCount: (reference?.byteCount ?? 0) + (clip?.byteCount ?? 0),
            startMatrices: palette,
            startNormals: palette.map { simd_transpose(simd_inverse($0)) }
        )
    }

    private func makeClip(
        _ animation: MDLPackedJointAnimation,
        joints: [USDZSkeleton.Joint],
        jointIndices: [String: Int],
        worldTransform: simd_float4x4,
        duration: TimeInterval,
        remainingBytes: Int,
        visibility: USDZRigVisibility?
    ) throws -> USDZSkeletalRig
    {
        let trackCount = animation.jointPaths.count
        guard (1 ... Self.maximumJoints).contains(trackCount) else { throw USDZImportError.capacityExceeded }
        let trackIndices = try Self.indicesByPath(animation.jointPaths)
        guard trackIndices.keys.allSatisfy({ jointIndices[$0] != nil }),
              animation.translations.elementCount == trackCount,
              animation.rotations.elementCount == trackCount,
              animation.scales.elementCount == trackCount
        else { throw USDZImportError.invalidGeometry(animation.name) }
        let sampleCounts = [animation.translations.timeSampleCount, animation.rotations.timeSampleCount, animation.scales.timeSampleCount]
        guard sampleCounts.allSatisfy({ (1 ... Self.maximumSamples).contains($0) }),
              joints.count * 160 + sampleCounts.reduce(0, +) * (8 + trackCount * 16) + (visibility?.byteCount ?? 0) <= remainingBytes
        else { throw USDZImportError.capacityExceeded }
        var tracks = [Int?](repeating: nil, count: joints.count)
        for (path, index) in jointIndices { tracks[index] = trackIndices[path] }
        let clipJoints = zip(joints, tracks).map
        { joint, track in
            USDZSkeletalRig.Joint(parent: joint.parent, track: track, restTransform: .init(joint.localReferenceTransform), inverseBindTransform: .init(joint.inverseBindTransform))
        }
        let translations = try readChannel(animation.translations, trackCount: trackCount)
        { time in animation.translations.float3Array(atTime: time).map { SIMD4($0 * unitScale, 0) } }
        let rotations = try readChannel(animation.rotations, trackCount: trackCount)
        { time in
            try animation.rotations.floatQuaternionArray(atTime: time).map
            { value in
                let length = simd_length(value.vector)
                guard length.isFinite, length > 0 else { throw USDZImportError.invalidGeometry(animation.name) }
                return value.vector / length
            }
        }
        let rootTracks = Set(clipJoints.compactMap { $0.parent == nil ? $0.track : nil })
        let scales = try readChannel(animation.scales, trackCount: trackCount)
        { time in
            let sampleTime = time - start
            let upperSampleTime = time.nextUp - start
            // Model I/O can round the scale key one representable step before its USD visibility key.
            let hidden = visibility?.isVisible(at: sampleTime) == false
                || (upperSampleTime.isFinite && visibility?.isVisible(at: upperSampleTime) == false)
            return try animation.scales.float3Array(atTime: time).enumerated().map
            { track, value in
                if hidden, rootTracks.contains(track), value == .zero { return SIMD4(1, 1, 1, 0) }
                guard value.x > 0, value.y > 0, value.z > 0 else { throw USDZImportError.unsupportedContent("nonpositive joint scale") }
                return SIMD4(value, 0)
            }
        }
        return USDZSkeletalRig(
            animationPath: animation.name,
            duration: duration,
            placement: .init(worldTransform),
            joints: clipJoints,
            trackCount: trackCount,
            translations: translations,
            rotations: rotations,
            scales: scales,
            visibility: visibility
        )
    }

    private func readChannel(_ channel: MDLAnimatedValue, trackCount: Int, sample: (TimeInterval) throws -> [SIMD4<Float>]) throws -> USDZSkeletalRig.Channel
    {
        let sourceTimes = channel.keyTimes.map(\.doubleValue)
        guard sourceTimes.count == channel.timeSampleCount else { throw USDZImportError.invalidSourceMetadata }
        var times: [TimeInterval] = []
        var values: [SIMD4<Float>] = []
        values.reserveCapacity(sourceTimes.count * trackCount)
        for time in sourceTimes
        {
            try Task.checkCancellation()
            let offset = time - start
            guard offset.isFinite, times.last.map({ $0 < offset }) ?? true else { throw USDZImportError.invalidSourceMetadata }
            let key = try sample(time)
            guard key.count == trackCount, key.allSatisfy(Self.isFinite) else { throw USDZImportError.invalidSourceMetadata }
            times.append(offset)
            values.append(contentsOf: key)
        }
        return USDZSkeletalRig.Channel(times: times, values: values, holdsSamples: channel.interpolation == .constant)
    }

    private func normalizedTransform(_ source: simd_float4x4) -> simd_float4x4
    {
        var result = source
        result.columns.3 = SIMD4(source.columns.3.x * unitScale, source.columns.3.y * unitScale, source.columns.3.z * unitScale, source.columns.3.w)
        return result
    }

    private static func indicesByPath(_ paths: [String]) throws -> [String: Int]
    {
        var result: [String: Int] = [:]
        for (index, path) in paths.enumerated()
        {
            guard path.isEmpty == false, result.updateValue(index, forKey: path) == nil
            else { throw USDZImportError.invalidGeometry(path) }
        }
        return result
    }

    private static func fits(_ attribute: MDLVertexAttributeData, byteCount: Int, count: Int) -> Bool
    {
        count > 0 && attribute.stride >= byteCount && attribute.bufferSize >= byteCount
            && count - 1 <= (attribute.bufferSize - byteCount) / attribute.stride
    }

    private static func isFinite(_ value: SIMD4<Float>) -> Bool
    {
        value.x.isFinite && value.y.isFinite && value.z.isFinite && value.w.isFinite
    }

    private static func isInvertible(_ value: simd_float4x4) -> Bool
    {
        let determinant = simd_determinant(value)
        return isFinite(value.columns.0) && isFinite(value.columns.1) && isFinite(value.columns.2) && isFinite(value.columns.3)
            && value.columns.0.w == 0 && value.columns.1.w == 0 && value.columns.2.w == 0 && value.columns.3.w == 1
            && determinant.isFinite && determinant != 0
    }
}
