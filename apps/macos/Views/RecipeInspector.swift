import MaterialLabKit
import SwiftUI

struct SourceRecipeInspector: View {
    @Bindable var store: MaterialLabStore
    let source: MaterialSource
    /// Basic shows the controls most materials need; Advanced shows every parameter.
    @AppStorage("materialLab.inspectorAdvanced") private var advanced = false
    /// Advanced groups the user opened while in Basic mode (comma-separated group IDs).
    @AppStorage("materialLab.inspectorExpanded") private var expandedGroups = ""

    private var base: MaterialRecipe { store.baselineRecipe }
    private var hasGuide: Bool {
        store.learned.isInstalled && store.recipe.guideNormalWeight > 0 && !store.recipe.hasAuthoredGeometry
    }

    var body: some View {
        Form {
            Section {
                header
                Picker("Controls", selection: Binding(
                    get: { advanced },
                    set: { advanced = $0; if !$0 { expandedGroups = "" } }
                )) {
                    Text("Basic").tag(false)
                    Text("Advanced").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Basic shows the controls most materials need; Advanced shows every parameter.")
                if let suggestion = store.presetSuggestion {
                    PresetSuggestionCallout(suggestion: suggestion,
                                            accept: { withAnimation(MLTheme.Motion.state) { store.acceptPresetSuggestion() } },
                                            dismiss: { withAnimation(MLTheme.Motion.state) { store.dismissPresetSuggestion() } })
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if store.showsFlatReliefHint {
                    FlatReliefHint(store: store)
                        .transition(.opacity)
                }
                LabeledContent("Material") {
                    Menu {
                        LibraryPresetMenuItems(store: store)
                    } label: {
                        Label(LibraryPreset.named(store.recipe.materialPreset)?.title ?? "Choose…",
                              systemImage: LibraryPreset.named(store.recipe.materialPreset)?.symbol ?? "square.stack.3d.up")
                    }
                    .menuStyle(.button)
                    .fixedSize()
                    .accessibilityIdentifier("material-preset-menu")
                    .popoverTip(MaterialMenuTip(), arrowEdge: .leading)
                    .help("Start from a tuned material: brick, concrete, wood, metal and more")
                }
                Picker("Relief prior", selection: Binding(
                    get: { store.recipe.preset },
                    set: { store.choosePreset($0) }
                )) {
                    ForEach(MaterialPreset.allCases) { preset in
                        Label(preset.title, systemImage: preset.symbol).tag(preset)
                    }
                }
                SavedRecipesRow(store: store)
                Toggle("Live update", isOn: $store.autoDerive)
                    .help("Re-derive automatically ~150 ms after each change (⌥⌘R)")
            } footer: {
                Text("A material sets the relief prior plus tuned relief, roughness and AO. Flat is the safe default for painted or unknown surfaces.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ReliefSection(recipe: $store.recipe, baseline: base, isExpanded: expanded("relief")) {
                AttachmentRow(
                    title: String(localized: "Relief mask"),
                    systemImage: "circle.lefthalf.striped.horizontal",
                    url: store.recipe.reliefMaskURL,
                    choose: { store.showReliefImporter = true },
                    clear: { store.recipe.reliefMaskURL = nil },
                    help: String(localized: "Grayscale mask: black flattens inferred relief, white keeps it.")
                )
                LearnedGeometryRow(store: store, learned: store.learned)
            }

            Section {
                Toggle("Hand-made albedo", isOn: $store.recipe.authoredAlbedo)
                    .help("The source is painted or drawn, not photographed. It is recorded as authored; leave Even Out Lighting and Repair albedo off to keep it untouched.")
                AttachmentRow(
                    title: String(localized: "Height map"),
                    systemImage: "mountain.2",
                    url: store.recipe.heightOverrideURL,
                    choose: { store.showHeightImporter = true },
                    clear: { store.recipe.heightOverrideURL = nil },
                    help: String(localized: "A 16-bit grayscale height map replaces the estimate.")
                )
                ForEach(AuthoredSlot.allCases) { slot in
                    AttachmentRow(
                        title: slot.title,
                        systemImage: slot.symbol,
                        url: slot.url(in: store.recipe),
                        choose: { store.authoredImporter = slot },
                        clear: { slot.set(nil, in: &store.recipe) },
                        help: slot.help
                    )
                    if slot == .normal, store.recipe.normalMapURL != nil {
                        Toggle("DirectX normal map (green down)", isOn: $store.recipe.normalMapDirectX)
                            .controlSize(.small)
                    }
                }
            } header: {
                SectionHeader(title: String(localized: "Your maps"), symbol: "photo.stack", modified: false)
            } footer: {
                Text("Bring your own artwork: anything you add replaces the estimate, and the bundle records it as authored.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SurfaceSection(recipe: $store.recipe, baseline: base, isExpanded: expanded("surface"), hasGuide: hasGuide)

            LightingTilingSection(recipe: $store.recipe, baseline: base, isExpanded: expanded("lighting"),
                                  showingTiles: Binding(get: { store.canvasMode == .tile },
                                                        set: { store.canvasMode = $0 ? .tile : .map }))

            Section {
                NormalConventionPicker(recipe: $store.recipe)
                Toggle("Include unreviewed in batch", isOn: $store.includeUnreviewedBatch)
                Button(store.eligibleBatchSources.count == 1
                       ? "Batch Export 1 Source…"
                       : "Batch Export \(store.eligibleBatchSources.count) Sources…") {
                    store.batchDeriveVisible()
                }
                .disabled(store.isBatching || store.eligibleBatchSources.isEmpty)
            } header: {
                SectionHeader(title: String(localized: "Export"), symbol: "square.and.arrow.up", modified: false)
            } footer: {
                Text("OpenGL (+Y, green up) suits glTF, Blender and Unity; DirectX (−Y) suits Unreal. Batch applies this recipe to eligible sources in the sidebar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .accessibilityLabel("Material recipe inspector")
    }

    /// An advanced group is open in Advanced mode, or when the user opened it in Basic mode. Collapsing one in
    /// Advanced mode switches to Basic with the other groups left open.
    private func expanded(_ id: String) -> Binding<Bool> {
        Binding(
            get: { advanced || openGroups.contains(id) },
            set: { open in
                var groups = openGroups
                if open {
                    groups.insert(id)
                } else if advanced {
                    advanced = false
                    groups = Set(Self.advancedGroupIDs).subtracting([id])
                } else {
                    groups.remove(id)
                }
                expandedGroups = groups.sorted().joined(separator: ",")
            }
        )
    }

    private static let advancedGroupIDs = ["relief", "surface", "lighting"]

    private var openGroups: Set<String> {
        Set(expandedGroups.split(separator: ",").map(String.init))
    }

    private var header: some View {
        HStack(spacing: 12) {
            SourceThumbnail(url: source.url, side: 44, cornerRadius: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.displayName)
                    .font(.headline)
                    .lineLimit(1)
                Button("Edit Labels…") { store.editMetadata(for: source) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
            Spacer(minLength: 0)
            Button {
                store.resetRecipe()
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.borderless)
            .help("Reset all values to the preset defaults")
            .accessibilityLabel("Reset recipe")
        }
        .padding(.vertical, 2)
    }
}




/// Every library preset by category, with the current one checked (the Material menu and the flat-relief fix).
private struct LibraryPresetMenuItems: View {
    let store: MaterialLabStore

    var body: some View {
        ForEach(LibraryPreset.byCategory, id: \.category) { group in
            Section(group.category) {
                ForEach(group.presets) { preset in
                    Button {
                        store.chooseLibraryPreset(preset)
                    } label: {
                        if store.recipe.materialPreset == preset.id {
                            Label(preset.title, systemImage: "checkmark")
                        } else {
                            Text(preset.title)
                        }
                    }
                }
            }
        }
    }
}

/// "Looks like brick: use the Red brick preset?" Applied only when the user accepts; dismissing it is remembered.
private struct PresetSuggestionCallout: View {
    let suggestion: PresetSuggestion
    let accept: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: MLTheme.Spacing.xs) {
            Image(systemName: suggestion.preset.symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: MLTheme.Spacing.l)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: MLTheme.Spacing.xs) {
                Text("Looks like \(suggestion.matchedWord): use the \(suggestion.preset.title) preset?")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: MLTheme.Spacing.xs) {
                    Button("Use \(suggestion.preset.title)", action: accept)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut("u", modifiers: [.command, .option])
                        .help("Apply the \(suggestion.preset.title) preset (⌥⌘U). Its relief, roughness and AO replace the flat defaults.")
                    Button("Not Now", action: dismiss)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help("Keep the current recipe and stop suggesting for this source")
                }
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss suggestion")
            .help("Dismiss")
        }
        .padding(MLTheme.Spacing.s)
        .background(MLTheme.Palette.accent.opacity(0.10), in: .rect(cornerRadius: MLTheme.Radius.thumbnail))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preset suggestion")
        .accessibilityIdentifier("preset-suggestion")
    }
}

/// The source derives on the flat prior with no material, so height, normal and AO came out constant.
private struct FlatReliefHint: View {
    let store: MaterialLabStore

    var body: some View {
        HStack(alignment: .top, spacing: MLTheme.Spacing.xs) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(MLTheme.Palette.warning)
                .frame(width: MLTheme.Spacing.l)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: MLTheme.Spacing.xs) {
                Text("No relief: height, normal and AO are blank")
                    .font(.callout.weight(.semibold))
                Text("The flat prior keeps painted and printed surfaces flat. For a photo of a real surface, choose a material.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Menu {
                    LibraryPresetMenuItems(store: store)
                } label: {
                    Label("Choose a Material", systemImage: "square.stack.3d.up")
                }
                .menuStyle(.button)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("flat-relief-fix")
            }
            Spacer(minLength: 0)
        }
        .padding(MLTheme.Spacing.s)
        .background(MLTheme.Palette.warning.opacity(0.10), in: .rect(cornerRadius: MLTheme.Radius.thumbnail))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("No relief hint")
    }
}

private struct AttachmentRow: View {
    let title: String
    let systemImage: String
    let url: URL?
    let choose: () -> Void
    let clear: () -> Void
    let help: String

    var body: some View {
        LabeledContent {
            if let url {
                HStack(spacing: 6) {
                    Text(url.lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button {
                        clear()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Remove \(title.lowercased())")
                }
            } else {
                Button("Choose…", action: choose)
                    .controlSize(.small)
            }
        } label: {
            Label(title, systemImage: systemImage)
        }
        .help(help)
    }
}

/// Blend of learned (MoGe-2) geometry over the analytic height estimate, with model status.
private struct LearnedGeometryRow: View {
    @Bindable var store: MaterialLabStore
    let learned: LearnedModelStore

    private var available: Bool { learned.isInstalled }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ParameterRow(
                title: String(localized: "Learned geometry"), value: $store.recipe.guideNormalWeight,
                range: MaterialRecipe.Range.guideNormalWeight, digits: 2,
                help: String(localized: "Weight of MoGe-2 learned geometry: large-scale form and which way the fine detail points. 0 analytic only; at 1 the fine grain still comes from the photo, oriented by the learned surface.")
            )
            // A recipe saved with learned geometry can still be turned down to 0 without a model.
            .disabled(!available && store.recipe.guideNormalWeight == 0)
            footnote
        }
        .animation(.easeOut(duration: 0.2), value: learned.isRunning)
        .animation(.easeOut(duration: 0.2), value: available)
    }

    @ViewBuilder
    private var footnote: some View {
        if !available {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.tertiary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(learned.status == .installing
                         ? "Installing the learned model…"
                         : "Off: Material Lab does not include the MoGe-2 model, because its weights are licensed for non-commercial use. Install your own copy to read mortar, grout and seams as recessed.")
                        .fixedSize(horizontal: false, vertical: true)
                    SettingsLink {
                        Text("Open Learned Geometry Settings…")
                    }
                    .buttonStyle(.link)
                    .foregroundStyle(.tint)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if let value = learned.inferenceProgress {
            HStack(spacing: 7) {
                ProgressView(value: Double(value))
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
                    .tint(.purple)
                Text(learnedProgressText(value))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .transition(.opacity)
            .accessibilityElement(children: .combine)
        } else if store.recipe.guideNormalWeight > 0 {
            Label {
                Text(caption)
            } icon: {
                Image(systemName: "sparkles").foregroundStyle(.purple.gradient)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .transition(.opacity)
        }
    }

    private func learnedProgressText(_ value: Float) -> String {
        guard let detail = learned.inferenceDetail, detail.passes > 0 else { return "Preparing learned model…" }
        if detail.coarse { return "Quick estimate…" }
        var text = "Refining · pass \(detail.pass) of \(detail.passes)"
        if let remaining = detail.remaining, detail.pass >= 2, remaining >= 0.5 {
            text += " · ~\(Int(remaining.rounded())) s"
        }
        return text
    }

    private var caption: String {
        let units = learned.cpuOnly ? "CPU" : "Neural Engine"
        if let seconds = learned.lastInferenceDuration {
            return "MoGe-2 · \(units) · \(Int((seconds * 1000).rounded())) ms, reused while editing"
        }
        return "MoGe-2 · \(units)"
    }
}

/// Apply, save and delete named recipes.
private struct SavedRecipesRow: View {
    @Bindable var store: MaterialLabStore
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        LabeledContent("Saved recipes") {
            Menu {
                if store.savedRecipes.isEmpty {
                    Text("No saved recipes yet")
                } else {
                    Section("Apply") {
                        ForEach(store.savedRecipes) { saved in
                            Button {
                                store.applySavedRecipe(saved)
                            } label: {
                                Label(saved.name, systemImage: saved.recipe.preset.symbol)
                            }
                        }
                    }
                    Menu("Delete", systemImage: "trash") {
                        ForEach(store.savedRecipes) { saved in
                            Button(saved.name, role: .destructive) { store.deleteSavedRecipe(saved) }
                        }
                    }
                }
                Divider()
                Button("Save Current Recipe…", systemImage: "square.and.arrow.down") {
                    name = ""
                    naming = true
                }
            } label: {
                Label(store.savedRecipes.isEmpty ? "None" : "\(store.savedRecipes.count)",
                      systemImage: "bookmark")
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .help("Apply a recipe you saved, or save this one to reuse on other sources")
        }
        .alert("Save Recipe", isPresented: $naming) {
            TextField("Name, e.g. Wet slate", text: $name)
            Button("Save") { store.saveCurrentRecipe(named: name) }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves every setting except this source's relief mask and height override. A recipe with the same name is replaced.")
        }
    }
}

/// Make tileable: edge-band width, seam method and a one-click jump to the 3×3 tile preview.
