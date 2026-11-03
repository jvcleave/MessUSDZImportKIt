import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import ZIPFoundation

/// Decodes archive members without color conversion or premultiplication. The
/// GPU texture's format performs the authored color-space conversion at sampling.
enum USDImageDecoder
{
    static func decode(_ path: String, archive: Archive, limits: USDZImportLimits, remainingBytes: Int) throws -> USDZImage
    {
        guard let entry = archive[path], entry.type == .file else { throw USDZImportError.invalidTexture(path) }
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
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: true] as CFDictionary),
              image.bitsPerComponent == 8, let provider = image.dataProvider,
              let sourceData = provider.data
        else { throw USDZImportError.invalidTexture(path) }
        let bytesPerPixel = image.bitsPerPixel / 8
        let rgb = image.colorSpace?.model == .rgb
        let gray = image.colorSpace?.model == .monochrome
        guard (rgb && (bytesPerPixel == 3 || bytesPerPixel == 4))
            || (gray && (bytesPerPixel == 1 || bytesPerPixel == 2))
        else { throw USDZImportError.invalidTexture(path) }
        let bytes = sourceData as Data
        guard bytes.count >= image.bytesPerRow * height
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
            return USDZImage(width: width, height: height, rgba8Data: rgba, colorSpace: .sRGB, encodedData: encoded)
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
            return USDZImage(width: width, height: height, rgba8Data: rgba, colorSpace: .sRGB, encodedData: encoded)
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
        return USDZImage(width: width, height: height, rgba8Data: rgba, colorSpace: rgb ? .sRGB : .raw, encodedData: encoded)
    }
}
