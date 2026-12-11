import MaterialLabCore
import CoreGraphics
import Foundation

public enum MaterialSourceOrigin: String, Codable, Sendable {
    case catalog = "Generated catalog"
    case imported = "Imported file"
    case cameraInbox = "Camera inbox"

    public var symbol: String {
        switch self {
        case .catalog: "square.stack"
        case .imported: "square.and.arrow.down"
        case .cameraInbox: "camera"
        }
    }
}

public struct MaterialSource: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let semanticLabel: String
    public let category: String
    public let origin: MaterialSourceOrigin
    public let reviewStatus: String
    public let originalEnvelopeURL: URL?

    public var displayName: String { semanticLabel.replacingOccurrences(of: "_", with: " ") }

    public init(id: String, url: URL, semanticLabel: String, category: String, origin: MaterialSourceOrigin,
                reviewStatus: String, originalEnvelopeURL: URL?) {
        self.id = id
        self.url = url
        self.semanticLabel = semanticLabel
        self.category = category
        self.origin = origin
        self.reviewStatus = reviewStatus
        self.originalEnvelopeURL = originalEnvelopeURL
    }
}

public enum MaterialPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case flat, stone, fabric, organic, coatedMetal, bareMetal
    public var id: String { rawValue }

    public var title: String { L(englishTitle) }
    public var englishTitle: String {
        switch self {
        case .flat: "Flat / painted"
        case .stone: "Stone / masonry"
        case .fabric: "Fabric / soft"
        case .organic: "Organic"
        case .coatedMetal: "Coated metal"
        case .bareMetal: "Bare metal"
        }
    }

    public var symbol: String {
        switch self {
        case .flat: "square"
        case .stone: "square.stack.3d.down.right"
        case .fabric: "tshirt"
        case .organic: "leaf"
        case .coatedMetal: "paintbrush"
        case .bareMetal: "gearshape"
        }
    }

    var manifestName: String {
        switch self {
        case .coatedMetal: "coated-metal"
        case .bareMetal: "bare-metal"
        default: rawValue
        }
    }

    /// Accepts the manifest (snake/kebab) and capture (camelCase) spellings.
    public init?(externalName: String) {
        let key = externalName.lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        guard let match = MaterialPreset.allCases.first(where: { $0.rawValue.lowercased() == key })
        else { return nil }
        self = match
    }
}

public struct MaterialRecipe: Equatable, Sendable {
    public var preset: MaterialPreset = .flat
    public var heightStrength: Float = 0
    public var heightPolarity: Int32 = 1
    public var roughnessBase: Float = 0.6
    public var roughnessVariation: Float = 0
    public var aoRadiusPixels: Float = 10
    public var tileWrap = true
    public var assignedMetalnessEnabled = false
    public var assignedMetalness: Float = 0
    public var bentNormalEnabled = false
    // Algorithm 1.1.0 fields.
    public var normalStrength: Float = 1
    public var normalYDown = false
    public var aoStrength: Float = 1
    public var albedoEqualize: Float = 0
    public var seamlessBlend: Float = 0
    // Algorithm 1.2.0: blend of learned guide-normal height over inferred height.
    public var guideNormalWeight: Float = 0
    /// Method used by Make tileable when seamlessBlend > 0.
    public var seamlessMode: SeamlessMode = .cut
    /// Algorithm 1.4.0: rebuild the albedo itself so it tiles; the repaired albedo feeds every derived map.
    public var albedoRepair: AlbedoRepair = .off
    public var reliefMaskURL: URL?
    public var heightOverrideURL: URL?
    /// The material-library preset (LibraryPreset) this recipe started from; later edits keep the name, as in the
    /// CLI. Recorded as recipe.material_preset in bundles.
    public var materialPreset: String? = nil
    /// The source is a hand-made albedo (painted or drawn); recorded as authored in bundles.
    public var authoredAlbedo = false
    /// Artist-made maps that replace the derived ones (per source, like the relief mask and height override).
    public var normalMapURL: URL? = nil
    public var normalMapDirectX = false
    public var roughnessMapURL: URL? = nil
    public var aoMapURL: URL? = nil
    public var metalnessMapURL: URL? = nil
    // Algorithm 1.5.0. Defaults come from the relief prior (MaterialEngine.defaultRecipe).
    /// Physical width of the tile in metres; 0 = unknown (treated as 1 m).
    public var tileMetres: Float = 0
    /// Minimum share of the relief carried by 4–30 mm features (seams, chips, fasteners).
    public var learnedFormAmplitude: Float = 0
    public var bakedLightRemoval: Float = 0
    public var detailEvenness: Float = 0
    public var midReliefShare: Float = 0
    /// How far roughness may follow the albedo's brightness; 1 = no limit.
    public var roughnessAlbedoLimit: Float = 0.45
    /// Flat prior only: fine unevenness of a painted or coated surface.
    public var substrateRelief: Float = 0
    // Algorithm 1.7.0 (docs/DERIVATION.md, "Native detail").
    /// Roughness micro-contrast measured at the map's own resolution, [0,1]. nil is automatic: `automaticNativeDetail`
    /// for 4096 and 8192 derivations, off below. The core ignores it at 1024 and below either way.
    public var nativeDetail: Float? = nil

    /// The native detail automatic mode uses for large exports.
    public static let automaticNativeDetail: Float = 0.6
    /// Smallest size that automatic mode turns native detail on for.
    public static let automaticNativeDetailMinimumSize = 4096

    /// The native detail a derivation at `size` x `size` uses.
    public func nativeDetail(atSize size: Int) -> Float {
        if let nativeDetail { return min(1, max(0, nativeDetail.isFinite ? nativeDetail : 0)) }
        return size >= Self.automaticNativeDetailMinimumSize ? Self.automaticNativeDetail : 0
    }

    /// Authored height or normals supply the geometry, so learned inference is skipped.
    public var hasAuthoredGeometry: Bool { heightOverrideURL != nil || normalMapURL != nil }

    /// Copies the per-source side inputs (masks, overrides and authored maps) from another recipe.
    public mutating func takeSideInputs(from other: MaterialRecipe) {
        reliefMaskURL = other.reliefMaskURL
        heightOverrideURL = other.heightOverrideURL
        authoredAlbedo = other.authoredAlbedo
        normalMapURL = other.normalMapURL
        normalMapDirectX = other.normalMapDirectX
        roughnessMapURL = other.roughnessMapURL
        aoMapURL = other.aoMapURL
        metalnessMapURL = other.metalnessMapURL
        if metalnessMapURL != nil { assignedMetalnessEnabled = true }
    }

    /// Parameter ranges accepted by the 1.1.0 core.
    public enum Range {
        public static let heightStrength: ClosedRange<Float> = 0...0.5
        public static let roughness: ClosedRange<Float> = 0...1
        public static let aoRadius: ClosedRange<Float> = 0...64
        public static let metalness: ClosedRange<Float> = 0...1
        public static let normalStrength: ClosedRange<Float> = 0...16
        public static let aoStrength: ClosedRange<Float> = 0...4
        public static let albedoEqualize: ClosedRange<Float> = 0...1
        public static let seamlessBlend: ClosedRange<Float> = 0...0.45
        public static let guideNormalWeight: ClosedRange<Float> = 0...1
        public static let tileMetres: ClosedRange<Float> = 0...64
        public static let learnedFormAmplitude: ClosedRange<Float> = 0...2
        public static let bakedLightRemoval: ClosedRange<Float> = 0...1
        public static let detailEvenness: ClosedRange<Float> = 0...1
        public static let midReliefShare: ClosedRange<Float> = 0...0.8
        public static let unit: ClosedRange<Float> = 0...1
    }

    public var normalConvention: String { normalYDown ? "-Y" : "+Y" }
}

public extension MaterialRecipe {
    /// Every field at its declared default (no side inputs, flat prior).
    static var empty: MaterialRecipe { MaterialRecipe() }
}

/// A named recipe the user saved to reuse on other sources (relief mask and height override are per source and
/// never saved here).
public struct SavedRecipe: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var recipe: MaterialRecipe
    public var saved = Date()

    public init(id: UUID = UUID(), name: String, recipe: MaterialRecipe, saved: Date = Date()) {
        self.id = id
        self.name = name
        self.recipe = recipe
        self.saved = saved
    }
}

/// Persisted per source (MaterialLibrary.recipes). Every field decodes optionally on top of the preset's
/// defaults, so recipes saved by older builds keep loading as fields are added.
extension MaterialRecipe: Codable {
    private enum CodingKeys: String, CodingKey {
        case preset, heightStrength, heightPolarity, roughnessBase, roughnessVariation, aoRadiusPixels, tileWrap
        case assignedMetalnessEnabled, assignedMetalness, bentNormalEnabled, normalStrength, normalYDown
        case aoStrength, albedoEqualize, seamlessBlend, guideNormalWeight, seamlessMode, albedoRepair
        case reliefMaskPath, heightOverridePath, materialPreset
        case authoredAlbedo, normalMapPath, normalMapDirectX, roughnessMapPath, aoMapPath, metalnessMapPath
        case learnedFormAmplitude, bakedLightRemoval, detailEvenness
        case tileMetres, midReliefShare, roughnessAlbedoLimit, substrateRelief, nativeDetail
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self = MaterialEngine.defaultRecipe(for: try c.decodeIfPresent(MaterialPreset.self, forKey: .preset) ?? .flat)
        func value<T: Decodable>(_ key: CodingKeys, _ current: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? current
        }
        heightStrength = value(.heightStrength, heightStrength)
        heightPolarity = value(.heightPolarity, heightPolarity)
        roughnessBase = value(.roughnessBase, roughnessBase)
        roughnessVariation = value(.roughnessVariation, roughnessVariation)
        aoRadiusPixels = value(.aoRadiusPixels, aoRadiusPixels)
        tileWrap = value(.tileWrap, tileWrap)
        assignedMetalnessEnabled = value(.assignedMetalnessEnabled, assignedMetalnessEnabled)
        assignedMetalness = value(.assignedMetalness, assignedMetalness)
        bentNormalEnabled = value(.bentNormalEnabled, bentNormalEnabled)
        normalStrength = value(.normalStrength, normalStrength)
        normalYDown = value(.normalYDown, normalYDown)
        aoStrength = value(.aoStrength, aoStrength)
        albedoEqualize = value(.albedoEqualize, albedoEqualize)
        seamlessBlend = value(.seamlessBlend, seamlessBlend)
        guideNormalWeight = value(.guideNormalWeight, guideNormalWeight)
        seamlessMode = value(.seamlessMode, seamlessMode)
        albedoRepair = value(.albedoRepair, albedoRepair)
        // Side inputs are kept only while their files still exist, so a moved file cannot break derivation.
        func existing(_ key: CodingKeys) -> URL? {
            guard let path = value(key, String?.none), FileManager.default.fileExists(atPath: path) else { return nil }
            return URL(fileURLWithPath: path)
        }
        reliefMaskURL = existing(.reliefMaskPath)
        heightOverrideURL = existing(.heightOverridePath)
        materialPreset = LibraryPreset.named(value(.materialPreset, String?.none))?.id
        authoredAlbedo = value(.authoredAlbedo, authoredAlbedo)
        normalMapURL = existing(.normalMapPath)
        normalMapDirectX = value(.normalMapDirectX, normalMapDirectX)
        roughnessMapURL = existing(.roughnessMapPath)
        aoMapURL = existing(.aoMapPath)
        metalnessMapURL = existing(.metalnessMapPath)
        func clamped(_ key: CodingKeys, _ current: Float, _ range: ClosedRange<Float>) -> Float {
            let next = value(key, current)
            return next.isFinite ? min(range.upperBound, max(range.lowerBound, next)) : current
        }
        tileMetres = clamped(.tileMetres, tileMetres, Range.tileMetres)
        learnedFormAmplitude = clamped(.learnedFormAmplitude, learnedFormAmplitude, Range.learnedFormAmplitude)
        bakedLightRemoval = clamped(.bakedLightRemoval, bakedLightRemoval, Range.bakedLightRemoval)
        detailEvenness = clamped(.detailEvenness, detailEvenness, Range.detailEvenness)
        midReliefShare = clamped(.midReliefShare, midReliefShare, Range.midReliefShare)
        roughnessAlbedoLimit = clamped(.roughnessAlbedoLimit, roughnessAlbedoLimit, Range.unit)
        substrateRelief = clamped(.substrateRelief, substrateRelief, Range.unit)
        // Absent (older builds, or automatic) stays nil.
        if let detail = value(.nativeDetail, Float?.none), detail.isFinite { nativeDetail = min(1, max(0, detail)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(preset, forKey: .preset)
        try c.encode(heightStrength, forKey: .heightStrength)
        try c.encode(heightPolarity, forKey: .heightPolarity)
        try c.encode(roughnessBase, forKey: .roughnessBase)
        try c.encode(roughnessVariation, forKey: .roughnessVariation)
        try c.encode(aoRadiusPixels, forKey: .aoRadiusPixels)
        try c.encode(tileWrap, forKey: .tileWrap)
        try c.encode(assignedMetalnessEnabled, forKey: .assignedMetalnessEnabled)
        try c.encode(assignedMetalness, forKey: .assignedMetalness)
        try c.encode(bentNormalEnabled, forKey: .bentNormalEnabled)
        try c.encode(normalStrength, forKey: .normalStrength)
        try c.encode(normalYDown, forKey: .normalYDown)
        try c.encode(aoStrength, forKey: .aoStrength)
        try c.encode(albedoEqualize, forKey: .albedoEqualize)
        try c.encode(seamlessBlend, forKey: .seamlessBlend)
        try c.encode(guideNormalWeight, forKey: .guideNormalWeight)
        try c.encode(seamlessMode, forKey: .seamlessMode)
        try c.encode(albedoRepair, forKey: .albedoRepair)
        try c.encodeIfPresent(reliefMaskURL?.path, forKey: .reliefMaskPath)
        try c.encodeIfPresent(heightOverrideURL?.path, forKey: .heightOverridePath)
        try c.encodeIfPresent(materialPreset, forKey: .materialPreset)
        try c.encode(authoredAlbedo, forKey: .authoredAlbedo)
        try c.encodeIfPresent(normalMapURL?.path, forKey: .normalMapPath)
        try c.encode(normalMapDirectX, forKey: .normalMapDirectX)
        try c.encodeIfPresent(roughnessMapURL?.path, forKey: .roughnessMapPath)
        try c.encodeIfPresent(aoMapURL?.path, forKey: .aoMapPath)
        try c.encodeIfPresent(metalnessMapURL?.path, forKey: .metalnessMapPath)
        try c.encode(tileMetres, forKey: .tileMetres)
        try c.encode(learnedFormAmplitude, forKey: .learnedFormAmplitude)
        try c.encode(bakedLightRemoval, forKey: .bakedLightRemoval)
        try c.encode(detailEvenness, forKey: .detailEvenness)
        try c.encode(midReliefShare, forKey: .midReliefShare)
        try c.encode(roughnessAlbedoLimit, forKey: .roughnessAlbedoLimit)
        try c.encode(substrateRelief, forKey: .substrateRelief)
        try c.encodeIfPresent(nativeDetail, forKey: .nativeDetail)
    }
}

/// PBRLabRecipe.seamless_mode: 1 = aligned minimum-error seam cut, 0 = histogram-preserving blend.
public enum SeamlessMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case cut, blend
    public var id: String { rawValue }
    public var title: String { L(englishTitle) }
    public var englishTitle: String { self == .cut ? "Structured" : "Soft blend" }
    public var explanation: String { L(englishExplanation) }
    public var englishExplanation: String {
        self == .cut
            ? "Cuts along the lowest-difference seam. Best for brick, tiles, planks and most photos."
            : "Histogram-preserving cross-fade. Best for fine noise, sand and grain."
    }
    public var cValue: UInt32 { self == .cut ? 1 : 0 }
    public init(cValue: UInt32) { self = cValue == 0 ? .blend : .cut }
}

/// PBRLabRecipe.albedo_repair (1.4.0). Off keeps the legacy Make-tileable behaviour.
public enum AlbedoRepair: String, Codable, CaseIterable, Identifiable, Sendable {
    case off, auto, quilt, blend
    public var id: String { rawValue }
    public var title: String { L(englishTitle) }
    public var englishTitle: String {
        switch self {
        case .off: "Off"
        case .auto: "Auto"
        case .quilt: "Quilt"
        case .blend: "Blend"
        }
    }
    public var explanation: String { L(englishExplanation) }
    public var englishExplanation: String {
        switch self {
        case .off: "The albedo is exported as photographed (plus any Make tileable edge treatment)."
        case .auto: "Rebuilds the albedo so it tiles on both axes: quilts along the cheapest seam, or blends when no clean cut exists."
        case .quilt: "Rebuilds the albedo by cutting a copy in along the lowest-difference seam. Keeps features crisp."
        case .blend: "Rebuilds the albedo with a histogram-preserving cross-fade. Best for fine noise and grain."
        }
    }
    public var cValue: UInt32 {
        switch self {
        case .off: 0
        case .blend: 1
        case .quilt: 2
        case .auto: 3
        }
    }
}

/// What albedo repair actually did, from PBRLabAlbedoRepairInfo.
public struct AlbedoRepairResult: Sendable, Equatable {
    public struct Seam: Sendable, Equatable {
        public var pixelX: Float, pixelY: Float, toneX: Float, toneY: Float, detail: Float
        /// The worse of the two axes at pixel and tone scale (about 1 or below means no visible step).
        public var worst: Float { max(pixelX, pixelY, toneX, toneY) }
    }
    public var mode: AlbedoRepair
    public var method: AlbedoRepair            // .quilt or .blend: the method actually applied
    public var bandFraction: Float
    public var cutCostRatio: Float
    public var offsetX: Int, offsetY: Int
    public var before: Seam, after: Seam
    public var sourceRGBA8SHA256: String
    public var repairedRGBA8SHA256: String
}

public enum NormalConvention: String, CaseIterable, Identifiable {
    case openGL, directX
    public var id: String { rawValue }
    public var title: String { L(englishTitle) }
    public var englishTitle: String { self == .openGL ? "OpenGL (+Y)" : "DirectX (−Y)" }
}

public enum MaterialMapKind: String, CaseIterable, Identifiable, Sendable {
    case albedo, height, normal, roughness, ao, cavity, convexity, slope, edge, bentNormal, orm
    /// Guide normals from the learned estimator: inspection only, never exported as a map.
    case learnedNormal
    public var id: String { rawValue }

    public var title: String { L(englishTitle) }
    public var englishTitle: String {
        switch self {
        case .ao: "Ambient occlusion"
        case .bentNormal: "Bent normal"
        case .orm: "ORM"
        case .learnedNormal: "Learned normals"
        default: rawValue.capitalized
        }
    }

    /// Maps written to .pbrmaterial bundles; learned guide normals are display-only.
    public var isExported: Bool { self != .learnedNormal }

    public var symbol: String {
        switch self {
        case .albedo: "paintpalette"
        case .height: "mountain.2"
        case .normal, .bentNormal: "cube.transparent"
        case .roughness: "circle.lefthalf.filled"
        case .ao, .cavity: "circle.dotted.circle"
        case .convexity, .slope, .edge: "waveform.path"
        case .orm: "square.stack.3d.up"
        case .learnedNormal: "sparkles"
        }
    }

    public var shortTitle: String { L(englishShortTitle) }
    public var englishShortTitle: String {
        switch self {
        case .ao: "AO"
        case .bentNormal: "Bent normal"
        case .orm: "ORM"
        case .learnedNormal: "Learned"
        default: rawValue.capitalized
        }
    }

    public var exportedName: String {
        switch self {
        case .bentNormal: "bent_normal"
        case .learnedNormal: "learned_normal"
        default: rawValue
        }
    }

    /// One-line explanation used for help tags and accessibility hints.
    public var explanation: String { L(englishExplanation) }
    public var englishExplanation: String {
        switch self {
        case .albedo: "Base color with lighting optionally flattened."
        case .height: "Estimated relief, 16-bit."
        case .normal: "Tangent-space surface direction."
        case .roughness: "Microsurface scattering, 0 glossy to 1 matte."
        case .ao: "Ambient occlusion from the height field."
        case .cavity: "Small crevices."
        case .convexity: "Raised ridges."
        case .slope: "Local steepness."
        case .edge: "Edge wear mask."
        case .bentNormal: "Average unoccluded direction."
        case .orm: "Packed occlusion, roughness and metalness."
        case .learnedNormal: "Guide normals from the learned estimator (+Y). For inspection; not exported."
        }
    }
}

public enum MaterialPixelFormat: String, Sendable {
    case rgba8SRGB = "rgba8-srgb"
    case rgba8Linear = "rgba8-linear"
    case r16Linear = "r16-unorm-linear"
}

public struct MaterialMapData: Sendable {
    public let width: Int
    public let height: Int
    public let rowBytes: Int
    public let format: MaterialPixelFormat
    public let bytes: Data

    public init(width: Int, height: Int, rowBytes: Int, format: MaterialPixelFormat, bytes: Data) {
        self.width = width
        self.height = height
        self.rowBytes = rowBytes
        self.format = format
        self.bytes = bytes
    }
}

public struct MaterialSeamMetrics: Sendable {
    public let heightValue: Float
    public let heightGradient: Float
    public let albedoValue: Float
}

/// How the core built the geometry (PBRLabDerivationInfo, manifest `relief`, algorithm 1.3.0).
public struct MaterialRelief: Sendable {
    public var learnedFormRmsSlope: Float = 0
    public var bakedLighting: Float = 0
    public var bakedLightingRemoved: Float = 0
    public let heightSpanTileWidths: Float
    public let rmsSlope: Float
    public let learnedFormShare: Float
    public let learnedDetailCorrelation: Float
    public let detailPolarity: Int
    public let heightWrapSeamRatio: Float
    /// Algorithm 1.5.0: the 4-30 mm relief share and the roughness/luminance correlation, before and after correction.
    public let midReliefShareBefore: Float
    public let midReliefShareAfter: Float
    public let roughnessAlbedoCorrelationBefore: Float
    public let roughnessAlbedoCorrelationAfter: Float
}

public struct WorkingImageInfo: Sendable {
    public let sourceWidth: Int
    public let sourceHeight: Int
    public let size: Int
    public var wasCropped: Bool { sourceWidth != sourceHeight }
}

/// Artist-made maps a source can carry in place of derived ones.
public enum AuthoredSlot: String, CaseIterable, Identifiable {
    case normal, roughness, ao, metalness
    public var id: String { rawValue }
    public var title: String { L(englishTitle) }
    public var englishTitle: String {
        switch self {
        case .normal: "Normal map"
        case .roughness: "Roughness map"
        case .ao: "Occlusion map"
        case .metalness: "Metalness map"
        }
    }
    public var symbol: String {
        switch self {
        case .normal: "cube.transparent"
        case .roughness: "circle.dotted"
        case .ao: "circle.lefthalf.filled"
        case .metalness: "gearshape"
        }
    }
    public var help: String { L(englishHelp) }
    public var englishHelp: String {
        switch self {
        case .normal: "Your tangent-space normal map replaces the estimate and also drives height, AO and the masks."
        case .roughness: "Your grayscale roughness map (white is rough) replaces the estimate."
        case .ao: "Your grayscale ambient occlusion map (white is open) replaces the estimate."
        case .metalness: "Your grayscale metalness map (white is metal) fills the ORM map's metalness."
        }
    }
    public func url(in recipe: MaterialRecipe) -> URL? {
        switch self {
        case .normal: recipe.normalMapURL
        case .roughness: recipe.roughnessMapURL
        case .ao: recipe.aoMapURL
        case .metalness: recipe.metalnessMapURL
        }
    }
    public func set(_ url: URL?, in recipe: inout MaterialRecipe) {
        switch self {
        case .normal: recipe.normalMapURL = url
        case .roughness: recipe.roughnessMapURL = url
        case .ao: recipe.aoMapURL = url
        case .metalness:
            recipe.metalnessMapURL = url
            if url != nil { recipe.assignedMetalnessEnabled = true }
        }
    }
}

/// An artist-made input recorded in the manifest's authored_inputs.
public struct AuthoredInput: Sendable, Equatable {
    public let file: String
    public let sha256: String
}

public struct DerivedMaterial: @unchecked Sendable {
    public let source: MaterialSource
    public let recipe: MaterialRecipe
    public let sourceSHA256: String
    public let reliefMaskSHA256: String?
    public let heightOverrideSHA256: String?
    /// Learned guide normals fed to the core (present only when guideNormalWeight > 0).
    public let guide: GuideNormals?
    public let algorithmVersion: String
    public let working: WorkingImageInfo
    public let maps: [MaterialMapKind: MaterialMapData]
    public let seams: MaterialSeamMetrics
    public let relief: MaterialRelief
    public let warnings: [String]
    /// Display images created off the main thread; they wrap the map bytes without copying.
    public let previews: [MaterialMapKind: CGImage]
    /// The square working image the maps were derived from (for before/after comparison).
    public let workingPreview: CGImage?
    public let duration: TimeInterval
    /// Present when the albedo was repaired before derivation (algorithm 1.4.0).
    public var repair: AlbedoRepairResult? = nil
    /// Authored maps that replaced derived ones, by role (normal, roughness, ao, metalness, height).
    public var authoredInputs: [String: AuthoredInput] = [:]
}
