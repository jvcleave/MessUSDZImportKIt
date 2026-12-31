import Foundation

extension USDZBlendShapeTrack
{
    /// Triangle selection compacts vertices in first-use order. Sparse targets
    /// need increasing indices in that new order, including at material seams.
    func selectingVertices(_ remap: [UInt32: UInt32]) throws -> Self?
    {
        var packed = Data()
        var selections: [Range<Int>: Range<Int>] = [:]
        let selected = try offsets.withUnsafeBytes
        { bytes in
            try keys.map
            { key in
                try Task.checkCancellation()
                var targets: [Target] = []
                for target in key.targets
                {
                    let source = target.start ..< (target.start + target.count)
                    if selections[source] == nil
                    {
                        var records: [(vertex: UInt32, offset: Int)] = []
                        for index in source
                        {
                            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                            let point = bytes.loadUnaligned(fromByteOffset: index * 32, as: SIMD4<Float>.self)
                            if let vertex = remap[UInt32(point.w)] { records.append((vertex, index * 32)) }
                        }
                        let start = packed.count / 32
                        records.sort { $0.vertex < $1.vertex }
                        for record in records
                        {
                            if record.vertex.isMultiple(of: 1024) { try Task.checkCancellation() }
                            var point = bytes.loadUnaligned(fromByteOffset: record.offset, as: SIMD4<Float>.self)
                            point.w = Float(record.vertex)
                            withUnsafeBytes(of: point) { packed.append(contentsOf: $0) }
                            packed.append(contentsOf: bytes[(record.offset + 16) ..< (record.offset + 32)])
                        }
                        selections[source] = start ..< (packed.count / 32)
                    }
                    if let range = selections[source], !range.isEmpty
                    {
                        targets.append(Target(start: range.lowerBound, count: range.count, weight: target.weight))
                    }
                }
                return Key(time: key.time, targets: targets)
            }
        }
        guard !packed.isEmpty else { return nil }
        return try Self(keys: selected, offsets: packed, minimumVertexCount: remap.count)
    }
}
