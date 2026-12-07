import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Converts 16-bit PNG samples to straight-alpha RGBA8 without applying a transfer curve.
public enum USDPNG16Decoder
{
    /// Decodes a single PNG with the expected dimensions. Callers own file access and admission budgets.
    public static func decodeRGBA8(_ source: CGImageSource, width: Int, height: Int) throws -> Data
    {
        let path = "16-bit PNG"
        guard width > 0, height > 0, width <= Int.max / height / 8,
              (CGImageSourceGetType(source) as String?) == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == width,
              properties[kCGImagePropertyPixelHeight] as? Int == height
        else { throw USDZImportError.invalidTexture(path) }

        let image = try makeImage(source, width: width, height: height, path: path)
        return try rgba8(image, path: path)
    }

    static func makeImage(_ source: CGImageSource, width: Int, height: Int, path: String) throws -> CGImage
    {
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: true] as CFDictionary),
              image.width == width, image.height == height, image.bitsPerComponent == 16,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw USDZImportError.invalidTexture(path) }
        return image
    }

    static func rgba8(_ image: CGImage, path: String) throws -> Data
    {
        let width = image.width
        let height = image.height
        let rowBytes = image.bytesPerRow
        let colorComponents: Int
        switch image.colorSpace?.model
        {
            case .rgb: colorComponents = 3
            case .monochrome: colorComponents = 1
            default: throw USDZImportError.invalidTexture(path)
        }

        let colorStart: Int
        let alphaIndex: Int?
        let componentCount: Int
        switch image.alphaInfo
        {
            case .none:
                (colorStart, alphaIndex, componentCount) = (0, nil, colorComponents)
            case .first, .premultipliedFirst:
                (colorStart, alphaIndex, componentCount) = (1, 0, colorComponents + 1)
            case .last, .premultipliedLast:
                (colorStart, alphaIndex, componentCount) = (0, colorComponents, colorComponents + 1)
            case .noneSkipFirst:
                (colorStart, alphaIndex, componentCount) = (1, nil, colorComponents + 1)
            case .noneSkipLast:
                (colorStart, alphaIndex, componentCount) = (0, nil, colorComponents + 1)
            default: throw USDZImportError.invalidTexture(path)
        }
        let byteOrder = image.byteOrderInfo
        let bytesPerPixel = componentCount * 2
        guard image.bitsPerPixel == bytesPerPixel * 8,
              byteOrder == .order16Little || byteOrder == .order16Big,
              rowBytes >= width * bytesPerPixel, rowBytes <= Int.max / height,
              let providerData = image.dataProvider?.data
        else { throw USDZImportError.invalidTexture(path) }
        let source = providerData as Data
        guard source.count >= rowBytes * height else { throw USDZImportError.invalidTexture(path) }

        let premultiplied = image.alphaInfo == .premultipliedFirst || image.alphaInfo == .premultipliedLast
        let littleEndian = byteOrder == .order16Little
        var rgba = Data(count: width * height * 4)
        try source.withUnsafeBytes
        { (input: UnsafeRawBufferPointer) in
            try rgba.withUnsafeMutableBytes
            { (output: UnsafeMutableRawBufferPointer) in
                for row in 0 ..< height
                {
                    try Task.checkCancellation()
                    for column in 0 ..< width
                    {
                        let start = row * rowBytes + column * bytesPerPixel
                        let target = (row * width + column) * 4
                        func component(_ index: Int) -> Int
                        {
                            let sample = input.loadUnaligned(fromByteOffset: start + index * 2, as: UInt16.self)
                            return Int(littleEndian ? UInt16(littleEndian: sample) : UInt16(bigEndian: sample))
                        }
                        let alpha = alphaIndex.map(component) ?? 65535
                        for channel in 0 ..< 3
                        {
                            let sample = component(colorStart + (colorComponents == 1 ? 0 : channel))
                            let straight = premultiplied && alpha > 0
                                ? min(65535, (sample * 65535 + alpha / 2) / alpha) : sample
                            output[target + channel] = quantize(straight)
                        }
                        output[target + 3] = quantize(alpha)
                    }
                }
            }
        }
        try Task.checkCancellation()
        return rgba
    }

    private static func quantize(_ sample: Int) -> UInt8
    {
        // 65535 / 255 is exactly 257.
        UInt8((sample + 128) / 257)
    }
}
