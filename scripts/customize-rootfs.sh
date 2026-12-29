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
#   OMARCHY_REF        Branch or tag to clone into /opt/omarchy (default: quattro)
#   ROOTFS_EXTRA_SIZE  Extra space to append to rootfs.img before installing (default: 14G)
#   DEFAULT_USER       Non-root user to ensure exists (default: omarchy)
#   DEFAULT_PASSWORD   Initial password for DEFAULT_USER (default: omarchy)
#   AUTO_LOGIN         Set to 1 (default) to auto-login on tty1 and start Hyprland
#   ROOTFS_FS          Target root filesystem: btrfs (default) or ext4
#   SKIP_OMARCHY_CLONE Set to 1 to skip cloning omacom/omarchy into /opt/omarchy
#   SKIP_PACMAN_UPGRADE Set to 1 to skip full -Syu before package install

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/work}"

OMARCHY_CHANNEL="${OMARCHY_CHANNEL:-edge}"
OMARCHY_REPO="${OMARCHY_REPO:-https://github.com/omacom/omarchy.git}"
OMARCHY_REF="${OMARCHY_REF:-quattro}"
ROOTFS_EXTRA_SIZE="${ROOTFS_EXTRA_SIZE:-14G}"
DEFAULT_USER="${DEFAULT_USER:-omarchy}"
DEFAULT_PASSWORD="${DEFAULT_PASSWORD:-omarchy}"
AUTO_LOGIN="${AUTO_LOGIN:-1}"
ROOTFS_FS="${ROOTFS_FS:-btrfs}"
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
  echo "==> Syncing and cleaning up mounts..."
  sync
  for target in "$MNT/dev/pts" "$MNT/dev" "$MNT/proc" "$MNT/sys" "$MNT/run"; do
    if mountpoint -q "$target"; then
      umount "$target" || umount -lf "$target"
    fi
  done
  if [[ -f "$MNT/etc/resolv.conf.omarchy-bak" ]]; then
    mv -f "$MNT/etc/resolv.conf.omarchy-bak" "$MNT/etc/resolv.conf"
  elif [[ -f "$MNT/etc/resolv.conf.omarchy-empty" ]]; then
    rm -f "$MNT/etc/resolv.conf" "$MNT/etc/resolv.conf.omarchy-empty"
  fi
  rm -rf "$MNT/tmp/omarchy-pipa"
  sync
  if [[ -n "${BTRFS_MNT:-}" ]] && mountpoint -q "$BTRFS_MNT"; then
    umount "$BTRFS_MNT" || umount -lf "$BTRFS_MNT"
  fi
  if mountpoint -q "$MNT"; then
    for attempt in 1 2 3 4 5; do
      if umount "$MNT"; then
        break
      fi
      sleep 1
      sync
    done
    if mountpoint -q "$MNT"; then
      echo "WARNING: Clean umount failed after 5 attempts; falling back to lazy umount." >&2
      umount -lf "$MNT"
    fi
  fi
  sync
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
cp -f "$REPO_ROOT/scripts/patch-osk-inset.py" "$MNT/tmp/omarchy-pipa/patch-osk-inset.py"
cp -f "$REPO_ROOT/config/pacman-hooks/90-omarchy-osk-inset.hook" "$MNT/tmp/omarchy-pipa/90-omarchy-osk-inset.hook"
cp -f "$REPO_ROOT/config/pacman-hooks/90-pipa-quiet-splash.hook" "$MNT/tmp/omarchy-pipa/90-pipa-quiet-splash.hook"
if [[ -d "$REPO_ROOT/config/omarchy-plugins/pipa.osk" ]]; then
  cp -a "$REPO_ROOT/config/omarchy-plugins/pipa.osk" "$MNT/tmp/omarchy-pipa/pipa.osk"
fi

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

# Add [omarchy] repo ahead of [core]/[extra] so Omarchy packages (e.g.
# quickshell) take precedence over Arch's older copies, while keeping
# [pipa-alarm] first for device-specific kernel/mesa packages.
if ! grep -q '^\[omarchy\]' /etc/pacman.conf; then
  python3 - <<'PACMAN_PY'
from pathlib import Path
conf = Path("/etc/pacman.conf")
snippet = Path("/tmp/omarchy-pipa/pacman-omarchy.conf.snippet").read_text().strip() + "\n\n"
text = conf.read_text()
for anchor in ("\n[core]\n", "\n[extra]\n"):
    idx = text.find(anchor)
    if idx != -1:
        conf.write_text(text[:idx + 1] + snippet + text[idx + 1:])
        break
else:
    conf.write_text(text.rstrip("\n") + "\n\n" + snippet)
PACMAN_PY
fi

# Disable pacman's alpm/Landlock download sandbox on linux-pipa (matches PKGBUILDs-pipa)
sed -i 's/^DownloadUser = alpm/#DownloadUser = alpm/' /etc/pacman.conf
if ! grep -q '^DisableSandbox' /etc/pacman.conf; then
  sed -i '/^\[options\]/a DisableSandbox' /etc/pacman.conf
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

# Clone upstream Omarchy repository first so we install its exact default package lists
if [[ "$SKIP_OMARCHY_CLONE" != "1" ]]; then
  if ! command -v git >/dev/null 2>&1; then
    pacman -S --noconfirm --needed git
  fi
  if [[ ! -d /opt/omarchy/.git ]]; then
    echo "[chroot] Cloning ${OMARCHY_REPO} (${OMARCHY_REF}) -> /opt/omarchy"
    git clone --depth 1 --branch "$OMARCHY_REF" "$OMARCHY_REPO" /opt/omarchy || \
      git clone --depth 1 "$OMARCHY_REPO" /opt/omarchy || \
      echo "[chroot] WARNING: Failed to clone Omarchy repo."
  fi
fi

# Build package list from upstream Omarchy defaults + pipa hardware additions
MISSING_LOG=/tmp/omarchy-pipa/missing-packages.txt
INSTALLED_LOG=/tmp/omarchy-pipa/installed-packages.txt
: > "$MISSING_LOG"
: > "$INSTALLED_LOG"

strip_pkgs() {
  sed -e 's/#.*$//' -e '/^[[:space:]]*$/d' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$1"
}

declare -A EXCLUDED=()
if [[ -f /opt/omarchy/install/omarchy-x86_64-only.packages ]]; then
  while IFS= read -r p; do
    EXCLUDED["$p"]=1
  done < <(strip_pkgs /opt/omarchy/install/omarchy-x86_64-only.packages)
fi

# Resolve known Arch/pipa-alarm package name aliases and conflicts so batch pacman succeeds cleanly
declare -A PKG_ALIASES=(
  ["nvim"]="neovim"
)
# Skip vi when ex-vi-compat is already installed in base rootfs
if pacman -Q ex-vi-compat >/dev/null 2>&1; then
  EXCLUDED["vi"]=1
fi
# Skip stock vulkan-freedreno when pipa-tuned mesa-pipa is installed
if pacman -Q mesa-pipa >/dev/null 2>&1; then
  EXCLUDED["vulkan-freedreno"]=1
fi

# Remove full ttf-jetbrains-mono-nerd if present so omarchy's hard dep
# ttf-jetbrains-mono-nerd-basic installs cleanly without conflict.
if pacman -Q ttf-jetbrains-mono-nerd >/dev/null 2>&1; then
  pacman -Rdd --noconfirm ttf-jetbrains-mono-nerd || true
fi

declare -A SEEN=()
PKGS=()
add_pkgs_from_file() {
  local file="$1"
  [[ -f "$file" ]] || return 0
  echo "[chroot] Reading package list: $file"
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    [[ -n "${PKG_ALIASES[$p]:-}" ]] && p="${PKG_ALIASES[$p]}"
    [[ -n "${EXCLUDED[$p]:-}" ]] && continue
    if [[ -z "${SEEN[$p]:-}" ]]; then
      SEEN["$p"]=1
      PKGS+=("$p")
    fi
  done < <(strip_pkgs "$file")
}

add_pkgs_from_file /opt/omarchy/install/omarchy-base.packages
add_pkgs_from_file /opt/omarchy/install/omarchy-aarch64.packages
add_pkgs_from_file /tmp/omarchy-pipa/extra-packages.txt

# Filter to packages present in configured repos (fast lookup via pacman -Ssq / -Si)
AVAILABLE_PKGS=()
echo "[chroot] Resolving ${#PKGS[@]} requested packages against configured repos..."
for pkg in "${PKGS[@]}"; do
  if pacman -Si "$pkg" >/dev/null 2>&1; then
    AVAILABLE_PKGS+=("$pkg")
  else
    echo "[chroot] WARNING: Package not found in repos: $pkg"
    echo "$pkg (not found)" >> "$MISSING_LOG"
  fi
done

echo "[chroot] Installing ${#AVAILABLE_PKGS[@]} available packages (batch first, per-package fallback)..."
if [[ "${#AVAILABLE_PKGS[@]}" -gt 0 ]]; then
  if pacman -S --noconfirm --needed "${AVAILABLE_PKGS[@]}"; then
    printf '%s\n' "${AVAILABLE_PKGS[@]}" >> "$INSTALLED_LOG"
  else
    echo "[chroot] WARNING: Batch install encountered an error; retrying per package..."
    for pkg in "${AVAILABLE_PKGS[@]}"; do
      if pacman -S --noconfirm --needed "$pkg"; then
        echo "$pkg" >> "$INSTALLED_LOG"
      else
        echo "[chroot] WARNING: Failed to install $pkg"
        echo "$pkg (install failed)" >> "$MISSING_LOG"
      fi
    done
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

# Wire up upstream Omarchy environment, user configs, and default theme
OMARCHY_DIR="/usr/share/omarchy"
if [[ ! -d "$OMARCHY_DIR/default/hypr" && -d /opt/omarchy/default/hypr ]]; then
  OMARCHY_DIR="/opt/omarchy"
fi

cat > /etc/profile.d/omarchy.sh <<OMARCHY_ENV_EOF
export OMARCHY_PATH="${OMARCHY_DIR}"
export PATH="${OMARCHY_DIR}/bin:\$PATH"
OMARCHY_ENV_EOF
chmod 0644 /etc/profile.d/omarchy.sh
if ! grep -q '^OMARCHY_PATH=' /etc/environment 2>/dev/null; then
  echo "OMARCHY_PATH=${OMARCHY_DIR}" >> /etc/environment
fi

# Seed real upstream Omarchy config tree into /etc/skel/.config and DEFAULT_USER
if [[ -d "${OMARCHY_DIR}/config" ]]; then
  echo "[chroot] Seeding upstream Omarchy config from ${OMARCHY_DIR}/config"
  mkdir -p /etc/skel/.config
  cp -a "${OMARCHY_DIR}/config/." /etc/skel/.config/
fi
# Keep pipa-hyprland.conf as reference without overriding Omarchy's hyprland.lua
install -D -m 0644 /tmp/omarchy-pipa/pipa-hyprland.conf /etc/skel/.config/hypr/pipa-hyprland.conf
rm -f /etc/skel/.config/hypr/hyprland.conf

USER_HOME="$(getent passwd "$DEFAULT_USER" | cut -d: -f6)"
if [[ -n "$USER_HOME" && -d "$USER_HOME" ]]; then
  mkdir -p "$USER_HOME/.config"
  if [[ -d "${OMARCHY_DIR}/config" ]]; then
    cp -a "${OMARCHY_DIR}/config/." "$USER_HOME/.config/"
  fi
  install -D -m 0644 /tmp/omarchy-pipa/pipa-hyprland.conf "$USER_HOME/.config/hypr/pipa-hyprland.conf"
  rm -f "$USER_HOME/.config/hypr/hyprland.conf"
  # Match touch and stylus orientation to DSI-1 (transform = 3 / 270 deg, camera up)
  if [[ -f "$USER_HOME/.config/hypr/input.lua" ]] && ! grep -q "pipa touch orientation" "$USER_HOME/.config/hypr/input.lua"; then
    cat >> "$USER_HOME/.config/hypr/input.lua" <<'INPUT_LUA_EOF'

-- pipa touch orientation (match DSI-1 transform = 3 / 270 deg)
hl.config({
  input = {
    touchdevice = {
      transform = 3,
      output = "DSI-1",
    },
    tablet = {
      transform = 3,
      output = "DSI-1",
    },
  },
})
INPUT_LUA_EOF
  fi
  # Never flash Hyprland's default logo/wallpaper between Plymouth and omarchy-shell.
  if [[ -f "$USER_HOME/.config/hypr/looknfeel.lua" ]] && ! grep -q "force_default_wallpaper" "$USER_HOME/.config/hypr/looknfeel.lua"; then
    cat >> "$USER_HOME/.config/hypr/looknfeel.lua" <<'LOOKNFEEL_LUA_EOF'

-- Never flash Hyprland's default logo/wallpaper between Plymouth and omarchy-shell.
hl.config({
  misc = {
    disable_hyprland_logo = true,
    disable_splash_rendering = true,
    force_default_wallpaper = 0,
    background_color = "rgb(000000)",
  },
})
LOOKNFEEL_LUA_EOF
  fi
  if [[ -f /etc/skel/.config/hypr/looknfeel.lua ]] && ! grep -q "force_default_wallpaper" /etc/skel/.config/hypr/looknfeel.lua; then
    cat >> /etc/skel/.config/hypr/looknfeel.lua <<'LOOKNFEEL_LUA_EOF'

-- Never flash Hyprland's default logo/wallpaper between Plymouth and omarchy-shell.
hl.config({
  misc = {
    disable_hyprland_logo = true,
    disable_splash_rendering = true,
    force_default_wallpaper = 0,
    background_color = "rgb(000000)",
  },
})
LOOKNFEEL_LUA_EOF
  fi
  chown -R "${DEFAULT_USER}:${DEFAULT_USER}" "$USER_HOME/.config"
  # Seed Omarchy migration markers so a fresh install does not replay 400+ old upgrade scripts
  if [[ -d /etc/skel/.local/state/omarchy/migrations ]]; then
    mkdir -p "$USER_HOME/.local/state/omarchy/migrations"
    cp -n /etc/skel/.local/state/omarchy/migrations/* "$USER_HOME/.local/state/omarchy/migrations/" || true
    chown -R "${DEFAULT_USER}:${DEFAULT_USER}" "$USER_HOME/.local"
  fi
  # Let DEFAULT_USER run git/updates inside /opt/omarchy without dubious-ownership errors
  if [[ -d /opt/omarchy/.git ]]; then
    chown -R "${DEFAULT_USER}:${DEFAULT_USER}" /opt/omarchy
  fi

  # Seed Omarchy default theme headlessly (same script Omarchy's ISO runs)
  if [[ -f "${OMARCHY_DIR}/install/user/theme.sh" ]]; then
    echo "[chroot] Seeding Omarchy default theme for ${DEFAULT_USER}"
    su - "$DEFAULT_USER" -c "HOME='${USER_HOME}' OMARCHY_PATH='${OMARCHY_DIR}' PATH='${OMARCHY_DIR}/bin:/usr/local/bin:/usr/bin:/bin' OMARCHY_SETUP_CONTEXT=iso-chroot bash '${OMARCHY_DIR}/install/user/theme.sh'" || \
      echo "[chroot] WARNING: Omarchy headless theme seeding exited non-zero; user can run it on first boot."
  fi

  # Configure Omarchy Quickshell lock screen PAM authentication
  if [[ -x /usr/bin/omarchy-apply-lock ]]; then
    echo "[chroot] Configuring Omarchy lock screen PAM for ${DEFAULT_USER}"
    OMARCHY_PATH="${OMARCHY_DIR}" OMARCHY_INSTALL_USER="${DEFAULT_USER}" /usr/bin/omarchy-apply-lock || \
      echo "[chroot] WARNING: omarchy-apply-lock exited non-zero; run sudo omarchy-apply-lock after boot."
  fi

  # Configure direct GUI auto-login via greetd (preferred) or tty1 fallback
  if [[ "$AUTO_LOGIN" == "1" ]]; then
    if [[ -f /usr/lib/systemd/system/greetd.service || -f /etc/systemd/system/greetd.service ]]; then
      if [[ -x /usr/bin/omarchy-system-login ]]; then
        echo "[chroot] Enabling greetd auto-login + Omarchy splash greeter via omarchy-system-login for ${DEFAULT_USER}"
        /usr/bin/omarchy-system-login "${DEFAULT_USER}" --autologin
      else
        echo "[chroot] Enabling greetd direct auto-login into /usr/bin/start-hyprland for ${DEFAULT_USER}"
        mkdir -p /etc/greetd
        cat > /etc/greetd/config.toml <<GREETD_EOF
[terminal]
vt = 1

[default_session]
command = "agreety --cmd /usr/bin/start-hyprland"
user = "greeter"

[initial_session]
command = "/usr/bin/start-hyprland"
user = "${DEFAULT_USER}"
GREETD_EOF
      fi
      systemctl enable greetd.service || true
      systemctl set-default graphical.target || true
      # Remove getty@tty1 autologin override so it does not compete with greetd
      rm -f /etc/systemd/system/getty@tty1.service.d/autologin.conf
    else
      echo "[chroot] greetd not found; falling back to tty1 auto-login and Hyprland autostart for ${DEFAULT_USER}"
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
if [[ -z "${WAYLAND_DISPLAY:-}" && -z "${DISPLAY:-}" && "$(tty)" == "/dev/tty1" ]] && command -v start-hyprland >/dev/null 2>&1; then
  exec /usr/bin/start-hyprland
fi
PROFILE_EOF
      fi
      chown "${DEFAULT_USER}:${DEFAULT_USER}" "$USER_HOME/.bash_profile"
    fi
  fi
fi

# Set hostname and UTF-8 locale (required by foot and Omarchy UI)
echo "omarchy-pipa" > /etc/hostname

# Retain Plymouth splash frame until Hyprland takes over DRM
mkdir -p /etc/systemd/system/plymouth-quit.service.d
cat > /etc/systemd/system/plymouth-quit.service.d/10-retain-splash.conf <<'RETAIN_EOF'
[Service]
ExecStart=
ExecStart=-/usr/bin/plymouth quit --retain-splash
RETAIN_EOF

# Enable graphical Omarchy Plymouth boot splash instead of boot logs
mkdir -p /etc/mkinitcpio.conf.d
cat > /etc/mkinitcpio.conf.d/zz-pipa-splash.conf <<'SPLASH_EOF'
# Ensure plymouth splash hook stays present after pipa.conf overrides HOOKS.
if [[ " ${HOOKS[*]:-} " != *" plymouth "* ]]; then
  _new_hooks=()
  for _h in "${HOOKS[@]}"; do
    _new_hooks+=("$_h")
    if [[ "$_h" == "keyboard" ]]; then
      _new_hooks+=(plymouth)
    fi
  done
  HOOKS=("${_new_hooks[@]}")
  unset _new_hooks _h
fi
SPLASH_EOF
if [[ -f /tmp/omarchy-pipa/90-pipa-quiet-splash.hook ]]; then
  install -D -m 0644 /tmp/omarchy-pipa/90-pipa-quiet-splash.hook /etc/pacman.d/hooks/90-pipa-quiet-splash.hook
fi
if [[ -f /boot/cmdline.txt ]]; then
  sed -i -E 's/(^| )noquiet( |$)/ /g; s/(^| )loglevel=[0-9]+( |$)/ /g; s/(^| )earlycon=[^ ]+( |$)/ /g; s/(^| )keep_bootcon( |$)/ /g; s/(^| )quiet( |$)/ /g; s/(^| )splash( |$)/ /g; s/(^| )rd\.udev\.log_level=[0-9]+( |$)/ /g; s/(^| )vt\.global_cursor_default=[0-9]+( |$)/ /g; s/  +/ /g; s/^ //; s/ $//' /boot/cmdline.txt
  printf 'quiet splash loglevel=0 rd.udev.log_level=0 vt.global_cursor_default=0 %s\n' "$(cat /boot/cmdline.txt)" > /boot/cmdline.txt.tmp
  mv /boot/cmdline.txt.tmp /boot/cmdline.txt
fi
if [[ -f /etc/locale.gen ]]; then
  sed -i 's/^# *en_US\.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
  locale-gen || true
fi
echo "LANG=en_US.UTF-8" > /etc/locale.conf
if ! grep -q '^LANG=' /etc/environment 2>/dev/null; then
  echo "LANG=en_US.UTF-8" >> /etc/environment
fi
# Seed Omarchy screensaver branding text from logo.txt so it shows the full logo
if [[ -f "${OMARCHY_DIR}/logo.txt" ]]; then
  mkdir -p /etc/skel/.config/omarchy/branding
  cp -f "${OMARCHY_DIR}/logo.txt" /etc/skel/.config/omarchy/branding/screensaver.txt
  if [[ -n "$USER_HOME" && -d "$USER_HOME" ]]; then
    mkdir -p "$USER_HOME/.config/omarchy/branding"
    cp -f "${OMARCHY_DIR}/logo.txt" "$USER_HOME/.config/omarchy/branding/screensaver.txt"
    chown -R "${DEFAULT_USER}:${DEFAULT_USER}" "$USER_HOME/.config/omarchy/branding"
  fi
fi

# Build and install wvkbd (wvkbd-mobintl) Wayland touch keyboard + toggle helper
if ! command -v wvkbd-mobintl >/dev/null 2>&1; then
  echo "[chroot] Building wvkbd-mobintl touch keyboard..."
  pacman -S --noconfirm --needed base-devel wayland pango cairo fontconfig libxkbcommon scdoc git || true
  if git clone --depth 1 https://github.com/jjsullivan5196/wvkbd.git /tmp/wvkbd-build; then
    (
      cd /tmp/wvkbd-build
      # Add F1-F12 + Del row to the top of the landscape layout (13 units wide)
      python3 - <<'PY_EOF' || true
p = "layout.mobintl.h"
s = open(p).read()
marker = "static struct key keys_landscape[] = {\n"
fn_row = """  {"F1", "F1", 1.0, Code, KEY_F1, .scheme = 1},
  {"F2", "F2", 1.0, Code, KEY_F2, .scheme = 1},
  {"F3", "F3", 1.0, Code, KEY_F3, .scheme = 1},
  {"F4", "F4", 1.0, Code, KEY_F4, .scheme = 1},
  {"F5", "F5", 1.0, Code, KEY_F5, .scheme = 1},
  {"F6", "F6", 1.0, Code, KEY_F6, .scheme = 1},
  {"F7", "F7", 1.0, Code, KEY_F7, .scheme = 1},
  {"F8", "F8", 1.0, Code, KEY_F8, .scheme = 1},
  {"F9", "F9", 1.0, Code, KEY_F9, .scheme = 1},
  {"F10", "F10", 1.0, Code, KEY_F10, .scheme = 1},
  {"F11", "F11", 1.0, Code, KEY_F11, .scheme = 1},
  {"F12", "F12", 1.0, Code, KEY_F12, .scheme = 1},
  {"Del", "Del", 1.0, Code, KEY_DELETE, .scheme = 1},
  {"", "", 0.0, EndRow},
"""
if marker in s and "KEY_F1" not in s:
    open(p, "w").write(s.replace(marker, marker + fn_row, 1))
PY_EOF
      make -j"$(nproc)" && make install
    ) || echo "[chroot] WARNING: wvkbd build failed."
    rm -rf /tmp/wvkbd-build
  fi
fi
if command -v wvkbd-mobintl >/dev/null 2>&1; then
  cat > /usr/local/bin/pipa-osk-toggle <<'OSK_EOF'
#!/bin/sh
if pkill -x wvkbd-mobintl 2>/dev/null; then
  exit 0
fi
exec wvkbd-mobintl -L 340 -H 320
OSK_EOF
  chmod 0755 /usr/local/bin/pipa-osk-toggle
  cat > /usr/share/applications/pipa-osk.desktop <<'DESK_EOF'
[Desktop Entry]
Name=On-Screen Keyboard
Comment=Toggle wvkbd touch keyboard
Exec=/usr/local/bin/pipa-osk-toggle
Icon=input-keyboard
Terminal=false
Type=Application
Categories=Utility;Accessibility;
DESK_EOF
  # Install and enable the pipa.osk Omarchy top-bar widget plugin
  if [[ -d /tmp/omarchy-pipa/pipa.osk ]]; then
    mkdir -p /etc/skel/.config/omarchy/plugins "$USER_HOME/.config/omarchy/plugins"
    cp -a /tmp/omarchy-pipa/pipa.osk /etc/skel/.config/omarchy/plugins/
    cp -a /tmp/omarchy-pipa/pipa.osk "$USER_HOME/.config/omarchy/plugins/"
    for cfg in /etc/skel/.config/omarchy/shell.json "$USER_HOME/.config/omarchy/shell.json"; do
      if [[ -f "$cfg" ]] && command -v jq >/dev/null 2>&1; then
        jq 'if (.bar.layout.right | map(.id) | index("pipa.osk")) == null then .bar.layout.right |= [{"id":"pipa.osk"}] + . else . end' "$cfg" > "${cfg}.tmp" && mv -f "${cfg}.tmp" "$cfg"
      fi
    done
    chown -R "${DEFAULT_USER}:${DEFAULT_USER}" "$USER_HOME/.config/omarchy"
  fi
  if [[ -f /tmp/omarchy-pipa/patch-osk-inset.py ]]; then
    install -D -m 0755 /tmp/omarchy-pipa/patch-osk-inset.py /usr/local/lib/omarchy-osk/patch-osk-inset.py
    if [[ -f /tmp/omarchy-pipa/90-omarchy-osk-inset.hook ]]; then
      install -D -m 0644 /tmp/omarchy-pipa/90-omarchy-osk-inset.hook /etc/pacman.d/hooks/90-omarchy-osk-inset.hook
    fi
    if [[ -d "${OMARCHY_DIR}/shell" ]]; then
      /usr/bin/python3 /usr/local/lib/omarchy-osk/patch-osk-inset.py "${OMARCHY_DIR}/shell" || true
    fi
  fi
fi

# Add one-shot first-boot service to expand rootfs to fill partition (btrfs or ext4)
cat > /etc/systemd/system/omarchy-resize-rootfs.service <<'RESIZE_EOF'
[Unit]
Description=Expand root filesystem to fill partition
DefaultDependencies=no
After=systemd-remount-fs.service
Before=local-fs.target
ConditionPathExists=!/var/lib/omarchy-rootfs-resized

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'SRC=$(findmnt -n -o SOURCE /); FSTYPE=$(findmnt -n -o FSTYPE /); if [ "$FSTYPE" = "btrfs" ]; then /usr/bin/btrfs filesystem resize max /; elif [ -b "$SRC" ]; then /usr/bin/resize2fs "$SRC"; fi && mkdir -p /var/lib && touch /var/lib/omarchy-rootfs-resized'
RemainAfterExit=yes

[Install]
WantedBy=local-fs.target
RESIZE_EOF
systemctl enable omarchy-resize-rootfs.service || true

# Enable core services when unit files exist
for svc in NetworkManager.service bluetooth.service iio-sensor-proxy.service seatd.service; do
  if [[ -f "/usr/lib/systemd/system/${svc}" || -f "/etc/systemd/system/${svc}" ]]; then
    systemctl enable "$svc" || true
  fi
done
# Enable PipeWire PulseAudio socket globally so PulseAudio/Omarchy audio apps work on first login
systemctl --global enable pipewire-pulse.socket pipewire.socket wireplumber.service || true
# Allow input group access to /dev/uinput for ydotool/omarchy-osk real evdev shortcuts
if command -v ydotoold >/dev/null 2>&1; then
  echo 'KERNEL=="uinput", GROUP="input", MODE="0660", OPTIONS+="static_node=uinput"' > /etc/udev/rules.d/80-uinput.rules
  mkdir -p /etc/skel/.config/systemd/user "$USER_HOME/.config/systemd/user"
  cat > /etc/skel/.config/systemd/user/ydotoold.service <<'YDO_EOF'
[Unit]
Description=ydotool daemon for omarchy-osk
After=graphical-session.target

[Service]
ExecStart=/usr/bin/ydotoold --socket-path=%t/.ydotool_socket --socket-perm=0600
Restart=on-failure

[Install]
WantedBy=default.target
YDO_EOF
  cp -f /etc/skel/.config/systemd/user/ydotoold.service "$USER_HOME/.config/systemd/user/ydotoold.service"
  chown -R "${DEFAULT_USER}:${DEFAULT_USER}" "$USER_HOME/.config/systemd"
  systemctl --global enable ydotoold.service || true
fi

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

# Optionally pack customized rootfs into a fresh Btrfs image (LABEL=arch_rootfs)
# using top-level default subvolume so pipa-alarm boot.img mounts it directly.
if [[ "$ROOTFS_FS" == "btrfs" ]]; then
  command -v mkfs.btrfs >/dev/null 2>&1 || { echo "ERROR: mkfs.btrfs not found (install btrfs-progs)." >&2; exit 1; }
  command -v rsync >/dev/null 2>&1 || { echo "ERROR: rsync not found." >&2; exit 1; }

  echo "==> Creating compressed Btrfs rootfs image (LABEL=arch_rootfs)..."
  BTRFS_IMG="$WORK_DIR/omarchy-pipa-rootfs.btrfs.img"
  BTRFS_MNT="$WORK_DIR/mnt-btrfs"
  USED_KB="$(du -skx "$MNT" | awk '{print $1}')"
  # Add ~25% headroom (minimum +2 GiB) for Btrfs metadata and first boot
  ALLOC_KB=$(( USED_KB + USED_KB / 4 + 2097152 ))
  rm -f "$BTRFS_IMG"
  mkdir -p "$BTRFS_MNT"
  truncate -s "${ALLOC_KB}K" "$BTRFS_IMG"
  mkfs.btrfs -q -f -L arch_rootfs "$BTRFS_IMG"

  mount -o loop,compress=zstd:1 "$BTRFS_IMG" "$BTRFS_MNT"
  # Copy full tree preserving xattrs, ACLs, hardlinks, and numeric ownership
  rsync -aHAX --numeric-ids --exclude='/proc/*' --exclude='/sys/*' --exclude='/dev/*' --exclude='/run/*' --exclude='/tmp/omarchy-pipa' "$MNT/" "$BTRFS_MNT/"
  mkdir -p "$BTRFS_MNT/proc" "$BTRFS_MNT/sys" "$BTRFS_MNT/dev" "$BTRFS_MNT/run" "$BTRFS_MNT/tmp"
  chmod 1777 "$BTRFS_MNT/tmp"

  # Point fstab at Btrfs with zstd compression and passno 0
  printf 'LABEL=arch_rootfs\t/\tbtrfs\tdefaults,noatime,compress=zstd:1\t0\t0\n' > "$BTRFS_MNT/etc/fstab"

  # Create /.snapshots subvolume and seed snapper config if template exists
  if command -v btrfs >/dev/null 2>&1; then
    btrfs subvolume create "$BTRFS_MNT/.snapshots" >/dev/null 2>&1 || true
  fi
  if [[ -f "$BTRFS_MNT/usr/share/omarchy/default/snapper/root" ]]; then
    mkdir -p "$BTRFS_MNT/etc/snapper/configs" "$BTRFS_MNT/etc/conf.d"
    install -m 0644 "$BTRFS_MNT/usr/share/omarchy/default/snapper/root" "$BTRFS_MNT/etc/snapper/configs/root"
    printf 'SNAPPER_CONFIGS="root"\n' > "$BTRFS_MNT/etc/conf.d/snapper"
  fi

  sync
  umount "$BTRFS_MNT"
  rmdir "$BTRFS_MNT" 2>/dev/null || true

  # Unmount ext4 cleanly before swapping the working image path
  cleanup
  trap - EXIT
  mv -f "$BTRFS_IMG" "$WORK_ROOTFS"
fi

echo "==> Customization complete (fs: ${ROOTFS_FS})."
if [[ -s "$LOG_DIR/missing-packages.txt" ]]; then
  echo "==> Packages skipped (see $LOG_DIR/missing-packages.txt):"
  sed 's/^/    /' "$LOG_DIR/missing-packages.txt"
fi
