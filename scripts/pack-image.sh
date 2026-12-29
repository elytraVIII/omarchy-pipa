#!/usr/bin/env bash
set -euo pipefail

# Finalizes, compresses, and checksums the Omarchy Xiaomi Pad 6 (pipa) artifacts.
#
# Usage:
#   ./scripts/pack-image.sh [--work-dir DIR] [--out-dir DIR]
#
# Environment overrides:
#   MINIMIZE_ROOTFS   Set to 1 (default) to shrink ext4 with resize2fs -M before compressing
#   ZSTD_LEVEL        Compression level for zstd (default: 19)
#   CREATE_SPARSE     Set to 1 to also emit an Android sparse image via img2simg (default: 0)
#   ENABLE_SPLIT      Set to 1 (default) to split output files larger than SPLIT_SIZE
#   SPLIT_SIZE        Max part size when splitting for GitHub Releases (default: 1900M)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/work}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"
MINIMIZE_ROOTFS="${MINIMIZE_ROOTFS:-1}"
ZSTD_LEVEL="${ZSTD_LEVEL:-19}"
CREATE_SPARSE="${CREATE_SPARSE:-0}"
ENABLE_SPLIT="${ENABLE_SPLIT:-1}"
SPLIT_SIZE="${SPLIT_SIZE:-1900M}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --work-dir)
      WORK_DIR="$2"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '3,14p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

BOOT_IMG="$WORK_DIR/base/boot.img"
ROOTFS_IMG="$WORK_DIR/omarchy-pipa-rootfs.img"

[[ -f "$BOOT_IMG" ]] || { echo "ERROR: Missing boot image: $BOOT_IMG" >&2; exit 1; }
[[ -f "$ROOTFS_IMG" ]] || { echo "ERROR: Missing customized rootfs: $ROOTFS_IMG" >&2; exit 1; }

mkdir -p "$OUT_DIR"

FS_TYPE="$(blkid -s TYPE -o value "$ROOTFS_IMG" 2>/dev/null || true)"
echo "==> Detected rootfs filesystem type: ${FS_TYPE:-unknown}"

if [[ "$FS_TYPE" == "btrfs" ]]; then
  if command -v btrfs >/dev/null 2>&1; then
    echo "==> Checking Btrfs filesystem integrity..."
    btrfs check --readonly "$ROOTFS_IMG"
  fi
else
  echo "==> Checking ext4 filesystem integrity..."
  e2fsck -f -y "$ROOTFS_IMG" >/dev/null || {
    rc=$?
    # Exit code 1 means errors were corrected; anything >= 4 is fatal.
    if [[ "$rc" -ge 4 ]]; then
      echo "ERROR: e2fsck failed with code $rc" >&2
      exit "$rc"
    fi
  }

  if [[ "$MINIMIZE_ROOTFS" == "1" ]]; then
    echo "==> Minimizing ext4 image size..."
    resize2fs -M "$ROOTFS_IMG"
  fi
fi

echo "==> Copying boot.img -> $OUT_DIR/boot.img"
cp -f "$BOOT_IMG" "$OUT_DIR/boot.img"

echo "==> Compressing rootfs with zstd -${ZSTD_LEVEL}..."
zstd -T0 -"$ZSTD_LEVEL" -f -o "$OUT_DIR/omarchy-pipa-rootfs.img.zst" "$ROOTFS_IMG"

if [[ "$CREATE_SPARSE" == "1" ]]; then
  if command -v img2simg >/dev/null 2>&1; then
    echo "==> Generating Android sparse image -> $OUT_DIR/omarchy-pipa-rootfs.simg"
    img2simg "$ROOTFS_IMG" "$OUT_DIR/omarchy-pipa-rootfs.simg"
  else
    echo "==> img2simg not installed; skipping Android sparse image (.simg)."
  fi
fi

# Copy package manifests/logs if present
for log in installed-packages.txt missing-packages.txt pacman-Q.txt; do
  if [[ -f "$WORK_DIR/logs/$log" ]]; then
    cp -f "$WORK_DIR/logs/$log" "$OUT_DIR/$log"
  fi
done

split_if_large() {
  local target="$1"
  [[ -f "$target" ]] || return 0
  [[ "$ENABLE_SPLIT" == "1" ]] || return 0

  local max_bytes
  if command -v numfmt >/dev/null 2>&1; then
    max_bytes="$(numfmt --from=iec "$SPLIT_SIZE")"
  else
    max_bytes=$((1900 * 1024 * 1024))
  fi

  local file_bytes
  file_bytes="$(stat -c%s "$target")"
  if (( file_bytes > max_bytes )); then
    echo "==> $(basename "$target") is ${file_bytes} bytes (> ${SPLIT_SIZE}); splitting into parts..."
    (
      cd "$(dirname "$target")"
      local base
      base="$(basename "$target")"
      sha256sum "$base" >> UNSPLIT_SHA256SUMS
      split -b "$SPLIT_SIZE" -d -a 2 "$base" "${base}.part-"
      rm -f "$base"
    )
  fi
}

# Remove stale unsplit checksum file before checking
rm -f "$OUT_DIR/UNSPLIT_SHA256SUMS"
split_if_large "$OUT_DIR/omarchy-pipa-rootfs.img.zst"
split_if_large "$OUT_DIR/omarchy-pipa-rootfs.simg"

# Include merge helper alongside release assets when any file was split
shopt -s nullglob
SPLIT_FILES=("$OUT_DIR"/*.part-00)
shopt -u nullglob
if [[ "${#SPLIT_FILES[@]}" -gt 0 && -f "$SCRIPT_DIR/merge-parts.sh" ]]; then
  echo "==> Copying merge-parts.sh -> $OUT_DIR/merge-parts.sh"
  cp -f "$SCRIPT_DIR/merge-parts.sh" "$OUT_DIR/merge-parts.sh"
  chmod +x "$OUT_DIR/merge-parts.sh"
fi

# Bundle flashing helpers alongside outputs
for helper in flash.sh flash.cmd; do
  if [[ -f "$SCRIPT_DIR/$helper" ]]; then
    echo "==> Copying $helper -> $OUT_DIR/$helper"
    cp -f "$SCRIPT_DIR/$helper" "$OUT_DIR/$helper"
  fi
done
[[ -f "$OUT_DIR/flash.sh" ]] && chmod +x "$OUT_DIR/flash.sh"

echo "==> Generating SHA256SUMS..."
(
  cd "$OUT_DIR"
  rm -f SHA256SUMS
  sha256sum -- * > SHA256SUMS
)

echo "==> Packed artifacts in $OUT_DIR:"
ls -lh "$OUT_DIR"
