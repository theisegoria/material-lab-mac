// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MaterialLabKit

/// Writes a deterministic, tileable test photo (layered sine relief with colour variation) as a PNG.
func makeTestImage(size: Int, seed: Double = 1, in folder: URL) throws -> URL {
    var pixels = [UInt8](repeating: 255, count: size * size * 4)
    for y in 0..<size {
        for x in 0..<size {
            let u = Double(x) / Double(size) * 2 * .pi, v = Double(y) / Double(size) * 2 * .pi
            let h = 0.5 + 0.18 * sin(3 * u + seed) * cos(2 * v) + 0.12 * sin(11 * u + 7 * v + seed) + 0.06 * cos(23 * v - 5 * u)
            let i = (y * size + x) * 4
            pixels[i] = UInt8(max(0, min(255, (h * 0.95 + 0.04) * 255)))
            pixels[i + 1] = UInt8(max(0, min(255, h * 0.85 * 255)))
            pixels[i + 2] = UInt8(max(0, min(255, h * 0.72 * 255)))
        }
    }
    return try writeTestPixels(pixels, size: size, to: folder.appending(path: "test-\(size)-\(Int(seed)).png"))
}

private func writeTestPixels(_ pixels: [UInt8], size: Int, to url: URL) throws -> URL {
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return url
}

private func makeLitGuideFixture(in folder: URL) throws -> (MaterialSource, GuideNormals) {
    let size = 128
    var photo = [UInt8](repeating: 255, count: size * size * 4)
    var normals = photo
    for y in 0..<size {
        for x in 0..<size {
            let u = Double(x) / Double(size) * 2 * .pi
            let v = Double(y) / Double(size) * 2 * .pi
            let dx = 0.6 * cos(3 * u) * cos(4 * v)
            let dy = 0.8 * sin(3 * u) * sin(4 * v)
            let length = sqrt(1 + dx * dx + dy * dy)
            let offset = (y * size + x) * 4
            for (channel, component) in [-dx, -dy, 1].enumerated() {
                normals[offset + channel] = UInt8((127.5 * (1 + component / length)).rounded())
            }
            let nx = Double(normals[offset]) / 127.5 - 1
            let ny = Double(normals[offset + 1]) / 127.5 - 1
            let nz = Double(normals[offset + 2]) / 127.5 - 1
            let linear = 0.4 * max(0.05, (-0.5 * nx + 0.5 * ny + 0.7 * nz) / sqrt(0.99))
            let value = UInt8((255 * (1.055 * pow(linear, 1 / 2.4) - 0.055)).rounded())
            for channel in 0..<3 { photo[offset + channel] = value }
        }
    }
    let url = try writeTestPixels(photo, size: size, to: folder.appending(path: "lit-guide.png"))
    let bytes = Data(normals)
    let model = LearnedModelInfo(origin: .environment, compiledURL: url, modelFile: "fixture.mlmodelc",
                                 weightsSHA256: MaterialEngine.sha256Hex(bytes),
                                 mogeCommit: String(repeating: "0", count: 40), version: "fixture", installedAt: .distantPast)
    let guide = GuideNormals(rgba8: bytes, size: size, workResolution: size, tiles: 1,
                             tiling: "wrap_padded_rot180_detilted_v2", sha256: MaterialEngine.sha256Hex(bytes),
                             computeUnits: .cpuOnly, model: model, inferenceDuration: 0, wasCached: false)
    return (MaterialSource(imageURL: url), guide)
}

func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("MaterialLabKitTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct DerivationTests {
    @Test func libraryPresetsCarryTheSixteenFields() {
        for preset in LibraryPreset.all {
            let recipe = MaterialRecipe.library(preset)
            let native = MaterialEngine.nativeRecipe(for: recipe, size: 256, hasGuide: true)
            #expect(native.learned_form_amplitude == preset.recipe.learned_form_amplitude)
            #expect(native.baked_light_removal == preset.recipe.baked_light_removal)
            #expect(native.detail_evenness == preset.recipe.detail_evenness)
        }
        #expect(LibraryPreset.all.filter { $0.recipe.detail_evenness > 0 }.count == 9)
    }

    @Test func oldRecipeJSONWithoutSixteenFieldsDecodesToPriorDefaults() throws {
        for prior in MaterialPreset.allCases {
            let defaults = MaterialEngine.defaultRecipe(for: prior)
            let data = try JSONEncoder().encode(["preset": prior])
            let recipe = try JSONDecoder().decode(MaterialRecipe.self, from: data)
            #expect(recipe.learnedFormAmplitude == defaults.learnedFormAmplitude)
            #expect(recipe.bakedLightRemoval == defaults.bakedLightRemoval)
            #expect(recipe.detailEvenness == defaults.detailEvenness)
        }
    }

    @Test func manifestsRecordTheSixteenRecipeAndReliefFields() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (source, guide) = try makeLitGuideFixture(in: folder)
        let preset = try #require(LibraryPreset.named("bare-sheet-metal"))
        var recipe = MaterialRecipe.library(preset)
        recipe.guideNormalWeight = 1
        let material = try MaterialEngine.derive(source: source, recipe: recipe, preparedGuide: guide)
        let bundle = try MaterialBundle.export(material, into: folder)
        let bytes = try Data(contentsOf: bundle.appending(path: "manifest.json"))
        let manifest = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let recorded = try #require(manifest["recipe"] as? [String: Any])
        #expect((0...2).contains(try #require(recorded["learned_form_amplitude"] as? Double)))
        #expect((0...1).contains(try #require(recorded["baked_light_removal"] as? Double)))
        #expect(abs((try #require(recorded["detail_evenness"] as? Double)) - Double(recipe.detailEvenness)) < 0.0001)
        let relief = try #require(manifest["relief"] as? [String: Double])
        #expect((0...1e4).contains(try #require(relief["learned_form_rms_slope"])))
        #expect((0.03...1).contains(try #require(relief["baked_lighting"])))
        #expect((try #require(relief["baked_lighting_removed"])) > 0)
    }

    @Test func reopenedBundleDoesNotDeLightTwice() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (source, guide) = try makeLitGuideFixture(in: folder)
        var recipe = MaterialEngine.defaultRecipe(for: .stone)
        recipe.guideNormalWeight = 1
        let material = try MaterialEngine.derive(source: source, recipe: recipe, preparedGuide: guide)
        #expect(material.relief.bakedLightingRemoved > 0)
        let bundle = try MaterialBundle.export(material, into: folder)
        let reopened = try MaterialBundle.openMaterialBundle(bundle).recipe
        #expect(reopened.bakedLightRemoval == 0)
    }

    @Test func derivesEveryMapThroughTheBridgeAtTheRequestedSize() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = try makeTestImage(size: 300, in: folder)
        var recipe = MaterialEngine.defaultRecipe(for: .stone)
        recipe.bentNormalEnabled = true
        let progress = ProgressLog()
        let material = try await MaterialEngine.derive(source: MaterialSource(imageURL: image), recipe: recipe, size: 256) {
            progress.append($0)
        }
        for kind: MaterialMapKind in [.albedo, .height, .normal, .roughness, .ao, .cavity, .convexity, .slope, .edge, .bentNormal] {
            let map = try #require(material.maps[kind], "missing \(kind)")
            #expect(map.width == 256 && map.height == 256)
            #expect(material.previews[kind] != nil)
        }
        #expect(material.maps[.orm] == nil, "no ORM without assigned metalness")
        #expect(material.working.size == 256)
        #expect(material.relief.rmsSlope > 0)
        #expect(progress.values.last == 1)
        #expect(progress.values == progress.values.sorted(), "progress only moves forward")
    }

    @Test func sameInputGivesIdenticalMapsAndBundleValidates() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = try makeTestImage(size: 256, in: folder)
        let source = MaterialSource(imageURL: image)
        let recipe = MaterialEngine.defaultRecipe(for: .stone)
        let a = try await MaterialEngine.derive(source: source, recipe: recipe, size: 256)
        let b = try await MaterialEngine.derive(source: source, recipe: recipe, size: 256)
        #expect(a.maps[.height]?.bytes == b.maps[.height]?.bytes)
        #expect(a.maps[.normal]?.bytes == b.maps[.normal]?.bytes)
        let bundle = try MaterialBundle.export(a, into: folder)
        for name in ["manifest.json", "albedo.png", "height.png", "normal.png", "roughness.png", "ao.png"] {
            #expect(FileManager.default.fileExists(atPath: bundle.appendingPathComponent(name).path), "\(name)")
        }
        // The bundle reads back through the core's own reader (used by layers, variants and large tiles).
        let session = try ComposePreviewSession(bundle: bundle)
        #expect(session.size == 256)
        #expect(session.albedo != nil)
    }

    @Test func manifestRecordsDelitAlbedoProvenance() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (source, guide) = try makeLitGuideFixture(in: folder)
        var recipe = MaterialEngine.defaultRecipe(for: .stone)
        func provenance(_ material: DerivedMaterial) throws -> String {
            let bundle = try MaterialBundle.export(material, into: folder)
            let data = try Data(contentsOf: bundle.appending(path: "manifest.json"))
            let document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let maps = try #require(document["maps"] as? [String: [String: Any]])
            return try #require(maps["albedo"]?["provenance"] as? String)
        }
        let material = try await MaterialEngine.derive(source: source, recipe: recipe, size: guide.size)
        #expect(try provenance(material) == "source_color_resampled_srgb")

        recipe.guideNormalWeight = 1
        let delit = try MaterialEngine.derive(source: source, recipe: recipe, preparedGuide: guide)
        #expect(delit.relief.bakedLightingRemoved > 0)
        #expect(try provenance(delit) == "delit_source_color_srgb")
    }

    @Test func exportedMapsMatchCoreEncoderBytes() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = 256
        let image = try makeTestImage(size: size, in: folder)
        let preset = try #require(LibraryPreset.named("bare-sheet-metal"))
        var recipe = MaterialRecipe.library(preset)
        recipe.bentNormalEnabled = true
        let material = try await MaterialEngine.derive(source: MaterialSource(imageURL: image), recipe: recipe, size: size)
        let bundle = try MaterialBundle.export(material, into: folder)

        var reference: URL?
        if let path = ProcessInfo.processInfo.environment["MATERIALLAB_CLI"] {
            func runCLI(_ arguments: [String]) throws {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                try process.run()
                process.waitUntilExit()
                try #require(process.terminationStatus == 0)
            }
            let cliBundle = folder.appending(path: "cli.pbrmaterial")
            try runCLI(["--input", image.path, "--output", cliBundle.path,
                        "--preset", preset.id, "--bent-normal"])
            try runCLI(["--validate", bundle.path])
            reference = cliBundle
        }

        let manifestBytes = try Data(contentsOf: bundle.appending(path: "manifest.json"))
        let manifest = try #require(JSONSerialization.jsonObject(with: manifestBytes) as? [String: Any])
        let maps = try #require(manifest["maps"] as? [String: [String: Any]])
        #expect(maps.count == 11)
        for (kind, map) in material.maps where kind.isExported {
            let name = kind.exportedName
            let filename = try #require(maps[name]?["file"] as? String)
            let bytes = try Data(contentsOf: bundle.appending(path: filename))
            #expect(bytes == (try MaterialBundle.pngData(for: map)), "\(name)")
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            #expect(maps[name]?["sha256"] as? String == digest)
            if let reference {
                let cliBytes = try Data(contentsOf: reference.appending(path: filename))
                #expect(bytes == cliBytes, "\(name) differs from CLI")
            }
        }
    }

    @Test func manifestKeepsTheNeuralTextureStudioContract() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = try makeTestImage(size: 128, in: folder)
        var recipe = MaterialEngine.defaultRecipe(for: .stone)
        recipe.bentNormalEnabled = true
        recipe.assignedMetalnessEnabled = true
        recipe.normalYDown = true
        let material = try await MaterialEngine.derive(source: MaterialSource(imageURL: image), recipe: recipe, size: 128)
        let bundle = try MaterialBundle.export(material, into: folder)
        let bytes = try Data(contentsOf: bundle.appending(path: "manifest.json"))
        let manifest = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(manifest["bundle_kind"] as? String == "pbr-material-bundle")
        let recordedRecipe = try #require(manifest["recipe"] as? [String: Any])
        #expect(recordedRecipe["normal_y_down"] as? Bool == true)
        let relief = try #require(manifest["relief"] as? [String: Any])
        #expect((relief["height_span_tile_widths"] as? Double)?.isFinite == true)
        let maps = try #require(manifest["maps"] as? [String: [String: Any]])
        let roles: Set<String> = ["albedo", "height", "normal", "roughness", "ao", "cavity",
                                  "convexity", "slope", "edge", "bent_normal", "orm"]
        #expect(Set(maps.keys) == roles)
        for role in roles {
            let file = try #require(maps[role]?["file"] as? String)
            #expect(file == "\(role).png")
            #expect(FileManager.default.fileExists(atPath: bundle.appending(path: file).path))
        }
    }

    @Test func cancellationStopsTheCoreAndThrows() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = try makeTestImage(size: 512, in: folder)
        let source = MaterialSource(imageURL: image)
        let started = Date()
        let task = Task {
            try await MaterialEngine.derive(source: source, recipe: MaterialEngine.defaultRecipe(for: .stone), size: 2048)
        }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await #expect(throws: MaterialEngineError.self) { _ = try await task.value }
        // A 2K derivation takes seconds; a cancelled one returns at the core's next checkpoint.
        #expect(Date().timeIntervalSince(started) < 10)
    }

    @Test @MainActor func documentDerivesAndCancels() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = MaterialDocument(imageURL: try makeTestImage(size: 256, in: folder))
        document.outputSize = 256
        #expect(document.state == .ready)
        await document.derive()
        #expect(document.state == .derived)
        #expect(document.material?.maps[.albedo] != nil)
        let bundle = try document.writeBundle(into: folder)
        #expect(bundle.pathExtension == "pbrmaterial")
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Float] = []
    func append(_ value: Float) { lock.lock(); stored.append(value); lock.unlock() }
    var values: [Float] { lock.lock(); defer { lock.unlock() }; return stored }
}

struct RecipeTests {
    @Test func recipeRoundTripsThroughJSON() throws {
        var recipe = MaterialEngine.defaultRecipe(for: .coatedMetal)
        recipe.heightStrength = 0.31
        recipe.heightPolarity = -1
        recipe.assignedMetalnessEnabled = true
        recipe.assignedMetalness = 0.8
        recipe.seamlessBlend = 0.1
        recipe.seamlessMode = .blend
        recipe.albedoRepair = .quilt
        recipe.tileMetres = 2.5
        recipe.normalYDown = true
        let data = try JSONEncoder().encode(recipe)
        let decoded = try JSONDecoder().decode(MaterialRecipe.self, from: data)
        #expect(decoded == recipe)
    }

    @Test func oldRecipesDecodeOnTheirPresetDefaults() throws {
        let json = #"{"preset":"stone","heightStrength":0.4}"#
        let decoded = try JSONDecoder().decode(MaterialRecipe.self, from: Data(json.utf8))
        var expected = MaterialEngine.defaultRecipe(for: .stone)
        expected.heightStrength = 0.4
        #expect(decoded == expected)
    }

    @Test func outOfRangeValuesAreClamped() throws {
        let json = #"{"preset":"flat","tileMetres":500,"midReliefShare":-3}"#
        let decoded = try JSONDecoder().decode(MaterialRecipe.self, from: Data(json.utf8))
        #expect(decoded.tileMetres == MaterialRecipe.Range.tileMetres.upperBound)
        #expect(decoded.midReliefShare == 0)
    }

    @Test @MainActor func sectionResetRestoresOnlyItsValues() {
        let baseline = MaterialEngine.defaultRecipe(for: .stone)
        var recipe = baseline
        recipe.heightStrength = 0.45
        recipe.roughnessBase = 0.1
        #expect(recipe.differs(from: baseline, in: [\.heightStrength]))
        recipe.reset([\.heightStrength], to: baseline)
        #expect(recipe.heightStrength == baseline.heightStrength)
        #expect(recipe.roughnessBase == 0.1)

        recipe.heightStrength = 0.45
        recipe.learnedFormAmplitude = 0.75
        recipe.bakedLightRemoval = 0.5
        recipe.detailEvenness = 0.25
        #expect(recipe.differs(from: baseline, in: SurfaceSection.keys))
        recipe.reset(SurfaceSection.keys, to: baseline)
        #expect(!recipe.differs(from: baseline, in: SurfaceSection.keys))
        #expect(recipe.learnedFormAmplitude == baseline.learnedFormAmplitude)
        #expect(recipe.bakedLightRemoval == baseline.bakedLightRemoval)
        #expect(recipe.detailEvenness == baseline.detailEvenness)
        #expect(recipe.heightStrength == 0.45)
    }
}

struct ComposeTests {
    /// Two small derived bundles to compose.
    func bundles(in folder: URL) async throws -> (URL, URL) {
        let recipe = MaterialEngine.defaultRecipe(for: .stone)
        let a = try await MaterialEngine.derive(source: MaterialSource(imageURL: try makeTestImage(size: 128, seed: 1, in: folder)),
                                                recipe: recipe, size: 128)
        let b = try await MaterialEngine.derive(source: MaterialSource(imageURL: try makeTestImage(size: 128, seed: 5, in: folder)),
                                                recipe: recipe, size: 128)
        let first = folder.appendingPathComponent("a", isDirectory: true), second = folder.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        return (try MaterialBundle.export(a, into: first), try MaterialBundle.export(b, into: second))
    }

    @Test func layerVariantAndLargeTileWriteBundles() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (base, top) = try await bundles(in: folder)

        let session = try LayerPreviewSession(base: base, top: top)
        var params = LayerParameters(mask: .noise)
        params.threshold = 0.5
        let weights = try session.weights(params)
        #expect(weights.width == 128)
        let coverage = LayerPreviewSession.coverage(of: weights)
        #expect(coverage > 0.05 && coverage < 0.95)
        params.invert = true
        let inverted = LayerPreviewSession.coverage(of: try session.weights(params))
        #expect(abs((coverage + inverted) - 1) < 0.1, "inverting swaps where the top appears")

        let layered = folder.appendingPathComponent("layered.pbrmaterial", isDirectory: true)
        try MaterialComposer.layer(base: base, top: top, parameters: params, output: layered)
        #expect(FileManager.default.fileExists(atPath: layered.appendingPathComponent("manifest.json").path))

        let preview = try ComposePreviewSession(bundle: base)
        let drawn = try preview.variant(VariantParameters(seed: 7))
        #expect(drawn.albedo.width == 128)
        let variant = MaterialComposer.outputURL(beside: base, suffix: "variant 7")
        try MaterialComposer.variant(of: base, parameters: VariantParameters(seed: 7), output: variant)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: variant.appendingPathComponent("manifest.json"))) as? [String: Any]
        #expect(manifest?["variant"] != nil)

        let large = MaterialComposer.outputURL(beside: base, suffix: "2x2")
        try MaterialComposer.largeTile(of: base, parameters: LargeTileParameters(tiles: 2, seed: 3), output: large)
        let largePreview = try ComposePreviewSession(bundle: large)
        #expect(largePreview.size == 256)
        #expect(LargeTileParameters(tiles: 4).outputSize(forSource: 4096) == nil)
    }

    @Test func missingBundleReportsAnError() {
        #expect(throws: MaterialComposer.ComposeError.self) {
            _ = try ComposePreviewSession(bundle: URL(fileURLWithPath: "/nonexistent/x.pbrmaterial"))
        }
    }
}
