import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import MaterialLabCore
import UniformTypeIdentifiers

public enum MaterialBundleError: LocalizedError {
    case tooLarge
    case invalidCapture(String)
    case duplicateCapture
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .tooLarge: "The capture bundle exceeds the 64 MiB local transfer limit."
        case .invalidCapture(let reason): "Invalid capture bundle: \(reason)"
        case .duplicateCapture: "A capture with this ID is already in the inbox."
        case .exportFailed(let reason): "Could not export material bundle: \(reason)"
        }
    }
}

public struct CaptureInspection: Sendable {
    public let captureID: UUID
    public let semanticLabel: String
    public let category: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let sourcePNG: Data
    public let sanitizedEnvelope: Data
}

public enum MaterialBundle {
    public static let maximumCaptureBytes = 64 * 1024 * 1024

    public static func inspectCapture(_ data: Data) throws -> CaptureInspection {
        guard !data.isEmpty, data.count <= maximumCaptureBytes else {
            throw MaterialBundleError.tooLarge
        }
        guard var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["schemaVersion"] as? Int) == 1,
              (object["bundleKind"] as? String) == "pbr-capture",
              (object["runtimeAdmitted"] as? Bool) == false,
              let idString = object["captureId"] as? String,
              let captureID = UUID(uuidString: idString),
              let label = object["semanticLabel"] as? String,
              !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              label.count <= 240,
              let category = object["category"] as? String,
              !category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              category.count <= 120,
              let algorithmVersion = object["algorithmVersion"] as? String,
              !algorithmVersion.isEmpty, algorithmVersion.count <= 80,
              let recipe = object["recipe"] as? [String: Any],
              let capture = object["capture"] as? [String: Any],
              let derived = object["derived"] as? [String: Any],
              let seams = object["seamMetrics"] as? [String: Any],
              let mime = object["sourceMime"] as? String,
              mime == "image/png",
              let base64 = object["sourceBase64"] as? String,
              let source = Data(base64Encoded: base64),
              let expectedHash = object["sourceSHA256"] as? String
        else { throw MaterialBundleError.invalidCapture("required envelope fields are missing") }
        try verifyRecipe(recipe, algorithmVersion: algorithmVersion)
        try verifyCaptureMetadata(capture)
        try verifySeamMetrics(seams)
        let requiredMaps: Set<String> = [
            "albedo", "height", "normal", "roughness", "ao",
            "cavity", "convexity", "slope", "edge"
        ]
        guard requiredMaps.isSubset(of: Set(derived.keys)) else {
            throw MaterialBundleError.invalidCapture("required derived maps are missing")
        }
        guard !containsGPS(object) else {
            throw MaterialBundleError.invalidCapture("location metadata is not allowed")
        }
        try verifyDigest(source, expected: expectedHash, label: "source")
        let sourceSize = try verifyImage(source, mime: mime, maxSide: 4096, square: true)
        try verifyEmbeddedPhoto(capture, prefix: "original")
        try verifyEmbeddedPhoto(capture, prefix: "fallbackOriginal")
        do {
            let allowed = Set(MaterialMapKind.allCases.filter(\.isExported).map(\.exportedName))
            for (name, raw) in derived {
                guard allowed.contains(name),
                      let record = raw as? [String: Any],
                      (record["mime"] as? String) == "image/png",
                      let encoded = record["base64"] as? String,
                      let bytes = Data(base64Encoded: encoded),
                      let digest = record["sha256"] as? String,
                      let width = record["width"] as? Int,
                      let height = record["height"] as? Int,
                      let format = record["pixelFormat"] as? String
                else { throw MaterialBundleError.invalidCapture("derived map metadata is incomplete") }
                try verifyDigest(bytes, expected: digest, label: name)
                let actual = try verifyImage(bytes, mime: "image/png", maxSide: 4096, square: true)
                guard actual.width == width, actual.height == height,
                      width == sourceSize.width, height == sourceSize.height
                else { throw MaterialBundleError.invalidCapture("\(name) dimensions mismatch") }
                if name == "height" {
                    guard format == "r16_unorm_png", actual.bitsPerComponent == 16 else {
                        throw MaterialBundleError.invalidCapture("height must be 16-bit grayscale PNG")
                    }
                } else {
                    guard format == (name == "albedo" ? "rgba8_srgb_png" : "rgba8_linear_png"),
                          actual.bitsPerComponent == 8
                    else { throw MaterialBundleError.invalidCapture("\(name) has unsupported pixel format") }
                }
            }
        }
        object.removeValue(forKey: "link")
        let sanitized = try JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys]
        )
        guard sanitized.count <= maximumCaptureBytes else { throw MaterialBundleError.tooLarge }
        return CaptureInspection(
            captureID: captureID, semanticLabel: label,
            category: category, pixelWidth: sourceSize.width, pixelHeight: sourceSize.height,
            sourcePNG: source, sanitizedEnvelope: sanitized
        )
    }

    /// 1.1.0 recipe fields with their accepted ranges (camelCase, as written by Material Capture).
    public static let recipeFields110: [(key: String, range: ClosedRange<Double>)] = [
        ("normalStrength", 0...16), ("aoStrength", 0...4),
        ("albedoEqualize", 0...1), ("seamlessBlend", 0...0.45)
    ]

    private static func verifyRecipe(_ recipe: [String: Any], algorithmVersion: String) throws {
        guard let preset = recipe["preset"] as? String, !preset.isEmpty,
              let polarity = recipe["heightPolarity"] as? Int,
              polarity == -1 || polarity == 1,
              recipe["tileWrap"] as? Bool != nil,
              recipe["bentNormal"] as? Bool != nil
        else { throw MaterialBundleError.invalidCapture("recipe is incomplete") }
        for key in ["heightStrength", "roughnessBase", "roughnessVariation", "aoRadiusPixels"] {
            guard let value = recipe[key] as? Double, value.isFinite else {
                throw MaterialBundleError.invalidCapture("recipe \(key) is missing or non-finite")
            }
        }
        // Required from 1.1.0; a 1.0.0 capture may omit them (treated as defaults).
        let required = algorithmVersion != "1.0.0"
        for field in recipeFields110 {
            guard let raw = recipe[field.key] else {
                if required { throw MaterialBundleError.invalidCapture("recipe \(field.key) is missing") }
                continue
            }
            guard let value = raw as? Double, value.isFinite, field.range.contains(value) else {
                throw MaterialBundleError.invalidCapture("recipe \(field.key) is out of range")
            }
        }
        if let raw = recipe["seamlessMode"] {
            guard let mode = raw as? String, SeamlessMode(rawValue: mode) != nil else {
                throw MaterialBundleError.invalidCapture("recipe seamlessMode must be \"cut\" or \"blend\"")
            }
        }
        if let raw = recipe["albedoRepair"] {
            guard let mode = raw as? String, AlbedoRepair(rawValue: mode) != nil else {
                throw MaterialBundleError.invalidCapture("recipe albedoRepair must be off, auto, quilt or blend")
            }
        }
        let optionalFields: [(String, ClosedRange<Double>)] = [
            ("learnedFormAmplitude", 0...2),
            ("bakedLightRemoval", 0...1),
            ("detailEvenness", 0...1),
        ]
        for (key, range) in optionalFields where recipe[key] != nil {
            guard let value = recipe[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                  range.contains(value.doubleValue) else {
                throw MaterialBundleError.invalidCapture("recipe \(key) is out of range")
            }
        }
        if let raw = recipe["guideNormalWeight"] {
            guard let value = raw as? Double, value.isFinite, (0...1).contains(value) else {
                throw MaterialBundleError.invalidCapture("recipe guideNormalWeight is out of range")
            }
        }
        if let raw = recipe["normalYDown"] {
            guard raw is Bool || (raw as? NSNumber).map({ CFGetTypeID($0) == CFBooleanGetTypeID() }) == true else {
                throw MaterialBundleError.invalidCapture("recipe normalYDown must be a boolean")
            }
        } else if required {
            throw MaterialBundleError.invalidCapture("recipe normalYDown is missing")
        }
    }

    /// A .pbrmaterial bundle opened for review and re-derivation: its albedo becomes the source and its manifest
    /// recipe the starting recipe. The albedo is already conditioned (delit, made tileable or repaired), so those
    /// steps are switched off to avoid applying them twice.
    public static func openMaterialBundle(_ bundle: URL) throws -> (source: MaterialSource, recipe: MaterialRecipe) {
        let manifestURL = bundle.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["bundle_kind"] as? String == "pbr-material-bundle",
              let raw = object["recipe"] as? [String: Any] else {
            throw MaterialBundleError.invalidCapture("not a Material Lab .pbrmaterial bundle")
        }
        let albedo = bundle.appendingPathComponent("albedo.png")
        guard FileManager.default.fileExists(atPath: albedo.path) else {
            throw MaterialBundleError.invalidCapture("the bundle has no albedo.png")
        }
        let prior = (raw["preset"] as? String).flatMap(MaterialPreset.init(externalName:)) ?? .flat
        var recipe = MaterialEngine.defaultRecipe(for: prior)
        func number(_ key: String) -> Float? { (raw[key] as? Double).map(Float.init) }
        recipe.heightStrength = number("height_strength") ?? recipe.heightStrength
        recipe.roughnessBase = number("roughness_base") ?? recipe.roughnessBase
        recipe.roughnessVariation = number("roughness_variation") ?? recipe.roughnessVariation
        recipe.aoRadiusPixels = number("ao_radius_pixels") ?? recipe.aoRadiusPixels
        recipe.normalStrength = number("normal_strength") ?? recipe.normalStrength
        recipe.aoStrength = number("ao_strength") ?? recipe.aoStrength
        recipe.guideNormalWeight = number("guide_normal_weight") ?? 0
        func bounded(_ key: String, _ range: ClosedRange<Float>, _ current: Float) -> Float {
            number(key).map { min(range.upperBound, max(range.lowerBound, $0)) } ?? current
        }
        recipe.tileMetres = bounded("tile_metres", MaterialRecipe.Range.tileMetres, recipe.tileMetres)
        recipe.learnedFormAmplitude = bounded("learned_form_amplitude", MaterialRecipe.Range.learnedFormAmplitude, recipe.learnedFormAmplitude)
        recipe.detailEvenness = bounded("detail_evenness", MaterialRecipe.Range.detailEvenness, recipe.detailEvenness)
        // The exported albedo has already been conditioned.
        recipe.bakedLightRemoval = 0
        recipe.midReliefShare = bounded("mid_relief_share", MaterialRecipe.Range.midReliefShare, recipe.midReliefShare)
        recipe.roughnessAlbedoLimit = bounded("roughness_albedo_limit", MaterialRecipe.Range.unit, recipe.roughnessAlbedoLimit)
        recipe.substrateRelief = bounded("substrate_relief", MaterialRecipe.Range.unit, recipe.substrateRelief)
        // 1.7.0 writes native_detail only when it was applied; absent keeps automatic.
        if let detail = number("native_detail"), detail.isFinite { recipe.nativeDetail = min(1, max(0, detail)) }
        recipe.assignedMetalness = number("assigned_metalness") ?? 0
        recipe.assignedMetalnessEnabled = raw["assigned_metalness_enabled"] as? Bool ?? false
        recipe.bentNormalEnabled = raw["bent_normal_enabled"] as? Bool ?? false
        recipe.normalYDown = raw["normal_y_down"] as? Bool ?? false
        recipe.tileWrap = raw["tile_wrap"] as? Bool ?? true
        if let polarity = raw["height_polarity"] as? Int, polarity == 1 || polarity == -1 { recipe.heightPolarity = Int32(polarity) }
        recipe.materialPreset = LibraryPreset.named(raw["material_preset"] as? String)?.id
        recipe.albedoEqualize = 0
        recipe.seamlessBlend = 0
        recipe.albedoRepair = .off
        if (object["source"] as? [String: Any])?["source_kind"] as? String == "authored_albedo" { recipe.authoredAlbedo = true }
        let label = object["semantic_label"] as? String ?? bundle.deletingPathExtension().lastPathComponent
        let source = MaterialSource(id: "bundle:\(bundle.path)", url: albedo, semanticLabel: label,
                                    category: object["category"] as? String ?? "uncategorized", origin: .imported,
                                    reviewStatus: "reviewed", originalEnvelopeURL: nil)
        return (source, recipe)
    }

    /// Reads the capture recipe back into an editable Mac recipe (absent 1.1.0 fields use defaults).
    public static func recipe(fromCaptureEnvelope url: URL) -> MaterialRecipe? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["recipe"] as? [String: Any],
              let presetName = raw["preset"] as? String,
              let preset = MaterialPreset(externalName: presetName)
        else { return nil }
        var recipe = MaterialEngine.defaultRecipe(for: preset)
        func number(_ key: String, _ range: ClosedRange<Float>) -> Float? {
            (raw[key] as? Double).map { min(range.upperBound, max(range.lowerBound, Float($0))) }
        }
        recipe.heightStrength = number("heightStrength", MaterialRecipe.Range.heightStrength) ?? recipe.heightStrength
        recipe.roughnessBase = number("roughnessBase", MaterialRecipe.Range.roughness) ?? recipe.roughnessBase
        recipe.roughnessVariation = number("roughnessVariation", MaterialRecipe.Range.roughness) ?? recipe.roughnessVariation
        recipe.aoRadiusPixels = number("aoRadiusPixels", MaterialRecipe.Range.aoRadius) ?? recipe.aoRadiusPixels
        recipe.normalStrength = number("normalStrength", MaterialRecipe.Range.normalStrength) ?? recipe.normalStrength
        recipe.aoStrength = number("aoStrength", MaterialRecipe.Range.aoStrength) ?? recipe.aoStrength
        recipe.albedoEqualize = number("albedoEqualize", MaterialRecipe.Range.albedoEqualize) ?? recipe.albedoEqualize
        recipe.seamlessBlend = number("seamlessBlend", MaterialRecipe.Range.seamlessBlend) ?? recipe.seamlessBlend
        // A capture without seamlessMode predates the seam cut and used the blend.
        recipe.seamlessMode = (raw["seamlessMode"] as? String).flatMap(SeamlessMode.init(rawValue:)) ?? .blend
        recipe.guideNormalWeight = number("guideNormalWeight", MaterialRecipe.Range.guideNormalWeight) ?? recipe.guideNormalWeight
        recipe.albedoRepair = (raw["albedoRepair"] as? String).flatMap(AlbedoRepair.init(rawValue:)) ?? .off
        recipe.tileMetres = number("tileMetres", MaterialRecipe.Range.tileMetres) ?? recipe.tileMetres
        recipe.learnedFormAmplitude = number("learnedFormAmplitude", MaterialRecipe.Range.learnedFormAmplitude) ?? recipe.learnedFormAmplitude
        recipe.bakedLightRemoval = number("bakedLightRemoval", MaterialRecipe.Range.bakedLightRemoval) ?? recipe.bakedLightRemoval
        recipe.detailEvenness = number("detailEvenness", MaterialRecipe.Range.detailEvenness) ?? recipe.detailEvenness
        recipe.midReliefShare = number("midReliefShare", MaterialRecipe.Range.midReliefShare) ?? recipe.midReliefShare
        recipe.roughnessAlbedoLimit = number("roughnessAlbedoLimit", MaterialRecipe.Range.unit) ?? recipe.roughnessAlbedoLimit
        recipe.substrateRelief = number("substrateRelief", MaterialRecipe.Range.unit) ?? recipe.substrateRelief
        recipe.nativeDetail = number("nativeDetail", MaterialRecipe.Range.unit)
        if let polarity = raw["heightPolarity"] as? Int, polarity == 1 || polarity == -1 {
            recipe.heightPolarity = Int32(polarity)
        }
        if let wrap = raw["tileWrap"] as? Bool { recipe.tileWrap = wrap }
        if let bent = raw["bentNormal"] as? Bool { recipe.bentNormalEnabled = bent }
        if let yDown = raw["normalYDown"] as? Bool { recipe.normalYDown = yDown }
        recipe.materialPreset = LibraryPreset.named(raw["materialPreset"] as? String)?.id
        return recipe
    }

    private static func verifyCaptureMetadata(_ capture: [String: Any]) throws {
        for key in ["capturedAt", "orientation", "colorProfile", "captureMode"] {
            guard let text = capture[key] as? String, !text.isEmpty, text.count <= 240 else {
                throw MaterialBundleError.invalidCapture("capture \(key) is missing")
            }
        }
        guard let crop = capture["crop"] as? [String: Any],
              Set(["topLeft", "topRight", "bottomRight", "bottomLeft"])
                .isSubset(of: Set(crop.keys))
        else { throw MaterialBundleError.invalidCapture("capture crop is missing") }
        for name in ["topLeft", "topRight", "bottomRight", "bottomLeft"] {
            guard let point = crop[name] as? [String: Any],
                  let x = point["x"] as? Double, x.isFinite, (0...1).contains(x),
                  let y = point["y"] as? Double, y.isFinite, (0...1).contains(y)
            else { throw MaterialBundleError.invalidCapture("capture crop point is invalid") }
        }
        if let raw = capture["constantColorCenterConfidence"] {
            guard let value = raw as? Double, value.isFinite, (0...1).contains(value) else {
                throw MaterialBundleError.invalidCapture("Constant Color center confidence is invalid")
            }
        }
    }

    private static func verifySeamMetrics(_ seams: [String: Any]) throws {
        for key in ["albedoValueDelta", "heightValueDelta", "heightGradientDelta"] {
            guard let value = seams[key] as? Double, value.isFinite, value >= 0 else {
                throw MaterialBundleError.invalidCapture("seam metric \(key) is missing or invalid")
            }
        }
    }

    private static func verifyEmbeddedPhoto(
        _ capture: [String: Any], prefix: String
    ) throws {
        let fields = ["Mime", "Base64", "SHA256", "Width", "Height"]
        guard fields.contains(where: { capture[prefix + $0] != nil }) else { return }
        guard let mime = capture[prefix + "Mime"] as? String,
              ["image/jpeg", "image/png", "image/heic"].contains(mime),
              let encoded = capture[prefix + "Base64"] as? String,
              let bytes = Data(base64Encoded: encoded),
              let digest = capture[prefix + "SHA256"] as? String,
              let width = capture[prefix + "Width"] as? Int,
              let height = capture[prefix + "Height"] as? Int
        else { throw MaterialBundleError.invalidCapture("\(prefix) photo metadata is incomplete") }
        try verifyDigest(bytes, expected: digest, label: prefix)
        let actual = try verifyImage(bytes, mime: mime, maxSide: 8192, square: false)
        guard actual.width == width, actual.height == height,
              actual.width * actual.height <= 50_000_000
        else { throw MaterialBundleError.invalidCapture("\(prefix) photo dimensions mismatch") }
    }

    private static func verifyDigest(_ data: Data, expected: String, label: String) throws {
        guard expected.count == 64,
              expected.allSatisfy({ $0.isHexDigit }),
              sha256(data).caseInsensitiveCompare(expected) == .orderedSame
        else { throw MaterialBundleError.invalidCapture("\(label) SHA-256 mismatch") }
    }

    private static func verifyImage(
        _ data: Data, mime: String, maxSide: Int, square: Bool
    ) throws -> (width: Int, height: Int, bitsPerComponent: Int) {
        if mime == "image/png" {
            guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
                throw MaterialBundleError.invalidCapture("PNG signature mismatch")
            }
        }
        let expectedType: String
        switch mime {
        case "image/png": expectedType = "public.png"
        case "image/jpeg": expectedType = "public.jpeg"
        case "image/heic": expectedType = "public.heic"
        default: throw MaterialBundleError.invalidCapture("unsupported image MIME")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              (CGImageSourceGetType(source) as String?) == expectedType,
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              ),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              image.width >= 2, image.height >= 2,
              image.width <= maxSide, image.height <= maxSide,
              !square || image.width == image.height
        else { throw MaterialBundleError.invalidCapture("image failed full decode or dimension check") }
        // kCGImageSourceShouldCacheImmediately forces the full pixel decode at creation, so a
        // truncated or corrupt payload fails above instead of at first draw.
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
           containsGPS(properties) {
            throw MaterialBundleError.invalidCapture("embedded image location metadata is not allowed")
        }
        return (image.width, image.height, image.bitsPerComponent)
    }

    public static func export(_ material: DerivedMaterial, into folder: URL,
                              control: DerivationControl? = nil) throws -> URL {
        if control?.shouldContinue == false { throw MaterialEngineError.cancelled }
        let fm = FileManager.default
        let name = exportSlug(material.source.semanticLabel)
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        let final = folder.appendingPathComponent("\(name)-\(suffix).pbrmaterial", isDirectory: true)
        let temp = folder.appendingPathComponent(".material-lab-\(suffix).tmp", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        var mapManifest: [String: [String: Any]] = [:]
        for kind in MaterialMapKind.allCases where kind.isExported {
            if control?.shouldContinue == false { throw MaterialEngineError.cancelled }
            guard let map = material.maps[kind] else { continue }
            let filename = "\(kind.exportedName).png"
            let url = temp.appendingPathComponent(filename)
            let saved = try pngData(for: map)
            try saved.write(to: url, options: .atomic)
            mapManifest[kind.exportedName] = [
                "file": filename,
                "sha256": sha256(saved),
                "width": map.width,
                "height": map.height,
                "pixel_format": map.format == .rgba8SRGB ? "rgba8_srgb_png" : (map.format == .r16Linear ? "r16_unorm_png" : "rgba8_linear_png"),
                "provenance": provenance(for: kind, recipe: material.recipe, learned: material.guide != nil,
                                         repaired: material.repair != nil, delit: material.relief.bakedLightingRemoved > 0,
                                         authored: material.authoredInputs)
            ]
        }
        let recipe = material.recipe
        let manifest: [String: Any] = [
            "schema_version": 1,
            "bundle_kind": "pbr-material-bundle",
            "algorithm_version": material.algorithmVersion,
            "material_id": "\(material.source.semanticLabel)-\(material.sourceSHA256.prefix(12))",
            "semantic_label": material.source.semanticLabel,
            "category": material.source.category,
            "source": [
                "path": material.source.url.lastPathComponent,
                "sha256": material.sourceSHA256,
                "color_space": "sRGB",
                "origin": material.source.origin.rawValue,
                "source_kind": material.recipe.authoredAlbedo ? "authored_albedo" : "photograph",
                "input_dimensions": [material.working.sourceWidth, material.working.sourceHeight],
                "working_image": [
                    "width": material.working.size,
                    "height": material.working.size,
                    "crop": material.working.wasCropped ? "center_square" : "none",
                    "resample": "CoreGraphics_high_quality",
                    "color_conversion": "tagged_input_to_sRGB_RGBA8",
                    "alpha": "straight_after_unpremultiply"
                ]
            ],
            "recipe": [
                "preset": recipe.preset.manifestName,
                "height_strength": tidy(recipe.heightStrength),
                "height_polarity": recipe.heightPolarity,
                "roughness_base": tidy(recipe.roughnessBase),
                "roughness_variation": tidy(recipe.roughnessVariation),
                "ao_radius_pixels": tidy(recipe.aoRadiusPixels),
                "tile_wrap": recipe.tileWrap,
                "assigned_metalness_enabled": recipe.assignedMetalnessEnabled,
                "assigned_metalness": tidy(recipe.assignedMetalness),
                "bent_normal_enabled": recipe.bentNormalEnabled,
                "normal_strength": tidy(recipe.normalStrength),
                "normal_y_down": recipe.normalYDown,
                "ao_strength": tidy(recipe.aoStrength),
                "albedo_equalize": tidy(recipe.albedoEqualize),
                "seamless_blend": tidy(recipe.seamlessBlend),
                "seamless_mode": recipe.seamlessMode.rawValue,
                "albedo_repair": (material.repair?.mode ?? .off).rawValue,
                "guide_normal_weight": tidy(material.guide == nil ? 0 : recipe.guideNormalWeight),
                "learned_form_amplitude": tidy(recipe.learnedFormAmplitude),
                "baked_light_removal": tidy(recipe.bakedLightRemoval),
                "detail_evenness": tidy(recipe.detailEvenness),
                "mid_relief_share": tidy(recipe.midReliefShare),
                "tile_metres": tidy(recipe.tileMetres),
                "roughness_albedo_limit": tidy(recipe.roughnessAlbedoLimit),
                "substrate_relief": tidy(recipe.substrateRelief)
            ],
            "normal_convention": recipe.normalConvention,
            "maps": mapManifest,
            "seam_metrics": [
                "height_value_delta": tidy(material.seams.heightValue),
                "height_gradient_delta": tidy(material.seams.heightGradient),
                "albedo_value_delta": tidy(material.seams.albedoValue)
            ],
            "relief": [
                "learned_form_rms_slope": tidy(material.relief.learnedFormRmsSlope),
                "baked_lighting": tidy(material.relief.bakedLighting),
                "baked_lighting_removed": tidy(material.relief.bakedLightingRemoved),
                "height_span_tile_widths": tidy(material.relief.heightSpanTileWidths),
                "rms_slope": tidy(material.relief.rmsSlope),
                "learned_form_share": tidy(material.relief.learnedFormShare),
                "learned_detail_correlation": tidy(material.relief.learnedDetailCorrelation),
                "detail_polarity": material.relief.detailPolarity,
                "height_wrap_seam_ratio": tidy(material.relief.heightWrapSeamRatio),
                "mid_relief_share_before": tidy(material.relief.midReliefShareBefore),
                "mid_relief_share_after": tidy(material.relief.midReliefShareAfter),
                "roughness_albedo_correlation_before": tidy(material.relief.roughnessAlbedoCorrelationBefore),
                "roughness_albedo_correlation_after": tidy(material.relief.roughnessAlbedoCorrelationAfter)
            ] as [String: Any],
            "estimation_notice": "Geometry and reflectance maps are estimates, not measured surface properties.",
            "runtime_admitted": false
        ]
        var cleanManifest = manifest
        var recipeManifest = cleanManifest["recipe"] as! [String: Any]
        if let url = recipe.reliefMaskURL {
            recipeManifest["relief_mask"] = url.lastPathComponent
            if let digest = material.reliefMaskSHA256 { recipeManifest["relief_mask_sha256"] = digest }
        }
        if let url = recipe.heightOverrideURL {
            recipeManifest["height_override"] = url.lastPathComponent
            if let digest = material.heightOverrideSHA256 { recipeManifest["height_override_sha256"] = digest }
        }
        if let preset = recipe.materialPreset { recipeManifest["material_preset"] = preset }
        // As the CLI: the 1.7.0 field is written only when it was applied, so earlier manifests stay identical.
        let nativeDetail = recipe.nativeDetail(atSize: material.working.size)
        if nativeDetail > 0 { recipeManifest["native_detail"] = tidy(nativeDetail) }
        if !material.authoredInputs.isEmpty {
            cleanManifest["authored_inputs"] = material.authoredInputs.mapValues { ["file": $0.file, "sha256": $0.sha256] }
        }
        cleanManifest["recipe"] = recipeManifest
        if let guide = material.guide, recipe.guideNormalWeight > 0 {
            cleanManifest["guide_normals"] = [
                "estimator": LearnedNormalEstimator.estimatorName,
                "contract": LearnedNormalEstimator.contract,
                "weights_sha256": guide.model.weightsSHA256,
                "moge_commit": guide.model.mogeCommit,
                "model_file": guide.model.modelFile,
                "compute_units": guide.computeUnits.rawValue,
                "work_resolution": guide.workResolution,
                "tiles": guide.tiles,
                "tiling": guide.tiling,
                "normals_sha256": guide.sha256
            ] as [String: Any]
        }
        if let repair = material.repair {
            func seam(_ s: AlbedoRepairResult.Seam) -> [String: Any] {
                ["pixel_x": tidy(s.pixelX), "pixel_y": tidy(s.pixelY), "tone_x": tidy(s.toneX),
                 "tone_y": tidy(s.toneY), "detail": tidy(s.detail)]
            }
            cleanManifest["albedo_repair"] = [
                "mode": repair.mode.rawValue,
                "method": repair.method.rawValue,
                "band_fraction": tidy(repair.bandFraction),
                "cut_cost_ratio": tidy(repair.cutCostRatio),
                "offset_px": [repair.offsetX, repair.offsetY],
                "albedo_equalize": tidy(recipe.albedoEqualize),
                "source_sha256": material.sourceSHA256,
                "source_rgba8_sha256": repair.sourceRGBA8SHA256,
                "repaired_rgba8_sha256": repair.repairedRGBA8SHA256,
                "seam_before": seam(repair.before),
                "seam_after": seam(repair.after),
                "seam_measure": "linear_light_luminance_v1"
            ] as [String: Any]
        }
        guard JSONSerialization.isValidJSONObject(cleanManifest) else {
            throw MaterialBundleError.exportFailed("manifest serialization")
        }
        let json = try JSONSerialization.data(withJSONObject: cleanManifest, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: temp.appendingPathComponent("manifest.json"), options: .atomic)
        if control?.shouldContinue == false { throw MaterialEngineError.cancelled }
        try fm.moveItem(at: temp, to: final)
        return final
    }

    public static func writePNG(_ map: MaterialMapData, to url: URL) throws {
        try pngData(for: map).write(to: url, options: .atomic)
    }

    /// Encodes raw samples with the same PNG writer as the CLI.
    public static func pngData(for map: MaterialMapData) throws -> Data {
        guard let width = UInt32(exactly: map.width), let height = UInt32(exactly: map.height),
              map.rowBytes > 0 else { throw MaterialBundleError.exportFailed("Invalid map dimensions") }
        let format: PBRLabPixelFormat = switch map.format {
        case .rgba8SRGB: PBRLabPixelFormatRGBA8SRGB
        case .rgba8Linear: PBRLabPixelFormatRGBA8Linear
        case .r16Linear: PBRLabPixelFormatR16UNormLE
        }
        return try map.bytes.withUnsafeBytes { raw in
            var native = PBRLabMap(pixels: raw.bindMemory(to: UInt8.self).baseAddress,
                                   width: width, height: height, row_bytes: map.rowBytes,
                                   byte_count: raw.count, format: format)
            var bytes: UnsafePointer<UInt8>?
            var count = 0
            var error = [CChar](repeating: 0, count: 256)
            let handle = PBRLabEncodeMapPNG(&native, &bytes, &count, &error, error.count)
            guard let handle, let bytes else {
                throw MaterialBundleError.exportFailed(String(decoding: error.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
            }
            return Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: count,
                        deallocator: .custom { _, _ in PBRLabFreePNG(handle) })
        }
    }

    private static func provenance(for kind: MaterialMapKind, recipe: MaterialRecipe, learned: Bool,
                                   repaired: Bool, delit: Bool, authored: [String: AuthoredInput] = [:]) -> String {
        switch kind {
        case .albedo where !repaired && recipe.authoredAlbedo: return "authored_albedo"
        case .normal where authored["normal"] != nil: return "authored_normal_map"
        case .roughness where authored["roughness"] != nil: return "authored_roughness_map"
        case .ao where authored["ao"] != nil: return "authored_ao_map"
        case .orm where authored["metalness"] != nil || authored["roughness"] != nil || authored["ao"] != nil:
            return "authored_and_estimated_channels"
        case .height where recipe.heightOverrideURL == nil && authored["normal"] != nil:
            return "integrated_from_authored_normal_map"
        default: break
        }
        return switch kind {
        case .albedo where repaired: "repaired_tileable_albedo_derived_from_source"
        case .albedo where delit: "delit_source_color_srgb"
        case .albedo: "source_color_resampled_srgb"
        case .roughness: "artist_prior_with_estimated_variation"
        case .orm: recipe.assignedMetalnessEnabled
            ? "estimated_ao_roughness_plus_artist_assigned_metalness"
            : "unavailable_without_artist_assigned_metalness"
        case .height:
            if recipe.heightOverrideURL != nil { "authored_height_override" }
            else if learned { recipe.preset == .flat ? "learned_normals" : "estimated_from_albedo_and_learned_normals" }
            else { "pseudo_height_estimated_from_color" }
        default: recipe.heightOverrideURL == nil
            ? "derived_from_estimated_pseudo_height"
            : "derived_from_authored_height_override"
        }
    }

    /// Float parameters serialized at their meaningful precision (0.22 rather than 0.2199999988).
    private static func tidy(_ value: Float) -> Double {
        Double(String(format: "%.6g", value)) ?? Double(value)
    }

    /// Filesystem-safe, byte-bounded bundle name derived from the semantic label.
    public static func exportSlug(_ label: String, maxBytes: Int = 80) -> String {
        var slug = ""
        var lastWasDash = true
        for scalar in label.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                let next = slug + String(scalar)
                guard next.utf8.count <= maxBytes else { break }
                slug = next
                lastWasDash = false
            } else if !lastWasDash {
                guard slug.utf8.count + 1 <= maxBytes else { break }
                slug.append("-")
                lastWasDash = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? "material" : slug
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func containsGPS(_ value: Any?) -> Bool {
        guard let value else { return false }
        if let dictionary = value as? [String: Any] {
            return dictionary.contains {
                $0.key.lowercased().contains("gps") ||
                $0.key.lowercased().contains("location") ||
                $0.key.lowercased().contains("latitude") ||
                $0.key.lowercased().contains("longitude") ||
                containsGPS($0.value)
            }
        }
        if let array = value as? [Any] { return array.contains(where: { containsGPS($0) }) }
        return false
    }
}
