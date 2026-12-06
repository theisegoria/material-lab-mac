import MaterialLabKit
import SwiftUI

/// File › Derive Folder…: pick a folder of photos or generated colour maps, how each gets its preset, the size and
/// formats, and where the bundles go. The list previews the preset every image will get before anything runs.
struct DeriveFolderSheet: View {
    @Bindable var store: MaterialLabStore
    @Environment(\.dismiss) private var dismiss

    @State private var input: URL?
    @State private var output: URL?
    @State private var images: [URL] = []
    @State private var modeKind: ModeKind = .suggest
    @State private var presetID = "concrete"
    @State private var fallbackID: String?
    @State private var size = 4096
    @State private var formats: Set<String> = []
    @State private var sendToNTS = false

    private enum ModeKind: Hashable { case suggest, preset, current }

    private var mode: MaterialLabStore.FolderPresetMode {
        switch modeKind {
        case .suggest: .suggest(fallback: fallbackID)
        case .preset: .preset(presetID)
        case .current: .currentRecipe
        }
    }

    private var plan: [MaterialLabStore.FolderPlanItem] { store.folderPlan(for: images, mode: mode) }

    private var canStart: Bool { input != nil && output != nil && !images.isEmpty && !store.isBatching && !store.isExporting }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: MLTheme.Spacing.xxs) {
                Text("Derive Folder")
                    .font(.title2.weight(.semibold))
                Text("One .pbrmaterial bundle for every photo or colour map in a folder, each with the preset that suits it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top], MLTheme.Spacing.l)
            .padding(.bottom, MLTheme.Spacing.s)

            Form {
                Section("Folders") {
                    folderRow(title: String(localized: "Images"), url: input, symbol: "photo.on.rectangle.angled",
                              detail: input == nil ? nil : String(localized: "\(images.count) images")) {
                        if let url = store.chooseFolder(title: String(localized: "Choose a Folder of Images"),
                                                        prompt: String(localized: "Choose"),
                                                        message: String(localized: "Photos or generated colour maps; subfolders are skipped.")) {
                            input = url
                            images = MaterialLabStore.folderImages(in: url)
                        }
                    }
                    folderRow(title: String(localized: "Save to"), url: output, symbol: "folder", detail: nil) {
                        output = store.chooseFolder(title: String(localized: "Choose an Export Folder"),
                                                    prompt: String(localized: "Export Here"),
                                                    message: String(localized: "Material Lab writes one .pbrmaterial bundle per image here.")) ?? output
                    }
                }

                Section {
                    Picker("Preset", selection: $modeKind) {
                        Text("Suggest per file").tag(ModeKind.suggest)
                        Text("One preset for all").tag(ModeKind.preset)
                        Text("Current recipe").tag(ModeKind.current)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("derive-folder-mode")
                    switch modeKind {
                    case .suggest:
                        Picker("When nothing matches", selection: $fallbackID) {
                            Text("Flat (no relief)").tag(String?.none)
                            presetOptions(tag: { Optional($0) })
                        }
                    case .preset:
                        Picker("Material", selection: $presetID) { presetOptions(tag: { $0 }) }
                    case .current:
                        EmptyView()
                    }
                } header: {
                    Text("Recipe")
                } footer: {
                    Text(modeFooter)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !images.isEmpty {
                    Section("\(images.count) images") {
                        ForEach(plan) { item in planRow(item) }
                    }
                }

                Section {
                    Picker("Size", selection: $size) {
                        ForEach(MaterialLabStore.exportSizes, id: \.self) { size in
                            Text(size >= 1024 ? "\(size / 1024)K" : "\(size)").tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                    Menu {
                        ForEach(ExportTarget.Group.allCases, id: \.self) { group in
                            Section(group.title) {
                                ForEach(ExportTarget.all.filter { $0.group == group }) { target in
                                    Toggle(target.title, isOn: Binding(
                                        get: { formats.contains(target.id) },
                                        set: { if $0 { formats.insert(target.id) } else { formats.remove(target.id) } }))
                                }
                            }
                        }
                    } label: {
                        Label(formats.isEmpty ? String(localized: "Bundle only")
                              : String(localized: "Bundle + \(formats.count) formats"), systemImage: "square.and.arrow.up")
                    }
                    .fixedSize()
                    Toggle("Send to Neural Texture Studio", isOn: $sendToNTS)
                        .disabled(store.neuralTextureStudioURL == nil)
                        .help(store.neuralTextureStudioURL == nil
                              ? String(localized: "Install Neural Texture Studio to compress the bundles into neural textures.")
                              : String(localized: "Open every finished bundle in Neural Texture Studio when the batch ends."))
                } header: {
                    Text("Export")
                } footer: {
                    Text(sizeFooter)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(images.isEmpty ? String(localized: "Derive") : String(localized: "Derive \(images.count) Images")) {
                    guard let input, let output else { return }
                    store.exportTargets = formats
                    store.startFolderBatch(.init(input: input, output: output, mode: mode, size: size,
                                                 formats: ExportTarget.named(formats), sendToNeuralTextureStudio: sendToNTS))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(!canStart)
                .accessibilityIdentifier("derive-folder-start")
            }
            .padding(MLTheme.Spacing.l)
        }
        .frame(width: 560, height: 720)
        .onAppear {
            formats = store.exportTargets
            size = max(store.exportSize, MaterialEngine.defaultSize)
        }
    }

    private var modeFooter: String {
        switch modeKind {
        case .suggest:
            String(localized: "Each file name is matched to a material (brick, teak, steel, concrete…). Check the list before deriving.")
        case .preset:
            String(localized: "Every image derives with this material's relief, roughness and AO.")
        case .current:
            String(localized: "Every image derives with the recipe in the inspector, without its masks or authored maps.")
        }
    }

    private var sizeFooter: String {
        var note = String(localized: "\(size) × \(size) px per map.")
        if size >= MaterialRecipe.automaticNativeDetailMinimumSize {
            note += " " + String(localized: "Native roughness detail is added automatically at this size.")
        }
        if size >= 8192 { note += " " + String(localized: "Needs about 5 GB of memory per image.") }
        return note
    }

    @ViewBuilder
    private func presetOptions<T: Hashable>(tag: @escaping (String) -> T) -> some View {
        ForEach(LibraryPreset.byCategory, id: \.category) { group in
            Section(group.category) {
                ForEach(group.presets) { preset in Text(preset.title).tag(tag(preset.id)) }
            }
        }
    }

    private func folderRow(title: String, url: URL?, symbol: String, detail: String?, choose: @escaping () -> Void) -> some View {
        LabeledContent {
            Button(url == nil ? String(localized: "Choose…") : String(localized: "Change…"), action: choose)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(url?.path(percentEncoded: false) ?? String(localized: "Not chosen"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: symbol)
            }
        }
    }

    private func planRow(_ item: MaterialLabStore.FolderPlanItem) -> some View {
        HStack(spacing: MLTheme.Spacing.xs) {
            SourceThumbnail(url: item.url, side: 28, cornerRadius: 6)
            Text(item.url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: MLTheme.Spacing.xs)
            if modeKind == .current {
                Text("Current recipe").foregroundStyle(.secondary)
            } else if let preset = item.preset {
                Label(preset.title, systemImage: preset.symbol)
                    .foregroundStyle(item.matchedWord == nil ? Color.secondary : Color.primary)
                    .help(item.matchedWord.map { String(localized: "Matched “\($0)” in the file name") }
                          ?? String(localized: "No match in the file name"))
            } else {
                Label("Flat: no relief", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(MLTheme.Palette.warning)
                    .help("Nothing in the file name names a material, so height, normal and AO will be blank. Choose a fallback material above.")
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}
