// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import Foundation
import Observation

/// One material being made: a source image, a recipe, an output size and the derived result. Views bind to it
/// (`RecipeInspector`, `MapStrip`, `DeriveButton`, `MaterialPreview3D`); a host owns as many documents as it likes.
@MainActor
@Observable
public final class MaterialDocument {
    public enum State: Equatable {
        case empty
        case ready
        case deriving(progress: Double)
        case derived
        case failed(String)
    }

    public var source: MaterialSource? {
        didSet { if source != oldValue { material = nil; state = source == nil ? .empty : .ready } }
    }
    public var recipe: MaterialRecipe
    /// The recipe defaults the inspector compares against (the prior's, or a library preset's).
    public var baseline: MaterialRecipe
    public var outputSize: Int = MaterialEngine.defaultSize
    public var selectedMap: MaterialMapKind = .albedo
    public private(set) var material: DerivedMaterial?
    public private(set) var state: State = .empty
    public private(set) var remaining: TimeInterval?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var estimator = RemainingTimeEstimator()

    public init(source: MaterialSource? = nil, recipe: MaterialRecipe = MaterialEngine.defaultRecipe(for: .stone)) {
        self.source = source
        self.recipe = recipe
        baseline = MaterialEngine.defaultRecipe(for: recipe.preset)
        state = source == nil ? .empty : .ready
    }

    /// A document for an image file, labelled with its file name.
    public convenience init(imageURL: URL, recipe: MaterialRecipe = MaterialEngine.defaultRecipe(for: .stone)) {
        self.init(source: MaterialSource(imageURL: imageURL), recipe: recipe)
    }

    /// The state `DeriveButton` shows.
    public var derivePhase: DeriveButton.Phase {
        if case .deriving(let progress) = state { return .deriving(progress: progress, remaining: remaining) }
        return .idle
    }

    public var isDeriving: Bool { if case .deriving = state { true } else { false } }

    /// Derives with the current recipe and output size; a derivation already running is cancelled first.
    /// Returns when the new result (or error) is in place.
    public func derive() async {
        task?.cancel()
        guard let source else { return }
        let recipe = recipe, size = outputSize
        estimator.reset()
        remaining = nil
        state = .deriving(progress: 0)
        // The document is main-actor isolated, so the progress hop may hold it until the derivation ends.
        let work = Task {
            do {
                let result = try await MaterialEngine.derive(source: source, recipe: recipe, size: size) { value in
                    Task { @MainActor in self.report(progress: Double(value)) }
                }
                guard !Task.isCancelled else { return }
                finish(.success(result))
            } catch {
                guard !Task.isCancelled else { return }
                finish(.failure(error))
            }
        }
        task = work
        await work.value
    }

    /// Stops the running derivation at its next checkpoint; the previous result stays.
    public func cancel() {
        task?.cancel()
        task = nil
        if isDeriving { state = material == nil ? .ready : .derived }
        remaining = nil
    }

    /// Writes the derived material as a `.pbrmaterial` bundle into `folder`; returns the bundle URL.
    @discardableResult
    public func writeBundle(into folder: URL) throws -> URL {
        guard let material else { throw MaterialEngineError.derivation(L("Derive the material before exporting it.")) }
        return try MaterialBundle.export(material, into: folder)
    }

    private func report(progress: Double) {
        guard isDeriving else { return }
        state = .deriving(progress: progress)
        remaining = estimator.remaining(progress: progress)
    }

    private func finish(_ result: Result<DerivedMaterial, Error>) {
        remaining = nil
        switch result {
        case .success(let value):
            material = value
            if value.maps[selectedMap] == nil { selectedMap = .albedo }
            state = .derived
        case .failure(MaterialEngineError.cancelled):
            state = material == nil ? .ready : .derived
        case .failure(let error):
            state = .failed(error.localizedDescription)
        }
    }
}

public extension MaterialSource {
    /// A source for a plain image file (imported by the user), labelled with its file name.
    init(imageURL: URL, label: String? = nil, category: String = "") {
        self.init(id: imageURL.standardizedFileURL.path, url: imageURL,
                  semanticLabel: label ?? imageURL.deletingPathExtension().lastPathComponent,
                  category: category, origin: .imported, reviewStatus: "", originalEnvelopeURL: nil)
    }
}
