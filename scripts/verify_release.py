#!/usr/bin/env python3
"""Check Material Lab release versions, three-writer parity and isolated 8K test evidence."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PRESETS = ("cobblestone", "wood-planks", "bare-sheet-metal")
COMMON_ROLES = {"albedo", "ao", "cavity", "convexity", "edge", "height", "normal", "roughness", "slope"}
BUDGET = 5 * 1024**3


def require(condition, message):
    if not condition:
        raise ValueError(message)


def run(cli, *args):
    return subprocess.run([cli, *args], text=True, check=True, stdout=subprocess.PIPE).stdout


def versions(cli):
    for path in ("apps/macos/Info.plist", "apps/ios/Sources/Info.plist"):
        info = plistlib.loads((ROOT / path).read_bytes())
        require((info["CFBundleShortVersionString"], info["CFBundleVersion"]) == ("1.7.0", "170"),
                f"{path} must be 1.7.0 build 170")
    version = run(cli, "--version").splitlines()[0]
    require(version.startswith("material-lab 1.6.0 (derivation core 1.7.0;"), f"Unexpected CLI or core version: {version}")
    return {"apps": "1.7.0 (170)", "cli": version, "cli_sha256": hashlib.sha256(cli.read_bytes()).hexdigest()}


def read_bundle(cli, directory, size):
    require(not directory.is_symlink(), f"Linked bundle: {directory}")
    run(cli, "--validate", directory)
    manifest = json.loads((directory / "manifest.json").read_bytes())
    preset = manifest["recipe"]["material_preset"]
    require(preset in PRESETS and manifest["algorithm_version"] == "1.7.0", f"Wrong recipe or core in {directory}")
    expected = COMMON_ROLES | ({"orm"} if preset == "bare-sheet-metal" else set())
    require(set(manifest["maps"]) == expected, f"Unexpected map roles in {directory}")
    digests = {}
    for role, meta in manifest["maps"].items():
        image = directory / meta["file"]
        require(image.parent == directory and not image.is_symlink(), f"Expected a local map: {image}")
        require((meta["width"], meta["height"]) == (size, size), f"Wrong dimensions: {image}")
        actual = hashlib.sha256(image.read_bytes()).hexdigest()
        require(actual == meta["sha256"], f"Map digest mismatch: {image}")
        digests[role] = actual
    return preset, digests, manifest["source"]


def fixture_set(cli, root, size, mac_source=None):
    bundles = {}
    for path in sorted(root.rglob("*.pbrmaterial")):
        preset, digests, source = read_bundle(cli, path, size)
        if mac_source is None:
            require(source.get("capture_mode") == "file" and source["working_image"]["crop"] == "perspective_corrected_quad",
                    f"Expected the simulator's file import at {path}")
        else:
            require(source.get("origin") == "Imported file" and source["sha256"] == mac_source,
                    f"Expected a Mac import of the same source.png at {path}")
        require(preset not in bundles, f"Duplicate {preset} under {root}")
        bundles[preset] = digests
    require(set(bundles) == set(PRESETS), f"Expected exactly the three preset exports in {root}")
    return bundles


def parity(cli, ios, mac, size=1024):
    require(ios.resolve() != mac.resolve(), "Supply separate simulator and Mac export directories")
    source = ios / "source.png"
    require(source.is_file() and not source.is_symlink(), f"Missing simulator source: {source}")
    digest = hashlib.sha256(source.read_bytes()).hexdigest()
    writers = {"simulator": fixture_set(cli, ios, size), "Mac": fixture_set(cli, mac, size, digest)}
    result = {}
    with tempfile.TemporaryDirectory(prefix="material-parity-") as temporary:
        for preset in PRESETS:
            target = Path(temporary) / (preset + ".pbrmaterial")
            run(cli, "--input", source, "--output", target, "--preset", preset)
            actual, reference, _ = read_bundle(cli, target, size)
            require(actual == preset, f"CLI exported {actual} for {preset}")
            for name, bundles in writers.items():
                differences = sorted(role for role in reference if reference[role] != bundles[preset][role])
                require(not differences, f"{name} differs from CLI for {preset}: {differences}")
            result[preset] = reference
    return {"source_sha256": digest, "map_sha256": result}


def memory(log):
    text = log.read_text()
    peaks = re.findall(r"export 8192 resident_peak_bytes=(\d+) footprint_peak_bytes=(\d+) wall=", text)
    require(len(peaks) == 1, "Expected a single 8192 export measurement in the isolated test log")
    resident, footprint = map(int, peaks[0])
    require(0 < footprint <= BUDGET and resident > 0, f"Invalid or over-budget physical footprint: {footprint}")
    require(re.search(r"eightKExportStaysWithinBudget\(\) passed", text) is not None,
            "Missing passing 8K test result. A skipped test provides no evidence.")
    return {"resident_peak_bytes": resident, "footprint_peak_bytes": footprint, "budget_bytes": BUDGET}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "build/core/material-lab")
    parser.add_argument("--versions-only", action="store_true", help="Check versions without claiming release readiness")
    parser.add_argument("--ios", type=Path, help="PARITY_FIXTURES directory from the simulator")
    parser.add_argument("--mac", type=Path, help="Directory containing just the three Mac preset bundles")
    parser.add_argument("--memory-log", type=Path, help="Isolated eightKExportStaysWithinBudget log")
    args = parser.parse_args()
    evidence = (args.ios, args.mac, args.memory_log)
    if (args.versions_only and any(evidence)) or (not args.versions_only and not all(evidence)):
        parser.error("Use --versions-only or supply --ios, --mac and --memory-log together")
    try:
        result = {"versions": versions(args.cli)}
        if not args.versions_only:
            result["memory"] = memory(args.memory_log)
            result["parity"] = parity(args.cli, args.ios, args.mac)
    except (ValueError, KeyError, IndexError, TypeError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Release verification failed: {error}\n")
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
