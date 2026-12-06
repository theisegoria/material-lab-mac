// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import MaterialLabKit

/// Renders the kit's key views offscreen to PNG (light and dark) under build/screens/kit, for review without opening
/// a window. Runs only with MATERIALLAB_SCREENS=1, so ordinary test runs write nothing.
@MainActor
struct ScreenRenderTests {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["MATERIALLAB_SCREENS"] == "1"
    nonisolated static let output: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("build/screens/kit", isDirectory: true)

    /// Draws `view` in an NSHostingView (never placed in a window) at `size` and writes a PNG.
    static func render<V: View>(_ view: V, _ name: String, size: CGSize) throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for dark in [false, true] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            let root = view
                .frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
                .materialLabTint()
            let host = NSHostingView(rootView: root)
            host.appearance = appearance
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            appearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: rep) }
            let data = rep.representation(using: .png, properties: [:])
            try data?.write(to: output.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    @Test(.enabled(if: enabled)) func renderKitScreens() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = MaterialDocument(imageURL: try makeTestImage(size: 512, in: folder))
        document.outputSize = 512
        await document.derive()
        let material = try #require(document.material)

        var recipe = MaterialEngine.defaultRecipe(for: .stone)
        recipe.heightStrength = 0.3
        try Self.render(InspectorPreview(recipe: recipe, advanced: false), "inspector-basic", size: CGSize(width: 340, height: 900))
        try Self.render(InspectorPreview(recipe: recipe, advanced: true), "inspector-advanced", size: CGSize(width: 340, height: 1400))
        try Self.render(NativeDetailPreview(detail: nil), "native-detail-automatic", size: CGSize(width: 340, height: 200))
        try Self.render(NativeDetailPreview(detail: 0.8), "native-detail-manual", size: CGSize(width: 340, height: 260))
        try Self.render(StripPreview(material: material), "map-strip", size: CGSize(width: 900, height: 140))
        try Self.render(StripPreview(material: nil), "map-strip-empty", size: CGSize(width: 900, height: 140))
        try Self.render(HStack(spacing: 24) {
            DeriveButton(phase: .idle, derive: {}, cancel: {})
            DeriveButton(phase: .deriving(progress: 0.42, remaining: 75), derive: {}, cancel: {})
        }.padding(), "derive-button", size: CGSize(width: 520, height: 90))

        let bundle = try document.writeBundle(into: folder)
        try Self.render(VariantSheet(bundle: bundle, title: "Stone", create: { _ in }), "sheet-variant", size: CGSize(width: 520, height: 640))
        try Self.render(LargeTileSheet(bundle: bundle, create: { _ in }), "sheet-large-tile", size: CGSize(width: 520, height: 660))
        try Self.render(LayerSheet(base: bundle, baseTitle: "Stone", candidates: [], create: { _, _, _ in }),
                        "sheet-layer", size: CGSize(width: 540, height: 720))
    }
}

private struct InspectorPreview: View {
    @State var recipe: MaterialRecipe
    @State var advanced: Bool
    var body: some View {
        RecipeInspector(recipe: $recipe, baseline: MaterialEngine.defaultRecipe(for: .stone), advanced: $advanced)
    }
}

private struct NativeDetailPreview: View {
    @State var recipe: MaterialRecipe
    init(detail: Float?) {
        var recipe = MaterialEngine.defaultRecipe(for: .stone)
        recipe.nativeDetail = detail
        _recipe = State(initialValue: recipe)
    }
    var body: some View {
        Form { NativeDetailRow(recipe: $recipe, baseline: MaterialEngine.defaultRecipe(for: .stone)) }.formStyle(.grouped)
    }
}

private struct StripPreview: View {
    let material: DerivedMaterial?
    @State private var selection: MaterialMapKind = .normal
    var body: some View {
        MapStrip(material: material, selection: $selection, showsShortcuts: true).padding()
    }
}
#endif
