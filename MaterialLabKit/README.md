# MaterialLabKit

A Swift package that puts Material Lab's PBR derivation into any macOS 27 or iOS 27 app: the C++23 core, an async
Swift bridge, the recipe and document model, and SwiftUI views. The Material Lab Mac app is built on it, and the
iPhone app (Material Capture) uses its core, model, material operations and UI sounds.

Licensed under the Apache License 2.0, like the rest of the repository (`LICENSE`, `NOTICE`).

## Layout

`Package.swift` sits at the repository root, because SwiftPM targets must live under the package's directory and the
core (`core/`) is shared with the CMake build of the CLI. The Swift sources are here:

| Product | Target | Contents |
| --- | --- | --- |
| `MaterialLabCore` | `core/` | The C ABI (`PBRMaterialLab.h`, `PBRLabExport.h`) and its C++23 implementation, plus the bundle tools the apps share with the CLI (exports, layers, variants, large tiles, the PNG writer). Optimised with `-O3` in every configuration. |
| `MaterialLabKit` | `Sources/MaterialLabKit` | The Swift bridge and model (`Engine/`, `Model/`, `Bundle/`, `Compose/`, `Document/`) and the views (`Views/`). |
| `MaterialLabSounds` | `Sources/MaterialLabSounds` | `AppSounds`: named UI cues, preloaded, debounced and gated by the user's settings. Independent of the core. |

## Using it

```swift
import MaterialLabKit

// Async derivation with progress; cancelling the task stops the core at its next checkpoint.
let material = try await MaterialEngine.derive(
    source: MaterialSource(imageURL: photoURL),
    recipe: MaterialEngine.defaultRecipe(for: .stone),
    size: 2048
) { progress in print(progress) }

let maps = material.maps            // [MaterialMapKind: MaterialMapData], in memory
let bundle = try MaterialBundle.export(material, into: outputFolder)   // a .pbrmaterial bundle
```

Or bind views to a `MaterialDocument`:

```swift
@State private var document = MaterialDocument(imageURL: photoURL)

var body: some View {
    VStack {
        MapStrip(material: document.material, selection: $document.selectedMap)
        DeriveButton(phase: document.derivePhase,
                     derive: { Task { await document.derive() } },
                     cancel: { document.cancel() })
    }
    .inspector(isPresented: .constant(true)) {
        RecipeInspector(recipe: $document.recipe, baseline: document.baseline, advanced: $advanced)
    }
}
```

Views take bindings or plain values, never app singletons:

- `RecipeInspector`, or its sections (`ReliefSection`, `SurfaceSection`, `LightingTilingSection`,
  `ExportConventionSection`) to compose with a host's own rows, and the `ParameterRow` they are built from.
- `MapStrip`: map thumbnails with selection and drag-out PNGs.
- `MaterialPreview3D`: a RealityKit preview on a sphere, rounded cube or plane.
- `DeriveButton`: the primary action, with determinate progress, time left and Cancel.
- `VariantSheet`, `LargeTileSheet`, `LayerSheet`: material operations with live previews.
- `MLTheme`: the design tokens (spacing, radii, the warm stone and terracotta palette, motion).

Material operations on bundles: `MaterialComposer.layer`, `.variant` and `.largeTile`, with `LayerPreviewSession`
(live mask weights) and `ComposePreviewSession` (variant and large-tile previews).

Learned geometry needs a Core ML model, which is not included: its weights are licensed for non-commercial use (see
`docs/LEARNED_NORMALS.md`). `LearnedNormalEstimator` looks in Application Support, then in the host bundle's `Models/`
folder, and works without one as long as `guideNormalWeight` is 0.

## Adding it to a host

By path (local package) in Xcode or XcodeGen:

```yaml
packages:
  MaterialLabKit:
    path: ../..
targets:
  MyApp:
    dependencies:
      - package: MaterialLabKit
        product: MaterialLabKit
```

The core target uses an unsafe `-O3` flag so derivations are fast in Debug builds. SwiftPM accepts unsafe flags in
root and local (path) packages only, so a host that adds the package by URL should vendor it or reference it by path.

## Tests

```sh
swift test --build-path build/spm          # derivation, cancellation, recipes, material operations, UI sounds
MATERIALLAB_SCREENS=1 swift test --build-path build/spm --filter ScreenRenderTests   # PNGs in build/screens/kit
```

No test plays a sound: `AppSounds` is tested through a recording fake output.
