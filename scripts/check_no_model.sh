#!/usr/bin/env bash
# Fail when a release output holds a Core ML model. The learned-geometry model is never distributed: its weights are
# licensed for non-commercial use (docs/LEARNED_NORMALS.md). Both packaging scripts run this on what they build.
# Usage: scripts/check_no_model.sh PATH...   (a folder or .app, a .dmg, a .tar.gz, or an .ipa/.zip)
set -euo pipefail
(($#)) || { echo "usage: check_no_model.sh PATH..." >&2; exit 2; }
pattern='\.(mlmodelc|mlpackage|mlmodel)(/|$)'
mount=""
cleanup() {
  [[ -n "$mount" ]] || return 0
  hdiutil detach -quiet "$mount" 2>/dev/null || true
  rmdir "$mount" 2>/dev/null || true
  mount=""
}
trap cleanup EXIT

status=0
for path in "$@"; do
  case "$path" in
    *.dmg)
      mount="$(mktemp -d)"
      hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$path"
      listing="$(find "$mount" -print)"
      cleanup ;;
    *.tar.gz|*.tgz) listing="$(tar -tzf "$path")" ;;
    *.ipa|*.zip) listing="$(zipinfo -1 "$path")" ;;
    *)
      [[ -d "$path" ]] || { echo "check_no_model.sh: not a folder or a known archive: $path" >&2; exit 2; }
      # find does not follow links, so the image's /Applications link is not searched.
      listing="$(find "$path" -print)" ;;
  esac
  if found="$(grep -iE "$pattern" <<<"$listing")"; then
    echo "error: $path holds a Core ML model, which releases must not include:" >&2
    head -5 <<<"$found" >&2
    status=1
  fi
done
exit "$status"
