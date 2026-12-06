#include "PBRMaterialLab.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>
#include <limits>
#include <memory>
#include <new>
#include <numbers>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace {
constexpr unsigned kMapCount = 11;
constexpr std::array<float, 3> kLinearLuminance{0.2126f, 0.7152f, 0.0722f};
// Pixel-space height of a unit normalized height step as seen by the tangent normal (1.0.0 response).
constexpr float kNormalDepthPixels = 8.0f;
// Spatial scales are defined at this reference size and scaled with the tile (1.3.0).
constexpr float kReferenceSize = 1024.0f;
constexpr float kLogLuminanceFloor = 0.01f;   // Linear luminance floor of the log relief cue (about sRGB 25/255).
constexpr float kDefaultHeightStrength = 0.22f;
constexpr float kDefaultRepairBand = 0.12f;     // Albedo repair band per edge (fraction of the tile) when unset.
constexpr float kAutoCutCostRatio = 4.0f;      // Auto repair: keep the quilt unless its cut is this many times more
                                                // visible than ordinary neighbouring pixels, else blend.
// Learned-geometry frequency split, in reference pixels of box-equivalent radius (Gaussian sigma = radius/sqrt 3).
constexpr float kCrossoverPixels = 5.2f;       // sigma 3 px: below it detail comes from the albedo bands (1.3.0-1.5.0).
// 1.6.0 (learned_form_amplitude > 0): the learned form keeps its whole band and the photo detail starts at sigma 1.5 px.
// On 2048-pixel sources, which the estimator sees at full resolution, half or more of its slope lies in walls and edges
// finer than sigma 3 px (perforations, fastener rims, seams); the 1.5.0 crossover replaced it with photo detail scaled
// to the prior, which halved the relief of those features.
constexpr float kLearnedCrossoverPixels = 2.6f;
constexpr float kFormCutFraction = 0.0866f;    // sigma = tile/20: longer wavelengths are estimator bias (bowls, tilt)
                                               // or composition, and would repeat visibly when tiled.
constexpr float kCorrelationLow = 5.2f, kCorrelationHigh = 13.9f; // sigma 3..8 px band used to orient detail.
constexpr double kPolarityConfidence = 0.1;    // |correlation| needed before the learned field sets the detail sign.
constexpr double kFormGain = 3.0;              // Learned form share = gain x learned rms slope / target, capped.
constexpr double kMaxFormShare = 0.7;
constexpr double kMaxLearnedFormSlope = 0.5;   // 1.6.0: the most rms slope (about 27 degrees) learned form may keep.
// 1.6.0 baked lighting: the band (reference px) in which painted-in shading is fitted, and the explained-variance share
// at which removal starts and is complete.
constexpr float kBakedLightLowSigma = 2.0f, kBakedLightHighSigma = 128.0f;
constexpr double kBakedLightStart = 0.03, kBakedLightFull = 0.10;
// 1.6.0 detail evenness: the window (reference px, box radius) of the local detail rms, and the largest lift.
constexpr float kDetailEvennessWindow = 16.0f, kDetailEvennessMaxGain = 4.0f;
// Measured guide form: wavelengths up to tile/4 are kept (the caller has removed the surface plane), and albedo detail
// keeps at least this fraction of the target slope even when the measured form alone exceeds it.
constexpr float kMeasuredFormCutFraction = 0.25f;
constexpr double kMeasuredMinDetailFraction = 0.35;
constexpr float kAOExaggeration = 3.0f;        // GTAO depth relative to the normal-map surface at ao_strength 1.
constexpr float kCavityGain = 1.5f;            // Curvature (reference pixels of depth) to cavity/convexity.
constexpr float kRoughnessSpread = 0.25f;      // Roughness standard deviation at roughness_variation 1.
constexpr float kNativeDetailWeight = 2.0f;    // 1.7.0: native micro-contrast's weight in the roughness cue at native_detail 1.
constexpr float kRoughnessCavityWeight = 0.45f, kRoughnessContrastWeight = 0.35f, kRoughnessFacetWeight = 0.3f;
constexpr int kAOSlices = 8;        // Two-sided slices: 16 horizon directions.
// 1.5.0. Mid-scale relief: the band (millimetres) that survives at viewing distance, its default minimum share of the
// rms slope, and the secant steps that reach it. Roughness may correlate with blurred luminance at most this much.
constexpr float kMidReliefLowMM = 4.0f, kMidReliefHighMM = 30.0f;
constexpr float kDefaultMidReliefShare = 0.35f;
constexpr int kMidReliefIterations = 5;
constexpr float kDefaultRoughnessAlbedoLimit = 0.45f;
constexpr float kRobustHeightQuantile = 0.005f;  // Height export: the 0.5..99.5 % geometry range is the linear bulk (robust depth)
constexpr float kRobustHeightTail = 0.01f;       // ...and the outliers are compressed into 1 % of each end of the range.
constexpr float kSubstrateSlope = 0.035f;        // Flat-preset substrate rms slope at substrate_relief 1 (painted film).
constexpr int kAOStepsPerSide = 12;
// Horizon taps are spaced quadratically (XeGTAO's sample distribution power 2) at radii of 16 px and more: dense near the
// pixel, where thin grooves and fastener rims are, and sparse out to the radius, where broad valleys (ribs, quilting,
// tile bevels) are. The last
// kAOFalloffRange of the radius fades a tap's horizon out, so a far occluder never switches on at a hard cut-off.
constexpr float kAOFalloffRange = 0.4f;

float clamp01(float v) { return std::clamp(v, 0.0f, 1.0f); }
int wrap(int x, int n) { x %= n; return x < 0 ? x + n : x; }
int wrap_index(int x, int n) { return wrap(x, n); }
int border(int x, int n, bool tiled) { return tiled ? wrap(x, n) : std::clamp(x, 0, n - 1); }
size_t at(int x, int y, int width) { return static_cast<size_t>(y) * width + x; }
uint8_t byte(float v) { return static_cast<uint8_t>(std::lround(clamp01(v) * 255.0f)); }
float linear(uint8_t s) {
    float v = static_cast<float>(s) / 255.0f;
    return v <= 0.04045f ? v / 12.92f : std::pow((v + 0.055f) / 1.055f, 2.4f);
}
uint8_t srgbByte(float linearValue) {
    float v = clamp01(linearValue);
    v = v <= 0.0031308f ? v * 12.92f : 1.055f * std::pow(v, 1.0f / 2.4f) - 0.055f;
    return byte(v);
}
// Polynomial acos (Abramowitz & Stegun 4.4.45), |error| < 7e-5 rad. Only used for the angle-linear term
// of the GTAO integral; every cosine/sine is derived exactly with angle-addition identities.
float fastAcos(float x) {
    float a = std::abs(x);
    float r = std::sqrt(std::max(0.0f, 1.0f - a)) * (1.5707288f + a * (-0.2121144f + a * (0.0742610f - 0.0187293f * a)));
    return x < 0 ? std::numbers::pi_v<float> - r : r;
}
float smoothstep01(float t) { t = clamp01(t); return t * t * (3.0f - 2.0f * t); }
void setError(char *error, size_t capacity, const char *message) {
    if (!error || !capacity) return;
    std::strncpy(error, message, capacity - 1);
    error[capacity - 1] = '\0';
}
void checkpoint(PBRLabProgressCallback callback, void *context, float progress) {
    if (callback && !callback(progress, context)) throw std::runtime_error("cancelled");
}

// Runs body(y0, y1) over row bands on worker threads plus the calling thread. Only the calling thread
// reports progress, so the public callback contract is unchanged. Bodies must not throw; each row is
// written by exactly one thread and results are identical to a serial run.
template <typename Body>
void parallelRows(int rows, Body &&body, PBRLabProgressCallback callback, void *context,
                  float progressBegin, float progressEnd) {
    const int kBand = rows >= 256 ? 8 : 1;
    std::atomic<int> next{0}, done{0};
    std::atomic<bool> cancelled{false};
    auto drain = [&](bool reports) {
        while (!cancelled.load(std::memory_order_relaxed)) {
            int y0 = next.fetch_add(kBand, std::memory_order_relaxed);
            if (y0 >= rows) break;
            int y1 = std::min(rows, y0 + kBand);
            body(y0, y1);
            int finished = done.fetch_add(y1 - y0, std::memory_order_relaxed) + (y1 - y0);
            if (reports && callback) {
                float t = static_cast<float>(finished) / static_cast<float>(rows);
                if (!callback(progressBegin + (progressEnd - progressBegin) * t, context))
                    cancelled.store(true, std::memory_order_relaxed);
            }
        }
    };
    unsigned hardware = std::max(1u, std::thread::hardware_concurrency());
    int helpers = std::min(static_cast<int>(std::min(hardware, 16u)) - 1, rows / (kBand * 2));
    std::vector<std::thread> workers;
    workers.reserve(static_cast<size_t>(std::max(helpers, 0)));
    for (int t = 0; t < helpers; ++t) {
        try { workers.emplace_back(drain, false); } catch (...) { break; } // Fewer threads is still correct.
    }
    drain(true);
    for (auto &worker : workers) worker.join();
    if (cancelled.load()) throw std::runtime_error("cancelled");
}

struct StoredMap {
    std::vector<uint8_t> data;
    PBRLabPixelFormat format = PBRLabPixelFormatRGBA8Linear;
    size_t rowBytes = 0;
};

// One sliding-window box pass per axis; exact for any radius, including radius >= size. The vertical
// pass walks rows with per-column running sums so memory access stays sequential. Columns and rows
// are summed in a fixed order, so threaded results are identical to a serial run.
// One box pass: horizontal src -> horizontal, then vertical horizontal -> output. `output` may be `src` (the
// horizontal pass has consumed it by then), so smoothBlur runs its three passes in two buffers.
void boxPass(const float *src, float *horizontal, float *output, int width, int height, int radius, bool tiled) {
    const float divisor = 1.0f / static_cast<float>(2 * radius + 1);
    parallelRows(height, [&](int y0, int y1) {
        for (int y = y0; y < y1; ++y) {
            const float *row = &src[at(0, y, width)];
            float *out = &horizontal[at(0, y, width)];
            double sum = 0;
            for (int d = -radius; d <= radius; ++d) sum += row[border(d, width, tiled)];
            for (int x = 0; x < width; ++x) {
                out[x] = static_cast<float>(sum) * divisor;
                sum += row[border(x + radius + 1, width, tiled)] - row[border(x - radius, width, tiled)];
            }
        }
    }, nullptr, nullptr, 0, 0);
    constexpr int kColumnBlock = 64;
    const int blocks = (width + kColumnBlock - 1) / kColumnBlock;
    parallelRows(blocks, [&](int b0, int b1) {
        std::vector<double> sums(kColumnBlock);
        for (int b = b0; b < b1; ++b) {
            const int x0 = b * kColumnBlock, x1 = std::min(width, x0 + kColumnBlock), span = x1 - x0;
            std::fill(sums.begin(), sums.end(), 0.0);
            for (int d = -radius; d <= radius; ++d) {
                const float *row = &horizontal[at(x0, border(d, height, tiled), width)];
                for (int c = 0; c < span; ++c) sums[c] += row[c];
            }
            for (int y = 0; y < height; ++y) {
                float *out = &output[at(x0, y, width)];
                const float *add = &horizontal[at(x0, border(y + radius + 1, height, tiled), width)];
                const float *sub = &horizontal[at(x0, border(y - radius, height, tiled), width)];
                for (int c = 0; c < span; ++c) {
                    out[c] = static_cast<float>(sums[c]) * divisor;
                    sums[c] += add[c] - sub[c];
                }
            }
        }
    }, nullptr, nullptr, 0, 0);
}
// Three box passes approximate a Gaussian with the same variance as a single box of `radius`, which
// removes the ringing and square artifacts a single box band-pass leaves in pseudo-height. Memory: the
// passes ping-pong between the output and one scratch buffer; an rvalue source is reused as the output.
int smoothPassRadius(int radius) {
    return std::max(1, static_cast<int>(std::lround(static_cast<float>(radius) / std::numbers::sqrt3_v<float>)));
}
std::vector<float> smoothBlur(std::vector<float> &&src, int width, int height, int radius, bool tiled) {
    if (radius <= 0) return std::move(src);
    const int pass = smoothPassRadius(radius);
    std::vector<float> scratch(src.size());
    for (int k = 0; k < 3; ++k) boxPass(src.data(), scratch.data(), src.data(), width, height, pass, tiled);
    return std::move(src);
}
std::vector<float> smoothBlur(const std::vector<float> &src, int width, int height, int radius, bool tiled) {
    if (radius <= 0) return src;
    const int pass = smoothPassRadius(radius);
    std::vector<float> out(src.size()), scratch(src.size());
    boxPass(src.data(), scratch.data(), out.data(), width, height, pass, tiled);
    for (int k = 1; k < 3; ++k) boxPass(out.data(), scratch.data(), out.data(), width, height, pass, tiled);
    return out;
}
void release(std::vector<float> &v) { std::vector<float>().swap(v); }
void putGray(std::vector<uint8_t> &target, size_t i, float value) {
    auto v = byte(value);
    target[i * 4] = v; target[i * 4 + 1] = v; target[i * 4 + 2] = v; target[i * 4 + 3] = 255;
}
void putNormal(std::vector<uint8_t> &target, size_t i, float x, float y, float z) {
    float inv = 1.0f / std::sqrt(x * x + y * y + z * z);
    target[i * 4] = byte(0.5f * (x * inv + 1));
    target[i * 4 + 1] = byte(0.5f * (y * inv + 1));
    target[i * 4 + 2] = byte(0.5f * (z * inv + 1));
    target[i * 4 + 3] = 255;
}
float presetSignal(PBRLabPreset preset, float high, float mid, float coarse) {
    switch (preset) {
    case PBRLabPresetStone: return high * 1.0f + mid * 1.2f + coarse * 0.7f;
    case PBRLabPresetFabric: return high * 1.75f + mid * 0.45f;
    case PBRLabPresetOrganic: return high * 1.0f + mid * 1.2f + coarse * 0.8f;
    case PBRLabPresetCoatedMetal: return high * 0.6f + mid * 0.5f + coarse * 0.15f;
    case PBRLabPresetBareMetal: return high * 0.9f + mid * 0.6f;
    case PBRLabPresetFlat: return 0;
    }
    return 0;
}
// Target rms surface slope (tangent) of inferred relief at the default height strength. Stone at 0.3 reads as
// weathered rock at texel scale; coatings and bare metal stay near flat.
float reliefTarget(PBRLabPreset preset) {
    switch (preset) {
    case PBRLabPresetStone: return .3f;
    case PBRLabPresetFabric: return .2f;
    case PBRLabPresetOrganic: return .26f;
    case PBRLabPresetCoatedMetal: return .12f;
    case PBRLabPresetBareMetal: return .09f;
    case PBRLabPresetFlat: return 0;
    }
    return 0;
}
// Physical perceptual-roughness range a preset's variation may reach (the prior itself is always allowed).
std::array<float, 2> roughnessRange(PBRLabPreset preset) {
    switch (preset) {
    case PBRLabPresetStone: return {.45f, .98f};
    case PBRLabPresetFabric: return {.6f, 1.0f};
    case PBRLabPresetOrganic: return {.35f, .95f};
    case PBRLabPresetCoatedMetal: return {.15f, .75f};
    case PBRLabPresetBareMetal: return {.08f, .6f};
    case PBRLabPresetFlat: return {0.0f, 1.0f};
    }
    return {0.0f, 1.0f};
}
// Root-mean-square Scharr gradient magnitude, summed in a fixed order (deterministic).
double rmsSlope(const std::vector<float> &h, int width, int height, bool tiled) {
    double sum = 0;
    for (int y = 0; y < height; ++y) {
        double row = 0;
        for (int x = 0; x < width; ++x) {
            auto H = [&](int xx, int yy) { return h[at(border(xx, width, tiled), border(yy, height, tiled), width)]; };
            float hx = (3.0f * (H(x + 1, y - 1) + H(x + 1, y + 1)) + 10.0f * H(x + 1, y) - 3.0f * (H(x - 1, y - 1) + H(x - 1, y + 1)) - 10.0f * H(x - 1, y)) / 32.0f;
            float hy = (3.0f * (H(x - 1, y + 1) + H(x + 1, y + 1)) + 10.0f * H(x, y + 1) - 3.0f * (H(x - 1, y - 1) + H(x + 1, y - 1)) - 10.0f * H(x, y - 1)) / 32.0f;
            row += static_cast<double>(hx) * hx + static_cast<double>(hy) * hy;
        }
        sum += row;
    }
    return std::sqrt(sum / (static_cast<double>(width) * height));
}
bool valid(const PBRLabInput *in, const PBRLabRecipe *r, std::string &why) {
    if (!in || !r || !in->rgba8) { why = "input, recipe, and RGBA buffer are required"; return false; }
    if (in->width < 2 || in->width > 8192 || in->height != in->width) {
        why = "input must be square, 2..8192 pixels"; return false;
    }
    if (in->rgba_row_bytes < static_cast<size_t>(in->width) * 4 ||
        (in->relief_mask_r8 && in->relief_mask_row_bytes < in->width) ||
        (in->height_override_r16 && in->height_override_row_bytes < static_cast<size_t>(in->width) * 2)) {
        why = "input row stride is too short"; return false;
    }
    if (in->guide_normal_rgba8 && in->guide_normal_row_bytes < static_cast<size_t>(in->width) * 4) {
        why = "guide normal row stride is too short"; return false;
    }
    if ((in->authored_normal_rgba8 && in->authored_normal_row_bytes < static_cast<size_t>(in->width) * 4) ||
        (in->authored_roughness_r8 && in->authored_roughness_row_bytes < in->width) ||
        (in->authored_ao_r8 && in->authored_ao_row_bytes < in->width) ||
        (in->authored_metalness_r8 && in->authored_metalness_row_bytes < in->width)) {
        why = "authored map row stride is too short"; return false;
    }
    if (in->authored_metalness_r8 && r && !r->assigned_metalness_enabled) {
        why = "an authored metalness map needs assigned metalness enabled"; return false;
    }
    auto in01 = [](float v, float hi) { return std::isfinite(v) && v >= 0 && v <= hi; };
    if (r->preset < PBRLabPresetFlat || r->preset > PBRLabPresetBareMetal ||
        !in01(r->height_strength, .5f) ||
        (r->height_polarity != 1 && r->height_polarity != -1) ||
        !in01(r->roughness_base, 1) || !in01(r->roughness_variation, 1) ||
        !in01(r->ao_radius_pixels, 64) || !in01(r->assigned_metalness, 1) ||
        !in01(r->normal_strength, 16) || !in01(r->ao_strength, 4) ||
        !in01(r->albedo_equalize, 1) || !in01(r->seamless_blend, .45f) ||
        !in01(r->guide_normal_weight, 1) || r->seamless_mode > 1 || r->albedo_repair > 3 ||
        !in01(r->mid_relief_share, .8f) || !in01(r->tile_metres, 64) || !in01(r->roughness_albedo_limit, 1) ||
        !in01(r->substrate_relief, 1) || !in01(r->learned_form_amplitude, 2) || !in01(r->baked_light_removal, 1) ||
        !in01(r->detail_evenness, 1) || !in01(r->native_detail, 1)) {
        why = "recipe contains an invalid preset or out-of-range parameter"; return false;
    }
    return true;
}

// Per-channel transform between linear values and a standard normal variable, from the empirical CDF.
// 16384 bins store their mean value, so unblended values round-trip exactly when a bin holds one level.
float inverseNormalCDF(double p) {
    // Acklam's rational approximation, |relative error| < 1.2e-9.
    static constexpr double a[] = {-3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02,
                                   1.383577518672690e+02, -3.066479806614716e+01, 2.506628277459239e+00};
    static constexpr double b[] = {-5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02,
                                   6.680131188771972e+01, -1.328068155288572e+01};
    static constexpr double c[] = {-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00,
                                   -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00};
    static constexpr double d[] = {7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00,
                                   3.754408661907416e+00};
    constexpr double low = 0.02425;
    if (p < low) {
        double q = std::sqrt(-2 * std::log(p));
        return static_cast<float>((((((c[0] * q + c[1]) * q + c[2]) * q + c[3]) * q + c[4]) * q + c[5]) /
                                  ((((d[0] * q + d[1]) * q + d[2]) * q + d[3]) * q + 1));
    }
    if (p > 1 - low) {
        double q = std::sqrt(-2 * std::log(1 - p));
        return static_cast<float>(-(((((c[0] * q + c[1]) * q + c[2]) * q + c[3]) * q + c[4]) * q + c[5]) /
                                  ((((d[0] * q + d[1]) * q + d[2]) * q + d[3]) * q + 1));
    }
    double q = p - 0.5, r = q * q;
    return static_cast<float>((((((a[0] * r + a[1]) * r + a[2]) * r + a[3]) * r + a[4]) * r + a[5]) * q /
                              (((((b[0] * r + b[1]) * r + b[2]) * r + b[3]) * r + b[4]) * r + 1));
}
struct HistogramTransform {
    static constexpr int kBins = 16384;
    std::vector<float> gaussOfBin = std::vector<float>(kBins);
    std::vector<float> knotGauss, knotValue;           // Monotonic knots over occupied bins.
    static int bin(float v) { return std::clamp(static_cast<int>(v * kBins), 0, kBins - 1); }
    void build(const std::vector<float> &rgb, int channel, size_t count) {
        std::vector<uint32_t> counts(kBins);
        std::vector<double> sums(kBins);
        for (size_t i = 0; i < count; ++i) {
            float v = rgb[i * 3 + channel];
            int k = bin(v);
            ++counts[k]; sums[k] += v;
        }
        double before = 0;
        for (int k = 0; k < kBins; ++k) {
            if (!counts[k]) continue;
            double center = (before + counts[k] * 0.5) / static_cast<double>(count);
            gaussOfBin[k] = inverseNormalCDF(center);
            knotGauss.push_back(gaussOfBin[k]);
            knotValue.push_back(static_cast<float>(sums[k] / counts[k]));
            before += counts[k];
        }
    }
    float forward(float v) const { return gaussOfBin[bin(v)]; }
    float inverse(float g) const {
        auto upper = std::lower_bound(knotGauss.begin(), knotGauss.end(), g);
        if (upper == knotGauss.begin()) return knotValue.front();
        if (upper == knotGauss.end()) return knotValue.back();
        size_t k = static_cast<size_t>(upper - knotGauss.begin());
        float t = (g - knotGauss[k - 1]) / std::max(knotGauss[k] - knotGauss[k - 1], 1e-12f);
        return knotValue[k - 1] + (knotValue[k] - knotValue[k - 1]) * t;
    }
};

// Deterministic multigrid Poisson solver for L h = f on a cell-centered grid (5-point Laplacian).
// Periodic boundaries when tiled, Neumann (mirrored ghost cells) otherwise. The right-hand side must
// have zero mean; the solution is returned with zero mean. Damped Jacobi keeps results independent
// of thread scheduling.
class PoissonSolver {
public:
    PoissonSolver(bool tiled) : tiled_(tiled) {}
    std::vector<float> solve(const std::vector<float> &f, int width, int height, int cycles) {
        std::vector<float> h(f.size(), 0.0f);
        for (int c = 0; c < cycles; ++c) vCycle(h, f, width, height, 1.0f);
        double mean = 0;
        for (float v : h) mean += v;
        mean /= static_cast<double>(h.size());
        for (auto &v : h) v -= static_cast<float>(mean);
        return h;
    }
private:
    bool tiled_;
    template <typename Body> void rows(int count, int width, Body &&body) {
        if (static_cast<size_t>(count) * width >= 65536) parallelRows(count, body, nullptr, nullptr, 0, 0);
        else body(0, count);
    }
    float sample(const std::vector<float> &g, int x, int y, int w, int h) const {
        return g[at(border(x, w, tiled_), border(y, h, tiled_), w)];
    }
    void smooth(std::vector<float> &h, const std::vector<float> &f, int w, int ht, float spacing2, int sweeps) {
        std::vector<float> next(h.size());
        for (int s = 0; s < sweeps; ++s) {
            rows(ht, w, [&](int y0, int y1) {
                for (int y = y0; y < y1; ++y) for (int x = 0; x < w; ++x) {
                    size_t i = at(x, y, w);
                    float neighbors = sample(h, x - 1, y, w, ht) + sample(h, x + 1, y, w, ht) +
                                      sample(h, x, y - 1, w, ht) + sample(h, x, y + 1, w, ht);
                    // Neumann edges have fewer distinct neighbors; the mirrored ghost keeps the 4-point form.
                    float jacobi = (neighbors - spacing2 * f[i]) * .25f;
                    next[i] = h[i] + .8f * (jacobi - h[i]);
                }
            });
            h.swap(next);
        }
    }
    std::vector<float> residual(const std::vector<float> &h, const std::vector<float> &f, int w, int ht, float spacing2) {
        std::vector<float> r(h.size());
        rows(ht, w, [&](int y0, int y1) {
            for (int y = y0; y < y1; ++y) for (int x = 0; x < w; ++x) {
                size_t i = at(x, y, w);
                float lap = (sample(h, x - 1, y, w, ht) + sample(h, x + 1, y, w, ht) + sample(h, x, y - 1, w, ht) +
                             sample(h, x, y + 1, w, ht) - 4.0f * h[i]) / spacing2;
                r[i] = f[i] - lap;
            }
        });
        return r;
    }
    void vCycle(std::vector<float> &h, const std::vector<float> &f, int w, int ht, float spacing) {
        const float spacing2 = spacing * spacing;
        if (w <= 4 || ht <= 4) { smooth(h, f, w, ht, spacing2, 64); return; }
        smooth(h, f, w, ht, spacing2, 3);
        auto r = residual(h, f, w, ht, spacing2);
        const int cw = (w + 1) / 2, ch = (ht + 1) / 2;
        std::vector<float> coarseF(static_cast<size_t>(cw) * ch), coarseE(coarseF.size(), 0.0f);
        double mean = 0;
        for (int y = 0; y < ch; ++y) for (int x = 0; x < cw; ++x) {
            float sum = 0; int n = 0;
            for (int dy = 0; dy < 2; ++dy) for (int dx = 0; dx < 2; ++dx) {
                int fx = 2 * x + dx, fy = 2 * y + dy;
                if (fx < w && fy < ht) { sum += r[at(fx, fy, w)]; ++n; }
            }
            coarseF[at(x, y, cw)] = sum / static_cast<float>(n);
            mean += coarseF[at(x, y, cw)];
        }
        mean /= static_cast<double>(coarseF.size());
        for (auto &v : coarseF) v -= static_cast<float>(mean); // Keep the singular system consistent.
        vCycle(coarseE, coarseF, cw, ch, spacing * 2.0f);
        // Bilinear prolongation between cell centers.
        rows(ht, w, [&](int y0, int y1) {
            for (int y = y0; y < y1; ++y) for (int x = 0; x < w; ++x) {
                float cx = (static_cast<float>(x) - .5f) * .5f, cy = (static_cast<float>(y) - .5f) * .5f;
                int x0 = static_cast<int>(std::floor(cx)), y0c = static_cast<int>(std::floor(cy));
                float tx = cx - static_cast<float>(x0), ty = cy - static_cast<float>(y0c);
                float a = sample(coarseE, x0, y0c, cw, ch), b = sample(coarseE, x0 + 1, y0c, cw, ch);
                float c = sample(coarseE, x0, y0c + 1, cw, ch), d = sample(coarseE, x0 + 1, y0c + 1, cw, ch);
                h[at(x, y, w)] += (a + (b - a) * tx) + ((c + (d - c) * tx) - (a + (b - a) * tx)) * ty;
            }
        });
        smooth(h, f, w, ht, spacing2, 3);
    }
};

// Rms slope (tangent) of the guide normals themselves, about their mean tilt, with guideHeight's clamping (1.6.0). The
// multigrid integration below loses part of the steepest, finest walls, so the learned amplitude is read from here.
double guideSlopeRms(const PBRLabInput *input, int width, int height) {
    double sx = 0, sy = 0, sxx = 0;
    for (int y = 0; y < height; ++y) {
        const uint8_t *row = input->guide_normal_rgba8 + static_cast<size_t>(y) * input->guide_normal_row_bytes;
        for (int x = 0; x < width; ++x) {
            const float nx = row[x * 4] / 127.5f - 1.0f, ny = row[x * 4 + 1] / 127.5f - 1.0f;
            const float nz = std::max(row[x * 4 + 2] / 127.5f - 1.0f, .15f);
            const double gx = std::clamp(-nx / nz, -4.0f, 4.0f), gy = std::clamp(ny / nz, -4.0f, 4.0f);
            sx += gx; sy += gy; sxx += gx * gx + gy * gy;
        }
    }
    const double n = static_cast<double>(width) * height;
    return std::sqrt(std::max(sxx / n - (sx / n) * (sx / n) - (sy / n) * (sy / n), 0.0));
}
// Guide normals -> pixel-space height (depth in pixels). Periodic when tiled; the caller band-limits it.
std::vector<float> guideHeight(const PBRLabInput *input, int width, int height, bool tiled) {
    const size_t count = static_cast<size_t>(width) * height;
    std::vector<float> gx(count), gy(count);
    for (int y = 0; y < height; ++y) {
        const uint8_t *row = input->guide_normal_rgba8 + static_cast<size_t>(y) * input->guide_normal_row_bytes;
        for (int x = 0; x < width; ++x) {
            float nx = row[x * 4] / 127.5f - 1.0f, ny = row[x * 4 + 1] / 127.5f - 1.0f, nz = row[x * 4 + 2] / 127.5f - 1.0f;
            nz = std::max(nz, .15f);
            size_t i = at(x, y, width);
            // +Y tangent: green-up faces decreasing image y, i.e. height increases toward the image bottom.
            gx[i] = std::clamp(-nx / nz, -4.0f, 4.0f);
            gy[i] = std::clamp(ny / nz, -4.0f, 4.0f);
        }
    }
    std::vector<float> divergence(count);
    double mean = 0;
    for (int y = 0; y < height; ++y) for (int x = 0; x < width; ++x) {
        auto G = [&](const std::vector<float> &g, int xx, int yy) {
            return g[at(border(xx, width, tiled), border(yy, height, tiled), width)];
        };
        float d = (G(gx, x + 1, y) - G(gx, x - 1, y)) * .5f + (G(gy, x, y + 1) - G(gy, x, y - 1)) * .5f;
        divergence[at(x, y, width)] = d;
        mean += d;
    }
    mean /= static_cast<double>(count);
    for (auto &d : divergence) d -= static_cast<float>(mean);
    release(gx);
    release(gy);
    PoissonSolver solver(tiled);
    return solver.solve(divergence, width, height, 10);
}

// Structure-aware tiling (image-quilting style minimum-error boundary cut). For one axis, the output takes
// the half-period offset copy near both opposite edges (it is continuous across the wrap) and the original
// in the interior. Each transition follows the lowest-difference path between the two images through its
// edge band, found by dynamic programming, with a few pixels of feathering. Paths start and end at the same
// offset so the result stays continuous across the other axis' wrap. Structured textures (brick, tiles,
// planks) keep crisp features instead of the ghosted double edges a cross-fade produces.
// Offset of the copy along the cut axis. Any offset keeps the copy continuous across the wrap; its own seam
// (at n - offset) must stay outside both edge bands. The offset that best aligns the texture with itself in
// the bands (e.g. a whole number of brick courses) makes the cut nearly invisible. Coarse search on a
// subsampled grid, then refinement at full resolution.
// Repair searches only 3/8..5/8 of the tile: the copy duplicates content at the offset, and the nearer the offset is
// to half a tile the farther any duplicated element sits from its twin.
int bestCopyOffset(const std::vector<float> &rgb, int n, int band, bool vertical, bool repair = false) {
    const int lo = std::max(band + 2, repair ? 3 * n / 8 : n / 4), hi = std::min(n - band - 2, repair ? n - 3 * n / 8 : n - n / 4);
    if (lo >= hi) return n / 2;
    auto lum = [&](int across, int along) {
        size_t i = vertical ? at(along, across, n) : at(across, along, n);
        return kLinearLuminance[0] * rgb[i * 3] + kLinearLuminance[1] * rgb[i * 3 + 1] + kLinearLuminance[2] * rgb[i * 3 + 2];
    };
    auto score = [&](int offset, int stride) {
        double sum = 0;
        for (int along = 0; along < n; along += stride)
            for (int k = 0; k < band; k += stride) {
                for (int across : {k, n - 1 - k}) {
                    float d = lum(across, along) - lum((across + offset) % n, along);
                    sum += d * d;
                }
            }
        return sum;
    };
    const int coarse = std::max(1, n / 256);
    int best = n / 2;
    double bestScore = score(best, coarse);
    for (int offset = lo; offset <= hi; offset += coarse) {
        double value = score(offset, coarse);
        if (value < bestScore) { bestScore = value; best = offset; }
    }
    const int center = best;
    bestScore = score(center, std::max(1, coarse / 2));
    for (int offset = std::max(lo, center - coarse); offset <= std::min(hi, center + coarse); ++offset) {
        double value = score(offset, std::max(1, coarse / 2));
        if (value < bestScore) { bestScore = value; best = offset; }
    }
    return best;
}

// `repair` (explicit albedo repair, 1.4.0): the axis is always repaired; the cut stays in the inner half of the band,
// so a smeared or low-contrast strip along the old wrap is replaced rather than threaded by the cut; and the image is
// split into bands: detail (above sigma = max(4 reference px, band / 8)) follows the cut sharply while the low band
// follows it feathered at its own scale, so lighting or tone differences never form a step along the cut.
// Returns the copy offset (0 when the axis was left alone).
int seamCutAxis(std::vector<float> &rgb, std::vector<uint8_t> &alpha, int n, int band, bool vertical,
                bool repair = false, float scale = 1.0f, float *cutCostRatio = nullptr) {
    band = std::clamp(band, 4, n / 2 - 4);
    const int half = bestCopyOffset(rgb, n, band, vertical, repair);
    auto index = [&](int across, int along) {
        return vertical ? at(along, across, n) : at(across, along, n); // vertical: cut runs along x.
    };
    const std::vector<float> original(rgb);
    const std::vector<uint8_t> originalAlpha(alpha);
    std::vector<float> low, detail, contrast;         // Repair only: low band, detail and local contrast of the original.
    const float lowSigma = std::max(4.0f * scale, static_cast<float>(band) / 8.0f);
    const int lowRadius = std::max(1, static_cast<int>(std::lround(lowSigma * std::numbers::sqrt3_v<float>)));
    if (repair) {
        const int radius = lowRadius;
        low.resize(original.size());
        std::vector<float> channel(static_cast<size_t>(n) * n);
        for (int c = 0; c < 3; ++c) {
            for (size_t i = 0; i < channel.size(); ++i) channel[i] = original[i * 3 + c];
            auto blurred = smoothBlur(channel, n, n, radius, true);
            for (size_t i = 0; i < channel.size(); ++i) low[i * 3 + c] = blurred[i];
        }
        detail.resize(original.size());
        for (size_t i = 0; i < original.size(); ++i) detail[i] = original[i] - low[i];
        // Local contrast (mean |detail| over ~4 reference px): the cut avoids joining a sharp region to a soft or
        // smeared one, which reads as an edge even where the pixels themselves match.
        std::vector<float> magnitude(static_cast<size_t>(n) * n);
        for (size_t i = 0; i < magnitude.size(); ++i)
            magnitude[i] = std::abs(detail[i * 3]) + std::abs(detail[i * 3 + 1]) + std::abs(detail[i * 3 + 2]);
        contrast = smoothBlur(magnitude, n, n, std::max(1, static_cast<int>(std::lround(4.0f * scale * std::numbers::sqrt3_v<float>))), true);
    }
    const std::vector<float> &matched = repair ? detail : original;
    auto difference = [&](int across, int along) {
        size_t i = index(across, along), j = index((across + half) % n, along);
        float sum = 0;
        for (int c = 0; c < 3; ++c) { float d = matched[i * 3 + c] - matched[j * 3 + c]; sum += d * d; }
        if (repair) { float dc = contrast[i] - contrast[j]; sum += dc * dc; }
        float da = (static_cast<float>(originalAlpha[i]) - static_cast<float>(originalAlpha[j])) / 255.0f;
        return sum + da * da;
    };
    // Repair feathers the detail cut over +/- 3 reference px (12 px at 4K) so contrast changes across it read as
    // texture, not as an edge; legacy tiling keeps +/- 2 px.
    const float kFeather = repair ? std::max(2.0f, 3.0f * scale) : 2.0f;
    // Cost of leaving this axis alone: the source's own mismatch across the wrap, compared with the mean
    // mismatch between ordinary adjacent columns. A wrap no rougher than the texture's interior already
    // tiles, and cutting it would only add a defect where none exists.
    auto adjacentCost = [&](int a, int b) {
        double sum = 0;
        for (int v = 0; v < n; ++v) {
            size_t i = index(a, v), j = index(b, v);
            for (int c = 0; c < 3; ++c) { float d = original[i * 3 + c] - original[j * 3 + c]; sum += d * d; }
            float da = (static_cast<float>(originalAlpha[i]) - static_cast<float>(originalAlpha[j])) / 255.0f;
            sum += da * da;
        }
        return sum;
    };
    const double wrapCost = adjacentCost(n - 1, 0);
    double interiorCost = 0;
    for (int k = 0; k + 1 < n; ++k) interiorCost += adjacentCost(k, k + 1);
    if (!repair && wrapCost <= 1.5 * interiorCost / static_cast<double>(n - 1)) return 0;
    // Zone 0 spans [0, band) with the copy toward the image edge (u < path); zone 1 mirrors it. Repair keeps the
    // cut out of the outer half, next to the old wrap.
    const int innerMin = repair ? band / 2 : 1;
    std::vector<float> weight(static_cast<size_t>(n) * n, 0.0f); // Weight of the offset copy, indexed by index().
    double pathCost = 0, bandCost = 0;
    for (int zone = 0; zone < 2; ++zone) {
        const int lo = zone == 0 ? 0 : n - band;
        std::vector<float> cost(static_cast<size_t>(n) * band);
        for (int v = 0; v < n; ++v) for (int u = 0; u < band; ++u) cost[static_cast<size_t>(v) * band + u] = difference(lo + u, v);
        // Start at the band column with the least total difference; end at the same column.
        const int uLo = zone == 0 ? innerMin : 1, uHi = zone == 0 ? band - 1 : band - innerMin;
        int start = uLo;
        double best = std::numeric_limits<double>::max();
        for (int u = uLo; u < uHi; ++u) {
            double total = 0;
            for (int v = 0; v < n; ++v) total += cost[static_cast<size_t>(v) * band + u];
            if (total < best) { best = total; start = u; }
        }
        const float inf = std::numeric_limits<float>::infinity();
        std::vector<float> energy(static_cast<size_t>(n) * band, inf);
        std::vector<int8_t> step(static_cast<size_t>(n) * band, 0);
        energy[start] = cost[start];
        for (int v = 1; v < n; ++v) for (int u = uLo; u < uHi; ++u) {
            float bestPrev = inf; int8_t move = 0;
            for (int8_t d = -1; d <= 1; ++d) {
                float e = energy[static_cast<size_t>(v - 1) * band + u + d];
                if (e < bestPrev) { bestPrev = e; move = d; }
            }
            if (bestPrev == inf) continue;
            energy[static_cast<size_t>(v) * band + u] = bestPrev + cost[static_cast<size_t>(v) * band + u];
            step[static_cast<size_t>(v) * band + u] = move;
        }
        std::vector<int> path(n);
        int u = start;
        if (energy[static_cast<size_t>(n - 1) * band + u] == inf) { // Unreachable only for tiny images.
            float e = inf;
            for (int k = uLo; k < uHi; ++k) if (energy[static_cast<size_t>(n - 1) * band + k] < e) { e = energy[static_cast<size_t>(n - 1) * band + k]; u = k; }
        }
        for (int v = n - 1; v >= 0; --v) { path[v] = u; u += step[static_cast<size_t>(v) * band + u]; }
        // Visibility of the cut: its mean mismatch against the mismatch of ordinary neighbouring pixels (across the
        // cut direction) in the same band. Near or below 1 the join reads like any other pair of neighbours.
        for (int v = 0; v < n; ++v) {
            pathCost += cost[static_cast<size_t>(v) * band + path[v]];
            for (int k = uLo; k < uHi; ++k) {
                size_t i = index(lo + k, v), j = index(lo + k + 1, v);
                float sum = 0;
                for (int c = 0; c < 3; ++c) { float d = matched[i * 3 + c] - matched[j * 3 + c]; sum += d * d; }
                bandCost += sum / (uHi - uLo);
            }
        }
        for (int v = 0; v < n; ++v) for (int k = 0; k < band; ++k) {
            // Signed distance toward the image edge, where the offset copy is used.
            float d = zone == 0 ? static_cast<float>(path[v] - k) : static_cast<float>(k - path[v]);
            weight[index(lo + k, v)] = smoothstep01((d + kFeather) / (2.0f * kFeather));
        }
    }
    // Multi-band join (repair): the low band follows the same cut, feathered by the low band's own scale, so each
    // region keeps its own low band and detail together (mixing one image's low band with another's detail reads as
    // a milky haze) while tone still changes smoothly across the cut.
    if (cutCostRatio) *cutCostRatio = bandCost > 0 ? static_cast<float>(pathCost / bandCost) : 0.0f;
    std::vector<float> lowWeight;
    if (repair) lowWeight = smoothBlur(weight, n, n, lowRadius, true);
    for (int across = 0; across < n; ++across) {
        for (int along = 0; along < n; ++along) {
            size_t i = index(across, along);
            float w = weight[i];
            const float lw = repair ? lowWeight[i] : 0.0f;
            if (w <= 0 && lw <= 1e-6f) continue;
            size_t j = index((across + half) % n, along);
            if (repair) {
                for (int c = 0; c < 3; ++c)
                    rgb[i * 3 + c] = low[i * 3 + c] + (low[j * 3 + c] - low[i * 3 + c]) * lw +
                                     detail[i * 3 + c] + (detail[j * 3 + c] - detail[i * 3 + c]) * w;
            } else {
                for (int c = 0; c < 3; ++c) rgb[i * 3 + c] = original[i * 3 + c] + (original[j * 3 + c] - original[i * 3 + c]) * w;
            }
            alpha[i] = static_cast<uint8_t>(std::lround(originalAlpha[i] + (static_cast<float>(originalAlpha[j]) - originalAlpha[i]) * w));
        }
    }
    return half;
}

// Wrap-seam measures of a linear-light luminance image (1.4.0). Pixel: mean opposite-edge step / mean adjacent step.
// Tone: the same on a Gaussian (sigma 8 reference px) blur, which shows lighting or colour steps that an edge-blended
// seam hides at pixel scale. Detail: fine contrast within 24 reference px of either wrap line / elsewhere (a
// smeared band reads below 1).
PBRLabWrapSeam wrapSeam(const std::vector<uint8_t> &rgba, int n, const std::array<float, 256> &lut) {
    const size_t count = static_cast<size_t>(n) * n;
    std::vector<float> lum(count);
    for (size_t i = 0; i < count; ++i)
        lum[i] = kLinearLuminance[0] * lut[rgba[i * 4]] + kLinearLuminance[1] * lut[rgba[i * 4 + 1]] + kLinearLuminance[2] * lut[rgba[i * 4 + 2]];
    const float scale = static_cast<float>(n) / kReferenceSize;
    auto ratios = [&](const std::vector<float> &f, float &rx, float &ry) {
        double sx = 0, sy = 0, ax = 0, ay = 0;
        for (int k = 0; k < n; ++k) {
            sx += std::abs(f[at(0, k, n)] - f[at(n - 1, k, n)]);
            sy += std::abs(f[at(k, 0, n)] - f[at(k, n - 1, n)]);
        }
        for (int y = 0; y < n; ++y) for (int x = 0; x + 1 < n; ++x) {
            ax += std::abs(f[at(x + 1, y, n)] - f[at(x, y, n)]);
            ay += std::abs(f[at(y, x + 1, n)] - f[at(y, x, n)]);
        }
        rx = ax > 0 ? static_cast<float>((sx / n) / (ax / (static_cast<double>(n) * (n - 1)))) : 0.0f;
        ry = ay > 0 ? static_cast<float>((sy / n) / (ay / (static_cast<double>(n) * (n - 1)))) : 0.0f;
    };
    PBRLabWrapSeam seam{};
    ratios(lum, seam.pixel_x, seam.pixel_y);
    const int toneRadius = std::max(1, static_cast<int>(std::lround(8.0f * scale * std::numbers::sqrt3_v<float>)));
    ratios(smoothBlur(lum, n, n, toneRadius, true), seam.tone_x, seam.tone_y);
    auto fine = smoothBlur(lum, n, n, std::max(1, static_cast<int>(std::lround(2.0f * scale))), true);
    const int reach = std::max(1, static_cast<int>(std::lround(24.0f * scale)));
    double nearSum = 0, farSum = 0; size_t nearCount = 0, farCount = 0;
    for (int y = 0; y < n; ++y) for (int x = 0; x < n; ++x) {
        const float d = std::abs(lum[at(x, y, n)] - fine[at(x, y, n)]);
        const bool near = std::min(x, n - 1 - x) < reach || std::min(y, n - 1 - y) < reach;
        (near ? nearSum : farSum) += d; ++(near ? nearCount : farCount);
    }
    seam.detail = farSum > 0 && nearCount ? static_cast<float>((nearSum / nearCount) / (farSum / farCount)) : 1.0f;
    return seam;
}

// Optional source conditioning (delighting, then tiling or explicit albedo repair), shared by PBRLabDerive and
// PBRLabConditionAlbedo. Both steps work in linear light and re-encode sRGB albedo; with both disabled the albedo
// stays a byte-exact copy of the source.
void conditionAlbedo(std::vector<uint8_t> &albedo, int width, const PBRLabRecipe *recipe, bool tiled,
                     const std::array<float, 256> &lut, PBRLabAlbedoRepairInfo &info) {
    const size_t count = static_cast<size_t>(width) * width;
    const bool repair = recipe->albedo_repair != 0;
    const float bandFraction = repair && recipe->seamless_blend <= 0 ? kDefaultRepairBand : recipe->seamless_blend;
    const int blendWidth = static_cast<int>(std::lround(bandFraction * static_cast<float>(width)));
    const bool seamless = blendWidth >= 1 && width >= 8;
    const float scale = static_cast<float>(width) / kReferenceSize;
    info.band_fraction = seamless ? bandFraction : 0.0f;
    const bool equalize = recipe->albedo_equalize > 0.0f;
    if (repair) info.before = wrapSeam(albedo, width, lut);
    if (seamless || equalize) {
        std::vector<float> rgb(count * 3);
        for (size_t i = 0; i < count; ++i)
            for (int c = 0; c < 3; ++c) rgb[i * 3 + c] = lut[albedo[i * 4 + c]];
        std::vector<uint8_t> alpha(count);
        for (size_t i = 0; i < count; ++i) alpha[i] = albedo[i * 4 + 3];
        if (equalize) {
            // Divide out low-frequency illumination (a smooth luminance field ~1/8 of the tile)
            // toward the mean, preserving hue. Wraps when tiled so the correction is tileable.
            std::vector<float> lum(count);
            double mean = 0;
            for (size_t i = 0; i < count; ++i) {
                lum[i] = kLinearLuminance[0] * rgb[i * 3] + kLinearLuminance[1] * rgb[i * 3 + 1] +
                         kLinearLuminance[2] * rgb[i * 3 + 2];
                mean += lum[i];
            }
            mean /= static_cast<double>(count);
            // Clamp rather than wrap when the source is about to be made tileable: its edges do not match yet.
            auto lowFrequency = smoothBlur(lum, width, width, std::max(2, width / 8), tiled && !seamless);
            const float target = static_cast<float>(mean);
            for (size_t i = 0; i < count; ++i) {
                float gain = std::pow(target / std::max(lowFrequency[i], 1e-4f), recipe->albedo_equalize);
                gain = std::clamp(gain, .25f, 4.0f);
                for (int c = 0; c < 3; ++c) rgb[i * 3 + c] = std::min(rgb[i * 3 + c] * gain, 1.0f);
            }
        }
        // Legacy tiling follows seamless_mode; explicit repair uses the requested method, or auto (below).
        // Auto quilts first and keeps the quilt unless a cut is far more visible than ordinary neighbouring pixels
        // (its mean mismatch over 4x that of adjacent pixels in the band); then it falls back to the
        // histogram-preserving blend, which cannot leave an edge but ghosts large discrete elements (leaves, twigs,
        // pebbles). On nine seamed 4K terrain albedos the quilt looked as good or better in every case.
        uint32_t method = recipe->seamless_mode == 1 ? 2u : 1u;
        if (repair) method = recipe->albedo_repair == 3 ? 2u : recipe->albedo_repair;
        if (seamless && method == 2) {
            const std::vector<float> rgbBefore = recipe->albedo_repair == 3 ? rgb : std::vector<float>{};
            const std::vector<uint8_t> alphaBefore = recipe->albedo_repair == 3 ? alpha : std::vector<uint8_t>{};
            float ratioX = 0, ratioY = 0;
            info.offset_x = static_cast<uint32_t>(seamCutAxis(rgb, alpha, width, blendWidth, false, repair, scale, &ratioX));
            info.offset_y = static_cast<uint32_t>(seamCutAxis(rgb, alpha, width, blendWidth, true, repair, scale, &ratioY));
            info.cut_cost_ratio = std::max(ratioX, ratioY);
            if (recipe->albedo_repair == 3 && info.cut_cost_ratio > kAutoCutCostRatio) {
                rgb = rgbBefore; alpha = alphaBefore; method = 1;
            }
        }
        if (seamless) info.method = method;
        if (seamless && method == 1) {
            info.offset_x = info.offset_y = static_cast<uint32_t>(width / 2);
            // Histogram-preserving half-period offset blend (Heitz & Neyret 2018). The offset copy
            // is continuous across the wrap and its own seam sits where the weight is zero, so one
            // pass per axis removes that axis' seam while the other stays continuous. Blending in
            // Gaussianized space with variance renormalization keeps the texture's contrast and
            // value distribution instead of washing out the blend zone like a linear cross-fade.
            // Repair uses the copy alone over the outer half of the band (replacing any smeared strip along the old
            // wrap) and blends only across the inner half, which also halves the width that can ghost.
            auto weight = [&](int p) {
                const float d = static_cast<float>(std::min(p, width - 1 - p));
                if (repair) return 1.0f - smoothstep01((d - .5f * blendWidth) / (.5f * static_cast<float>(blendWidth)));
                return 1.0f - smoothstep01(d / static_cast<float>(blendWidth));
            };
            const int half = width / 2;
            std::vector<float> gauss(count);
            for (int c = 0; c < 3; ++c) {
                HistogramTransform transform;
                transform.build(rgb, c, count);
                for (size_t i = 0; i < count; ++i) gauss[i] = transform.forward(rgb[i * 3 + c]);
                auto blendAxis = [&](bool vertical) {
                    std::vector<float> source(gauss);
                    for (int y = 0; y < width; ++y) for (int x = 0; x < width; ++x) {
                        float w = weight(vertical ? y : x);
                        if (w <= 0) continue;
                        size_t i = at(x, y, width);
                        size_t j = vertical ? at(x, (y + half) % width, width) : at((x + half) % width, y, width);
                        gauss[i] = ((1.0f - w) * source[i] + w * source[j]) /
                                   std::sqrt((1.0f - w) * (1.0f - w) + w * w);
                    }
                };
                blendAxis(false);
                blendAxis(true);
                for (size_t i = 0; i < count; ++i) rgb[i * 3 + c] = transform.inverse(gauss[i]);
            }
            // Coverage is not a stochastic texture: cross-fade alpha linearly.
            std::vector<uint8_t> alphaCopy(alpha);
            for (int y = 0; y < width; ++y) for (int x = 0; x < width; ++x) {
                float w = weight(x);
                if (w <= 0) continue;
                size_t i = at(x, y, width), j = at((x + half) % width, y, width);
                alpha[i] = static_cast<uint8_t>(std::lround(alphaCopy[i] + (alphaCopy[j] - alphaCopy[i]) * w));
            }
            alphaCopy = alpha;
            for (int y = 0; y < width; ++y) {
                float w = weight(y);
                if (w <= 0) continue;
                for (int x = 0; x < width; ++x) {
                    size_t i = at(x, y, width), j = at(x, (y + half) % width, width);
                    alpha[i] = static_cast<uint8_t>(std::lround(alphaCopy[i] + (alphaCopy[j] - alphaCopy[i]) * w));
                }
            }
        }
        parallelRows(width, [&](int y0, int y1) {
            for (int y = y0; y < y1; ++y) for (int x = 0; x < width; ++x) {
                size_t i = at(x, y, width);
                for (int c = 0; c < 3; ++c) albedo[i * 4 + c] = srgbByte(rgb[i * 3 + c]);
                albedo[i * 4 + 3] = alpha[i];
            }
        }, nullptr, nullptr, 0, 0);
    }
    if (repair) info.after = wrapSeam(albedo, width, lut);
}

// Precomputed horizon sample for one side of one GTAO slice. Samples lie exactly on the slice line and
// are read bilinearly, so planar surfaces of any orientation produce exact horizons.
struct AOSample { int x0, y0; float fx, fy, distanceSquared, weight; };
struct AOSlice {
    float dirX, dirY;                                  // Image-space slice direction (x right, y down).
    std::array<AOSample, kAOStepsPerSide> positive{}, negative{};
    int count = 0;
};
AOSample makeSample(float ox, float oy, float weight) {
    float fx0 = std::floor(ox), fy0 = std::floor(oy);
    return {static_cast<int>(fx0), static_cast<int>(fy0), ox - fx0, oy - fy0, ox * ox + oy * oy, weight};
}
std::array<AOSlice, kAOSlices> makeSlices(float radius) {
    std::array<AOSlice, kAOSlices> slices{};
    for (int s = 0; s < kAOSlices; ++s) {
        float phi = std::numbers::pi_v<float> * static_cast<float>(s) / kAOSlices;
        auto &slice = slices[s];
        slice.dirX = std::cos(phi); slice.dirY = std::sin(phi);
        if (std::abs(slice.dirX) < 1e-6f) slice.dirX = 0;
        if (std::abs(slice.dirY) < 1e-6f) slice.dirY = 0;
        // Quadratic spacing from a 16 px radius; uniform below 4 px, where squared steps would crowd under a pixel
        // and AO would change with resolution.
        const float power = 1.0f + std::clamp((radius - 4.0f) / 12.0f, 0.0f, 1.0f);
        for (int step = 1; step <= kAOStepsPerSide; ++step) {
            const float t = static_cast<float>(step) / kAOStepsPerSide;
            float distance = radius * std::pow(t, power);
            if (distance < .5f) continue;
            const float weight = std::clamp((radius - distance) / (kAOFalloffRange * radius), 0.0f, 1.0f);
            float ox = slice.dirX * distance, oy = slice.dirY * distance;
            slice.positive[slice.count] = makeSample(ox, oy, weight);
            slice.negative[slice.count] = makeSample(-ox, -oy, weight);
            ++slice.count;
        }
    }
    return slices;
}
} // namespace

struct PBRLabResult {
    std::array<StoredMap, kMapCount> maps;
    std::array<bool, kMapCount> present{};
    uint32_t width = 0;
    PBRLabSeamMetrics seam{};
    PBRLabDerivationInfo info{};
    PBRLabAlbedoRepairInfo repair{};
};

extern "C" const char *PBRLabVersion(void) { return "1.7.0"; }

namespace {
// Baked lighting (1.6.0, docs/DERIVATION.md "Baked lighting"). Generated and photographed colour maps often carry the
// shading of their own relief: a highlight on one side of a rivet, a shadowed rib flank, a darker steep puff edge. The
// learned relief predicts that shading. Under one distant light, n.l of a gently sloped surface is about
// lz (1 - |g|^2 / 2) - lx gx - ly gy, so in log luminance the shading is linear in the slope components and the squared
// slope. Those three features and the height itself (which stands in for occlusion, crevice dirt and holes: albedo
// that legitimately follows relief) are band-passed (2-128 reference px) and fitted to the band-passed log luminance by
// least squares. Only the n.l part is returned (log-domain shading per pixel); `explained` is its share of the band's
// variance. A positive squared-slope weight (steep = brighter) is not n.l shading and is dropped.
std::vector<float> bakedShading(const std::vector<float> &logLum, const std::vector<float> &learned, int width, int height,
                                bool tiled, float scale, double &explained) {
    const size_t count = static_cast<size_t>(width) * height;
    explained = 0;
    auto radius = [&](float sigma) { return std::max(1, static_cast<int>(std::lround(sigma * std::numbers::sqrt3_v<float> * scale))); };
    const int lo = radius(kBakedLightLowSigma), hi = radius(std::min(kBakedLightHighSigma, kReferenceSize / 8.0f));
    if (hi <= lo) return {};
    auto band = [&](const std::vector<float> &f) {
        auto fine = smoothBlur(f, width, height, lo, tiled);
        auto coarse = smoothBlur(f, width, height, hi, tiled);
        for (size_t i = 0; i < count; ++i) fine[i] -= coarse[i];
        return fine;
    };
    std::vector<float> gx(count), gy(count), g2(count);
    {
        const auto smooth = smoothBlur(learned, width, height, lo, tiled);
        for (int y = 0; y < height; ++y) for (int x = 0; x < width; ++x) {
            auto H = [&](int xx, int yy) { return smooth[at(border(xx, width, tiled), border(yy, height, tiled), width)]; };
            const size_t i = at(x, y, width);
            gx[i] = .5f * (H(x + 1, y) - H(x - 1, y));
            gy[i] = .5f * (H(x, y + 1) - H(x, y - 1));
            g2[i] = gx[i] * gx[i] + gy[i] * gy[i];
        }
    }
    // Each slope feature is released once banded (memory only; the bands are unchanged).
    std::array<std::vector<float>, 4> features;
    features[0] = band(learned);
    features[1] = band(gx); release(gx);
    features[2] = band(gy); release(gy);
    features[3] = band(g2); release(g2);
    const auto target = band(logLum);
    double total = 0;
    for (float t : target) total += static_cast<double>(t) * t;
    if (total <= 1e-12) return {};
    auto solve = [&](int n, std::array<double, 4> &c) {
        std::array<std::array<double, 5>, 4> m{};
        for (size_t i = 0; i < count; ++i)
            for (int a = 0; a < n; ++a) {
                const double fa = features[a][i];
                for (int b = 0; b < n; ++b) m[a][b] += fa * features[b][i];
                m[a][n] += fa * target[i];
            }
        for (int col = 0; col < n; ++col) { // Gaussian elimination with partial pivoting.
            int pivot = col;
            for (int r = col + 1; r < n; ++r) if (std::abs(m[r][col]) > std::abs(m[pivot][col])) pivot = r;
            if (std::abs(m[pivot][col]) < 1e-12 * (1.0 + std::abs(m[col][col]))) return false;
            std::swap(m[col], m[pivot]);
            for (int r = 0; r < n; ++r) {
                if (r == col) continue;
                const double f = m[r][col] / m[col][col];
                for (int k = col; k <= n; ++k) m[r][k] -= f * m[col][k];
            }
        }
        c = {};
        for (int a = 0; a < n; ++a) c[a] = m[a][n] / m[a][a];
        return true;
    };
    std::array<double, 4> c{};
    if (!solve(4, c)) return {};
    if (c[3] > 0 && !solve(3, c)) return {};
    std::vector<float> shading(count);
    double residual = 0;
    for (size_t i = 0; i < count; ++i) {
        shading[i] = static_cast<float>(c[1] * features[1][i] + c[2] * features[2][i] + c[3] * features[3][i]);
        const double r = target[i] - shading[i];
        residual += r * r;
    }
    explained = std::clamp(1.0 - residual / total, 0.0, 1.0);
    return shading;
}
} // namespace

extern "C" PBRLabRecipe PBRLabDefaultRecipe(PBRLabPreset preset) {
    PBRLabRecipe r{};
    r.preset = preset >= PBRLabPresetFlat && preset <= PBRLabPresetBareMetal ? preset : PBRLabPresetFlat;
    r.height_strength = r.preset == PBRLabPresetFlat ? 0.0f : 0.22f;
    r.height_polarity = 1;
    r.roughness_base = .55f;
    if (r.preset == PBRLabPresetStone) r.roughness_base = .78f;
    if (r.preset == PBRLabPresetFabric) r.roughness_base = .85f;
    if (r.preset == PBRLabPresetOrganic) r.roughness_base = .72f;
    if (r.preset == PBRLabPresetCoatedMetal) r.roughness_base = .38f;
    if (r.preset == PBRLabPresetBareMetal) r.roughness_base = .3f;
    r.roughness_variation = r.preset == PBRLabPresetFlat ? 0.0f : .3f;
    r.ao_radius_pixels = 16.0f; // 1.6.0 (10 before): with quadratic taps it reaches seams and pressed ribs, not only pits.
    r.tile_wrap = 1;
    r.assigned_metalness_enabled = 0;
    r.assigned_metalness = 0;
    r.bent_normal_enabled = 0;
    r.normal_strength = 1.0f;
    r.normal_y_down = 0;
    r.ao_strength = 1.0f;
    r.albedo_equalize = 0.0f;
    r.seamless_blend = 0.0f;
    r.guide_normal_weight = 0.0f;
    r.seamless_mode = 1;
    r.albedo_repair = 0;
    r.mid_relief_share = r.preset == PBRLabPresetFlat ? 0.0f : kDefaultMidReliefShare;
    r.tile_metres = 0.0f;
    r.roughness_albedo_limit = kDefaultRoughnessAlbedoLimit;
    r.substrate_relief = 0.0f;
    r.learned_form_amplitude = r.preset == PBRLabPresetFlat ? 0.0f : 1.0f;
    r.baked_light_removal = r.preset == PBRLabPresetFlat ? 0.0f : 1.0f;
    r.detail_evenness = 0.0f;
    r.native_detail = 0.0f;  // 1.7.0: off by default, so the default recipe reproduces 1.6.0.
    return r;
}

extern "C" PBRLabResult *PBRLabDerive(const PBRLabInput *input, const PBRLabRecipe *recipe,
                                  PBRLabProgressCallback progress, void *context,
                                  char *error, size_t error_capacity) {
    setError(error, error_capacity, "");
    std::string why;
    if (!valid(input, recipe, why)) { setError(error, error_capacity, why.c_str()); return nullptr; }
    // An authored normal map is the geometry: integrate it into height at full weight in place of guide normals.
    PBRLabInput authoredInput;
    PBRLabRecipe authoredRecipe;
    if (input->authored_normal_rgba8 && !input->height_override_r16) {
        authoredInput = *input;
        authoredInput.guide_normal_rgba8 = input->authored_normal_rgba8;
        authoredInput.guide_normal_row_bytes = input->authored_normal_row_bytes;
        authoredRecipe = *recipe;
        authoredRecipe.guide_normal_weight = 1.0f;
        input = &authoredInput;
        recipe = &authoredRecipe;
    }
    try {
        const int width = static_cast<int>(input->width);
        const int height = static_cast<int>(input->height);
        const size_t count = static_cast<size_t>(width) * height;
        const bool tiled = recipe->tile_wrap != 0;
        auto result = std::make_unique<PBRLabResult>();
        result->width = input->width;
        auto addRGBA = [&](PBRLabMapKind kind, PBRLabPixelFormat format) -> std::vector<uint8_t> & {
            auto &m = result->maps[kind];
            m.format = format;
            m.rowBytes = static_cast<size_t>(width) * 4;
            m.data.resize(count * 4);
            result->present[kind] = true;
            return m.data;
        };
        // Memory: only the albedo exists up front; every other map is allocated just before it is written, so the
        // float intermediates of the relief and roughness stages never coexist with the finished maps.
        auto &albedo = addRGBA(PBRLabMapAlbedo, PBRLabPixelFormatRGBA8SRGB);

        std::array<float, 256> lut{};
        for (unsigned i = 0; i < 256; ++i) lut[i] = linear(static_cast<uint8_t>(i));
        for (int y = 0; y < height; ++y) {
            const uint8_t *src = input->rgba8 + static_cast<size_t>(y) * input->rgba_row_bytes;
            std::memcpy(albedo.data() + static_cast<size_t>(y) * width * 4, src, static_cast<size_t>(width) * 4);
        }

        PBRLabAlbedoRepairInfo repairInfo{};
        conditionAlbedo(albedo, width, recipe, tiled, lut, repairInfo);
        std::vector<float> luminance(count);
        for (size_t i = 0; i < count; ++i)
            luminance[i] = kLinearLuminance[0] * lut[albedo[i * 4]] +
                           kLinearLuminance[1] * lut[albedo[i * 4 + 1]] +
                           kLinearLuminance[2] * lut[albedo[i * 4 + 2]];
        checkpoint(progress, context, .08f);

        // Every spatial scale is defined at a 1024-pixel reference and scaled with the tile, so a 512 preview
        // and a 4K export describe the same surface.
        const float scale = static_cast<float>(width) / kReferenceSize;
        auto radius = [&](float referencePixels) { return std::max(1, static_cast<int>(std::lround(referencePixels * scale))); };
        // Shading is multiplicative (image = albedo x irradiance), so relief cues are read from log luminance:
        // the same relief gives the same signal on dark basalt and pale limestone.
        std::vector<float> logLum(count);
        for (size_t i = 0; i < count; ++i) logLum[i] = std::log(luminance[i] + kLogLuminanceFloor);

        const bool inferHeight = !input->height_override_r16 && recipe->preset != PBRLabPresetFlat;
        const bool useGuide = !input->height_override_r16 && input->guide_normal_rgba8 && recipe->guide_normal_weight > 0;
        const float polarity = static_cast<float>(recipe->height_polarity);
        const float guideWeight = useGuide ? recipe->guide_normal_weight : 0.0f;
        // Geometry is carried in pixels of depth (so its gradient is the tangent of the surface slope) before
        // normal_strength, which scales the whole surface: normals, AO, diagnostics and the height span.
        std::vector<float> geometry(count, 0.0f);
        std::vector<float> bakedLight; // Log-domain shading to divide out of the albedo (1.6.0); empty = none.
        PBRLabDerivationInfo info{};
        info.detail_polarity = recipe->height_polarity;
        info.baked_lighting = -1.0f;
        if (input->height_override_r16) {
            for (int y = 0; y < height; ++y) {
                const uint8_t *row = input->height_override_r16 + static_cast<size_t>(y) * input->height_override_row_bytes;
                for (int x = 0; x < width; ++x) {
                    uint16_t authored = static_cast<uint16_t>(row[x * 2] | (row[x * 2 + 1] << 8));
                    geometry[at(x, y, width)] = static_cast<float>(authored) / 65535.0f * kNormalDepthPixels * scale;
                }
            }
        } else {
            std::vector<float> signal;
            double signalRms = 0;
            if (inferHeight) {
                auto small = smoothBlur(logLum, width, height, radius(2), tiled);
                checkpoint(progress, context, .14f);
                auto medium = smoothBlur(logLum, width, height, radius(8), tiled);
                checkpoint(progress, context, .20f);
                auto large = smoothBlur(logLum, width, height, radius(24), tiled);
                std::vector<float> high(count);
                for (size_t i = 0; i < count; ++i) high[i] = logLum[i] - small[i];
                // Detail evenness (1.6.0). The fine band's rms slope is dominated by a few strong edges (fastener rims,
                // seams, scuffs), so a global amplitude prior leaves quiet regions such as paint or plate faces flat.
                // Each pixel's fine detail is lifted by (tile rms / local rms over 16 reference px)^evenness, at most
                // kDetailEvennessMaxGain, never lowered; the relief prior still sets the overall amplitude afterwards.
                if (recipe->detail_evenness > 0) {
                    std::vector<float> energy(count);
                    double total = 0;
                    for (size_t i = 0; i < count; ++i) { energy[i] = high[i] * high[i]; total += energy[i]; }
                    const float global = static_cast<float>(std::sqrt(total / static_cast<double>(count)));
                    if (global > 1e-6f) {
                        energy = smoothBlur(std::move(energy), width, height, radius(kDetailEvennessWindow), tiled);
                        for (size_t i = 0; i < count; ++i) {
                            const float local = std::sqrt(std::max(energy[i], 0.0f));
                            const float ratio = global / std::max(local, global / kDetailEvennessMaxGain);
                            high[i] *= std::clamp(std::pow(ratio, recipe->detail_evenness), 1.0f, kDetailEvennessMaxGain);
                        }
                    }
                }
                for (size_t i = 0; i < count; ++i)
                    high[i] = presetSignal(recipe->preset, high[i], small[i] - medium[i], medium[i] - large[i]);
                signal = std::move(high);
                signalRms = rmsSlope(signal, width, height, tiled);
            }
            // Relief amplitude is an explicit prior: the preset's target rms surface slope, scaled by height_strength.
            const float target = reliefTarget(recipe->preset) * recipe->height_strength / kDefaultHeightStrength;
            const bool hasSignal = inferHeight && signalRms > 1e-9;
            if (useGuide) {
                auto learned = guideHeight(input, width, height, tiled);
                checkpoint(progress, context, .24f);
                {
                    double explained = 0;
                    auto shading = bakedShading(logLum, learned, width, height, tiled, scale, explained);
                    info.baked_lighting = static_cast<float>(explained);
                    // An authored albedo with its authored normal map is the artist's: measured, never changed.
                    const double removal = input->authored_normal_rgba8 ? 0.0 : recipe->baked_light_removal *
                        std::clamp((explained - kBakedLightStart) / (kBakedLightFull - kBakedLightStart), 0.0, 1.0);
                    if (removal > 0 && !shading.empty()) {
                        for (auto &v : shading) v *= static_cast<float>(removal);
                        bakedLight = std::move(shading);
                        info.baked_lighting_removed = static_cast<float>(removal);
                    }
                }
                // Learned form: the band between the crossover and a fifth of the tile. Scene-trained estimators
                // add tile-scale bowls and tilt below that band and are blurred above it.
                const bool measured = input->guide_normals_measured != 0;
                const int formRadius = std::max(4, static_cast<int>(std::lround(static_cast<float>(width) *
                                                                                 (measured ? kMeasuredFormCutFraction : kFormCutFraction))));
                std::vector<float> band = smoothBlur(learned, width, height, formRadius, tiled);
                for (size_t i = 0; i < count; ++i) band[i] = learned[i] - band[i];
                // 1.6.0 (learned amplitude): the form is the whole learned band, sharp walls included, and the photo
                // supplies only the detail finer than sigma 1.5 px.
                const bool learnedAmplitude = recipe->learned_form_amplitude > 0 && !measured;
                const int crossover = radius(learnedAmplitude ? kLearnedCrossoverPixels : kCrossoverPixels);
                if (hasSignal) {
                    auto form = learnedAmplitude ? std::move(band) : smoothBlur(band, width, height, crossover, tiled);
                    release(band);
                    const double formRms = rmsSlope(form, width, height, tiled);
                    // The learned field orients the fine detail: correlate both in a band the estimator resolves.
                    auto learnedFine = smoothBlur(learned, width, height, radius(kCorrelationLow), tiled);
                    auto learnedCoarse = smoothBlur(std::move(learned), width, height, radius(kCorrelationHigh), tiled);
                    for (size_t i = 0; i < count; ++i) learnedFine[i] -= learnedCoarse[i];
                    release(learnedCoarse);
                    auto signalFine = smoothBlur(signal, width, height, radius(kCorrelationLow), tiled);
                    auto signalCoarse = smoothBlur(signal, width, height, radius(kCorrelationHigh), tiled);
                    double sab = 0, saa = 0, sbb = 0;
                    for (size_t i = 0; i < count; ++i) {
                        double la = learnedFine[i], sb = signalFine[i] - signalCoarse[i];
                        sab += la * sb; saa += la * la; sbb += sb * sb;
                    }
                    release(learnedFine); release(signalFine); release(signalCoarse);
                    const double correlation = saa > 0 && sbb > 0 ? sab / std::sqrt(saa * sbb) : 0.0;
                    const float detailSign = std::abs(correlation) >= kPolarityConfidence ? (correlation < 0 ? -1.0f : 1.0f) : 1.0f;
                    std::vector<float> detail = smoothBlur(signal, width, height, crossover, tiled);
                    for (size_t i = 0; i < count; ++i) detail[i] = signal[i] - detail[i];
                    const double detailRms = rmsSlope(detail, width, height, tiled);
                    info.learned_form_rms_slope = static_cast<float>(formRms);
                    // Learned form earns its share of the slope energy by its own amplitude: an estimator that sees
                    // an almost flat surface contributes little form rather than having its noise amplified.
                    double share = target > 0 ? std::clamp(kFormGain * formRms / target, 0.0, kMaxFormShare) : 0.0;
                    if (formRms <= 1e-9) share = 0;
                    if (detailRms <= 1e-9) share = formRms > 1e-9 ? 1.0 : 0.0;
                    const float heuristicScale = static_cast<float>(polarity / signalRms);
                    if (measured) {
                        // Measured form keeps its own slope (pixels of depth per pixel = the surface tangent) and its
                        // own sign; the photo's detail fills in the rest of the target slope beneath it.
                        const double detailTarget = std::sqrt(std::max(static_cast<double>(target) * target - formRms * formRms,
                                                                       std::pow(kMeasuredMinDetailFraction * target, 2.0)));
                        const float scaledDetail = detailRms > 1e-9 ? static_cast<float>(detailTarget / detailRms) * detailSign : 0.0f;
                        for (size_t i = 0; i < count; ++i)
                            geometry[i] = (1.0f - guideWeight) * heuristicScale * target * signal[i] +
                                          guideWeight * (form[i] + polarity * scaledDetail * detail[i]);
                        const double formEnergy = formRms * formRms;
                        info.learned_form_share = static_cast<float>(formEnergy / std::max(formEnergy + detailTarget * detailTarget, 1e-18)) * guideWeight;
                        info.learned_detail_correlation = static_cast<float>(correlation);
                        info.detail_polarity = static_cast<int32_t>(guideWeight >= .5f ? detailSign * polarity : polarity);
                        info.measured_form_rms_slope = static_cast<float>(formRms);
                    } else {
                    // height_polarity -1 inverts the learned relief too (1.4.0): the learned field decides the
                    // direction, the recipe can still flip it.
                    // Learned amplitude (1.6.0). Up to 1.5.0 the fused field was always rescaled to the preset target,
                    // so the estimator's deep seams, fasteners and perforations were flattened to the prior (a riveted
                    // plate kept a third of the slope the estimator saw) and the form took slope away from the photo
                    // detail. With learned_form_amplitude a > 0 the form keeps a x the guide's own rms slope (at most
                    // kMaxLearnedFormSlope) and the photo detail moves toward the full target. a = 0 is exactly the
                    // 1.5.0 fusion.
                    const double amplitude = std::clamp(static_cast<double>(recipe->learned_form_amplitude), 0.0, 2.0);
                    const double learnedSlope = learnedAmplitude ? guideSlopeRms(input, width, height) : formRms;
                    info.learned_form_rms_slope = static_cast<float>(learnedSlope);
                    const double keptForm = std::min(amplitude * learnedSlope, kMaxLearnedFormSlope);
                    // At amplitude 1 the form is exactly the estimator's (never amplified) and the detail is the
                    // whole target; in between both move linearly from their 1.5.0 shares.
                    const double toward = std::min(amplitude, 1.0);
                    const double formSlope = std::max(std::sqrt(share) * target * (1.0 - toward), keptForm);
                    const double detailShare = std::sqrt(1.0 - share);
                    const double detailSlope = (detailShare + (1.0 - detailShare) * toward) * target;
                    const double fusedSlope = std::sqrt(formSlope * formSlope + detailSlope * detailSlope);
                    const float formGain = formRms > 1e-9 ? static_cast<float>(formSlope / formRms) : 0.0f;
                    const float detailGain = detailRms > 1e-9 ? static_cast<float>(detailSlope / detailRms) * detailSign : 0.0f;
                    auto &mixed = geometry; // Mixed in place: the geometry is still all zero here.
                    for (size_t i = 0; i < count; ++i)
                        mixed[i] = (1.0f - guideWeight) * heuristicScale * target * signal[i] +
                                   guideWeight * polarity * (formGain * form[i] + detailGain * detail[i]);
                    const double mixedRms = rmsSlope(mixed, width, height, tiled);
                    const double wanted = (1.0 - guideWeight) * target + guideWeight * fusedSlope;
                    const float normalize = mixedRms > 1e-9 ? static_cast<float>(wanted / mixedRms) : 0.0f;
                    for (size_t i = 0; i < count; ++i) geometry[i] = mixed[i] * normalize;
                    info.learned_form_share = fusedSlope > 1e-12 ? static_cast<float>(formSlope * formSlope / (fusedSlope * fusedSlope)) * guideWeight : 0.0f;
                    info.learned_detail_correlation = static_cast<float>(correlation);
                    info.detail_polarity = static_cast<int32_t>(guideWeight >= .5f ? detailSign * polarity : polarity);
                    }
                } else {
                    // No albedo relief (flat preset): the learned band alone, in the estimator's own units.
                    // Measured form is real geometry: the recipe's polarity describes the photo, not the surface.
                    const float sign = measured ? 1.0f : polarity;
                    for (size_t i = 0; i < count; ++i) geometry[i] = guideWeight * sign * band[i];
                    info.learned_form_share = guideWeight;
                    if (measured) info.measured_form_rms_slope = static_cast<float>(rmsSlope(band, width, height, tiled));
                }
            } else if (hasSignal) {
                const float gain = static_cast<float>(polarity * target / signalRms);
                for (size_t i = 0; i < count; ++i) geometry[i] = gain * signal[i];
            }
            // Mid-scale relief (1.5.0). The 4-30 mm band (seams, fasteners, chips, dents) is what remains of a surface a
            // few metres away; a photograph's relief cue is dominated by grain, which averages flat there. Where that band
            // carries less than mid_relief_share of the rms slope, the photo's own band (oriented as the albedo detail)
            // is added until it does; the surface then returns to its previous rms slope, so the preset prior still
            // sets the relief amplitude and only its distribution over scales changes.
            if (recipe->mid_relief_share > 0 && (hasSignal || useGuide) && recipe->preset != PBRLabPresetFlat) {
                const float mmPerReference = (recipe->tile_metres > 0 ? recipe->tile_metres : 1.0f) * 1000.0f / kReferenceSize;
                const float lowSigma = .5f * kMidReliefLowMM / mmPerReference;
                const float highSigma = std::min(.5f * kMidReliefHighMM / mmPerReference, kReferenceSize / 8.0f);
                if (highSigma > lowSigma * 1.5f) {
                    auto bandOf = [&](const std::vector<float> &f) {
                        auto fineBlur = smoothBlur(f, width, height, radius(lowSigma * std::numbers::sqrt3_v<float>), tiled);
                        auto coarseBlur = smoothBlur(f, width, height, radius(highSigma * std::numbers::sqrt3_v<float>), tiled);
                        for (size_t i = 0; i < count; ++i) fineBlur[i] -= coarseBlur[i];
                        return fineBlur;
                    };
                    const double total = rmsSlope(geometry, width, height, tiled);
                    const double mid = rmsSlope(bandOf(geometry), width, height, tiled);
                    const double before = total > 1e-12 ? mid / total : 0.0;
                    info.mid_relief_share_before = info.mid_relief_share_after = static_cast<float>(before);
                    const double wanted = recipe->mid_relief_share;
                    if (total > 1e-12 && before < wanted) {
                        auto cue = bandOf(logLum);
                        const double cueRms = rmsSlope(cue, width, height, tiled);
                        if (cueRms > 1e-12) {
                            const float orient = static_cast<float>(info.detail_polarity / cueRms);
                            for (auto &c : cue) c *= orient; // Unit rms slope, oriented as the albedo detail.
                            std::vector<float> trial(count);
                            auto shareAt = [&](double amount) {
                                for (size_t i = 0; i < count; ++i) trial[i] = geometry[i] + static_cast<float>(amount) * cue[i];
                                const double t = rmsSlope(trial, width, height, tiled);
                                return t > 1e-12 ? rmsSlope(bandOf(trial), width, height, tiled) / t : 0.0;
                            };
                            // Independent slopes add roughly in quadrature; the added band also raises the total, so a
                            // few secant steps on its amplitude reach the share.
                            double a0 = 0, s0 = before;
                            double a1 = std::sqrt(std::max(wanted * wanted * total * total - mid * mid, 0.0));
                            double s1 = shareAt(a1);
                            for (int k = 0; k < kMidReliefIterations && std::abs(s1 - wanted) > .01 && std::abs(s1 - s0) > 1e-9; ++k) {
                                const double a2 = std::max(a1 + (wanted - s1) * (a1 - a0) / (s1 - s0), 0.0);
                                a0 = a1; s0 = s1; a1 = a2; s1 = shareAt(a1);
                            }
                            for (size_t i = 0; i < count; ++i) geometry[i] += static_cast<float>(a1) * cue[i];
                            const double mixed = rmsSlope(geometry, width, height, tiled);
                            const float restore = mixed > 1e-12 ? static_cast<float>(total / mixed) : 0.0f;
                            for (auto &g : geometry) g *= restore;
                            info.mid_relief_share_after = static_cast<float>(s1);
                        }
                    }
                }
            }
            // Substrate relief (1.5.0, flat preset). Printed film, paint and cover glass are not perfectly flat, but the
            // artwork must never be read as relief: deterministic periodic noise seeded by the image, at a fine and a
            // broad scale, scaled to a small rms slope. AO and the diagnostics follow from it as for any relief.
            if (recipe->preset == PBRLabPresetFlat && recipe->substrate_relief > 0 && !useGuide) {
                uint64_t seed = 1469598103934665603ull;
                for (size_t i = 0; i < count * 4; i += 97) seed = (seed ^ albedo[i]) * 1099511628211ull;
                std::vector<float> noise(count);
                for (size_t i = 0; i < count; ++i) {
                    uint64_t z = seed + i * 0x9e3779b97f4a7c15ull;
                    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ull; z = (z ^ (z >> 27)) * 0x94d049bb133111ebull; z ^= z >> 31;
                    noise[i] = static_cast<float>(static_cast<double>(z >> 11) * (1.0 / 9007199254740992.0)) - .5f;
                }
                auto fine = smoothBlur(noise, width, height, radius(1.0f), tiled);
                auto broad = smoothBlur(noise, width, height, radius(7.0f), tiled);
                const double fineRms = rmsSlope(fine, width, height, tiled), broadRms = rmsSlope(broad, width, height, tiled);
                if (fineRms > 1e-12 && broadRms > 1e-12) {
                    for (size_t i = 0; i < count; ++i)
                        geometry[i] = static_cast<float>(.6 * fine[i] / fineRms + .8 * broad[i] / broadRms);
                    const double substrateRms = rmsSlope(geometry, width, height, tiled);
                    const float gain = substrateRms > 1e-12 ? static_cast<float>(kSubstrateSlope * recipe->substrate_relief / substrateRms) : 0.0f;
                    for (auto &g : geometry) g *= gain;
                }
            }
            if (input->relief_mask_r8)
                for (int y = 0; y < height; ++y) {
                    const uint8_t *mask = input->relief_mask_r8 + static_cast<size_t>(y) * input->relief_mask_row_bytes;
                    for (int x = 0; x < width; ++x) geometry[at(x, y, width)] *= static_cast<float>(mask[x]) / 255.0f;
                }
        }
        for (auto &g : geometry) g *= recipe->normal_strength;
        // Baked lighting (1.6.0): the relief above was read from the shaded image, so the painted light still shapes it;
        // the exported albedo (and the roughness cues below) are de-lit. Hue is kept and the gain is clamped to 1/4..4.
        if (!bakedLight.empty()) {
            for (size_t i = 0; i < count; ++i) {
                const float gain = std::clamp(std::exp(-bakedLight[i]), .25f, 4.0f);
                for (int c = 0; c < 3; ++c) albedo[i * 4 + c] = srgbByte(lut[albedo[i * 4 + c]] * gain);
                luminance[i] = kLinearLuminance[0] * lut[albedo[i * 4]] + kLinearLuminance[1] * lut[albedo[i * 4 + 1]] +
                               kLinearLuminance[2] * lut[albedo[i * 4 + 2]];
                logLum[i] = std::log(luminance[i] + kLogLuminanceFloor);
            }
        }
        checkpoint(progress, context, .28f);

        // Export: authored height keeps its bytes. Estimated geometry uses the full 16-bit range (lowest point 0,
        // highest 1); the manifest records the depth that range spans, in tile widths.
        auto &heightMap = result->maps[PBRLabMapHeight];
        heightMap.format = PBRLabPixelFormatR16UNormLE;
        heightMap.rowBytes = static_cast<size_t>(width) * 2;
        heightMap.data.resize(count * 2);
        result->present[PBRLabMapHeight] = true;
        float lowest = std::numeric_limits<float>::max(), highest = std::numeric_limits<float>::lowest();
        for (float g : geometry) { lowest = std::min(lowest, g); highest = std::max(highest, g); }
        // The exported height of pixel i before quantisation (the seam metrics below read it); set per branch.
        float low = lowest, high = highest, tail = 0, span = 0;
        bool relief = false;
        auto heightAt = [&](size_t i) -> float {
            if (input->height_override_r16) {
                const int x = static_cast<int>(i % static_cast<size_t>(width)), y = static_cast<int>(i / static_cast<size_t>(width));
                const uint8_t *row = input->height_override_r16 + static_cast<size_t>(y) * input->height_override_row_bytes;
                return static_cast<float>(static_cast<uint16_t>(row[x * 2] | (row[x * 2 + 1] << 8))) / 65535.0f;
            }
            const float g = geometry[i];
            if (!relief) return .5f;
            if (g < low) return tail * (g - lowest) / (low - lowest);
            if (g > high) return 1 - tail + tail * (g - high) / (highest - high);
            return tail + (1 - 2 * tail) * (g - low) / span;
        };
        if (input->height_override_r16) {
            for (int y = 0; y < height; ++y) {
                const uint8_t *row = input->height_override_r16 + static_cast<size_t>(y) * input->height_override_row_bytes;
                for (int x = 0; x < width; ++x) {
                    size_t i = at(x, y, width);
                    heightMap.data[i * 2] = row[x * 2];
                    heightMap.data[i * 2 + 1] = row[x * 2 + 1];
                }
            }
            info.height_span_tile_widths = kNormalDepthPixels * scale * recipe->normal_strength / static_cast<float>(width);
        } else {
            // Robust range (1.5.0): a few deep pits or spikes no longer own the 16-bit range, and so the relief depth.
            // The 0.5..99.5 % geometry range maps linearly onto all but kRobustHeightTail of each end; the outliers are
            // compressed (still monotonic, never clamped into plateaus) into those ends. The recorded span is the
            // linear bulk's depth per unit height.
            if (count >= 4096 && highest - lowest > 1e-6f) {
                std::vector<float> sorted(geometry);
                const size_t k0 = static_cast<size_t>(kRobustHeightQuantile * static_cast<float>(count - 1));
                const size_t k1 = count - 1 - k0;
                std::nth_element(sorted.begin(), sorted.begin() + static_cast<std::ptrdiff_t>(k0), sorted.end());
                const float q0 = sorted[k0];
                std::nth_element(sorted.begin(), sorted.begin() + static_cast<std::ptrdiff_t>(k1), sorted.end());
                const float q1 = sorted[k1];
                if (q1 - q0 > 1e-6f && (q1 - q0) / (1 - 2 * kRobustHeightTail) < highest - lowest) {
                    low = q0; high = q1; tail = kRobustHeightTail;
                }
            }
            span = high - low;
            relief = span > 1e-6f;
            for (size_t i = 0; i < count; ++i) {
                uint16_t q = static_cast<uint16_t>(std::lround(clamp01(heightAt(i)) * 65535.0f));
                heightMap.data[i * 2] = static_cast<uint8_t>(q & 255);
                heightMap.data[i * 2 + 1] = static_cast<uint8_t>(q >> 8);
            }
            info.height_span_tile_widths = relief ? span / (1 - 2 * tail) / static_cast<float>(width) : 0.0f;
        }
        info.rms_slope = static_cast<float>(rmsSlope(geometry, width, height, tiled));

        // Curvature at two scales (fine grain and the size of a small pit), in reference pixels of depth.
        std::vector<float> curvature;
        {
            const auto fineAverage = smoothBlur(geometry, width, height, radius(2), tiled);
            curvature = smoothBlur(geometry, width, height, radius(8), tiled); // The mid average, replaced in place.
            for (size_t i = 0; i < count; ++i)
                curvature[i] = (.5f * (geometry[i] - fineAverage[i]) + .5f * (geometry[i] - curvature[i])) / scale;
        }

        // Roughness: a varied map around the artist's prior within the preset's physical range. Cues, each
        // standardized over the tile: concavity (crevices hold dust and weather matte; exposed convex faces are
        // abraded smoother), luminance micro-contrast (granular, broken surfaces scatter more) and local
        // brightness relative to the surroundings (bright mineral facets and cleavage planes are glossier).
        std::vector<float> roughnessValue(count, recipe->roughness_base);
        const auto range = roughnessRange(recipe->preset);
        const float roughLo = std::min(range[0], recipe->roughness_base), roughHi = std::max(range[1], recipe->roughness_base);
        if (recipe->roughness_variation > 0) {
            // 1.7.0 native detail: micro-contrast at the map's own resolution (1 px), which the reference-scaled cues
            // below cannot carry above 1024 px. Computed only when it can add something, so 1.6.0 output is unchanged.
            std::vector<float> nativeContrast;
            if (recipe->native_detail > 0 && radius(2) > 2) {
                const auto nativeFine = smoothBlur(logLum, width, height, 1, tiled);
                nativeContrast.resize(count);
                for (size_t i = 0; i < count; ++i) { float d = logLum[i] - nativeFine[i]; nativeContrast[i] = d * d; }
                nativeContrast = smoothBlur(std::move(nativeContrast), width, height, 1, tiled);
                for (auto &c : nativeContrast) c = std::sqrt(std::max(c, 0.0f));
            }
            auto fine = smoothBlur(logLum, width, height, radius(2), tiled);
            std::vector<float> contrast(count);
            for (size_t i = 0; i < count; ++i) { float d = logLum[i] - fine[i]; contrast[i] = d * d; }
            contrast = smoothBlur(std::move(contrast), width, height, radius(4), tiled);
            for (auto &c : contrast) c = std::sqrt(std::max(c, 0.0f));
            auto facet = std::move(fine); // fine - surround, in place.
            {
                const auto surround = smoothBlur(std::move(logLum), width, height, radius(8), tiled);
                for (size_t i = 0; i < count; ++i) facet[i] = facet[i] - surround[i];
            }
            auto smoothCurvature = smoothBlur(curvature, width, height, radius(2), tiled);
            auto standardize = [&](std::vector<float> &v) {
                double sum = 0, squares = 0;
                for (float x : v) { sum += x; squares += static_cast<double>(x) * x; }
                const double mean = sum / static_cast<double>(count);
                const double deviation = std::sqrt(std::max(squares / static_cast<double>(count) - mean * mean, 0.0));
                const float inverse = deviation > 1e-9 ? static_cast<float>(1.0 / deviation) : 0.0f;
                for (auto &x : v) x = std::clamp((x - static_cast<float>(mean)) * inverse, -2.5f, 2.5f);
            };
            standardize(contrast); standardize(facet); standardize(smoothCurvature);
            auto cue = std::move(contrast); // Formed in place.
            for (size_t i = 0; i < count; ++i)
                cue[i] = -kRoughnessCavityWeight * smoothCurvature[i] + kRoughnessContrastWeight * cue[i] -
                         kRoughnessFacetWeight * facet[i];
            release(facet); release(smoothCurvature);
            if (!nativeContrast.empty()) {
                standardize(nativeContrast);
                for (size_t i = 0; i < count; ++i) cue[i] += kNativeDetailWeight * recipe->native_detail * nativeContrast[i];
                release(nativeContrast);
            }
            standardize(cue);
            const float amplitude = recipe->roughness_variation * kRoughnessSpread;
            for (size_t i = 0; i < count; ++i)
                roughnessValue[i] = std::clamp(recipe->roughness_base + amplitude * cue[i], roughLo, roughHi);
            release(cue);
            // Albedo independence (1.5.0). Relief and micro-contrast cues are read from the photograph, so dark paint
            // would otherwise always be rough. The luminance-explained part is scaled down until the correlation with
            // blurred luminance is at most roughness_albedo_limit; mean and spread are kept.
            const auto lum = smoothBlur(std::move(luminance), width, height, radius(2), tiled);
            auto moments = [&](const std::vector<float> &v) {
                double sum = 0, squares = 0;
                for (float x : v) { sum += x; squares += static_cast<double>(x) * x; }
                const double mean = sum / static_cast<double>(count);
                return std::array<double, 2>{mean, std::sqrt(std::max(squares / static_cast<double>(count) - mean * mean, 0.0))};
            };
            auto correlationWith = [&](const std::vector<float> &v, const std::array<double, 2> &mv, const std::array<double, 2> &ml) {
                double sum = 0;
                for (size_t i = 0; i < count; ++i) sum += (v[i] - mv[0]) * (lum[i] - ml[0]);
                return mv[1] > 1e-12 && ml[1] > 1e-12 ? sum / static_cast<double>(count) / (mv[1] * ml[1]) : 0.0;
            };
            const auto ml = moments(lum), mr = moments(roughnessValue);
            const double correlation = correlationWith(roughnessValue, mr, ml);
            info.roughness_albedo_correlation_before = info.roughness_albedo_correlation_after = static_cast<float>(correlation);
            const double limit = recipe->roughness_albedo_limit;
            if (limit < 1 && std::abs(correlation) > limit && mr[1] > 1e-9 && ml[1] > 1e-12) {
                std::vector<float> residual(count);
                for (size_t i = 0; i < count; ++i)
                    residual[i] = static_cast<float>((roughnessValue[i] - mr[0]) / mr[1] - correlation * (lum[i] - ml[0]) / ml[1]);
                auto mres = moments(residual);
                if (mres[1] > 1e-6) {
                    const double target = (correlation < 0 ? -1.0 : 1.0) * limit, rest = std::sqrt(1 - target * target);
                    for (size_t i = 0; i < count; ++i) {
                        const double z = target * (lum[i] - ml[0]) / ml[1] + rest * (residual[i] - mres[0]) / mres[1];
                        roughnessValue[i] = std::clamp(static_cast<float>(mr[0] + mr[1] * z), roughLo, roughHi);
                    }
                    info.roughness_albedo_correlation_after = static_cast<float>(correlationWith(roughnessValue, moments(roughnessValue), ml));
                }
            }
        }
        release(logLum);
        release(luminance);
        checkpoint(progress, context, .32f);

        // The maps that depend only on curvature and roughness are written first, so those buffers are released before
        // the AO pass (values are identical to writing them inside it).
        auto &roughness = addRGBA(PBRLabMapRoughness, PBRLabPixelFormatRGBA8Linear);
        auto &cavity = addRGBA(PBRLabMapCavity, PBRLabPixelFormatRGBA8Linear);
        auto &convexity = addRGBA(PBRLabMapConvexity, PBRLabPixelFormatRGBA8Linear);
        auto &edge = addRGBA(PBRLabMapEdge, PBRLabPixelFormatRGBA8Linear);
        parallelRows(height, [&](int y0, int y1) {
            for (size_t i = at(0, y0, width), end = at(0, y1, width); i < end; ++i) {
                const float localCurvature = curvature[i];
                putGray(cavity, i, clamp01(-localCurvature * kCavityGain));
                putGray(convexity, i, clamp01(localCurvature * kCavityGain));
                putGray(edge, i, clamp01(std::abs(localCurvature) * kCavityGain * 1.5f));
                putGray(roughness, i, clamp01(roughnessValue[i]));
            }
        }, nullptr, nullptr, 0, 0);
        release(curvature);
        release(roughnessValue);
        auto &normal = addRGBA(PBRLabMapNormal, PBRLabPixelFormatRGBA8Linear);
        auto &ao = addRGBA(PBRLabMapAO, PBRLabPixelFormatRGBA8Linear);
        auto &slope = addRGBA(PBRLabMapSlope, PBRLabPixelFormatRGBA8Linear);
        std::vector<uint8_t> *bent = recipe->bent_normal_enabled
            ? &addRGBA(PBRLabMapBentNormal, PBRLabPixelFormatRGBA8Linear) : nullptr;
        std::vector<uint8_t> *orm = recipe->assigned_metalness_enabled
            ? &addRGBA(PBRLabMapORM, PBRLabPixelFormatRGBA8Linear) : nullptr;

        const float aoRadius = recipe->ao_radius_pixels * scale;
        const auto slices = makeSlices(aoRadius);
        const int reach = static_cast<int>(std::ceil(aoRadius)) + 2;
        // GTAO sees the same surface as the normals, deepened by ao_strength x kAOExaggeration: a heightfield
        // misses sub-texel occlusion and undercuts, so it underestimates occlusion at equal depth.
        const float aoDepth = kAOExaggeration * recipe->ao_strength;
        const bool aoEnabled = aoDepth > 0 && aoRadius >= .5f;
        // Image rows grow downward. +Y / green-up tangent space points to decreasing V, so the tangent
        // Y component is the negated image-space Y component; DirectX-style export keeps image Y.
        const float tangentYSign = recipe->normal_y_down ? 1.0f : -1.0f;
        const uint8_t metalByte = byte(recipe->assigned_metalness);
        constexpr float kHalfPi = std::numbers::pi_v<float> * .5f;

        parallelRows(height, [&](int y0, int y1) {
            for (int y = y0; y < y1; ++y) {
                const bool interiorRow = y >= reach && y < height - reach;
                for (int x = 0; x < width; ++x) {
                    const size_t i = at(x, y, width);
                    auto H = [&](int xx, int yy) { return geometry[at(border(xx, width, tiled), border(yy, height, tiled), width)]; };
                    // Scharr derivative (per pixel): better rotational symmetry than central differences.
                    float a = H(x - 1, y - 1), b = H(x, y - 1), c = H(x + 1, y - 1);
                    float d = H(x - 1, y),                      f = H(x + 1, y);
                    float g = H(x - 1, y + 1), hh = H(x, y + 1), k = H(x + 1, y + 1);
                    float hx = (3.0f * (c + k) + 10.0f * f - 3.0f * (a + g) - 10.0f * d) / 32.0f;
                    float hy = (3.0f * (g + k) + 10.0f * hh - 3.0f * (a + c) - 10.0f * b) / 32.0f;
                    // Image-space surface normal of z = height * depth (x right, y down, z toward viewer).
                    float nxImage = -hx, nyImage = -hy;
                    putNormal(normal, i, nxImage, tangentYSign * nyImage, 1.0f);

                    const float gradient = std::sqrt(hx * hx + hy * hy);
                    putGray(slope, i, clamp01(gradient * 2.0f));

                    // GTAO (Jimenez et al. 2016) cosine-weighted slice integral on the heightfield, viewed
                    // from +Z. The AO geometry uses its own depth scale so AO and normal response are
                    // independently art-directable.
                    float visibility = 1.0f, bentX = 0, bentY = 0, bentZ = 1;
                    if (aoEnabled) {
                        const bool interior = interiorRow && x >= reach && x < width - reach;
                        const float center = geometry[i] * aoDepth;
                        float aoHx = -hx * aoDepth, aoHy = -hy * aoDepth;
                        float nInv = 1.0f / std::sqrt(aoHx * aoHx + aoHy * aoHy + 1.0f);
                        const float Nx = aoHx * nInv, Ny = aoHy * nInv, Nz = nInv;
                        float sum = 0, open = 0; bentX = bentY = bentZ = 0;
                        for (const auto &slice : slices) {
                            auto horizonCos = [&](const std::array<AOSample, kAOStepsPerSide> &taps) {
                                float best = -1.0f;
                                for (int s = 0; s < slice.count; ++s) {
                                    const auto &t = taps[s];
                                    float h00, h10, h01, h11;
                                    if (interior) {
                                        const float *row = &geometry[i + static_cast<ptrdiff_t>(t.y0) * width + t.x0];
                                        h00 = row[0]; h10 = row[1]; h01 = row[width]; h11 = row[width + 1];
                                    } else {
                                        h00 = H(x + t.x0, y + t.y0); h10 = H(x + t.x0 + 1, y + t.y0);
                                        h01 = H(x + t.x0, y + t.y0 + 1); h11 = H(x + t.x0 + 1, y + t.y0 + 1);
                                    }
                                    float top = h00 + (h10 - h00) * t.fx, bottom = h01 + (h11 - h01) * t.fx;
                                    float rise = (top + (bottom - top) * t.fy) * aoDepth - center;
                                    // cos(angle from +Z) of the vector to the sample.
                                    float cosH = rise / std::sqrt(rise * rise + t.distanceSquared);
                                    best = std::max(best, -1.0f + (cosH + 1.0f) * t.weight);
                                }
                                return best;
                            };
                            // Project the normal into the slice plane spanned by the direction and +Z.
                            float axisX = slice.dirY, axisY = -slice.dirX; // Slice plane normal.
                            float along = Nx * axisX + Ny * axisY;
                            float px = Nx - along * axisX, py = Ny - along * axisY, pz = Nz;
                            float projLength = std::sqrt(px * px + py * py + pz * pz);
                            const float cosN = std::clamp(pz / std::max(projLength, 1e-6f), 0.0f, 1.0f);
                            const float signN = (px * slice.dirX + py * slice.dirY) < 0 ? -1.0f : 1.0f;
                            const float sinN = signN * std::sqrt(std::max(0.0f, 1.0f - cosN * cosN));
                            const float n = signN * fastAcos(cosN);
                            // Horizons as (angle, cos, sin), clamped to the normal hemisphere [n-pi/2, n+pi/2].
                            const float c1 = std::clamp(horizonCos(slice.positive), -1.0f, 1.0f);
                            const float c0 = std::clamp(horizonCos(slice.negative), -1.0f, 1.0f);
                            float h1 = fastAcos(c1), ch1 = c1, sh1 = std::sqrt(std::max(0.0f, 1.0f - c1 * c1));
                            float h0 = -fastAcos(c0), ch0 = c0, sh0 = -std::sqrt(std::max(0.0f, 1.0f - c0 * c0));
                            if (h1 > n + kHalfPi) { h1 = n + kHalfPi; ch1 = -sinN; sh1 = cosN; }
                            if (h0 < n - kHalfPi) { h0 = n - kHalfPi; ch0 = sinN; sh0 = -cosN; }
                            // cos(2h - n) = cos2h cos n + sin2h sin n.
                            auto cos2hMinusN = [&](float c, float sv) { return (c * c - sv * sv) * cosN + 2.0f * sv * c * sinN; };
                            float arc0 = (cosN + 2.0f * h0 * sinN - cos2hMinusN(ch0, sh0)) * .25f;
                            float arc1 = (cosN + 2.0f * h1 * sinN - cos2hMinusN(ch1, sh1)) * .25f;
                            sum += projLength * (arc0 + arc1);
                            // Same slice fully unoccluded (h = n -/+ pi/2). Normalizing by it makes the
                            // discrete slice set exact for open planes of any slope.
                            open += projLength * (cosN + n * sinN);
                            if (bent) {
                                auto sinMinus = [&](float c, float sv) { return sv * cosN - c * sinN; };   // sin(h - n)
                                auto sinPlus = [&](float c, float sv) { return sv * cosN + c * sinN; };    // sin(h + n)
                                auto cosPlus = [&](float c, float sv) { return c * cosN - sv * sinN; };    // cos(h + n)
                                auto sin3Minus = [&](float c, float sv) {                                   // sin(3h - n)
                                    float c3 = 4.0f * c * c * c - 3.0f * c, s3 = 3.0f * sv - 4.0f * sv * sv * sv;
                                    return s3 * cosN - c3 * sinN;
                                };
                                auto cos3Minus = [&](float c, float sv) {                                   // cos(3h - n)
                                    float c3 = 4.0f * c * c * c - 3.0f * c, s3 = 3.0f * sv - 4.0f * sv * sv * sv;
                                    return c3 * cosN + s3 * sinN;
                                };
                                float t0 = (6.0f * sinMinus(ch0, sh0) - sin3Minus(ch0, sh0) +
                                            6.0f * sinMinus(ch1, sh1) - sin3Minus(ch1, sh1) +
                                            16.0f * sinN - 3.0f * (sinPlus(ch0, sh0) + sinPlus(ch1, sh1))) / 12.0f;
                                float t1 = (-cos3Minus(ch0, sh0) - cos3Minus(ch1, sh1) + 8.0f * cosN -
                                            3.0f * (cosPlus(ch0, sh0) + cosPlus(ch1, sh1))) / 12.0f;
                                bentX += slice.dirX * t0 * projLength;
                                bentY += slice.dirY * t0 * projLength;
                                bentZ += t1 * projLength;
                            }
                        }
                        visibility = clamp01(sum / std::max(open, 1e-6f));
                    }
                    putGray(ao, i, visibility); // AO convention: 1 is unoccluded.
                    if (bent) putNormal(*bent, i, bentX, tangentYSign * bentY, std::max(bentZ, 1e-4f));
                    if (orm) {
                        (*orm)[i * 4] = byte(visibility);
                        (*orm)[i * 4 + 1] = roughness[i * 4];
                        (*orm)[i * 4 + 2] = metalByte;
                        (*orm)[i * 4 + 3] = 255;
                    }
                }
            }
        }, progress, context, .34f, .95f);

        // Authored maps replace the derived ones (the ORM channels follow them).
        for (int y = 0; y < height; ++y) {
            const uint8_t *nRow = input->authored_normal_rgba8 ? input->authored_normal_rgba8 + static_cast<size_t>(y) * input->authored_normal_row_bytes : nullptr;
            const uint8_t *rRow = input->authored_roughness_r8 ? input->authored_roughness_r8 + static_cast<size_t>(y) * input->authored_roughness_row_bytes : nullptr;
            const uint8_t *aRow = input->authored_ao_r8 ? input->authored_ao_r8 + static_cast<size_t>(y) * input->authored_ao_row_bytes : nullptr;
            const uint8_t *mRow = input->authored_metalness_r8 ? input->authored_metalness_r8 + static_cast<size_t>(y) * input->authored_metalness_row_bytes : nullptr;
            for (int x = 0; x < width; ++x) {
                const size_t i = static_cast<size_t>(y) * width + x;
                if (nRow) {
                    normal[i * 4] = nRow[x * 4];
                    normal[i * 4 + 1] = recipe->normal_y_down ? static_cast<uint8_t>(255 - nRow[x * 4 + 1]) : nRow[x * 4 + 1];
                    normal[i * 4 + 2] = nRow[x * 4 + 2];
                    normal[i * 4 + 3] = 255;
                }
                auto gray = [&](std::vector<uint8_t> &map, uint8_t v) { map[i * 4] = map[i * 4 + 1] = map[i * 4 + 2] = v; map[i * 4 + 3] = 255; };
                if (rRow) { gray(roughness, rRow[x]); if (orm) (*orm)[i * 4 + 1] = rRow[x]; }
                if (aRow) { gray(ao, aRow[x]); if (orm) (*orm)[i * 4] = aRow[x]; }
                if (mRow && orm) (*orm)[i * 4 + 2] = mRow[x];
            }
        }
        checkpoint(progress, context, .97f);

        float heightDelta = 0, gradientDelta = 0, albedoSeam = 0;
        for (int i = 0; i < width; ++i) {
            heightDelta += std::abs(heightAt(at(0, i, width)) - heightAt(at(width - 1, i, width)));
            heightDelta += std::abs(heightAt(at(i, 0, width)) - heightAt(at(i, height - 1, width)));
            float dxLeft = heightAt(at(1, i, width)) - heightAt(at(0, i, width));
            float dxRight = heightAt(at(width - 1, i, width)) - heightAt(at(width - 2, i, width));
            float dyTop = heightAt(at(i, 1, width)) - heightAt(at(i, 0, width));
            float dyBottom = heightAt(at(i, height - 1, width)) - heightAt(at(i, height - 2, width));
            gradientDelta += std::abs(dxLeft - dxRight) + std::abs(dyTop - dyBottom);
            auto colorDiff = [&](size_t a, size_t b) {
                float sum = 0;
                for (int c = 0; c < 3; ++c) sum += std::abs(lut[albedo[a * 4 + c]] - lut[albedo[b * 4 + c]]);
                return sum / 3.0f;
            };
            albedoSeam += colorDiff(at(0, i, width), at(width - 1, i, width));
            albedoSeam += colorDiff(at(i, 0, width), at(i, height - 1, width));
        }
        double adjacent = 0;
        for (int y = 0; y < height; ++y) for (int x = 0; x + 1 < width; ++x)
            adjacent += std::abs(heightAt(at(x + 1, y, width)) - heightAt(at(x, y, width))) +
                        std::abs(heightAt(at(y, x + 1, width)) - heightAt(at(y, x, width)));
        adjacent /= 2.0 * width * (width - 1);
        info.height_wrap_seam_ratio = adjacent > 1e-12 ? static_cast<float>(heightDelta / (2.0 * width) / adjacent) : 0.0f;
        result->info = info;
        result->repair = repairInfo;
        result->seam = {heightDelta / (2.0f * width), gradientDelta / (2.0f * width),
                        albedoSeam / (2.0f * width)};
        checkpoint(progress, context, 1.0f);
        return result.release();
    } catch (const std::exception &e) {
        setError(error, error_capacity, e.what());
        return nullptr;
    } catch (...) {
        setError(error, error_capacity, "unknown derivation error");
        return nullptr;
    }
}

extern "C" int PBRLabGetMap(const PBRLabResult *result, PBRLabMapKind kind, PBRLabMap *out_map) {
    if (!result || !out_map || kind < PBRLabMapAlbedo || kind > PBRLabMapORM || !result->present[kind]) return 0;
    const auto &m = result->maps[kind];
    *out_map = {m.data.data(), result->width, result->width, m.rowBytes, m.data.size(), m.format};
    return 1;
}
extern "C" PBRLabSeamMetrics PBRLabGetSeamMetrics(const PBRLabResult *result) {
    return result ? result->seam : PBRLabSeamMetrics{};
}
extern "C" PBRLabDerivationInfo PBRLabGetDerivationInfo(const PBRLabResult *result) {
    return result ? result->info : PBRLabDerivationInfo{};
}
extern "C" PBRLabAlbedoRepairInfo PBRLabGetAlbedoRepairInfo(const PBRLabResult *result) {
    return result ? result->repair : PBRLabAlbedoRepairInfo{};
}
extern "C" int PBRLabConditionAlbedo(const PBRLabInput *input, const PBRLabRecipe *recipe, uint8_t *out_rgba8,
                                     size_t out_row_bytes, PBRLabAlbedoRepairInfo *out_info, char *error, size_t error_capacity) {
    setError(error, error_capacity, "");
    std::string why;
    if (!valid(input, recipe, why)) { setError(error, error_capacity, why.c_str()); return 0; }
    if (!out_rgba8 || out_row_bytes < static_cast<size_t>(input->width) * 4) { setError(error, error_capacity, "output buffer is too small"); return 0; }
    try {
        const int n = static_cast<int>(input->width);
        std::vector<uint8_t> albedo(static_cast<size_t>(n) * n * 4);
        for (int y = 0; y < n; ++y)
            std::memcpy(&albedo[static_cast<size_t>(y) * n * 4], input->rgba8 + y * input->rgba_row_bytes, static_cast<size_t>(n) * 4);
        std::array<float, 256> lut{};
        for (unsigned i = 0; i < 256; ++i) lut[i] = linear(static_cast<uint8_t>(i));
        PBRLabAlbedoRepairInfo info{};
        conditionAlbedo(albedo, n, recipe, recipe->tile_wrap != 0, lut, info);
        for (int y = 0; y < n; ++y)
            std::memcpy(out_rgba8 + y * out_row_bytes, &albedo[static_cast<size_t>(y) * n * 4], static_cast<size_t>(n) * 4);
        if (out_info) *out_info = info;
        return 1;
    } catch (const std::exception &e) {
        setError(error, error_capacity, e.what());
        return 0;
    }
}
extern "C" void PBRLabFreeResult(PBRLabResult *result) { delete result; }

// ---------------------------------------------------------------------------------------------------------------
// Learned-guide tiling contract "wrap_padded_rot180_detilted_v2" (docs/LEARNED_NORMALS.md).
namespace {
constexpr int kGuideTile = PBRLAB_GUIDE_TILE;
constexpr int kGuideStride = kGuideTile / 2;
constexpr int kGuidePad = kGuideTile / 2;     // Wrap padding when tiling: half a tile of real context everywhere.
constexpr int kGuideFold = 64;                // Half-width of the periodic fold cross-fade, working pixels.
constexpr int kGuideMargin = 48;              // Tile margin with (almost) no weight: ViT predictions bend there.
constexpr int kGuideMaxWork = 4 * kGuideTile; // 4K sources are inferred at 2072.

// Separable Lanczos-3 resample of RGBA8 (values as data). The kernel widens by the scale factor when
// downsampling; `wrap` reads across opposite edges, otherwise edges clamp.
std::vector<uint8_t> resampleRGBA(const std::vector<uint8_t> &src, int n, int m, bool wrap) {
    if (n == m) return src;
    const double scale = static_cast<double>(n) / m, support = 3.0 * std::max(1.0, scale);
    auto lanczos = [](double x) {
        x = std::abs(x);
        if (x < 1e-9) return 1.0;
        if (x >= 3.0) return 0.0;
        const double px = std::numbers::pi * x;
        return 3.0 * std::sin(px) * std::sin(px / 3.0) / (px * px);
    };
    struct Taps { int first = 0; std::vector<float> w; };
    std::vector<Taps> taps(m);
    for (int o = 0; o < m; ++o) {
        const double center = (o + .5) * scale - .5;
        const int first = static_cast<int>(std::ceil(center - support)), last = static_cast<int>(std::floor(center + support));
        taps[o].first = first;
        double sum = 0;
        for (int k = first; k <= last; ++k) { double w = lanczos((k - center) / std::max(1.0, scale)); taps[o].w.push_back(static_cast<float>(w)); sum += w; }
        for (auto &w : taps[o].w) w = static_cast<float>(w / sum);
    }
    auto index = [&](int k) { return wrap ? wrap_index(k, n) : std::clamp(k, 0, n - 1); };
    std::vector<float> horizontal(static_cast<size_t>(n) * m * 4);
    for (int y = 0; y < n; ++y) for (int o = 0; o < m; ++o) {
        float acc[4]{};
        for (size_t t = 0; t < taps[o].w.size(); ++t) {
            const uint8_t *p = &src[(static_cast<size_t>(y) * n + index(taps[o].first + static_cast<int>(t))) * 4];
            for (int c = 0; c < 4; ++c) acc[c] += taps[o].w[t] * p[c];
        }
        for (int c = 0; c < 4; ++c) horizontal[(static_cast<size_t>(y) * m + o) * 4 + c] = acc[c];
    }
    std::vector<uint8_t> out(static_cast<size_t>(m) * m * 4);
    for (int o = 0; o < m; ++o) for (int x = 0; x < m; ++x) {
        float acc[4]{};
        for (size_t t = 0; t < taps[o].w.size(); ++t) {
            const float *p = &horizontal[(static_cast<size_t>(index(taps[o].first + static_cast<int>(t))) * m + x) * 4];
            for (int c = 0; c < 4; ++c) acc[c] += taps[o].w[t] * p[c];
        }
        for (int c = 0; c < 4; ++c) out[(static_cast<size_t>(o) * m + x) * 4 + c] = static_cast<uint8_t>(std::lround(std::clamp(acc[c], 0.0f, 255.0f)));
    }
    return out;
}

// Removes luminance variation broader than about a sixteenth of the tile (hue kept, gain 0.5..2). Vignetting and
// uneven lighting are not geometry, but a monocular estimator reads them as bowls and domes.
void flattenLowFrequencyLuminance(std::vector<uint8_t> &rgba, int n, bool wrap) {
    std::array<float, 256> lut{};
    for (int i = 0; i < 256; ++i) lut[i] = linear(static_cast<uint8_t>(i));
    const size_t count = static_cast<size_t>(n) * n;
    std::vector<float> logLum(count);
    double mean = 0;
    for (size_t i = 0; i < count; ++i) {
        float l = kLinearLuminance[0] * lut[rgba[i * 4]] + kLinearLuminance[1] * lut[rgba[i * 4 + 1]] + kLinearLuminance[2] * lut[rgba[i * 4 + 2]];
        logLum[i] = std::log(l + kLogLuminanceFloor);
        mean += logLum[i];
    }
    mean /= static_cast<double>(count);
    const int radius = std::max(2, static_cast<int>(std::lround(n / 16.0))); // Three passes: sigma ~ radius.
    auto index = [&](int k) { return wrap ? wrap_index(k, n) : std::clamp(k, 0, n - 1); };
    std::vector<float> a(logLum), b(count);
    for (int pass = 0; pass < 3; ++pass) {
        for (int y = 0; y < n; ++y) {
            double sum = 0;
            for (int d = -radius; d <= radius; ++d) sum += a[static_cast<size_t>(y) * n + index(d)];
            for (int x = 0; x < n; ++x) {
                b[static_cast<size_t>(y) * n + x] = static_cast<float>(sum / (2 * radius + 1));
                sum += a[static_cast<size_t>(y) * n + index(x + radius + 1)] - a[static_cast<size_t>(y) * n + index(x - radius)];
            }
        }
        for (int x = 0; x < n; ++x) {
            double sum = 0;
            for (int d = -radius; d <= radius; ++d) sum += b[static_cast<size_t>(index(d)) * n + x];
            for (int y = 0; y < n; ++y) {
                a[static_cast<size_t>(y) * n + x] = static_cast<float>(sum / (2 * radius + 1));
                sum += b[static_cast<size_t>(index(y + radius + 1)) * n + x] - b[static_cast<size_t>(index(y - radius)) * n + x];
            }
        }
    }
    for (size_t i = 0; i < count; ++i) {
        const float gain = std::clamp(std::exp(static_cast<float>(mean) - a[i]), 0.5f, 2.0f);
        for (int c = 0; c < 3; ++c) rgba[i * 4 + c] = srgbByte(lut[rgba[i * 4 + c]] * gain);
    }
}
} // namespace

struct PBRLabGuideTiler {
    int size = 0, work = 0, pad = 0, padded = 0;
    bool wrap = false;
    std::vector<uint8_t> image;          // Working-size, flattened sRGB RGBA8.
    std::vector<int> origins;
    std::array<float, kGuideTile> window{};
    std::vector<float> accum, slopes;    // Padded field of weighted unit normals; current tile's averaged slopes.
    std::vector<float> field;            // Folded working-size field, built on the first Finish.
    uint32_t nextPass = 0;
    int source(int u) const { return wrap_index(u - pad, work); }
    uint32_t tiles() const { return static_cast<uint32_t>(origins.size() * origins.size()); }
};

extern "C" PBRLabGuideTiler *PBRLabGuideTilerCreate(const uint8_t *rgba8, size_t row_bytes, uint32_t size, uint32_t tile_wrap) {
    if (!rgba8 || size < 2 || size > 4096 || row_bytes < static_cast<size_t>(size) * 4) return nullptr;
    try {
        auto tiler = std::make_unique<PBRLabGuideTiler>();
        const int n = static_cast<int>(size);
        tiler->size = n;
        tiler->wrap = tile_wrap != 0;
        tiler->work = std::clamp(n, kGuideTile, kGuideMaxWork);
        std::vector<uint8_t> source(static_cast<size_t>(n) * n * 4);
        for (int y = 0; y < n; ++y) std::memcpy(&source[static_cast<size_t>(y) * n * 4], rgba8 + y * row_bytes, static_cast<size_t>(n) * 4);
        tiler->image = resampleRGBA(source, n, tiler->work, tiler->wrap);
        flattenLowFrequencyLuminance(tiler->image, tiler->work, tiler->wrap);
        tiler->pad = tiler->wrap ? kGuidePad : 0;
        tiler->padded = tiler->work + 2 * tiler->pad;
        for (int o = 0; o + kGuideTile <= tiler->padded; o += kGuideStride) tiler->origins.push_back(o);
        if (tiler->origins.back() != tiler->padded - kGuideTile) tiler->origins.push_back(tiler->padded - kGuideTile);
        for (int t = 0; t < kGuideTile; ++t) {
            const double u = std::clamp((t + .5 - kGuideMargin) / (kGuideTile - 2.0 * kGuideMargin), 0.0, 1.0);
            const double s = std::sin(std::numbers::pi * u);
            tiler->window[t] = std::max(static_cast<float>(s * s), 1e-6f);
        }
        tiler->accum.assign(static_cast<size_t>(tiler->padded) * tiler->padded * 3, 0.0f);
        tiler->slopes.assign(static_cast<size_t>(kGuideTile) * kGuideTile * 2, 0.0f);
        return tiler.release();
    } catch (...) { return nullptr; }
}
extern "C" uint32_t PBRLabGuideTilerWorkResolution(const PBRLabGuideTiler *t) { return t ? static_cast<uint32_t>(t->work) : 0; }
extern "C" uint32_t PBRLabGuideTilerTileCount(const PBRLabGuideTiler *t) { return t ? t->tiles() : 0; }
extern "C" uint32_t PBRLabGuideTilerPassCount(const PBRLabGuideTiler *t) { return t ? 2 * t->tiles() : 0; }
extern "C" const char *PBRLabGuideTilerContract(const PBRLabGuideTiler *t) {
    return t && t->wrap ? "wrap_padded_rot180_detilted_v2" : "clamped_rot180_detilted_v2";
}
extern "C" int PBRLabGuideTilerFillInput(const PBRLabGuideTiler *t, uint32_t pass, uint8_t *bgra8, size_t row_bytes) {
    if (!t || !bgra8 || pass >= 2 * t->tiles() || row_bytes < static_cast<size_t>(kGuideTile) * 4) return 0;
    const uint32_t index = pass / 2;
    const bool rotated = pass % 2;
    const int ox = t->origins[index % t->origins.size()], oy = t->origins[index / t->origins.size()];
    for (int y = 0; y < kGuideTile; ++y) {
        const int sy = rotated ? kGuideTile - 1 - y : y;
        const uint8_t *srcRow = &t->image[static_cast<size_t>(t->source(oy + sy)) * t->work * 4];
        uint8_t *dst = bgra8 + y * row_bytes;
        for (int x = 0; x < kGuideTile; ++x) {
            const int sx = rotated ? kGuideTile - 1 - x : x;
            const uint8_t *src = srcRow + static_cast<size_t>(t->source(ox + sx)) * 4;
            dst[x * 4] = src[2]; dst[x * 4 + 1] = src[1]; dst[x * 4 + 2] = src[0]; dst[x * 4 + 3] = 255;
        }
    }
    return 1;
}
extern "C" int PBRLabGuideTilerAddPrediction(PBRLabGuideTiler *t, uint32_t pass, const float *normals,
                                             ptrdiff_t cs, ptrdiff_t ys, ptrdiff_t xs) {
    if (!t || !normals || pass != t->nextPass || pass >= 2 * t->tiles()) return 0;
    const bool rotated = pass % 2;
    if (!rotated) std::fill(t->slopes.begin(), t->slopes.end(), 0.0f);
    // Back to the tile frame (a 180-degree turn negates the in-plane components), as slopes, averaged over both
    // orientations: bias fixed in the estimator's view (e.g. "the top recedes") cancels.
    for (int y = 0; y < kGuideTile; ++y) for (int x = 0; x < kGuideTile; ++x) {
        const int py = rotated ? kGuideTile - 1 - y : y, px = rotated ? kGuideTile - 1 - x : x;
        const float *p = normals + py * ys + px * xs;
        const float sign = rotated ? -1.0f : 1.0f, nz = std::max(p[2 * cs], .15f);
        float *sl = &t->slopes[(static_cast<size_t>(y) * kGuideTile + x) * 2];
        sl[0] += .5f * std::clamp(sign * p[0] / nz, -4.0f, 4.0f);
        sl[1] += .5f * std::clamp(sign * p[cs] / nz, -4.0f, 4.0f);
    }
    ++t->nextPass;
    if (!rotated) return 1;
    // Remove the tile's window-weighted affine slope trend (mean tilt plus a uniform bowl, dome or saddle): a
    // stationary texture has neither across one tile, while the estimator adds a per-view camera tilt and
    // curvature that would otherwise stamp the tile grid into the integrated height.
    double m[3][3]{}, rx[3]{}, ry[3]{};
    for (int y = 0; y < kGuideTile; ++y) for (int x = 0; x < kGuideTile; ++x) {
        const double w = static_cast<double>(t->window[x]) * t->window[y];
        const double basis[3] = {1.0, (x + .5) / kGuideTile - .5, (y + .5) / kGuideTile - .5};
        const float *sl = &t->slopes[(static_cast<size_t>(y) * kGuideTile + x) * 2];
        for (int r = 0; r < 3; ++r) {
            for (int c = 0; c < 3; ++c) m[r][c] += w * basis[r] * basis[c];
            rx[r] += w * basis[r] * sl[0]; ry[r] += w * basis[r] * sl[1];
        }
    }
    auto det = [](const double a[3][3]) {
        return a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0]) +
               a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0]);
    };
    auto solve = [&](const double rhs[3], double out[3]) { // Cramer's rule; m is symmetric positive definite.
        const double d = det(m);
        for (int k = 0; k < 3; ++k) {
            double a[3][3];
            for (int r = 0; r < 3; ++r) for (int c = 0; c < 3; ++c) a[r][c] = c == k ? rhs[r] : m[r][c];
            out[k] = det(a) / d;
        }
    };
    double cx[3], cy[3];
    solve(rx, cx); solve(ry, cy);
    const uint32_t index = pass / 2;
    const int ox = t->origins[index % t->origins.size()], oy = t->origins[index / t->origins.size()];
    for (int y = 0; y < kGuideTile; ++y) for (int x = 0; x < kGuideTile; ++x) {
        const double u = (x + .5) / kGuideTile - .5, v = (y + .5) / kGuideTile - .5;
        const float *sl = &t->slopes[(static_cast<size_t>(y) * kGuideTile + x) * 2];
        const float gx = sl[0] - static_cast<float>(cx[0] + cx[1] * u + cx[2] * v);
        const float gy = sl[1] - static_cast<float>(cy[0] + cy[1] * u + cy[2] * v);
        const float w = t->window[x] * t->window[y], inv = 1.0f / std::sqrt(gx * gx + gy * gy + 1.0f);
        float *a = &t->accum[(static_cast<size_t>(oy + y) * t->padded + ox + x) * 3];
        a[0] += w * gx * inv; a[1] += w * gy * inv; a[2] += w * inv;
    }
    return 1;
}
extern "C" int PBRLabGuideTilerFinish(PBRLabGuideTiler *t, uint32_t out_size, uint8_t *rgba8, size_t row_bytes) {
    if (!t || !rgba8 || t->nextPass != 2 * t->tiles() || out_size < 2 || out_size > 8192 ||
        row_bytes < static_cast<size_t>(out_size) * 4) return 0;
    try {
        const int work = t->work, pad = t->pad, padded = t->padded, n = static_cast<int>(out_size);
        // Fold the padded field onto the working tile. fold(u) rises across u = pad and falls across u = pad + work,
        // so fold(u) + fold(u +/- work) = 1 inside both cross-fades (a partition of unity): the field is periodic.
        auto fold = [&](int u) {
            if (!t->wrap) return 1.0f;
            const float c = static_cast<float>(u) + .5f;
            return smoothstep01((c - (pad - kGuideFold)) / (2.0f * kGuideFold)) *
                   (1.0f - smoothstep01((c - (pad + work - kGuideFold)) / (2.0f * kGuideFold)));
        };
        if (t->field.empty()) {
        std::vector<float> &field = t->field;
        field.assign(static_cast<size_t>(work) * work * 3, 0.0f);
        for (int y = 0; y < work; ++y) for (int x = 0; x < work; ++x) {
            float v[3]{};
            for (int ky = -1; ky <= 1; ++ky) {
                const int uy = pad + y + ky * work;
                if (uy < 0 || uy >= padded) continue;
                const float wy = fold(uy);
                if (wy <= 0) continue;
                for (int kx = -1; kx <= 1; ++kx) {
                    const int ux = pad + x + kx * work;
                    if (ux < 0 || ux >= padded) continue;
                    const float w = wy * fold(ux);
                    if (w <= 0) continue;
                    const float *a = &t->accum[(static_cast<size_t>(uy) * padded + ux) * 3];
                    const float length = std::sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]);
                    if (length < 1e-12f) continue;
                    for (int c = 0; c < 3; ++c) v[c] += w * a[c] / length;
                }
            }
            for (int c = 0; c < 3; ++c) field[(static_cast<size_t>(y) * work + x) * 3 + c] = v[c];
        }
        }
        const std::vector<float> &field = t->field;
        auto sampleAt = [&](int x, int y, float out[3]) {
            x = t->wrap ? wrap_index(x, work) : std::clamp(x, 0, work - 1);
            y = t->wrap ? wrap_index(y, work) : std::clamp(y, 0, work - 1);
            const size_t i = static_cast<size_t>(y) * work + x;
            for (int c = 0; c < 3; ++c) out[c] = field[i * 3 + c];
        };
        const float scale = static_cast<float>(work) / static_cast<float>(n);
        for (int y = 0; y < n; ++y) for (int x = 0; x < n; ++x) {
            float fx = (x + .5f) * scale - .5f, fy = (y + .5f) * scale - .5f;
            int x0 = static_cast<int>(std::floor(fx)), y0 = static_cast<int>(std::floor(fy));
            float tx = fx - x0, ty = fy - y0, a[3], b[3], c[3], d[3], v[3];
            sampleAt(x0, y0, a); sampleAt(x0 + 1, y0, b); sampleAt(x0, y0 + 1, c); sampleAt(x0 + 1, y0 + 1, d);
            for (int k = 0; k < 3; ++k) v[k] = (a[k] + (b[k] - a[k]) * tx) * (1 - ty) + (c[k] + (d[k] - c[k]) * tx) * ty;
            float length = std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
            if (length < 1e-6f) { v[0] = v[1] = 0; v[2] = length = 1; }
            uint8_t *out = rgba8 + y * row_bytes + static_cast<size_t>(x) * 4;
            for (int k = 0; k < 3; ++k) out[k] = static_cast<uint8_t>(std::lround(std::clamp(v[k] / length * .5f + .5f, 0.0f, 1.0f) * 255));
            out[3] = 255;
        }
        return 1;
    } catch (...) { return 0; }
}
extern "C" void PBRLabGuideTilerFree(PBRLabGuideTiler *t) { delete t; }
