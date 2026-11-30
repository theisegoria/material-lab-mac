// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import CoreGraphics
import Foundation
import MaterialLabCore

/// Material operations on derived bundles (core `PBRLabLayerBundles`, `PBRLabVariantBundle`, `PBRLabLargeTileBundle`):
/// each reads valid `.pbrmaterial` bundles, never changes them, and writes a new bundle whose manifest records the
/// operation and its sources (docs/BUNDLE_FORMAT.md, "Composed bundles").
public enum MaterialComposer {
    public enum ComposeError: LocalizedError {
        case failed(String)
        public var errorDescription: String? {
            switch self { case .failed(let message): message }
        }
    }

    /// Layers `top` over `base` (both bundles) into a new bundle at `output`, which must not exist.
    public static func layer(base: URL, top: URL, parameters: LayerParameters, maskImage: URL? = nil, output: URL,
                             label: String? = nil, materialID: String? = nil) throws {
        var params = parameters.native
        try call { error, capacity in
            PBRLabLayerBundles(base.path, top.path, &params, maskImage?.path, output.path, label, materialID, error, capacity)
        }
    }

    /// A seeded variant of `bundle` into a new bundle at `output`.
    public static func variant(of bundle: URL, parameters: VariantParameters, output: URL,
                               label: String? = nil, materialID: String? = nil) throws {
        var params = parameters.native
        try call { error, capacity in
            PBRLabVariantBundle(bundle.path, &params, output.path, label, materialID, error, capacity)
        }
    }

    /// A 2 x 2 or 4 x 4 non-repeating tile of `bundle` into a new bundle at `output` (at most 8192 pixels).
    public static func largeTile(of bundle: URL, parameters: LargeTileParameters, output: URL,
                                 label: String? = nil, materialID: String? = nil) throws {
        var params = parameters.native
        try call { error, capacity in
            PBRLabLargeTileBundle(bundle.path, &params, output.path, label, materialID, error, capacity)
        }
    }

    /// A free output location beside `bundle`: "<stem> <suffix>.pbrmaterial", numbered when taken.
    public static func outputURL(beside bundle: URL, suffix: String) -> URL {
        let folder = bundle.deletingLastPathComponent()
        let stem = bundle.deletingPathExtension().lastPathComponent
        var candidate = folder.appendingPathComponent("\(stem) \(suffix).pbrmaterial", isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(stem) \(suffix) \(n).pbrmaterial", isDirectory: true)
            n += 1
        }
        return candidate
    }

    static func call(_ body: (UnsafeMutablePointer<CChar>, Int) -> Int32) throws {
        var error = [CChar](repeating: 0, count: 1024)
        let ok = error.withUnsafeMutableBufferPointer { buffer in body(buffer.baseAddress!, buffer.count) }
        guard ok != 0 else { throw ComposeError.failed(String(cBuffer: error)) }
    }
}

// MARK: - Parameters

public enum LayerMask: String, CaseIterable, Identifiable, Sendable, Codable {
    case height, slope, noise, image
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .height: L("Height")
        case .slope: L("Slope")
        case .noise: L("Noise")
        case .image: L("Painted mask")
        }
    }
    public var explanation: String {
        switch self {
        case .height: L("The top layer appears where the base is high (inverted: in its hollows).")
        case .slope: L("The top layer appears where the base is steep (inverted: on flat areas).")
        case .noise: L("A seeded, tileable noise pattern decides where the top layer appears.")
        case .image: L("A grey image you painted: white shows the top layer.")
        }
    }
    public var symbol: String {
        switch self {
        case .height: "mountain.2"
        case .slope: "angle"
        case .noise: "aqi.medium"
        case .image: "paintbrush.pointed"
        }
    }
    var native: PBRLabLayerMaskKind {
        switch self {
        case .height: PBRLabLayerMaskHeight
        case .slope: PBRLabLayerMaskSlope
        case .noise: PBRLabLayerMaskNoise
        case .image: PBRLabLayerMaskImage
        }
    }
}

/// `PBRLabLayerParams`, with the core's defaults per mask.
public struct LayerParameters: Equatable, Sendable, Codable {
    public var mask: LayerMask
    public var threshold: Float
    public var softness: Float
    public var invert: Bool
    public var seed: UInt32
    public var noiseScale: Float
    public var noiseContrast: Float
    public var heightBlend: Float
    /// Reoriented-normal blend of the two normal maps instead of normals re-derived from the blended height.
    public var reorientedNormals: Bool

    public static let thresholdRange: ClosedRange<Float> = 0...1
    public static let softnessRange: ClosedRange<Float> = 0...0.5
    public static let noiseScaleRange: ClosedRange<Float> = 1...64
    public static let noiseContrastRange: ClosedRange<Float> = 0.1...8
    public static let heightBlendRange: ClosedRange<Float> = 0...0.95

    public init(mask: LayerMask) {
        let d = PBRLabDefaultLayerParams(mask.native)
        self.mask = mask
        threshold = d.threshold
        softness = d.softness
        invert = d.invert != 0
        seed = d.seed
        noiseScale = d.noise_scale
        noiseContrast = d.noise_contrast
        heightBlend = d.height_blend
        reorientedNormals = d.normal_blend != 0
    }

    var native: PBRLabLayerParams {
        var p = PBRLabDefaultLayerParams(mask.native)
        p.threshold = threshold
        p.softness = softness
        p.invert = invert ? 1 : 0
        p.seed = seed
        p.noise_scale = noiseScale
        p.noise_contrast = noiseContrast
        p.height_blend = min(heightBlend, Self.heightBlendRange.upperBound)
        p.normal_blend = reorientedNormals ? 1 : 0
        return p
    }
}

/// `PBRLabVariantParams`: the maximum shifts a seed may draw, with the core's defaults.
public struct VariantParameters: Equatable, Sendable, Codable {
    public var seed: UInt32
    public var hueDegrees: Float
    public var saturation: Float
    public var value: Float
    public var roughness: Float
    public var relief: Float
    public var offset: Bool
    public var rotation: Bool

    public init(seed: UInt32) {
        let d = PBRLabDefaultVariantParams(seed)
        self.seed = seed
        hueDegrees = d.hue_degrees
        saturation = d.saturation
        value = d.value
        roughness = d.roughness
        relief = d.relief
        offset = d.offset != 0
        rotation = d.rotation != 0
    }

    /// Scales every shift by `strength` (the CLI's --variant-strength, 0...3), within the core's limits.
    public mutating func scale(by strength: Float) {
        let base = VariantParameters(seed: seed)
        hueDegrees = min(base.hueDegrees * strength, 180)
        saturation = min(base.saturation * strength, 0.5)
        value = min(base.value * strength, 0.5)
        roughness = min(base.roughness * strength, 0.5)
        relief = min(base.relief * strength, 0.9)
    }

    var native: PBRLabVariantParams {
        var p = PBRLabDefaultVariantParams(seed)
        p.hue_degrees = hueDegrees
        p.saturation = saturation
        p.value = value
        p.roughness = roughness
        p.relief = relief
        p.offset = offset ? 1 : 0
        p.rotation = rotation ? 1 : 0
        return p
    }
}

/// `PBRLabLargeTileParams`, with the core's defaults.
public struct LargeTileParameters: Equatable, Sendable, Codable {
    public var tiles: UInt32
    public var seed: UInt32
    public var patch: Float
    public var sharpness: Float

    public static let patchRange: ClosedRange<Float> = 0.125...1
    public static let sharpnessRange: ClosedRange<Float> = 1...16

    public init(tiles: UInt32 = 2, seed: UInt32 = 1) {
        let d = PBRLabDefaultLargeTileParams(tiles, seed)
        self.tiles = tiles
        self.seed = seed
        patch = d.patch
        sharpness = d.sharpness
    }

    /// The output size for a source of `size` pixels, or nil when it would exceed 8192.
    public func outputSize(forSource size: Int) -> Int? {
        let out = size * Int(tiles)
        return out <= 8192 ? out : nil
    }

    var native: PBRLabLargeTileParams {
        var p = PBRLabDefaultLargeTileParams(tiles, seed)
        p.patch = patch
        p.sharpness = sharpness
        return p
    }
}

// MARK: - Live layer preview

/// Two decoded bundles held in memory so the layer mask can be previewed live as its parameters change
/// (`PBRLabLayerWeights`). Loading decodes the bundles once; `weights` is then fast at working sizes.
public final class LayerPreviewSession: @unchecked Sendable {
    private let base: OpaquePointer
    private let top: OpaquePointer
    private let lock = NSLock()
    public let size: Int

    public init(base: URL, top: URL) throws {
        var error = [CChar](repeating: 0, count: 1024)
        let capacity = error.count
        guard let b = PBRLabLoadBundleMaps(base.path, &error, capacity) else {
            throw MaterialComposer.ComposeError.failed(String(cBuffer: error))
        }
        guard let t = PBRLabLoadBundleMaps(top.path, &error, capacity) else {
            PBRLabFreeBundleMaps(b)
            throw MaterialComposer.ComposeError.failed(String(cBuffer: error))
        }
        self.base = b
        self.top = t
        size = Int(PBRLabBundleMapsGet(b)!.pointee.size)
    }

    deinit {
        PBRLabFreeBundleMaps(base)
        PBRLabFreeBundleMaps(top)
    }

    /// The top layer's weight per pixel (255 = top only) as a grey image, base-size square.
    public func weights(_ parameters: LayerParameters, maskImage: URL? = nil) throws -> CGImage {
        var params = parameters.native
        var pixels = Data(count: size * size)
        lock.lock()
        defer { lock.unlock() }
        try pixels.withUnsafeMutableBytes { raw in
            try MaterialComposer.call { error, capacity in
                PBRLabLayerBundleWeights(base, top, &params, maskImage?.path,
                                         raw.bindMemory(to: UInt8.self).baseAddress, size, error, capacity)
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: size,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw MaterialComposer.ComposeError.failed(L("Cannot build the mask preview.")) }
        return image
    }

    /// Fraction of the tile where the top layer dominates (weight above one half), for a caption.
    public static func coverage(of weights: CGImage) -> Double {
        guard let data = weights.dataProvider?.data as Data? else { return 0 }
        let count = data.reduce(0) { $0 + ($1 >= 128 ? 1 : 0) }
        return Double(count) / Double(max(data.count, 1))
    }
}
