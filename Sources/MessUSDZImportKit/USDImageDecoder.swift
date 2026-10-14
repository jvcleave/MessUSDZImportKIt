import CoreGraphics
import Foundation
import ImageIO
import ZIPFoundation

/// Decodes archive members without color conversion or premultiplication. The
/// GPU texture's format performs the authored color-space conversion at sampling.
enum USDImageDecoder
{
    static func decode(_ path: String, archive: Archive) throws -> USDZImage
    {
        guard let entry = archive[path], entry.type == .file,
              entry.uncompressedSize <= 32 * 1024 * 1024
        else { throw USDZImportError.invalidTexture(path) }
        var encoded = Data()
        let checksum = try archive.extract(entry)
        {
            try Task.checkCancellation()
            guard encoded.count + $0.count <= 32 * 1024 * 1024
            else { throw USDZImportError.capacityExceeded }
            encoded.append($0)
        }
        guard checksum == entry.checksum,
              let source = CGImageSourceCreateWithData(encoded as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1 ... 4096).contains(width), (1 ... 4096).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: true] as CFDictionary),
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
        let alphaInfo = image.alphaInfo
        let firstAlpha = alphaInfo == .first || alphaInfo == .premultipliedFirst || alphaInfo == .noneSkipFirst
        let hasAlpha = alphaInfo == .first || alphaInfo == .last || alphaInfo == .premultipliedFirst || alphaInfo == .premultipliedLast
        let premultiplied = alphaInfo == .premultipliedFirst || alphaInfo == .premultipliedLast
        let reverse = image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder32Little && bytesPerPixel == 4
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
        return USDZImage(width: width, height: height, rgba8Data: rgba, colorSpace: rgb ? .sRGB : .raw)
    }
}
