import MaterialLabKit
import MaterialLabSounds
import AppKit
import Foundation
import Observation
import TipKit
import UniformTypeIdentifiers

struct MaterialAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String

    init(title: String = "Material Lab", message: String) {
        self.title = title
        self.message = message
    }
}

enum SidebarDestination: Hashable {
    /// The library home: a searchable grid of every material, narrowed by a smart filter or collection.
    case library(LibraryFilter)
    case source(String)
    case inbox
    case link
}

enum CanvasMode: String, CaseIterable, Identifiable {
    case map, relit, compare, tile, shaded3D
    var id: String { rawValue }

    var title: String { L(englishTitle) }
    var englishTitle: String {
        switch self {
        case .map: "Map"
        case .relit: "Relit"
        case .compare: "Compare"
        case .tile: "Tile"
        case .shaded3D: "3D"
        }
    }

    var symbol: String {
        switch self {
        case .map: "photo"
        case .relit: "sun.max"
        case .compare: "square.split.2x1"
        case .tile: "square.grid.3x3"
        case .shaded3D: "cube"
        }
    }
}

@MainActor
@Observable
final class MaterialLabStore {
    var sources: [MaterialSource] = []
    var destination: SidebarDestination = .library(.all)
    private(set) var selectedSourceID: String?
    var searchText = ""
    var recipe = MaterialEngine.defaultRecipe(for: .flat) {
        didSet { recipeDidChange(from: oldValue) }
    }
    var selectedMap: MaterialMapKind = .albedo
    var canvasMode: CanvasMode = .map
    var derived: DerivedMaterial?
    var derivationSerial = 0
    var progress: Float = 0
    var batchProgress: Float = 0
    var status = "Import a source image or material catalog to begin."
    var derivationError: String?
    var isDeriving = false
    var isBatching = false
    var isExporting = false
    var exportProgress: Float = 0
    private var isClearingHandoffs = false
    var canClearHandoffs: Bool { !isExporting && !isClearingHandoffs }
    var isImporting = false
    var autoDerive = UserDefaults.standard.object(forKey: "materialLab.autoDerive") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoDerive, forKey: "materialLab.autoDerive")
            if autoDerive, !derivedIsCurrent { scheduleDerive() }
        }
    }
    var showInspector = true
    var lightAzimuth: Float = -2.35
    var lightElevation: Float = 0.62
    var showSourceImporter = false
    var showCatalogImporter = false
    var showBundleImporter = false
    var showReliefImporter = false
    var showHeightImporter = false
    /// The authored-map slot the shared image importer fills (nil when it is closed).
    var authoredImporter: AuthoredSlot?
    var alert: MaterialAlert?
    var lastExportURL: URL?
    /// Engine and interchange formats written beside every exported bundle (remembered across launches).
    var exportTargets: Set<String> = ExportTargetPreference.load() {
        didSet { ExportTargetPreference.save(exportTargets) }
    }
    var showExportSheet = false
    /// The Derive Folder sheet (File › Derive Folder…).
    var showDeriveFolder = false
    /// Open the folder batch's bundles in Neural Texture Studio when it finishes.
    @ObservationIgnored var folderHandOffPending = false
    var showWelcome = false
    /// Size of exported and batch-derived maps; live previews always derive at 1024.
    var exportSize = MaterialLabStore.storedExportSize() {
        didSet { UserDefaults.standard.set(exportSize, forKey: "materialLab.exportSize") }
    }
    /// The material operation sheet that is open (Make Variant, Large Tile, Layer Materials).
    var composeSheet: ComposeSheet?
    /// UI sound cues (Settings › Sounds); silent until the owner adds Resources/Sounds.
    @ObservationIgnored let sounds = AppSounds(cues: MaterialLabStore.soundCues, output: AppSounds.standardOutput())
    /// The recipe a source would derive with: the one being edited, its saved recipe, or the default.
    func recipe(for source: MaterialSource) -> MaterialRecipe {
        if source.id == selectedSourceID { return recipe }
        return recipesBySource[source.id] ?? MaterialEngine.defaultRecipe(for: .flat)
    }

    /// A version of the maps kept for comparison against later edits (Compare › Pinned).
    private(set) var pinnedMaterial: DerivedMaterial?

    func pinCurrentVersion() {
        guard let currentMaterial else { return }
        pinnedMaterial = currentMaterial
        status = "Pinned this version. Choose Compare › Pinned to see what later edits change."
    }
    var includeUnreviewedBatch = false
    /// A library preset suggested from the selected source's names; shown inline and applied only when accepted.
    var presetSuggestion: PresetSuggestion?
    /// Sources whose suggestion the user dismissed (kept across launches).
    @ObservationIgnored private var dismissedSuggestions =
        Set(UserDefaults.standard.stringArray(forKey: "materialLab.dismissedPresetSuggestions") ?? [])
    /// Named recipes the user saved, newest first.
    private(set) var savedRecipes: [SavedRecipe] = []
    var metadataEditorSource: MaterialSource?
    /// Tags, favourites, collections and edit dates for the library home (library.json).
    var library = LibraryMetadata()
    /// Materials selected in the library grid.
    var librarySelection: Set<String> = []
    /// Watch folder: new photos are derived with a saved recipe and exported through the batch queue.
    var watchSettings = WatchFolderSettings.load() {
        didSet { watchSettings.save() }
    }
    let watch = WatchFolderService()
    let link = LocalLinkService()
    let learned = LearnedModelStore()

    @ObservationIgnored private var started = false
    @ObservationIgnored private var recipesBySource: [String: MaterialRecipe] = [:]
    @ObservationIgnored private var recipeSaveTask: Task<Void, Never>?
    /// The window's undo manager (set by ContentView). Recipe edits are undoable per source.
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private var lastUndoRegistration: (source: String, at: Date)?
    @ObservationIgnored private var suppressRecipeObserver = false
    @ObservationIgnored private var deriveControl: DerivationControl?
    @ObservationIgnored private var exportControl: DerivationControl?
    @ObservationIgnored private var exportGeneration = 0
    @ObservationIgnored private var batchControl: DerivationControl?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var deriveGeneration = 0
    @ObservationIgnored private var pendingMetadataSources: [MaterialSource] = []
    @ObservationIgnored var librarySaveTask: Task<Void, Never>?
    @ObservationIgnored var thumbnailTask: Task<Void, Never>?

    // MARK: - Derived state

    var selectedSource: MaterialSource? {
        sources.first { $0.id == selectedSourceID }
    }

    /// The most recent derivation for the selected source (may lag behind recipe edits).
    var currentMaterial: DerivedMaterial? {
        guard let derived, derived.source.id == selectedSourceID else { return nil }
        return derived
    }

    var derivedIsCurrent: Bool {
        guard let material = currentMaterial else { return false }
        return material.recipe == recipe && material.source == selectedSource
    }

    var availableMaps: [MaterialMapKind] {
        guard let material = currentMaterial else { return [] }
        return MaterialMapKind.allCases.filter { material.maps[$0] != nil }
    }

    var canDerive: Bool { selectedSource != nil && !isBatching }

    var canExport: Bool { exportBlocker == nil }

    /// Plain-language reason export is unavailable, or nil when it can proceed.
    var exportBlocker: String? {
        if isExporting { return "An export is already in progress." }
        if currentMaterial?.guide?.isCoarse == true { return "Refining learned geometry. Export when it finishes." }
        if isBatching { return "Wait for the batch to finish before exporting." }
        guard selectedSource != nil else { return "Select a source to export." }
        guard currentMaterial != nil else { return "Derive maps before exporting." }
        if isDeriving || !derivedIsCurrent { return "Maps are updating to match the recipe. Export when derivation finishes." }
        return nil
    }

    var filteredSources: [MaterialSource] {
        guard !searchText.isEmpty else { return sources }
        return sources.filter {
            $0.semanticLabel.localizedCaseInsensitiveContains(searchText) ||
            $0.category.localizedCaseInsensitiveContains(searchText) ||
            library.entry($0.id).tags.contains { $0.localizedCaseInsensitiveContains(searchText) }
        }
    }

    var inboxCount: Int { sources.filter { $0.origin == .cameraInbox }.count }

    var eligibleBatchSources: [MaterialSource] {
        filteredSources.filter { source in
            if includeUnreviewedBatch { return true }
            let status = source.reviewStatus.lowercased()
            return status.contains("reviewed") && !status.contains("unreviewed") ||
                   status.contains("approved")
        }
    }

    // MARK: - Lifecycle

    func bootstrap() {
        guard !started else { return }
        started = true
        learned.onModelChanged = { [weak self] in
            guard let self, self.recipe.guideNormalWeight > 0, self.selectedSource != nil else { return }
            self.deriveSelected()
        }
        learned.bootstrap()
        do {
            try MaterialLibrary.prepareDirectories()
            MaterialLibrary.removeStaleStaging()
            link.onImported = { [weak self] source in
                guard let self else { return }
                self.sources.append(source)
                self.deduplicateAndSort()
                self.selectSource(source.id)
                self.status = "Capture imported from iPhone and checksum verified."
            }
            recipesBySource = MaterialLibrary.loadRecipes()
            library = MaterialLibrary.loadLibraryMetadata()
            savedRecipes = MaterialLibrary.loadSavedRecipes()
            sources = MaterialLibrary.loadSavedSources() + MaterialLibrary.loadInbox()
            if let savedCatalog = UserDefaults.standard.string(forKey: "materialLab.catalogPath") {
                let url = URL(fileURLWithPath: savedCatalog)
                if FileManager.default.fileExists(atPath: url.path) {
                    sources += (try? MaterialLibrary.importCatalog(url)) ?? []
                }
            }
            sources = MaterialLibrary.applyMetadataOverrides(sources)
            deduplicateAndSort()
            status = sources.isEmpty
                ? "Import a source image or material catalog to begin."
                : "\(sources.count) sources ready."
            if let first = sources.first { selectSource(first.id) }
            // The library grid is home; the first material is selected (and derived) behind it.
            destination = .library(.all)
            startWatchingFromPreferences()
        } catch {
            alert = MaterialAlert(message: error.localizedDescription)
        }
    }

    // MARK: - Navigation

    func navigate(to destination: SidebarDestination) {
        self.destination = destination
        if case .source(let id) = destination { selectSource(id) }
    }

    /// The single entry point for changing the selected source. It restores that source's
    /// own recipe (including its relief mask and height override) so nothing leaks between sources.
    func selectSource(_ id: String?) {
        if let id, destination != .source(id) { destination = .source(id) }
        guard selectedSourceID != id else { return }
        debounceTask?.cancel()
        deriveControl?.cancel()
        selectedSourceID = id
        derived = nil
        pinnedMaterial = nil
        derivationError = nil
        guard let id, let source = selectedSource else { return }
        let remembered = recipesBySource[id]
        setRecipeSilently(remembered ?? MaterialEngine.defaultRecipe(for: .flat))
        refreshPresetSuggestion()
        if remembered == nil, source.origin == .cameraInbox, let envelope = source.originalEnvelopeURL {
            // Seed from the capture's own recipe (read off the main thread; envelopes can be large).
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let seeded = MaterialBundle.recipe(fromCaptureEnvelope: envelope) else { return }
                await self?.applySeededRecipe(seeded, for: id)
            }
        }
        if autoDerive { deriveSelected() }
    }

    private func applySeededRecipe(_ seeded: MaterialRecipe, for id: String) {
        guard selectedSourceID == id, recipesBySource[id] == nil else { return }
        recipesBySource[id] = seeded
        scheduleRecipeSave()
        setRecipeSilently(seeded)
        refreshPresetSuggestion()
        if autoDerive { deriveSelected() }
    }

    func selectMap(_ kind: MaterialMapKind) {
        guard currentMaterial == nil || currentMaterial?.maps[kind] != nil else { return }
        selectedMap = kind
        if canvasMode == .relit || canvasMode == .shaded3D { canvasMode = .map }
    }

    func selectMap(atShortcutIndex index: Int) {
        let maps = availableMaps.isEmpty ? MaterialMapKind.allCases : availableMaps
        guard maps.indices.contains(index) else { return }
        selectMap(maps[index])
    }

    func toggleCompare() {
        canvasMode = canvasMode == .compare ? .map : .compare
    }

    // MARK: - Recipe

    func setRecipeSilently(_ value: MaterialRecipe) {
        suppressRecipeObserver = true
        recipe = value
        suppressRecipeObserver = false
    }

    private func recipeDidChange(from oldValue: MaterialRecipe) {
        guard !suppressRecipeObserver, recipe != oldValue else { return }
        if let id = selectedSourceID {
            recipesBySource[id] = recipe
            touchLibraryEntry(id)
            registerUndo(restoring: oldValue, for: id)
            scheduleRecipeSave()
        }
        if autoDerive { scheduleDerive() }
    }

    /// One undo step per gesture: changes to the same source within 0.75 s (a slider drag, typing a value)
    /// coalesce into the step that restores the value before the gesture began.
    private func registerUndo(restoring oldValue: MaterialRecipe, for id: String) {
        guard let undoManager else { return }
        let replaying = undoManager.isUndoing || undoManager.isRedoing
        // Coalesce only into a step that still exists on the stack (it may have been cleared or undone).
        if !replaying, undoManager.canUndo, let last = lastUndoRegistration, last.source == id,
           Date().timeIntervalSince(last.at) < 0.75 {
            lastUndoRegistration = (id, Date())
            return
        }
        lastUndoRegistration = replaying ? nil : (id, Date())
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.restoreRecipe(oldValue, for: id) }
        }
        undoManager.setActionName("Recipe Change")
    }

    // MARK: - Saved recipes

    /// Saves the current recipe under `name` (replacing one with the same name). Side inputs stay per source.
    func saveCurrentRecipe(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var stored = recipe
        stored.takeSideInputs(from: .empty)
        savedRecipes.removeAll { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
        savedRecipes.insert(SavedRecipe(name: trimmed, recipe: stored), at: 0)
        persistSavedRecipes()
        status = "Saved recipe “\(trimmed)”."
    }

    /// Applies a saved recipe to the selected source, keeping that source's relief mask and height override.
    func applySavedRecipe(_ saved: SavedRecipe) {
        var next = saved.recipe
        next.takeSideInputs(from: recipe)
        resetUndoCoalescing()
        recipe = next
        undoManager?.setActionName("Apply “\(saved.name)”")
    }

    func deleteSavedRecipe(_ saved: SavedRecipe) {
        savedRecipes.removeAll { $0.id == saved.id }
        persistSavedRecipes()
    }

    private func persistSavedRecipes() {
        do { try MaterialLibrary.saveSavedRecipes(savedRecipes) }
        catch { alert = MaterialAlert(message: "Could not save recipes: \(error.localizedDescription)") }
    }

    /// Starts the next edit as a new undo step.
    func resetUndoCoalescing() { lastUndoRegistration = nil }

    private func restoreRecipe(_ value: MaterialRecipe, for id: String) {
        if selectedSourceID != id { selectSource(id) }
        recipe = value
        lastUndoRegistration = nil
    }

    private func scheduleRecipeSave() {
        recipeSaveTask?.cancel()
        recipeSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            // Transient verification sources (SnapshotHarness) are never persisted.
            let snapshot = self.recipesBySource.filter { !$0.key.hasPrefix("snapshot:") }
            do { try MaterialLibrary.saveRecipes(snapshot) }
            catch { self.status = "Could not save recipes: \(error.localizedDescription)" }
        }
    }

    func choosePreset(_ preset: MaterialPreset) {
        var next = MaterialEngine.defaultRecipe(for: preset)
        next.takeSideInputs(from: recipe)
        next.normalYDown = recipe.normalYDown
        next.guideNormalWeight = recipe.guideNormalWeight
        recipe = next
    }

    /// Applies a material-library preset (its prior plus tuned values), keeping side inputs, the normal
    /// convention, learned geometry, tiling and albedo-repair choices.
    func chooseLibraryPreset(_ library: LibraryPreset) {
        MaterialMenuTip().invalidate(reason: .actionPerformed)
        presetSuggestion = nil
        recipe = libraryRecipe(library)
    }

    // MARK: - Preset suggestion

    /// Suggests a library preset when the selected source still derives on the bare flat prior with no material
    /// chosen (a fresh import, or an older recipe that never picked one) and the user has not dismissed it.
    private func refreshPresetSuggestion() {
        guard let source = selectedSource, recipe.materialPreset == nil, recipe.preset == .flat,
              !recipe.hasAuthoredGeometry, !dismissedSuggestions.contains(source.id)
        else { presetSuggestion = nil; return }
        presetSuggestion = source.presetSuggestion
    }

    func acceptPresetSuggestion() {
        guard let suggestion = presetSuggestion else { return }
        chooseLibraryPreset(suggestion.preset)
        status = "Using the \(suggestion.preset.title) preset."
    }

    func dismissPresetSuggestion() {
        guard let id = selectedSourceID else { return }
        presetSuggestion = nil
        dismissedSuggestions.insert(id)
        UserDefaults.standard.set(dismissedSuggestions.sorted(), forKey: "materialLab.dismissedPresetSuggestions")
    }

    /// The derived maps carry no relief because the source derives on the flat prior with no material: height,
    /// normal and AO are constant. The inspector offers a material instead.
    var showsFlatReliefHint: Bool {
        guard let material = currentMaterial, derivedIsCurrent, recipe.preset == .flat, recipe.materialPreset == nil,
              !recipe.hasAuthoredGeometry else { return false }
        return material.relief.heightSpanTileWidths <= 1e-6 || material.relief.rmsSlope <= 1e-5
    }

    /// What the inspector compares against for "modified" marks and per-value reset: the chosen material's
    /// recipe, or the relief prior's defaults, with this source's own choices kept.
    var baselineRecipe: MaterialRecipe {
        if let library = LibraryPreset.named(recipe.materialPreset) { return libraryRecipe(library) }
        var base = MaterialEngine.defaultRecipe(for: recipe.preset)
        base.takeSideInputs(from: recipe)
        base.normalYDown = recipe.normalYDown
        base.guideNormalWeight = recipe.guideNormalWeight
        return base
    }

    private func libraryRecipe(_ library: LibraryPreset) -> MaterialRecipe {
        var next = MaterialRecipe.library(library)
        next.albedoEqualize = max(recipe.albedoEqualize, next.albedoEqualize)
        next.takeSideInputs(from: recipe)
        next.normalYDown = recipe.normalYDown
        next.guideNormalWeight = recipe.guideNormalWeight
        next.tileWrap = recipe.tileWrap
        next.seamlessBlend = recipe.seamlessBlend
        next.seamlessMode = recipe.seamlessMode
        next.albedoRepair = recipe.albedoRepair
        next.bentNormalEnabled = recipe.bentNormalEnabled
        return next
    }

    func resetRecipe() {
        if let library = LibraryPreset.named(recipe.materialPreset) { chooseLibraryPreset(library) }
        else { choosePreset(recipe.preset) }
    }

    // MARK: - Derivation

    /// Debounced live re-derivation: in-flight work is cancelled immediately, the new
    /// derivation starts once edits pause for ~150 ms.
    func scheduleDerive() {
        guard selectedSource != nil, !isBatching else { return }
        deriveControl?.cancel()
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.deriveSelected()
        }
    }

    /// `coarseLearned`: show a quick learned estimate first, then refine automatically (interactive edits).
    func deriveSelected(coarseLearned: Bool = true, announce: Bool = false) {
        debounceTask?.cancel()
        debounceTask = nil
        guard let source = selectedSource, !isBatching else { return }
        deriveControl?.cancel()
        deriveGeneration += 1
        let generation = deriveGeneration
        let chosenRecipe = recipe
        let control = DerivationControl(onProgress: { [weak self] value in
            Task { @MainActor in
                guard let self, self.deriveGeneration == generation else { return }
                self.progress = value
            }
        }, onLearned: { [weak self] value in
            Task { @MainActor in
                guard let self, self.deriveGeneration == generation else { return }
                self.learned.inferenceProgress = value?.fraction
                self.learned.inferenceDetail = value
            }
        })
        deriveControl = control
        learned.inferenceProgress = nil
        learned.inferenceDetail = nil
        progress = 0
        isDeriving = true
        derivationError = nil
        if !isExporting { status = "Deriving maps for \(source.displayName)…" }
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result {
                try MaterialEngine.derive(source: source, recipe: chosenRecipe, control: control, learnedCoarse: coarseLearned)
            }
            await self?.finishDerivation(result, generation: generation, source: source, recipe: chosenRecipe, announce: announce)
        }
    }

    private func finishDerivation(
        _ result: Result<DerivedMaterial, Error>,
        generation: Int, source: MaterialSource, recipe chosenRecipe: MaterialRecipe, announce: Bool = false
    ) {
        guard generation == deriveGeneration else { return }
        isDeriving = false
        deriveControl = nil
        learned.inferenceProgress = nil
        learned.inferenceDetail = nil
        switch result {
        case .success(let value):
            guard selectedSourceID == source.id else { return }
            derived = value
            derivationSerial += 1
            scheduleLibraryThumbnail(for: value)
            if let guide = value.guide, !guide.wasCached { learned.lastInferenceDuration = guide.inferenceDuration }
            progress = 1
            if announce, value.guide?.isCoarse != true { sounds.play(.deriveComplete) }
            if !value.maps.keys.contains(selectedMap) { selectedMap = .albedo }
            let ms = Int((value.duration * 1000).rounded())
            if !isExporting {
                status = recipe == chosenRecipe
                    ? "Derived \(value.maps.count) maps in \(ms) ms."
                    : "Recipe changed while deriving; updating…"
            }
            if recipe != chosenRecipe, autoDerive { scheduleDerive() }
            else if value.guide?.isCoarse == true {
                // The quick learned field is on screen; compute the full-quality one now (then it is cached).
                if !isExporting { status = "Showing a quick learned estimate; refining…" }
                deriveSelected(coarseLearned: false, announce: announce)
            }
        case .failure(let error):
            if case MaterialEngineError.cancelled = error { return }
            if announce { sounds.play(.error) }
            derivationError = error.localizedDescription
            if !isExporting { status = "Derivation failed: \(error.localizedDescription)" }
        }
    }

    func cancel() {
        debounceTask?.cancel()
        deriveControl?.cancel()
        batchControl?.cancel()
        exportControl?.cancel()
        status = "Cancelling after the current processing step…"
    }

    // MARK: - Export

    /// Saves the selected map alone as a PNG (data maps untagged-linear, albedo sRGB, height 16-bit).
    func exportSelectedMap() {
        guard let material = currentMaterial, let map = material.maps[selectedMap], selectedMap.isExported else {
            NSSound.beep()
            return
        }
        let panel = NSSavePanel()
        panel.title = "Save \(selectedMap.title) Map"
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(MaterialBundle.exportSlug(material.source.semanticLabel))_\(selectedMap.exportedName).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try? FileManager.default.removeItem(at: url)
            try MaterialBundle.writePNG(map, to: url)
            status = "Saved \(url.lastPathComponent)."
        } catch {
            alert = MaterialAlert(title: "Save Failed", message: error.localizedDescription)
        }
    }

    /// Opens the export sheet (formats to write beside the bundle).
    func requestExport() {
        ExportTip().invalidate(reason: .actionPerformed)
        if let blocker = exportBlocker {
            status = blocker
            NSSound.beep()
            return
        }
        showExportSheet = true
    }

    func exportSelected() {
        if let blocker = exportBlocker {
            status = blocker
            NSSound.beep()
            return
        }
        guard let destination = chooseDestination() else { return }
        exportSelected(to: destination, size: exportSize, targets: ExportTarget.named(exportTargets))
    }

    func exportSelected(to destination: URL, size: Int, targets: [ExportTarget]) {
        guard exportBlocker == nil, let derived = currentMaterial else { return }
        status = size != derived.working.size
            ? "Deriving at \(size) × \(size) for export…"
            : targets.isEmpty ? "Exporting validated PNG maps and manifest…"
                              : "Exporting the bundle and \(targets.count) formats…"
        let control = beginExport()
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { () throws -> (URL, Int) in
                // The live material is 1024; other sizes are derived again with the same source and recipe.
                let material = size == derived.working.size ? derived
                    : try MaterialEngine.derive(source: derived.source, recipe: derived.recipe, size: size, control: control)
                let bundle = try MaterialBundle.export(material, into: destination, control: control)
                for target in targets {
                    guard control.shouldContinue else { throw MaterialEngineError.cancelled }
                    try target.export(bundle: bundle)
                }
                return (bundle, targets.count)
            }
            await self?.finishExport(result)
        }
    }

    // MARK: - Hand-off to Neural Texture Studio

    /// The companion compressor, found by bundle identifier; nil when it is not installed.
    static let neuralTextureStudioBundleID = "io.github.theisegoria.neuraltexturestudio"
    var neuralTextureStudioURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.neuralTextureStudioBundleID) }
    var canSendToNeuralTextureStudio: Bool {
        currentMaterial != nil && exportBlocker == nil && !isClearingHandoffs
    }

    /// Exports the current material as a .pbrmaterial bundle at the export size into the app's hand-off folder and opens
    /// it in Neural Texture Studio, which reads the bundle's manifest for every map's role. No save panel, no import step.
    func sendToNeuralTextureStudio() {
        guard !isClearingHandoffs else { return }
        if let blocker = exportBlocker { status = blocker; NSSound.beep(); return }
        guard let derived = currentMaterial else { return }
        guard let app = neuralTextureStudioURL else {
            alert = MaterialAlert(title: "Neural Texture Studio Not Found",
                                  message: "Install Neural Texture Studio to compress this material into a neural texture. Its releases are at github.com/theisegoria/neural-texture-studio.")
            return
        }
        let destination: URL
        do { destination = try Self.handoffFolder() } catch {
            alert = MaterialAlert(title: "Hand-Off Failed", message: error.localizedDescription); return
        }
        let size = exportSize
        status = size != derived.working.size ? "Deriving at \(size) × \(size) for Neural Texture Studio…" : "Preparing the material for Neural Texture Studio…"
        let control = beginExport()
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { () throws -> URL in
                let material = size == derived.working.size ? derived
                    : try MaterialEngine.derive(source: derived.source, recipe: derived.recipe, size: size, control: control)
                return try MaterialBundle.export(material, into: destination, control: control)
            }
            switch result {
            case .success(let bundle):
                guard control.shouldContinue else {
                    await self?.finishHandoff(.failure(MaterialEngineError.cancelled))
                    return
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                do {
                    _ = try await NSWorkspace.shared.open([bundle], withApplicationAt: app, configuration: configuration)
                    await self?.finishHandoff(.success(bundle))
                } catch { await self?.finishHandoff(.failure(error)) }
            case .failure(let error):
                await self?.finishHandoff(.failure(error))
            }
        }
    }

    private func beginExport() -> DerivationControl {
        exportGeneration += 1
        let generation = exportGeneration
        isExporting = true
        exportProgress = 0
        let control = DerivationControl { [weak self] value in
            Task { @MainActor in
                guard let self, self.isExporting, self.exportGeneration == generation else { return }
                self.exportProgress = value
            }
        }
        exportControl = control
        return control
    }

    func finishHandoff(_ result: Result<URL, Error>) {
        isExporting = false
        exportControl = nil
        switch result {
        case .success(let url):
            lastExportURL = url
            sounds.play(.exportComplete)
            status = "Sent \(url.lastPathComponent) to Neural Texture Studio. "
                + String(localized: "Hand-offs are kept until you clear them.")
        case .failure(MaterialEngineError.cancelled):
            status = "Hand-off cancelled."
        case .failure(let error):
            status = "Hand-off failed."
            sounds.play(.error)
            alert = MaterialAlert(title: "Hand-Off Failed", message: error.localizedDescription)
        }
    }

    private static func handoffRoot() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("Material Lab/Neural Texture Studio Hand-Off", isDirectory: true)
    }

    /// A fresh folder per hand-off keeps paths referenced by Neural Texture Studio projects stable.
    static func handoffFolder(root: URL? = nil) throws -> URL {
        let folder = try (root ?? handoffRoot()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func clearHandoffs() {
        guard canClearHandoffs else { return }
        isClearingHandoffs = true
        Task {
            defer { isClearingHandoffs = false }
            do {
                let root = try Self.handoffRoot()
                let entries = try await Task.detached { try Self.handoffEntries(at: root) }.value
                guard !entries.isEmpty else {
                    status = String(localized: "There are no Neural Texture Studio hand-offs to clear.")
                    return
                }
                let total = ByteCountFormatter.string(fromByteCount: entries.reduce(0) { $0 + $1.bytes }, countStyle: .file)
                let confirmation = NSAlert()
                confirmation.messageText = String(localized: "Clear Neural Texture Studio Hand-Offs?")
                confirmation.informativeText = String(localized: "Move \(total) to the Trash? Neural Texture Studio projects that use these bundles may lose their source maps.")
                confirmation.addButton(withTitle: String(localized: "Move to Trash"))
                confirmation.addButton(withTitle: String(localized: "Cancel"))
                let response: NSApplication.ModalResponse
                if let window = NSApp.keyWindow {
                    response = await confirmation.beginSheetModal(for: window)
                } else {
                    response = confirmation.runModal()
                }
                guard response == .alertFirstButtonReturn else { return }
                let cleanup = await Task.detached {
                    var cleared: Int64 = 0
                    var failures: [String] = []
                    for entry in entries {
                        do {
                            try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
                            cleared += entry.bytes
                        } catch {
                            failures.append(error.localizedDescription)
                        }
                    }
                    return (cleared, failures)
                }.value
                let cleared = ByteCountFormatter.string(fromByteCount: cleanup.0, countStyle: .file)
                status = String(localized: "Moved \(cleared) of Neural Texture Studio hand-offs to the Trash.")
                if !cleanup.1.isEmpty {
                    alert = MaterialAlert(title: String(localized: "Some Hand-Offs Could Not Be Cleared"),
                                          message: cleanup.1.prefix(6).joined(separator: "\n"))
                }
            } catch {
                alert = MaterialAlert(title: String(localized: "Some Hand-Offs Could Not Be Cleared"),
                                      message: error.localizedDescription)
            }
        }
    }

    nonisolated private static func handoffEntries(at root: URL) throws -> [(url: URL, bytes: Int64)] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let urls = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))
        return try urls.filter { UUID(uuidString: $0.lastPathComponent) != nil }.compactMap { url in
            let values = try url.resourceValues(forKeys: keys)
            guard values.isDirectory == true, values.isSymbolicLink != true else { return nil }
            var listingError: Error?
            guard let listing = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
                listingError = error
                return false
            }) else { throw listingError ?? CocoaError(.fileReadUnknown) }
            var bytes: Int64 = 0
            while let file = listing.nextObject() as? URL {
                let info = try file.resourceValues(forKeys: keys)
                if info.isRegularFile == true { bytes += Int64(info.fileSize ?? 0) }
            }
            if let listingError { throw listingError }
            return (url, bytes)
        }
    }

    private func finishExport(_ result: Result<(URL, Int), Error>) {
        isExporting = false
        exportControl = nil
        switch result {
        case .success(let (url, formats)):
            lastExportURL = url
            sounds.play(.exportComplete)
            status = formats == 0 ? "Exported \(url.lastPathComponent)."
                                  : "Exported \(url.lastPathComponent) and \(formats) format\(formats == 1 ? "" : "s")."
        case .failure(MaterialEngineError.cancelled):
            status = "Export cancelled."
        case .failure(let error):
            status = "Export failed."
            sounds.play(.error)
            alert = MaterialAlert(title: "Export Failed", message: error.localizedDescription)
        }
    }

    // MARK: - Batch queue

    /// One source in the batch queue, with its status and output.
    /// One source in the batch queue, with the recipe, folder and formats it exports with.
    struct BatchItem: Identifiable, Sendable {
        enum State: Sendable, Equatable { case queued, running, done, failed(String), cancelled }
        /// Where the item came from: a batch the user started, the library selection, or the watch folder.
        enum Origin: Sendable, Equatable { case batch, library, watchFolder, folder }
        let id = UUID()
        let source: MaterialSource
        let recipe: MaterialRecipe
        let destination: URL
        let formats: [ExportTarget]
        /// Output size (the export size when the item was queued).
        var size = MaterialEngine.defaultSize
        var origin: Origin = .batch
        var state: State = .queued
        var bundle: URL?
        var duration: TimeInterval?
    }

    private(set) var batchItems: [BatchItem] = []
    /// Set when a batch starts so the window opens the Batch Queue.
    var batchQueueRequest = 0

    var batchFailedCount: Int { batchItems.filter { if case .failed = $0.state { true } else { false } }.count }
    var batchDoneCount: Int { batchItems.filter { $0.state == .done }.count }

    func batchDeriveVisible() {
        guard !isBatching, !isExporting, !eligibleBatchSources.isEmpty,
              let destination = chooseDestination() else { return }
        startBatch(into: destination)
    }

    /// Queues every eligible source with the current recipe and export formats into `destination`.
    func startBatch(into destination: URL) {
        guard !isBatching, !eligibleBatchSources.isEmpty else { return }
        let formats = ExportTarget.named(exportTargets)
        beginBatch(eligibleBatchSources.map {
            BatchItem(source: $0, recipe: recipe, destination: destination, formats: formats, size: exportSize)
        })
    }

    /// Replaces the queue with `items` and runs them (manual and library batches).
    func beginBatch(_ items: [BatchItem]) {
        guard !isBatching, !items.isEmpty else { return }
        batchItems = items
        batchQueueRequest += 1
        runBatch(Array(batchItems.indices))
    }

    /// Adds `items` to the queue (watch folder): they run now when idle, otherwise after the current run.
    func enqueueBatch(_ items: [BatchItem]) {
        guard !items.isEmpty else { return }
        let first = batchItems.count
        batchItems.append(contentsOf: items)
        if !isBatching { runBatch(Array(first..<batchItems.count)) }
    }

    /// Re-runs the failed and cancelled items with the batch's recipe and destination.
    func retryFailedBatchItems() {
        guard !isBatching else { return }
        let indices = batchItems.indices.filter {
            switch batchItems[$0].state { case .failed, .cancelled: true; default: false }
        }
        guard !indices.isEmpty else { return }
        runBatch(indices)
    }

    private func runBatch(_ indices: [Int]) {
        guard !indices.isEmpty else { return }
        let work = indices.map { (index: $0, item: batchItems[$0]) }
        for index in indices { batchItems[index].state = .queued }
        debounceTask?.cancel()
        deriveControl?.cancel()
        isBatching = true
        batchProgress = 0
        status = "Starting batch of \(work.count) source images…"
        let total = Float(max(1, work.count))
        let counter = BatchCounter()
        let control = DerivationControl { [weak self] value in
            let completed = Float(counter.value)
            Task { @MainActor in self?.batchProgress = (completed + value) / total }
        }
        batchControl = control
        Task.detached(priority: .userInitiated) { [weak self] in
            for (index, item) in work {
                let source = item.source
                if !control.shouldContinue {
                    await self?.updateBatchItem(index, state: .cancelled)
                    continue
                }
                await self?.updateBatchItem(index, state: .running)
                let started = Date()
                do {
                    let result = try MaterialEngine.derive(source: source, recipe: item.recipe, size: item.size, control: control)
                    let bundle = try MaterialBundle.export(result, into: item.destination)
                    for format in item.formats { try format.export(bundle: bundle) }
                    await self?.updateBatchItem(index, state: .done, bundle: bundle, duration: Date().timeIntervalSince(started))
                } catch {
                    let state: BatchItem.State = control.shouldContinue ? .failed(error.localizedDescription) : .cancelled
                    await self?.updateBatchItem(index, state: state)
                }
                counter.increment()
                await self?.reportBatch(done: counter.value, of: work.count)
            }
            await self?.finishBatch(completed: control.shouldContinue)
        }
    }

    private func updateBatchItem(_ index: Int, state: BatchItem.State, bundle: URL? = nil, duration: TimeInterval? = nil) {
        guard batchItems.indices.contains(index) else { return }
        batchItems[index].state = state
        if let bundle { batchItems[index].bundle = bundle }
        if let duration { batchItems[index].duration = duration }
    }

    /// Writes a JSON report of the batch (as the CLI's --report): per item status, bundle and time.
    func saveBatchReport() {
        let panel = NSSavePanel()
        panel.title = "Save Batch Report"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "material-lab-batch-report.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let items: [[String: Any]] = batchItems.map { item in
            var entry: [String: Any] = ["source": item.source.url.path, "label": item.source.semanticLabel]
            switch item.state {
            case .done: entry["status"] = "ok"
            case .failed(let message): entry["status"] = "failed"; entry["error"] = message
            case .cancelled: entry["status"] = "cancelled"
            case .queued, .running: entry["status"] = "pending"
            }
            if let bundle = item.bundle { entry["bundle"] = bundle.path }
            if let duration = item.duration { entry["seconds"] = (duration * 100).rounded() / 100 }
            return entry
        }
        let report: [String: Any] = ["exporter": "Material Lab", "items": items,
                                     "formats": Set(batchItems.flatMap { $0.formats.map(\.id) }).sorted(),
                                     "succeeded": batchDoneCount,
                                     "failed": batchFailedCount]
        do {
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: url)
            status = "Saved \(url.lastPathComponent)."
        } catch {
            alert = MaterialAlert(title: "Save Failed", message: error.localizedDescription)
        }
    }

    private func reportBatch(done: Int, of total: Int) {
        batchProgress = Float(done) / Float(max(1, total))
        status = "Batch \(done) of \(total)"
    }

    private func finishBatch(completed: Bool) {
        isBatching = false
        batchControl = nil
        // Items queued while this run was going (the watch folder) run next, unless the user cancelled.
        let pending = batchItems.indices.filter { batchItems[$0].state == .queued }
        if completed, !pending.isEmpty {
            runBatch(pending)
            return
        }
        for index in pending { batchItems[index].state = .cancelled }
        // A batch or watch-folder run plays one cue at its end, never one per file.
        sounds.play(.batchComplete)
        if folderHandOffPending {
            folderHandOffPending = false
            if completed { handOffFolderBatch() }
        }
        status = completed
            ? "Batch complete: \(batchDoneCount) exported, \(batchFailedCount) failed."
            : "Batch cancelled after \(batchDoneCount) exports."
    }

    // MARK: - Import

    func importSources(_ urls: [URL]) {
        var imported: [MaterialSource] = []
        var failures: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                imported.append(try MaterialLibrary.copyImportedSource(url))
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !imported.isEmpty {
            sources.append(contentsOf: imported)
            deduplicateAndSort()
            // Persist successes even when some files failed, so they survive relaunch.
            do {
                try MaterialLibrary.saveImportedSources(sources)
            } catch {
                failures.append("Could not save the source list: \(error.localizedDescription)")
            }
            imported.forEach { touchLibraryEntry($0.id) }
            selectSource(imported.last?.id)
            pendingMetadataSources.append(contentsOf: imported)
            presentNextMetadataEditor()
            status = "\(imported.count) source image(s) imported. Add semantic labels before exporting."
            sounds.play(.importSource)
        }
        if !failures.isEmpty {
            if imported.isEmpty { sounds.play(.error) }
            alert = MaterialAlert(
                title: imported.isEmpty ? "Import Failed" : "Some Files Were Not Imported",
                message: failures.prefix(6).joined(separator: "\n")
            )
        }
    }

    func importCatalog(_ url: URL) {
        isImporting = true
        status = "Reading catalog…"
        Task.detached(priority: .userInitiated) { [weak self] in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let result = Result { MaterialLibrary.applyMetadataOverrides(try MaterialLibrary.importCatalog(url)) }
            await self?.finishCatalogImport(result, url: url)
        }
    }

    private func finishCatalogImport(_ result: Result<[MaterialSource], Error>, url: URL) {
        isImporting = false
        switch result {
        case .success(let catalog):
            sources.removeAll { $0.origin == .catalog }
            sources.append(contentsOf: catalog)
            deduplicateAndSort()
            UserDefaults.standard.set(url.path, forKey: "materialLab.catalogPath")
            selectSource(catalog.first?.id)
            status = "\(catalog.count) catalog entries available; review status remains visible."
        case .failure(let error):
            status = "Catalog import failed."
            alert = MaterialAlert(title: "Catalog Import Failed", message: error.localizedDescription)
        }
    }

    /// Reads, hashes, decodes and writes a capture off the main thread.
    /// Opens a .pbrmaterial for review: its albedo becomes a source with the bundle's recipe.
    func openMaterialBundle(_ url: URL) {
        do {
            let (source, bundleRecipe) = try MaterialBundle.openMaterialBundle(url)
            sources.removeAll { $0.id == source.id }
            sources.append(source)
            deduplicateAndSort()
            selectSource(source.id)
            recipe = bundleRecipe
            status = "Opened \(url.lastPathComponent) with its recipe."
        } catch {
            alert = MaterialAlert(title: "Cannot Open Bundle", message: error.localizedDescription)
        }
    }

    func receiveContinuedCapture(_ activity: NSUserActivity) {
        guard !isImporting else { return }
        isImporting = true
        status = String(localized: "Receiving capture…")
        ContinueOnMacReceiver().receive(activity) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let inspection):
                let confirmation = NSAlert()
                confirmation.messageText = String(localized: "Import iPhone Capture?")
                confirmation.informativeText = "\(inspection.semanticLabel) · \(inspection.category) · \(inspection.pixelWidth) × \(inspection.pixelHeight)"
                confirmation.addButton(withTitle: String(localized: "Import"))
                confirmation.addButton(withTitle: String(localized: "Cancel"))
                if let window = NSApp.keyWindow {
                    confirmation.beginSheetModal(for: window) { response in
                        self.finishContinuedCapture(inspection, approved: response == .alertFirstButtonReturn)
                    }
                } else {
                    self.finishContinuedCapture(inspection, approved: confirmation.runModal() == .alertFirstButtonReturn)
                }
            case .failure(let error):
                self.isImporting = false
                self.status = String(localized: "Capture transfer failed.")
                let message: String
                switch error {
                case ContinueOnMacFrame.Failure.wrongMagic:
                    message = String(localized: "The capture transfer header is invalid.")
                case ContinueOnMacFrame.Failure.invalidLength:
                    message = String(localized: "The capture is empty or exceeds 64 MiB.")
                case ContinueOnMacFrame.Failure.truncated:
                    message = String(localized: "The capture transfer ended early.")
                case ContinueOnMacFrame.Failure.timedOut:
                    message = String(localized: "The capture transfer timed out.")
                case ContinueOnMacFrame.Failure.streamFailed:
                    message = String(localized: "The capture stream could not be read.")
                default:
                    message = error.localizedDescription
                }
                self.alert = MaterialAlert(title: self.status, message: message)
            }
        }
    }

    private func finishContinuedCapture(_ inspection: CaptureInspection, approved: Bool) {
        guard approved else {
            isImporting = false
            status = String(localized: "Capture import canceled.")
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { try MaterialBundle.importInspected(inspection) }
            await self?.finishCaptureImport(result)
        }
    }

    func importCapture(_ url: URL) {
        isImporting = true
        status = "Verifying capture…"
        Task.detached(priority: .userInitiated) { [weak self] in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let result = Result { () throws -> MaterialSource in
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                if let size = attributes[.size] as? Int, size > MaterialBundle.maximumCaptureBytes {
                    throw MaterialBundleError.tooLarge
                }
                return try MaterialBundle.importCapture(try Data(contentsOf: url))
            }
            await self?.finishCaptureImport(result)
        }
    }

    private func finishCaptureImport(_ result: Result<MaterialSource, Error>) {
        isImporting = false
        switch result {
        case .success(let source):
            sources.append(source)
            deduplicateAndSort()
            selectSource(source.id)
            status = "Capture imported and checksum verified."
            sounds.play(.importSource)
        case .failure(let error):
            status = "Capture import failed."
            sounds.play(.error)
            alert = MaterialAlert(title: "Capture Import Failed", message: error.localizedDescription)
        }
    }

    /// Routes dropped files: images become sources, .pbrcapture files go to the inbox, JSON is a catalog.
    @discardableResult
    func handleDrop(_ urls: [URL]) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return false }
        let captures = files.filter { $0.pathExtension.lowercased() == "pbrcapture" }
        let bundles = files.filter { $0.pathExtension.lowercased() == "pbrmaterial" }
        bundles.forEach(openMaterialBundle)
        let catalogs = files.filter { $0.pathExtension.lowercased() == "json" }
        let images = files.filter { url in
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return type.conforms(to: .image)
        }
        captures.forEach(importCapture)
        if let catalog = catalogs.first { importCatalog(catalog) }
        if !images.isEmpty { importSources(images) }
        let handled = !captures.isEmpty || !bundles.isEmpty || !catalogs.isEmpty || !images.isEmpty
        if !handled { status = "Drop images, .pbrmaterial bundles, .pbrcapture files or a catalog JSON." }
        return handled
    }

    func refreshInbox() {
        sources.removeAll { $0.origin == .cameraInbox }
        sources.append(contentsOf: MaterialLibrary.applyMetadataOverrides(MaterialLibrary.loadInbox()))
        deduplicateAndSort()
        if let id = selectedSourceID, !sources.contains(where: { $0.id == id }) { selectSource(nil) }
        status = "\(inboxCount) camera capture(s) in the inbox."
    }

    // MARK: - Metadata

    func presentNextMetadataEditor() {
        guard metadataEditorSource == nil, !pendingMetadataSources.isEmpty else { return }
        metadataEditorSource = pendingMetadataSources.removeFirst()
    }

    func editMetadata(for source: MaterialSource) {
        metadataEditorSource = source
    }

    func updateSourceMetadata(id: String, label: String, category: String) {
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanLabel.isEmpty, cleanLabel.count <= 240,
              !cleanCategory.isEmpty, cleanCategory.count <= 120,
              let index = sources.firstIndex(where: { $0.id == id }) else {
            alert = MaterialAlert(message: "Enter a semantic label and category before saving.")
            return
        }
        let prior = sources[index]
        let updated = MaterialSource(
            id: prior.id, url: prior.url,
            semanticLabel: cleanLabel, category: cleanCategory,
            origin: prior.origin, reviewStatus: prior.reviewStatus,
            originalEnvelopeURL: prior.originalEnvelopeURL
        )
        do {
            try MaterialLibrary.saveMetadataOverride(updated)
            sources[index] = updated
            touchLibraryEntry(id)
            if updated.origin == .imported {
                try MaterialLibrary.saveImportedSources(sources)
            }
            deduplicateAndSort()
            if selectedSourceID == id {
                // Only the single-source derivation is affected; a running batch keeps going.
                if autoDerive { deriveSelected() } else { derived = nil }
            }
            status = "Semantic label saved for \(cleanLabel)."
        } catch {
            alert = MaterialAlert(message: error.localizedDescription)
        }
    }

    // MARK: - Helpers

    func deduplicateAndSort() {
        var seen = Set<String>()
        let hidden = Set(library.hiddenCatalogIDs)
        sources = sources.filter { !hidden.contains($0.id) && seen.insert($0.id).inserted }
            .sorted {
                if $0.origin != $1.origin { return $0.origin.rawValue < $1.origin.rawValue }
                return $0.semanticLabel.localizedStandardCompare($1.semanticLabel) == .orderedAscending
            }
    }

    func chooseDestination() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose an Export Folder"
        panel.message = "Material Lab creates a separate .pbrmaterial bundle for each source."
        panel.prompt = "Export Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}

private final class BatchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); count += 1; lock.unlock() }
}
