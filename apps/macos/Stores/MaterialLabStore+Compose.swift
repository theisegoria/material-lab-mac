// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import AppKit
import CoreGraphics
import Foundation
import MaterialLabKit
import MaterialLabSounds

/// A material operation sheet and the staged bundle it works on.
enum ComposeSheet: Identifiable {
    case variant(bundle: URL, title: String)
    case largeTile(bundle: URL, title: String)
    case layer(bundle: URL, title: String, candidates: [LayerCandidate])

    var id: String {
        switch self {
        case .variant(let bundle, _): "variant:\(bundle.path)"
        case .largeTile(let bundle, _): "large-tile:\(bundle.path)"
        case .layer(let bundle, _, _): "layer:\(bundle.path)"
        }
    }
}

extension MaterialLabStore {
    static let soundCues: [AppSoundCue] = [.importSource, .deriveComplete, .exportComplete, .batchComplete, .variantCreated, .error]
    static let exportSizes = MaterialEngine.outputSizes

    static func storedExportSize() -> Int {
        let stored = UserDefaults.standard.integer(forKey: "materialLab.exportSize")
        return MaterialEngine.outputSizes.contains(stored) ? stored : MaterialEngine.defaultSize
    }

    /// Material operations need the current material written as a bundle; it is staged in a temporary folder.
    var canCompose: Bool { currentMaterial != nil && !isBatching && !isExporting }

    func requestVariant() { stageCurrent { .variant(bundle: $0, title: $1) } }
    func requestLargeTile() { stageCurrent { .largeTile(bundle: $0, title: $1) } }

    func requestLayer() {
        guard let current = selectedSource else { return }
        // Other library sources, each derived with its own recipe when chosen as the top layer.
        let candidates = sources.filter { $0.id != current.id }.prefix(40).map { source in
            let sourceRecipe = recipe(for: source)
            return LayerCandidate(id: source.id, title: source.displayName, thumbnail: nil) {
                let material = try await MaterialEngine.derive(source: source, recipe: sourceRecipe)
                return try MaterialBundle.export(material, into: try DragStaging.makeFolder())
            }
        }
        stageCurrent { .layer(bundle: $0, title: $1, candidates: Array(candidates)) }
    }

    private func stageCurrent(_ make: @escaping (URL, String) -> ComposeSheet) {
        guard let material = currentMaterial, canCompose else {
            status = "Derive a material first."
            NSSound.beep()
            return
        }
        status = "Preparing \(material.source.displayName)…"
        Task { [weak self] in
            let staged = await Task.detached(priority: .userInitiated) {
                Result { try MaterialBundle.export(material, into: try DragStaging.makeFolder()) }
            }.value
            guard let self else { return }
            switch staged {
            case .success(let url):
                status = "Ready."
                composeSheet = make(url, material.source.displayName)
            case .failure(let error):
                sounds.play(.error)
                alert = MaterialAlert(title: "Cannot Prepare the Material", message: error.localizedDescription)
            }
        }
    }

    /// Asks for a folder, writes the composed bundle there (named after the operation), and reports it.
    func compose(named suffix: String, from staged: URL,
                 _ write: @escaping @Sendable (_ output: URL) throws -> Void) async throws {
        guard let destination = chooseDestination() else { throw CancellationError() }
        let stem = staged.deletingPathExtension().lastPathComponent
        let output = MaterialComposer.outputURL(beside: destination.appendingPathComponent(stem + ".pbrmaterial"), suffix: suffix)
        do {
            try await Task.detached(priority: .userInitiated) { try write(output) }.value
        } catch {
            sounds.play(.error)
            throw error
        }
        lastExportURL = output
        status = "Created \(output.lastPathComponent)."
        sounds.play(.variantCreated)
    }
}
