import MaterialLabKit
import AppKit
import Foundation
import UniformTypeIdentifiers

/// Derive Folder: one .pbrmaterial per photo or generated colour map in a folder, through the batch queue.
extension MaterialLabStore {
    /// How each image in the folder chooses its recipe.
    enum FolderPresetMode: Hashable {
        /// The library preset its file name suggests (PresetSuggestion), else `fallback` (nil: the flat prior).
        case suggest(fallback: String?)
        /// One library preset for every image.
        case preset(String)
        /// The recipe being edited in the inspector.
        case currentRecipe
    }

    /// One image the folder batch will derive, with the recipe it gets and why.
    struct FolderPlanItem: Identifiable, Hashable {
        let url: URL
        let preset: LibraryPreset?
        /// The word in the file name that suggested the preset; nil when it came from the mode or the fallback.
        let matchedWord: String?
        var id: URL { url }
    }

    struct FolderBatchRequest {
        var input: URL
        var output: URL
        var mode: FolderPresetMode
        var size: Int
        var formats: [ExportTarget]
        var sendToNeuralTextureStudio: Bool
    }

    /// Images in `folder` (not its subfolders), by name, skipping hidden files and bundles.
    nonisolated static func folderImages(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.contentTypeKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
        return urls.filter { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let type = values.contentType else { return false }
            return type.conforms(to: .image) && !type.conforms(to: .pdf)
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// What each image would derive with under `mode`.
    func folderPlan(for images: [URL], mode: FolderPresetMode) -> [FolderPlanItem] {
        images.map { url in
            switch mode {
            case .preset(let id):
                return FolderPlanItem(url: url, preset: LibraryPreset.named(id), matchedWord: nil)
            case .currentRecipe:
                return FolderPlanItem(url: url, preset: LibraryPreset.named(recipe.materialPreset), matchedWord: nil)
            case .suggest(let fallback):
                if let suggestion = Self.folderSource(for: url).presetSuggestion {
                    return FolderPlanItem(url: url, preset: suggestion.preset, matchedWord: suggestion.matchedWord)
                }
                return FolderPlanItem(url: url, preset: LibraryPreset.named(fallback), matchedWord: nil)
            }
        }
    }

    /// A source for an image outside the library; its label is the file name, so the bundle is named after it.
    nonisolated static func folderSource(for url: URL) -> MaterialSource {
        MaterialSource(id: "folder:\(url.path)", url: url, semanticLabel: url.deletingPathExtension().lastPathComponent,
                       category: "uncategorized", origin: .imported, reviewStatus: "batch", originalEnvelopeURL: nil)
    }

    /// Queues the folder and opens the Batch Queue. Every image gets its own recipe; native detail stays automatic
    /// unless the current recipe sets it, so 4K and 8K folders get it.
    func startFolderBatch(_ request: FolderBatchRequest) {
        guard !isBatching, !isExporting else { status = "Wait for the current batch or export to finish."; NSSound.beep(); return }
        let images = Self.folderImages(in: request.input)
        guard !images.isEmpty else {
            alert = MaterialAlert(title: "No Images Found",
                                  message: "\(request.input.lastPathComponent) has no PNG, JPEG, HEIC, TIFF or other images at its top level.")
            return
        }
        let items = folderPlan(for: images, mode: request.mode).map { plan -> BatchItem in
            let next: MaterialRecipe
            if case .currentRecipe = request.mode {
                var current = recipe
                current.takeSideInputs(from: .empty)  // Masks and overrides belong to the selected source.
                next = current
            } else if let preset = plan.preset {
                next = MaterialRecipe.library(preset)
            } else {
                next = MaterialEngine.defaultRecipe(for: .flat)
            }
            return BatchItem(source: Self.folderSource(for: plan.url), recipe: next, destination: request.output,
                             formats: request.formats, size: request.size, origin: .folder)
        }
        folderHandOffPending = request.sendToNeuralTextureStudio && neuralTextureStudioURL != nil
        beginBatch(items)
    }

    /// Opens the folder batch's finished bundles in Neural Texture Studio (one hand-off for the whole folder).
    func handOffFolderBatch() {
        let bundles = batchItems.filter { $0.origin == .folder && $0.state == .done }.compactMap(\.bundle)
        guard !bundles.isEmpty, let app = neuralTextureStudioURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        Task { [weak self] in
            do {
                _ = try await NSWorkspace.shared.open(bundles, withApplicationAt: app, configuration: configuration)
                self?.status = "Sent \(bundles.count) materials to Neural Texture Studio."
            } catch {
                self?.finishHandoff(.failure(error))
            }
        }
    }

    /// Seconds left in the running batch, from the mean time of the items finished so far; nil until one finishes.
    var batchSecondsRemaining: TimeInterval? {
        guard isBatching else { return nil }
        let durations = batchItems.compactMap { $0.state == .done ? $0.duration : nil }
        guard !durations.isEmpty else { return nil }
        let remaining = batchItems.filter { $0.state == .queued || $0.state == .running }.count
        return durations.reduce(0, +) / Double(durations.count) * Double(remaining)
    }

    /// A folder picker for Derive Folder (input or output).
    func chooseFolder(title: String, prompt: String, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
