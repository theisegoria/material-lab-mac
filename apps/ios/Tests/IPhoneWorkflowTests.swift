import MaterialLabCore
import struct MaterialLabKit.LibraryPreset
import enum MaterialLabKit.MaterialComposer
import struct MaterialLabKit.VariantParameters
import struct MaterialLabKit.LargeTileParameters
import struct MaterialLabKit.LayerParameters
import simd
import UIKit
import XCTest
@testable import MaterialCapture

/// Native detail on 4096 exports, the Export card's Variant / Large Tile / Layer operations end to end, the capture
/// hand-over to the Mac (share file and Continue on Mac framing), and the flat-relief preset hook.
@MainActor
final class IPhoneWorkflowTests: XCTestCase {
    // MARK: Native detail

    func testNativeDetailIsSetOnlyForFullDerivationsAt4096() {
        XCTAssertEqual(MaterialProcessor.nativeDetail(resolution: 4096, preview: false), 0.6)
        XCTAssertEqual(MaterialProcessor.nativeDetail(resolution: 4096, preview: true), 0)
        for size in [512, 1024, 2048] {
            XCTAssertEqual(MaterialProcessor.nativeDetail(resolution: size, preview: false), 0, "\(size)")
        }
    }

    func testRecipeCarriesNativeDetailToTheCoreAndEncodesItOnlyWhenSet() throws {
        var recipe = MaterialRecipe(preset: .organic)
        XCTAssertEqual(recipe.cValue.native_detail, 0)
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe)) as? [String: Any]
        XCTAssertNil(plain?["nativeDetail"], "Captures below 4096 keep the 1.6.0 recipe shape")
        recipe.nativeDetail = 0.6
        XCTAssertEqual(recipe.cValue.native_detail, 0.6, accuracy: 1e-6)
        let data = try JSONEncoder().encode(recipe)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual((json?["nativeDetail"] as? Double) ?? 0, 0.6, accuracy: 1e-6)
        XCTAssertEqual(try JSONDecoder().decode(MaterialRecipe.self, from: data), recipe)
    }

    func testBundleAndCaptureRecordNativeDetailOnlyWhenTheDerivationUsedIt() throws {
        let image = bricks(size: 256)
        let source = try SourceImage(origin: .files, data: try XCTUnwrap(image.pngData()))
        let quad = PerspectiveQuad.centeredSquare(for: source.size)
        let recipe = MaterialRecipe(preset: .stone)
        var derived = try MaterialProcessor.derive(image: source.image, quad: quad, resolution: 256, recipe: recipe)
        XCTAssertEqual(derived.nativeDetail, 0)
        XCTAssertNil(try manifestRecipe(derived)["native_detail"])
        XCTAssertNil(try captureRecipe(source: source, quad: quad, recipe: recipe, derived: derived)["nativeDetail"])

        // As a 4096 derivation records it (the core ignores the field below 1024, so 256 maps stand in here).
        derived.nativeDetail = 0.6
        XCTAssertEqual(try manifestRecipe(derived)["native_detail"] as? Double, 0.6)
        XCTAssertEqual(try captureRecipe(source: source, quad: quad, recipe: recipe, derived: derived)["nativeDetail"] as? Double ?? 0,
                       0.6, accuracy: 1e-6)
    }

    // MARK: Export card operations

    func testVariantLargeTileAndLayerWriteNewBundlesFromTheStagedMaterial() async throws {
        let store = CaptureStore()
        let received = await store.receive(origin: .files, data: try XCTUnwrap(bricks(size: 512).pngData()))
        XCTAssertTrue(received, store.errorMessage ?? "Import failed")
        store.semanticLabel = "Compose bricks"
        store.resolution = 512
        store.applyLibraryPreset(try XCTUnwrap(LibraryPreset.named("red-brick")))
        await store.derive()
        XCTAssertTrue(store.hasExportableMaps, store.errorMessage ?? "Derivation failed")

        let staged = try await store.stageBundle()
        XCTAssertEqual(staged.pathExtension, "pbrmaterial")
        defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }

        let variant = try await store.compose(suffix: "variant 7", from: staged) { output in
            try MaterialComposer.variant(of: staged, parameters: VariantParameters(seed: 7), output: output)
        }
        try assertComposed(variant, operation: "variant")

        // The iPhone caps large tiles at 4096: a 2 x 2 of a 512 tile is 1024.
        let parameters = LargeTileParameters(tiles: 2, seed: 3)
        XCTAssertEqual(parameters.outputSize(forSource: 512), 1024)
        XCTAssertNil(LargeTileParameters(tiles: 2, seed: 1).outputSize(forSource: 4096).flatMap { $0 <= 4096 ? $0 : nil },
                     "A 4096 material cannot be tiled within the iPhone's 4096 cap")
        let tile = try await store.compose(suffix: "2x2", from: staged) { output in
            try MaterialComposer.largeTile(of: staged, parameters: parameters, output: output)
        }
        let tileManifest = try assertComposed(tile, operation: "large_tile")
        let albedo = try XCTUnwrap((tileManifest["maps"] as? [String: Any])?["albedo"] as? [String: Any])
        XCTAssertEqual(albedo["width"] as? Int, 1024)

        // Layer this material over a variant of itself (the sheet's top comes from Files or the library).
        let top = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: variant, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "pbrmaterial" })
        let layered = try await store.compose(suffix: "layered", from: staged) { output in
            try MaterialComposer.layer(base: staged, top: top, parameters: LayerParameters(mask: .noise), output: output)
        }
        try assertComposed(layered, operation: "layer")
        for folder in [variant, tile, layered] { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    }

    // MARK: Capture on iPhone, finish on Mac

    func testShareFileIsADecodableCaptureNamedForTheMac() async throws {
        let store = try await derivedStore(label: "Teak deck")
        let file = try await store.writeCaptureFile()
        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
        XCTAssertEqual(file.url.lastPathComponent, "teak-deck.pbrcapture")
        let onDisk = try Data(contentsOf: file.url)
        XCTAssertEqual(onDisk, file.bytes)
        let bundle = try JSONDecoder().decode(MaterialBundle.self, from: onDisk)
        XCTAssertEqual(bundle.bundleKind, "pbr-capture")
        XCTAssertEqual(bundle.semanticLabel, "Teak deck")
    }

    func testContinueOnMacFramesTheCaptureForTheContinuationStream() async throws {
        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let frame = ContinueOnMac.Frame.encode(payload)
        XCTAssertEqual(frame.count, payload.count + ContinueOnMac.Frame.headerSize)
        XCTAssertEqual(frame.prefix(6), Data("MLCAP1".utf8))
        XCTAssertEqual(ContinueOnMac.Frame.decode(frame), payload)
        XCTAssertNil(ContinueOnMac.Frame.decode(frame.dropLast()), "An incomplete frame is not a capture")
        var wrong = frame
        wrong[0] = 0
        XCTAssertNil(ContinueOnMac.Frame.decode(wrong))

        // The writer delivers the whole frame through a stream, in chunks.
        let stream = OutputStream(toMemory: ())
        XCTAssertTrue(StreamWriter.write(frame, to: stream, chunk: 4096))
        let written = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(ContinueOnMac.Frame.decode(written), payload)

        let info = ContinueOnMac.userInfo(captureID: UUID(), label: "Teak", byteCount: payload.count)
        XCTAssertEqual(info[ContinueOnMac.Key.byteCount] as? Int, payload.count)
        XCTAssertEqual(info[ContinueOnMac.Key.frameVersion] as? Int, 1)
    }

    func testContinueOnMacOffersTheCurrentCapture() async throws {
        let store = try await derivedStore(label: "Slate")
        try await store.continueOnMac()
        XCTAssertTrue(ContinueOnMac.shared.isOffering)
        XCTAssertEqual(ContinueOnMac.shared.offeredLabel, "Slate")
        ContinueOnMac.shared.stop()
        XCTAssertFalse(ContinueOnMac.shared.isOffering)
        let types = Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String]
        XCTAssertEqual(types, [ContinueOnMac.activityType])
    }

    // MARK: Flat relief and preset suggestion

    func testFlatPriorOffersAFixAndTheSuggestionHookAppliesAPreset() async throws {
        let store = CaptureStore()
        let received = await store.receive(origin: .files, data: try XCTUnwrap(bricks(size: 256).pngData()),
                                           fileName: "old_red_brick_wall.jpg")
        XCTAssertTrue(received)
        store.recipe = store.recipe.applyingPreset(.flat)
        XCTAssertTrue(store.reliefIsFlat)
        XCTAssertEqual(store.suggestionNames, ["old_red_brick_wall"])
        XCTAssertNil(store.presetSuggestion, "No matcher is plugged in until MaterialLabKit's PresetSuggestion lands")

        let saved = CaptureStore.presetSuggester
        defer { CaptureStore.presetSuggester = saved }
        let brick = try XCTUnwrap(LibraryPreset.named("red-brick"))
        CaptureStore.presetSuggester = { names in
            names.contains { $0.contains("brick") } ? .init(preset: brick, matchedWord: "brick") : nil
        }
        XCTAssertEqual(store.presetSuggestion?.preset.id, "red-brick")
        store.applyPresetSuggestion()
        XCTAssertEqual(store.recipe.materialPreset, "red-brick")
        XCTAssertFalse(store.reliefIsFlat)
        XCTAssertNil(store.presetSuggestion, "Nothing to suggest once a preset is chosen")
    }

    // MARK: Displacement orientation against the albedo

    /// PhysicallyBasedMaterial samples its textures at (u, 1 - v) of the mesh's uv0 (RealityKit documents this flip in
    /// `CustomMaterial`'s shader examples, "replicating the behavior of the PhysicallyBasedMaterial shader"), so image
    /// row `(1 - v) * height` is drawn at a vertex. The displaced preview must raise a vertex by the height of that same
    /// row: a bright band at the top of both albedo and height rises exactly where the albedo's band is drawn.
    func testDisplacedPreviewRaisesTheRowsWhereTheAlbedoDrawsThem() throws {
        let w = 64, h = 64
        // An off-centre band (image rows 12..<20, upper half) so a flipped convention would put it elsewhere
        // (v 0.69...0.81 when row 0 is v = 1; 0.19...0.31 if it were v = 0), away from poles and face edges.
        let band = 12..<20
        var values = [Float](repeating: 0.2, count: w * h)
        for y in band { for x in 0..<w { values[y * w + x] = 1 } }
        let field = PreviewHeightField(width: w, height: h, values: values)
        for shape in [PreviewShape.plane, .cube, .sphere] {
            let repeats = shape.textureScale(tiling: 1)
            let mesh = DisplacedPreviewMesh.make(shape: shape, field: field, tiling: 1, heightSpan: 0.04, scale: 2)
            let flat = DisplacedPreviewMesh.make(shape: shape, field: field, tiling: 1, heightSpan: 0.04, scale: 0)
            var raised = 0, raisedInBand = 0, inBand = 0, inBandRaised = 0
            for i in mesh.positions.indices {
                let move = mesh.positions[i] - flat.positions[i]
                // Outward lift: +y on the plane; along the position (the outward direction) on the cube and sphere.
                let lift = shape == .plane ? move.y : dot(move, simd_normalize(flat.positions[i]))
                // The row PhysicallyBasedMaterial draws here: the texture transform scales uv0, then v is flipped.
                let t = mesh.uvs[i].y * repeats.y
                let row = min(h - 1, max(0, Int((1 - (t - floor(t))) * Float(h))))
                let core = (band.lowerBound + 1)..<(band.upperBound - 1)
                // Bilinear sampling spreads the band by one row either side.
                let near = (band.lowerBound - 1)..<(band.upperBound + 1)
                if lift > 0.004 { raised += 1; if near.contains(row) { raisedInBand += 1 } }
                if core.contains(row) { inBand += 1; if lift > 0.004 { inBandRaised += 1 } }
            }
            XCTAssertGreaterThan(raised, 0, "\(shape)")
            XCTAssertGreaterThan(Double(raisedInBand), Double(raised) * 0.95, "\(shape): raised vertices draw the albedo's band")
            XCTAssertGreaterThan(Double(inBandRaised), Double(inBand) * 0.8, "\(shape): the albedo's band is raised")
        }
    }

    // MARK: Helpers

    @discardableResult
    private func assertComposed(_ folder: URL, operation: String, file: StaticString = #filePath,
                                line: UInt = #line) throws -> [String: Any] {
        let bundle = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "pbrmaterial" }, file: file, line: line)
        let data = try Data(contentsOf: bundle.appending(path: "manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], file: file, line: line)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(operation), "manifest records the \(operation) operation", file: file, line: line)
        let maps = try XCTUnwrap(manifest["maps"] as? [String: Any], file: file, line: line)
        for name in maps.keys {
            let entry = try XCTUnwrap(maps[name] as? [String: Any])
            let path = try XCTUnwrap((entry["file"] ?? entry["path"]) as? String, file: file, line: line)
            XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.appending(path: path).path), name, file: file, line: line)
        }
        return manifest
    }

    private func derivedStore(label: String) async throws -> CaptureStore {
        let store = CaptureStore()
        let received = await store.receive(origin: .files, data: try XCTUnwrap(bricks(size: 256).pngData()))
        XCTAssertTrue(received, store.errorMessage ?? "Import failed")
        store.semanticLabel = label
        store.resolution = 512
        await store.derive()
        XCTAssertTrue(store.hasExportableMaps, store.errorMessage ?? "Derivation failed")
        return store
    }

    private func manifestRecipe(_ derived: DerivedMaterial) throws -> [String: Any] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "nd-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let identity = MaterialBundleWriter.Identity(label: "nd", category: "test", origin: .files, captureMode: "photo")
        let bundle = try MaterialBundleWriter.write(derived, identity: identity, into: folder, name: "nd")
        let data = try Data(contentsOf: bundle.appending(path: "manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(manifest["recipe"] as? [String: Any])
    }

    private func captureRecipe(source: SourceImage, quad: PerspectiveQuad, recipe: MaterialRecipe,
                               derived: DerivedMaterial) throws -> [String: Any] {
        let data = try MaterialBundle.make(source: source, quad: quad, label: "nd", category: "test",
                                           recipe: recipe, material: derived)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(json["recipe"] as? [String: Any])
    }

    private func bricks(size: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
            UIColor(red: 0.78, green: 0.74, blue: 0.66, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
            let rowHeight = size / 8, brickWidth = size / 4, joint = max(2, size / 64)
            for row in 0..<8 {
                let offset = row.isMultiple(of: 2) ? 0 : brickWidth / 2
                for column in -1..<5 {
                    let shade = 0.5 + 0.08 * Double((row * 7 + column * 3) % 5) / 4
                    UIColor(red: shade + 0.1, green: shade * 0.45, blue: shade * 0.32, alpha: 1).setFill()
                    context.fill(CGRect(x: column * brickWidth + offset + joint / 2, y: row * rowHeight + joint / 2,
                                        width: brickWidth - joint, height: rowHeight - joint))
                }
            }
        }
    }
}
