# Derivation model and provenance

Material Lab 1.6.0 is a deterministic, analytical image-to-map estimator. It accepts a color-managed, square, straight RGBA8 image in sRGB. The shared C++23 core converts sRGB channels to linear values for calculations. Unless the recipe asks for delighting, tiling or albedo repair, or guide normals explain lighting painted into the source ("Baked lighting" below), the albedo output is a byte-exact copy of the source.

## What the source can and cannot tell us

The height and normal of a photographed surface cannot be uniquely recovered from one color image. Lighting, pigment, specular reflection, shadows, and shape can create the same RGB pattern. MaterIA combines learned normal inference with integration and heuristic map construction. It also notes how hard it is to infer roughness from a single observation. Material Lab therefore calls its geometry pseudo-height and its AO heightfield AO. Presets are editable priors, not material recognition.

References:

- [MaterIA: Single Image High-Resolution Material Capture in the Wild](https://perso.telecom-paristech.fr/boubek/papers/MaterIA/MaterIA_lowres.pdf)
- Jimenez et al. 2016, *Practical Real-Time Strategies for Accurate Indirect Occlusion* (GTAO), and Intel's MIT-licensed [XeGTAO](https://github.com/GameTechDev/XeGTAO) reference for the bent-normal form
- Efros & Freeman 2001, *Image Quilting for Texture Synthesis and Transfer* (minimum-error boundary cut)
- Heitz & Neyret 2018, *High-Performance By-Example Noise using a Histogram-Preserving Blending Operator* (HPG)
- [glTF 2.0 material texture conventions](https://github.com/KhronosGroup/glTF/blob/main/specification/2.0/Specification.adoc)

## Algorithm (1.6.0)

Every spatial scale below is given in pixels at a **1024-pixel reference** and scales with the tile (`s = size / 1024`), so a 512² preview and a 4K export describe the same surface. This includes `ao_radius_pixels`.

1. **Source conditioning (optional, off by default).**
   - *Equalize* (`albedo_equalize`, 0–1) delights the image. It divides linear RGB by a smooth luminance field whose Gaussian scale is about 1/8 of the tile, pulls it toward the image mean luminance, and raises the gain to the chosen strength. Hue is preserved and the gain is clamped to 0.25–4×.
   - *Make tileable* (`seamless_blend`, 0–0.45 of the width per edge, sets the edge band) has two methods (`seamless_mode`):
     - **Seam cut** (default, `1`). This is a minimum-error boundary cut in the style of image quilting (Efros & Freeman 2001):
       - For each axis, the output uses an offset copy of the image near both opposite edges; the copy is continuous across the wrap. The original is used in the interior.
       - The offset is searched coarse-to-fine to align the texture with itself in the bands, for example a whole number of brick courses. The copy's own seam is kept outside the bands.
       - Each transition follows the lowest-difference path through its band, found by dynamic programming and feathered by only ±2 px.
       - Paths start and end at the same offset, so the other axis stays continuous.
       - Structured textures (brick, tiles, planks) keep crisp features instead of ghosted double edges. Pixels outside the bands are untouched.
     - **Blend** (`0`). A histogram-preserving half-period offset blend (Heitz & Neyret):
       - Each linear channel is Gaussianized through its empirical CDF.
       - Values are blended as `((1−w)·a + w·b) / √((1−w)² + w²)` and mapped back.
       - This preserves contrast in fine stochastic textures, such as noise, sand and grain, whose soft lighting drift would make a cut visible.
     - When a pattern's period does not divide the tile size, a defect somewhere is unavoidable. The cut hides it in one place; the blend spreads it as ghosting.
     - Comparison: [seam cut vs blend on brick](verification/tiling-seam-cut-vs-blend.png).
   - *Albedo repair* (`albedo_repair`, 1.4.0; CLI `--repair-albedo off|blend|quilt|auto`) is the explicit mode for a source that does not tile, for example an image whose wrap was hidden by an edge blend that left a smeared strip and a tone step. It always repairs both axes over a band of `seamless_blend` (0.12 of the tile per edge when unset), and the repaired albedo becomes both the exported albedo and the image every derived map and the learned estimator see.
     - **Quilt** is the seam cut above with these changes: the copy offset is searched within 3/8–5/8 of the tile (duplicated elements sit far from their twins); the cut cost includes the difference in local contrast, so a sharp region is not joined to a soft one; the cut stays in the inner half of the band, so the strip along the old wrap is replaced rather than threaded; the image is split at σ = max(4 reference px, band/8), with detail following the cut (feathered ±3 reference px) and the low band following the same cut feathered at its own scale, so tone differences never form a step and one region's low band is never paired with another's detail (which reads as a milky haze); and an axis is never skipped.
     - **Blend** is the histogram-preserving blend above, using the copy alone over the outer half of the band and blending across the inner half only.
     - **Auto** quilts, then measures the cut's visibility: its mean mismatch divided by that of ordinary neighbouring pixels in the band. Up to 4 the quilt is kept; above it auto uses the blend. Quilt is preferred because the blend softens and ghosts large discrete elements such as leaves, twigs and pebbles; on nine seamed 4K terrain albedos the quilt looked as good or better wherever it was kept.
     - Seam measures before and after (linear-light luminance) are recorded: *pixel* (opposite-edge step / mean adjacent step), *tone* (the same after a σ 8 reference-px blur, which exposes a lighting or colour step that an edge blend hides at pixel scale) and *detail* (fine contrast within 24 reference px of either wrap line / elsewhere; below 1 means a smeared strip).
   - Equalize runs before tiling, so lighting gradients do not become seams. Pseudo-height uses the conditioned image.
2. **Relief cue.** Compute Rec. 709 luminance in linear light and take its logarithm (`log(L + 0.01)`). Shading multiplies albedo, so the log makes the same relief give the same cue on dark basalt and pale limestone; 1.2.0 used linear differences, which flattened dark materials. Gaussian-approximating filters (three box passes each) at 2, 8 and 24 reference pixels split it into high, middle and coarse bands, weighted by the preset (stone 1.0 / 1.2 / 0.7).
   - *Detail evenness* (1.6.0, `detail_evenness`, CLI `--detail-evenness`, default 0, industrial presets 0.3–0.5). The high band's slope is dominated by a few strong edges (fastener rims, seams, scuffs), so a global amplitude prior leaves quiet regions such as paint or plate faces flat. Each pixel's high band is multiplied by (tile rms / local rms over a 16 reference-px window)^evenness, clamped to 1–4×: quiet regions are lifted, busy ones never lowered, and the prior still sets the overall amplitude afterwards. A test panel with faint noise on one half and strong bars on the other gives the quiet half 13 % of the normal tilt at 0 and 20 % at 0.5, at the same rms slope. Flat produces no inferred relief; with `substrate_relief` > 0 (1.5.0, CLI `--substrate-relief`, default 0) it gets a deterministic, image-seeded periodic noise at ~1.4 and ~10 reference px, scaled to an rms slope of 0.035 × `substrate_relief` — the unevenness of printed film, paint or cover glass, never the artwork.
3. **Relief amplitude is a prior.** The inferred field is scaled so that its root-mean-square surface slope equals the preset target × `height_strength` / 0.22 (stone 0.30, organic 0.26, fabric 0.20, coated metal 0.12, bare metal 0.09). The photo decides the *shape*; the target decides how deep it is, independent of albedo contrast or resolution. `height_polarity` sets the sign. Coated metal (1.4.0) weights the bands 0.6 / 0.5 / 0.15 so panel seams become grooves with width, deep enough for GTAO; at 1.3.0's 0.05 target a panelled deck had AO ≈ 0.99.
3a. **Mid-scale relief floor (1.5.0).** Seams, fasteners, chips and dents (4–30 mm) are what remains of a surface a few metres away; a photograph's relief cue is dominated by grain, which averages flat there. The physical scale comes from `tile_metres` (CLI `--tile-metres`; 0 = unknown, taken as 1 m). When the 4–30 mm band (difference of Gaussians at σ 2 mm and 15 mm, at most a 1/8 of the tile) carries less than `mid_relief_share` of the rms slope (default 0.35, 0 off, flat 0), the photo's own band, oriented as the albedo detail, is added (secant search on its amplitude, ≤ 5 steps) until it does, and the surface returns to its previous rms slope: the preset prior still sets the amplitude, only its distribution over scales changes. The manifest records the share before and after (`relief.mid_relief_share_before/after`). It runs after the learned fusion, so it applies with and without guide normals.
4. **Learned geometry (optional).** With guide normals (MoGe-2, [learned normals](LEARNED_NORMALS.md)) and weight `w`:
   - The guide slopes are integrated to height with a multigrid Poisson solver, **periodic when tiling** (Neumann otherwise). The CLI already delivers a periodic guide field when tiling.
   - *Form* is the learned height band-limited to wavelengths between the **crossover** (Gaussian σ = 3 reference px, wavelength ≈ 16 px) and σ = tile/20. Longer wavelengths are estimator bias (bowls, tilt) or image composition and would repeat visibly in a tiled texture; shorter ones are beyond the estimator's resolution.
   - *Detail* is the albedo relief cue above the crossover. Its sign comes from the learned field: the two are correlated in the σ 3–8 px band, where both are reliable, and when |correlation| ≥ 0.1 the learned sign wins. Recessed dark pores and raised dark pebbles are therefore both handled.
   - The form's share of the slope energy is 3 × (the learned form's own rms slope) / target, capped at 0.7. An estimator that sees an almost flat surface contributes little form instead of having its noise amplified.
   - The fused field `(1 − w)·heuristic + w·(√share·form + √(1 − share)·detail)` is scaled to the target rms slope. This is a frequency split in height rather than reoriented normal mapping, so height, normals, AO and the diagnostics all describe one surface.
   - Flat preset: the learned band alone, in the estimator's own units.
   - **Learned amplitude (1.6.0, `learned_form_amplitude`, CLI `--learned-form-amplitude`, default 1, 0 = the 1.5.0 fusion above).** Rescaling the fused field to the preset target threw away what the estimator measured. On 2048² generated sources (which the estimator sees at full resolution), the guide normals of a riveted plate have an rms slope of 0.13 and of a perforated panel 0.26; 1.5.0 exported them at 0.044 and 0.072 with the painted-metal preset, so rivets, seams and perforations had a third of their learned depth and AO stayed white. Half or more of that slope lies in walls finer than the σ 3 px crossover. With amplitude *a*:
     - *Form* is the whole learned band below σ = tile/20 (no crossover blur), scaled so its rms slope is *a* × the rms slope of the guide normals themselves (read from the normals, not the integrated height, because the multigrid integration loses part of the steepest walls), at most 0.5. The form is never amplified beyond the estimator.
     - *Detail* is the albedo relief cue finer than σ 1.5 reference px, scaled to the whole preset target (it no longer gives up slope to the form). Between 0 and 1 both move linearly from their 1.5.0 shares.
     - The fused field's rms slope is √(form² + detail²) instead of the target. `relief.learned_form_rms_slope` records the guide's slope.
     - A measured guide keeps its own rules (below).
   - `height_polarity` −1 inverts the learned form and the learned-oriented detail as well (1.4.0; 1.3.0 ignored polarity at guide weight 1). The manifest's `relief.detail_polarity` is the sign actually applied to albedo detail.
5. **Geometry and height.** The optional 8-bit relief mask scales the geometry (0 removes it). `normal_strength` then scales the whole surface, so it changes normals, AO, the diagnostics and the recorded height span in every mode. An authored 16-bit height replaces inference and is exported byte-exact (full range = 8 reference px of depth × `normal_strength`). Estimated height is exported **range-normalized**: the 0.5–99.5 % range of the geometry maps linearly onto 0.01–0.99, and the few outlying pits and peaks are compressed (monotonic, never clamped) into the outer 1 % at each end (1.5.0; 1.3.0–1.4.0 mapped the extreme points to 0 and 65535, so a handful of pits set the depth of the whole tile). The manifest records `relief.height_span_tile_widths`, the depth of a unit height step in the linear bulk, in tile widths. A flat result is a constant 0.5.
6. **Normal.** A Scharr derivative of the geometry (pixels of depth) gives the tangent normal `normalize(−∂h/∂x, −∂h/∂y, 1)`.
   - The default encoding is **+Y / green-up** (glTF, OpenGL, Blender). Image rows grow downward, so height that rises toward the bottom of the image faces up and encodes green > 128.
   - `normal_y_down` encodes −Y / green-down (DirectX, Unreal) by flipping only green.
   - **1.0.0 bundles** encoded green-down while claiming +Y. Re-derive them, or flip green on import.
7. **Ambient occlusion.** GTAO's cosine-weighted slice integral is evaluated on the same geometry, viewed from +Z, deepened by 3 × `ao_strength` (a heightfield misses sub-texel occlusion and undercuts):
   - Sampling: eight two-sided slices (16 horizon directions) and twelve bilinear taps per side, placed exactly on each slice line, out to `ao_radius_pixels` × s. From a 16 px radius the taps are spaced quadratically (XeGTAO's sample distribution power 2), uniformly below 4 px, and in between the power moves from 1 to 2; the outer 40 % of the radius fades a tap's horizon toward the hemisphere limit, so far occluders never switch on at a hard edge (1.6.0; 1.5.0 used eight uniform taps). A radius of 24–32 reference px therefore reaches broad valleys (pressed ribs, quilting, tile bevels) without losing thin grooves.
   - Horizons are clamped to the normal's hemisphere.
   - Each pixel is normalized by its own unoccluded integral, so open planes of any slope are exactly 1.
   - The optional bent normal uses the analytic XeGTAO cosine-weighted form.
   - Every cosine and sine is derived through exact angle-addition identities. A polynomial acos (error < 7e-5 rad) supplies only the angle-linear term.
8. **Diagnostics.** Curvature is the mean of the geometry minus its local average at 2 and 8 reference px, in reference pixels of depth. Cavity and convexity are its negative and positive parts × 1.5, edge its magnitude × 2.25, and slope is 2 × the gradient (tangent), clamped.
9. **Roughness.** Perceptual roughness starts at the prior (`roughness_base`) and varies with a standardized cue: concavity (crevices hold dust and weather matte; exposed convex faces are abraded smoother, weight 0.45), luminance micro-contrast (granular and broken surfaces scatter more, 0.35) and fine luminance relative to its surroundings (bright mineral facets and cleavage planes read glossier, −0.30). The roughness standard deviation is 0.25 × `roughness_variation` (default 0.3 for non-flat presets), clamped to the preset's physical range (stone 0.45–0.98, organic 0.35–0.95, fabric 0.6–1.0, coated metal 0.15–0.75, bare metal 0.08–0.6; the prior itself is always allowed). The mean stays at the prior unless clamping shifts it. **Albedo independence (1.5.0):** every cue is read from the photograph, so dark paint would otherwise always be rough. When the correlation of roughness with luminance (blurred at 2 reference px) exceeds `roughness_albedo_limit` in magnitude (default 0.45, 1 off; CLI `--roughness-albedo-limit`), the luminance-explained part is scaled down to the limit with the residual taking the remaining variance, keeping the mean, the standard deviation and the sign; `relief.roughness_albedo_correlation_before/after` record it.
10. **Metalness.** Metalness is never inferred. ORM is available only after metalness is explicitly assigned. Its channels are R = AO, G = perceptual roughness, B = assigned metalness.
11. **Baked lighting (1.6.0, `baked_light_removal`, CLI `--baked-light-removal`, default 1, flat 0).** Generated and photographed colour maps often carry the shading of their own relief: a highlight on one side of each rivet, a shadowed rib flank, darker steep puff edges. With guide normals the learned relief predicts that shading. Under one distant light, n·l of a gently sloped surface is about l<sub>z</sub>(1 − |g|²/2) − l<sub>x</sub>g<sub>x</sub> − l<sub>y</sub>g<sub>y</sub>, so in log luminance the shading is linear in the two slope components and the squared slope.
    - Those three features of the learned height, and the height itself, are band-passed (σ 2–128 reference px) and fitted to the band-passed log luminance by least squares. The height term stands in for occlusion, crevice dirt and holes, which are albedo that legitimately follows relief (and which the AO map reproduces); it is fitted but never removed. A positive squared-slope weight (steep = brighter) is not n·l shading and is dropped.
    - `relief.baked_lighting` is the share of the band's variance the n·l part explains (−1 without a guide). Removal starts at 0.03 and is complete at 0.10; the n·l part × `baked_light_removal` × that ramp is divided out of linear RGB (hue kept, gain clamped to ¼–4×), recorded as `relief.baked_lighting_removed`.
    - The relief, the learned form and the mid-relief floor are all read from the shaded image first, so the painted light still shapes the geometry; only the exported albedo and the roughness cues are de-lit.
    - An authored normal map with an authored albedo is measured but never changed. On the six generated test sources (see "Industrial presets") the core found 0.49 (ribbed wall), 0.25 (riveted plate), 0.18 (moulded tiles), 0.14 (quilting), 0.11 (rubber studs) and 0.02 (perforated panel, whose dark holes are occlusion, not n·l, so its albedo is left alone). Refitting the exported albedo against the same guide, the n·l share fell from 0.36 to 0.04 (ribbed), 0.29 to 0 (riveted), 0.17 to 0.01 (tiles), 0.10 to 0.01 (rubber) and 0.08 to 0.01 (quilting). A synthetic relief lit from the upper left (core test) gives 0.85, and the albedo's correlation with the light falls from 0.44 to 0.04.

The tile option wraps all local filters, the Poisson solve and all samples. Opposite-edge differences are reported separately: height value and first-gradient differences, and linear-light albedo differences. Wrapping a filter does not make a non-seamless source seamless; use `seamless_blend` for that.

The core derives in parallel across rows, using worker threads plus the calling thread. Results are bit-identical to a serial run, and the progress callback only runs on the calling thread. A 1024² stone derivation with bent normals takes about 0.1 s in an optimized build on an M5 (10 cores); 4096² takes about 7 s.

### What changed from 1.5.0

- Learned amplitude, baked lighting, detail evenness and the GTAO sampling above; the default `ao_radius_pixels` is 16 (was 10).
- New recipe fields are optional in manifests (absent means the preset defaults); `--learned-form-amplitude 0 --baked-light-removal 0 --detail-evenness 0` restores the 1.5.0 fusion and albedo (AO sampling stays 1.6.0).
- Nine industrial presets (below).
- CLI 1.5.0 reads normal, guide and other data-map PNGs without colour conversion. Earlier CLIs gamma-encoded maps tagged gAMA 1.0, which is how Material Lab writes them: a re-used `--save-guide-normals` file or a bundle's `normal.png` passed to `--normal-map` came back with a flat 128 as 188.

Measured on six 2048² generated colour maps of manufactured surfaces (1 m tiles, learned normals, `--repair-albedo auto --bent-normal`), core 1.5.0 with the nearest 1.5.0 presets against core 1.6.0 with the industrial presets ([measure_bundle.py](../scripts/measure_bundle.py); height rms in mm per band; tilt in degrees):

| Source | 1.5.0 preset → 1.6.0 preset | Height span mm | Mid 4–32 mm rms | Tilt p50 / p90 | AO < 0.9 | Cavity > 0.1 |
| --- | --- | --- | --- | --- | --- | --- |
| Ribbed pressed panel | painted-metal → painted-sheet-metal | 1.69 → 3.96 | 0.119 → 0.292 | 0.7 / 2.9 → 1.6 / 9.3 | 0.4 % → 12.8 % | 5 % → 11 % |
| Riveted plate | painted-metal → riveted-plate | 1.67 → 4.19 | 0.087 → 0.191 | 0.3 / 2.6 → 1.2 / 3.9 | 0.5 % → 7.4 % | 2 % → 7 % |
| Perforated panel | painted-metal → perforated-sheet | 0.77 → 3.01 | 0.091 → 0.347 | 1.3 / 4.3 → 4.0 / 24.8 | 0.0 % → 38.0 % | 11 % → 22 % |
| Rubber stud floor | rubber → rubber-flooring | 3.29 → 2.01 | 0.323 → 0.200 | 4.3 / 11.0 → 4.4 / 18.3 | 3.5 % → 32.7 % | 25 % → 26 % |
| Moulded ceiling tiles | plastic → moulded-tile | 1.09 → 4.54 | 0.055 → 0.240 | 0.3 / 1.6 → 2.6 / 9.0 | 0.0 % → 14.1 % | 1 % → 12 % |
| Quilted insulation | canvas → quilted-insulation | 3.31 → 1.89 | 0.252 → 0.184 | 6.6 / 11.6 → 6.6 / 11.8 | 18.4 % → 27.8 % | 21 % → 22 % |

The rubber floor's 1.5.0 height was mostly its painted light (studs read as dents on one side); in 1.6.0 the studs are raised discs with rims and the light is out of the albedo. The quilting's 1.5.0 span came from amplified estimator noise; neither version recovers the puffs (see "Industrial presets").

### What changed from 1.4.0

- Mid-scale relief floor (`mid_relief_share`, `tile_metres`): grain-dominated photos keep 4–30 mm relief at the same rms slope. A 256² stone test image goes from a 0.27 to a 0.35 share at an unchanged 0.30 rms slope.
- Roughness/albedo decorrelation (`roughness_albedo_limit`): the same image's roughness/luminance correlation −0.65 → −0.45, mean and spread kept.
- Robust height range with compressed tails: outliers no longer set the tile's height depth.
- Flat-preset substrate relief (`substrate_relief`, off by default).
- New manifest fields are optional (absent means the preset defaults); the CLI and the Mac app record them. Defaults change 1.4.0 output for every non-flat preset; set `--mid-relief-share 0 --roughness-albedo-limit 1` for the 1.4.0 relief and roughness distribution (the height range is always robust).

### What changed from 1.3.0

- Explicit albedo repair (`albedo_repair`) with repaired-albedo provenance, hashes and seam measures; the CLI runs learned inference on the repaired albedo.
- `height_polarity` flips learned relief.
- Coated metal relief target 0.05 → 0.12 and band weights 0.65 / 0.25 / 0 → 0.6 / 0.5 / 0.15.
- Legacy `seamless_blend` without `albedo_repair` is unchanged.

### What changed from 1.2.0

| 1.2.0 | 1.3.0 |
| --- | --- |
| Learned height clamped to 0–1: plateaus and a flat normal map where it saturated; `normal_strength` had almost no effect | Geometry kept in pixels of depth, height range-normalized with its span recorded; `normal_strength` scales the surface in every mode |
| Guide weight 1 replaced all albedo detail by the smooth learned field; AO ~1, cavity black | Learned form + albedo detail split at a documented crossover; learned field orients the detail |
| Relief read from linear luminance: dark materials nearly flat | Log luminance and an explicit rms-slope prior per preset |
| Spatial scales in source pixels: a 4K texture had a quarter of the relief scale and AO radius of its 1K version | All scales at a 1024 reference |
| AO saw relief 4× deeper than the normals | AO sees the normal-map surface × 3 × `ao_strength` |
| Roughness ≈ constant (±0.01) | Cue-driven roughness within a preset range, std 0.25 × variation |

## Industrial presets (1.6.0)

Nine library presets for manufactured surfaces, tuned on the six sources above with learned normals; each keeps its relief prior's band weights and roughness range. Height is `height_strength` (0.22 = the prior's target slope), AO the radius (reference px) and strength.

| Preset | Prior | Height | Roughness ± variation | AO radius / strength | Evenness | Metalness | Measured on |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `painted-sheet-metal` | coated metal | 0.16 | 0.45 ± 0.25 | 24 / 1.0 | 0.5 | — | ribbed panel: AO < 0.9 12.8 %, tilt p50 1.6° |
| `bare-sheet-metal` | bare metal | 0.14 | 0.35 ± 0.30 | 20 / 1.0 | 0.4 | 1 | ribbed panel (stand-in), see below |
| `riveted-plate` | coated metal | 0.18 | 0.50 ± 0.25 | 24 / 1.0 | 0.5 | — | riveted plate: AO 7.4 %, p50 1.2° |
| `perforated-sheet` | coated metal | 0.14 | 0.45 ± 0.20 | 24 / 1.2 | 0.3 | — | perforated panel: AO 38 %, p90 24.8° |
| `grating` | bare metal | 0.20 | 0.45 ± 0.30 | 32 / 1.3 | 0.3 | 1 | perforated panel (stand-in), see below |
| `rubber-flooring` | organic | 0.14 | 0.85 ± 0.15 | 24 / 1.1 | 0.4 | — | stud floor: AO 32.7 %, p50 4.4° |
| `quilted-insulation` | fabric | 0.16 | 0.90 ± 0.15 | 28 / 1.0 | 0.3 | — | quilting: AO 27.8 %, p50 6.6° |
| `technical-fabric` | fabric | 0.16 | 0.80 ± 0.20 | 16 / 1.0 | 0.3 | — | quilting (stand-in), see below |
| `moulded-tile` | coated metal | 0.16 | 0.60 ± 0.20 | 24 / 1.1 | 0.5 | — | ceiling tiles: AO 14.1 %, p50 2.6° |

None of the six sources is a bare metal sheet, a grating or a flat technical fabric; those three presets were checked on the nearest source only: `bare-sheet-metal` on the ribbed panel (AO < 0.9 10.9 %, tilt p50 1.6°), `grating` on the perforated panel (40.4 %, p90 24.7°), `technical-fabric` on the quilting (28.6 %, p50 6.6°). The core change alone (1.6.0 with the 1.5.0 presets) already gives most of the depth (spans 4.04, 4.11, 3.05 and 4.67 mm for the ribbed, riveted, perforated and tile sources); the presets add the wider AO and the face detail. Painted surfaces leave metalness unassigned (a dielectric coat); the two bare-metal presets assign 1.

Still weak: a quilted blanket whose puffs are painted in as soft shading but which the learned estimator sees as flat (guide rms slope 0.02) keeps only its seams and weave; the albedo's coarse band does not reach the puff scale (about 170 mm here), and nothing de-lights the puffs.

## Exports

- Albedo is an sRGB PNG.
- The tangent normal is a linear RGBA8 PNG with alpha 255. The manifest records its convention (`normal_convention`: `+Y` or `-Y`).
- Roughness, AO, and the diagnostic scalar maps are replicated grayscale linear RGBA8 PNGs with alpha 255.
- Height is a normalized single-channel 16-bit PNG.

The material manifest holds map and source hashes, the algorithm version, every recipe parameter, the semantic label, map encodings, and provenance. Review a bundle before any engine-specific import.

The source alone does not determine intrinsic roughness, metalness, specular F0, emission, opacity, thickness, physical depth, or gameplay properties. Normal-variance filtering for rendering is an engine concern and is kept separate from authored roughness.

## Material operations (CLI 1.4.0)

Layering, variants and larger tiles start from derived materials, not photos (`core/src/MaterialOps.cpp`; C API under "Material operations" in `PBRMaterialLab.h`). Each builds a new albedo, relief, roughness and metalness, then re-derives every geometry-dependent map with `PBRLabDerive`, passing the relief as an authored height and the roughness and metalness as authored maps. Normals, AO, cavity, convexity, slope, edge, bent normal and ORM therefore agree with the new relief, and the derivation algorithm (1.5.0) is unchanged. Reliefs are handled in physical units: a bundle's height times its `relief.height_span_tile_widths`. The re-derivation sets `normal_strength` so the new height spans the new depth (8/1024 tile widths per unit). A relief deeper than 1/8 of the tile is refused.

### Layers

`top` over `base` through a mask, at the base's size (a top of another size is resampled, bilinear and wrapped):

- `height`: top where the base is high, `smoothstep(threshold ± softness)` of the base's normalised height. `invert` puts it in the hollows instead (dust, water, moss in mortar).
- `slope`: top where the base is steep. Steepness is the slope angle / 90°, from the base relief (wrapped central differences). Inverted, the top sits on flat ground (snow, sand).
- `noise`: seeded value-noise fBm, five octaves, with an integer number of cells per tile (`scale`) so it tiles. `contrast` is applied about 0.5, then the smoothstep.
- `image`: a painted mask, grey values as data (255 = top). It is resampled to the base size and mapped by a linear ramp over `threshold ± softness`, so the defaults (0.5 ± 0.5) use it as painted.

`height_blend` (0..0.95) adds the height-aware term inside the transition: with mask m and normalised heights hT, hB, the top weight is `clamp(0.5 + (m + d·4m(1−m)·(hT − hB) − 0.5) / (1 − d))`. The higher layer wins where the mask is undecided and the edge sharpens, but the top is always fully present where m = 1 and absent where m = 0. With d = 0 the weight is the mask.

The weight w blends:

- albedo in linear light, and alpha;
- roughness and metalness linearly (a material without ORM has metalness 0);
- the reliefs, each measured from its own lowest point.

Normals are re-derived from the blended relief by default. `normal_blend = reoriented` instead blends each pixel's normal from the base normal to the reoriented-normal blend (Barré-Brisebois and Hill) of the top's normal map onto it, keeping the top's own fine normal detail; AO and the diagnostics still come from the blended relief.

### Variants

A seed draws, in a fixed order with splitmix64, uniform shifts within the given maxima: hue rotation about the grey axis in linear light (default ±6°), chroma (±8 %) and brightness (±6 %) scales, a roughness offset (±0.05) and a relief-depth scale (±15 %). A random tile offset (tileable materials) and, if asked, a quarter turn and mirror are applied identically to every map before the re-derivation, so the normals follow the rotation. The same seed gives the same variant on every machine. `--variant-strength` scales all the maxima.

### Larger tiles

`--large-tile 2|4` synthesises a 2×2 or 4×4 area that tiles at its own size without the source's period, by histogram-preserving tiling and blending (Heitz and Neyret, "High-Performance By-Example Noise using a Histogram-Preserving Blending Operator", 2018):

- A periodic lattice of squares, `1/patch` per source tile (default 2), each split into two triangles. Every vertex draws a random integer offset into the (tileable) source.
- Each output pixel reads the source at its three vertices' offsets, with barycentric weights raised to `sharpness` (default 4) and normalised.
- Albedo R, G, B, roughness, height (16-bit) and metalness are each Gaussianised through their own histogram. The three samples are blended and divided by the weights' L2 norm, so the variance is kept, then mapped back through the inverse histogram: the output keeps each map's histogram. Alpha is blended linearly.
- Every map uses the same offsets and weights, so albedo, relief and roughness stay registered.
- The relief keeps its physical depth: the span in tile widths of the larger tile is divided by the tile count. `ao_radius_pixels` is divided and `tile_metres` multiplied by it, so AO keeps its physical radius.

Like any patch-based method, it suits stochastic surfaces (stone, concrete, plaster, ground, fabric weave) best. Strongly structured ones (brick courses, tiles, planks) are scrambled at patch edges; use `--large-tile-patch 1` (whole-tile patches) or variants for those. Each channel is Gaussianised separately, without the original's PCA decorrelation, so rare colour combinations can shift slightly.

## Learned geometry

Single-image SVBRDF estimators lead the state of the art in *quality*: ControlMat, MaterialPicker, DualMat, HiMat. None has permissively licensed weights, and they generate plausible maps rather than deterministic estimates. Material Lab therefore accepts **MoGe-2 ViT-S normals** as an optional guide input rather than a replacement for the analytic pipeline. The model is not included, because its weights are licensed for non-commercial use ([licence](LEARNED_NORMALS.md#licence)):

- The converted Core ML model returns +Y tangent normals for 518² tiles; tiles are blended at a working size of up to 2072² (wrap-padded and folded back when tiling) and resampled to the source ([contract and tiling](LEARNED_NORMALS.md)).
- The core integrates the guide slopes to height (periodic when tiling), keeps its reliable band as large-scale form, lets it orient the albedo-derived fine detail, and fuses both by `guide_normal_weight` (0 = analytic only, 1 = learned form and orientation with albedo detail). GTAO, cavity, roughness and every other map then use the fused geometry.
- The manifest records the model hashes, compute units and tiling, because Neural Engine fp16 output can vary by chip.

Other models that are use-restricted or unclear are avoided without legal review: Stable Diffusion-derived normal and delight models (OpenRAIL++ lineage), DSINE, non-commercial Depth Anything variants, and Marigold weights.

## Measured form (LiDAR depth)

`PBRLabInput.guide_normals_measured` marks guide normals as measured surface slopes (back-projected depth) rather than a learned estimate. The algorithm version is unchanged: without the flag, output is identical to 1.5.0.

- The form band keeps wavelengths up to a quarter of the tile (instead of a twentieth). The caller has already removed the surface plane.
- The form keeps its measured slope and its own sign. It is not rescaled to the preset's target slope, and `height_polarity` does not flip it.
- Albedo detail is scaled to fill the rest of the target slope, `sqrt(max(target² − form², (0.35·target)²))`, so the photo always adds some fine detail.
- `PBRLabDerivationInfo.measured_form_rms_slope` reports the measured form's rms slope.

On iPhone, Material Capture streams unfiltered LiDAR depth while the user frames the shot. When the shutter is pressed it averages the frames of the preceding second (`DepthStack`):

- Frames more than 12 mm (mean) away from the newest one are dropped as taken before the phone settled.
- Each pixel takes a median-centred robust mean of its readings.
- Confidence falls with how few frames saw the pixel and how far the readings scatter beyond the expected noise (4 mm + 0.5 % of range). Pixels below 0.3 confidence become holes.

The averaged depth is stored beside the capture (`depth.mld`), because re-embedding edited depth in the photo would drop the camera calibration. With learned geometry on as well, slopes below the depth's resolution come from MoGe-2 and the rest from LiDAR. The crop's real width and height come from straight-line fits along the grid rows and columns of the back-projected crop. That width is the tile size whenever the recipe's own Tile size is 0. Bundles record all of this in a top-level `depth` section, including `height_span_mm`.

### Measured guides from other scanners (`--guide-measured`, CLI 1.4.0)

The CLI takes a scanner's output as measured form, the way Material Capture uses LiDAR, with `PBRLabInput.guide_normals_measured` set:

- **A tangent normal map** (colour image, +Y; `--guide-measured-dx` for green-down) is used as the guide.
- **A depth or height map** (grey, 8- or 16-bit, white = near) is converted by `PBRLabMeasuredDepthToGuideNormals`:
  - `--measured-depth-mm` gives the depth that black..white spans, and `--tile-metres` the tile width.
  - A least-squares plane is removed, then slopes are taken by central differences, clamped at the edges (a scan does not wrap).
- **Both are resampled to the derivation size.** Crop the scan like the photo.
- **With `--learned`,** the guides are combined like the iPhone's (`PBRLabSplitGuideBands`, a port of `DepthStack.splitBands`): the measured slopes, plus the learned slopes above a box-blur cutoff of size/64 px. `guide_normals.combination` is then `measured_form_learned_detail_v1`, and both inputs' hashes are kept.
- **The manifest records a top-level `depth` section** with `source: "external_scan"`: the scan's `file`, `sha256`, `kind` (`depth` or `normal`), `size_px`, `depth_range_mm` and `plane_removed` (depth), `measured_form`, `learned_detail`, `measured_form_rms_slope`, and `height_span_mm` when the tile size is known. The validator requires guide provenance with it.

## Scope of validation

Core tests always run with assertions, including Release builds. They check:

- flat color, painted checkerboard, and authored bump and pit;
- the +Y ramp convention and the DirectX flip;
- zero normal strength;
- normal sign and length;
- unoccluded tilted planes, and pit occlusion;
- ORM gating and mask suppression;
- seam removal, and contrast preservation in the histogram blend zone;
- equalization of a lighting ramp;
- roughness following micro-contrast, its spread following `roughness_variation`, and the preset range;
- periodic learned integration (no border frame, no wrap seam) and full-range height without clamping;
- learned detail orientation, fine-detail preservation in fused geometry, and `normal_strength` in learned mode;
- relief amplitude independent of albedo brightness and resolution, and AO radius scaling with the tile;
- threaded determinism at 1K and with guide normals;
- cancellation, malformed input, and out-of-range parameters.

CLI validation checks manifest fields and map hashes. GUI, simulator, physical camera, and device link tests have distinct evidence levels; a build does not validate a real iPhone camera or network permission flow.

## Native detail (1.7.0)

Every spatial scale in the core is defined at a 1024-pixel reference and scaled with the tile, so a 512 preview and a
4K export describe the same surface. That keeps a material consistent across sizes, but it also means a 4K export
carries no roughness detail finer than a 1K one: the roughness cues (micro-contrast, facets, curvature) are blurred at
reference radii, which are 4 pixels wide at 4096.

`native_detail` (0–1, default 0) adds a second micro-contrast cue measured at the map's own resolution (a 1-pixel
high-pass of log luminance, rms over 1 pixel). It is standardised and added to the roughness cue with weight
`2 × native_detail` before the cue is standardised again, so the roughness keeps its preset mean and spread. The
albedo-independence step then applies as before. It changes nothing at 1024 or below, and nothing at all when 0.
Normals, height, AO and the masks are untouched. Measured on a 4096² teak photograph (wood-planks preset): the
roughness map's finest-octave rms share rises from 0.061 to 0.182, while the albedo's is 0.535. Normals already carry
the photo's finest octave (1.1× the albedo's share).

CLI: `--native-detail 0..1`. Manifests record the field only when it is set, so 1.6.0 bundles are unchanged.
