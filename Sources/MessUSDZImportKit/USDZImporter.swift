import Foundation
import simd
import ZIPFoundation

/// Coordinates CPU import work on worker actors. Callers provide a stable, accessible local file and own its lifetime.
public actor USDZImporter
{
    private let fileAccess: any USDZFileAccess
    private let limits: USDZImportLimits
    private let requiresCompactMocapScenes: Bool
    private let shareMocapGeometry: Bool
    private let exportMember: USDZExportMember?
    private let reader = USDStageReader()
    private let extractor = USDGeometryExtractor()

    /// When requested, reject older Creator MOCAP SCENE exports before geometry preparation.
    /// With skeletal animation enabled, shareMocapGeometry returns one bind mesh
    /// per common surface. Hosts must evaluate each rig even for its first frame.
    public init(fileAccess: any USDZFileAccess, limits: USDZImportLimits = .standard, requiresCompactMocapScenes: Bool = false, shareMocapGeometry: Bool = false, exportMember: USDZExportMember? = nil)
    {
        self.exportMember = exportMember
        self.fileAccess = fileAccess
        self.limits = limits
        self.requiresCompactMocapScenes = requiresCompactMocapScenes
        self.shareMocapGeometry = shareMocapGeometry
    }

    /// When texture pixels are omitted, authored material/map metadata remains
    /// available and images is empty. Hosts must omit image-map rendering too.
    /// Opt in to preserving supported skeletal animation and its bind data.
    /// Enable includeBlendShapeAnimation to retain rig animation only for files with sparse shapes.
    /// Mapped skeletons can be retained independently of animation samples.
    /// Opt in to returning centered embedded cameras in stage coordinates.
    public func importFile(_ sourceURL: URL, loadTextureImages: Bool = true, includeSkeletalAnimation: Bool = false, includeBlendShapeAnimation: Bool = false, includeMappedSkeletons: Bool = false, includeCameras: Bool = false, progress: @Sendable (USDZImportStage) async -> Void = { _ in }) async throws -> USDZImportResult
    {
        do
        {
            guard limits.isValid else { throw USDZImportError.capacityExceeded }
            try Task.checkCancellation()
            return try await fileAccess.withTemporaryDirectory
            { directory in
                try await self.importFile(
                    sourceURL,
                    geometryURL: directory.appendingPathComponent("pose.usdc"),
                    loadTextureImages: loadTextureImages,
                    includeSkeletalAnimation: includeSkeletalAnimation,
                    includeBlendShapeAnimation: includeBlendShapeAnimation,
                    includeMappedSkeletons: includeMappedSkeletons,
                    includeCameras: includeCameras,
                    progress: progress
                )
            }
        }
        catch is CancellationError { throw CancellationError() }
        catch let failure as USDZImportFailure { throw failure }
        catch { throw USDZImportFailure(stage: .reading, reason: .operationFailed(error.localizedDescription), issues: []) }
    }

    private func importFile(_ sourceURL: URL, geometryURL: URL, loadTextureImages: Bool, includeSkeletalAnimation: Bool, includeBlendShapeAnimation: Bool, includeMappedSkeletons: Bool, includeCameras: Bool, progress: @Sendable (USDZImportStage) async -> Void) async throws -> USDZImportResult
    {
        var stage = USDZImportStage.reading
        var issues: [USDZImportIssue] = []
        do
        {
            try Task.checkCancellation()
            await progress(stage)
            guard sourceURL.isFileURL, sourceURL.pathExtension.lowercased() == "usdz"
            else { throw USDZImportError.unsupportedExtension }
            let data = try await fileAccess.readData(sourceURL, maximumBytes: limits.maximumSourceBytes)
            guard data.count <= limits.maximumSourceBytes else { throw USDZImportError.capacityExceeded }
            let archive: Archive
            do { archive = try Archive(data: data, accessMode: .read) }
            catch { throw USDZImportError.invalidArchive }
            try Task.checkCancellation()
            stage = .stage
            await progress(stage)
            let description = try await reader.read(
                sourceURL: sourceURL,
                geometryURL: geometryURL,
                limits: limits,
                includeMappedSkeletons: includeMappedSkeletons,
                includeCameras: includeCameras,
                requiresCompactMocapScenes: requiresCompactMocapScenes,
                includeSkeletalAnimation: includeSkeletalAnimation || includeBlendShapeAnimation,
                shareMocapGeometry: shareMocapGeometry && includeSkeletalAnimation
            )
            issues = description.issues
            stage = .geometry
            await progress(stage)
            let animate = includeSkeletalAnimation || (includeBlendShapeAnimation && description.meshes.values.contains { $0.blendShapes != nil })
            let extraction = try await extractor.extractManagedModel(
                sourceURL: description.geometryURL,
                skeletalSourceURL: animate || includeMappedSkeletons || !description.meshRegions.isEmpty ? (description.sharedCast?.url ?? sourceURL) : nil,
                includeSkeletalAnimation: animate,
                description: description,
                limits: limits
            )
            let retainedSkeletonPaths = Set(extraction.skeletons.keys).union(extraction.skeletalRigs.keys)
            if retainedSkeletonPaths.isEmpty == false
            {
                let paths = Set(extraction.nodes.compactMap
                { node in
                    node.parts.contains { $0.skin != nil } ? description.meshPath(node.nativePath) : nil
                })
                let animationPaths = Set(extraction.skeletalRigs.values.map(\.animationPath))
                issues.removeAll
                { issue in
                    guard issue.disposition == .sceneContentSkipped, case let .unsupportedContent(reason) = issue.reason
                    else { return false }
                    switch reason
                    {
                        case USDStageDescription.bakedSkinIssue: return paths.contains(issue.sourcePath)
                        case "Skeleton": return retainedSkeletonPaths.contains(issue.sourcePath)
                        case "SkelAnimation": return animationPaths.contains(issue.sourcePath)
                        case "SkelRoot": return retainedSkeletonPaths.contains { $0.hasPrefix(issue.sourcePath + "/") }
                        default: return false
                    }
                }
            }
            issues += extraction.issues
            for mesh in description.meshes.values.sorted(by: { $0.path < $1.path }) where mesh.skipReason == nil && extraction.observedMeshPaths.contains(mesh.path) == false
            {
                let coveredBySkippedSubtree = extraction.issues.contains
                {
                    $0.disposition == .subtreeSkipped && (mesh.path == $0.sourcePath || mesh.path.hasPrefix($0.sourcePath + "/"))
                }
                if coveredBySkippedSubtree == false
                {
                    issues.append(USDZImportIssue(stage: .geometry, sourcePath: mesh.path, disposition: .meshSkipped, reason: .unsupportedContent("Model I/O did not expose the authored mesh")))
                }
            }
            guard extraction.triangleCount > 0 else { throw USDZImportError.emptyGeometry }
            stage = .textures
            await progress(stage)
            // Archive[path] starts a fresh linear search for each image.
            // Retain only referenced members and match the first duplicate.
            var textureEntries: [String: Entry] = [:]
            if loadTextureImages
            {
                var needed = Set<String>()
                for material in description.materials.values
                {
                    try Task.checkCancellation()
                    for binding in material.maps.values { needed.formUnion(binding.referencedPaths) }
                }
                if !needed.isEmpty
                {
                    for entry in archive
                    {
                        try Task.checkCancellation()
                        let path = entry.path
                        if needed.remove(path) != nil { textureEntries[path] = entry }
                        if needed.isEmpty { break }
                    }
                }
            }
            var images: [String: USDZImage] = [:]
            var failedImages: [String: USDZImportError] = [:]
            var byteCount = extraction.geometryByteCount
            var exportMemberData: Data?
            if let exportMember, description.exportMetadataJSON != nil
            {
                exportMemberData = try exportMember.read(archive, remainingBytes: limits.maximumDecodedBytes - byteCount)
                byteCount += exportMemberData?.count ?? 0
            }
            var materials = description.materials
            var unresolvedMaterials = description.unresolvedMaterials
            for material in description.materials.values.sorted(by: { $0.path < $1.path }) where loadTextureImages
            {
                try Task.checkCancellation()
                do
                {
                    let paths = material.maps.values.reduce(into: Set<String>()) { $0.formUnion($1.referencedPaths) }
                    for path in paths.sorted() where images[path] == nil
                    {
                        try Task.checkCancellation()
                        if let reason = failedImages[path] { throw reason }
                        let image: USDZImage
                        do { image = try USDImageDecoder.decode(path, entry: textureEntries[path], archive: archive, limits: limits, remainingBytes: limits.maximumDecodedBytes - byteCount) }
                        catch is CancellationError { throw CancellationError() }
                        catch
                        {
                            let reason = (error as? USDZImportError) ?? .invalidTexture(path)
                            if case .capacityExceeded = reason { throw reason }
                            failedImages[path] = reason
                            throw reason
                        }
                        byteCount += image.rgba8Data.count
                        guard byteCount <= limits.maximumDecodedBytes else { throw USDZImportError.capacityExceeded }
                        images[path] = image
                    }
                }
                catch let reason as USDZImportError
                {
                    if case .capacityExceeded = reason { throw reason }
                    materials.removeValue(forKey: material.path)
                    unresolvedMaterials[material.path] = USDZUnresolvedMaterial(path: material.path, name: material.name, reason: reason)
                    issues.append(USDZImportIssue(stage: .textures, sourcePath: material.path, disposition: .materialUnresolved, reason: reason))
                }
            }
            stage = .validating
            await progress(stage)
            var partCountsByMeshPath: [String: Int] = [:]
            for node in extraction.nodes where node.parts.isEmpty == false
            {
                try Task.checkCancellation()
                guard let meshPath = description.meshPath(node.nativePath)
                else { throw USDZImportError.invalidGeometry(node.nativePath) }
                partCountsByMeshPath[meshPath, default: 0] += node.parts.count
            }
            var partOrdinalsByMeshPath: [String: Int] = [:]
            var regionIssues = description.regionIssues
            var nodes: [USDZNode] = []
            for node in extraction.nodes
            {
                try Task.checkCancellation()
                let mesh = description.meshPath(node.nativePath).flatMap { description.meshes[$0] }
                var parts: [USDZMeshPart] = []
                for part in node.parts
                {
                    guard let plan = mesh
                    else { throw USDZImportError.invalidGeometry(node.nativePath) }
                    let meshPath = plan.path
                    var materialPath: String?
                    if plan.bindingIssue == nil
                    {
                        if plan.materialPaths.count == 1
                        {
                            let candidate = plan.materialPaths[0]
                            let name = String(candidate.split(separator: "/").last ?? "")
                            if part.materialName == nil || part.materialName == name { materialPath = candidate }
                        }
                        else if let name = part.materialName
                        {
                            let matches = plan.materialPaths.filter { $0.split(separator: "/").last.map(String.init) == name }
                            if matches.count == 1 { materialPath = matches[0] }
                        }
                        if materialPath == nil
                        {
                            issues.append(USDZImportIssue(stage: .validating, sourcePath: meshPath + "/" + part.name, disposition: .materialUnresolved, reason: .unsupportedContent("material assignment could not be matched")))
                        }
                    }
                    if let path = materialPath
                    {
                        if let material = materials[path]
                        {
                            for binding in material.maps.values
                            {
                                guard let expected = binding.constantVertexColor else { continue }
                                guard let colors = part.geometry.colors,
                                      colors.allSatisfy({ color in binding.channel == "a" ? abs(color.w - expected.w) < 0.00001 : simd_distance(SIMD3(color.x, color.y, color.z), SIMD3(expected.x, expected.y, expected.z)) < 0.00001 })
                                else { throw USDZImportError.unsupportedContent("constant texture tint disagrees with source vertex colors") }
                            }
                        }
                        if let material = materials[path], material.usesVertexColors || material.usesVertexOpacity, part.geometry.colors == nil
                        {
                            materialPath = nil
                            issues.append(USDZImportIssue(stage: .validating, sourcePath: meshPath, disposition: .materialUnresolved, reason: .unsupportedContent("native mesh has no required vertex colors or opacity")))
                        }
                        else if let material = materials[path], material.maps.isEmpty == false, part.geometry.textureCoordinates == nil
                        {
                            materialPath = nil
                            issues.append(USDZImportIssue(stage: .validating, sourcePath: meshPath, disposition: .materialUnresolved, reason: .unsupportedContent("native mesh has no UV coordinates")))
                        }
                        else if materials[path] == nil && unresolvedMaterials[path] == nil
                        {
                            let reason = USDZImportError.unsupportedContent("authored material was not found")
                            unresolvedMaterials[path] = USDZUnresolvedMaterial(path: path, name: String(path.split(separator: "/").last ?? ""), reason: reason)
                            issues.append(USDZImportIssue(stage: .validating, sourcePath: path, disposition: .materialUnresolved, reason: reason))
                        }
                    }
                    let displayName: String
                    if partCountsByMeshPath[meshPath, default: 0] > 1
                    {
                        let ordinal = partOrdinalsByMeshPath[meshPath, default: 0] + 1
                        partOrdinalsByMeshPath[meshPath] = ordinal
                        displayName = "\(plan.displayName) - Part \(ordinal)"
                    }
                    else { displayName = plan.displayName }
                    var regions: [USDZMeshRegion] = []
                    if let regionPlan = description.meshRegions[meshPath]
                    {
                        if partCountsByMeshPath[meshPath] == 1, try part.frozenRegionMatches || regionPlan.matches(part.geometry, skin: part.skin)
                        { regions = regionPlan.regions }
                        else if partCountsByMeshPath[meshPath] == 1 || partOrdinalsByMeshPath[meshPath] == 1
                        { regionIssues.append(.init(sourcePath: meshPath, reason: .unmatchedTopology)) }
                    }
                    parts.append(USDZMeshPart(
                        vertexCorrespondence: part.vertexCorrespondence,
                        name: part.name,
                        displayName: displayName,
                        materialPath: materialPath,
                        isDoubleSided: plan.isDoubleSided,
                        geometry: part.geometry,
                        skin: part.skin,
                        regions: regions
                    ))
                }
                let sourcePath = mesh?.path ?? node.nativePath
                let name = mesh?.displayName ?? node.name
                var isEnabled = node.isEnabled
                if let visibility = description.mocapVisibility[sourcePath],
                   extraction.skeletalRigs[sourcePath + "/Rig"] == nil
                { isEnabled = isEnabled && visibility.isVisible(at: 0) }
                nodes.append(USDZNode(id: node.id, parentID: node.parentID, name: name, sourcePath: node.nativePath, attribution: description.meshAttributions[sourcePath] ?? [], isEnabled: isEnabled, localTransform: node.localTransform, parts: parts))
            }
            try Task.checkCancellation()
            if let cast = description.sharedCast
            { nodes = try cast.bind(nodes, rigs: extraction.skeletalRigs, maximumNodes: limits.maximumNodes) }
            return USDZImportResult(
                sourceFileName: sourceURL.lastPathComponent,
                defaultPrimDisplayName: description.defaultPrimDisplayName,
                title: description.title,
                author: description.author,
                license: description.license,
                exportMetadataJSON: description.exportMetadataJSON,
                exportMemberData: exportMemberData,
                sourceMetadata: description.metadata,
                nodes: nodes,
                cameras: extraction.cameras,
                skeletons: extraction.skeletons,
                skeletalRigs: extraction.skeletalRigs,
                materials: materials.values.sorted { $0.path < $1.path },
                unresolvedMaterials: unresolvedMaterials.values.sorted { $0.path < $1.path },
                issues: issues,
                regionIssues: regionIssues,
                images: images,
                bounds: extraction.bounds,
                vertexCount: extraction.vertexCount,
                triangleCount: extraction.triangleCount
            )
        }
        catch is CancellationError { throw CancellationError() }
        catch let error as USDZImportError { throw USDZImportFailure(stage: stage, reason: error, issues: issues) }
        catch { throw USDZImportFailure(stage: stage, reason: .operationFailed(error.localizedDescription), issues: issues) }
    }
}
