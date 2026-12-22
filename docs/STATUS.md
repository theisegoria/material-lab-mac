# Material Lab implementation status

Material Lab is a standalone, general-purpose local tool. Its C++23 derivation core is compiled into the macOS 27 and iOS 27 apps and exposed through the Mac CLI. Materials remain estimates, and no bundle is automatically admitted into a game runtime.

## Release candidate

The app property lists specify **1.7.0 (170)** for macOS and iOS. The derivation core
is **1.7.0** and the CLI has its own version, **1.6.0**. These are unreleased.
The 15 December metadata check confirmed both property lists and the cached 13 December
CLI. The cached MCP smoke test and small verifier tests passed. This check did not
rebuild the apps or repeat the three-platform or 8K workloads below.

The release does not include the MoGe-2 model, whose weights are licensed for non-commercial use
([licence](LEARNED_NORMALS.md#licence)). Since 23 December app builds leave it out unless
`MATERIAL_LAB_BUNDLE_MODEL=YES` is set, and both packaging scripts fail if a model gets in. Earlier entries
below that mention a bundled model describe the builds of their time.

## Implemented

- **Core 1.7.0.** +Y / green-up normals with a DirectX option; GTAO cosine-weighted horizon AO with per-pixel open-sky normalization and an analytic bent normal; Scharr gradients; log-luminance relief bands scaled to a per-preset rms-slope prior; all spatial scales at a 1024 reference; range-normalized 16-bit height with its depth span in the manifest; learned form fused with albedo detail by a frequency split, with the learned field orienting the detail; cue-driven roughness within a preset range; delighting; make-tileable with an aligned minimum-error seam cut (default) or a histogram-preserving blend; periodic multigrid integration when tiling; deterministic row-parallel derivation.
- **Learned geometry (optional; you supply the model).** MoGe-2 ViT-S normals converted to a 518² fp16 Core ML model. The tiling contract (wrap padding and a periodic fold when tiling, two orientations per tile, per-tile affine detilt, working size up to 2072) is implemented once in the core (`PBRLabGuideTiler`). CLI (`--learned-normals`), macOS (Settings › Learned Geometry, Learned geometry slider) and iOS. Without a model the slider is off and says why. Every export records the model identity, compute units, tiling and a hash of the guide normals.
- **CLI.** Hardened JSON handling (orderly exit 1, no aborts), symlink- and traversal-safe catalogs, a validator that rejects forged manifests, atomic in-memory PNG writing with adaptive filtering, concurrent map encoding, EXIF orientation, unpremultiplied decode, a timed-out and signal-forwarded pre-upscale child, and order-independent recipe flags.
- **macOS app.** Native Liquid Glass design: sidebar, canvas with floating glass controls, inspector with grouped recipe sections, map strip with ⌘1–9, before/after split, 3×3 tile view with a tiling-quality card, RealityKit PBR preview, debounced live re-derivation, per-source recipes, drag and drop, Bonjour/TLS pairing with per-capture approval. Core compiled at -O3.
- **iOS app.** Full-bleed camera with glass controls, level and glare hints, Vision auto-crop, detented recipe sheet, live 512² preview, 512–4K output, tiled / lit sphere / compare modes, capture persistence, always-on privacy scrubbing of originals, Files export and pinned local transfer.

## Verified here

| Gate | Result |
| --- | --- |
| `./scripts/build_and_run.sh cli` | Build succeeded; both CTests pass, including the 1K threaded-determinism test. Core tests assert in Release builds. |
| Core convention and AO | Tests assert +Y ramp encoding, the DirectX flip, exactly unoccluded tilted planes, pit occlusion, and a guide-normal round trip within 0.45 8-bit levels. |
| Core performance (M5, -O3) | 1024² stone: 234 ms (1.0.0) → 106 ms; 2048²: 955 ms → 643 ms, with 2.7× more AO samples. Guided 1024²: 188 ms. |
| Tiling | Seam cut: smooth-pattern wrap mismatch 0.039 → 0.008; 192 vs 1224 intermediate pixels against the blend on stripes. [Brick comparison](verification/tiling-seam-cut-vs-blend.png). |
| Learned normals | Core ML matches stock PyTorch within 0.045° mean / 0.23° p99; brick tops read up (+0.034 green) and bottoms down (−0.045). [Analytic vs learned on brick](verification/learned-normals-brick-compare.png). 1K learned CLI export 1.15 s warm. |
| `./scripts/build_and_run.sh mac-build` (1.3.0) | Builds with no warnings; a 1.3.0 app export has not yet been validated with the CLI. |
| `./scripts/build_and_run.sh mac-build` (1.2.0) | Native macOS 27 arm64 app builds with no warnings; a weight-1 export validates with nine maps. Off-screen renders of every view in light and dark: `verification/macos-1.1-*.png`, `macos-1.2-learned-*.png`. |
| `./scripts/build_and_run.sh ios-sim` (1.3.0) | App and test bundle build (`build-for-testing`); the 1.3.0 unit tests were not run. |
| `./scripts/build_and_run.sh ios-sim` (1.1.0) | Native iOS 27 simulator app builds; 17 unit tests pass (2 live-link fixtures skipped), 3 UI tests pass; exported `.pbrcapture` files validate with the CLI. Simulator screenshots in light and dark: `verification/ios-1.1-*.png`. |
| 1.3.0 rock and terrain review (2026-09-24) | 12 tileable 1K rock albedos and 3 decoded 4K terrain albedos, both paths. Learned border offset (5 % border minus interior, of the height range) from up to −0.23 to within ±0.04; learned height clipping on 4K clover 68 % → 0 %; mean normal xy 0.01–0.07 → 0.18–0.25 (learned) and 0.02–0.04 → 0.15–0.22 (4K analytic); learned AO mean 0.97–1.00 → 0.76–0.92; roughness std 0.01 → 0.07 at the default variation. Remaining wrap seams follow the sources' own seams and disappear with `--seamless 0.1`. Review sheets were kept outside the repository. |
| 1.5.0 relief and roughness (2026-10-30) | Core tests: on a 256² grain-dominated stone image the 4–30 mm share goes 0.27 → 0.35 at an unchanged 0.30 rms slope, roughness/luminance correlation −0.65 → −0.45, a 4 m tile moves the band, flat substrate relief gives a 0.035 rms slope deterministically and none by default; the 1.3.0 never-clamped height contract still holds. CLI smoke: new flags, manifest fields, all-or-none relief fields and version gating. Ported from the repair a game project applied to its arena material library, where weak 4–30 mm relief and dark-equals-rough roughness were the main defects at play distance. The Mac and iOS apps derive with the preset defaults; neither app exposes the new controls yet. |
| 1.4.0 albedo repair (2026-09-24) | Nine seamed 4K decoded terrain albedos with `--repair-albedo auto --learned-normals`: albedo tone seam ratio 1.4–2.7 → 0.7–1.2, pixel 0.13–0.35 → 0.8–1.2 (an edge blend had hidden the step at pixel scale), height seam 0.8–3.8 → 0.8–1.2; seven quilted, two blended. Wrap-cross views inspected: no step, no doubled elements; the blend softens leaves slightly. Coated-metal deck AO mean 0.992 → 0.965 (p1 0.90 → 0.67). Limestone `--polarity -1` with learned geometry: height correlation with +1 was 1.000, now −1.000. |
| Guide tiler | Core test: a fake estimator with a view-fixed tilt and bowl gives back the source slope field within 0.26 levels, with no wrap step. Moving the tiling into the core left CLI output bit-identical. |
| Mac/iOS parity (1.0.0) | [Pixel-exact decoded maps](verification/MAC_IOS_PARITY_2026-09-23.md) from real simulator captures. Not yet repeated for 1.2.0. |
| iOS coarse-first learned geometry (2026-10-07) | iOS 27 simulator (iPhone 18 Pro): 27 unit tests pass (2 pairing fixtures skipped). A new store test shows the quick 518² estimate in the preview first, then the full 1024² field replacing it, and full derivations using only the full field (`work_resolution` 1024). UI screenshots show "Quick estimate" then "Refining · pass 2 of 162 · ~160 s" (2K on the simulator CPU). 2K/4K derivations request `BGContinuedProcessingTask`; this cannot run on the simulator and is untested until a device run. |
| Material library and exports (2026-10-07) | Core: 39 named presets on the six priors (`PBRLabMaterialPreset*`), all 39 derive and validate; `recipe.material_preset` recorded and validated. Exporter: 11 targets (glb, usdz, materialx, unreal, unity, unity-hdrp, godot, blender, substance, roblox, minecraft-labpbr); MaterialX validates against the 1.39.4 stdlib; LabPBR, Unity and Roblox channel packing checked numerically. CLI tests pass. macOS: export sheet and Material menu; a harness export wrote the bundle plus all 11 formats (bundle valid, USDZ passes `usdchecker --arkit`); a rusted-steel + repair export validates. iOS (simulator): new `.pbrmaterial` writer; 28 unit tests pass; a red-brick, repaired, bent-normal, learned export from the simulator validates with the Mac CLI (10 maps) and its USDZ passes `usdchecker --arkit`; screenshots of the picker, recipe, export card, export sheet and Files sheet checked. |
| Upgrade roadmap, 2026-10-07 | **Phase B:** onboarding and TipKit (Mac), capture coach (iPhone), Basic/Advanced inspector with per-value reset and modified marks, loupe/histogram/pinned-version compare, 3D lighting environments, tiling and AR Quick Look, .pbrmaterial document type, Finder Quick Look thumbnails (extension verified through QLThumbnailGenerator), Open in New Window, English and Japanese localization (both apps fully translated). **Phase C:** Batch Queue window (harness: one success, one reported failure), the Derive PBR Material App Intent in both apps (Mac run through the harness; iPhone unit test), ProRAW capture option (build-verified only). **Builds:** both apps are XcodeGen Xcode projects in `Material Lab.xcworkspace`; the Mac build uses `./scripts/build_and_run.sh mac-build`. **CLI 1.1.0** published (presets, 11 formats, authored maps). 32 iOS unit tests pass. |
| Core 1.6.0 and CLI 1.5.0 (2026-11-23) | Learned amplitude, baked-lighting removal, detail evenness and quadratic GTAO sampling; nine industrial presets; folder recipes (`material-lab.json`, sidecars); data maps read without colour conversion; `--version` names the commit and learned model; `scripts/install_cli.sh`. Core, CLI and MCP tests pass (new cases for each). Measured on six 2048² generated industrial colour maps with saved learned guides (docs/DERIVATION.md, "What changed from 1.5.0"). Not done: Mac and iOS app builds and their tests, a Homebrew formula update, a release. |

## 7 December 2026 (algorithm 1.7.0, apps 1.7.0, CLI 1.6.0)

Checked again on 13 December 2026 at the pushed `main`: the core, CLI and MCP tests pass (3 of 3 CTest targets), the Kit package tests pass (42), and the Mac app builds in Release as 1.7.0 (170). On 14 December the iPhone app built for the iOS 27 simulator (iPhone 17 Pro) and its 64 unit tests passed (2 pairing fixtures skipped); the UI tests were not run. Release and notarization are still pending.

The 7 December source update adds native-resolution microcontrast, filename-based preset suggestions, a flat-relief hint, Derive Folder, and Mac hand-offs to Neural Texture Studio. The iPhone update adds 4K native detail, background derivation submission, and the Handoff sender. App build 170 and CLI 1.6.0 are prepared for release. Release and notarization are pending.

The follow-up carries the 1.6 recipe values and relief diagnostics through both apps, preserves the iPhone working photograph in captures when albedo conditioning runs, and adds a Mac receiver that asks before importing. Older iPhone captures can already contain de-lit source images. The envelope carries guide provenance. Reproducing LiDAR-driven maps on the Mac also requires the original guide samples. Mac export has its own cancellation and progress state. Neural Texture Studio hand-offs keep their paths until cleared through the Material menu. App bundle export shares the CLI's PNG encoder and records de-lit albedo provenance. The hosted Mac test target exercises export cancellation and hand-off retention.

The industrial Kit/CLI check validated an 11-map `bare-sheet-metal` export and compared every PNG byte for the same 256-pixel source and recipe. That test also verifies each manifest map digest. The manifest contract test pins the mapped files, normal direction, and relief scale used by the companion workflow. Neural Texture Studio flips both the standard and the bent normal when reading `normal_y_down` (bent normal since 13 December 2026).

The gated Kit memory workload derives an industrial `bare-sheet-metal` fixture with all 11 map roles. The 8K test caps peak process physical footprint at 5 GiB. Peak resident memory and physical footprint are sampled from Mach's lifetime peak counters and reported alongside derive-and-write wall time. Paired-device Handoff, physical ProRAW, background processing, LiDAR, and flash-pair workflows still require device verification.

| Kit export | PNG writer | Peak resident | Peak physical footprint | Elapsed |
| --- | --- | ---: | ---: | ---: |
| 4096² | ImageIO | 800 MiB | 869 MiB | 49 s |
| 4096² | Core | 683 MiB | 821 MiB | 170 s |
| 8192² | ImageIO | 2,032 MiB | 3,331 MiB | 259 s |
| 8192² | Core | 2,395 MiB | 3,265 MiB | 507 s |

The runs shared the host with builds and tests, so the elapsed times document those runs. Core-encoded 8K physical footprint scaled to 3.98 times the measured 4K footprint and stayed within the 5 GiB budget.

### Mac, iPhone, and CLI preset parity

The Mac snapshot harness, iPhone 17 Pro simulator on iOS 27.0, and CLI `--preset` used the same opaque 1024² sRGB PNG. All nine bundles passed `material-lab --validate`. The three writers produced identical PNG bytes and manifest map digests for every exported role.

Each cell shows the maximum and mean absolute sample difference, in 8-bit channel units. The Mac–CLI, iPhone–CLI, and Mac–iPhone comparisons all gave the listed pair of values. The 16-bit height differences are divided by 257 for this table.

| Map | Cobblestone max / mean | Wood planks max / mean | Bare sheet metal max / mean |
| --- | ---: | ---: | ---: |
| Albedo | 0 / 0 | 0 / 0 | 0 / 0 |
| Height | 0 / 0 | 0 / 0 | 0 / 0 |
| Normal | 0 / 0 | 0 / 0 | 0 / 0 |
| Roughness | 0 / 0 | 0 / 0 | 0 / 0 |
| AO | 0 / 0 | 0 / 0 | 0 / 0 |
| Cavity | 0 / 0 | 0 / 0 | 0 / 0 |
| Convexity | 0 / 0 | 0 / 0 | 0 / 0 |
| Slope | 0 / 0 | 0 / 0 | 0 / 0 |
| Edge | 0 / 0 | 0 / 0 | 0 / 0 |
| ORM | — | — | 0 / 0 |

To repeat the comparison, run the iPhone `testSnapshotParityPresetExports` test and use the `source.png` and three bundles at the logged fixture path. Run the Mac snapshot harness with `MATERIAL_LAB_SNAPSHOT_PARITY=1`, `MATERIAL_LAB_SNAPSHOT_DIR`, `MATERIAL_LAB_SNAPSHOT_SOURCE`, and `MATERIAL_LAB_SNAPSHOT_LIBRARY_PRESET` for each preset. Use a separate empty Mac export directory for this run and place the three outputs beneath it. The verifier re-derives the CLI bundles from the simulator PNG and validates all nine bundles, their preset IDs, expected map sets, dimensions and PNG digests.

### Rechecking a candidate

Use a CLI rebuilt from the candidate checkout. The first two commands only check metadata
and the verifier on 16-pixel CLI fixtures. They require no graphical session or model.

```sh
python3 scripts/verify_release.py --versions-only
python3 -B core/tests/ReleaseVerifierTests.py
```

For a release run, check disk space first and use the three real simulator and Mac exports
described above. Set `IOS_FIXTURES` to the simulator's logged `PARITY_FIXTURES` path
and `MAC_EXPORTS` to the Mac output folder. Use a fresh test process for the 8K limit,
because the footprint counter records the peak since process start. Choose an unused
path for `MEMORY_LOG` to retain the test output.

```sh
set -o pipefail
MATERIALLAB_8K=1 swift test --build-path build/spm --filter eightKExportStaysWithinBudget 2>&1 | tee "$MEMORY_LOG"
python3 scripts/verify_release.py --ios "$IOS_FIXTURES" --mac "$MAC_EXPORTS" --memory-log "$MEMORY_LOG"
```

A successful report includes map digests and one passing 8K export with a peak physical
footprint at most 5 GiB. The export test checks all eleven full-resolution maps.
The report does not establish signature, notarization or physical-device status.

## MaterialLabKit, 4K memory and the apps' second pass (2026-12-01; unreleased)

- **Memory, outputs bit-identical.** The core allocates each finished map only when it is written and releases
  float intermediates as soon as they are consumed; the PNG encoder streams rows through deflate; the CLI drops the
  decoded source once derived. Peak memory footprint (stone preset, bent normals, metalness): 1K 215 → 90 MB, 2K
  849 → 299 MB, 4K 2827 → 1212 MB (guided 4K 3173 → 1290 MB). All 72 output files of six runs are byte-identical to
  the previous build; core, CLI and MCP tests pass. An 8192 derivation was not run (expect about 5 GB now).
- **MaterialLabKit** (`Package.swift` at the root, `MaterialLabKit/README.md`): the core, an async Swift bridge with
  progress and cancellation, the recipe and document model, layers/variants/large tiles with live previews, and
  shared SwiftUI views (recipe inspector, map strip, 3D preview, derive button, operation sheets), plus
  `MaterialLabSounds` for UI cues. 17 package tests pass.
- **Mac app** on the kit: export at 1K/2K/4K/8K, Make Variant, Large Tile and Layer Materials, UI sounds and a
  Sounds settings tab. Debug build succeeds; the app was not run.
- **iPhone app** on the kit's core: Variant, Large Tile (up to 4096) and Layer, UI sounds (the system shutter sound
  is never doubled). 50 unit tests run, 4 skipped, 0 failures on an iOS 27.0 simulator. A new test shows the iPhone
  and Mac 3D previews displace the same edge for the height map's top rows.
- New C API in `PBRLabExport.h`: `PBRLabLoadBundleMaps`, `PBRLabBundleMapsGet`, `PBRLabBundleMapsRecipe`,
  `PBRLabFreeBundleMaps`, `PBRLabLayerBundleWeights`. The derivation and `PBRLabVersion` are unchanged.

## LiDAR depth: averaging, measured form and measured tile size (2026-11-16, iPhone; unreleased)

- **Averaging and confidence.** `DepthStack` averages the LiDAR frames streamed in the second before the shutter, drops frames from before the phone settled, and turns scattered pixels into holes. The result is stored beside the capture.
- **Measured form.** Core input flag `guide_normals_measured`: LiDAR form keeps its real slope, and photo detail fills in beneath it. With MoGe-2 also on, LiDAR supplies the low frequencies and MoGe-2 the high ones.
- **Measured tile size.** The crop's real width (row and column line fits on the back-projected crop) is used whenever Tile size is 0. It is shown under Tile size and recorded in the bundle's `depth` section.
- **Verified:**
  - Core test: measured form rms 0.119 for a true 0.12. At a quarter of the target strength the surface keeps 0.122, against 0.075 for a learned guide.
  - iPhone tests (42 pass, 2 skipped): nine noisy frames average to under 45 % of a single frame's noise; frames taken before the phone settled are rejected; the sidecar round-trips; a 0.5 m fronto-parallel crop measures within 3 %; the band split keeps measured form and learned detail.
  - End to end on synthetic averaged depth: the crop measures 0.399 m wide (true 0.4 m), an 8 mm ridge gives a 7.6 mm height span, and the bundle validates with the CLI.
  - Mac Release build.
- **Not verified:** everything on a real Pro iPhone. That covers whether the LiDAR camera streams depth alongside photo capture in this session configuration, real noise levels and the confidence thresholds, and how still people hold the phone.

## Apps 1.5.0, CLI 1.3.0 (2026-11-16)

- **CLI 1.3.0, published** (GitHub release v1.3.0; the archive downloaded from the release matches its checksum). `material-lab mcp` is an MCP server on stdio with eight tools (list_presets, list_formats, derive_material, preview_material, inspect_material, validate_material, diff_materials, export_material). It never overwrites. Writes go to the client's roots, home or a temporary folder, or only inside `--root` folders. `--preview` renders the bundle on a sphere and a flat 2 × 2 tiling, with GGX shading on the CPU; it is deterministic and honours +Y/-Y. Verified: core, CLI and new MCP tests (`MCPSmoke.py`, also run against the packaged binary by the release script); the official MCP Python client (initialize, list tools, derive with learned geometry, lit preview, export, refusal to overwrite). Not tried from Claude Code or Claude Desktop themselves: this machine's `claude` CLI could not authenticate. The Homebrew formula update (1.3.0, plus an MCP handshake in its test) is committed in the tap but not pushed: this session may not `git push`.
- **Apps 1.5.0 (build 150).** Tile size, mid-scale relief (or surface unevenness on the flat prior) and follow colour in the Mac Advanced inspector and the iPhone recipe's new Fine tuning section, in English and Japanese. Saved with recipes, read back from bundles and captures, written to bundles. iPhone bundles now also carry the before/after relief and roughness measures. Verified: Mac Release build; a Mac harness export with tile 2 m, mid-scale 0.5 and follow colour 0.3 validates and is pixel-identical (all 10 maps) to the CLI's derivation with the same recipe. iPhone: 38 unit tests on an iOS 27.0 simulator (2 skipped); a simulator export with the same values validates with the CLI (mid-scale share 0.494 → 0.508); the Fine tuning section was checked in the simulator. Not run: the UI-test screenshot tours.
- Release builds: `MaterialLab-1.5.0-macOS.dmg` (Developer ID signed, not notarized) and `MaterialCapture-1.5.0-unsigned.ipa` (arm64, MoGe-2, en and ja).

## Mac 1.4.0, CLI 1.2.0, core 1.5.0 (2026-10-30)

- Core 1.5.0: mid-scale relief floor, roughness/albedo decorrelation, robust height range with compressed tails, flat substrate relief (see DERIVATION.md). Core and CLI tests pass.
- CLI 1.2.0: `--tile-metres`, `--mid-relief-share`, `--roughness-albedo-limit`, `--substrate-relief`; manifests record the new recipe fields and the before/after relief and roughness measures; the validator accepts 1.5.0 and gates the new fields by version. Man page and shell completions updated.
- Mac 1.4.0 (build 140): derives with core 1.5.0 at the preset defaults and records the same manifest fields. Release build has no warnings. An app-written 1.5.0 bundle has not yet been validated with the CLI (the off-screen harness was not run). The iPhone app is unchanged at 1.3.1; it compiles core 1.5.0 the next time it is built and its bundles omit the optional fields.

## 1.3.1 (2026-10-27)

- Both apps at 1.3.1 (build 131). Mac DMG Developer ID signed (not notarized) via `scripts/package_macos_release.sh 1.3.1`; iPhone unsigned Release IPA (arm64, MoGe-2 bundled). CLI unchanged at 1.1.0.
- 37 iOS unit tests pass (2 skipped) on an iOS 27.0 simulator. The Mac snapshot harness derives a sample brick photo (9 maps in 306 ms).
- New `MaterialLabUITests` target with a real-window `ScreenshotTour` (`MATERIAL_LAB_UITEST_SOURCE` staging) for Liquid Glass captures (B7). Not run yet: macOS required user authentication to enable Automation Mode on 2026-10-27.

## Remaining proof limits

- **LiDAR depth guidance (2026-10-07).** On LiDAR iPhones the camera uses the LiDAR depth camera, and a Depth toggle embeds the depth map in the photo (no Constant Color or RAW in the same shot). Depth found in any imported photo (`DepthCapture.read`) can drive a recipe's "LiDAR depth" option. `DepthGuide` maps the corrected crop through the quad homography and EXIF orientation into the depth map, back-projects it with the calibration intrinsics, fits the surface plane, and expresses smoothed normals in the plane's tangent frame as guide normals, blended evenly with MoGe-2 when both are on (provenance `lidar-depth`). Verified on synthetic depth: a wall tilted 35° comes out flat; a ridge's flanks have the right signs in landscape and portrait (EXIF 6) sensor frames; a JPEG with embedded DepthFloat32 is detected, guides derivation (normal green 131 above / 122 below an 8 mm ridge), and its bundle validates with the CLI. Real LiDAR noise, the depth-camera capture path and its interaction with Constant Color are untested without a Pro iPhone.
- **Flash/no-flash albedo (2026-10-07).** On iPhones without Constant Color, Flash pair takes an ambient and a flash photo, aligns them (Vision homographic registration), subtracts the ambient light scaled by the EXIF exposure ratio, and divides out the flash fall-off fitted as a log-quadratic, giving the albedo photo; failures fall back to the ambient photo with a note. Verified on synthetic scenes: lighting spread (std of log image/albedo) falls below 35 % of the ambient photo's under a strong gradient and cast shadow; registration undoes a 6 × 4 px shift. Untested on a device.
- Device-only and untested here: ProRAW development (`CameraController.developProRAW`), `BGContinuedProcessingTask` for 2K/4K, AR placement in Quick Look, the capture coach, and the LiDAR and flash-pair capture paths above. Both device builds (simulator and iphoneos) compile.
- Real Liquid Glass captures of the Mac app (B7) need Screen Recording permission or computer use; the harness renders glass as flat regions.
- Simulator-only validation on iOS. No physical camera, Constant Color hardware, or real-device local-network permission behaviour has been tested.
- Whole-window screen capture is unavailable on this machine, so the macOS Liquid Glass surfaces were verified through the app's own off-screen renders, which draw glass and vibrancy as flat regions. The layout, controls and map rendering were checked; the material of the glass itself was not.
- The Neural Engine runs the learned model in fp16; output can differ slightly between chips and OS versions. CPU-only mode is more reproducible.
- Mac/iOS pixel parity has not been re-measured for algorithms 1.2.0 or 1.3.0. The 1.3.0 app changes are build-verified only.
- A 1K learned derivation now takes about 3 s (50 model passes) and 4K about 19 s (162 passes).
- Relief amplitude is a prior (per-preset target slope × `height_strength`); an albedo cannot tell a polished slab from a rough one of the same pattern.
- Algorithm 1.0.0 bundles have inverted green in their normal maps; the validator warns, and they should be re-derived.
- Previous public builds were Developer ID signed without notarization. The 1.7.0 candidate still requires release packaging and notarization.
