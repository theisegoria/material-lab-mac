#!/usr/bin/env bash
# Build the material-lab CLI from this checkout and install it under a prefix, in the release layout:
#   PREFIX/bin/material-lab
#   PREFIX/share/material-lab/       pinned_realesrgan.py (--resolution), and your own MoGe2Normals.mlmodelc if you have one
#   PREFIX/share/man/man1/material-lab.1
#   PREFIX/share/zsh/site-functions/_material-lab, share/bash-completion/completions/material-lab,
#   PREFIX/share/fish/vendor_completions.d/material-lab.fish
#
# Usage: scripts/install_cli.sh [--prefix DIR] [--build-dir DIR] [--no-build] [--test] [--jobs N] [--model PATH]
#   --prefix DIR     install root (default ~/.local)
#   --build-dir DIR  CMake build directory (default build/cli-install in this checkout)
#   --no-build       install what the build directory already holds
#   --test           run the core, CLI and MCP tests (ctest) before installing
#   --jobs N         parallel compile jobs (default 4)
#   --model PATH     your learned model to install: a compiled MoGe2Normals.mlmodelc, or an .mlpackage to compile.
#                    Material Lab does not include one: its weights are licensed for non-commercial use
#                    (docs/LEARNED_NORMALS.md). Default: the one you converted in third_party/moge/build, if any;
#                    otherwise none is installed and --learned uses ~/Library/Application Support/Material Lab/Models
#                    or $MATERIAL_LAB_MODEL.
#
# It never runs Homebrew. When another material-lab comes first on PATH it says which, and how to put this one first.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
prefix="$HOME/.local"
build="$repo_root/build/cli-install"
do_build=1
do_test=0
jobs=4
model=""
while (($#)); do
  case "$1" in
    --prefix) prefix="${2:?--prefix needs a directory}"; shift 2 ;;
    --build-dir) build="${2:?--build-dir needs a directory}"; shift 2 ;;
    --no-build) do_build=0; shift ;;
    --test) do_test=1; shift ;;
    --jobs) jobs="${2:?--jobs needs a number}"; shift 2 ;;
    --model) model="${2:?--model needs a path}"; shift 2 ;;
    -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
    *) echo "install_cli.sh: unknown option $1 (see --help)" >&2; exit 2 ;;
  esac
done
prefix="$(mkdir -p "$prefix" && cd "$prefix" && pwd)"
packaging="$repo_root/packaging/cli"

if ((do_build)); then
  # Configuring every time records the current commit in `material-lab --version`.
  cmake -S "$repo_root/core" -B "$build" -G Ninja -DCMAKE_BUILD_TYPE=Release >/dev/null
  cmake --build "$build" --target material-lab pbrlab_core_tests -j "$jobs"
fi
binary="$build/material-lab"
[[ -x "$binary" ]] || { echo "install_cli.sh: no built binary at $binary (drop --no-build)" >&2; exit 1; }
if ((do_test)); then
  ctest --test-dir "$build" --output-on-failure
fi

share="$prefix/share/material-lab"
mkdir -p "$prefix/bin" "$share" "$prefix/share/man/man1" "$prefix/share/zsh/site-functions" \
         "$prefix/share/bash-completion/completions" "$prefix/share/fish/vendor_completions.d"
# Copy then rename, so a running material-lab is never overwritten in place.
install -m 755 "$binary" "$prefix/bin/.material-lab.new"
mv -f "$prefix/bin/.material-lab.new" "$prefix/bin/material-lab"
install -m 644 "$repo_root/scripts/pinned_realesrgan.py" "$share/pinned_realesrgan.py"
install -m 644 "$packaging/material-lab.1" "$prefix/share/man/man1/material-lab.1"
install -m 644 "$packaging/completions/_material-lab" "$prefix/share/zsh/site-functions/_material-lab"
install -m 644 "$packaging/completions/material-lab.bash" "$prefix/share/bash-completion/completions/material-lab"
install -m 644 "$packaging/completions/material-lab.fish" "$prefix/share/fish/vendor_completions.d/material-lab.fish"

if [[ -z "$model" ]]; then
  for candidate in "$repo_root/third_party/moge/build/MoGe2Normals.mlmodelc" "$repo_root/third_party/moge/build/MoGe2Normals.mlpackage"; do
    if [[ -e "$candidate" ]]; then model="$candidate"; break; fi
  done
fi
if [[ -n "$model" ]]; then
  staging="$share/.MoGe2Normals.new"
  rm -rf "$staging"
  mkdir -p "$staging"
  case "$model" in
    *.mlmodelc) ditto "$model" "$staging/MoGe2Normals.mlmodelc" ;;
    *.mlpackage) xcrun coremlcompiler compile "$model" "$staging" >/dev/null ;;
    *) echo "install_cli.sh: --model must be a .mlmodelc or .mlpackage: $model" >&2; exit 1 ;;
  esac
  rm -rf "$share/MoGe2Normals.mlmodelc"
  mv "$staging/MoGe2Normals.mlmodelc" "$share/MoGe2Normals.mlmodelc"
  rm -rf "$staging"
fi

echo "installed $prefix/bin/material-lab"
"$prefix/bin/material-lab" --version
found="$(command -v material-lab || true)"
if [[ -z "$found" ]]; then
  echo "note: $prefix/bin is not on PATH; add it, e.g. export PATH=\"$prefix/bin:\$PATH\""
elif [[ "$(cd "$(dirname "$found")" && pwd -P)/$(basename "$found")" != "$(cd "$prefix/bin" && pwd -P)/material-lab" ]]; then
  echo "note: 'material-lab' on PATH is $found ($("$found" --version 2>/dev/null | head -1 || echo unknown version))."
  echo "      Put $prefix/bin first on PATH, or remove that copy (for Homebrew: brew unlink material-lab)."
fi
case ":${MANPATH:-}:" in
  *":$prefix/share/man:"*) ;;
  *) [[ "$prefix" == /usr/local || "$prefix" == /opt/homebrew ]] || echo "note: for 'man material-lab' add $prefix/share/man to MANPATH" ;;
esac
