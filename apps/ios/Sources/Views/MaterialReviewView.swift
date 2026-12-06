import MaterialLabKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct PNGDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.png] }
    static var writableContentTypes: [UTType] { [.png] }
    var bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CaptureError.invalidImage }
        self.bytes = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

enum PreviewMode: String, CaseIterable, Identifiable {
    case map, tiled, relit, lit, compare
    var id: String { rawValue }
    var title: String { L(englishTitle) }
    var englishTitle: String {
        switch self {
        case .map: "Map"
        case .tiled: "Tiled"
        case .relit: "Relit"
        case .lit: "3D"
        case .compare: "Compare"
        }
    }
    var symbol: String {
        switch self {
        case .map: "square"
        case .tiled: "square.grid.3x3"
        case .relit: "sun.max"
        case .lit: "circle.lefthalf.filled"
        case .compare: "square.split.2x1"
        }
    }
}

struct MaterialReviewView: View {
    @Bindable var store: CaptureStore
    let link: MacLinkStore
    let selectTab: (AppTab) -> Void
    @State private var selectedMap: MaterialMapKind = .albedo
    @State private var previewMode: PreviewMode = .map
    @State private var showRecipe = false
    @State private var showCrop = false
    @State private var showLibrary = false
    @State private var bundleDocument: MaterialBundleDocument?
    @State private var mapDocument: PNGDocument?
    @State private var exportBundle = false
    @State private var exportMap = false
    @State private var isPackaging = false
    @State private var showExportTargets = false
    @State private var exportFolder: ExportFolderDocument?
    @State private var exportingFolder = false
    @State private var composeRequest: ComposeRequest?
    @State private var isStaging = false
    @State private var captureShare: ExportTargetsSheet.ShareRequest?
    @State private var showPresetPicker = false
    /// The label of the capture offered over Handoff, while it is offered.
    @State private var handoffLabel: String?
    @FocusState private var focusedField: Field?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Export card rows: side by side, stacked at accessibility text sizes so no label truncates.
    private var exportRowLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
    }

    private enum Field { case label, category }

    var body: some View {
        Group {
            if let source = store.source {
                content(source)
            } else if store.isImporting {
                ProgressView("Preparing photo…")
            } else {
                ContentUnavailableView {
                    Label("No Material Yet", systemImage: "camera.macro")
                } description: {
                    if store.libraryEntries.isEmpty {
                        Text("Capture a flat, evenly lit surface or import a photo to derive PBR maps on this iPhone.")
                    } else {
                        Text("Capture or import a new surface, or reopen one of your \(store.libraryEntries.count) saved materials.")
                    }
                    Text("For the best maps, shoot straight on in soft, even light, without glare.")
                } actions: {
                    Button("Open Camera", systemImage: "camera") { selectTab(.capture) }
                        .buttonStyle(.glassProminent)
                    if !store.libraryEntries.isEmpty {
                        Button("Open Library", systemImage: "square.grid.2x2") { showLibrary = true }
                            .buttonStyle(.glass)
                    }
                }
            }
        }
        .navigationTitle(store.trimmedLabel.isEmpty ? "Material" : store.trimmedLabel)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Library", systemImage: "square.grid.2x2") { showLibrary = true }
                    .accessibilityIdentifier("open-library")
            }
            if store.source != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Recipe", systemImage: "slider.horizontal.3") { showRecipe = true }
                        .accessibilityIdentifier("open-recipe")
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
            }
        }
        .sheet(isPresented: $showLibrary) {
            LibraryView(store: store)
        }
        .sheet(isPresented: $showRecipe) {
            RecipeEditorView(store: store)
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationContentInteraction(.scrolls)
        }
        // Tiling edits are judged on repeats, so show the Tiled preview while they change.
        .onChange(of: store.recipe.seamlessBlend) { showTiledPreview() }
        .onChange(of: store.recipe.seamlessMode) { showTiledPreview() }
        .onChange(of: store.recipe.albedoRepair) { showTiledPreview() }
        .fullScreenCover(isPresented: $showCrop) {
            if let source = store.source {
                CropEditorView(store: store, image: source.displayImage)
            }
        }
        .fileExporter(isPresented: $exportBundle, document: bundleDocument,
                      contentType: .pbrCapture,
                      defaultFilename: safeFilename(store.semanticLabel) + ".pbrcapture") { result in
            if case .failure(let error) = result { store.errorMessage = error.localizedDescription }
        }
        .sheet(isPresented: $showExportTargets) {
            ExportTargetsSheet(store: store) { folder in
                exportFolder = ExportFolderDocument(url: folder)
                exportingFolder = true
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showPresetPicker) {
            NavigationStack {
                MaterialPresetPicker(store: store)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", systemImage: "xmark") { showPresetPicker = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $captureShare) { request in
            ActivityView(items: request.items) {
                try? FileManager.default.removeItem(at: request.staging)
                captureShare = nil
            }
            .presentationDetents([.medium, .large])
            .ignoresSafeArea()
        }
        .onDisappear {
            ContinueOnMac.shared.stop()
            handoffLabel = nil
        }
        .onChange(of: store.hasExportableMaps) {
            // A new derivation supersedes the offered capture.
            ContinueOnMac.shared.stop()
            handoffLabel = nil
        }
        .sheet(item: $composeRequest) { request in
            composeSheet(request)
                .presentationDetents([.large])
        }
        .fileExporter(isPresented: $exportingFolder, document: exportFolder, contentType: .folder,
                      defaultFilename: exportFolder?.url?.lastPathComponent ?? "material") { result in
            if case .failure(let error) = result { store.errorMessage = error.localizedDescription }
            if let url = exportFolder?.url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        }
        .fileExporter(isPresented: $exportMap, document: mapDocument,
                      contentType: .png,
                      defaultFilename: safeFilename(store.semanticLabel) + "_" + selectedMap.exportedName + ".png") { result in
            if case .failure(let error) = result { store.errorMessage = error.localizedDescription }
        }
    }

    private func showTiledPreview() {
        guard previewMode != .tiled else { return }
        withAnimation(.snappy) { previewMode = .tiled }
    }

    // MARK: Layout

    private func content(_ source: SourceImage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                MaterialPreviewPane(store: store, selectedMap: selectedMap, mode: $previewMode)
                if let material = store.displayed {
                    MapChips(material: material, selection: $selectedMap)
                        .padding(.horizontal, -16)
                }
                if store.reliefIsFlat && !store.dismissedPresetHint {
                    flatReliefHint
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                FirstRunTip(key: "review.hintDismissed", symbol: "sparkles",
                            title: "Check your material",
                            message: "Pick a map below the preview, try 3D to see the relief, then name the material and export or share it.")
                identityCard
                cropCard(source)
                recipeCard
                deriveCard
                if store.hasExportableMaps, let material = store.derived {
                    checksCard(material)
                    exportCard(material)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        // The floating tab bar sits over the scroll view's bottom; keep the last card's text clear of it.
        .contentMargins(.bottom, 72, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground))
        .animation(.snappy, value: store.hasExportableMaps)
    }

    /// Shown while the Flat prior (no relief) is in use: a one-tap fix with the suggested preset, or the picker.
    private var flatReliefHint: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("No relief", systemImage: "square.3.layers.3d.down.backward")
                    .font(.headline)
                Spacer()
                Button("Dismiss", systemImage: "xmark") {
                    withAnimation(.snappy) { store.dismissedPresetHint = true }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("flat-relief-dismiss")
            }
            Text("The Flat prior keeps printed graphics flat, so height and normal stay empty. Choose what the surface is to derive its relief.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { flatReliefActions }
                VStack(alignment: .leading, spacing: 10) { flatReliefActions }
            }
        }
        .padding(GlassCardStyle.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: GlassCardStyle.cornerRadius))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("flat-relief-hint")
    }

    @ViewBuilder
    private var flatReliefActions: some View {
        if let suggestion = store.presetSuggestion {
            Button {
                withAnimation(.snappy) { store.applyPresetSuggestion() }
            } label: {
                Label("Use \(suggestion.preset.title)", systemImage: suggestion.preset.symbol)
            }
            .buttonStyle(.glassProminent)
            .accessibilityHint("Suggested from “\(suggestion.matchedWord)” in the name")
            .accessibilityIdentifier("flat-relief-apply-suggestion")
        }
        Button("Choose Material…", systemImage: "square.grid.2x2") { showPresetPicker = true }
            .buttonStyle(.glass)
            .accessibilityIdentifier("flat-relief-choose")
    }

    private var identityCard: some View {
        Card(title: String(localized: "Identity"), symbol: "tag") {
            VStack(spacing: 0) {
                TextField("Material name, e.g. weathered basalt", text: $store.semanticLabel)
                    .textInputAutocapitalization(.sentences)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .label)
                    .onSubmit { focusedField = .category }
                    .padding(.vertical, 10)
                    .accessibilityIdentifier("semantic-label")
                Divider()
                TextField("Category, e.g. stone", text: $store.category)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($focusedField, equals: .category)
                    .padding(.vertical, 10)
                    .accessibilityIdentifier("material-category")
            }
        }
    }

    private func cropCard(_ source: SourceImage) -> some View {
        Card(title: String(localized: "Perspective Crop"), symbol: "perspective") {
            // Thumbnail above the text at accessibility sizes, so the text keeps the card's width.
            (dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                                                 : AnyLayout(HStackLayout(alignment: .top, spacing: 14))) {
                PerspectiveCropView(image: source.displayImage, quad: .constant(store.crop),
                                    showsGrid: false, interactive: false)
                    .frame(width: 104, height: 104)
                    .background(Color.black, in: .rect(cornerRadius: 14))
                    .clipShape(.rect(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Label(store.cropWasAutoDetected ? "Surface auto-detected" : "Centered square",
                          systemImage: store.cropWasAutoDetected ? "viewfinder" : "square.dashed")
                        .font(.subheadline.weight(.semibold))
                    Text(captureModeText(source))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let summary = source.confidence?.score(in: store.crop), summary.sampleCount > 0 {
                        Text(String(format: "Constant Color confidence %.0f%% · low %.0f%%",
                                    summary.mean * 100, summary.lowFraction * 100))
                            .font(.caption)
                            .foregroundStyle(summary.adequate ? .green : .orange)
                    }
                    if source.shouldUseFallback(for: store.crop) {
                        Label("Using the retained fallback photo", systemImage: "arrow.uturn.backward")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if !store.crop.isValid {
                        Label("Corner order or crop area is invalid", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Button("Adjust Corners", systemImage: "crop") { showCrop = true }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .padding(.top, 2)
                        .accessibilityIdentifier("adjust-crop")
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var recipeCard: some View {
        Card(title: String(localized: "Recipe"), symbol: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Material prior", selection: Binding(get: { store.recipe.preset },
                                                            set: { store.setPreset($0) })) {
                    ForEach(MaterialPreset.allCases) { preset in
                        Label(preset.title, systemImage: preset.symbol).tag(preset)
                    }
                }
                .pickerStyle(.menu)
                // Let the prior's name wrap at accessibility sizes instead of being clipped.
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("material-prior")
                RecipeSummary(recipe: store.recipe, stacked: dynamicTypeSize.isAccessibilitySize)
                Button {
                    showRecipe = true
                } label: {
                    Label("Edit Relief, Surface & Tiling", systemImage: "slider.horizontal.below.square.and.square.filled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
            }
        }
    }

    private var deriveCard: some View {
        Card(title: String(localized: "Derive"), symbol: "cpu") {
            VStack(alignment: .leading, spacing: 14) {
                Picker("Output resolution", selection: $store.resolution) {
                    ForEach(CaptureStore.resolutions, id: \.self) { size in
                        Text(size >= 1024 ? "\(size / 1024)K" : "\(size)").tag(size)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Output resolution")
                if store.resolution == 4096 && !Self.supports4K {
                    Label("4K needs more memory than this device has; use 2K.", systemImage: "memorychip")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if store.isDeriving {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Deriving \(String(store.resolution))² on iPhone…")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(store.deriveProgress, format: .percent.precision(.fractionLength(0)))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: store.deriveProgress)
                            .accessibilityLabel("Derivation progress")
                        Button("Cancel", systemImage: "xmark", role: .cancel) { store.cancelDerivation() }
                            .buttonStyle(.glass)
                            .accessibilityIdentifier("cancel-derivation")
                    }
                } else if store.hasExportableMaps {
                    Label("Maps derived at \(String(store.resolution))² and ready to export", systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.green)
                } else {
                    Button {
                        focusedField = nil
                        Task { await store.derive() }
                    } label: {
                        Label("Derive \(String(store.resolution))² Maps", systemImage: "wand.and.sparkles")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!store.crop.isValid || (store.resolution == 4096 && !Self.supports4K))
                    .accessibilityIdentifier("derive-material")
                    Text("The preview above updates live at 512². Deriving at full resolution enables export.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func checksCard(_ material: DerivedMaterial) -> some View {
        Card(title: String(localized: "Checks"), symbol: "checkmark.seal") {
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Albedo seam").foregroundStyle(.secondary)
                        Text(material.seam.albedoValueDelta, format: .number.precision(.fractionLength(4)))
                    }
                    GridRow {
                        Text("Height seam").foregroundStyle(.secondary)
                        Text(material.seam.heightValueDelta, format: .number.precision(.fractionLength(4)))
                    }
                    GridRow {
                        Text("Gradient seam").foregroundStyle(.secondary)
                        Text(material.seam.heightGradientDelta, format: .number.precision(.fractionLength(4)))
                    }
                }
                .font(.footnote.monospacedDigit())
                ForEach(material.quality.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text("Seam checks are diagnostics, not automatic tileability approval.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func exportCard(_ material: DerivedMaterial) -> some View {
        Card(title: String(localized: "Export"), symbol: "square.and.arrow.up") {
            VStack(spacing: 10) {
                Button {
                    focusedField = nil
                    if store.trimmedLabel.isEmpty {
                        store.errorMessage = CaptureError.missingLabel.localizedDescription
                    } else {
                        showExportTargets = true
                    }
                } label: {
                    Label("Export or Share…", systemImage: "square.and.arrow.up.on.square")
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("export-material")
                .accessibilityHint("Saves or shares the PBR maps with glTF, USDZ, Unreal, Unity and other formats")

                exportRowLayout {
                    Button {
                        Task { await continueOnMac() }
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Label(handoffLabel == nil ? "Continue on Mac" : "Offered to Mac", systemImage: "macbook.and.iphone")
                                .lineLimit(1)
                            Label(handoffLabel == nil ? "On Mac" : "Offered", systemImage: "macbook.and.iphone")
                        }
                        .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.glass)
                    .disabled(isPackaging)
                    .accessibilityIdentifier("continue-on-mac")
                    .accessibilityHint("Offers this capture to Material Lab on your Mac through Handoff, to finish it there")

                    Menu {
                        Button("Share or AirDrop…", systemImage: "square.and.arrow.up") {
                            Task { await shareCapture() }
                        }
                        Button("Save to Files…", systemImage: "folder") {
                            Task { await exportCapture() }
                        }
                    } label: {
                        Label(isPackaging ? "Packaging…" : "Capture File", systemImage: "doc.badge.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.glass)
                    .disabled(isPackaging)
                    .accessibilityLabel("Capture file for Mac")
                    .accessibilityHint("Shares, AirDrops or saves the .pbrcapture that Material Lab on the Mac finishes")
                    .accessibilityIdentifier("export-material-bundle")
                }
                if let handoffLabel {
                    Label("“\(handoffLabel)” is offered to your Mac: click Material Lab’s Handoff icon in the Dock.",
                          systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                exportRowLayout {
                    Button {
                        guard let map = material.maps[selectedMap] else { return }
                        mapDocument = PNGDocument(bytes: map.png)
                        exportMap = true
                    } label: {
                        Label("\(selectedMap.shortTitle) PNG", systemImage: "photo")
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("export-map-png")

                    Button {
                        if link.pairing == nil { selectTab(.mac) } else { link.send(from: store) }
                    } label: {
                        Label(link.isSending ? link.phase.title : "Send to Mac", systemImage: "laptopcomputer.and.arrow.down")
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.glass)
                    .disabled(link.isSending)
                    .accessibilityIdentifier("send-to-mac")
                }
                Text(link.pairing == nil
                     ? "Send to Mac needs a pairing QR from Material Lab. Files and AirDrop work too."
                     : "Paired and ready. The Mac asks for approval before importing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider().padding(.vertical, 2)
                exportRowLayout {
                    composeButton("Variant", systemImage: "dice", kind: .variant)
                    composeButton("Large Tile", systemImage: "square.grid.2x2", kind: .largeTile)
                    composeButton("Layer", systemImage: "square.3.layers.3d", kind: .layer)
                }
                .disabled(isStaging)
                Text("Make a seeded variant, a larger non-repeating tile, or layer another material over this one. The result is saved or shared as a new material.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Material operations

    enum ComposeKind { case variant, largeTile, layer }

    struct ComposeRequest: Identifiable {
        let kind: ComposeKind
        let bundle: URL
        var id: String { bundle.path }
    }

    private func composeButton(_ title: LocalizedStringKey, systemImage: String, kind: ComposeKind) -> some View {
        Button {
            Task { await stage(kind) }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: systemImage).font(.title3)
                Text(title).font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(title)
    }

    private func stage(_ kind: ComposeKind) async {
        focusedField = nil
        isStaging = true
        defer { isStaging = false }
        do {
            composeRequest = ComposeRequest(kind: kind, bundle: try await store.stageBundle())
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    @ViewBuilder
    private func composeSheet(_ request: ComposeRequest) -> some View {
        let bundle = request.bundle
        switch request.kind {
        case .variant:
            VariantSheet(bundle: bundle, title: store.trimmedLabel) { parameters in
                let folder = try await store.compose(suffix: "variant \(parameters.seed)", from: bundle) { output in
                    try MaterialComposer.variant(of: bundle, parameters: parameters, output: output)
                }
                offerExport(folder)
            }
        case .largeTile:
            // Above 4096 px a large tile needs more memory than an iPhone gives an app.
            LargeTileSheet(bundle: bundle, maximumOutput: 4096) { parameters in
                let folder = try await store.compose(suffix: "\(parameters.tiles)x\(parameters.tiles)", from: bundle) { output in
                    try MaterialComposer.largeTile(of: bundle, parameters: parameters, output: output)
                }
                offerExport(folder)
            }
        case .layer:
            LayerSheet(base: bundle, baseTitle: store.trimmedLabel.isEmpty ? String(localized: "This material") : store.trimmedLabel,
                       candidates: []) { top, parameters, mask in
                let folder = try await store.compose(suffix: "layered", from: bundle) { output in
                    try MaterialComposer.layer(base: bundle, top: top, parameters: parameters, maskImage: mask, output: output)
                }
                offerExport(folder)
            }
        }
    }

    /// After the operation's sheet closes, offers the new material folder to Files or another app.
    private func offerExport(_ folder: URL) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            exportFolder = ExportFolderDocument(url: folder)
            exportingFolder = true
        }
    }

    // MARK: Actions

    private func shareCapture() async {
        focusedField = nil
        isPackaging = true
        defer { isPackaging = false }
        do {
            let file = try await store.writeCaptureFile()
            captureShare = .init(items: [file.url], staging: file.url.deletingLastPathComponent())
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func continueOnMac() async {
        focusedField = nil
        isPackaging = true
        defer { isPackaging = false }
        do {
            try await store.continueOnMac()
            handoffLabel = store.trimmedLabel
            ContinueOnMac.shared.onContinued = { handoffLabel = nil }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func exportCapture() async {
        focusedField = nil
        isPackaging = true
        defer { isPackaging = false }
        do {
            bundleDocument = MaterialBundleDocument(bytes: try await store.makeBundle())
            exportBundle = true
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func captureModeText(_ source: SourceImage) -> String {
        switch source.captureMode(for: store.crop) {
        case "constant-color-high-confidence": "Constant Color albedo, high confidence"
        case "estimated-albedo-constant-color-fallback": "Estimated albedo from fallback photo"
        case "estimated-albedo-ordinary-photo": "Estimated albedo from an ordinary photo"
        case "estimated-albedo-photos": "Estimated albedo, imported from Photos"
        case "estimated-albedo-files": "Estimated albedo, imported from Files"
        case let other: other
        }
    }

    private func safeFilename(_ label: String) -> String {
        let cleaned = label.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return cleaned.isEmpty ? "material" : String(cleaned.prefix(64))
    }

    /// 4096² derivation holds several full-size float planes; require a 6 GB+ device.
    static let supports4K = ProcessInfo.processInfo.physicalMemory >= 6 * 1024 * 1024 * 1024
}

// MARK: - Components

/// A full-resolution map PNG dragged out of the preview (to Files, Photos, Mail or another app).
struct MapPNGTransfer: Transferable {
    let png: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.png }
            .suggestedFileName { $0.filename }
    }
}

/// Makes the map preview draggable once full-resolution maps exist (live previews have no PNG to give).
private struct MapDragSource: ViewModifier {
    let map: DerivedMap
    let label: String

    func body(content: Content) -> some View {
        if map.png.isEmpty {
            content
        } else {
            content
                .draggable(MapPNGTransfer(png: map.png, filename: CaptureStore.exportSlug(label) + "_" + map.kind.exportedName + ".png")) {
                    Image(decorative: map.previewImage, scale: 1)
                        .resizable()
                        .frame(width: 120, height: 120)
                        .clipShape(.rect(cornerRadius: 14))
                }
                .accessibilityHint("Drag to another app to copy the \(map.kind.title) PNG")
        }
    }
}

struct Card<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(GlassCardStyle.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: GlassCardStyle.cornerRadius))
    }
}

private struct RecipeSummary: View {
    let recipe: MaterialRecipe
    /// Two columns at accessibility sizes instead of one row of pills.
    var stacked = false

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: stacked ? 2 : 5)
        LazyVGrid(columns: columns, spacing: 8) {
            pill("Relief", String(format: "%.2f", recipe.heightStrength))
            pill("Rough", String(format: "%.2f", recipe.roughnessBase))
            if recipe.guideNormalWeight > 0 { pill("Learned", String(format: "%.0f%%", recipe.guideNormalWeight * 100)) }
            pill("Normal", recipe.normalYDown ? "DirectX" : "OpenGL")
            if recipe.albedoRepair != .off {
                pill("Repair", recipe.albedoRepair.title)
            } else if recipe.seamlessBlend > 0 {
                pill(recipe.seamlessMode == .cut ? "Tile · cut" : "Tile · blend",
                     String(format: "%.0f%%", recipe.seamlessBlend * 100))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func pill(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.subheadline.weight(.semibold).monospacedDigit())
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 12))
    }
}

struct MapChips: View {
    let material: DerivedMaterial
    @Binding var selection: MaterialMapKind
    @Namespace private var namespace

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(MaterialMapKind.allCases.filter { material.maps[$0] != nil }) { kind in
                        let selected = kind == selection
                        Button {
                            withAnimation(.snappy(duration: 0.3)) { selection = kind }
                        } label: {
                            HStack(spacing: 6) {
                                if let map = material.maps[kind] {
                                    Image(decorative: map.previewImage, scale: 1)
                                        .resizable()
                                        .interpolation(.medium)
                                        .frame(width: 22, height: 22)
                                        .clipShape(.rect(cornerRadius: 6))
                                }
                                Text(kind.shortTitle)
                                    .font(.subheadline.weight(selected ? .semibold : .regular))
                            }
                            .padding(.leading, 6)
                            .padding(.trailing, 12)
                            .padding(.vertical, 6)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background {
                                if selected {
                                    Capsule().fill(Color.accentColor)
                                        .matchedGeometryEffect(id: "chip", in: namespace)
                                } else {
                                    Capsule().fill(Color(.tertiarySystemFill))
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .id(kind)
                        .accessibilityLabel(kind.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            // Chips scroll under the screen edges; fade them out there so a clipped glyph never shows
            // beside a floating sheet.
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 16)
                    Color.black
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.6)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 28)
                }
            }
            .onChange(of: selection) { _, kind in
                withAnimation { proxy.scrollTo(kind, anchor: .center) }
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// The hero preview: selected map, 3×3 tiling, a lit sphere, or before/after compare.
struct MaterialPreviewPane: View {
    let store: CaptureStore
    @State private var arPreviewURL: URL?
    @State private var litSettings = LitPreviewSettings()

    /// Writes a USDZ of the derived maps and opens it in Quick Look, which offers AR placement on device.
    private func openInAR() async {
        do {
            arPreviewURL = try await store.makeARPreview()
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }
    let selectedMap: MaterialMapKind
    @Binding var mode: PreviewMode

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 28)
                    .fill(Color(.secondarySystemGroupedBackground))
                if let material = store.displayed, let map = material.maps[selectedMap] ?? material.maps[.albedo] {
                    preview(material: material, map: map)
                        .clipShape(.rect(cornerRadius: 28))
                        .transition(.opacity)
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Preparing live preview…").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .overlay(alignment: .topLeading) { statusBadge.padding(12) }
            .shadow(color: .black.opacity(0.12), radius: 16, y: 8)

            Picker("Preview", selection: $mode.animation(.snappy)) {
                ForEach(PreviewMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("preview-mode")

            if mode == .lit, let material = store.displayed {
                LitPreviewControls(settings: $litSettings, hasHeight: material.maps[.height] != nil,
                                   measuredSpan: material.relief != nil)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.top, 8)
        .quickLookPreview($arPreviewURL)
    }

    @ViewBuilder
    private func preview(material: DerivedMaterial, map: DerivedMap) -> some View {
        switch mode {
        case .map:
            Image(decorative: map.previewImage, scale: 1)
                .resizable()
                .interpolation(.medium)
                .aspectRatio(1, contentMode: .fit)
                .accessibilityLabel("\(map.kind.title) map preview")
                .modifier(MapDragSource(map: map, label: store.trimmedLabel))
        case .tiled:
            GeometryReader { geometry in
                let tile = geometry.size.width / 3
                Image(decorative: map.previewImage, scale: CGFloat(map.width) / max(1, tile))
                    .resizable(resizingMode: .tile)
                    .accessibilityLabel("\(map.kind.title) tiled three by three")
            }
        case .relit:
            RelitView(material: material)
        case .lit:
            MaterialSphereView(material: material, settings: $litSettings,
                               viewInAR: store.hasExportableMaps ? { Task { await openInAR() } } : nil)
        case .compare:
            CompareView(before: material.correctedSource, after: map.previewImage, afterTitle: map.kind.shortTitle)
        }
    }

    private var statusBadge: some View {
        let text: String
        let symbol: String
        if store.isDeriving {
            text = String(localized: "Deriving \(String(store.resolution))²")
            symbol = "hourglass"
        } else if store.isUpdatingPreview {
            text = String(localized: "Updating")
            symbol = "arrow.triangle.2.circlepath"
        } else if store.hasExportableMaps {
            text = String(localized: "\(String(store.resolution))² · Final")
            symbol = "checkmark.seal.fill"
        } else {
            text = String(localized: "Live · \(MaterialProcessor.previewResolution)²")
            symbol = "bolt.fill"
        }
        return Label(text, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
            .symbolEffect(.rotate, isActive: store.isUpdatingPreview)
            .contentTransition(.opacity)
            .animation(.snappy, value: text)
    }
}

/// Draggable before/after divider between the corrected photo and a derived map.
struct CompareView: View {
    let before: CGImage
    let after: CGImage
    let afterTitle: String
    @State private var split: CGFloat = 0.5

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Image(decorative: after, scale: 1).resizable().interpolation(.medium)
                Image(decorative: before, scale: 1).resizable().interpolation(.medium)
                    .mask(alignment: .leading) { Rectangle().frame(width: width * split) }
                Rectangle()
                    .fill(.white)
                    .frame(width: 2)
                    .shadow(radius: 2)
                    .offset(x: width * split - 1)
                Image(systemName: "arrow.left.and.right")
                    .font(.footnote.weight(.bold))
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .offset(x: width * split - 18)
            }
            .overlay(alignment: .bottom) {
                HStack {
                    Text("Photo").badgeStyle()
                    Spacer()
                    Text(afterTitle).badgeStyle()
                }
                .padding(12)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                split = min(1, max(0, value.location.x / width))
            })
            .accessibilityElement()
            .accessibilityLabel("Before and after comparison")
            .accessibilityValue(String(format: "%.0f%% photo", split * 100))
            .accessibilityAdjustableAction { direction in
                split = min(1, max(0, split + (direction == .increment ? 0.1 : -0.1)))
            }
        }
    }
}

private extension Text {
    func badgeStyle() -> some View {
        self.font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .glassEffect(.regular, in: .capsule)
    }
}
