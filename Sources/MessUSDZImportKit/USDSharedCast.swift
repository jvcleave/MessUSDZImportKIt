import Foundation

/// A native projection of equivalent Human references. Only the first slot
/// contains meshes. Every slot retains its authored rig and visibility.
struct USDSharedCast: Sendable
{
    static let template = "/MocapScene/Mesh_01"
    let url: URL
    let slotCount: Int

    func bind(_ nodes: [USDZNode], rigs: [String: USDZSkeletalRig], maximumNodes: Int) throws -> [USDZNode]
    {
        let slots = rigs.keys.sorted().map { String($0.dropLast("/Rig".count)) }
        let paths = Set(slots)
        let prototype = nodes.filter { $0.sourcePath == Self.template || $0.sourcePath.hasPrefix(Self.template + "/") }
        guard slots.count == slotCount, paths.contains(Self.template),
              prototype.first?.sourcePath == Self.template, prototype.contains(where: { !$0.parts.isEmpty })
        else { throw USDZImportError.invalidGeometry(Self.template) }
        var result = nodes.filter
        { node in
            let slot = node.sourcePath.split(separator: "/", maxSplits: 2)
            guard slot.count >= 2 else { return true }
            return !paths.contains("/" + slot[0] + "/" + slot[1])
        }
        guard prototype.count <= (maximumNodes - result.count) / slotCount
        else { throw USDZImportError.capacityExceeded }

        let geometryIDs = prototype.map { node in node.parts.map { _ in UUID() } }
        for slot in slots
        {
            try Task.checkCancellation()
            var nodeIDs: [UUID: UUID] = [:]
            for (index, node) in prototype.enumerated()
            {
                let id = UUID()
                nodeIDs[node.id] = id
                let parts = try node.parts.enumerated().map
                { ordinal, part in
                    guard let source = part.skin, source.skeletonPath == Self.template + "/Rig", source.blendShapes == nil
                    else { throw USDZImportError.invalidGeometry(node.sourcePath) }
                    let skin = USDZMeshSkin(
                        skeletonPath: slot + "/Rig", positions: source.positions, normals: source.normals,
                        influencesPerVertex: source.influencesPerVertex, influences: source.influences
                    )
                    return USDZMeshPart(
                        vertexCorrespondence: part.vertexCorrespondence, name: part.name, displayName: part.displayName,
                        materialPath: part.materialPath, isDoubleSided: part.isDoubleSided,
                        sharedBindGeometryID: geometryIDs[index][ordinal], geometry: part.geometry, skin: skin, regions: part.regions
                    )
                }
                result.append(USDZNode(
                    id: id, parentID: node.parentID.map { nodeIDs[$0] ?? $0 },
                    name: node.sourcePath == Self.template ? String(slot.dropFirst("/MocapScene/".count)) : node.name,
                    sourcePath: slot + node.sourcePath.dropFirst(Self.template.count),
                    attribution: node.attribution, isEnabled: node.isEnabled, localTransform: node.localTransform, parts: parts
                ))
            }
        }
        return result
    }
}
