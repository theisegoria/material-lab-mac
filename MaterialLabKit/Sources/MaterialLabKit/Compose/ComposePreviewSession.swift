// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import CoreGraphics
import Foundation
import MaterialLabCore

/// One decoded bundle, for live previews of a variant or a large tile (`PBRLabMakeVariant`, `PBRLabMakeLargeTile`)
/// before anything is written. Previews return the albedo of the result.
public final class ComposePreviewSession: @unchecked Sendable {
    private let handle: OpaquePointer
    private let lock = NSLock()
    public let size: Int
    public let albedo: CGImage?

    public init(bundle: URL) throws {
        var error = [CChar](repeating: 0, count: 1024)
        let capacity = error.count
        guard let h = PBRLabLoadBundleMaps(bundle.path, &error, capacity) else {
            throw MaterialComposer.ComposeError.failed(String(cBuffer: error))
        }
        handle = h
        let maps = PBRLabBundleMapsGet(h)!.pointee
        size = Int(maps.size)
        albedo = Self.image(rgba: maps.albedo_rgba8, size: size)
    }

    deinit { PBRLabFreeBundleMaps(handle) }

    public func variant(_ parameters: VariantParameters) throws -> (albedo: CGImage, drawn: VariantInfo) {
        var params = parameters.native
        var shading = PBRLabBundleMapsRecipe(handle)
        var info = PBRLabVariantInfo()
        lock.lock()
        defer { lock.unlock() }
        let result = try make { error, capacity in
            PBRLabMakeVariant(PBRLabBundleMapsGet(handle), &params, &shading, &info, nil, error, capacity)
        }
        defer { PBRLabFreeResult(result) }
        return (try Self.albedo(of: result), VariantInfo(info))
    }

    /// The large tile's albedo, or nil when it would exceed `maximumSize` (previews stay cheap).
    public func largeTile(_ parameters: LargeTileParameters, maximumSize: Int = 4096) throws -> CGImage? {
        guard let out = parameters.outputSize(forSource: size), out <= maximumSize else { return nil }
        var params = parameters.native
        var shading = PBRLabBundleMapsRecipe(handle)
        lock.lock()
        defer { lock.unlock() }
        let result = try make { error, capacity in
            PBRLabMakeLargeTile(PBRLabBundleMapsGet(handle), &params, &shading, nil, error, capacity)
        }
        defer { PBRLabFreeResult(result) }
        return try Self.albedo(of: result)
    }

    private func make(_ body: (UnsafeMutablePointer<CChar>, Int) -> OpaquePointer?) throws -> OpaquePointer {
        var error = [CChar](repeating: 0, count: 1024)
        let capacity = error.count
        let result = error.withUnsafeMutableBufferPointer { buffer in body(buffer.baseAddress!, capacity) }
        guard let result else { throw MaterialComposer.ComposeError.failed(String(cBuffer: error)) }
        return result
    }

    private static func albedo(of result: OpaquePointer) throws -> CGImage {
        var map = PBRLabMap()
        guard PBRLabGetMap(result, PBRLabMapAlbedo, &map) != 0, let pixels = map.pixels,
              let image = image(rgba: pixels, size: Int(map.width))
        else { throw MaterialComposer.ComposeError.failed(L("Cannot build the preview.")) }
        return image
    }

    static func image(rgba: UnsafePointer<UInt8>?, size: Int) -> CGImage? {
        guard let rgba, size > 0 else { return nil }
        let data = Data(bytes: rgba, count: size * size * 4)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// What a variant seed drew (`PBRLabVariantInfo`), for a caption.
public struct VariantInfo: Equatable, Sendable {
    public var hueDegrees: Float
    public var saturationScale: Float
    public var valueScale: Float
    public var roughnessOffset: Float
    public var reliefScale: Float
    public var quarterTurns: Int
    public var mirrored: Bool

    init(_ info: PBRLabVariantInfo) {
        hueDegrees = info.hue_degrees
        saturationScale = info.saturation_scale
        valueScale = info.value_scale
        roughnessOffset = info.roughness_offset
        reliefScale = info.relief_scale
        quarterTurns = Int(info.quarter_turns)
        mirrored = info.mirrored != 0
    }
}
