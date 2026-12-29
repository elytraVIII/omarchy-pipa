#!/usr/bin/env bash
set -euo pipefail

# Customizes a raw Arch Linux ARM ext4 rootfs.img for Xiaomi Pad 6 (pipa)
# with the Omarchy package repo, desktop stack, Hyprland overrides, and services.
#
# Must be run as root (for loop mounting, bind mounts, and chroot).
# On x86_64 hosts, ensure qemu-aarch64-static binfmt is registered first.
#
# Usage:
#   sudo ./scripts/customize-rootfs.sh [--work-dir DIR]
#
# Environment overrides:
#   OMARCHY_CHANNEL    Omarchy repo channel: edge|rc|stable (default: edge)
#   OMARCHY_REPO       Upstream Omarchy git repo (default: https://github.com/omacom/omarchy.git)
#   OMARCHY_REF        Branch or tag to clone into /opt/omarchy (default: master)
#   ROOTFS_EXTRA_SIZE  Extra space to append to rootfs.img before installing (default: 8G)
#   DEFAULT_USER       Non-root user to ensure exists (default: omarchy)
#   DEFAULT_PASSWORD   Initial password for DEFAULT_USER (default: omarchy)
#   AUTO_LOGIN         Set to 1 (default) to auto-login on tty1 and start Hyprland
#   SKIP_OMARCHY_CLONE Set to 1 to skip cloning omacom/omarchy into /opt/omarchy
#   SKIP_PACMAN_UPGRADE Set to 1 to skip full -Syu before package install

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/work}"

OMARCHY_CHANNEL="${OMARCHY_CHANNEL:-edge}"
OMARCHY_REPO="${OMARCHY_REPO:-https://github.com/omacom/omarchy.git}"
OMARCHY_REF="${OMARCHY_REF:-master}"
ROOTFS_EXTRA_SIZE="${ROOTFS_EXTRA_SIZE:-8G}"
DEFAULT_USER="${DEFAULT_USER:-omarchy}"
DEFAULT_PASSWORD="${DEFAULT_PASSWORD:-omarchy}"
AUTO_LOGIN="${AUTO_LOGIN:-1}"
SKIP_OMARCHY_CLONE="${SKIP_OMARCHY_CLONE:-0}"
SKIP_PACMAN_UPGRADE="${SKIP_PACMAN_UPGRADE:-0}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --work-dir)
      WORK_DIR="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ "$EUID" -ne 0 ]]; then
  echo "ERROR: This script must be run as root (try sudo)." >&2
  exit 1
fi

SRC_ROOTFS="$WORK_DIR/base/rootfs.img"
WORK_ROOTFS="$WORK_DIR/omarchy-pipa-rootfs.img"
MNT="$WORK_DIR/mnt"
LOG_DIR="$WORK_DIR/logs"

[[ -f "$SRC_ROOTFS" ]] || { echo "ERROR: Base rootfs not found: $SRC_ROOTFS" >&2; exit 1; }

mkdir -p "$MNT" "$LOG_DIR"

echo "==> Copying base rootfs to working image: $WORK_ROOTFS"
cp --sparse=auto -f "$SRC_ROOTFS" "$WORK_ROOTFS"

echo "==> Expanding working rootfs by +${ROOTFS_EXTRA_SIZE}"
e2fsck -f -y "$WORK_ROOTFS" >/dev/null || true
truncate -s "+${ROOTFS_EXTRA_SIZE}" "$WORK_ROOTFS"
resize2fs "$WORK_ROOTFS"

cleanup() {
  set +e
  echo "==> Cleaning up mounts..."
  for target in "$MNT/dev/pts" "$MNT/dev" "$MNT/proc" "$MNT/sys" "$MNT/run"; do
    if mountpoint -q "$target"; then
      umount -lf "$target"
    fi
  done
  if [[ -f "$MNT/etc/resolv.conf.omarchy-bak" ]]; then
    mv -f "$MNT/etc/resolv.conf.omarchy-bak" "$MNT/etc/resolv.conf"
  elif [[ -f "$MNT/etc/resolv.conf.omarchy-empty" ]]; then
    rm -f "$MNT/etc/resolv.conf" "$MNT/etc/resolv.conf.omarchy-empty"
  fi
  rm -rf "$MNT/tmp/omarchy-pipa"
  if mountpoint -q "$MNT"; then
    umount -lf "$MNT"
  fi
}
trap cleanup EXIT

echo "==> Mounting $WORK_ROOTFS at $MNT"
mount -o loop "$WORK_ROOTFS" "$MNT"

# Ensure bind mounts for functional chroot
mount --bind /proc "$MNT/proc"
mount --bind /sys "$MNT/sys"
mount --bind /dev "$MNT/dev"
mount --bind /dev/pts "$MNT/dev/pts"

# Preserve original resolv.conf and inject host DNS for pacman
if [[ -e "$MNT/etc/resolv.conf" || -L "$MNT/etc/resolv.conf" ]]; then
  mv -f "$MNT/etc/resolv.conf" "$MNT/etc/resolv.conf.omarchy-bak"
else
  touch "$MNT/etc/resolv.conf.omarchy-empty"
fi
cp -L /etc/resolv.conf "$MNT/etc/resolv.conf"

# Copy repo assets into chroot staging area
mkdir -p "$MNT/tmp/omarchy-pipa"
cp -f "$REPO_ROOT/config/pacman-omarchy.conf.snippet" "$MNT/tmp/omarchy-pipa/pacman-omarchy.conf.snippet"
cp -f "$REPO_ROOT/config/pipa-hyprland.conf" "$MNT/tmp/omarchy-pipa/pipa-hyprland.conf"
cp -f "$REPO_ROOT/packages/extra-packages.txt" "$MNT/tmp/omarchy-pipa/extra-packages.txt"

# Copy qemu binary into chroot only on non-aarch64 hosts when available
HOST_ARCH="$(uname -m)"
if [[ "$HOST_ARCH" != "aarch64" && "$HOST_ARCH" != "arm64" ]]; then
  if [[ -x /usr/bin/qemu-aarch64-static ]]; then
    cp -f /usr/bin/qemu-aarch64-static "$MNT/usr/bin/qemu-aarch64-static"
  else
    echo "WARNING: Host arch is $HOST_ARCH and /usr/bin/qemu-aarch64-static was not found." >&2
    echo "         Chroot will fail unless binfmt_misc handles aarch64 transparently." >&2
  fi
fi

# Adjust Omarchy channel in staged snippet
sed -i "s|pkgs.omarchy.org/[^/]*/|pkgs.omarchy.org/${OMARCHY_CHANNEL}/|g" \
  "$MNT/tmp/omarchy-pipa/pacman-omarchy.conf.snippet"

echo "==> Entering aarch64 chroot to install Omarchy (channel: ${OMARCHY_CHANNEL})"
chroot "$MNT" /usr/bin/env \
  OMARCHY_CHANNEL="$OMARCHY_CHANNEL" \
  OMARCHY_REPO="$OMARCHY_REPO" \
  OMARCHY_REF="$OMARCHY_REF" \
  DEFAULT_USER="$DEFAULT_USER" \
  DEFAULT_PASSWORD="$DEFAULT_PASSWORD" \
  AUTO_LOGIN="$AUTO_LOGIN" \
  SKIP_OMARCHY_CLONE="$SKIP_OMARCHY_CLONE" \
  SKIP_PACMAN_UPGRADE="$SKIP_PACMAN_UPGRADE" \
  /bin/bash -euo pipefail -s <<'CHROOT_EOF'
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

echo "[chroot] Architecture: $(uname -m)"

# Initialize pacman keyring
pacman-key --init
if [[ -f /usr/share/pacman/keyrings/archlinuxarm.gpg ]]; then
  pacman-key --populate archlinuxarm
fi

# Trust Omarchy official signing key
OMARCHY_KEY="40DFB630FF42BCFFB047046CF0134EE680CAC571"
if ! pacman-key --list-keys "$OMARCHY_KEY" >/dev/null 2>&1; then
  pacman-key --recv-keys "$OMARCHY_KEY" --keyserver keys.openpgp.org || \
    pacman-key --recv-keys "$OMARCHY_KEY" --keyserver keyserver.ubuntu.com || \
    echo "[chroot] WARNING: Could not fetch Omarchy GPG key from keyservers."
fi
pacman-key --lsign-key "$OMARCHY_KEY" || \
  echo "[chroot] WARNING: Could not locally sign Omarchy GPG key."

# Append [omarchy] repo if not already configured
if ! grep -q '^\[omarchy\]' /etc/pacman.conf; then
  printf '\n' >> /etc/pacman.conf
  cat /tmp/omarchy-pipa/pacman-omarchy.conf.snippet >> /etc/pacman.conf
fi

# Refresh package databases
if [[ "$SKIP_PACMAN_UPGRADE" == "1" ]]; then
  pacman -Sy --noconfirm
else
  pacman -Syu --noconfirm || pacman -Sy --noconfirm
fi

# Try installing omarchy-keyring first if available
if pacman -Si omarchy/omarchy-keyring >/dev/null 2>&1; then
  pacman -S --noconfirm --needed omarchy/omarchy-keyring || true
fi

# Install packages listed in extra-packages.txt gracefully
MISSING_LOG=/tmp/omarchy-pipa/missing-packages.txt
INSTALLED_LOG=/tmp/omarchy-pipa/installed-packages.txt
: > "$MISSING_LOG"
: > "$INSTALLED_LOG"

mapfile -t PKGS < <(sed -e 's/#.*$//' -e '/^[[:space:]]*$/d' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' /tmp/omarchy-pipa/extra-packages.txt)

echo "[chroot] Installing ${#PKGS[@]} requested packages..."
for pkg in "${PKGS[@]}"; do
  if pacman -Si "$pkg" >/dev/null 2>&1; then
    if pacman -S --noconfirm --needed "$pkg"; then
      echo "$pkg" >> "$INSTALLED_LOG"
    else
      echo "[chroot] WARNING: Failed to install $pkg"
      echo "$pkg (install failed)" >> "$MISSING_LOG"
    fi
  else
    echo "[chroot] WARNING: Package not found in repos: $pkg"
    echo "$pkg (not found)" >> "$MISSING_LOG"
  fi
done

# Optionally clone upstream Omarchy repository into /opt/omarchy
if [[ "$SKIP_OMARCHY_CLONE" != "1" ]] && command -v git >/dev/null 2>&1; then
  if [[ ! -d /opt/omarchy/.git ]]; then
    echo "[chroot] Cloning ${OMARCHY_REPO} (${OMARCHY_REF}) -> /opt/omarchy"
    git clone --depth 1 --branch "$OMARCHY_REF" "$OMARCHY_REPO" /opt/omarchy || \
      git clone --depth 1 "$OMARCHY_REPO" /opt/omarchy || \
      echo "[chroot] WARNING: Failed to clone Omarchy repo."
  fi
fi

# Create default user if missing
if ! id -u "$DEFAULT_USER" >/dev/null 2>&1; then
  echo "[chroot] Creating user: $DEFAULT_USER"
  useradd -m -G wheel,video,audio,input,render,seat -s /bin/bash "$DEFAULT_USER" || \
    useradd -m -G wheel,video,audio,input -s /bin/bash "$DEFAULT_USER"
  echo "${DEFAULT_USER}:${DEFAULT_PASSWORD}" | chpasswd
fi

# Enable sudo for wheel group
if [[ -d /etc/sudoers.d ]]; then
  echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/10-wheel
  chmod 0440 /etc/sudoers.d/10-wheel
fi

# Install Xiaomi Pad 6 Hyprland overrides into /etc/skel and DEFAULT_USER
install -D -m 0644 /tmp/omarchy-pipa/pipa-hyprland.conf /etc/skel/.config/hypr/pipa-hyprland.conf
if [[ ! -f /etc/skel/.config/hypr/hyprland.conf ]]; then
  cat > /etc/skel/.config/hypr/hyprland.conf <<'HYPR_EOF'
# Entry Hyprland config for Omarchy on Xiaomi Pad 6 (pipa)
source = ~/.config/hypr/pipa-hyprland.conf

# Launch terminal and bar
exec-once = waybar
exec-once = mako
bind = SUPER, Return, exec, alacritty
bind = SUPER, Space, exec, wofi --show drun
bind = SUPER, W, killactive
bind = SUPER SHIFT, E, exit
HYPR_EOF
fi

USER_HOME="$(getent passwd "$DEFAULT_USER" | cut -d: -f6)"
if [[ -n "$USER_HOME" && -d "$USER_HOME" ]]; then
  mkdir -p "$USER_HOME/.config/hypr"
  cp -f /tmp/omarchy-pipa/pipa-hyprland.conf "$USER_HOME/.config/hypr/pipa-hyprland.conf"
  if [[ ! -f "$USER_HOME/.config/hypr/hyprland.conf" ]]; then
    cp -f /etc/skel/.config/hypr/hyprland.conf "$USER_HOME/.config/hypr/hyprland.conf"
  fi
  chown -R "${DEFAULT_USER}:${DEFAULT_USER}" "$USER_HOME/.config"

  # Configure tty1 auto-login and auto-start Hyprland when enabled
  if [[ "$AUTO_LOGIN" == "1" ]]; then
    echo "[chroot] Enabling tty1 auto-login and Hyprland autostart for ${DEFAULT_USER}"
    mkdir -p /etc/systemd/system/getty@tty1.service.d
    cat > /etc/systemd/system/getty@tty1.service.d/autologin.conf <<AUTOLOGIN_EOF
[Service]
ExecStart=
ExecStart=-/sbin/agetty -o '-p -f -- \\u' --noclear --autologin ${DEFAULT_USER} - \$TERM
AUTOLOGIN_EOF

    if [[ ! -f "$USER_HOME/.bash_profile" ]]; then
      touch "$USER_HOME/.bash_profile"
    fi
    if ! grep -q 'omarchy-pipa auto-start Hyprland' "$USER_HOME/.bash_profile"; then
      cat >> "$USER_HOME/.bash_profile" <<'PROFILE_EOF'

# omarchy-pipa auto-start Hyprland on tty1
if [[ -z "${WAYLAND_DISPLAY:-}" && -z "${DISPLAY:-}" && "$(tty)" == "/dev/tty1" ]] && command -v Hyprland >/dev/null 2>&1; then
  exec Hyprland
fi
PROFILE_EOF
    fi
    chown "${DEFAULT_USER}:${DEFAULT_USER}" "$USER_HOME/.bash_profile"
  fi
fi

# Set hostname
echo "omarchy-pipa" > /etc/hostname

# Enable core services when unit files exist
for svc in NetworkManager.service bluetooth.service iio-sensor-proxy.service seatd.service; do
  if [[ -f "/usr/lib/systemd/system/${svc}" || -f "/etc/systemd/system/${svc}" ]]; then
    systemctl enable "$svc" || true
  fi
done

# Record full installed package manifest
pacman -Q > /tmp/omarchy-pipa/pacman-Q.txt || true

# Clean package cache to keep final image compact
pacman -Scc --noconfirm >/dev/null 2>&1 || true
CHROOT_EOF

# Export logs before cleanup removes /tmp/omarchy-pipa
for f in missing-packages.txt installed-packages.txt pacman-Q.txt; do
  if [[ -f "$MNT/tmp/omarchy-pipa/$f" ]]; then
    cp -f "$MNT/tmp/omarchy-pipa/$f" "$LOG_DIR/$f"
  fi
done

# Remove qemu binary if we copied it in
if [[ "$HOST_ARCH" != "aarch64" && "$HOST_ARCH" != "arm64" && -f "$MNT/usr/bin/qemu-aarch64-static" ]]; then
  rm -f "$MNT/usr/bin/qemu-aarch64-static"
fi

echo "==> Customization complete."
if [[ -s "$LOG_DIR/missing-packages.txt" ]]; then
  echo "==> Packages skipped (see $LOG_DIR/missing-packages.txt):"
  sed 's/^/    /' "$LOG_DIR/missing-packages.txt"
fi
