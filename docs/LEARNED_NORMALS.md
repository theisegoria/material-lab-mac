# Learned guide normals (MoGe-2)

Material Lab can blend geometry from a learned monocular normal estimator into its analytic pipeline. The estimator is **optional**, runs **locally** through Core ML, and never replaces provenance: every export records the model identity and how much it contributed. The model is **not included** in the releases or the repository; you supply your own copy ([licence](#licence)).

## Model

| Item | Value |
| --- | --- |
| Model | Microsoft MoGe-2 ViT-S, normal head (`microsoft/moge-2-vits-normal`) |
| Licence | Weights CC BY-NC-SA 4.0, non-commercial use only; MoGe code MIT; DINOv2 modules Apache-2.0 ([details](#licence)) |
| Pinned weights | `model.pt`, 140,550,416 bytes, SHA-256 `79a16621928c2bf0ed04659218c55c01075e950507f40bb3332fb4c873d3e1dc`, Hugging Face `microsoft/moge-2-vits-normal` revision `3e105a1bb4e1b8e432f7533703854b9397fd8905` (the same file as `Ruicheng/moge-2-vits-normal` revision `26b477f41595707c5db6770294c0d1721e8ed4ed`, pinned here before the model moved) |
| Pinned source | `microsoft/MoGe` commit `74fbce054ebed49800de42d0ad0e83495065719a` |
| Core ML model | `MoGe2Normals.mlpackage`, about 56 MB fp16 ML Program, macOS 15 / iOS 18 or later |

The weights, source checkout, conversion virtualenv and converted models live under `third_party/moge/` and are git-ignored. Nothing is fetched at runtime.

### Licence

What Microsoft has published about the licence, as read on 23 December 2026:

- **Code:** MIT, with the DINOv2 modules under Apache-2.0. This has not changed.
- **Weights, since 11 December 2026:** the MoGe README ([commit `085eb03`](https://github.com/microsoft/MoGe/commit/085eb036a49278290eb3d00e8d0d7b53b0fce8dc)) says: "Released under the CC BY-NC-SA 4.0 license for non-commercial use only." The model moved to Microsoft's Hugging Face organisation the same day, and its [model card](https://huggingface.co/microsoft/moge-2-vits-normal) states the same licence and lists dataset notices.
- **Weights, before that:** the README licensed the code and did not mention the weights. The Hugging Face model card was tagged `license: mit` at the revision pinned here until then. The weights file is the same one: both repositories give the SHA-256 above.

Material Lab therefore does not distribute the weights or a converted model. Read the current licence and model card before you use a copy.

### Using your own copy

- **Mac app:** Settings › Learned Geometry › Install Model… takes the `.mlpackage` or a compiled `.mlmodelc`.
- **iPhone app:** Import, under Learned geometry in the recipe.
- **CLI:** `--learned-normals MODEL` names a model. `--learned` looks at `$MATERIAL_LAB_MODEL`, in `share/material-lab/` beside the binary, and in `~/Library/Application Support/Material Lab/Models`, where the Mac app installs it. `scripts/install_cli.sh` installs one with the CLI (`--model PATH`, or the one in `third_party/moge/build`).
- **Local app builds:** the `xcodebuild` setting `MATERIAL_LAB_BUNDLE_MODEL=YES` compiles `third_party/moge/build/MoGe2Normals.mlpackage` into the app, for example to run the iPhone learned-geometry tests, which skip without a model. It is off by default. The packaging scripts turn it off and fail if a model gets into the app, image or archive (`scripts/check_no_model.sh`).

### Converting the model

```sh
cd third_party/moge
python3.11 -m venv .venv
.venv/bin/pip install torch==2.7.0 torchvision==0.22.0 "numpy<2.3" coremltools opencv-python-headless scipy pillow huggingface-hub tqdm click \
  "utils3d_moge @ git+https://github.com/EasternJournalist/utils3d-moge.git@62f09d58509485564e24d5d9f6aac9ee9ebc0c37"
git clone https://github.com/microsoft/MoGe.git src && git -C src checkout 74fbce054ebed49800de42d0ad0e83495065719a
curl -L -o model.pt https://huggingface.co/microsoft/moge-2-vits-normal/resolve/3e105a1bb4e1b8e432f7533703854b9397fd8905/model.pt
.venv/bin/python ../../scripts/convert_moge2_coreml.py --moge-src src --weights model.pt \
  --output build/MoGe2Normals.mlpackage --verify-image some-texture.png
```

The converter refuses weights whose SHA-256 does not match. It makes two changes, and each depends only on the fixed tile size:

- DINOv2's bicubic positional-embedding resize is evaluated once and stored as a constant, because Core ML has no bicubic upsample.
- MoGe's view-plane UV grids are precomputed.

Verification on a 518² brick photo against the **stock** PyTorch forward pass: mean angular difference **0.045°**, 99th percentile **0.23°** (fp16 Core ML). Warm prediction takes about 60 ms per tile on an M5 through the Python API.

## Model contract

- Input `image`: RGB, 518 × 518 (37 × 37 ViT patches, 1369 tokens).
- Output `normals`: `(1, 3, 518, 518)`, tangent space, +X right, **+Y up**, +Z toward the viewer.
- MoGe itself predicts OpenCV camera-space normals (x right, y down, z forward). The converted model already returns `(nx, −ny, −nz)`.
- User metadata: `materiallab.contract = tangent_normals_plus_y_v1`, plus `materiallab.weights_sha256` and `materiallab.moge_commit`.

A numeric check confirmed the convention on the brick photo. The tops of bricks just below the mortar face up (green +0.034) and the bottoms face down (green −0.045). The model correctly reads the mortar as recessed; the luminance heuristic reads pale mortar as raised.

## Tiling (all clients must match; `wrap_padded_rot180_detilted_v2`)

The core implements this contract as `PBRLabGuideTiler` (`PBRLabGuideTilerCreate`, `FillInput`, `AddPrediction`, `Finish`); the CLI and both apps only run the model, so their guide normals are identical for identical model output.

1. Let `N` be the square source size. The working size is `W = clamp(N, 518, 2072)`. Resample the sRGB source to `W × W` with a separable Lanczos-3 filter (widened by the scale factor when downsampling) that **wraps** across opposite edges when the recipe tiles and clamps otherwise.
2. Flatten low-frequency luminance on the working image: divide linear RGB by `exp(blur(log(L + 0.01)) − mean)` (three wrap-aware box passes of radius `W/16`, gain clamped to 0.5–2). Vignetting and uneven lighting are not geometry, but the estimator reads them as bowls; the core discards learned wavelengths that long anyway.
3. When tiling, pad the working image by `P = 259` on every side by wrapping (`W + 2P` square); otherwise `P = 0`. Tile origins along each axis start at 0 and step by 259 (50 % overlap), plus a final origin at `W + 2P − 518` when needed.
4. Run every tile twice: as is, and turned 180°. Turn the second prediction back and negate its x and y. Convert both to slopes `(nx/nz, ny/nz)` (nz ≥ 0.15, slopes clamped to ±4) and average them; bias fixed in the estimator's view (for example "the top recedes") cancels.
5. Fit and subtract, per tile, the window-weighted affine trend of each slope component (`a + b·u + c·v`, u and v the tile coordinates in [−½, ½]). A stationary texture has neither net tilt nor a uniform bowl across one tile; without this the per-view camera guesses stamp the tile grid into the height.
6. Weight each tile by `w(x, y) = s(x) · s(y)`, where `s(t) = max(sin²(π u), 10⁻⁶)` and `u = clamp((t + 0.5 − 48) / (518 − 96), 0, 1)`: a Hann window over the tile minus a 48-pixel margin, where a ViT's predictions bend. Accumulate the weighted unit normals `normalize(slope_x, slope_y, 1)`.
7. When tiling, fold the padded field onto the tile: for every working pixel, sum the unit-normalized accumulations at `P + x + kW` (k = −1, 0, 1) weighted by `f(u) = smoothstep((u + 0.5 − (P − 64)) / 128) · (1 − smoothstep((u + 0.5 − (P + W − 64)) / 128))`. `f(u) + f(u ± W) = 1` inside both cross-fades, so the field is exactly periodic.
8. Resample the `W × W` normal field to `N × N` bilinearly (wrapping when tiling), renormalize, and encode it as linear RGBA8: `round((n · 0.5 + 0.5) · 255)`, alpha 255.
With albedo repair (1.4.0) the tiler is given the repaired albedo (from `PBRLabConditionAlbedo`), so learned relief never reads the old seam.

9. Pass the result as `PBRLabInput.guide_normal_rgba8`, with `recipe.guide_normal_weight` in [0, 1]. The core integrates it to height (periodically when tiling), keeps the band between wavelengths of about 16 reference pixels and a fifth of the tile as form, uses it to orient the albedo-derived fine detail, and fuses both ([derivation](DERIVATION.md)). `height_polarity` −1 inverts the fused learned relief (1.4.0).

A 1K source runs 50 predictions (about 3 s on an M5 Neural Engine), a 4K source 162 (about 19 s). The 1.2.0 contract (`W = clamp(N, 518, 1036)`, clamped sine-window tiles, no padding) left a frame of edge predictions at the border and a blurred pillow in the height.

## Provenance

The `.pbrmaterial` manifest records the following. Clients also record `guide_normals` in `.pbrcapture` envelopes under the `capture` object.

- `recipe.guide_normal_weight` is always present in version 1.2.0 or later.
- When the weight is above 0, a top-level `guide_normals` object records:
  - `estimator`: `"moge-2-vits-normal"`
  - `contract`: `"tangent_normals_plus_y_v1"`
  - `weights_sha256` and `moge_commit`, taken from the model metadata
  - `model_file` (basename)
  - `compute_units`
  - `work_resolution`, `tiles` (tile positions; each runs in two orientations) and `tiling` (the contract name above)
  - `normals_sha256`: the SHA-256 of the guide RGBA8 bytes that were fed to the core

The CLI's `--save-guide-normals PNG` writes the guide exactly as fed to the core; `--guide-normals` reuses it without rerunning the model.

The Neural Engine runs in fp16, so results can differ slightly between chips and OS versions. Pass `--learned-cpu-only` (CLI) for a more reproducible run. The height provenance becomes `estimated_from_albedo_and_learned_normals`, or `learned_normals` when the preset is Flat.
