// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import CoreGraphics
import SwiftUI

/// A horizontal strip of map thumbnails (albedo, height, normal...). Selecting one updates `selection`; with
/// `draggable`, each derived map can be dragged out as a PNG file. Before a material exists the strip shows the
/// map kinds as placeholders.
public struct MapStrip: View {
    let material: DerivedMaterial?
    let kinds: [MaterialMapKind]
    @Binding var selection: MaterialMapKind
    var showsShortcuts: Bool
    var draggable: Bool
    @Namespace private var selectionNamespace

    public static let placeholderKinds: [MaterialMapKind] = [.albedo, .height, .normal, .roughness, .ao, .cavity, .convexity, .slope, .edge]

    public init(material: DerivedMaterial?, kinds: [MaterialMapKind]? = nil, selection: Binding<MaterialMapKind>,
                showsShortcuts: Bool = false, draggable: Bool = true) {
        self.material = material
        self.kinds = kinds ?? material.map { m in MaterialMapKind.allCases.filter { m.maps[$0] != nil } } ?? Self.placeholderKinds
        _selection = selection
        self.showsShortcuts = showsShortcuts
        self.draggable = draggable
    }

    public var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: MLTheme.Spacing.s) {
                ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                    MapThumbnailCard(
                        kind: kind,
                        image: material?.previews[kind],
                        transfer: draggable ? material.flatMap { material in
                            material.maps[kind].flatMap { map in
                                kind.isExported ? MapPNGTransfer(material: material, kind: kind, map: map) : nil
                            }
                        } : nil,
                        shortcut: showsShortcuts && index < 9 ? "⌘\(index + 1)" : nil,
                        isSelected: selection == kind && material != nil,
                        namespace: selectionNamespace
                    ) {
                        withAnimation(MLTheme.Motion.state) { selection = kind }
                    }
                    .disabled(material == nil)
                }
            }
            .padding(.vertical, MLTheme.Spacing.xxs)
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.never)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Maps")
    }
}

/// One map thumbnail with its name; the selected card carries an accent ring.
public struct MapThumbnailCard: View {
    let kind: MaterialMapKind
    let image: CGImage?
    let transfer: MapPNGTransfer?
    let shortcut: String?
    let isSelected: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(kind: MaterialMapKind, image: CGImage?, transfer: MapPNGTransfer?, shortcut: String?, isSelected: Bool,
                namespace: Namespace.ID, action: @escaping () -> Void) {
        self.kind = kind
        self.image = image
        self.transfer = transfer
        self.shortcut = shortcut
        self.isSelected = isSelected
        self.namespace = namespace
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(spacing: MLTheme.Spacing.xxs + 2) {
                ZStack {
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .interpolation(.medium)
                            .aspectRatio(1, contentMode: .fill)
                    } else {
                        Rectangle().fill(.quaternary.opacity(0.6))
                            .overlay {
                                Image(systemName: kind.symbol)
                                    .symbolRenderingMode(.hierarchical)
                                    .font(.title3)
                                    .foregroundStyle(.tertiary)
                            }
                    }
                }
                .frame(width: MLTheme.Size.mapThumbnail - 16, height: MLTheme.Size.mapThumbnail - 16)
                .clipShape(RoundedRectangle(cornerRadius: MLTheme.Radius.thumbnail, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: MLTheme.Radius.thumbnail, style: .continuous)
                        .strokeBorder(.separator.opacity(0.7), lineWidth: 0.5)
                }
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: MLTheme.Radius.thumbnail + 3, style: .continuous)
                            .strokeBorder(.tint, lineWidth: 2.5)
                            .padding(-MLTheme.Spacing.xxs)
                            .matchedGeometryEffect(id: "selection", in: namespace)
                    }
                }
                .scaleEffect(hovering && !isSelected && !reduceMotion ? 1.04 : 1)
                .shadow(color: .black.opacity(hovering ? 0.18 : 0), radius: 6, y: 3)
                VStack(spacing: 0) {
                    Text(kind.shortTitle)
                        .font(.caption.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                    if let shortcut {
                        Text(shortcut)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(width: MLTheme.Size.mapThumbnail - 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(MLTheme.Motion.quick) { hovering = inside }
        }
        .modifier(MapDragModifier(transfer: transfer, image: image))
        .help(transfer == nil ? kind.explanation : kind.explanation + String(localized: " Drag out to save it as a PNG."))
        .accessibilityLabel(kind.title)
        .accessibilityHint(kind.explanation)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Makes a map card draggable as a PNG file when the map exists.
struct MapDragModifier: ViewModifier {
    let transfer: MapPNGTransfer?
    let image: CGImage?

    func body(content: Content) -> some View {
        if let transfer {
            content.draggable(transfer) {
                DragPreview(image: image, title: transfer.fileName)
            }
        } else {
            content
        }
    }
}

/// The small preview shown under the pointer while a map or bundle is dragged.
public struct DragPreview: View {
    let image: CGImage?
    let title: String

    public init(image: CGImage?, title: String) {
        self.image = image
        self.title = title
    }

    public var body: some View {
        VStack(spacing: MLTheme.Spacing.xxs) {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(1, contentMode: .fill)
                    .frame(width: MLTheme.Size.mapThumbnail - 16, height: MLTheme.Size.mapThumbnail - 16)
                    .clipShape(RoundedRectangle(cornerRadius: MLTheme.Radius.thumbnail, style: .continuous))
            }
            Text(title)
                .font(.caption2)
                .lineLimit(1)
                .padding(.horizontal, MLTheme.Spacing.xxs + 2)
                .padding(.vertical, 2)
                .background(.regularMaterial, in: Capsule())
        }
    }
}
