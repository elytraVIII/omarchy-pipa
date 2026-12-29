#!/usr/bin/env bash
set -euo pipefail

# Flashes Omarchy (pipa-alarm direct boot.img + ext4 rootfs) to Xiaomi Pad 6 (pipa).
#
# Usage:
#   ./flash.sh                  # Interactive flash (boot -> active boot slot, rootfs -> userdata)
#   ./flash.sh --test-boot      # Safe test: fastboot boot boot.img without overwriting partitions
#   ./flash.sh --yes            # Skip confirmation prompt
#
# Environment overrides:
#   BOOT_PART   Target boot partition (default: boot; e.g. boot_a, boot_b, boot_ab)
#   ROOT_PART   Target rootfs partition (default: userdata; e.g. linux for dual-boot)
#   BOOT_IMG    Path to boot.img (default: ./boot.img next to this script)
#   ROOTFS_IMG  Path to raw ext4 rootfs image (default: ./omarchy-pipa-rootfs.img)
#   NO_REBOOT   Set to 1 to skip `fastboot reboot`

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BOOT_PART="${BOOT_PART:-boot}"
ROOT_PART="${ROOT_PART:-userdata}"
BOOT_IMG="${BOOT_IMG:-$SCRIPT_DIR/boot.img}"
ROOTFS_IMG="${ROOTFS_IMG:-$SCRIPT_DIR/omarchy-pipa-rootfs.img}"
ROOTFS_ZST="${ROOTFS_IMG}.zst"
NO_REBOOT="${NO_REBOOT:-0}"
TEST_BOOT=0
ASSUME_YES=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --test-boot)
      TEST_BOOT=1
      shift
      ;;
    --yes|-y)
      ASSUME_YES=1
      shift
      ;;
    -h|--help)
      sed -n '3,16p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

command -v fastboot >/dev/null 2>&1 || { echo "ERROR: fastboot not found in PATH." >&2; exit 1; }
[[ -f "$BOOT_IMG" ]] || { echo "ERROR: Missing boot image: $BOOT_IMG" >&2; exit 1; }

echo ">>> Checking connected fastboot device..."
PRODUCT_OUT="$(fastboot getvar product 2>&1 || true)"
echo "$PRODUCT_OUT"
if ! printf '%s\n' "$PRODUCT_OUT" | grep -qi 'pipa'; then
  echo "ERROR: Device is not reporting product 'pipa' (or not in fastboot mode)." >&2
  echo "       Power off, hold Volume Down + Power, and try again." >&2
  exit 1
fi

if [[ "$TEST_BOOT" == "1" ]]; then
  echo ">>> Safe test boot: fastboot boot $BOOT_IMG"
  fastboot boot "$BOOT_IMG"
  exit 0
fi

# Merge split archive parts if needed
if [[ ! -f "$ROOTFS_IMG" && ! -f "$ROOTFS_ZST" ]]; then
  if [[ -f "$SCRIPT_DIR/merge-parts.sh" && -f "$ROOTFS_ZST.part-00" ]]; then
    echo ">>> Merging split rootfs parts..."
    chmod +x "$SCRIPT_DIR/merge-parts.sh"
    "$SCRIPT_DIR/merge-parts.sh" "$SCRIPT_DIR"
  else
    echo "ERROR: Missing $ROOTFS_IMG (and no $ROOTFS_ZST or .part-00 found)." >&2
    exit 1
  fi
fi

# Decompress .zst if raw .img is not present yet
if [[ ! -f "$ROOTFS_IMG" && -f "$ROOTFS_ZST" ]]; then
  command -v zstd >/dev/null 2>&1 || { echo "ERROR: zstd not found; decompress $ROOTFS_ZST manually." >&2; exit 1; }
  echo ">>> Decompressing $ROOTFS_ZST -> $ROOTFS_IMG"
  zstd -d -f -o "$ROOTFS_IMG" "$ROOTFS_ZST"
fi

[[ -f "$ROOTFS_IMG" ]] || { echo "ERROR: Missing rootfs image: $ROOTFS_IMG" >&2; exit 1; }

# Confirm filesystem label matches boot.img cmdline (root=LABEL=arch_rootfs)
if command -v blkid >/dev/null 2>&1; then
  FS_LABEL="$(blkid -s LABEL -o value "$ROOTFS_IMG" 2>/dev/null || true)"
  FS_TYPE="$(blkid -s TYPE -o value "$ROOTFS_IMG" 2>/dev/null || true)"
  echo ">>> Rootfs filesystem: ${FS_TYPE:-<unknown>}, label: ${FS_LABEL:-<unknown>}"
  if [[ -n "$FS_LABEL" && "$FS_LABEL" != "arch_rootfs" ]]; then
    echo "WARNING: boot.img expects root=LABEL=arch_rootfs, but image label is '$FS_LABEL'." >&2
  fi
elif command -v e2label >/dev/null 2>&1; then
  FS_LABEL="$(e2label "$ROOTFS_IMG" 2>/dev/null || true)"
  echo ">>> Rootfs ext4 label: ${FS_LABEL:-<unknown>}"
  if [[ -n "$FS_LABEL" && "$FS_LABEL" != "arch_rootfs" ]]; then
    echo "WARNING: boot.img expects root=LABEL=arch_rootfs, but image label is '$FS_LABEL'." >&2
  fi
fi

echo
echo "=============================================================="
echo "  Target device : Xiaomi Pad 6 (pipa)"
echo "  Boot image    : $BOOT_IMG -> partition '$BOOT_PART'"
echo "  Rootfs image  : $ROOTFS_IMG -> partition '$ROOT_PART'"
echo "  WARNING       : Flashing '$ROOT_PART' WILL ERASE all data on it!"
if [[ "$ROOT_PART" == "userdata" ]]; then
  echo "                  (This WIPES Android user data.)"
fi
echo "=============================================================="
echo

if [[ "$ASSUME_YES" != "1" ]]; then
  read -r -p "Type YES to flash: " CONFIRM
  if [[ "$CONFIRM" != "YES" ]]; then
    echo "Aborted."
    exit 0
  fi
fi

echo ">>> (1/3) Flashing $BOOT_IMG -> $BOOT_PART"
fastboot flash "$BOOT_PART" "$BOOT_IMG"

echo ">>> (2/3) Flashing $ROOTFS_IMG -> $ROOT_PART (this takes a while, DO NOT disconnect)"
fastboot flash "$ROOT_PART" "$ROOTFS_IMG"

if [[ "$NO_REBOOT" == "1" ]]; then
  echo ">>> (3/3) Done (NO_REBOOT=1; skipping fastboot reboot)."
else
  echo ">>> (3/3) Rebooting..."
  fastboot reboot
fi
