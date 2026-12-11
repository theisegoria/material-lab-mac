import CoreGraphics
import ImageIO
import MaterialLabKit
import UniformTypeIdentifiers
import XCTest
@testable import MaterialLab

final class MaterialLabTests: XCTestCase {
    @MainActor
    func testContinueOnMacActivityIsDeclared() {
        let activities = Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String]
        XCTAssertTrue(activities?.contains(ContinueOnMacReceiver.activityType) == true)
    }

    @MainActor
    func testHandoffFolderNeverDeletesOldBundles() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let oldFolder = try MaterialLabStore.handoffFolder(root: root)
        let oldBundle = oldFolder.appending(path: "old.pbrmaterial", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: oldBundle, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30 * 86_400)],
                                              ofItemAtPath: oldFolder.path)
        let newFolder = try MaterialLabStore.handoffFolder(root: root)
        XCTAssertNotEqual(newFolder, oldFolder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldBundle.path))
    }

    @MainActor
    func testRederiveDuringExportDoesNotCancelExport() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try await readyStore(at: root)
        let recipeAtStart = store.recipe
        store.exportSelected(to: root, size: 4096, targets: [])
        XCTAssertTrue(store.isExporting)
        var edited = recipeAtStart
        edited.normalStrength = 2.5
        store.setRecipeSilently(edited)
        store.scheduleDerive()
        try await waitUntil(timeout: .seconds(180)) { !store.isExporting && !store.isDeriving }
        let bundle = try XCTUnwrap(store.lastExportURL, store.alert?.message ?? store.status)
        let data = try Data(contentsOf: bundle.appending(path: "manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let recipe = try XCTUnwrap(manifest["recipe"] as? [String: Any])
        XCTAssertEqual(recipe["normal_strength"] as? Double, Double(recipeAtStart.normalStrength))
        XCTAssertEqual(store.currentMaterial?.recipe.normalStrength, edited.normalStrength)
    }

    @MainActor
    func testCancelExportDoesNotPublishAPartialBundle() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try await readyStore(at: root)
        store.exportSelected(to: root, size: 4096, targets: [])
        store.cancel()
        try await waitUntil { !store.isExporting }
        XCTAssertNil(store.lastExportURL)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["input.png"])
    }

    @MainActor
    private func readyStore(at root: URL) async throws -> MaterialLabStore {
        let size = 128
        let context = try XCTUnwrap(CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let imageURL = root.appending(path: "input.png")
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(imageURL as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let source = MaterialSource(id: "snapshot:\(UUID())", url: imageURL, semanticLabel: "Export test",
                                    category: "Test", origin: .imported, reviewStatus: "ready", originalEnvelopeURL: nil)
        let store = MaterialLabStore()
        store.sources = [source]
        store.selectSource(source.id)
        try await waitUntil { !store.isDeriving }
        store.derived = try await MaterialEngine.derive(source: source, recipe: store.recipe, size: size)
        return store
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MaterialLabTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @MainActor
    private func waitUntil(timeout: Duration = .seconds(30), _ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: timeout)
        while !condition() {
            guard clock.now < end else {
                throw NSError(domain: "MaterialLabTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for the store operation"])
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}
