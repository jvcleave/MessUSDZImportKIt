import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

/// Decodes archive members without color conversion or premultiplication. The
/// GPU texture's format performs the authored color-space conversion at sampling.
enum USDImageDecoder
{
    static func decode(_ path: String, entry: Entry?, archive: Archive, limits: USDZImportLimits, remainingBytes: Int) throws -> USDZImage
    {
        guard let entry, entry.type == .file else { throw USDZImportError.invalidTexture(path) }
        guard entry.uncompressedSize <= limits.maximumEncodedTextureBytes else { throw USDZImportError.capacityExceeded }
        var encoded = Data()
        let checksum = try archive.extract(entry)
        {
            try Task.checkCancellation()
            guard $0.count <= limits.maximumEncodedTextureBytes - encoded.count
            else { throw USDZImportError.capacityExceeded }
            encoded.append($0)
        }
        guard checksum == entry.checksum else { throw USDZImportError.invalidTexture(path) }
        return try autoreleasepool { try decodeImage(encoded, path: path, limits: limits, remainingBytes: remainingBytes) }
    }

    private static func decodeImage(_ encoded: Data, path: String, limits: USDZImportLimits, remainingBytes: Int) throws -> USDZImage
    {
        guard let source = CGImageSourceCreateWithData(encoded as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { throw USDZImportError.invalidTexture(path) }
        guard width <= limits.maximumTextureDimension, height <= limits.maximumTextureDimension,
              width <= Int.max / height / 4, width * height * 4 <= remainingBytes
        else { throw USDZImportError.capacityExceeded }
        let isPNG = (CGImageSourceGetType(source) as String?) == UTType.png.identifier
        if isPNG, properties[kCGImagePropertyDepth] as? Int == 16
        {
            let image = try USDPNG16Decoder.makeImage(source, width: width, height: height, path: path)
            let colorSpace = pngColorSpace(properties, image: image, fallback: .raw)
            let rgba = try USDPNG16Decoder.rgba8(image, path: path)
            return USDZImage(width: width, height: height, rgba8Data: rgba, colorSpace: colorSpace, encodedData: encoded)
        }

        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: true] as CFDictionary),
              image.width == width, image.height == height,
              image.bitsPerComponent == 8, let sourceData = image.dataProvider?.data
        else { throw USDZImportError.invalidTexture(path) }
        let bytesPerPixel = image.bitsPerPixel / 8
        let rgb = image.colorSpace?.model == .rgb
        let gray = image.colorSpace?.model == .monochrome
        guard (rgb && (bytesPerPixel == 3 || bytesPerPixel == 4))
            || (gray && (bytesPerPixel == 1 || bytesPerPixel == 2))
        else { throw USDZImportError.invalidTexture(path) }
        let fallback: USDZImageColorSpace = rgb ? .sRGB : .raw
        let colorSpace = isPNG ? pngColorSpace(properties, image: image, fallback: fallback) : fallback
        let bytes = sourceData as Data
        guard image.bytesPerRow >= width * bytesPerPixel, image.bytesPerRow <= Int.max / height,
              bytes.count >= image.bytesPerRow * height
        else { throw USDZImportError.invalidTexture(path) }
        var rgba = Data(count: width * height * 4)
        if rgb, bytesPerPixel == 3
        {
            try bytes.withUnsafeBytes
            { (input: UnsafeRawBufferPointer) in
                try rgba.withUnsafeMutableBytes
                { (output: UnsafeMutableRawBufferPointer) in
                    var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: input.baseAddress!), height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: image.bytesPerRow)
                    var destination = vImage_Buffer(data: output.baseAddress!, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
                    guard vImageConvert_RGB888toRGBA8888(&source, nil, 255, &destination, false, vImage_Flags(kvImageNoFlags)) == kvImageNoError
                    else { throw USDZImportError.invalidTexture(path) }
                }
            }
            try Task.checkCancellation()
            return USDZImage(width: width, height: height, rgba8Data: rgba, colorSpace: colorSpace, encodedData: encoded)
        }
        let alphaInfo = image.alphaInfo
        let firstAlpha = alphaInfo == .first || alphaInfo == .premultipliedFirst || alphaInfo == .noneSkipFirst
        let hasAlpha = alphaInfo == .first || alphaInfo == .last || alphaInfo == .premultipliedFirst || alphaInfo == .premultipliedLast
        let premultiplied = alphaInfo == .premultipliedFirst || alphaInfo == .premultipliedLast
        let reverse = image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder32Little && bytesPerPixel == 4
        if rgb, bytesPerPixel == 4, premultiplied == false
        {
            let colorStart = firstAlpha ? 1 : 0
            let offsets = [colorStart, colorStart + 1, colorStart + 2, firstAlpha ? 0 : 3]
            let channels = offsets.map { UInt8(reverse ? 3 - $0 : $0) }
            try bytes.withUnsafeBytes
            { (input: UnsafeRawBufferPointer) in
                try rgba.withUnsafeMutableBytes
                { (output: UnsafeMutableRawBufferPointer) in
                    var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: input.baseAddress!), height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: image.bytesPerRow)
                    var destination = vImage_Buffer(data: output.baseAddress!, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
                    let background: [UInt8] = [0, 0, 0, 255]
                    guard vImagePermuteChannelsWithMaskedInsert_ARGB8888(&source, &destination, channels, hasAlpha ? 0 : 1, background, vImage_Flags(kvImageNoFlags)) == kvImageNoError
                    else { throw USDZImportError.invalidTexture(path) }
                }
            }
            try Task.checkCancellation()
            return USDZImage(width: width, height: height, rgba8Data: rgba, colorSpace: colorSpace, encodedData: encoded)
        }
        try bytes.withUnsafeBytes
        { (input: UnsafeRawBufferPointer) in
            try rgba.withUnsafeMutableBytes
            { (output: UnsafeMutableRawBufferPointer) in
                for row in 0 ..< height
                {
                    try Task.checkCancellation()
                    for column in 0 ..< width
                    {
                        let start = row * image.bytesPerRow + column * bytesPerPixel
                        let target = (row * width + column) * 4
                        func component(_ index: Int) -> UInt8
                        { input[start + (reverse ? bytesPerPixel - index - 1 : index)] }
                        let colorStart = firstAlpha ? 1 : 0
                        let alpha = hasAlpha ? component(firstAlpha ? 0 : bytesPerPixel - 1) : 255
                        for channel in 0 ..< 3
                        {
                            let color = component(colorStart + (rgb ? channel : 0))
                            let straight = premultiplied && alpha > 0
                                ? min(255, (Int(color) * 255 + Int(alpha) / 2) / Int(alpha)) : Int(color)
                            output[target + channel] = UInt8(straight)
                        }
                        output[target + 3] = alpha
                    }
                }
            }
        }
        return USDZImage(width: width, height: height, rgba8Data: rgba, colorSpace: colorSpace, encodedData: encoded)
    }

    private static func pngColorSpace(
        _ properties: [CFString: Any],
        image: CGImage,
        fallback: USDZImageColorSpace
    ) -> USDZImageColorSpace
    {
        let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        if png?[kCGImagePropertyPNGsRGBIntent] != nil { return .sRGB }

        // ImageIO also assigns sRGB to untagged RGB PNGs. Require metadata
        // before using the decoded color space as evidence of the source profile.
        let hasProfile = properties[kCGImagePropertyProfileName] != nil
        if hasProfile, image.colorSpace?.model == .rgb
        { return image.colorSpace?.name == CGColorSpace.sRGB ? .sRGB : .raw }

        if let gamma = png?[kCGImagePropertyPNGGamma] as? Double
        { return gamma == 0.45455 ? .sRGB : .raw }
        return hasProfile ? .raw : fallback
    }
}
