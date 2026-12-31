import Foundation
import MessUSDZImportKit
import Testing

struct USDZPNGTextureTests
{
    private static let rgbPixels = Data([
        128, 1, 254, 255, 18, 67, 254, 255,
        255, 0, 129, 255, 34, 68, 102, 255,
    ])

    @Test(arguments: ["gray16", "grayAlpha16", "rgb16", "rgba16", "rgbTransparency16"])
    func importsSixteenBitSamples(_ name: String) async throws
    {
        let encoded = try fixture(name)
        let result = try await importTexture(encoded, specularColorSpace: "sRGB")
        let image = try #require(result.images["textures/image0.png"])
        #expect(result.completeness == .complete)
        #expect(image.width == 2 && image.height == 2)
        #expect(image.encodedData == encoded)
        #expect(image.colorSpace == .raw)

        let expected: Data
        switch name
        {
            case "gray16":
                expected = Data([0, 0, 0, 255, 1, 1, 1, 255, 128, 128, 128, 255, 255, 255, 255, 255])
            case "grayAlpha16":
                expected = Data([0, 0, 0, 128, 1, 1, 1, 0, 128, 128, 128, 255, 255, 255, 255, 64])
            case "rgba16":
                expected = Data([128, 1, 254, 128, 18, 67, 254, 0, 255, 0, 129, 255, 34, 68, 102, 64])
            case "rgbTransparency16":
                expected = Data([128, 1, 254, 255, 18, 67, 254, 0, 255, 0, 129, 255, 34, 68, 102, 255])
            default: expected = Self.rgbPixels
        }
        #expect(image.rgba8Data == expected)

        let material = try #require(result.materials.first { $0.name == "TexturedSpecular" })
        #expect(material.maps["specularColor"]?.colorSpace == "sRGB")
        #expect(material.maps["roughness"]?.colorSpace == "raw")
        #expect(material.maps["specularColor"]?.archivePath == material.maps["roughness"]?.archivePath)
        #expect(result.images.count == 1)
    }

    @Test(arguments: [
        ("rgb16", USDZImageColorSpace.raw),
        ("rgbSRGB16", .sRGB),
        ("rgbSRGBGamma16", .sRGB),
        ("rgbLinear16", .raw),
        ("rgb8", .sRGB),
        ("rgbLinear8", .raw),
    ])
    func resolvesAutomaticColorSpaceFromSource(_ name: String, _ expectedColorSpace: USDZImageColorSpace) async throws
    {
        let encoded = try fixture(name)
        let result = try await importTexture(encoded, specularColorSpace: "auto")
        let material = try #require(result.materials.first { $0.name == "TexturedSpecular" })
        let binding = try #require(material.maps["specularColor"])
        let image = try #require(result.images[binding.archivePath])
        #expect(result.completeness == .complete)
        #expect(binding.colorSpace == "auto")
        #expect(image.colorSpace == expectedColorSpace)
        #expect(image.rgba8Data == Self.rgbPixels)
    }

    @Test func reportsTruncatedSixteenBitTextureAsUnresolved() async throws
    {
        let encoded = try fixture("rgba16")
        let result = try await importTexture(Data(encoded.prefix(44)), specularColorSpace: "auto")
        #expect(result.completeness == .partial)
        #expect(result.triangleCount == 3)
        #expect(result.images.isEmpty)
        let issue = try #require(result.issues.first { $0.stage == .textures })
        #expect(issue.sourcePath == "/Root/TexturedSpecular")
        #expect(issue.disposition == .materialUnresolved)
        guard case .invalidTexture("textures/image0.png") = issue.reason
        else { Issue.record("Expected a typed texture error for the truncated member"); return }
    }

    @Test func animatedAssetsHoldOnTheStageClock() async throws
    {
        let first = try fixture("rgb8")
        let second = try fixture("rgba16")
        let result = try await importTexture(first, specularColorSpace: "sRGB", animated: second)
        let material = try #require(result.materials.first { $0.name == "TexturedSpecular" })
        let map = try #require(material.maps["specularColor"])
        #expect(result.images.count == 2)
        #expect(result.images[map.archivePath]?.encodedData == first)
        #expect(map.samples.map(\.time) == [0, 0.25, 1])
        for time in [2.0, -1, 0.2499, 0.25, 0.999, 1, 0, 0.25]
        {
            let expected = (0.25 ..< 1).contains(time) ? first : second
            #expect(result.images[map.archivePath(at: time)]?.encodedData == expected)
        }
        #expect(material.maps["roughness"]?.samples == map.samples)
        let metadata = try await importTexture(first, specularColorSpace: "sRGB", animated: second, decode: false)
        #expect(metadata.images.isEmpty)
        #expect(metadata.materials.first { $0.name == "TexturedSpecular" }?.maps["specularColor"]?.samples == map.samples)
    }

    @Test func brokenSampleDoesNotSilentlyUseDefault() async throws
    {
        let result = try await importTexture(fixture("rgb8"), specularColorSpace: "sRGB", animated: Data([0, 1]))
        let issue = try #require(result.issues.first { $0.sourcePath == "/Root/TexturedSpecular" })
        #expect(issue.disposition == .materialUnresolved)
        guard case .invalidTexture("textures/image1.png") = issue.reason else { Issue.record("Expected the bad frame path"); return }
    }

    private func fixture(_ name: String) throws -> Data
    {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Fixtures/PNG"))
        return try Data(contentsOf: url)
    }

    private func importTexture(_ encoded: Data, specularColorSpace: String, animated: Data? = nil, decode: Bool = true) async throws -> USDZImportResult
    {
        let fixture = try #require(Bundle.module.url(forResource: "specular", withExtension: "usda", subdirectory: "Fixtures"))
        let samples = animated == nil ? "" : """

            asset inputs:file.timeSamples = {
                10: @textures/image1.png@,
                15: @textures/image0.png@,
                30: @textures/image1.png@,
            }
        """
        let layer = try String(contentsOf: fixture, encoding: .utf8)
            .replacingOccurrences(of: "metersPerUnit = 1", with: "metersPerUnit = 1\n    startTimeCode = 10\n    timeCodesPerSecond = 20")
            .replacingOccurrences(of: "@sample.png@", with: "@textures/image0.png@" + samples)
            .replacingOccurrences(
                of: "token inputs:sourceColorSpace = \"raw\"\n            float3 outputs:rgb",
                with: "token inputs:sourceColorSpace = \"\(specularColorSpace)\"\n            float3 outputs:rgb"
            )
        let files = FixtureFiles()
        return try await files.withTemporaryDirectory
        { directory in
            let url = directory.appendingPathComponent("texture.usdz")
            let images = [encoded, animated].compactMap { $0 }.map { USDZLayerArchive.Image(format: .png, data: $0) }
            try USDZLayerArchive.write(layer: layer, images: images, workspace: directory, destination: url)
            return try await USDZImporter(fileAccess: files).importFile(url, loadTextureImages: decode)
        }
    }
}
