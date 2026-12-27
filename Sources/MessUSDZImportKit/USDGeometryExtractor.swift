import CoreGraphics
import Foundation
import ModelIO
import simd

/// Owns mutable Model I/O graphs only for the duration of one import. The caller
/// stages the source through its host file-access adapter before entering this boundary.
actor USDGeometryExtractor
{
    init() {}

    func extractManagedModel(
        sourceURL: URL,
        skeletalSourceURL: URL?,
        includeSkeletalAnimation: Bool,
        description: USDStageDescription,
        limits: USDZImportLimits
    ) async throws -> USDGeometryExtraction
    {
        try Task.checkCancellation()
        guard sourceURL.isFileURL,
              ["usdz", "usdc"].contains(sourceURL.pathExtension.lowercased()),
              MDLAsset.canImportFileExtension(sourceURL.pathExtension)
        else { throw USDZImportError.unsupportedExtension }
        let metadata = description.metadata
        let unitScale = Float(metadata.metersPerUnit)
        guard metadata.metersPerUnit.isFinite,
              unitScale.isFinite, unitScale > 0,
              metadata.sampleTime.isFinite
        else { throw USDZImportError.invalidSourceMetadata }
        try Task.checkCancellation()

        // Framework-owned parsing is the only file access here. All explicit
        // file operations, staging and security scope remain with the host.
        let asset = MDLAsset(url: sourceURL)
        try Task.checkCancellation()

        let basis: simd_float4x4
        switch metadata.upAxis
        {
            case .x:
                basis = simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1)))
            case .y:
                basis = matrix_identity_float4x4
            case .z:
                basis = simd_float4x4(simd_quatf(angle: -.pi / 2, axis: SIMD3<Float>(1, 0, 0)))
        }
        var skeletalReader: USDSkeletalGeometryReader?
        if let skeletalSourceURL, description.skinnableMeshPaths.isEmpty == false,
           includeSkeletalAnimation || !description.jointMaps.isEmpty || !description.meshRegions.isEmpty
        {
            skeletalReader = USDSkeletalGeometryReader(
                asset: MDLAsset(url: skeletalSourceURL),
                basis: basis,
                unitScale: unitScale,
                start: metadata.sampleTime,
                includeAnimation: includeSkeletalAnimation,
                jointMaps: description.jointMaps,
                mocapVisibility: description.mocapVisibility
            )
        }
        var nodes: [USDNativeNode] = []
        var cameras: [String: USDZCamera] = [:]
        var usedRigs = Set<String>()
        var issues: [USDZImportIssue] = []
        var observedMeshPaths = Set<String>()
        var geometryByteCount = 0
        var vertexCount = 0
        var triangleCount = 0
        var minimum = SIMD3<Float>(repeating: .infinity)
        var maximum = SIMD3<Float>(repeating: -.infinity)

        func visit(
            _ object: MDLObject,
            parentID: UUID?,
            parentWorldTransform: simd_float4x4,
            depth: Int
        ) throws
        {
            try Task.checkCancellation()
            guard nodes.count < limits.maximumNodes, depth < 128
            else { throw USDZImportError.capacityExceeded }
            // Reading the native path assigns names to unnamed objects before
            // their display name is copied. This is not necessarily a USD prim path.
            let nativePath = object.path
            if object.instance != nil
            {
                issues.append(USDZImportIssue(stage: .geometry, sourcePath: nativePath, disposition: .subtreeSkipped, reason: .unsupportedContent("native instance")))
                return
            }
            if object is MDLLight || (object is MDLCamera && description.cameraLenses[nativePath] == nil)
            {
                let alreadyReported = description.issues.contains { $0.sourcePath == nativePath && $0.disposition == .sceneContentSkipped }
                if alreadyReported == false
                {
                    issues.append(USDZImportIssue(stage: .geometry, sourcePath: nativePath, disposition: .sceneContentSkipped, reason: .unsupportedContent("camera or light component")))
                }
            }
            let sourceWorldTransform: simd_float4x4
            let localTransform: simd_float4x4
            do
            {
                let sourceLocalTransform: simd_float4x4
                if let transform = object.transform
                {
                    guard let sampledTransform = transform.localTransform?(atTime: metadata.sampleTime)
                    else { throw USDZImportError.invalidTransform(object.name) }
                    sourceLocalTransform = sampledTransform
                }
                else { sourceLocalTransform = matrix_identity_float4x4 }
                let sourceRelativeTransform: simd_float4x4
                if object.transform?.resetsTransform == true
                {
                    guard abs(simd_determinant(parentWorldTransform)) > 0.000_000_1
                    else { throw USDZImportError.invalidTransform(object.name) }
                    sourceWorldTransform = sourceLocalTransform
                    sourceRelativeTransform = simd_inverse(parentWorldTransform) * sourceLocalTransform
                }
                else
                {
                    sourceWorldTransform = parentWorldTransform * sourceLocalTransform
                    sourceRelativeTransform = sourceLocalTransform
                }
                guard Self.matrixIsFinite(sourceWorldTransform), Self.matrixIsFinite(sourceRelativeTransform),
                      abs(sourceRelativeTransform.columns.0.w) < 0.000_001,
                      abs(sourceRelativeTransform.columns.1.w) < 0.000_001,
                      abs(sourceRelativeTransform.columns.2.w) < 0.000_001,
                      abs(sourceRelativeTransform.columns.3.w - 1) < 0.000_001
                else { throw USDZImportError.invalidTransform(object.name) }
                var convertedTransform = sourceRelativeTransform
                convertedTransform.columns.3.x *= unitScale
                convertedTransform.columns.3.y *= unitScale
                convertedTransform.columns.3.z *= unitScale
                if parentID == nil { convertedTransform = basis * convertedTransform }
                guard Self.matrixIsFinite(convertedTransform) else { throw USDZImportError.invalidTransform(object.name) }
                localTransform = convertedTransform
            }
            catch let reason as USDZImportError
            {
                issues.append(USDZImportIssue(stage: .geometry, sourcePath: nativePath, disposition: .subtreeSkipped, reason: reason))
                return
            }
            if let lens = description.cameraLenses[nativePath], object is MDLCamera
            {
                var cameraWorld = sourceWorldTransform
                cameraWorld.columns.3.x *= unitScale
                cameraWorld.columns.3.y *= unitScale
                cameraWorld.columns.3.z *= unitScale
                cameraWorld = basis * cameraWorld
                let determinant = simd_determinant(cameraWorld)
                if Self.matrixIsFinite(cameraWorld), determinant.isFinite, determinant != 0
                {
                    cameras[nativePath] = USDZCamera(path: nativePath, name: lens.name, worldTransform: cameraWorld, projection: lens.projection, aspectRatio: lens.aspectRatio, nearClipMeters: lens.nearClipMeters, farClipMeters: lens.farClipMeters)
                }
            }
            let nodeID = UUID()
            var parts: [USDNativeMeshPart] = []
            if let frozenMesh = object as? MDLMesh
            {
                if let meshPath = description.meshPath(nativePath), let plan = description.meshes[meshPath]
                {
                    observedMeshPaths.insert(meshPath)
                    if plan.skipReason == nil
                    {
                        do
                        {
                            var mesh = frozenMesh
                            var animated: USDSkeletalGeometryReader.ReferencePose?
                            let original = description.skinnableMeshPaths.contains(meshPath)
                                ? skeletalReader?.asset.object(atPath: meshPath) as? MDLMesh : nil
                            if let original, includeSkeletalAnimation || !description.jointMaps.isEmpty
                            {
                                do
                                {
                                    guard original.vertexCount <= limits.maximumVerticesPerMesh else { throw USDZImportError.capacityExceeded }
                                    let positions = try Self.readVectors(mesh: original, name: MDLVertexAttributePosition).map { $0 * unitScale }
                                    // Model I/O hides normals when it attaches a blend component.
                                    // For this profile the bridge strips the binding on the private
                                    // mesh without posing it. Verify the bind order before pairing.
                                    let normals: [SIMD3<Float>]
                                    if plan.blendShapes != nil
                                    {
                                        guard frozenMesh.vertexCount == original.vertexCount,
                                              try Self.readVectors(mesh: frozenMesh, name: MDLVertexAttributePosition) == positions
                                        else { throw USDZImportError.invalidGeometry(meshPath) }
                                        normals = try Self.readVectors(mesh: frozenMesh, name: MDLVertexAttributeNormal)
                                    }
                                    else { normals = try Self.readVectors(mesh: original, name: MDLVertexAttributeNormal) }
                                    guard normals.count == positions.count else { throw USDZImportError.invalidGeometry(meshPath) }
                                    if let pose = try skeletalReader?.readReferencePose(original, positions: positions, normals: normals, remainingBytes: limits.maximumDecodedBytes - geometryByteCount, blendShapes: plan.blendShapes)
                                    {
                                        mesh = original
                                        animated = pose
                                        geometryByteCount += pose.rigBytes
                                    }
                                }
                                catch let reason as USDZImportError
                                {
                                    if case .capacityExceeded = reason { throw reason }
                                    issues.append(USDZImportIssue(stage: .geometry, sourcePath: meshPath, disposition: .sceneContentSkipped, reason: reason))
                                }
                            }
                            // The native static baker excludes blend shapes. Never
                            // fall back to a raw bind mesh if preparation failed.
                            if plan.blendShapes != nil, animated == nil { throw USDZImportError.unsupportedContent("missing blend shape binding") }
                            guard mesh.vertexCount <= limits.maximumVerticesPerMesh else { throw USDZImportError.capacityExceeded }
                            guard mesh.vertexCount >= 3,
                                  let submeshes = mesh.submeshes as? [MDLSubmesh], submeshes.isEmpty == false
                            else { throw USDZImportError.invalidGeometry(mesh.name) }
                            let positions = try animated?.positions ?? Self.readVectors(mesh: mesh, name: MDLVertexAttributePosition)
                            let normals: [SIMD3<Float>]?
                            if let animated { normals = description.sharedCast == nil ? animated.normals : animated.skin.normals }
                            else if mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3) != nil
                            { normals = try Self.readVectors(mesh: mesh, name: MDLVertexAttributeNormal) }
                            else { normals = nil }
                            var colors: [SIMD4<Float>]?
                            if let attribute = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeColor, as: .float4)
                            {
                                guard Self.attributeIsValid(attribute: attribute, count: mesh.vertexCount, componentCount: 4) else { throw USDZImportError.invalidGeometry(mesh.name) }
                                var values: [SIMD4<Float>] = []
                                values.reserveCapacity(mesh.vertexCount)
                                for vertex in 0 ..< mesh.vertexCount
                                {
                                    if vertex.isMultiple(of: 1024) { try Task.checkCancellation() }
                                    let p = attribute.dataStart.advanced(by: vertex * attribute.stride)
                                    let color = SIMD4<Float>(p.loadUnaligned(as: Float.self), p.loadUnaligned(fromByteOffset: 4, as: Float.self), p.loadUnaligned(fromByteOffset: 8, as: Float.self), p.loadUnaligned(fromByteOffset: 12, as: Float.self))
                                    guard (0 ..< 4).allSatisfy({ color[$0].isFinite && color[$0] >= 0 }) else { throw USDZImportError.invalidGeometry(mesh.name) }
                                    values.append(color)
                                }
                                colors = values
                            }
                            let coordinates = try Self.readTextureCoordinates(mesh)
                            let normalizedPositions: [SIMD3<Float>]
                            if let animated { normalizedPositions = description.sharedCast == nil ? animated.positions : animated.skin.positions }
                            else
                            {
                                var values: [SIMD3<Float>] = []
                                values.reserveCapacity(mesh.vertexCount)
                                for (vertexIndex, position) in positions.enumerated()
                                {
                                    if vertexIndex.isMultiple(of: 1024) { try Task.checkCancellation() }
                                    let converted = position * unitScale
                                    guard converted.x.isFinite, converted.y.isFinite, converted.z.isFinite
                                    else { throw USDZImportError.invalidGeometry(mesh.name) }
                                    values.append(converted)
                                }
                                normalizedPositions = values
                            }
                            var generatedVertexCount = 0
                            for submesh in submeshes
                            {
                                try Task.checkCancellation()
                                do
                                {
                                    let indices = try Self.readIndices(submesh, maximumCount: limits.maximumIndicesPerPart)
                                    let geometry: USDZMesh
                                    let correspondence: USDZMeshPart.VertexCorrespondence
                                    if let normals
                                    {
                                        guard let value = USDZMesh(positions: normalizedPositions, normals: normals, triangleIndices: indices, textureCoordinates: coordinates, colors: colors)
                                        else { throw USDZImportError.invalidGeometry(submesh.name) }
                                        geometry = value
                                        correspondence = .nativeOrder
                                    }
                                    else
                                    {
                                        geometry = try USDFlatMeshBuilder.makeMesh(
                                            positions: normalizedPositions,
                                            triangleIndices: indices,
                                            textureCoordinates: coordinates,
                                            colors: colors,
                                            maximumVertexCount: limits.maximumVerticesPerMesh - generatedVertexCount,
                                            maximumDecodedBytes: limits.maximumDecodedBytes - geometryByteCount,
                                            name: submesh.name
                                        )
                                        generatedVertexCount += geometry.vertexCount
                                        correspondence = .remapped(indices)
                                    }
                                    let byteCount = geometry.byteCount + (animated?.skin.byteCount ?? 0) + (normals == nil ? indices.count * MemoryLayout<UInt32>.stride : 0)
                                    guard byteCount <= limits.maximumDecodedBytes - geometryByteCount
                                    else { throw USDZImportError.capacityExceeded }
                                    var partMinimum = SIMD3<Float>(repeating: .infinity)
                                    var partMaximum = SIMD3<Float>(repeating: -.infinity)
                                    for (indexOffset, index) in indices.enumerated()
                                    {
                                        if indexOffset.isMultiple(of: 1024) { try Task.checkCancellation() }
                                        let world: SIMD4<Float>
                                        if let animated { world = animated.worldTransform * SIMD4(normalizedPositions[Int(index)], 1) }
                                        else
                                        {
                                            let sourceWorldPosition = sourceWorldTransform * SIMD4<Float>(positions[Int(index)], 1)
                                            world = basis * SIMD4<Float>(sourceWorldPosition.x * unitScale, sourceWorldPosition.y * unitScale, sourceWorldPosition.z * unitScale, 1)
                                        }
                                        let point = SIMD3<Float>(world.x, world.y, world.z)
                                        guard point.x.isFinite, point.y.isFinite, point.z.isFinite
                                        else { throw USDZImportError.invalidGeometry(submesh.name) }
                                        partMinimum = simd_min(partMinimum, point)
                                        partMaximum = simd_max(partMaximum, point)
                                    }
                                    var frozenRegionMatches = false
                                    if animated == nil, submeshes.count == 1, let original,
                                       let region = description.meshRegions[meshPath]
                                    {
                                        frozenRegionMatches = (try? Self.verifyFrozenRegion(
                                            region,
                                            original: original,
                                            geometry: geometry,
                                            maximumIndices: limits.maximumIndicesPerPart
                                        )) == true
                                        try Task.checkCancellation()
                                    }
                                    parts.append(USDNativeMeshPart(
                                        vertexCorrespondence: correspondence,
                                        name: submesh.name,
                                        materialName: submesh.material?.name,
                                        geometry: geometry,
                                        skin: animated?.skin,
                                        frozenRegionMatches: frozenRegionMatches
                                    ))
                                    if let animated { usedRigs.insert(animated.skin.skeletonPath) }
                                    minimum = simd_min(minimum, partMinimum)
                                    maximum = simd_max(maximum, partMaximum)
                                    geometryByteCount += byteCount
                                    vertexCount += geometry.vertexCount
                                    triangleCount += indices.count / 3
                                }
                                catch let reason as USDZImportError
                                {
                                    if case .capacityExceeded = reason { throw reason }
                                    issues.append(USDZImportIssue(stage: .geometry, sourcePath: nativePath + "/" + submesh.name, disposition: .meshSkipped, reason: reason))
                                }
                            }
                        }
                        catch let reason as USDZImportError
                        {
                            if case .capacityExceeded = reason { throw reason }
                            issues.append(USDZImportIssue(stage: .geometry, sourcePath: meshPath, disposition: .meshSkipped, reason: reason))
                        }
                    }
                }
                else
                {
                    issues.append(USDZImportIssue(stage: .geometry, sourcePath: nativePath, disposition: .meshSkipped, reason: .unsupportedContent("native mesh has no authored USD mesh match")))
                }
            }
            nodes.append(USDNativeNode(
                id: nodeID,
                parentID: parentID,
                name: object.name,
                nativePath: nativePath,
                isEnabled: object.hidden == false,
                localTransform: localTransform,
                parts: parts
            ))
            for child in object.children.objects
            {
                try visit(child, parentID: nodeID, parentWorldTransform: sourceWorldTransform, depth: depth + 1)
            }
        }

        for objectIndex in 0 ..< asset.count
        {
            let object = asset.object(at: objectIndex)
            try visit(object, parentID: nil, parentWorldTransform: matrix_identity_float4x4, depth: 0)
        }
        try Task.checkCancellation()
        if let cast = description.sharedCast
        {
            guard let bytes = try skeletalReader?.readSharedRigs(cast, remainingBytes: limits.maximumDecodedBytes - geometryByteCount)
            else { throw USDZImportError.invalidGeometry(USDSharedCast.template) }
            geometryByteCount += bytes
            for slot in description.mocapVisibility.keys { usedRigs.insert(slot + "/Rig") }
        }
        for path in description.cameraLenses.keys.sorted() where cameras[path] == nil
        {
            issues.append(USDZImportIssue(stage: .geometry, sourcePath: path, disposition: .sceneContentSkipped, reason: .unsupportedContent("no usable camera transform was extracted")))
        }
        return USDGeometryExtraction(
            sourceMetadata: metadata,
            nodes: nodes,
            cameras: cameras.values.sorted { $0.path < $1.path },
            skeletons: skeletalReader?.skeletons.filter { usedRigs.contains($0.key) } ?? [:],
            skeletalRigs: skeletalReader?.rigs.filter { usedRigs.contains($0.key) } ?? [:],
            issues: issues + (skeletalReader?.issues ?? []),
            observedMeshPaths: observedMeshPaths,
            minimum: SIMD3<Float>(x: minimum.x, y: minimum.y, z: minimum.z),
            maximum: SIMD3<Float>(x: maximum.x, y: maximum.y, z: maximum.z),
            vertexCount: vertexCount,
            triangleCount: triangleCount,
            geometryByteCount: geometryByteCount
        )
    }

    /// Start-pose baking changes positions but retains the source triangle topology.
    /// Validate the tag against the original bind mesh and compare the two native orders.
    private static func verifyFrozenRegion(
        _ region: USDMeshRegionPlan,
        original: MDLMesh,
        geometry: USDZMesh,
        maximumIndices: Int
    ) throws -> Bool
    {
        guard original.vertexCount == geometry.vertexCount,
              let submeshes = original.submeshes as? [MDLSubmesh], submeshes.count == 1,
              let coordinates = geometry.textureCoordinates,
              try readTextureCoordinates(original) == coordinates,
              let source = submeshes.first, try readIndices(source, maximumCount: maximumIndices) == geometry.triangleIndices
        else { return false }
        return try region.matches(
            positions: readVectors(mesh: original, name: MDLVertexAttributePosition),
            coordinates: coordinates,
            indices: geometry.triangleIndices
        )
    }

    private static func readTextureCoordinates(_ mesh: MDLMesh) throws -> [SIMD2<Float>]?
    {
        guard let attribute = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeTextureCoordinate, as: .float2)
        else { return nil }
        guard attributeIsValid(attribute: attribute, count: mesh.vertexCount, componentCount: 2)
        else { throw USDZImportError.invalidGeometry(mesh.name) }
        var values: [SIMD2<Float>] = []
        values.reserveCapacity(mesh.vertexCount)
        for vertexIndex in 0 ..< mesh.vertexCount
        {
            if vertexIndex.isMultiple(of: 1024) { try Task.checkCancellation() }
            let offset = vertexIndex * attribute.stride
            let value = SIMD2<Float>(
                attribute.dataStart.loadUnaligned(fromByteOffset: offset, as: Float.self),
                attribute.dataStart.loadUnaligned(fromByteOffset: offset + 4, as: Float.self)
            )
            guard value.x.isFinite, value.y.isFinite else { throw USDZImportError.invalidGeometry(mesh.name) }
            values.append(value)
        }
        return values
    }

    private static func readVectors(
        mesh: MDLMesh,
        name: String
    ) throws -> [SIMD3<Float>]
    {
        guard let attribute = mesh.vertexAttributeData(forAttributeNamed: name, as: .float3),
              attributeIsValid(attribute: attribute, count: mesh.vertexCount, componentCount: 3)
        else { throw USDZImportError.invalidGeometry("\(mesh.name): invalid \(name) vertex data") }
        var vectors: [SIMD3<Float>] = []
        vectors.reserveCapacity(mesh.vertexCount)
        for vertexIndex in 0 ..< mesh.vertexCount
        {
            if vertexIndex.isMultiple(of: 1024) { try Task.checkCancellation() }
            let offset = vertexIndex * attribute.stride
            let vector = SIMD3<Float>(attribute.dataStart.loadUnaligned(fromByteOffset: offset, as: Float.self), attribute.dataStart.loadUnaligned(fromByteOffset: offset + 4, as: Float.self), attribute.dataStart.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
            guard vector.x.isFinite, vector.y.isFinite, vector.z.isFinite
            else { throw USDZImportError.invalidGeometry("\(mesh.name): non-finite \(name) at vertex \(vertexIndex)") }
            if name == MDLVertexAttributeNormal, simd_length_squared(vector) <= 0.000_001
            { throw USDZImportError.invalidGeometry("\(mesh.name): zero-length normal at vertex \(vertexIndex)") }
            vectors.append(vector)
        }
        return vectors
    }

    private static func attributeIsValid(
        attribute: MDLVertexAttributeData,
        count: Int,
        componentCount: Int
    ) -> Bool
    {
        let componentBytes = componentCount * MemoryLayout<Float>.size
        guard count > 0, attribute.stride >= componentBytes,
              count - 1 <= (Int.max - componentBytes) / attribute.stride
        else { return false }
        return (count - 1) * attribute.stride + componentBytes <= attribute.bufferSize
    }

    private static func readIndices(_ submesh: MDLSubmesh, maximumCount: Int) throws -> [UInt32]
    {
        guard submesh.indexCount <= maximumCount else { throw USDZImportError.capacityExceeded }
        guard submesh.geometryType == .triangles,
              submesh.indexCount >= 3,
              submesh.indexCount.isMultiple(of: 3)
        else { throw USDZImportError.invalidGeometry(submesh.name) }
        let indexSize: Int
        switch submesh.indexType
        {
            case .uInt8: indexSize = 1
            case .uInt16: indexSize = 2
            case .uInt32: indexSize = 4
            default: throw USDZImportError.unsupportedContent(submesh.name)
        }
        guard submesh.indexCount * indexSize <= submesh.indexBuffer.length
        else { throw USDZImportError.invalidGeometry(submesh.name) }
        let map = submesh.indexBuffer.map()
        var indices: [UInt32] = []
        indices.reserveCapacity(submesh.indexCount)
        for index in 0 ..< submesh.indexCount
        {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            let offset = index * indexSize
            switch submesh.indexType
            {
                case .uInt8:
                    indices.append(UInt32(map.bytes.loadUnaligned(fromByteOffset: offset, as: UInt8.self)))
                case .uInt16:
                    indices.append(UInt32(map.bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
                case .uInt32:
                    indices.append(map.bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                default:
                    throw USDZImportError.unsupportedContent(submesh.name)
            }
        }
        return indices
    }

    private static func matrixIsFinite(_ matrix: simd_float4x4) -> Bool
    {
        for column in [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3]
        {
            if column.x.isFinite == false || column.y.isFinite == false || column.z.isFinite == false || column.w.isFinite == false { return false }
        }
        return true
    }
}
