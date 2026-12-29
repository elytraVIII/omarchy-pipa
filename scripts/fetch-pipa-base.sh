#!/usr/bin/env bash
set -euo pipefail

# Fetches a base Arch Linux ARM boot.img and rootfs.img for Xiaomi Pad 6 (pipa).
# Defaults to the latest release of maakiopus/pipa-alarm, with overrides for
# custom URLs, tags, or pre-downloaded local files.
#
# Usage:
#   ./scripts/fetch-pipa-base.sh [--work-dir DIR] [--boot FILE] [--rootfs FILE]
#
# Environment overrides:
#   PIPA_BASE_REPO    GitHub repo to query (default: maakiopus/pipa-alarm)
#   PIPA_RELEASE_TAG  Release tag (default: latest)
#   PIPA_BOOT_URL     Direct download URL for boot.img (or compressed archive)
#   PIPA_ROOTFS_URL   Direct download URL for rootfs image (or compressed archive)
#   GITHUB_TOKEN      Optional token to avoid GitHub API rate limits

WORK_DIR="${WORK_DIR:-work}"
PIPA_BASE_REPO="${PIPA_BASE_REPO:-maakiopus/pipa-alarm}"
PIPA_RELEASE_TAG="${PIPA_RELEASE_TAG:-latest}"
LOCAL_BOOT="${LOCAL_BOOT:-}"
LOCAL_ROOTFS="${LOCAL_ROOTFS:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --work-dir)
      WORK_DIR="$2"
      shift 2
      ;;
    --boot)
      LOCAL_BOOT="$2"
      shift 2
      ;;
    --rootfs)
      LOCAL_ROOTFS="$2"
      shift 2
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

mkdir -p "$WORK_DIR/base"

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "ERROR: Required command not found: $1" >&2
    exit 1
  fi
}

decompress_to() {
  local src="$1"
  local dst="$2"
  local lower
  lower="$(printf '%s' "$src" | tr '[:upper:]' '[:lower:]')"

  echo "==> Decompressing $src -> $dst"
  case "$lower" in
    *.zst|*.zstd)
      require_cmd zstd
      zstd -d -f --no-progress -o "$dst" "$src"
      ;;
    *.xz)
      require_cmd xz
      xz -d -c "$src" > "$dst"
      ;;
    *.gz)
      require_cmd gzip
      gzip -d -c "$src" > "$dst"
      ;;
    *.img)
      if [[ "$(realpath "$src")" != "$(realpath -m "$dst")" ]]; then
        cp -f "$src" "$dst"
      fi
      ;;
    *)
      echo "ERROR: Unsupported image format: $src" >&2
      exit 1
      ;;
  esac
}

download_file() {
  local url="$1"
  local out="$2"
  echo "==> Downloading $url"
  local curl_args=(-fL --retry 3 --retry-delay 2 -o "$out")
  if [[ -n "${GITHUB_TOKEN:-}" && "$url" == *"github.com"* ]]; then
    curl_args+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi
  curl "${curl_args[@]}" "$url"
}

api_fetch_release() {
  local endpoint
  if [[ "$PIPA_RELEASE_TAG" == "latest" ]]; then
    endpoint="https://api.github.com/repos/${PIPA_BASE_REPO}/releases/latest"
  else
    endpoint="https://api.github.com/repos/${PIPA_BASE_REPO}/releases/tags/${PIPA_RELEASE_TAG}"
  fi

  local curl_args=(-fsSL -H "Accept: application/vnd.github+json")
  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    curl_args+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi

  echo "==> Querying release metadata: $endpoint" >&2
  curl "${curl_args[@]}" "$endpoint"
}

require_cmd curl
require_cmd jq

BOOT_URL="${PIPA_BOOT_URL:-}"
ROOTFS_URL="${PIPA_ROOTFS_URL:-}"

# Use local files when provided
if [[ -n "$LOCAL_BOOT" ]]; then
  [[ -f "$LOCAL_BOOT" ]] || { echo "ERROR: --boot file not found: $LOCAL_BOOT" >&2; exit 1; }
  decompress_to "$LOCAL_BOOT" "$WORK_DIR/base/boot.img"
fi

if [[ -n "$LOCAL_ROOTFS" ]]; then
  [[ -f "$LOCAL_ROOTFS" ]] || { echo "ERROR: --rootfs file not found: $LOCAL_ROOTFS" >&2; exit 1; }
  decompress_to "$LOCAL_ROOTFS" "$WORK_DIR/base/rootfs.img"
fi

# Query GitHub release if either URL is still missing
if [[ ( -z "$LOCAL_BOOT" && -z "$BOOT_URL" ) || ( -z "$LOCAL_ROOTFS" && -z "$ROOTFS_URL" ) ]]; then
  RELEASE_JSON="$WORK_DIR/base/release.json"
  if ! api_fetch_release > "$RELEASE_JSON"; then
    echo "ERROR: Failed to fetch releases from ${PIPA_BASE_REPO} (tag: ${PIPA_RELEASE_TAG})." >&2
    echo "Tip: Pass PIPA_BOOT_URL/PIPA_ROOTFS_URL or --boot/--rootfs manually." >&2
    exit 1
  fi

  TAG_NAME="$(jq -r '.tag_name // "unknown"' "$RELEASE_JSON")"
  echo "==> Found release tag: $TAG_NAME"
  echo "==> Available assets:"
  jq -r '.assets[] | "    - \(.name) (\(.size) bytes)"' "$RELEASE_JSON"

  if [[ -z "$LOCAL_BOOT" && -z "$BOOT_URL" ]]; then
    BOOT_URL="$(jq -r '
      .assets[]
      | select(.name | test("boot.*\\.img(\\.zst|\\.xz|\\.gz)?$"; "i"))
      | .browser_download_url
    ' "$RELEASE_JSON" | head -n1)"
  fi

  if [[ -z "$LOCAL_ROOTFS" && -z "$ROOTFS_URL" ]]; then
    ROOTFS_URL="$(jq -r '
      .assets[]
      | select(.name | test("rootfs.*\\.img(\\.zst|\\.xz|\\.gz)?$"; "i"))
      | .browser_download_url
    ' "$RELEASE_JSON" | head -n1)"
    # Fallback to base image if no standalone rootfs asset exists
    if [[ -z "$ROOTFS_URL" || "$ROOTFS_URL" == "null" ]]; then
      ROOTFS_URL="$(jq -r '
        .assets[]
        | select(.name | test("base.*\\.img(\\.zst|\\.xz|\\.gz)?$"; "i"))
        | .browser_download_url
      ' "$RELEASE_JSON" | head -n1)"
    fi
  fi
fi

if [[ -z "$LOCAL_BOOT" ]]; then
  if [[ -z "$BOOT_URL" || "$BOOT_URL" == "null" ]]; then
    echo "ERROR: Could not locate a boot.img asset in ${PIPA_BASE_REPO}." >&2
    exit 1
  fi
  BOOT_DL="$WORK_DIR/base/$(basename "${BOOT_URL%%\?*}")"
  download_file "$BOOT_URL" "$BOOT_DL"
  decompress_to "$BOOT_DL" "$WORK_DIR/base/boot.img"
fi

if [[ -z "$LOCAL_ROOTFS" ]]; then
  if [[ -z "$ROOTFS_URL" || "$ROOTFS_URL" == "null" ]]; then
    echo "ERROR: Could not locate a rootfs image asset in ${PIPA_BASE_REPO}." >&2
    exit 1
  fi
  ROOTFS_DL="$WORK_DIR/base/$(basename "${ROOTFS_URL%%\?*}")"
  download_file "$ROOTFS_URL" "$ROOTFS_DL"
  decompress_to "$ROOTFS_DL" "$WORK_DIR/base/rootfs.img"
fi

# Verify rootfs is a raw ext4 filesystem image (not a GPT disk image)
if command -v file >/dev/null 2>&1; then
  ROOTFS_TYPE="$(file -b "$WORK_DIR/base/rootfs.img")"
  echo "==> rootfs.img type: $ROOTFS_TYPE"
  if [[ "$ROOTFS_TYPE" != *"ext4"* && "$ROOTFS_TYPE" != *"ext3"* && "$ROOTFS_TYPE" != *"ext2"* ]]; then
    echo "WARNING: rootfs.img does not appear to be a raw ext filesystem image." >&2
    echo "         If you downloaded a full GPT disk image (base.img), extract its root partition first." >&2
  fi
fi

# Verify sizes
ls -lh "$WORK_DIR/base/boot.img" "$WORK_DIR/base/rootfs.img"
echo "==> Base fetch complete."
