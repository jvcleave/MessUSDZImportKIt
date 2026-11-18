import Foundation
import MessUSDNative

/// Packages a generated USD layer with its encoded images using the bundled OpenUSD.
/// The caller supplies a fresh, private workspace and owns its cleanup.
public enum USDZLayerArchive
{
    public enum ImageFormat: String, Sendable { case png, jpg }

    public struct Image: Sendable
    {
        public let format: ImageFormat
        public let data: Data

        public init(format: ImageFormat, data: Data)
        {
            self.format = format
            self.data = data
        }
    }

    public static func write(layer: String, images: [Image], workspace: URL, destination: URL) throws
    {
        guard let resources = Bundle.module.url(forResource: "USDResources", withExtension: nil),
              workspace.isFileURL, destination.isFileURL, !layer.utf8.contains(0),
              layer.utf8.count <= 256 * 1024 * 1024, images.count <= 256
        else { throw USDZImportError.operationFailed("Invalid USDZ packaging inputs.") }
        let textures = workspace.appendingPathComponent("textures", isDirectory: true)
        try FileManager.default.createDirectory(at: textures, withIntermediateDirectories: false)
        var formats = ""
        var remainingBytes = 128 * 1024 * 1024
        for (index, image) in images.enumerated()
        {
            try Task.checkCancellation()
            guard !image.data.isEmpty, image.data.count <= remainingBytes
            else { throw USDZImportError.operationFailed("Embedded images exceed the USDZ writer capacity.") }
            remainingBytes -= image.data.count
            formats += image.format == .png ? "p" : "j"
            try image.data.write(to: textures.appendingPathComponent("image\(index).\(image.format.rawValue)"), options: .withoutOverwriting)
        }
        try Task.checkCancellation()
        let result = MUSDPackLayer(layer, resources.path, workspace.path, formats)
        defer { MUSDRelease(result) }
        if let error = result.error { throw USDZImportError.nativeReaderFailure(String(cString: error)) }
        try Task.checkCancellation()
        try FileManager.default.linkItem(at: workspace.appendingPathComponent("candidate.usdz"), to: destination)
    }
}
