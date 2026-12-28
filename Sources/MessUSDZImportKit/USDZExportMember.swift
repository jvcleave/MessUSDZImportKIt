import Foundation
import ZIPFoundation

/// A single optional root file associated with export metadata.
/// The caller supplies the expected name independently of the archive.
public struct USDZExportMember: Sendable
{
    public let name: String
    public let maximumBytes: Int

    public init(name: String, maximumBytes: Int)
    {
        self.name = name
        self.maximumBytes = maximumBytes
    }

    func read(_ archive: Archive, remainingBytes: Int) throws -> Data?
    {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
              !name.utf8.contains(0), maximumBytes > 0 else { throw USDZImportError.invalidArchive }
        var match: Entry?
        for entry in archive
        {
            try Task.checkCancellation()
            if entry.path != name { continue }
            guard match == nil, entry.type == .file else { throw USDZImportError.invalidArchive }
            match = entry
        }
        guard let match else { return nil }
        let limit = min(maximumBytes, remainingBytes)
        guard match.uncompressedSize <= limit else { throw USDZImportError.capacityExceeded }
        var bytes = Data()
        let checksum = try archive.extract(match)
        { chunk in
            try Task.checkCancellation()
            guard chunk.count <= limit - bytes.count else { throw USDZImportError.capacityExceeded }
            bytes.append(chunk)
        }
        guard bytes.count == match.uncompressedSize, checksum == match.checksum else { throw USDZImportError.invalidArchive }
        return bytes
    }
}
