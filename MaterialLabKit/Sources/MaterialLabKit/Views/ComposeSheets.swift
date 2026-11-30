// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers

// Sheets for the material operations, shared by the Mac and iPhone apps. Each works on a bundle the host has
// already written (the current material, staged), shows a live preview, and hands the chosen parameters back through
// `create`; the host decides where the new bundle goes and what happens next.

// MARK: - Make Variant

public struct VariantSheet: View {
    let bundle: URL
    let title: String
    let create: (VariantParameters) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var parameters = VariantParameters(seed: UInt32.random(in: 1...9_999))
    @State private var strength: Float = 1
    @State private var session: ComposePreviewSession?
    @State private var preview: CGImage?
    @State private var drawn: VariantInfo?
    @State private var error: String?
    @State private var working = false

    public init(bundle: URL, title: String, create: @escaping (VariantParameters) async throws -> Void) {
        self.bundle = bundle
        self.title = title
        self.create = create
    }

    private var effective: VariantParameters {
        var p = parameters
        p.scale(by: strength)
        return p
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    ComparePreview(before: session?.albedo, after: preview, beforeTitle: "Original", afterTitle: "Variant",
                                   busy: session != nil && preview == nil && error == nil)
                    if let drawn {
                        Text(drawn.caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Section {
                    HStack {
                        TextField("Seed", value: $parameters.seed, format: .number.grouping(.never))
                            .monospacedDigit()
                            .labelsHidden()
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        Button {
                            parameters.seed = UInt32.random(in: 1...9_999)
                        } label: {
                            Label("New Seed", systemImage: "dice")
                        }
                        .help("Draw a different variant")
                    }
                    ParameterRow(title: String(localized: "Strength"), value: $strength, range: 0...3, digits: 1, baseline: 1,
                                 help: String(localized: "Scales every shift: hue, saturation, brightness, roughness and relief depth."))
                    Toggle("Random tile offset", isOn: $parameters.offset)
                    Toggle("Rotate and mirror", isOn: $parameters.rotation)
                } header: {
                    Text("Seed")
                } footer: {
                    Text("The same seed always gives the same variant, so it can be made again later.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error {
                    Section { ErrorRow(message: error) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Make Variant")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await run() }
                    } label: {
                        if working { ProgressView().controlSize(.small) } else { Text("Create Variant") }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(working || session == nil)
                }
            }
        }
        .task { await load() }
        .task(id: effective) { await refresh() }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 560, idealHeight: 640)
        #endif
    }

    private func load() async {
        do {
            let url = bundle
            session = try await Task.detached { try ComposePreviewSession(bundle: url) }.value
        } catch { self.error = error.localizedDescription }
    }

    private func refresh() async {
        guard let session else { return }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let p = effective
        do {
            let result = try await Task.detached { try session.variant(p) }.value
            guard !Task.isCancelled else { return }
            preview = result.albedo
            drawn = result.drawn
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func run() async {
        working = true
        defer { working = false }
        do {
            try await create(effective)
            dismiss()
        } catch is CancellationError {
            // The host's folder panel was cancelled: stay in the sheet.
        } catch { self.error = error.localizedDescription }
    }
}

extension VariantInfo {
    var caption: String {
        var parts = [
            String(localized: "Hue \(hueDegrees.formatted(.number.precision(.fractionLength(1))))°"),
            String(localized: "brightness ×\(valueScale.formatted(.number.precision(.fractionLength(2))))"),
            String(localized: "relief ×\(reliefScale.formatted(.number.precision(.fractionLength(2))))"),
        ]
        if quarterTurns != 0 || mirrored {
            parts.append(String(localized: "\(quarterTurns * 90)° turn\(mirrored ? ", mirrored" : "")"))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Large Tile

public struct LargeTileSheet: View {
    let bundle: URL
    let maximumOutput: Int
    let create: (LargeTileParameters) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var parameters = LargeTileParameters(tiles: 2, seed: 1)
    @State private var session: ComposePreviewSession?
    @State private var preview: CGImage?
    @State private var error: String?
    @State private var working = false

    /// `maximumOutput` caps the large tile's size (the iPhone app passes 4096 to stay within its memory).
    public init(bundle: URL, maximumOutput: Int = 8192, create: @escaping (LargeTileParameters) async throws -> Void) {
        self.bundle = bundle
        self.maximumOutput = maximumOutput
        self.create = create
    }

    private var outputSize: Int? {
        session.flatMap { parameters.outputSize(forSource: $0.size) }.flatMap { $0 <= maximumOutput ? $0 : nil }
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    ComparePreview(before: session?.albedo, after: preview, beforeTitle: "Tile", afterTitle: "Large tile",
                                   busy: session != nil && preview == nil && error == nil && outputSize.map { $0 <= 4096 } == true,
                                   placeholder: outputSize.map { $0 > 4096 } == true
                                       ? String(localized: "No live preview above 4096 px; the tile is made when you create it.") : nil)
                }
                Section {
                    Picker("Size", selection: $parameters.tiles) {
                        Text("2 × 2").tag(UInt32(2))
                        Text("4 × 4").tag(UInt32(4))
                    }
                    .pickerStyle(.segmented)
                    if session != nil {
                        LabeledContent("Output") {
                            if let outputSize {
                                Text("\(outputSize) × \(outputSize) px").monospacedDigit()
                            } else {
                                Label("Over \(maximumOutput) px; choose 2 × 2", systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(MLTheme.Palette.warning)
                            }
                        }
                        .accessibilityValue(outputSize.map { "\($0) pixels" } ?? "too large")
                    }
                    HStack {
                        LabeledContent("Seed") {
                            TextField("Seed", value: $parameters.seed, format: .number.grouping(.never))
                                .monospacedDigit()
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                        }
                        Button {
                            parameters.seed = UInt32.random(in: 1...9_999)
                        } label: {
                            Label("New Seed", systemImage: "dice").labelStyle(.iconOnly)
                        }
                        .help("Draw a different arrangement")
                    }
                    ParameterRow(title: String(localized: "Patch size"), value: $parameters.patch,
                                 range: LargeTileParameters.patchRange, digits: 2, baseline: LargeTileParameters().patch,
                                 help: String(localized: "Size of the copied patches, as a fraction of the source tile."))
                    ParameterRow(title: String(localized: "Sharpness"), value: $parameters.sharpness,
                                 range: LargeTileParameters.sharpnessRange, digits: 1, baseline: LargeTileParameters().sharpness,
                                 help: String(localized: "Higher keeps each patch crisper; lower blends them more."))
                } footer: {
                    Text("Builds a larger tile that does not repeat visibly from patches of this one. Regular patterns such as brick or tiles get scrambled; it suits stone, ground, rust and fabric.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error {
                    Section { ErrorRow(message: error) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Large Tile")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await run() }
                    } label: {
                        if working { ProgressView().controlSize(.small) } else { Text("Create Large Tile") }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(working || outputSize == nil)
                }
            }
        }
        .task { await load() }
        .task(id: parameters) { await refresh() }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 560, idealHeight: 660)
        #endif
    }

    private func load() async {
        do {
            let url = bundle
            session = try await Task.detached { try ComposePreviewSession(bundle: url) }.value
        } catch { self.error = error.localizedDescription }
    }

    private func refresh() async {
        guard let session else { return }
        preview = nil
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let p = parameters
        do {
            let image = try await Task.detached { try session.largeTile(p) }.value
            guard !Task.isCancelled else { return }
            preview = image
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func run() async {
        working = true
        defer { working = false }
        do {
            try await create(parameters)
            dismiss()
        } catch is CancellationError {
            // The host's folder panel was cancelled: stay in the sheet.
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Layers

/// A material the host can offer as the top layer; `resolve` stages it as a bundle (deriving it if needed).
public struct LayerCandidate: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let thumbnail: CGImage?
    public let resolve: @Sendable () async throws -> URL

    public init(id: String, title: String, thumbnail: CGImage?, resolve: @escaping @Sendable () async throws -> URL) {
        self.id = id
        self.title = title
        self.thumbnail = thumbnail
        self.resolve = resolve
    }
}

public struct LayerSheet: View {
    let base: URL
    let baseTitle: String
    let candidates: [LayerCandidate]
    let create: (_ top: URL, _ parameters: LayerParameters, _ maskImage: URL?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var parameters = LayerParameters(mask: .height)
    @State private var topID: String?
    @State private var topURL: URL?
    @State private var topTitle: String?
    @State private var maskImage: URL?
    @State private var session: LayerPreviewSession?
    @State private var weights: CGImage?
    @State private var baseAlbedo: CGImage?
    @State private var topAlbedo: CGImage?
    @State private var error: String?
    @State private var loading = false
    @State private var working = false
    @State private var choosingBundle = false
    @State private var choosingMask = false

    public init(base: URL, baseTitle: String, candidates: [LayerCandidate],
                create: @escaping (_ top: URL, _ parameters: LayerParameters, _ maskImage: URL?) async throws -> Void) {
        self.base = base
        self.baseTitle = baseTitle
        self.candidates = candidates
        self.create = create
    }

    private var ready: Bool { session != nil && (parameters.mask != .image || maskImage != nil) }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    LayerPreview(base: baseAlbedo, top: topAlbedo, weights: weights, busy: loading)
                    if let weights {
                        Text("The top layer covers about \(LayerPreviewSession.coverage(of: weights).formatted(.percent.precision(.fractionLength(0)))) of the tile.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Section("Layers") {
                    LabeledContent("Base", value: baseTitle)
                    Picker("Top", selection: Binding(get: { topID }, set: { id in
                        topID = id
                        if let candidate = candidates.first(where: { $0.id == id }) { Task { await choose(candidate) } }
                    })) {
                        Text("Choose…").tag(String?.none)
                        ForEach(candidates) { candidate in
                            Text(candidate.title).tag(Optional(candidate.id))
                        }
                        if let topURL, topID == "file" {
                            Text(topTitle ?? topURL.lastPathComponent).tag(Optional("file"))
                        }
                    }
                    Button("Choose a Material Bundle…") { choosingBundle = true }
                }
                Section("Mask") {
                    Picker("Mask", selection: Binding(get: { parameters.mask }, set: { mask in
                        var next = LayerParameters(mask: mask)
                        next.invert = parameters.invert
                        next.heightBlend = parameters.heightBlend
                        next.reorientedNormals = parameters.reorientedNormals
                        parameters = next
                    })) {
                        ForEach(LayerMask.allCases) { mask in
                            Label(mask.title, systemImage: mask.symbol).tag(mask)
                        }
                    }
                    Text(parameters.mask.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if parameters.mask == .image {
                        LabeledContent("Painted mask") {
                            Button(maskImage?.lastPathComponent ?? String(localized: "Choose…")) { choosingMask = true }
                        }
                    }
                    if parameters.mask != .image {
                        ParameterRow(title: String(localized: "Threshold"), value: $parameters.threshold,
                                     range: LayerParameters.thresholdRange, digits: 2, baseline: LayerParameters(mask: parameters.mask).threshold)
                    }
                    ParameterRow(title: String(localized: "Softness"), value: $parameters.softness,
                                 range: LayerParameters.softnessRange, digits: 2, baseline: LayerParameters(mask: parameters.mask).softness,
                                 help: String(localized: "Width of the transition; 0 is a hard edge."))
                    if parameters.mask == .noise {
                        ParameterRow(title: String(localized: "Scale"), value: $parameters.noiseScale,
                                     range: LayerParameters.noiseScaleRange, digits: 0, baseline: LayerParameters(mask: .noise).noiseScale,
                                     help: String(localized: "Noise cells per tile (whole numbers, so the mask tiles)."))
                        ParameterRow(title: String(localized: "Contrast"), value: $parameters.noiseContrast,
                                     range: LayerParameters.noiseContrastRange, digits: 1, baseline: LayerParameters(mask: .noise).noiseContrast)
                        HStack {
                            LabeledContent("Seed") {
                                TextField("Seed", value: $parameters.seed, format: .number.grouping(.never))
                                    .monospacedDigit().labelsHidden().multilineTextAlignment(.trailing)
                            }
                            Button {
                                parameters.seed = UInt32.random(in: 1...9_999)
                            } label: { Label("New Seed", systemImage: "dice").labelStyle(.iconOnly) }
                        }
                    }
                    Toggle("Invert", isOn: $parameters.invert)
                }
                Section {
                    ParameterRow(title: String(localized: "Height blend"), value: $parameters.heightBlend,
                                 range: LayerParameters.heightBlendRange, digits: 2, baseline: LayerParameters(mask: parameters.mask).heightBlend,
                                 help: String(localized: "Lets the higher layer win inside the transition, as moss sits on stones' tops. 0 uses the mask alone."))
                    Toggle("Blend normal maps", isOn: $parameters.reorientedNormals)
                        .help("Reoriented-normal blend of both normal maps instead of normals re-derived from the blended height.")
                } header: {
                    Text("Blend")
                }
                if let error {
                    Section { ErrorRow(message: error) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Layer Materials")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await run() }
                    } label: {
                        if working { ProgressView().controlSize(.small) } else { Text("Create Layered Material") }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(working || !ready)
                }
            }
            .fileImporter(isPresented: $choosingBundle, allowedContentTypes: [.folder, .package]) { result in
                guard case .success(let url) = result else { return }
                Task { await useBundle(url, title: url.deletingPathExtension().lastPathComponent, id: "file") }
            }
            .fileImporter(isPresented: $choosingMask, allowedContentTypes: [.image]) { result in
                if case .success(let url) = result { maskImage = url }
            }
        }
        .task {
            let url = base
            baseAlbedo = try? await Task.detached { try ComposePreviewSession(bundle: url).albedo }.value
        }
        .task(id: PreviewKey(parameters: parameters, top: topURL, mask: maskImage)) { await refresh() }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 600, idealHeight: 720)
        #endif
    }

    private struct PreviewKey: Equatable { let parameters: LayerParameters; let top: URL?; let mask: URL? }

    private func choose(_ candidate: LayerCandidate) async {
        loading = true
        do {
            let url = try await candidate.resolve()
            await useBundle(url, title: candidate.title, id: candidate.id)
        } catch {
            self.error = error.localizedDescription
            loading = false
        }
    }

    private func useBundle(_ url: URL, title: String, id: String) async {
        loading = true
        defer { loading = false }
        let base = base
        do {
            let opened = try await Task.detached { () -> (LayerPreviewSession, CGImage?) in
                (try LayerPreviewSession(base: base, top: url), try? ComposePreviewSession(bundle: url).albedo)
            }.value
            session = opened.0
            topAlbedo = opened.1
            topURL = url
            topTitle = title
            topID = id
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func refresh() async {
        guard let session else { return }
        if parameters.mask == .image && maskImage == nil { weights = nil; return }
        try? await Task.sleep(for: .milliseconds(80))
        guard !Task.isCancelled else { return }
        let p = parameters, mask = maskImage
        do {
            let image = try await Task.detached { try session.weights(p, maskImage: mask) }.value
            guard !Task.isCancelled else { return }
            weights = image
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func run() async {
        guard let topURL else { return }
        working = true
        defer { working = false }
        do {
            try await create(topURL, parameters, parameters.mask == .image ? maskImage : nil)
            dismiss()
        } catch is CancellationError {
            // The host's folder panel was cancelled: stay in the sheet.
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Shared pieces

/// Before and after images side by side, with titles.
struct ComparePreview: View {
    let before: CGImage?
    let after: CGImage?
    let beforeTitle: LocalizedStringKey
    let afterTitle: LocalizedStringKey
    var busy = false
    var placeholder: String? = nil

    var body: some View {
        HStack(spacing: MLTheme.Spacing.s) {
            tile(before, title: beforeTitle, busy: false, placeholder: nil)
            Image(systemName: "arrow.right")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            tile(after, title: afterTitle, busy: busy, placeholder: placeholder)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, MLTheme.Spacing.xxs)
    }

    private func tile(_ image: CGImage?, title: LocalizedStringKey, busy: Bool, placeholder: String?) -> some View {
        VStack(spacing: MLTheme.Spacing.xxs) {
            ZStack {
                RoundedRectangle(cornerRadius: MLTheme.Radius.card, style: .continuous)
                    .fill(MLTheme.Palette.canvasWash)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: MLTheme.Radius.card, style: .continuous))
                        .transition(.opacity)
                } else if busy {
                    ProgressView()
                } else if let placeholder {
                    Text(placeholder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(MLTheme.Spacing.s)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: MLTheme.Size.layerPreview)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .animation(MLTheme.Motion.reveal, value: image == nil)
    }
}

/// Base, top and the mask that decides between them.
struct LayerPreview: View {
    let base: CGImage?
    let top: CGImage?
    let weights: CGImage?
    let busy: Bool

    var body: some View {
        HStack(spacing: MLTheme.Spacing.s) {
            swatch(base, title: "Base", placeholder: nil)
            swatch(top, title: "Top", placeholder: "Choose below")
            swatch(weights, title: "Mask", busy: busy, placeholder: top == nil ? "Needs a top layer" : nil)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, MLTheme.Spacing.xxs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Layer preview: base, top and mask")
    }

    private func swatch(_ image: CGImage?, title: LocalizedStringKey, busy: Bool = false,
                        placeholder: LocalizedStringKey?) -> some View {
        VStack(spacing: MLTheme.Spacing.xxs) {
            ZStack {
                RoundedRectangle(cornerRadius: MLTheme.Radius.thumbnail, style: .continuous)
                    .fill(MLTheme.Palette.canvasWash)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: MLTheme.Radius.thumbnail, style: .continuous))
                } else if busy {
                    ProgressView().controlSize(.small)
                } else if let placeholder {
                    VStack(spacing: MLTheme.Spacing.xxs) {
                        Image(systemName: "square.dashed")
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                        Text(placeholder)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(MLTheme.Spacing.xs)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: MLTheme.Size.layerSwatch)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// An error in a sheet: what happened, in a row that reads as an error without relying on colour alone.
struct ErrorRow: View {
    let message: String
    var body: some View {
        Label {
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(MLTheme.Palette.warning)
        }
        .accessibilityLabel("Error: \(message)")
    }
}
