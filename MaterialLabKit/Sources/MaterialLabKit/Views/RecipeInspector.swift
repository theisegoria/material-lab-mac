// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import SwiftUI

// The recipe inspector, as sections a host composes inside its own `Form` (between them it can put rows for files only
// it can pick, such as relief masks or authored maps), or as one `RecipeInspector` for simple hosts. Every view takes a
// binding to the recipe and the baseline it is compared with (the material's or prior's defaults), never a model
// singleton.

/// The whole recipe in a grouped form: Relief, Surface, Lighting & Tiling and Export conventions.
public struct RecipeInspector: View {
    @Binding var recipe: MaterialRecipe
    let baseline: MaterialRecipe
    @Binding var advanced: Bool

    public init(recipe: Binding<MaterialRecipe>, baseline: MaterialRecipe, advanced: Binding<Bool>) {
        _recipe = recipe
        self.baseline = baseline
        _advanced = advanced
    }

    public var body: some View {
        Form {
            Section {
                Picker("Relief prior", selection: Binding(
                    get: { recipe.preset },
                    set: { preset in
                        // A new prior starts from its defaults; per-source inputs stay.
                        var next = MaterialEngine.defaultRecipe(for: preset)
                        next.takeSideInputs(from: recipe)
                        withAnimation(MLTheme.Motion.state) { recipe = next }
                    }
                )) {
                    ForEach(MaterialPreset.allCases) { preset in
                        Label(preset.title, systemImage: preset.symbol).tag(preset)
                    }
                }
                Toggle("Show all parameters", isOn: $advanced.animation(MLTheme.Motion.state))
            }
            ReliefSection(recipe: $recipe, baseline: baseline, isExpanded: $advanced)
            SurfaceSection(recipe: $recipe, baseline: baseline, isExpanded: $advanced)
            LightingTilingSection(recipe: $recipe, baseline: baseline, isExpanded: $advanced)
            ExportConventionSection(recipe: $recipe)
        }
        .formStyle(.grouped)
        .accessibilityLabel("Material recipe inspector")
    }
}

/// Height, polarity and (advanced) normal strength, tile size, mid-scale relief or surface unevenness. `accessory`
/// appears after the advanced group (the Mac app puts its relief mask and learned-geometry rows there).
public struct ReliefSection<Accessory: View>: View {
    @Binding var recipe: MaterialRecipe
    let baseline: MaterialRecipe
    @Binding var isExpanded: Bool
    let accessory: Accessory

    public init(recipe: Binding<MaterialRecipe>, baseline: MaterialRecipe, isExpanded: Binding<Bool>,
                @ViewBuilder accessory: () -> Accessory) {
        _recipe = recipe
        self.baseline = baseline
        _isExpanded = isExpanded
        self.accessory = accessory()
    }

    public var body: some View {
        Section {
            ParameterRow(title: String(localized: "Height strength"), value: $recipe.heightStrength,
                         range: MaterialRecipe.Range.heightStrength, digits: 2, baseline: baseline.heightStrength,
                         help: String(localized: "Amplitude of the estimated relief."))
            Picker("Bright details", selection: $recipe.heightPolarity) {
                Text("Raised").tag(Int32(1))
                Text("Recessed").tag(Int32(-1))
            }
            .pickerStyle(.segmented)
            AdvancedGroup(isExpanded: $isExpanded) {
                ParameterRow(title: String(localized: "Normal strength"), value: $recipe.normalStrength,
                             range: MaterialRecipe.Range.normalStrength, digits: 2, baseline: baseline.normalStrength,
                             sliderRange: 0...4,
                             help: String(localized: "Multiplies the tangent normal gradient; 1 is neutral. Type up to 16."))
                ParameterRow(title: String(localized: "Tile size"), value: $recipe.tileMetres,
                             range: MaterialRecipe.Range.tileMetres, digits: 2, baseline: baseline.tileMetres,
                             sliderRange: 0...8, unit: "m",
                             help: String(localized: "Real width of the tile in metres, so relief is sized physically. 0 means unknown (treated as 1 m). Type up to 64."))
                if recipe.preset == .flat {
                    ParameterRow(title: String(localized: "Surface unevenness"), value: $recipe.substrateRelief,
                                 range: MaterialRecipe.Range.unit, digits: 2, baseline: baseline.substrateRelief,
                                 help: String(localized: "Adds the fine unevenness of a painted or coated surface. Flat prior only; off with learned geometry."))
                } else {
                    ParameterRow(title: String(localized: "Mid-scale relief"), value: $recipe.midReliefShare,
                                 range: MaterialRecipe.Range.midReliefShare, digits: 2, baseline: baseline.midReliefShare,
                                 help: String(localized: "Minimum share of the relief carried by 4–30 mm features (seams, chips, fasteners), so it still reads from a few metres away. 0 turns the floor off."))
                }
            }
            accessory
        } header: {
            SectionHeader(title: String(localized: "Relief"), symbol: "mountain.2",
                          modified: recipe.differs(from: baseline, in: Self.keys) || recipe.heightPolarity != baseline.heightPolarity) {
                recipe.reset(Self.keys, to: baseline) { $0.heightPolarity = baseline.heightPolarity }
            }
        }
    }

    static var keys: [WritableKeyPath<MaterialRecipe, Float>] {
        [\.heightStrength, \.normalStrength, \.tileMetres, \.midReliefShare, \.substrateRelief]
    }
}

public extension ReliefSection where Accessory == EmptyView {
    init(recipe: Binding<MaterialRecipe>, baseline: MaterialRecipe, isExpanded: Binding<Bool>) {
        self.init(recipe: recipe, baseline: baseline, isExpanded: isExpanded) { EmptyView() }
    }
}

/// Roughness, its variation and colour limit, delighting and assigned metalness.
public struct SurfaceSection: View {
    @Binding var recipe: MaterialRecipe
    let baseline: MaterialRecipe
    @Binding var isExpanded: Bool
    let hasGuide: Bool

    public init(recipe: Binding<MaterialRecipe>, baseline: MaterialRecipe, isExpanded: Binding<Bool>,
                hasGuide: Bool = false) {
        _recipe = recipe
        self.baseline = baseline
        _isExpanded = isExpanded
        self.hasGuide = hasGuide
    }

    public var body: some View {
        Section {
            ParameterRow(title: String(localized: "Roughness"), value: $recipe.roughnessBase,
                         range: MaterialRecipe.Range.roughness, digits: 2, baseline: baseline.roughnessBase,
                         help: String(localized: "Perceptual roughness prior: 0 glossy, 1 matte."))
            AdvancedGroup(isExpanded: $isExpanded) {
                ParameterRow(title: String(localized: "Roughness variation"), value: $recipe.roughnessVariation,
                             range: MaterialRecipe.Range.roughness, digits: 2, baseline: baseline.roughnessVariation,
                             help: String(localized: "Restrained height-driven variation."))
                ParameterRow(title: String(localized: "Follow colour"), value: $recipe.roughnessAlbedoLimit,
                             range: MaterialRecipe.Range.unit, digits: 2, baseline: baseline.roughnessAlbedoLimit,
                             help: String(localized: "How far roughness may follow the albedo's brightness. Lower values stop dark paint reading as rough; 1 removes the limit."))
                NativeDetailRow(recipe: $recipe, baseline: baseline)
                Group {
                    ParameterRow(title: String(localized: "Learned Form"), value: $recipe.learnedFormAmplitude,
                                 range: MaterialRecipe.Range.learnedFormAmplitude, digits: 2,
                                 baseline: baseline.learnedFormAmplitude)
                    ParameterRow(title: String(localized: "Remove Baked Lighting"), value: $recipe.bakedLightRemoval,
                                 range: MaterialRecipe.Range.bakedLightRemoval, digits: 2,
                                 baseline: baseline.bakedLightRemoval)
                }
                .disabled(!hasGuide)
                if !hasGuide {
                    Text(String(localized: "Enable a geometry guide to adjust learned form and baked lighting."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ParameterRow(title: String(localized: "Detail Evenness"), value: $recipe.detailEvenness,
                             range: MaterialRecipe.Range.detailEvenness, digits: 2, baseline: baseline.detailEvenness)
            }
            ParameterRow(title: String(localized: "Even Out Lighting"), value: $recipe.albedoEqualize,
                         range: MaterialRecipe.Range.albedoEqualize, digits: 2, baseline: baseline.albedoEqualize,
                         help: String(localized: "Flattens low-frequency shading in the albedo (delighting)."))
            Toggle("Assign metalness", isOn: $recipe.assignedMetalnessEnabled.animation(MLTheme.Motion.quick))
            if recipe.assignedMetalnessEnabled {
                ParameterRow(title: String(localized: "Metalness"), value: $recipe.assignedMetalness,
                             range: MaterialRecipe.Range.metalness, digits: 2, baseline: baseline.assignedMetalness,
                             help: String(localized: "An artist decision, never inferred from color."))
            }
        } header: {
            SectionHeader(title: String(localized: "Surface"), symbol: "circle.lefthalf.filled",
                          modified: recipe.differs(from: baseline, in: Self.keys) ||
                              recipe.assignedMetalnessEnabled != baseline.assignedMetalnessEnabled ||
                              recipe.nativeDetail != baseline.nativeDetail) {
                recipe.reset(Self.keys, to: baseline) {
                    $0.assignedMetalnessEnabled = baseline.assignedMetalnessEnabled
                    $0.nativeDetail = baseline.nativeDetail
                }
            }
        }
    }

    static var keys: [WritableKeyPath<MaterialRecipe, Float>] {
        [\.roughnessBase, \.roughnessVariation, \.roughnessAlbedoLimit, \.albedoEqualize, \.assignedMetalness,
         \.learnedFormAmplitude, \.bakedLightRemoval, \.detailEvenness]
    }
}

/// Roughness micro-contrast at the map's own resolution (algorithm 1.7.0, docs/DERIVATION.md "Native detail").
/// Automatic turns it on for 4096 and 8192 exports only; the 1024 live preview never changes, because the core leaves
/// it inert at 1024 and below.
public struct NativeDetailRow: View {
    @Binding var recipe: MaterialRecipe
    let baseline: MaterialRecipe

    public init(recipe: Binding<MaterialRecipe>, baseline: MaterialRecipe) {
        _recipe = recipe
        self.baseline = baseline
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: MLTheme.Spacing.xs) {
            Toggle(isOn: Binding(
                get: { recipe.nativeDetail == nil },
                set: { automatic in
                    withAnimation(MLTheme.Motion.quick) {
                        recipe.nativeDetail = automatic ? nil : MaterialRecipe.automaticNativeDetail
                    }
                }
            )) {
                Text("Native detail: automatic")
            }
            .help(String(localized: "Automatic adds native roughness detail (0.6) to 4K and 8K exports and leaves smaller sizes unchanged."))
            if recipe.nativeDetail != nil {
                ParameterRow(title: String(localized: "Native detail"),
                             value: Binding(get: { recipe.nativeDetail ?? MaterialRecipe.automaticNativeDetail },
                                            set: { recipe.nativeDetail = $0 }),
                             range: MaterialRecipe.Range.unit, digits: 2,
                             baseline: baseline.nativeDetail ?? MaterialRecipe.automaticNativeDetail,
                             help: String(localized: "Roughness micro-contrast measured at the export's own resolution, for 4K and 8K maps."))
            }
            Text("Large exports otherwise carry no roughness detail finer than a 1K map. Adds micro-contrast at the export's own resolution; no effect at 1024 or below.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Native detail"))
    }
}

/// AO, bent normals and edge wrapping (advanced), then albedo repair and Make tileable. With `showingTiles`, a button
/// switches the host's canvas to a 3 x 3 tiling (the Mac app binds it to its canvas mode).
public struct LightingTilingSection: View {
    @Binding var recipe: MaterialRecipe
    let baseline: MaterialRecipe
    @Binding var isExpanded: Bool
    var showingTiles: Binding<Bool>?

    public init(recipe: Binding<MaterialRecipe>, baseline: MaterialRecipe, isExpanded: Binding<Bool>,
                showingTiles: Binding<Bool>? = nil) {
        _recipe = recipe
        self.baseline = baseline
        _isExpanded = isExpanded
        self.showingTiles = showingTiles
    }

    public var body: some View {
        Section {
            AdvancedGroup(isExpanded: $isExpanded) {
                ParameterRow(title: String(localized: "AO radius"), value: $recipe.aoRadiusPixels,
                             range: MaterialRecipe.Range.aoRadius, digits: 0, baseline: baseline.aoRadiusPixels, unit: "px",
                             help: String(localized: "Horizon search radius in source pixels."))
                ParameterRow(title: String(localized: "AO depth"), value: $recipe.aoStrength,
                             range: MaterialRecipe.Range.aoStrength, digits: 2, baseline: baseline.aoStrength,
                             help: String(localized: "Relief exaggeration seen by the occlusion search; 0 disables AO."))
                Toggle("Bent normal map", isOn: $recipe.bentNormalEnabled)
                Toggle("Wrap filters at edges", isOn: $recipe.tileWrap)
                    .help(recipe.albedoRepair == .off
                          ? "Treat the image as tiling when filtering and sampling occlusion."
                          : "Always on while Repair albedo is on: a repaired albedo tiles.")
                    .disabled(recipe.albedoRepair != .off)
            }
            TilingRows(recipe: $recipe, showingTiles: showingTiles)
        } header: {
            SectionHeader(title: String(localized: "Lighting & Tiling"), symbol: "square.grid.3x3.topleft.filled",
                          modified: recipe.differs(from: baseline, in: Self.keys) ||
                              recipe.albedoRepair != baseline.albedoRepair ||
                              recipe.bentNormalEnabled != baseline.bentNormalEnabled) {
                recipe.reset(Self.keys, to: baseline) {
                    $0.albedoRepair = baseline.albedoRepair
                    $0.bentNormalEnabled = baseline.bentNormalEnabled
                }
            }
        }
    }

    static var keys: [WritableKeyPath<MaterialRecipe, Float>] { [\.aoRadiusPixels, \.aoStrength, \.seamlessBlend] }
}

/// Albedo repair, Make tileable and its method.
public struct TilingRows: View {
    @Binding var recipe: MaterialRecipe
    var showingTiles: Binding<Bool>?

    public init(recipe: Binding<MaterialRecipe>, showingTiles: Binding<Bool>? = nil) {
        _recipe = recipe
        self.showingTiles = showingTiles
    }

    private var repairing: Bool { recipe.albedoRepair != .off }
    private var enabled: Bool { recipe.seamlessBlend > 0 && !repairing }

    public var body: some View {
        VStack(alignment: .leading, spacing: MLTheme.Spacing.xs) {
            Picker("Repair albedo", selection: $recipe.albedoRepair) {
                ForEach(AlbedoRepair.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .help("Rebuild the albedo itself so it tiles on both axes. The repaired albedo feeds every derived map and learned geometry.")
            .onChange(of: recipe.albedoRepair) { _, mode in
                guard mode != .off else { return }
                recipe.tileWrap = true
                if let showingTiles { withAnimation(MLTheme.Motion.state) { showingTiles.wrappedValue = true } }
            }
            if repairing {
                Text(recipe.albedoRepair.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ParameterRow(title: repairing ? String(localized: "Repair band") : String(localized: "Make tileable"),
                         value: $recipe.seamlessBlend, range: MaterialRecipe.Range.seamlessBlend, digits: 2,
                         help: repairing
                            ? String(localized: "Band per edge used by the repair, as a fraction of the image. 0 uses the default 0.12.")
                            : String(localized: "Width of the edge band, per edge, as a fraction of the image. 0 leaves the edges untouched."))
            Picker("Method", selection: $recipe.seamlessMode) {
                ForEach(SeamlessMode.allCases) { mode in
                    Text(mode.title).tag(mode).help(mode.explanation)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)
            .disabled(!enabled)
            .accessibilityLabel("Tiling method")
            HStack(alignment: .firstTextBaseline, spacing: MLTheme.Spacing.xs) {
                Text(repairing ? "Repair chooses its own method; the result is shown in Tiling Quality."
                     : enabled ? recipe.seamlessMode.explanation : "Raise Make tileable to choose a method.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: MLTheme.Spacing.xxs)
                if let showingTiles {
                    Button {
                        withAnimation(MLTheme.Motion.state) { showingTiles.wrappedValue.toggle() }
                    } label: {
                        Label(showingTiles.wrappedValue ? "Single" : "Preview Tiling",
                              systemImage: showingTiles.wrappedValue ? "square" : "square.grid.3x3")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(showingTiles.wrappedValue ? "Back to the single map view" : "Show the map repeated 3 × 3 to check the seams")
                }
            }
        }
        .animation(MLTheme.Motion.quick, value: enabled)
        .animation(MLTheme.Motion.quick, value: repairing)
    }
}

/// The normal-map convention: OpenGL (+Y) or DirectX (−Y).
public struct ExportConventionSection: View {
    @Binding var recipe: MaterialRecipe

    public init(recipe: Binding<MaterialRecipe>) { _recipe = recipe }

    public var body: some View {
        Section {
            NormalConventionPicker(recipe: $recipe)
        } header: {
            SectionHeader(title: String(localized: "Export"), symbol: "square.and.arrow.up", modified: false)
        } footer: {
            Text("OpenGL (+Y, green up) suits glTF, Blender and Unity; DirectX (−Y) suits Unreal.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

public struct NormalConventionPicker: View {
    @Binding var recipe: MaterialRecipe

    public init(recipe: Binding<MaterialRecipe>) { _recipe = recipe }

    public var body: some View {
        Picker("Normal convention", selection: Binding(
            get: { recipe.normalYDown ? NormalConvention.directX : .openGL },
            set: { recipe.normalYDown = $0 == .directX }
        )) {
            ForEach(NormalConvention.allCases) { convention in
                Text(convention.title).tag(convention)
            }
        }
    }
}

// MARK: - Rows

/// A section title with its symbol, a dot when any value in it differs from the material's defaults, and a reset
/// button for the section's values.
public struct SectionHeader: View {
    let title: String
    var symbol: String?
    let modified: Bool
    var reset: (() -> Void)?

    public init(title: String, symbol: String? = nil, modified: Bool, reset: (() -> Void)? = nil) {
        self.title = title
        self.symbol = symbol
        self.modified = modified
        self.reset = reset
    }

    public var body: some View {
        HStack(spacing: MLTheme.Spacing.xs) {
            if let symbol {
                Image(systemName: symbol)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .frame(width: MLTheme.Spacing.m)
                    .accessibilityHidden(true)
            }
            Text(title)
            if modified {
                Circle().fill(.tint).frame(width: MLTheme.Size.modifiedDot, height: MLTheme.Size.modifiedDot)
                    .accessibilityLabel("Modified")
                    .help("Changed from the material's defaults")
            }
            Spacer(minLength: MLTheme.Spacing.xxs)
            if modified, let reset {
                Button("Reset") { withAnimation(MLTheme.Motion.state) { reset() } }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Reset this section to the material's defaults")
                    .accessibilityLabel("Reset \(title)")
            }
        }
        .frame(minHeight: 18)
    }
}

/// Parameters most materials leave alone, folded under a disclosure.
public struct AdvancedGroup<Content: View>: View {
    @Binding var isExpanded: Bool
    let content: Content

    public init(isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content) {
        _isExpanded = isExpanded
        self.content = content()
    }

    public var body: some View {
        DisclosureGroup(isExpanded: $isExpanded.animation(MLTheme.Motion.state)) {
            VStack(alignment: .leading, spacing: MLTheme.Spacing.s) {
                content
            }
            .padding(.top, MLTheme.Spacing.xxs)
        } label: {
            Text("Advanced")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// Slider plus an editable numeric field; values are clamped to the core's accepted range. With a baseline, a dot
/// marks a changed value, and the reset button or a double-click on the name restores it.
public struct ParameterRow: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var digits: Int
    var baseline: Float?
    var sliderRange: ClosedRange<Float>?
    var unit: String?
    var help: String?

    public init(title: String, value: Binding<Float>, range: ClosedRange<Float>, digits: Int = 2, baseline: Float? = nil,
                sliderRange: ClosedRange<Float>? = nil, unit: String? = nil, help: String? = nil) {
        self.title = title
        _value = value
        self.range = range
        self.digits = digits
        self.baseline = baseline
        self.sliderRange = sliderRange
        self.unit = unit
        self.help = help
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: MLTheme.Spacing.xxs) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: MLTheme.Spacing.xxs) {
                    Text(title)
                    if isModified {
                        Circle().fill(.tint).frame(width: MLTheme.Size.modifiedDot - 1, height: MLTheme.Size.modifiedDot - 1)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { if let baseline { value = baseline } }
                .accessibilityAction(named: "Reset to default") { if let baseline { value = baseline } }
                Spacer()
                if isModified, let baseline {
                    Button {
                        withAnimation(MLTheme.Motion.quick) { value = baseline }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Reset to \(baseline.formatted(.number.precision(.fractionLength(digits))))")
                    .accessibilityLabel("Reset \(title)")
                    .transition(.opacity)
                }
                TextField(
                    title,
                    value: Binding(
                        get: { Double(value) },
                        set: { value = min(range.upperBound, max(range.lowerBound, Float($0))) }
                    ),
                    format: .number.precision(.fractionLength(digits))
                )
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: MLTheme.Size.numericField)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
                if let unit {
                    Text(unit).font(.caption).foregroundStyle(.secondary)
                }
            }
            Slider(
                value: Binding(
                    get: { min(slider.upperBound, max(slider.lowerBound, value)) },
                    set: { value = $0 }
                ),
                in: slider
            )
            .labelsHidden()
            .frame(maxWidth: .infinity)
            .controlSize(.small)
            .accessibilityLabel(title)
            .accessibilityValue(value.formatted(.number.precision(.fractionLength(digits))) + (unit.map { " \($0)" } ?? ""))
        }
        .help((help ?? title) + (baseline == nil ? "" : String(localized: " Double-click the name to reset.")))
        .animation(MLTheme.Motion.quick, value: isModified)
    }

    private var isModified: Bool { baseline.map { abs($0 - value) > 1e-4 } ?? false }
    private var slider: ClosedRange<Float> { sliderRange ?? range }
}

// MARK: - Recipe comparison helpers

public extension MaterialRecipe {
    /// Whether any of these values differs from `baseline` (by more than 1e-4).
    func differs(from baseline: MaterialRecipe, in keys: [WritableKeyPath<MaterialRecipe, Float>]) -> Bool {
        keys.contains { abs(self[keyPath: $0] - baseline[keyPath: $0]) > 1e-4 }
    }

    /// Restores these values (and whatever `also` sets) from `baseline`.
    mutating func reset(_ keys: [WritableKeyPath<MaterialRecipe, Float>], to baseline: MaterialRecipe,
                        also: (inout MaterialRecipe) -> Void = { _ in }) {
        for key in keys { self[keyPath: key] = baseline[keyPath: key] }
        also(&self)
    }
}
