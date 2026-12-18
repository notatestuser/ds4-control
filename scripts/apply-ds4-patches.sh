#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DS4="${DS4_DIR:-$ROOT/external/ds4}"

if [[ ! -f "$DS4/ds4.c" || ! -f "$DS4/download_model.sh" ]]; then
  echo "error: $DS4 is missing ds4.c or download_model.sh — run git submodule update --init --recursive" >&2
  exit 1
fi

apply_once() {
  local patch="$1" marker="$2" target="$3"
  if grep -q -- "$marker" "$target"; then
    echo "$(basename "$patch") already applied"
    return 0
  fi
  git -C "$DS4" apply "$patch"
  echo "applied $patch"
}

apply_once "$ROOT/patches/ds4-think-max.patch" \
  "Beyond maximum" "$DS4/ds4.c"
apply_once "$ROOT/patches/ds4-v41-1214-download.patch" \
  "07a977bdf3306897096716567312682c7fa89a4592b65e292c78a4dce2b08a0e" \
  "$DS4/download_model.sh"