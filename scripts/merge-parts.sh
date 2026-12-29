#!/usr/bin/env bash
set -euo pipefail

# Merges split release files (*.part-00, *.part-01, ...) back into their original
# files and verifies UNSPLIT_SHA256SUMS if present.
#
# Usage:
#   ./merge-parts.sh [DIR] [--delete-parts]
#
# Defaults to the directory containing this script (handy when downloaded
# alongside release assets).

DIR=""
DELETE_PARTS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --delete-parts)
      DELETE_PARTS=1
      shift
      ;;
    -h|--help)
      sed -n '3,10p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      if [[ -z "$DIR" ]]; then
        DIR="$1"
        shift
      else
        echo "ERROR: Unexpected argument: $1" >&2
        exit 1
      fi
      ;;
  esac
done

if [[ -z "$DIR" ]]; then
  DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

[[ -d "$DIR" ]] || { echo "ERROR: Directory not found: $DIR" >&2; exit 1; }

cd "$DIR"

shopt -s nullglob
FIRST_PARTS=(*.part-00)
shopt -u nullglob

if [[ "${#FIRST_PARTS[@]}" -eq 0 ]]; then
  echo "No *.part-00 files found in $DIR — nothing to merge."
  exit 0
fi

for first in "${FIRST_PARTS[@]}"; do
  base="${first%.part-00}"
  parts=("${base}".part-*)
  echo "==> Merging ${#parts[@]} part(s) -> $base"
  cat "${parts[@]}" > "$base"
done

if [[ -f UNSPLIT_SHA256SUMS ]]; then
  echo "==> Verifying merged file checksums against UNSPLIT_SHA256SUMS..."
  sha256sum -c --ignore-missing UNSPLIT_SHA256SUMS
fi

if [[ "$DELETE_PARTS" == "1" ]]; then
  for first in "${FIRST_PARTS[@]}"; do
    base="${first%.part-00}"
    echo "==> Removing parts for $base"
    rm -f "${base}".part-*
  done
fi

echo "==> Merge complete."
ls -lh "${FIRST_PARTS[@]%.part-00}"
