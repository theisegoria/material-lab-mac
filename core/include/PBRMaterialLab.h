#ifndef PBR_MATERIAL_LAB_H
#define PBR_MATERIAL_LAB_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Version 1.7 ABI. Version 1.7 appended native_detail to PBRLabRecipe, which
// PBRLabMaterialPreset embeds by value. All buffers in a PBRLabResult remain owned by the result.
// Derivation uses internal worker threads; the progress callback runs only on the calling thread.
typedef enum PBRLabPreset {
    PBRLabPresetFlat = 0,
    PBRLabPresetStone = 1,
    PBRLabPresetFabric = 2,
    PBRLabPresetOrganic = 3,
    PBRLabPresetCoatedMetal = 4,
    PBRLabPresetBareMetal = 5
} PBRLabPreset;

typedef enum PBRLabMapKind {
    PBRLabMapAlbedo = 0,
    PBRLabMapHeight = 1,
    PBRLabMapNormal = 2,
    PBRLabMapRoughness = 3,
    PBRLabMapAO = 4,
    PBRLabMapCavity = 5,
    PBRLabMapConvexity = 6,
    PBRLabMapSlope = 7,
    PBRLabMapEdge = 8,
    PBRLabMapBentNormal = 9,
    PBRLabMapORM = 10
} PBRLabMapKind;

typedef enum PBRLabPixelFormat {
    PBRLabPixelFormatRGBA8SRGB = 1,
    PBRLabPixelFormatRGBA8Linear = 2,
    PBRLabPixelFormatR16UNormLE = 3
} PBRLabPixelFormat;

typedef struct PBRLabInput {
    const uint8_t *rgba8;            // Straight RGBA8, tagged sRGB; alpha is retained in albedo.
    size_t rgba_row_bytes;
    const uint8_t *relief_mask_r8;    // Optional suppression mask: 0=flat, 255=keep inferred relief.
    size_t relief_mask_row_bytes;
    const uint8_t *height_override_r16; // Optional authored height, R16 UNorm little-endian. Overrides inference and mask.
    size_t height_override_row_bytes;
    uint32_t width;
    uint32_t height;
    // Added in 1.2.0. Optional guide normals (e.g. from a learned estimator), tangent space, +Y / green-up,
    // linear RGBA8, same size as the source. Integrated to height and blended by guide_normal_weight.
    const uint8_t *guide_normal_rgba8;
    size_t guide_normal_row_bytes;
    // Authored inputs (the derivation is unchanged when they are absent): artist-made maps, same size as the
    // source, that replace the derived ones. Normal: tangent space, +Y / green-up, linear RGBA8; unless
    // height_override_r16 is set it is also integrated into height at full weight (in place of guide normals), so
    // height, AO and the masks agree with it. Roughness, AO (255 = unoccluded) and metalness: linear R8.
    // Metalness needs recipe.assigned_metalness_enabled (it fills the ORM blue channel).
    const uint8_t *authored_normal_rgba8;
    size_t authored_normal_row_bytes;
    const uint8_t *authored_roughness_r8;
    size_t authored_roughness_row_bytes;
    const uint8_t *authored_ao_r8;
    size_t authored_ao_row_bytes;
    const uint8_t *authored_metalness_r8;
    size_t authored_metalness_row_bytes;
    // Nonzero when the guide normals are measured surface slopes (e.g. back-projected LiDAR depth) rather than a
    // learned estimate: the guide's form then keeps its measured amplitude down to a quarter of the tile, and only
    // the albedo detail is scaled to the preset's target slope (see docs/DERIVATION.md, "Measured form").
    uint32_t guide_normals_measured;
} PBRLabInput;

typedef struct PBRLabRecipe {
    PBRLabPreset preset;
    float height_strength;           // Relief amplitude: scales the preset's target rms slope (0.22 = the target).
    int32_t height_polarity;          // +1 raised bright detail; -1 inverted.
    float roughness_base;            // Perceptual roughness prior, [0,1].
    float roughness_variation;       // Roughness spread, [0,1]: standard deviation 0.25 x this within the preset range.
    float ao_radius_pixels;          // Heightfield horizon radius in pixels of a 1024 reference (scales with the tile).
    uint32_t tile_wrap;              // Nonzero wraps all spatial filters and horizon samples.
    uint32_t assigned_metalness_enabled;
    float assigned_metalness;        // Artist assignment only, [0,1].
    uint32_t bent_normal_enabled;    // Nonzero emits PBRLabMapBentNormal.
    // Added in 1.1.0. PBRLabDefaultRecipe fills these with values that leave the source untouched.
    float normal_strength;           // Scales the estimated surface depth (normals, AO, diagnostics, height span), [0,16].
    uint32_t normal_y_down;          // Nonzero encodes -Y / green-down (DirectX) normals; zero is +Y / green-up (glTF, OpenGL).
    float ao_strength;               // Relief exaggeration seen by the GTAO horizon search, [0,4]; 0 disables occlusion.
    float albedo_equalize;           // Low-frequency lighting removal from albedo and inferred relief, [0,1]; 0 is off.
    float seamless_blend;            // Offset cross-fade width per edge as a fraction of the size, [0,0.45]; 0 is off.
    // Added in 1.2.0.
    float guide_normal_weight;       // Weight of learned form and detail orientation over pure albedo relief, [0,1]; needs guide normals.
    uint32_t seamless_mode;          // With seamless_blend > 0: 1 (default) = aligned minimum-error seam cut, best for
                                     // structured textures (brick, tiles, planks) and most photos; 0 = histogram-
                                     // preserving blend, for fine stochastic textures with soft lighting drift.
    // Added in 1.4.0. Explicit albedo repair: the albedo itself is rebuilt to tile (both axes, always), and the
    // repaired albedo feeds every derived map. 0 = off (legacy seamless_blend / seamless_mode behaviour), 1 = blend
    // (histogram-preserving), 2 = quilt (minimum-error cut, multi-band), 3 = auto (quilt unless its cut ratio > 4).
    // The band is seamless_blend of the tile per edge, or 0.12 when that is 0.
    uint32_t albedo_repair;
    // Added in 1.5.0 (docs/DERIVATION.md, "Mid-scale relief"). PBRLabDefaultRecipe enables the mid-scale floor and the
    // roughness/albedo decorrelation; zero values reproduce 1.4.0 except for the robust height range.
    float mid_relief_share;          // Minimum share of the inferred relief's rms slope carried by the 4-30 mm band (seams,
                                     // fasteners, chips, dents: the scale still resolved at viewing distance), [0,0.8]; 0 off.
    float tile_metres;               // Physical width of the tile in metres for physical relief bands, [0,64]; 0 = unknown (1 m).
    float roughness_albedo_limit;    // Maximum |correlation| of varied roughness with blurred luminance, [0,1]; 1 is off.
    float substrate_relief;          // Flat preset: deterministic cosmetic paint/film substrate relief strength, [0,1]; the
                                     // artwork is unchanged. 0 keeps a flat graphic flat.
    // Added in 1.6.0 (docs/DERIVATION.md, "Learned amplitude", "Baked lighting", "Detail evenness"). PBRLabDefaultRecipe
    // enables the first two; zero values reproduce 1.5.0.
    float learned_form_amplitude;    // With guide normals: the learned form keeps this x its own rms slope (never more,
                                     // at most 0.5) instead of being rescaled to the preset target, [0,2]; 0 = 1.5.0.
    float baked_light_removal;       // With guide normals: shading that the learned relief explains is divided out of the
                                     // albedo (it still shapes the relief), [0,1]; 0 keeps the albedo as conditioned.
    float detail_evenness;           // Lifts fine relief in quiet regions (paint, plate faces) toward the tile's level, by
                                     // (tile rms / local rms)^evenness, at most 4x, [0,1]; 0 = off (the default recipe).
    // Added in 1.7.0 (docs/DERIVATION.md, "Native detail"). Zero reproduces 1.6.0 exactly.
    float native_detail;             // Every spatial scale is defined at a 1024 px reference, so a 4K export describes the
                                     // same surface as a 1K preview. This adds roughness micro-contrast measured at the
                                     // map's own resolution (1 px), weighted by this, [0,1]; no effect at 1024 or below.
} PBRLabRecipe;

typedef struct PBRLabMap {
    const uint8_t *pixels;
    uint32_t width;
    uint32_t height;
    size_t row_bytes;
    size_t byte_count;
    PBRLabPixelFormat format;
} PBRLabMap;

typedef struct PBRLabSeamMetrics {
    float height_value_delta;        // Mean absolute opposite-edge difference, normalized [0,1].
    float height_gradient_delta;     // Mean absolute opposite-edge gradient difference.
    float albedo_value_delta;        // Mean absolute linear RGB opposite-edge difference.
} PBRLabSeamMetrics;

// Added in 1.3.0. How the exported geometry was built.
typedef struct PBRLabDerivationInfo {
    float height_span_tile_widths;   // Depth spanned by height 0..1, in tile widths (0 = no relief).
    float rms_slope;                 // Root-mean-square surface slope (tangent) of the final geometry.
    float learned_form_share;        // Share of slope energy taken from learned form (0 without a guide).
    float learned_detail_correlation;// Correlation of learned and albedo relief in the 3..8 px band (0 without a guide).
    int32_t detail_polarity;         // Sign applied to albedo-derived fine relief (+1 bright raised).
    float height_wrap_seam_ratio;    // Mean opposite-edge height step / mean adjacent step (about 1 = seamless).
    // Added in 1.5.0.
    float mid_relief_share_before;   // Share of the rms slope in the 4-30 mm band before the floor (0 when not measured).
    float mid_relief_share_after;    // The same after the floor (equal to before when the floor was not needed).
    float roughness_albedo_correlation_before; // Correlation of varied roughness with blurred luminance.
    float roughness_albedo_correlation_after;
    // Measured guide form (PBRLabInput.guide_normals_measured): its rms slope, kept as measured (0 otherwise).
    float measured_form_rms_slope;
    // Added in 1.6.0.
    float learned_form_rms_slope;    // Rms slope of the learned guide normals (of the form band with a measured guide or
                                     // learned_form_amplitude 0); 0 without a guide.
    float baked_lighting;            // Share of the albedo's 2-128 reference-px log-luminance variance explained by shading
                                     // of the learned relief, [0,1]; -1 when not measured (no guide).
    float baked_lighting_removed;    // Share of that shading divided out of the albedo, [0,1].
} PBRLabDerivationInfo;

// Added in 1.4.0. Wrap-seam measures of linear-light luminance (see docs/DERIVATION.md).
typedef struct PBRLabWrapSeam {
    float pixel_x, pixel_y;          // Opposite-edge step / mean adjacent step (about 1 or below = no step).
    float tone_x, tone_y;            // The same at a sigma 8 reference-px blur (lighting or colour steps).
    float detail;                    // Fine contrast near the wrap lines / elsewhere (below 1 = smeared band).
} PBRLabWrapSeam;
typedef struct PBRLabAlbedoRepairInfo {
    uint32_t method;                 // 0 none, 1 blend, 2 quilt (the method actually applied).
    float cut_cost_ratio;            // Quilt: mean mismatch on the cut / mean mismatch of neighbouring pixels in the band.
    float band_fraction;             // Band per edge as a fraction of the tile.
    uint32_t offset_x, offset_y;     // Offset of the copy used on each axis (0 = axis left alone).
    PBRLabWrapSeam before, after;    // Measured when albedo_repair is set; zero otherwise.
} PBRLabAlbedoRepairInfo;

typedef struct PBRLabResult PBRLabResult;
typedef int (*PBRLabProgressCallback)(float progress, void *context); // Return zero to cancel.

const char *PBRLabVersion(void);
PBRLabRecipe PBRLabDefaultRecipe(PBRLabPreset preset);
PBRLabResult *PBRLabDerive(const PBRLabInput *input, const PBRLabRecipe *recipe,
                     PBRLabProgressCallback progress, void *context,
                     char *error, size_t error_capacity);
int PBRLabGetMap(const PBRLabResult *result, PBRLabMapKind kind, PBRLabMap *out_map);
PBRLabSeamMetrics PBRLabGetSeamMetrics(const PBRLabResult *result);
PBRLabDerivationInfo PBRLabGetDerivationInfo(const PBRLabResult *result);
PBRLabAlbedoRepairInfo PBRLabGetAlbedoRepairInfo(const PBRLabResult *result);
// Added in 1.4.0. Runs only the albedo conditioning of PBRLabDerive (delighting, tiling or repair) and writes the
// resulting sRGB RGBA8 albedo, exactly as PBRLabDerive would export it. Clients run learned inference on this
// albedo, then derive from it with conditioning turned off, so every map sees the repaired image. Returns 0 on error.
int PBRLabConditionAlbedo(const PBRLabInput *input, const PBRLabRecipe *recipe, uint8_t *out_rgba8, size_t out_row_bytes,
                          PBRLabAlbedoRepairInfo *out_info, char *error, size_t error_capacity);
void PBRLabFreeResult(PBRLabResult *result);

// Added in 1.3.0: the learned-guide tiling contract (docs/LEARNED_NORMALS.md), shared by every client so that
// identical model output gives identical guide normals. The caller only runs the model: for every pass it fills
// the model input, predicts, and adds the prediction; Finish then returns guide normals for PBRLabInput.
#define PBRLAB_GUIDE_TILE 518
typedef struct PBRLabGuideTiler PBRLabGuideTiler;
// Square straight sRGB RGBA8 source, 2..4096. tile_wrap nonzero makes the guide field periodic. NULL on error.
PBRLabGuideTiler *PBRLabGuideTilerCreate(const uint8_t *rgba8, size_t row_bytes, uint32_t size, uint32_t tile_wrap);
uint32_t PBRLabGuideTilerWorkResolution(const PBRLabGuideTiler *tiler);
uint32_t PBRLabGuideTilerTileCount(const PBRLabGuideTiler *tiler); // Tile positions; each runs twice (two passes).
uint32_t PBRLabGuideTilerPassCount(const PBRLabGuideTiler *tiler); // 2 x tile count.
const char *PBRLabGuideTilerContract(const PBRLabGuideTiler *tiler);
// Writes the 518x518 model input of `pass` as BGRA8 (alpha 255, raw sRGB values).
int PBRLabGuideTilerFillInput(const PBRLabGuideTiler *tiler, uint32_t pass, uint8_t *bgra8, size_t row_bytes);
// Adds the model's +Y tangent normals for `pass`: value (c, y, x) is at
// normals[c * channel_stride + y * row_stride + x * column_stride]. Passes must be added in order.
int PBRLabGuideTilerAddPrediction(PBRLabGuideTiler *tiler, uint32_t pass, const float *normals,
                                  ptrdiff_t channel_stride, ptrdiff_t row_stride, ptrdiff_t column_stride);
// After every pass: writes out_size x out_size linear RGBA8 guide normals (alpha 255), normally out_size = the
// source size. May be called again for other sizes (e.g. a preview and an export) without re-running the model.
int PBRLabGuideTilerFinish(PBRLabGuideTiler *tiler, uint32_t out_size, uint8_t *rgba8, size_t row_bytes);
void PBRLabGuideTilerFree(PBRLabGuideTiler *tiler);

// The material library: named starting recipes (brick, oak, rusted steel...) built on the six relief priors. A preset
// only chooses recipe values, so derivations and algorithm_version are unchanged; manifests record the choice as
// recipe.material_preset. Identifiers are stable kebab-case; titles and categories are English display names.
typedef struct PBRLabMaterialPreset {
    const char *identifier;
    const char *title;
    const char *category;
    PBRLabRecipe recipe;
} PBRLabMaterialPreset;
uint32_t PBRLabMaterialPresetCount(void);
const PBRLabMaterialPreset *PBRLabMaterialPresetAt(uint32_t index);        // NULL past the end.
const PBRLabMaterialPreset *PBRLabFindMaterialPreset(const char *identifier); // NULL when unknown.

// ---------------------------------------------------------------------------------------------------------------------
// Material operations (added with CLI 1.4.0; core/src/MaterialOps.cpp). They start from derived materials (the decoded
// maps of a bundle), never from a photo, and re-derive the geometry-dependent maps (normal, AO, cavity, convexity,
// slope, edge, bent normal, ORM) with PBRLabDerive from the new height, so every map agrees. The derivation algorithm
// and PBRLabVersion are unchanged. Results are ordinary PBRLabResults (PBRLabGetMap, PBRLabGetDerivationInfo,
// PBRLabFreeResult); their size is at most 8192. Each writes the recipe it actually derived with to `out_recipe` (may be
// NULL): `shading` with normal_strength set from the new relief depth, guides and albedo conditioning off, and (large
// tiles) the AO radius and tile size rescaled. Bundles record that recipe.

// One derived material: the stored maps of a .pbrmaterial bundle, each size x size.
typedef struct PBRLabMaterialMaps {
    const uint8_t *albedo_rgba8;     // albedo.png: straight sRGB RGBA8 (alpha is carried through).
    size_t albedo_row_bytes;
    const uint8_t *height_r16;       // height.png: R16 UNorm, little-endian.
    size_t height_row_bytes;
    const uint8_t *roughness_r8;     // roughness.png red channel, linear R8.
    size_t roughness_row_bytes;
    const uint8_t *metalness_r8;     // Optional: orm.png blue channel, linear R8. NULL = non-metal (and no ORM output
    size_t metalness_row_bytes;      // unless the shading recipe assigns metalness).
    const uint8_t *normal_rgba8;     // Optional: normal.png, as stored; only the reoriented-normal layer blend reads it.
    size_t normal_row_bytes;
    uint32_t size;                   // 2..8192.
    uint32_t normal_y_down;          // Convention of normal_rgba8 (the bundle's recipe.normal_y_down).
    float height_span_tile_widths;   // relief.height_span_tile_widths of the bundle: the depth height 0..1 spans.
} PBRLabMaterialMaps;

// Layered materials: `top` over `base` through a mask. Height and slope masks read the base's relief.
typedef enum PBRLabLayerMaskKind {
    PBRLabLayerMaskHeight = 0,       // Top where the base is high (invert: where it is low); threshold on normalised height.
    PBRLabLayerMaskSlope = 1,        // Top where the base is steep (invert: flat); threshold on slope angle / 90 degrees.
    PBRLabLayerMaskNoise = 2,        // Seeded tileable fBm; threshold on the noise level after contrast.
    PBRLabLayerMaskImage = 3         // A painted mask (255 = top), resampled to the material size; linear ramp.
} PBRLabLayerMaskKind;
typedef struct PBRLabLayerParams {
    PBRLabLayerMaskKind mask;
    float threshold;                 // [0,1].
    float softness;                  // [0,0.5]: half-width of the transition around the threshold; 0 = hard edge.
    uint32_t invert;                 // Nonzero swaps where the top appears.
    uint32_t seed;                   // Noise: lattice seed.
    float noise_scale;               // Noise: base cells per tile, [1,64] (rounded to an integer so the mask tiles).
    float noise_contrast;            // Noise: contrast about 0.5, [0.1,8].
    const uint8_t *mask_r8;          // Image: the painted mask, mask_size x mask_size linear R8.
    size_t mask_row_bytes;
    uint32_t mask_size;
    float height_blend;              // [0,1): height-aware transition. 0 = the mask alone; higher lets the higher layer
                                     // win inside the transition and sharpens it (top fully present where mask = 1).
    uint32_t normal_blend;           // 0 = normals re-derived from the blended height; 1 = reoriented-normal blend of the
                                     // two normal maps (needs normal_rgba8 in both; AO etc. still from the blended height).
} PBRLabLayerParams;
PBRLabLayerParams PBRLabDefaultLayerParams(PBRLabLayerMaskKind mask);
// Writes the final per-pixel weight of the top layer (255 = top only), base->size square. With top NULL the weight
// is the mask alone (no height-aware term). Returns 0 with a message on error.
int PBRLabLayerWeights(const PBRLabMaterialMaps *base, const PBRLabMaterialMaps *top, const PBRLabLayerParams *params,
                       uint8_t *out_r8, size_t out_row_bytes, char *error, size_t error_capacity);
// Blends albedo (linear light), alpha, roughness and metalness by that weight, and the reliefs (in tile widths, each
// from its own lowest point) by it; then re-derives with `shading` (normally the base's recipe: AO, bent normal,
// normal convention, tile wrap). A top of another size is resampled (bilinear, wrapped) to the base size.
PBRLabResult *PBRLabLayerMaterials(const PBRLabMaterialMaps *base, const PBRLabMaterialMaps *top,
                                   const PBRLabLayerParams *params, const PBRLabRecipe *shading,
                                   PBRLabRecipe *out_recipe, char *error, size_t error_capacity);

// Seeded variants: small deterministic shifts drawn uniformly in [-max, max] from the seed.
typedef struct PBRLabVariantParams {
    uint32_t seed;
    float hue_degrees;               // Maximum hue rotation about the grey axis (linear light), [0,180].
    float saturation;                // Maximum relative chroma change, [0,0.5].
    float value;                     // Maximum relative brightness change, [0,0.5].
    float roughness;                 // Maximum roughness offset, [0,0.5].
    float relief;                    // Maximum relative relief-depth change, [0,0.9].
    uint32_t offset;                 // Nonzero: a random tile offset (only when shading.tile_wrap is set).
    uint32_t rotation;               // Nonzero: a random quarter turn and mirror (normals are re-derived, so they follow).
} PBRLabVariantParams;
typedef struct PBRLabVariantInfo {   // What a seed drew.
    float hue_degrees, saturation_scale, value_scale, roughness_offset, relief_scale;
    uint32_t offset_x, offset_y, quarter_turns, mirrored;
} PBRLabVariantInfo;
PBRLabVariantParams PBRLabDefaultVariantParams(uint32_t seed);
PBRLabResult *PBRLabMakeVariant(const PBRLabMaterialMaps *material, const PBRLabVariantParams *params,
                                const PBRLabRecipe *shading, PBRLabVariantInfo *out_info,
                                PBRLabRecipe *out_recipe, char *error, size_t error_capacity);

// Larger non-repeating tiles: a tiles x tiles area synthesised from a tileable material by histogram-preserving
// tiling and blending (Heitz and Neyret 2018) on a periodic triangle lattice. Every map uses the same random patch
// offsets and blend weights; the result tiles at its own size. The relief keeps its physical depth, so the recorded
// span (in tile widths of the larger tile) is divided by `tiles`; the AO radius is divided by `tiles` and tile_metres
// multiplied by it, so AO and the physical scale stay those of the source.
typedef struct PBRLabLargeTileParams {
    uint32_t tiles;                  // 2 or 4 (output size = tiles x size, at most 8192).
    uint32_t seed;
    float patch;                     // Lattice cell size as a fraction of the source tile, [0.125,1].
    float sharpness;                 // Blend-weight exponent, [1,16]: higher keeps patches crisper.
} PBRLabLargeTileParams;
PBRLabLargeTileParams PBRLabDefaultLargeTileParams(uint32_t tiles, uint32_t seed);
PBRLabResult *PBRLabMakeLargeTile(const PBRLabMaterialMaps *material, const PBRLabLargeTileParams *params,
                                  const PBRLabRecipe *shading, PBRLabRecipe *out_recipe,
                                  char *error, size_t error_capacity);

// Measured guides (docs/DERIVATION.md, "Measured form"): a depth or height map from a scanner, converted to guide
// normals for PBRLabInput with guide_normals_measured = 1. depth_r16: R16 UNorm little-endian, 65535 = nearest
// (raised); depth_span_tile_widths is the depth 0..65535 spans divided by the tile width. A least-squares plane is
// removed first; differences are clamped at the edges (a scan does not wrap). Writes linear RGBA8 +Y normals.
int PBRLabMeasuredDepthToGuideNormals(const uint8_t *depth_r16, size_t depth_row_bytes, uint32_t size,
                                      float depth_span_tile_widths, uint8_t *out_rgba8, size_t out_row_bytes,
                                      char *error, size_t error_capacity);
// Measured form with learned detail, as Material Capture does with LiDAR: the measured guide's slopes plus the learned
// guide's slopes above a box-blur cutoff (radius = cutoff_pixels, 0 = max(2, size / 64)). All buffers RGBA8 +Y.
int PBRLabSplitGuideBands(const uint8_t *measured_rgba8, const uint8_t *learned_rgba8, size_t row_bytes, uint32_t size,
                          uint32_t cutoff_pixels, uint8_t *out_rgba8, size_t out_row_bytes);

#ifdef __cplusplus
}
#endif

#endif
