#!/usr/bin/env bash
# Build, sign and package the material-lab CLI as a binary release:
#   material-lab-VERSION-macos-arm64.tar.gz  (bin/, share/ with the man page and completions)
# Usage: scripts/package_cli_release.sh VERSION [SIGNING_IDENTITY]
# The learned-geometry model is not included (see docs/LEARNED_NORMALS.md); packaging fails if one gets in.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
version="${1:?usage: package_cli_release.sh VERSION [IDENTITY]}"
identity="${2:-Developer ID Application}"
build="$repo_root/build/cli-release"
dist="$repo_root/build/dist"
name="material-lab-$version-macos-arm64"
stage="$dist/$name"
packaging="$repo_root/packaging/cli"

rm -rf "$build" "$stage" "$dist/$name.tar.gz" "$dist/$name.tar.gz.sha256"
mkdir -p "$dist"
cmake -S "$repo_root/core" -B "$build" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0
cmake --build "$build" --target material-lab
built_version="$("$build/material-lab" --version)"
[[ "$built_version" == "material-lab $version "* ]] || { echo "binary reports '$built_version', expected $version" >&2; exit 1; }

mkdir -p "$stage/bin" "$stage/share/material-lab" "$stage/share/man/man1" "$stage/share/zsh/site-functions" \
         "$stage/share/bash-completion/completions" "$stage/share/fish/vendor_completions.d"
cp "$build/material-lab" "$stage/bin/material-lab"
codesign --force --options runtime --timestamp --identifier io.materiallab.cli --sign "$identity" "$stage/bin/material-lab"
codesign --verify --strict --verbose=1 "$stage/bin/material-lab"
# The pinned Real-ESRGAN adapter for --resolution (the vendor tree and its weights are not shipped).
cp "$repo_root/scripts/pinned_realesrgan.py" "$stage/share/material-lab/"
cp "$packaging/material-lab.1" "$stage/share/man/man1/"
cp "$packaging/completions/_material-lab" "$stage/share/zsh/site-functions/"
cp "$packaging/completions/material-lab.bash" "$stage/share/bash-completion/completions/material-lab"
cp "$packaging/completions/material-lab.fish" "$stage/share/fish/vendor_completions.d/"
cp "$packaging/README.md" "$packaging/LICENSE" "$packaging/NOTICE" "$packaging/THIRD_PARTY_NOTICES.md" "$stage/"

"$repo_root/scripts/check_no_model.sh" "$stage"

# Smoke test the packaged layout: version, a derivation, and where --learned looks for a model.
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
"$stage/bin/material-lab" --version
python3 - "$scratch/in.png" <<'PY'
import struct, sys, zlib
w = h = 64
rows = b"".join(b"\x00" + bytes(v for x in range(w) for v in ((x * 7 + y * 3) % 256, (x * 5) % 256, (y * 9) % 256))
                for y in range(h))
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + \
      chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY
# Run it as Homebrew does: a bin/ symlink found on $PATH by bare name, from an unrelated directory.
mkdir -p "$scratch/brew/bin" "$scratch/elsewhere"
ln -s "$stage/bin/material-lab" "$scratch/brew/bin/material-lab"
(cd "$scratch/elsewhere" && HOME=/nonexistent PATH="$scratch/brew/bin:/usr/bin:/bin" material-lab \
  --input "$scratch/in.png" --output "$scratch/out" --preset stone --also-export glb >/dev/null)
# No model is packaged; one the user puts beside the binary is found through the same symlink (the 1.0.0 bug). The
# stand-in is an empty folder in a copy of the layout: --version only reports the path.
learned_model() { (cd "$scratch/elsewhere" && env -u MATERIAL_LAB_MODEL HOME=/nonexistent PATH="$scratch/brew/bin:/usr/bin:/bin" material-lab --version | grep '^learned model: '); }
[[ "$(learned_model)" == "learned model: none found"* ]] || { echo "the packaged layout finds a learned model: $(learned_model)" >&2; exit 1; }
cp -R "$stage" "$scratch/with-model"
mkdir "$scratch/with-model/share/material-lab/MoGe2Normals.mlmodelc"
ln -sf "$scratch/with-model/bin/material-lab" "$scratch/brew/bin/material-lab"
[[ "$(learned_model)" == *"/with-model/share/material-lab/MoGe2Normals.mlmodelc" ]] || { echo "a model beside the binary is not found: $(learned_model)" >&2; exit 1; }
"$stage/bin/material-lab" --validate "$scratch/out.pbrmaterial" >/dev/null
"$stage/bin/material-lab" --info "$scratch/out.pbrmaterial" | grep -q "Material Lab bundle"
"$stage/bin/material-lab" --preview "$scratch/out.pbrmaterial" --output "$scratch/preview.png" >/dev/null
# The MCP server, from the packaged binary.
python3 "$repo_root/core/tests/MCPSmoke.py" "$stage/bin/material-lab"

tar -C "$dist" -czf "$dist/$name.tar.gz" "$name"
"$repo_root/scripts/check_no_model.sh" "$dist/$name.tar.gz" || { rm -f "$dist/$name.tar.gz"; exit 1; }
(cd "$dist" && shasum -a 256 "$name.tar.gz" | tee "$name.tar.gz.sha256")
echo "$dist/$name.tar.gz"
