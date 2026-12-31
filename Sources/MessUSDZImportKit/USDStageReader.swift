import Foundation
import simd

public struct USDZMaterial: Sendable
{
    public let path: String
    public let name: String
    public let isUnlit: Bool
    public let usesVertexColors: Bool
    public let usesVertexOpacity: Bool
    /// Original material factor when an exporter separates it from texture scale.
    public let sourceColorFactor: SIMD4<Float>?
    public let baseColor: SIMD3<Float>
    public let metallic: Float
    /// RGB normal-incidence reflectance; nil selects the metallic workflow.
    public let specularColor: SIMD3<Float>?
    public let roughness: Float
    public let opacity: Float
    public let opacityThreshold: Float
    public let emission: SIMD3<Float>
    public let maps: [String: USDZTextureBinding]
}

struct USDMeshDescription: Sendable
{
    let path: String
    let displayName: String
    let isDoubleSided: Bool
    let materialPaths: [String]
    let skipReason: USDZImportError?
    let bindingIssue: USDZImportError?
    let blendShapes: USDZBlendShapeTrack?
}

struct USDStageDescription: Sendable
{
    let geometryURL: URL
    let sharedCast: USDSharedCast?
    let metadata: USDZSourceMetadata
    let materials: [String: USDZMaterial]
    let unresolvedMaterials: [String: USDZUnresolvedMaterial]
    let meshes: [String: USDMeshDescription]
    let cameraLenses: [String: USDZCameraLens]
    let skinnableMeshPaths: Set<String>
    let jointMaps: [String: USDZSkeleton.JointMap]
    let mocapVisibility: [String: USDZRigVisibility]
    let meshAttributions: [String: [String]]
    let meshRegions: [String: USDMeshRegionPlan]
    let regionIssues: [USDZRegionIssue]
    let issues: [USDZImportIssue]
    let defaultPrimDisplayName: String?
    let title: String?
    let author: String?
    let license: String?
    let exportMetadataJSON: Data?

    static let bakedSkinIssue = "skeletal rig; imported a baked start-time pose"

    func meshPath(_ nativePath: String) -> String?
    {
        var path = nativePath
        while path.isEmpty == false
        {
            if meshes[path] != nil { return path }
            guard let separator = path.lastIndex(of: "/") else { return nil }
            path = String(path[..<separator])
        }
        return nil
    }
}

/// The bundled OpenUSD library composes the stage. Authored validation produces
/// an import plan, including recoverable exclusions and unresolved materials.
actor USDStageReader
{
    private enum Value
    {
        case text(String)
        case path(String)
        case asset(String)
        case numbers([Double])
        case arrayDigest(UInt64)
        case ignored
    }

    private struct Prim
    {
        let type: String
        let path: String
        let properties: [String: Value]
    }

    private enum Token
    {
        case word(String)
        case text(String)
        case path(String)
        case asset(String)
        case group(UInt8, ArraySlice<UInt8>)
        case symbol(UInt8)
        case newline
    }

    private struct Lexer
    {
        let bytes: [UInt8]
        var index = 0
        var pending: Token?

        mutating func next(skipNewlines: Bool = false) throws -> Token?
        {
            if let token = pending
            {
                pending = nil
                if skipNewlines, case .newline = token { return try next(skipNewlines: true) }
                return token
            }
            while index < bytes.count
            {
                let byte = bytes[index]
                if byte == 32 || byte == 9 || byte == 13 { index += 1; continue }
                if byte == 10
                {
                    index += 1
                    if skipNewlines { continue }
                    return .newline
                }
                if byte == 35
                {
                    while index < bytes.count, bytes[index] != 10 { index += 1 }
                    continue
                }
                if byte == 34 || byte == 39 { return .text(try readQuoted()) }
                if byte == 60 || byte == 64
                {
                    index += 1
                    let start = index
                    let closing: UInt8 = byte == 60 ? 62 : 64
                    while index < bytes.count, bytes[index] != closing { index += 1 }
                    guard index < bytes.count else { throw USDZImportError.unsupportedContent("USD asset reference") }
                    let value = String(decoding: bytes[start ..< index], as: UTF8.self)
                    index += 1
                    return byte == 60 ? .path(value) : .asset(value)
                }
                if byte == 40 || byte == 91
                {
                    let start = index
                    try skipGroup()
                    return .group(byte, bytes[start ..< index])
                }
                if byte == 123 || byte == 125 || byte == 61 || byte == 44 || byte == 59
                {
                    index += 1
                    return .symbol(byte)
                }
                let start = index
                while index < bytes.count
                {
                    let current = bytes[index]
                    if current <= 32 || [UInt8(34), 35, 39, 40, 41, 91, 93, 123, 125, 61, 44, 59, 60, 64].contains(current) { break }
                    index += 1
                }
                guard index > start else { throw USDZImportError.unsupportedContent("USD syntax") }
                return .word(String(decoding: bytes[start ..< index], as: UTF8.self))
            }
            return nil
        }

        mutating func readQuoted() throws -> String
        {
            let quote = bytes[index]
            let triple = index + 2 < bytes.count && bytes[index + 1] == quote && bytes[index + 2] == quote
            index += triple ? 3 : 1
            var result: [UInt8] = []
            while index < bytes.count
            {
                let byte = bytes[index]
                if byte == quote
                {
                    if triple
                    {
                        if index + 2 < bytes.count && bytes[index + 1] == quote && bytes[index + 2] == quote
                        { index += 3; return String(decoding: result, as: UTF8.self) }
                    }
                    else { index += 1; return String(decoding: result, as: UTF8.self) }
                }
                if byte == 92
                {
                    index += 1
                    guard index < bytes.count else { break }
                    switch bytes[index]
                    {
                        case 110: result.append(10)
                        case 114: result.append(13)
                        case 116: result.append(9)
                        default: result.append(bytes[index])
                    }
                }
                else { result.append(byte) }
                index += 1
            }
            throw USDZImportError.unsupportedContent("USD string")
        }

        mutating func skipGroup() throws
        {
            var closing: [UInt8] = []
            while index < bytes.count
            {
                let byte = bytes[index]
                if byte == 34 || byte == 39 { _ = try readQuoted(); continue }
                if byte == 64 || byte == 60
                {
                    let end: UInt8 = byte == 64 ? 64 : 62
                    index += 1
                    while index < bytes.count, bytes[index] != end { index += 1 }
                    guard index < bytes.count else { break }
                    index += 1
                    continue
                }
                if byte == 35
                {
                    while index < bytes.count, bytes[index] != 10 { index += 1 }
                    continue
                }
                switch byte
                {
                    case 40: closing.append(41)
                    case 91: closing.append(93)
                    case 123: closing.append(125)
                    case 41, 93, 125:
                        guard closing.last == byte else { throw USDZImportError.unsupportedContent("USD group") }
                        closing.removeLast()
                    default: break
                }
                index += 1
                if closing.isEmpty { return }
            }
            throw USDZImportError.unsupportedContent("USD group")
        }
    }

    init() {}

    func read(
        sourceURL: URL,
        geometryURL: URL,
        limits: USDZImportLimits,
        includeMappedSkeletons: Bool = false,
        includeCameras: Bool = false,
        requiresCompactMocapScenes: Bool = false,
        includeSkeletalAnimation: Bool = false,
        shareMocapGeometry: Bool = false
    ) async throws -> USDStageDescription
    {
        let (data, bakedPaths, sharedCast) = try await USDLayerReader.prepare(sourceURL: sourceURL, geometryURL: geometryURL, limits: limits, requiresCompactMocapScenes: requiresCompactMocapScenes, shareMocapGeometry: shareMocapGeometry)
        if sharedCast != nil, bakedPaths.isEmpty { throw USDZImportError.invalidGeometry(USDSharedCast.template) }
        var lexer = Lexer(bytes: Array(data))
        var stage: [String: Value] = [:]
        var provenance: [String: Value] = [:]
        var prims: [String: Prim] = [:]
        var jointMaps: [String: USDZSkeleton.JointMap] = [:]
        var issues: [USDZImportIssue] = []
        var displayNames: [String: String] = [:]
        var defaultPrimPath: String?
        var isCreatorMocapScene = false
        var mocapTrackIDs: [String: UInt64] = [:]
        var mocapSamples: [String: [USDZRigVisibility.Sample]] = [:]
        var fileSamples: [String: [USDZTextureBinding.Sample]] = [:]
        var meshAttributions: [String: [String]] = [:]
        let readsShapes = includeSkeletalAnimation || includeMappedSkeletons
        var arrays = [String: [String: ArraySlice<UInt8>]]()
        typealias WeightSample = (time: Double, active: [(Int, Float)], width: Int)
        var weightsByMotion = [String: [WeightSample]]()
        var shapeMotions = Set(["/Human/Rig/Motion"])
        var shapeBudget = limits.maximumDecodedBytes
        var primCount = 0
        var regionHeaders: [String: [String: Token]] = [:]
        var regionIDs: [String: String] = [:]
        var regionIndices: [String: ArraySlice<UInt8>] = [:]

        func value(_ token: Token) throws -> Value
        {
            switch token
            {
                case let .text(text): return .text(text)
                case let .word(text):
                    if let number = Double(text) { return .numbers([number]) }
                    return .text(text)
                case let .path(path): return .path(path)
                case let .asset(path): return .asset(path)
                case let .group(delimiter, bytes):
                    if delimiter == 91
                    {
                        var digest: UInt64 = 14695981039346656037
                        for byte in bytes where byte > 32 { digest = (digest ^ UInt64(byte)) &* 1099511628211 }
                        return .arrayDigest(digest)
                    }
                    var tuple = Lexer(bytes: Array(bytes.dropFirst().dropLast()))
                    var numbers: [Double] = []
                    while let element = try tuple.next(skipNewlines: true)
                    {
                        if case let .word(text) = element, let number = Double(text) { numbers.append(number) }
                        else if case .symbol(44) = element {} else { return .ignored }
                    }
                    return .numbers(numbers)
                default: return .ignored
            }
        }

        func assignments(_ bytes: ArraySlice<UInt8>) throws -> [String: Value]
        {
            var parser = Lexer(bytes: Array(bytes.dropFirst().dropLast()))
            var values: [String: Value] = [:]
            var key: String?
            while let token = try parser.next(skipNewlines: true)
            {
                if case let .word(name) = token { key = name }
                else if case .symbol(61) = token, let name = key, let next = try parser.next(skipNewlines: true)
                {
                    if case .symbol(123) = next
                    {
                        var depth = 1
                        while let member = try parser.next(skipNewlines: true)
                        {
                            if case .symbol(123) = member { depth += 1 }
                            if case .symbol(125) = member { depth -= 1; if depth == 0 { break } }
                        }
                    }
                    else { values[name] = try value(next) }
                    key = nil
                }
            }
            return values
        }

        func readBody(
            type: String,
            path: String,
            depth: Int
        ) throws
        {
            guard depth < 128 else { throw USDZImportError.capacityExceeded }
            if path.isEmpty == false
            {
                guard primCount < limits.maximumStagePrims else { throw USDZImportError.capacityExceeded }
                primCount += 1
            }
            let isMocapSlot = isCreatorMocapScene && type == "SkelRoot" && USDZMocapSceneFormat.isSlotPath(path)
            if isMocapSlot { shapeMotions.insert(path + "/Rig/Motion") }
            var properties: [String: Value] = [:]
            while let token = try lexer.next(skipNewlines: true)
            {
                try Task.checkCancellation()
                if case .symbol(125) = token { prims[path] = Prim(type: type, path: path, properties: properties); return }
                if case let .word(keyword) = token, ["def", "over", "class"].contains(keyword)
                {
                    guard let first = try lexer.next(skipNewlines: true) else { break }
                    let childType: String
                    let name: String
                    if case let .word(primType) = first
                    {
                        childType = primType
                        guard case let .text(primName)? = try lexer.next(skipNewlines: true)
                        else { throw USDZImportError.unsupportedContent("USD prim name") }
                        name = primName
                    }
                    else if case let .text(primName) = first { childType = ""; name = primName }
                    else { throw USDZImportError.unsupportedContent("USD prim") }
                    let childPath = path + "/" + name
                    var opening = try lexer.next(skipNewlines: true)
                    if case let .group(40, metadata)? = opening
                    {
                        if childType == "Xform", childPath == defaultPrimPath, childPath == USDZMocapSceneFormat.rootPath
                        {
                            isCreatorMocapScene = try Self.hasSupportedMocapSceneVersion(metadata)
                        }
                        if childType == "Mesh", let fields = try? Self.creatorFields(metadata), fields["regionVersion"] != nil
                        { regionHeaders[childPath] = fields }
                        if childType == "GeomSubset", regionHeaders[path] != nil,
                           let fields = try? Self.creatorFields(metadata), case let .text(id)? = fields["regionID"]
                        { regionIDs[childPath] = id }
                        if childPath == defaultPrimPath || childType == "Mesh" || childType == "Material" || regionIDs[childPath] != nil || (includeCameras && childType == "Camera"),
                           let fields = try? assignments(metadata),
                           let label = Self.text(fields["displayName"])?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty
                        { displayNames[childPath] = label }
                        if includeMappedSkeletons
                        {
                            do
                            {
                                if childType == "Mesh" { meshAttributions[childPath] = try Self.readMeshAttribution(metadata) }
                                else if childType == "Skeleton" { jointMaps[childPath] = try Self.readJointMap(metadata) }
                            }
                            catch let reason as USDZImportError
                            {
                                issues.append(USDZImportIssue(stage: .stage, sourcePath: childPath, disposition: .sceneContentSkipped, reason: reason))
                            }
                        }
                        opening = try lexer.next(skipNewlines: true)
                    }
                    guard case .symbol(123)? = opening
                    else { throw USDZImportError.unsupportedContent(name) }
                    try readBody(type: childType, path: childPath, depth: depth + 1)
                    continue
                }
                var key: String?
                var current: Token? = token
                while let member = current
                {
                    if case .newline = member { break }
                    if case .symbol(125) = member { lexer.pending = member; break }
                    if case let .word(name) = member { key = name }
                    if case .symbol(61) = member
                    {
                        guard let name = key, let next = try lexer.next(skipNewlines: true)
                        else { throw USDZImportError.unsupportedContent(path) }
                        if case .symbol(123) = next
                        {
                            if readsShapes, name == "blendShapeWeights.timeSamples", shapeMotions.contains(path)
                            {
                                var samples = [WeightSample]()
                                while let entry = try lexer.next(skipNewlines: true)
                                {
                                    if case .symbol(125) = entry { break }
                                    if case .symbol(44) = entry { continue }
                                    try Task.checkCancellation()
                                    guard case let .word(token) = entry, token.last == ":",
                                          let time = Double(token.dropLast()), time.isFinite, time > (samples.last?.time ?? -1),
                                          case let .group(91, bytes)? = try lexer.next(skipNewlines: true)
                                    else { throw USDZImportError.unsupportedContent("blend shape times") }
                                    var list = Lexer(bytes: Array(bytes.dropFirst().dropLast()))
                                    var active = [(Int, Float)]()
                                    var width = 0
                                    while let value = try list.next(skipNewlines: true)
                                    {
                                        if case .symbol(44) = value { continue }
                                        guard case let .word(number) = value, let weight = Float(number),
                                              (0 ... 1).contains(weight), weight == 0 || active.count < 3
                                        else { throw USDZImportError.unsupportedContent("blend shape weights") }
                                        guard width < USDSkeletalGeometryReader.maximumSamples else { throw USDZImportError.capacityExceeded }
                                        if weight > 0 { active.append((width, weight)) }
                                        width += 1
                                    }
                                    guard samples.count < USDSkeletalGeometryReader.maximumSamples else { throw USDZImportError.capacityExceeded }
                                    samples.append((time, active, width))
                                }
                                weightsByMotion[path] = samples
                            }
                            else if type == "Shader", name == "inputs:file.timeSamples"
                            {
                                fileSamples[path] = try Self.readTextureSamples(&lexer, path: path)
                            }
                            else if isMocapSlot, name == "visibility.timeSamples"
                            {
                                mocapSamples[path] = try Self.readMocapVisibility(&lexer, path: path)
                            }
                            else
                            {
                                var nested = 1
                                while let entry = try lexer.next()
                                {
                                    if case .symbol(123) = entry { nested += 1 }
                                    if case .symbol(125) = entry { nested -= 1; if nested == 0 { break } }
                                }
                            }
                            properties[name] = .ignored
                        }
                        else
                        {
                            if isMocapSlot, name == USDZMocapSceneFormat.trackIDAttribute
                            {
                                // Preserve the full uint64 before numeric properties are converted to Double.
                                switch next
                                {
                                    case .word("None"): break
                                    case let .word(rawID):
                                        guard let id = UInt64(rawID) else { throw USDZImportError.unsupportedContent(path + "." + name) }
                                        mocapTrackIDs[path] = id
                                    default: throw USDZImportError.unsupportedContent(path + "." + name)
                                }
                            }
                            if readsShapes, case let .group(91, bytes) = next,
                               type == "BlendShape" || ["blendShapes", "skel:blendShapes", "skel:blendShapeTargets"].contains(name)
                            { arrays[path, default: [:]][name] = bytes }
                            properties[name] = try value(next)
                            if case let .group(91, bytes) = next, regionIDs[path] != nil, name == "indices"
                            { regionIndices[path] = bytes }
                        }
                        let following = try lexer.next()
                        if case let .group(40, metadata)? = following
                        {
                            for (field, item) in try assignments(metadata) { properties[name + "." + field] = item }
                        }
                        else
                        {
                            lexer.pending = following
                        }
                        break
                    }
                    current = try lexer.next()
                }
            }
            if path.isEmpty == false { throw USDZImportError.unsupportedContent("incomplete USD prim") }
        }

        // Root metadata is a balanced group, before any prim definitions.
        while let token = try lexer.next(skipNewlines: true)
        {
            if case let .group(40, header) = token
            {
                stage = try assignments(header)
                if let name = Self.text(stage["defaultPrim"]), !name.isEmpty
                { defaultPrimPath = name.hasPrefix("/") ? name : "/" + name }
                var headerLexer = Lexer(bytes: Array(header.dropFirst().dropLast()))
                while let member = try headerLexer.next(skipNewlines: true)
                {
                    if case let .word(name) = member, name == "customLayerData",
                       case .symbol(61)? = try headerLexer.next(skipNewlines: true),
                       case .symbol(123)? = try headerLexer.next(skipNewlines: true)
                    {
                        var key: String?
                        while let item = try headerLexer.next(skipNewlines: true)
                        {
                            if case .symbol(125) = item { break }
                            if case let .word(name) = item { key = name }
                            if case .symbol(61) = item, let name = key, let next = try headerLexer.next(skipNewlines: true)
                            { provenance[name] = try value(next); key = nil }
                        }
                    }
                }
            }
            else { lexer.pending = token; break }
        }
        try readBody(type: "", path: "", depth: 0)
        let unit = try Self.number(stage["metersPerUnit"], defaultValue: 0.01)
        let rate = try Self.number(stage["timeCodesPerSecond"], defaultValue: 24)
        let start = try Self.number(stage["startTimeCode"], defaultValue: 0)
        guard unit > 0, rate > 0 else { throw USDZImportError.invalidSourceMetadata }
        var mocapVisibility: [String: USDZRigVisibility] = [:]
        for (path, samples) in mocapSamples
        {
            mocapVisibility[path] = USDZRigVisibility(
                trackID: mocapTrackIDs[path],
                samples: samples.map
                { .init(time: ($0.time - start) / rate, isVisible: $0.isVisible) }
            )
        }
        guard mocapVisibility.values.allSatisfy(\.isValid) else { throw USDZImportError.invalidSourceMetadata }
        let axis: USDZSourceUpAxis
        switch Self.text(stage["upAxis"]) ?? "Y"
        {
            case "Y": axis = .y
            case "Z": axis = .z
            default: throw USDZImportError.unsupportedContent("USD up axis")
        }

        func primvar(_ connection: String, type: String) -> String?
        {
            guard let separator = connection.range(of: ".outputs:"),
                  String(connection[separator.upperBound...]) == "result",
                  let reader = prims[String(connection[..<separator.lowerBound])],
                  Self.text(reader.properties["info:id"]) == "UsdPrimvarReader_" + type
            else { return nil }
            return Self.text(reader.properties["inputs:varname"])
        }

        // The resolver can normalize repeated separators and dot segments.
        // Only accept paths to this package, never a different external file.
        let packagePrefixes = [sourceURL.path, sourceURL.standardized.path, sourceURL.standardizedFileURL.path].map { $0 + "[" }
        func member(_ reference: String) throws -> String
        {
            let archivePath: String
            if reference.hasSuffix("]"), let prefix = packagePrefixes.first(where: { reference.hasPrefix($0) })
            { archivePath = String(reference.dropFirst(prefix.count).dropLast()) }
            else
            {
                guard reference.hasPrefix("/") == false, reference.contains("[") == false
                else { throw USDZImportError.unsupportedContent("external USD texture") }
                archivePath = reference
            }
            guard !archivePath.isEmpty, !archivePath.contains("["), !archivePath.contains("]"),
                  archivePath.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ $0.isEmpty == false && $0 != "." && $0 != ".." }), archivePath.contains("\\") == false
            else { throw USDZImportError.invalidTexture(archivePath) }
            return archivePath
        }
        var normalizedSamples: [String: [USDZTextureBinding.Sample]] = [:]
        func texture(_ connection: String, vertexFactor: SIMD4<Float>?) throws -> USDZTextureBinding
        {
            guard let separator = connection.range(of: ".outputs:")
            else { throw USDZImportError.unsupportedContent("USD texture connection") }
            let path = String(connection[..<separator.lowerBound])
            let channel = String(connection[separator.upperBound...])
            guard ["r", "g", "b", "a", "rgb"].contains(channel),
                  let reader = prims[path], Self.text(reader.properties["info:id"]) == "UsdUVTexture",
                  case let .path(uvConnection)? = reader.properties["inputs:st.connect"],
                  let uvSeparator = uvConnection.range(of: ".outputs:"),
                  let uvReader = prims[String(uvConnection[..<uvSeparator.lowerBound])],
                  Self.text(uvReader.properties["info:id"]) == "UsdPrimvarReader_float2",
                  let uvSet = Self.text(uvReader.properties["inputs:varname"])
            else { throw USDZImportError.unsupportedContent(path) }
            guard !reader.properties.keys.contains(where: { $0.hasSuffix(".timeSamples") && $0 != "inputs:file.timeSamples" })
            else { throw USDZImportError.unsupportedContent("animated texture settings at " + path) }
            let samples: [USDZTextureBinding.Sample]
            if let cached = normalizedSamples[path] { samples = cached }
            else
            {
                var normalized = [USDZTextureBinding.Sample]()
                for entry in fileSamples[path] ?? []
                {
                    try Task.checkCancellation()
                    let seconds = (entry.time - start) / rate
                    guard seconds.isFinite, seconds > (normalized.last?.time ?? -.infinity)
                    else { throw USDZImportError.invalidSourceMetadata }
                    normalized.append(.init(time: seconds, archivePath: try member(entry.archivePath)))
                }
                samples = normalized
                normalizedSamples[path] = samples
            }
            let archivePath: String
            if case let .asset(reference)? = reader.properties["inputs:file"] { archivePath = try member(reference) }
            else if reader.properties["inputs:file"] == nil, let first = samples.first { archivePath = first.archivePath }
            else { throw USDZImportError.unsupportedContent(path) }
            let wrapS = Self.text(reader.properties["inputs:wrapS"]) ?? "repeat"
            let wrapT = Self.text(reader.properties["inputs:wrapT"]) ?? "repeat"
            guard ["repeat", "clamp", "mirror"].contains(wrapS), ["repeat", "clamp", "mirror"].contains(wrapT)
            else { throw USDZImportError.unsupportedContent("USD texture wrap") }
            let colorSpace = Self.text(reader.properties["inputs:sourceColorSpace"]) ?? "auto"
            guard ["auto", "sRGB", "raw"].contains(colorSpace)
            else { throw USDZImportError.unsupportedContent("USD texture color space") }
            var scale = try Self.vector4(reader.properties["inputs:scale"], defaultValue: SIMD4<Float>(repeating: 1))
            guard reader.properties["inputs:scale.connect"] == nil, reader.properties["inputs:bias.connect"] == nil
            else { throw USDZImportError.unsupportedContent("dynamic texture scale or bias") }
            var constantVertexColor: SIMD4<Float>?
            if reader.properties["messEarthKit:vertexColorScale"] != nil
            {
                let tint = try Self.vector4(reader.properties["messEarthKit:vertexColorScale"], defaultValue: SIMD4(repeating: 1))
                guard let vertexFactor, (0 ..< 4).allSatisfy({ tint[$0].isFinite && tint[$0] >= 0 && abs(scale[$0] - vertexFactor[$0] * tint[$0]) < 0.00001 })
                else { throw USDZImportError.unsupportedContent("constant vertex tint factor") }
                scale = vertexFactor
                constantVertexColor = tint
            }
            let mipmap = Self.text(reader.properties["messEarthKit:mipmap"]) ?? "linear"
            guard mipmap == "linear" || mipmap == "none" else { throw USDZImportError.unsupportedContent("texture mipmap sampling") }
            return USDZTextureBinding(
                archivePath: archivePath,
                samples: samples,
                channel: channel,
                colorSpace: colorSpace,
                wrap: wrapS,
                wrapT: wrapT,
                generatesMipmaps: mipmap == "linear",
                constantVertexColor: constantVertexColor,
                scalesVertexColors: constantVertexColor != nil,
                scale: scale,
                bias: try Self.vector4(reader.properties["inputs:bias"], defaultValue: .zero),
                uvSet: uvSet
            )
        }

        var materials: [String: USDZMaterial] = [:]
        var unresolvedMaterials: [String: USDZUnresolvedMaterial] = [:]
        let orderedPrims = prims.values.sorted { $0.path < $1.path }
        for prim in orderedPrims where prim.type == "Material"
        {
            try Task.checkCancellation()
            do
            {
                guard case let .path(connection)? = prim.properties["outputs:surface.connect"],
                      let separator = connection.range(of: ".outputs:"),
                      let shader = prims[String(connection[..<separator.lowerBound])],
                      Self.text(shader.properties["info:id"]) == "UsdPreviewSurface"
                else { throw USDZImportError.unsupportedContent("surface shader is not supported UsdPreviewSurface") }
                if shader.properties.keys.contains(where: { $0.hasSuffix(".timeSamples") })
                { throw USDZImportError.unsupportedContent("animated material inputs") }
                let workflow = try Self.number(shader.properties["inputs:useSpecularWorkflow"], defaultValue: 0)
                guard workflow == 0 || workflow == 1
                else { throw USDZImportError.unsupportedContent("specular workflow selector") }
                let usesSpecular = workflow == 1
                let isUnlit = try Self.number(shader.properties["messEarthKit:unlit"], defaultValue: 0) != 0
                let hasVertexFactor = shader.properties["messEarthKit:baseColorFactor"] != nil
                let vertexFactor = try Self.vector4(shader.properties["messEarthKit:baseColorFactor"], defaultValue: SIMD4(repeating: 1))
                guard (0 ..< 4).allSatisfy({ vertexFactor[$0].isFinite && vertexFactor[$0] >= 0 }), vertexFactor.w <= 1
                else { throw USDZImportError.unsupportedContent("vertex color material factor") }
                var usesColors = false, usesOpacity = false
                var diffusePrimvar = false, emissionPrimvar = false
                let hasGlossiness = shader.properties["inputs:glossiness"] != nil || shader.properties["inputs:glossiness.connect"] != nil
                let hasRoughness = shader.properties["inputs:roughness"] != nil || shader.properties["inputs:roughness.connect"] != nil
                guard hasGlossiness == false || (usesSpecular && hasRoughness == false)
                else { throw USDZImportError.unsupportedContent("ambiguous roughness and glossiness inputs") }
                if try Self.number(shader.properties["inputs:clearcoat"], defaultValue: 0) != 0
                { throw USDZImportError.unsupportedContent("clearcoat") }
                if shader.properties["inputs:displacement.connect"] != nil
                { throw USDZImportError.unsupportedContent("material displacement") }
                var maps: [String: USDZTextureBinding] = [:]
                let supportedInputs = ["diffuseColor", "metallic", "specularColor", "roughness", "glossiness", "normal", "occlusion", "opacity", "emissiveColor"]
                for key in shader.properties.keys.sorted() where key.hasSuffix(".connect")
                {
                    guard supportedInputs.contains(where: { key == "inputs:" + $0 + ".connect" }),
                          case .path? = shader.properties[key]
                    else { throw USDZImportError.unsupportedContent("material input " + key + " at " + prim.path) }
                }
                for input in supportedInputs
                {
                    if input == "metallic" && usesSpecular { continue }
                    if input == "specularColor" && usesSpecular == false { continue }
                    if case let .path(connection)? = shader.properties["inputs:" + input + ".connect"]
                    {
                        if input == "diffuseColor" || (input == "emissiveColor" && isUnlit), let variable = primvar(connection, type: "float3"),
                           variable == "displayColor" || (variable == "earthDiffuseColor" && hasVertexFactor)
                        {
                            usesColors = true
                            if input == "diffuseColor" { diffusePrimvar = true } else { emissionPrimvar = true }
                        }
                        else if input == "opacity", let variable = primvar(connection, type: "float"),
                                variable == "displayOpacity" || (variable == "earthOpacity" && hasVertexFactor)
                        { usesOpacity = true }
                        else
                        {
                            let binding = try texture(connection, vertexFactor: hasVertexFactor ? vertexFactor : nil)
                            if binding.scalesVertexColors
                            {
                                if input == "opacity" { usesOpacity = true }
                                else if input == "diffuseColor" || (input == "emissiveColor" && isUnlit) { usesColors = true }
                                else { throw USDZImportError.unsupportedContent("vertex scaling on a non-color texture input") }
                            }
                            maps[input] = binding
                        }
                    }
                }
                // Some USD exporters author glossiness for specular surfaces.
                // Preserve the reader's channel/math while expressing 1 - gloss.
                if let gloss = maps.removeValue(forKey: "glossiness")
                {
                    maps["roughness"] = USDZTextureBinding(
                        archivePath: gloss.archivePath,
                        samples: gloss.samples,
                        channel: gloss.channel,
                        colorSpace: gloss.colorSpace,
                        wrap: gloss.wrap,
                        wrapT: gloss.wrapT,
                        generatesMipmaps: gloss.generatesMipmaps,
                        constantVertexColor: nil,
                        scalesVertexColors: false,
                        scale: -gloss.scale,
                        bias: SIMD4<Float>(repeating: 1) - gloss.bias,
                        uvSet: gloss.uvSet
                    )
                }
                guard maps["diffuseColor"]?.channel == nil || maps["diffuseColor"]?.channel == "rgb",
                      maps["specularColor"]?.channel == nil || maps["specularColor"]?.channel == "rgb",
                      maps["normal"]?.channel == nil || maps["normal"]?.channel == "rgb",
                      maps["emissiveColor"]?.channel == nil || maps["emissiveColor"]?.channel == "rgb"
                else { throw USDZImportError.unsupportedContent("texture output channel does not match the material input") }
                let constantOcclusion = try Self.number(shader.properties["inputs:occlusion"], defaultValue: 1)
                guard maps["occlusion"] != nil || constantOcclusion == 1,
                      try Self.number(shader.properties["inputs:ior"], defaultValue: 1.5) == 1.5
                else { throw USDZImportError.unsupportedContent("constant occlusion or index of refraction") }
                // Connected shader inputs replace their authored fallback value.
                // Texture-reader scale/bias is the authored multiplicative math.
                let base = diffusePrimvar ? SIMD3(vertexFactor.x, vertexFactor.y, vertexFactor.z) : maps["diffuseColor"] == nil
                    ? try Self.vector3(shader.properties["inputs:diffuseColor"], defaultValue: SIMD3<Float>(repeating: 0.18))
                    : SIMD3<Float>(repeating: 1)
                let emission = emissionPrimvar ? SIMD3(vertexFactor.x, vertexFactor.y, vertexFactor.z) : maps["emissiveColor"] == nil
                    ? try Self.vector3(shader.properties["inputs:emissiveColor"], defaultValue: .zero)
                    : SIMD3<Float>(repeating: 1)
                let specularColor: SIMD3<Float>? = usesSpecular
                    ? (maps["specularColor"] == nil
                        ? try Self.vector3(shader.properties["inputs:specularColor"], defaultValue: .zero)
                        : SIMD3<Float>(repeating: 1))
                    : nil
                let roughness: Float
                if maps["roughness"] != nil { roughness = 1 }
                else if hasGlossiness { roughness = 1 - Float(try Self.number(shader.properties["inputs:glossiness"], defaultValue: 0.5)) }
                else { roughness = Float(try Self.number(shader.properties["inputs:roughness"], defaultValue: 0.5)) }
                if isUnlit
                {
                    guard usesSpecular, specularColor == .zero, maps["specularColor"] == nil,
                          base == .zero, maps["diffuseColor"] == nil, diffusePrimvar == false
                    else { throw USDZImportError.unsupportedContent("unlit marker requires zero diffuse and specular response") }
                }
                // A marked unlit material can retain an authored metallic scalar
                // for editing while the zero-specular workflow controls rendering.
                let metallic: Float
                if isUnlit, shader.properties["inputs:metallic.connect"] == nil
                { metallic = Float(try Self.number(shader.properties["inputs:metallic"], defaultValue: 0)) }
                else if usesSpecular { metallic = 0 }
                else if maps["metallic"] != nil { metallic = 1 }
                else { metallic = Float(try Self.number(shader.properties["inputs:metallic"], defaultValue: 0)) }
                let material = USDZMaterial(
                    path: prim.path,
                    name: displayNames[prim.path] ?? String(prim.path.split(separator: "/").last ?? ""),
                    isUnlit: isUnlit,
                    usesVertexColors: usesColors,
                    usesVertexOpacity: usesOpacity,
                    sourceColorFactor: hasVertexFactor ? vertexFactor : nil,
                    baseColor: base,
                    metallic: metallic,
                    specularColor: specularColor,
                    roughness: roughness,
                    opacity: usesOpacity && maps["opacity"] == nil ? vertexFactor.w : (maps["opacity"] == nil ? Float(try Self.number(shader.properties["inputs:opacity"], defaultValue: 1)) : 1),
                    opacityThreshold: Float(try Self.number(shader.properties["inputs:opacityThreshold"], defaultValue: 0)),
                    emission: emission,
                    maps: maps
                )
                guard [material.metallic, material.roughness, material.opacity, material.opacityThreshold].allSatisfy({ (0 ... 1).contains($0) }),
                      [material.baseColor.x, material.baseColor.y, material.baseColor.z, material.emission.x, material.emission.y, material.emission.z].allSatisfy({ $0.isFinite && $0 >= 0 })
                else { throw USDZImportError.unsupportedContent("material factors") }
                if let specularColor, (0 ..< 3).contains(where: { (0 ... 1).contains(specularColor[$0]) == false })
                { throw USDZImportError.unsupportedContent("specular color factors") }
                if Set(material.maps.values.map { $0.uvSet }).count > 1
                { throw USDZImportError.unsupportedContent("multiple material UV sets") }
                materials[prim.path] = material
            }
            catch let reason as USDZImportError
            {
                unresolvedMaterials[prim.path] = USDZUnresolvedMaterial(path: prim.path, name: displayNames[prim.path] ?? String(prim.path.split(separator: "/").last ?? ""), reason: reason)
                issues.append(USDZImportIssue(stage: .stage, sourcePath: prim.path, disposition: .materialUnresolved, reason: reason))
            }
        }

        func inheritedBinding(_ sourcePath: String) -> String?
        {
            var path = sourcePath
            while path.isEmpty == false
            {
                if case let .path(binding)? = prims[path]?.properties["material:binding"] { return binding }
                guard let separator = path.lastIndex(of: "/") else { break }
                path = String(path[..<separator])
            }
            return nil
        }

        // Each mesh sees bindings on all descendant subsets, including
        // nested scopes. Walk only the ancestors of actual subsets.
        var subsetBindings: [String: Set<String>] = [:]
        for subset in orderedPrims where subset.type == "GeomSubset"
        {
            try Task.checkCancellation()
            guard let binding = inheritedBinding(subset.path) else { continue }
            var path = subset.path[...]
            while let separator = path.lastIndex(of: "/"), separator != path.startIndex
            {
                path = path[..<separator]
                let ancestor = String(path)
                if prims[ancestor]?.type == "Mesh"
                { subsetBindings[ancestor, default: []].insert(binding) }
            }
        }

        var meshes: [String: USDMeshDescription] = [:]
        var cameraLenses: [String: USDZCameraLens] = [:]
        var skinnableMeshPaths = Set<String>()
        for prim in orderedPrims
        {
            try Task.checkCancellation()
            if includeCameras, prim.type == "Camera"
            {
                let name = displayNames[prim.path] ?? String(prim.path.split(separator: "/").last ?? "Camera")
                do { cameraLenses[prim.path] = try Self.readCameraLens(prim, name: name, metersPerUnit: unit) }
                catch let reason as USDZImportError
                {
                    issues.append(USDZImportIssue(stage: .stage, sourcePath: prim.path, disposition: .sceneContentSkipped, reason: reason))
                }
            }
            else if ["SkelRoot", "Skeleton", "SkelAnimation", "NurbsPatch", "BasisCurves", "Points", "Camera", "Volume", "DistantLight", "DomeLight", "DiskLight", "RectLight", "SphereLight", "CylinderLight", "GeometryLight", "PortalLight"].contains(prim.type)
            {
                issues.append(USDZImportIssue(stage: .stage, sourcePath: prim.path, disposition: .sceneContentSkipped, reason: .unsupportedContent(prim.type)))
            }
            if prim.properties.keys.contains(where: { $0.hasPrefix("xformOp:") && $0.hasSuffix(".timeSamples") })
            {
                issues.append(USDZImportIssue(stage: .stage, sourcePath: prim.path, disposition: .sceneContentSkipped, reason: .unsupportedContent("transform animation; only the source start-time pose is imported")))
            }
            if prim.type != "Mesh" { continue }
            var skipReason: USDZImportError?
            var doubleSided = false
            var blendShapes: USDZBlendShapeTrack?
            do
            {
                doubleSided = try Self.number(prim.properties["doubleSided"], defaultValue: 0) != 0
                if (Self.text(prim.properties["subdivisionScheme"]) ?? "catmullClark") != "none"
                { throw USDZImportError.unsupportedContent("subdivision surface") }
                if (Self.text(prim.properties["orientation"]) ?? "rightHanded") != "rightHanded"
                { throw USDZImportError.unsupportedContent("left-handed mesh orientation") }
                if readsShapes, prim.properties["skel:blendShapeTargets"] != nil
                {
                    guard axis == .y, unit == 1, start == 0, !bakedPaths.contains(prim.path)
                    else { throw USDZImportError.unsupportedContent("blend shape basis") }
                    // Resolve the containing SkelRoot first. Sibling slots may use
                    // identical channel names and independent animation clocks.
                    guard let split = prim.path.lastIndex(of: "/") else { throw USDZImportError.invalidSourceMetadata }
                    let rig = String(prim.path[..<split]) + "/Rig"
                    guard let samples = weightsByMotion[rig + "/Motion"] else { throw USDZImportError.unsupportedContent("missing blend shape animation at " + rig) }
                    let track = try Self.blendTrack(mesh: prim, rig: rig, prims: prims, arrays: arrays, samples: samples, rate: rate, maximumBytes: shapeBudget)
                    guard track.byteCount <= shapeBudget else { throw USDZImportError.capacityExceeded }
                    shapeBudget -= track.byteCount
                    blendShapes = track
                }
                var path = prim.path
                while path.isEmpty == false
                {
                    if let ancestor = prims[path], ancestor.properties.keys.contains(where: { $0.hasPrefix("primvars:skel:") || $0.hasPrefix("skel:") })
                    {
                        if bakedPaths.contains(prim.path) == false, blendShapes == nil
                        { throw USDZImportError.unsupportedContent("skeletal skinning could not be baked at the source start time") }
                        break
                    }
                    guard let separator = path.lastIndex(of: "/") else { break }
                    path = String(path[..<separator])
                }
                if prim.properties.keys.contains(where: { $0.hasSuffix(".timeSamples") && $0.hasPrefix("xformOp:") == false })
                { throw USDZImportError.unsupportedContent("animated mesh geometry or attributes") }
            }
            catch let reason as USDZImportError
            {
                skipReason = reason
                issues.append(USDZImportIssue(stage: .stage, sourcePath: prim.path, disposition: .meshSkipped, reason: reason))
            }
            if skipReason == nil, bakedPaths.contains(prim.path) || blendShapes != nil
            {
                issues.append(USDZImportIssue(stage: .stage, sourcePath: prim.path, disposition: .sceneContentSkipped, reason: .unsupportedContent(USDStageDescription.bakedSkinIssue)))
                var currentPath = prim.path
                var method: String?
                var jointInterpolation: String?
                var weightInterpolation: String?
                while let ancestor = prims[currentPath]
                {
                    method = method ?? Self.text(ancestor.properties["primvars:skel:skinningMethod"])
                    jointInterpolation = jointInterpolation ?? Self.text(ancestor.properties["primvars:skel:jointIndices.interpolation"])
                    weightInterpolation = weightInterpolation ?? Self.text(ancestor.properties["primvars:skel:jointWeights.interpolation"])
                    guard let separator = currentPath.lastIndex(of: "/") else { break }
                    currentPath = String(currentPath[..<separator])
                }
                if method == nil || method == "classicLinear",
                   jointInterpolation == "vertex", weightInterpolation == "vertex"
                { skinnableMeshPaths.insert(prim.path) }
            }
            var materialPaths = subsetBindings.removeValue(forKey: prim.path) ?? []
            if let binding = inheritedBinding(prim.path) { materialPaths.insert(binding) }
            var bindingIssue: USDZImportError?
            if skipReason == nil
            {
                do
                {
                    guard materialPaths.isEmpty == false
                    else { throw USDZImportError.unsupportedContent("missing mesh material binding") }
                    for materialPath in materialPaths.sorted()
                    {
                        guard let material = materials[materialPath] else { continue }
                        for map in material.maps.values.sorted(by: { $0.archivePath < $1.archivePath })
                        {
                            let uv = "primvars:" + map.uvSet
                            guard prim.properties[uv] != nil,
                                  (Self.text(prim.properties[uv + ".interpolation"]) ?? "constant") == "vertex"
                            else { throw USDZImportError.unsupportedContent("USD UV interpolation") }
                            if map.uvSet != "st", let defaultUV = prim.properties["primvars:st"]
                            {
                                guard case let .arrayDigest(first) = defaultUV, case let .arrayDigest(second)? = prim.properties[uv], first == second
                                else { throw USDZImportError.unsupportedContent("multiple USD UV sets") }
                            }
                        }
                    }
                }
                catch let reason as USDZImportError
                {
                    bindingIssue = reason
                    issues.append(USDZImportIssue(stage: .stage, sourcePath: prim.path, disposition: .materialUnresolved, reason: reason))
                }
            }
            let displayName = displayNames[prim.path] ?? String(prim.path.split(separator: "/").last ?? "Mesh")
            meshes[prim.path] = USDMeshDescription(
                path: prim.path,
                displayName: displayName,
                isDoubleSided: doubleSided,
                materialPaths: materialPaths.sorted(),
                skipReason: skipReason,
                bindingIssue: bindingIssue,
                blendShapes: blendShapes
            )
        }
        var meshRegions: [String: USDMeshRegionPlan] = [:]
        var regionIssues: [USDZRegionIssue] = []
        for path in regionHeaders.keys.sorted()
        {
            try Task.checkCancellation()
            guard let header = regionHeaders[path], case .word("1")? = header["regionVersion"]
            else
            {
                regionIssues.append(.init(sourcePath: path, reason: .unsupportedVersion))
                continue
            }
            guard let mesh = prims[path], axis == .y, unit == 1,
                  Self.text(mesh.properties["primvars:st.interpolation"]) == "vertex",
                  mesh.properties["primvars:st:indices"] == nil,
                  case let .word(count)? = header["triangleCount"],
                  let triangleCount = Int(count), (1 ... limits.maximumIndicesPerPart / 3).contains(triangleCount),
                  case let .text(digest)? = header["triangleSHA256"],
                  digest.utf8.count == 64, digest.utf8.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) })
            else
            {
                regionIssues.append(.init(sourcePath: path, reason: .unmatchedTopology))
                continue
            }

            var regions: [USDZMeshRegion] = []
            var seenIDs: Set<String> = []
            for subsetPath in regionIDs.keys.sorted()
            {
                guard subsetPath.prefix(upTo: subsetPath.lastIndex(of: "/") ?? subsetPath.startIndex) == path,
                      let subset = prims[subsetPath],
                      Self.text(subset.properties["familyName"]) == "creatorRegions"
                else { continue }
                guard Self.text(subset.properties["elementType"]) == "face",
                      subset.properties["material:binding"] == nil, let id = regionIDs[subsetPath],
                      !id.isEmpty, id.utf8.count <= 128, !seenIDs.contains(id),
                      let label = displayNames[subsetPath], label.utf8.count <= 128,
                      let ordinals = try Self.regionOrdinals(regionIndices[subsetPath], maximum: triangleCount),
                      !ordinals.isEmpty, ordinals.allSatisfy({ (0 ..< triangleCount).contains($0) }),
                      zip(ordinals, ordinals.dropFirst()).allSatisfy({ $0 < $1 })
                else
                {
                    regionIssues.append(.init(sourcePath: subsetPath, reason: .invalidMembership))
                    continue
                }
                seenIDs.insert(id)
                regions.append(.init(id: id, displayName: label, triangleOrdinals: ordinals))
            }
            if !regions.isEmpty
            {
                meshRegions[path] = USDMeshRegionPlan(regions: regions, triangleCount: triangleCount, triangleSHA256: digest)
            }
        }
        var exportMetadata: Data?
        if let encoded = Self.text(provenance["messEarthKitExport"])
        {
            guard encoded.utf8.count <= 2 * 1024 * 1024, let data = Data(base64Encoded: encoded), data.count <= 1024 * 1024 else { throw USDZImportError.unsupportedContent("export metadata") }
            exportMetadata = data
        }
        return USDStageDescription(
            geometryURL: bakedPaths.isEmpty ? sourceURL : geometryURL,
            sharedCast: sharedCast,
            metadata: USDZSourceMetadata(metersPerUnit: unit, upAxis: axis, sampleTime: start / rate),
            materials: materials,
            unresolvedMaterials: unresolvedMaterials,
            meshes: meshes,
            cameraLenses: cameraLenses,
            skinnableMeshPaths: skinnableMeshPaths,
            jointMaps: jointMaps,
            mocapVisibility: mocapVisibility,
            meshAttributions: meshAttributions,
            meshRegions: meshRegions,
            regionIssues: regionIssues,
            issues: issues,
            defaultPrimDisplayName: defaultPrimPath.flatMap { displayNames[$0] },
            title: Self.text(provenance["title"]),
            author: Self.text(provenance["author"]),
            license: Self.text(provenance["copyright"]),
            exportMetadataJSON: exportMetadata
        )
    }

    /// Creator can mix two anchors and a sparse residual. A panel may omit
    /// channels belonging only to another garment on the same rig.
    private static func blendTrack(
        mesh: Prim,
        rig: String,
        prims: [String: Prim],
        arrays: [String: [String: ArraySlice<UInt8>]],
        samples: [(time: Double, active: [(Int, Float)], width: Int)],
        rate: Double,
        maximumBytes: Int
    ) throws -> USDZBlendShapeTrack
    {
        let unsupported = USDZImportError.unsupportedContent("unsupported sparse blend shapes on " + mesh.path)
        let motion = rig + "/Motion"
        guard case .path(rig)? = mesh.properties["skel:skeleton"],
              case .path(motion)? = prims[rig]?.properties["skel:animationSource"],
              prims[motion]?.type == "SkelAnimation", samples.first?.time == 0
        else { throw unsupported }
        func array(_ path: String, _ key: String) throws -> Lexer
        {
            guard let bytes = arrays[path]?[key] else { throw unsupported }
            return Lexer(bytes: Array(bytes.dropFirst().dropLast()))
        }
        func names(_ path: String, _ key: String) throws -> [String]
        {
            var list = try array(path, key)
            var result = [String]()
            while let token = try list.next(skipNewlines: true)
            {
                if case .symbol(44) = token { continue }
                switch token
                {
                    case let .text(name) where key != "skel:blendShapeTargets": result.append(name)
                    case let .path(name) where key == "skel:blendShapeTargets": result.append(name)
                    default: throw unsupported
                }
                guard result.count <= USDSkeletalGeometryReader.maximumSamples else { throw USDZImportError.capacityExceeded }
            }
            guard !result.isEmpty, Set(result).count == result.count else { throw unsupported }
            return result
        }
        let channels = try names(motion, "blendShapes")
        let local = try names(mesh.path, "skel:blendShapes")
        let paths = try names(mesh.path, "skel:blendShapeTargets")
        guard local.count == paths.count, Set(local).isSubset(of: Set(channels)),
              samples.allSatisfy({ $0.width == channels.count }) else { throw unsupported }

        var minimumVertexCount = 0
        var ranges = [String: Range<Int>]()
        var data = Data()
        func next(_ lexer: inout Lexer) throws -> Token?
        {
            let token = try lexer.next(skipNewlines: true)
            if case .symbol(44)? = token { return try lexer.next(skipNewlines: true) }
            return token
        }
        func vector(_ lexer: inout Lexer, _ w: Float) throws -> SIMD4<Float>
        {
            guard case let .group(40, bytes)? = try next(&lexer) else { throw unsupported }
            let values = bytes.dropFirst().dropLast().split(separator: 44, maxSplits: 2, omittingEmptySubsequences: false)
            guard values.count == 3 else { throw unsupported }
            var result = SIMD4<Float>(0, 0, 0, w)
            for axis in 0 ..< 3
            {
                var field = values[axis]
                while let byte = field.first, byte == 32 || byte == 9 || byte == 10 || byte == 13 { field = field.dropFirst() }
                while let byte = field.last, byte == 32 || byte == 9 || byte == 10 || byte == 13 { field = field.dropLast() }
                guard let value = Float(String(decoding: field, as: UTF8.self)), value.isFinite else { throw unsupported }
                result[axis] = value
            }
            return result
        }
        for (channel, path) in zip(local, paths)
        {
            guard path == mesh.path + "/" + channel, prims[path]?.type == "BlendShape",
                  prims[path]?.properties.keys.contains(where: { $0.hasPrefix("inbetweens:") || $0.hasSuffix(".timeSamples") }) == false
            else { throw unsupported }
            var indices = try array(path, "pointIndices")
            var positions = try array(path, "offsets")
            var normals = try array(path, "normalOffsets")
            let start = data.count / 32
            while let entry = try next(&indices)
            {
                if data.count.isMultiple(of: 16384) { try Task.checkCancellation() }
                guard case let .word(raw) = entry, let index = Int(raw), (0 ..< 2000000).contains(index) else { throw unsupported }
                guard data.count <= min(maximumBytes, 128 * 1024 * 1024) - 32 else { throw USDZImportError.capacityExceeded }
                minimumVertexCount = max(minimumVertexCount, index + 1)
                let p = try vector(&positions, Float(index))
                let n = try vector(&normals, 0)
                withUnsafeBytes(of: p) { data.append(contentsOf: $0) }
                withUnsafeBytes(of: n) { data.append(contentsOf: $0) }
            }
            guard data.count / 32 > start, try next(&positions) == nil, try next(&normals) == nil else { throw unsupported }
            ranges[channel] = start ..< (data.count / 32)
        }
        let keys = samples.map
        { sample -> USDZBlendShapeTrack.Key in
            var targets = [USDZBlendShapeTrack.Target]()
            for (index, weight) in sample.active
            {
                guard let range = ranges[channels[index]] else { continue }
                targets.append(.init(start: range.lowerBound, count: range.count, weight: weight))
            }
            return .init(time: sample.time / rate, targets: targets)
        }
        return try USDZBlendShapeTrack(keys: keys, offsets: data, minimumVertexCount: minimumVertexCount)
    }

    private static func hasSupportedMocapSceneVersion(_ metadata: ArraySlice<UInt8>) throws -> Bool
    {
        var parser = Lexer(bytes: Array(metadata.dropFirst().dropLast()))
        guard var custom = try readDictionary("customData", lexer: &parser) else { return false }
        while let token = try custom.next(skipNewlines: true)
        {
            if case .symbol(123) = token { try skipDictionary(&custom) }
            guard case let .word(key) = token, key == USDZMocapSceneFormat.sceneVersionKey else { continue }
            guard case .symbol(61)? = try custom.next(skipNewlines: true),
                  case let .word(version)? = try custom.next(skipNewlines: true)
            else { return false }
            return version == "1" || version == String(USDZMocapSceneFormat.sceneVersion)
        }
        return false
    }

    private static func readTextureSamples(_ lexer: inout Lexer, path: String) throws -> [USDZTextureBinding.Sample]
    {
        var samples = [USDZTextureBinding.Sample]()
        while let entry = try lexer.next(skipNewlines: true)
        {
            try Task.checkCancellation()
            if case .symbol(125) = entry, !samples.isEmpty { return samples }
            if case .symbol(44) = entry { continue }
            guard case let .word(key) = entry, key.last == ":", let time = Double(key.dropLast()),
                  time.isFinite, time > (samples.last?.time ?? -.infinity),
                  case let .asset(reference)? = try lexer.next(skipNewlines: true)
            else { throw USDZImportError.unsupportedContent("invalid texture samples at " + path) }
            guard samples.count < USDSkeletalGeometryReader.maximumSamples else { throw USDZImportError.capacityExceeded }
            samples.append(.init(time: time, archivePath: reference))
        }
        throw USDZImportError.unsupportedContent("incomplete texture samples at " + path)
    }

    private static func readMocapVisibility(_ lexer: inout Lexer, path: String) throws -> [USDZRigVisibility.Sample]
    {
        var samples: [USDZRigVisibility.Sample] = []
        var previousTime: Double?
        while let entry = try lexer.next(skipNewlines: true)
        {
            try Task.checkCancellation()
            if case .symbol(125) = entry
            {
                guard !samples.isEmpty else { throw USDZImportError.unsupportedContent("empty mocap visibility at " + path) }
                return samples
            }
            if case .symbol(44) = entry { continue }
            guard case let .word(key) = entry, key.last == ":", let time = Double(key.dropLast()),
                  time.isFinite, previousTime.map({ $0 < time }) ?? true,
                  case let .text(token)? = try lexer.next(skipNewlines: true),
                  token == "inherited" || token == "invisible"
            else { throw USDZImportError.unsupportedContent("invalid mocap visibility at " + path) }
            previousTime = time
            let visible = token == "inherited"
            if samples.last?.isVisible != visible
            {
                guard samples.count < USDSkeletalGeometryReader.maximumSamples else { throw USDZImportError.capacityExceeded }
                samples.append(.init(time: time, isVisible: visible))
            }
        }
        throw USDZImportError.unsupportedContent("incomplete mocap visibility at " + path)
    }

    private static func readCameraLens(_ prim: Prim, name: String, metersPerUnit: Double) throws -> USDZCameraLens
    {
        let properties = prim.properties
        let lensKeys = ["projection", "horizontalAperture", "verticalAperture", "horizontalApertureOffset", "verticalApertureOffset", "focalLength", "clippingRange"]
        guard lensKeys.allSatisfy({ properties[$0 + ".timeSamples"] == nil })
        else { throw USDZImportError.unsupportedContent("animated camera lens") }

        // Match the fallback values and tenths-of-a-scene-unit convention of UsdGeomCamera.
        let width = try number(properties["horizontalAperture"], defaultValue: 20.955)
        let height = try number(properties["verticalAperture"], defaultValue: 15.2908)
        let offsetX = try number(properties["horizontalApertureOffset"], defaultValue: 0)
        let offsetY = try number(properties["verticalApertureOffset"], defaultValue: 0)
        guard offsetX == 0, offsetY == 0
        else { throw USDZImportError.unsupportedContent("off-center camera aperture") }
        let aspect = Float(width / height)
        guard width > 0, height > 0, aspect.isFinite, aspect > 0
        else { throw USDZImportError.unsupportedContent("invalid camera aperture") }

        let clip: [Double]
        if case let .numbers(values) = properties["clippingRange"] ?? .numbers([1, 1000000]), values.count == 2
        { clip = values }
        else { throw USDZImportError.unsupportedContent("invalid camera clipping range") }
        let near = Float(clip[0] * metersPerUnit)
        let far = Float(clip[1] * metersPerUnit)
        guard near.isFinite, far.isFinite, near >= 0, near < far
        else { throw USDZImportError.unsupportedContent("invalid camera clipping range") }

        let projection: USDZCamera.Projection
        switch text(properties["projection"] ?? .text("perspective"))
        {
            case "perspective":
                let focalLength = try number(properties["focalLength"], defaultValue: 50)
                let degrees = Float(2 * atan(height / (2 * focalLength)) * 180 / .pi)
                guard focalLength > 0, degrees > 0, degrees < 180
                else { throw USDZImportError.unsupportedContent("invalid camera focal length") }
                projection = .perspective(verticalFieldOfViewDegrees: degrees)
            case "orthographic":
                let viewHeight = Float(height * 0.1 * metersPerUnit)
                guard viewHeight.isFinite, viewHeight > 0
                else { throw USDZImportError.unsupportedContent("invalid orthographic camera height") }
                projection = .orthographic(viewHeightMeters: viewHeight)
            default:
                throw USDZImportError.unsupportedContent("unknown camera projection")
        }
        return USDZCameraLens(name: name, projection: projection, aspectRatio: aspect, nearClipMeters: near, farClipMeters: far)
    }

    private static func creatorFields(_ metadata: ArraySlice<UInt8>) throws -> [String: Token]
    {
        var lexer = Lexer(bytes: Array(metadata.dropFirst().dropLast()))
        guard var custom = try readDictionary("customData", lexer: &lexer),
              var creator = try readDictionary("creator", lexer: &custom)
        else { return [:] }
        var fields: [String: Token] = [:]
        var key: String?
        while let token = try creator.next(skipNewlines: true)
        {
            if case let .word(name) = token { key = name }
            else if case .symbol(123) = token { try skipDictionary(&creator) }
            else if case .symbol(61) = token, let key, let value = try creator.next(skipNewlines: true)
            { fields[key] = value }
        }
        return fields
    }

    private static func regionOrdinals(_ array: ArraySlice<UInt8>?, maximum: Int) throws -> [Int]?
    {
        guard let array else { return nil }
        var lexer = Lexer(bytes: Array(array.dropFirst().dropLast()))
        var ordinals: [Int] = []
        while let token = try lexer.next(skipNewlines: true)
        {
            if case .symbol(44) = token { continue }
            if ordinals.count.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard case let .word(word) = token, let ordinal = Int(word), ordinals.count < maximum else { return nil }
            ordinals.append(ordinal)
        }
        return ordinals
    }

    private static func readJointMap(_ metadata: ArraySlice<UInt8>) throws -> USDZSkeleton.JointMap?
    {
        var lexer = Lexer(bytes: Array(metadata.dropFirst().dropLast()))
        guard var custom = try readDictionary("customData", lexer: &lexer),
              var map = try readDictionary("coMotionJointMap", lexer: &custom)
        else { return nil }
        var version: Int?
        var sourceIndices: [Int]?
        while let token = try map.next(skipNewlines: true)
        {
            switch token
            {
                case .word("version"):
                    guard case .symbol(61)? = try map.next(skipNewlines: true),
                          case let .word(value)? = try map.next(skipNewlines: true)
                    else { throw USDZImportError.unsupportedContent("Skeleton joint map version") }
                    version = Int(value)
                case .word("sourceIndices"):
                    guard case .symbol(61)? = try map.next(skipNewlines: true),
                          case let .group(91, values)? = try map.next(skipNewlines: true)
                    else { throw USDZImportError.unsupportedContent("Skeleton joint map indices") }
                    var items = Lexer(bytes: Array(values.dropFirst().dropLast()))
                    var indices: [Int] = []
                    while let item = try items.next(skipNewlines: true)
                    {
                        if case .symbol(44) = item { continue }
                        guard case let .word(value) = item, let index = Int(value),
                              indices.count < USDSkeletalGeometryReader.maximumJoints
                        else { throw USDZImportError.unsupportedContent("Skeleton joint map indices") }
                        indices.append(index)
                    }
                    sourceIndices = indices
                case .symbol(123): try skipDictionary(&map)
                default: break
            }
        }
        guard let version, let sourceIndices, sourceIndices.isEmpty == false
        else { throw USDZImportError.unsupportedContent("incomplete Skeleton joint map") }
        return USDZSkeleton.JointMap(version: version, sourceIndices: sourceIndices)
    }

    private static func readMeshAttribution(_ metadata: ArraySlice<UInt8>) throws -> [String]?
    {
        var lexer = Lexer(bytes: Array(metadata.dropFirst().dropLast()))
        guard var custom = try readDictionary("customData", lexer: &lexer) else { return nil }
        while let token = try custom.next(skipNewlines: true)
        {
            if case .symbol(123) = token { try skipDictionary(&custom) }
            guard case .word("attribution") = token else { continue }
            guard case .symbol(61)? = try custom.next(skipNewlines: true),
                  case let .group(91, values)? = try custom.next(skipNewlines: true)
            else { throw USDZImportError.unsupportedContent("mesh attribution") }
            var items = Lexer(bytes: Array(values.dropFirst().dropLast()))
            var credits: [String] = []
            var byteCount = 0
            while let item = try items.next(skipNewlines: true)
            {
                if case .symbol(44) = item { continue }
                guard case let .text(text) = item else { throw USDZImportError.unsupportedContent("mesh attribution") }
                byteCount += text.utf8.count
                guard byteCount <= 16384, credits.count < 1024 else { throw USDZImportError.capacityExceeded }
                credits.append(text)
            }
            return credits
        }
        return nil
    }

    /// Finds a dictionary in the current scope and returns a lexer for its body.
    private static func readDictionary(_ key: String, lexer: inout Lexer) throws -> Lexer?
    {
        while let token = try lexer.next(skipNewlines: true)
        {
            if case .symbol(123) = token { try skipDictionary(&lexer) }
            guard case .word(key) = token else { continue }
            guard case .symbol(61)? = try lexer.next(skipNewlines: true),
                  case .symbol(123)? = try lexer.next(skipNewlines: true)
            else { throw USDZImportError.unsupportedContent("invalid USD dictionary " + key) }
            let start = lexer.index
            try skipDictionary(&lexer)
            return Lexer(bytes: Array(lexer.bytes[start ..< lexer.index - 1]))
        }
        return nil
    }

    private static func skipDictionary(_ lexer: inout Lexer) throws
    {
        var depth = 1
        while let token = try lexer.next(skipNewlines: true)
        {
            switch token
            {
                case .symbol(123):
                    depth += 1
                    guard depth <= 128 else { throw USDZImportError.capacityExceeded }
                case .symbol(125):
                    depth -= 1
                    if depth == 0 { return }
                default: break
            }
        }
        throw USDZImportError.unsupportedContent("incomplete USD dictionary")
    }

    private static func text(_ value: Value?) -> String?
    {
        if case let .text(text)? = value { return text }
        return nil
    }

    private static func number(_ value: Value?, defaultValue: Double) throws -> Double
    {
        if value == nil { return defaultValue }
        if case let .numbers(values)? = value, values.count == 1, values[0].isFinite { return values[0] }
        if case let .text(boolean)? = value, boolean == "true" || boolean == "false" { return boolean == "true" ? 1 : 0 }
        throw USDZImportError.unsupportedContent("USD numeric input")
    }

    private static func vector3(_ value: Value?, defaultValue: SIMD3<Float>) throws -> SIMD3<Float>
    {
        if value == nil { return defaultValue }
        guard case let .numbers(values)? = value, values.count == 3, values.allSatisfy({ $0.isFinite && Float($0).isFinite })
        else { throw USDZImportError.unsupportedContent("USD color input") }
        return SIMD3<Float>(Float(values[0]), Float(values[1]), Float(values[2]))
    }

    private static func vector4(_ value: Value?, defaultValue: SIMD4<Float>) throws -> SIMD4<Float>
    {
        if value == nil { return defaultValue }
        guard case let .numbers(values)? = value, values.count == 4, values.allSatisfy({ $0.isFinite && Float($0).isFinite })
        else { throw USDZImportError.unsupportedContent("USD texture input") }
        return SIMD4<Float>(Float(values[0]), Float(values[1]), Float(values[2]), Float(values[3]))
    }
}
