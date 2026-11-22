#!/usr/bin/env python3
"""Measure how much detail each map of a .pbrmaterial bundle carries.

Usage: measure_bundle.py BUNDLE [BUNDLE ...] [--texels-per-metre N] [--json]

Every number is computed from the PNGs and the manifest, so two derivations of the same source can be compared
without looking at images. Spatial bands are given in millimetres at --texels-per-metre (default: the size of the
map over the manifest's recipe.tile_metres, or 1 m when that is unknown).

Height bands are a Laplacian stack (differences of periodic Gaussians at sigma 2^k px) of the height in millimetres
of depth: fine is 1-4 mm, mid 4-31 mm, coarse above 31 mm. Their rms is the relief amplitude carried at that scale.

Needs numpy and Pillow.
"""
import json
import math
import sys
from pathlib import Path

import numpy as np
from PIL import Image


def load(path, channel=0):
    image = Image.open(path)
    if image.mode in ("I;16", "I;16B", "I;16L", "I"):
        return np.asarray(image, dtype=np.float64) / 65535.0
    array = np.asarray(image.convert("RGBA"), dtype=np.float64) / 255.0
    return array[..., :3] if channel is None else array[..., channel]


def blur(field, sigma):
    """Periodic Gaussian blur through the FFT (the maps tile)."""
    if sigma <= 0:
        return field
    n, m = field.shape
    fy = np.fft.fftfreq(n)[:, None]
    fx = np.fft.rfftfreq(m)[None, :]
    kernel = np.exp(-2.0 * (math.pi * sigma) ** 2 * (fx * fx + fy * fy))
    return np.fft.irfft2(np.fft.rfft2(field) * kernel, s=field.shape)


def srgb_to_linear(c):
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def measure(bundle, texels_per_metre=None):
    bundle = Path(bundle)
    manifest = json.loads((bundle / "manifest.json").read_text())
    recipe = manifest.get("recipe", {})
    relief = manifest.get("relief", {})
    height = load(bundle / "height.png")
    size = height.shape[0]
    tile_metres = recipe.get("tile_metres") or 1.0
    if texels_per_metre is None:
        texels_per_metre = size / tile_metres
    px_per_mm = texels_per_metre / 1000.0
    span_mm = relief.get("height_span_tile_widths", 0.0) * size / px_per_mm
    depth = height * span_mm  # Millimetres of depth.
    out = {"bundle": bundle.name, "size": size, "texels_per_metre": texels_per_metre}

    # Height: Laplacian stack per octave, in mm rms.
    levels = []
    previous = depth
    sigma = 1.0
    while sigma <= size / 4:
        current = blur(depth, sigma)
        levels.append((sigma, float(np.sqrt(np.mean((previous - current) ** 2)))))
        previous = current
        sigma *= 2
    residual = float(np.std(previous))

    def band(lo_mm, hi_mm):
        # The level blur(s/2) - blur(s) holds features (half wavelengths) of about 1.3 s..2.7 s px: its feature
        # size is about 2 s px. At 2048 texels a metre fine (1-4 mm) is s = 1, 2 and mid (4-32 mm) s = 4, 8, 16.
        total = 0.0
        for s, rms in levels:
            centre_mm = 2.0 * s / px_per_mm * 1.05
            if lo_mm <= centre_mm < hi_mm:
                total += rms * rms
        return math.sqrt(total)

    out["height"] = {
        "span_mm": round(span_mm, 3),
        "std_unit": round(float(np.std(height)), 4),
        "used_p1_p99": round(float(np.percentile(height, 99) - np.percentile(height, 1)), 4),
        "octaves_mm_rms": [[round(s, 1), round(r, 4)] for s, r in levels] + [["rest", round(residual, 4)]],
        "fine_1_4mm": round(band(1, 4), 4),
        "mid_4_32mm": round(band(4, 33), 4),
        "coarse_32mm": round(math.sqrt(band(33, 1e9) ** 2 + residual ** 2), 4),
    }
    # Normals: tilt from +Z in degrees.
    normal = load(bundle / "normal.png", None) * 2.0 - 1.0
    nz = np.clip(normal[..., 2] / np.maximum(np.linalg.norm(normal, axis=-1), 1e-6), -1, 1)
    tilt = np.degrees(np.arccos(nz))
    out["normal_tilt_deg"] = {
        "mean": round(float(tilt.mean()), 2),
        "p50": round(float(np.percentile(tilt, 50)), 2),
        "p90": round(float(np.percentile(tilt, 90)), 2),
        "p99": round(float(np.percentile(tilt, 99)), 2),
        "share_over_5": round(float(np.mean(tilt > 5)), 4),
    }
    # Normal tilt per band: the same stack on the normal's slope field, as a share of slope energy.
    ao = load(bundle / "ao.png")
    out["ao"] = {
        "mean": round(float(ao.mean()), 4),
        "share_below_0.9": round(float(np.mean(ao < 0.9)), 4),
        "share_below_0.75": round(float(np.mean(ao < 0.75)), 4),
        "p5": round(float(np.percentile(ao, 5)), 4),
    }
    for name in ("cavity", "convexity", "edge", "slope"):
        m = load(bundle / f"{name}.png")
        out[name] = {
            "mean": round(float(m.mean()), 4),
            "share_over_0.1": round(float(np.mean(m > 0.1)), 4),
            "share_over_0.3": round(float(np.mean(m > 0.3)), 4),
            "p99": round(float(np.percentile(m, 99)), 4),
        }
    rough = load(bundle / "roughness.png")
    albedo = srgb_to_linear(load(bundle / "albedo.png", None))
    lum = albedo @ np.array([0.2126, 0.7152, 0.0722])
    lum_blur = blur(lum, 2.0 * size / 1024)
    corr = float(np.corrcoef(rough.ravel(), lum_blur.ravel())[0, 1]) if rough.std() > 1e-6 else 0.0
    out["roughness"] = {
        "mean": round(float(rough.mean()), 4),
        "std": round(float(rough.std()), 4),
        "corr_albedo": round(corr, 4),
    }
    # Albedo: low-frequency luminance variation (lighting left in the colour map) and its fine contrast.
    log_lum = np.log(lum + 0.01)
    low = blur(log_lum, size / 32)
    out["albedo"] = {
        "low_freq_log_std": round(float(np.std(low)), 4),
        "fine_log_rms": round(float(np.sqrt(np.mean((log_lum - blur(log_lum, 2.0 * size / 1024)) ** 2))), 4),
    }
    for key in ("rms_slope", "mid_relief_share_before", "mid_relief_share_after", "baked_lighting", "baked_lighting_removed"):
        if key in relief:
            out.setdefault("manifest", {})[key] = relief[key]
    return out


def main(argv):
    tpm = None
    as_json = False
    bundles = []
    i = 0
    while i < len(argv):
        if argv[i] == "--texels-per-metre":
            tpm = float(argv[i + 1]); i += 2; continue
        if argv[i] == "--json":
            as_json = True; i += 1; continue
        bundles.append(argv[i]); i += 1
    if not bundles:
        print(__doc__); return 2
    results = [measure(b, tpm) for b in bundles]
    if as_json:
        print(json.dumps(results, indent=1))
        return 0
    for r in results:
        h = r["height"]
        print(f"{r['bundle']}: span {h['span_mm']} mm, height rms mm fine {h['fine_1_4mm']} mid {h["mid_4_32mm"]} "
              f"coarse {h["coarse_32mm"]}, std {h['std_unit']}")
        t = r["normal_tilt_deg"]
        print(f"  normal tilt mean {t['mean']} p50 {t['p50']} p90 {t['p90']} p99 {t['p99']} >5deg {t['share_over_5']}")
        a = r["ao"]
        print(f"  ao mean {a['mean']} <0.9 {a['share_below_0.9']} <0.75 {a['share_below_0.75']} p5 {a['p5']}")
        print("  " + "  ".join(f"{k} >0.1 {r[k]['share_over_0.1']} mean {r[k]['mean']}" for k in ("cavity", "convexity", "edge", "slope")))
        ro = r["roughness"]
        print(f"  roughness mean {ro['mean']} std {ro['std']} corr(albedo) {ro['corr_albedo']}; "
              f"albedo low-freq log std {r['albedo']['low_freq_log_std']} fine {r['albedo']['fine_log_rms']}")
        if "manifest" in r:
            print(f"  manifest {r['manifest']}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
