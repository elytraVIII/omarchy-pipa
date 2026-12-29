# omarchy-pipa

Automated build scripts and GitHub Actions workflows for layering **Omarchy** (Arch Linux ARM + Hyprland) onto a **Xiaomi Pad 6** (`pipa`, Qualcomm Snapdragon 870 / SM8250 / Adreno 650).

> **Warning (Experimental Port):** Flashing custom boot images or Linux rootfs partitions on an Android device carries a risk of data loss or soft-bricking. Always back up your stock `boot`, `vendor_boot`, and `dtbo` partitions before experimenting, and test kernels with `fastboot boot boot.img` before flashing permanently.

## Screenshots

![Omarchy on Xiaomi Pad 6 demo](screenshots/demo.gif)

| Home Screen | Omarchy Menu (`Super+Space`) |
| --- | --- |
| ![Omarchy home screen](screenshots/01-desktop.png) | ![Omarchy menu](screenshots/02-omarchy-menu.png) |

| Keybindings (`Super+K`) | Theme Switcher (`Super+Ctrl+T`) |
| --- | --- |
| ![Keybindings menu](screenshots/03-keybindings.png) | ![Theme switcher](screenshots/04-theme-menu.png) |

| System Info (`fastfetch`) |
| --- |
| ![fastfetch on Xiaomi Pad 6](screenshots/05-terminal.png) |

*(For on-screen keyboard screenshots, see [elytraVIII/omarchy-osk](https://github.com/elytraVIII/omarchy-osk).)*

## Repository Layout

```text
omarchy-pipa/
├── .github/workflows/
│   ├── build-kernel-pipa.yml    # Cross-compile mainline pipa kernel + boot.img
│   └── build-omarchy-pipa.yml   # Assemble Omarchy aarch64 rootfs on ARM64 runner
├── config/
│   ├── pacman-omarchy.conf.snippet  # [omarchy] pacman repository (edge/aarch64)
│   └── pipa-hyprland.conf           # 2880x1800@144Hz, touch/stylus, rotation & Freedreno tweaks
├── packages/
│   └── extra-packages.txt           # pipa-only hardware additions (defaults come from omacom/omarchy)
└── scripts/
    ├── fetch-pipa-base.sh           # Download base boot.img + rootfs.img from pipa-alarm
    ├── customize-rootfs.sh          # Chroot installer for Omarchy repo, packages & configs
    ├── pack-image.sh                # fsck, minimize, zstd-compress, split >1900M & SHA256SUMS
    └── merge-parts.sh               # Reassembles split release assets and verifies checksums
```

## Quick Start (GitHub Actions)

The `build-omarchy-pipa.yml` workflow runs on `ubuntu-24.04-arm` (native ARM64, free on public GitHub repositories) so no slow QEMU emulation is required.

1. Create a **public** repository on GitHub named `omarchy-pipa`.
2. Push this repo to GitHub:
   ```bash
   git remote add origin git@github.com:elytraVIII/omarchy-pipa.git
   git branch -M main
   git push -u origin main
   ```
3. Pushing to `main` automatically starts **Build Omarchy for Xiaomi Pad 6 (pipa)**, or trigger it manually from **Actions → Build Omarchy for Xiaomi Pad 6 (pipa) → Run workflow**.
4. Download the artifacts (`boot.img`, `omarchy-pipa-rootfs.img.zst`, `omarchy-pipa-rootfs.simg`, `SHA256SUMS`, and package logs) from the workflow run summary, or set `create_release: true` to publish a GitHub Release.

To build a custom mainline kernel separately, run **Actions → Build Xiaomi Pad 6 (pipa) Kernel → Run workflow**.

## Local Build (ARM64 Linux Host)

Requirements: `curl`, `jq`, `e2fsprogs`, `zstd`, `xz-utils`, `gzip`, `file`, and optionally `android-sdk-libsparse-utils` (`img2simg`).

```bash
# 1. Fetch base Arch Linux ARM boot.img and rootfs.img (or pass --boot / --rootfs)
./scripts/fetch-pipa-base.sh --work-dir work

# 2. Customize rootfs with Omarchy (requires root; uses qemu-aarch64-static on x86_64)
sudo ./scripts/customize-rootfs.sh --work-dir work

# 3. Minimize, compress, and checksum final artifacts into out/
sudo ./scripts/pack-image.sh --work-dir work --out-dir out
```

### Common Environment Overrides

| Variable | Default | Purpose |
| --- | --- | --- |
| `PIPA_BASE_REPO` | `maakiopus/pipa-alarm` | GitHub repo queried for base `boot.img` and `rootfs.img` |
| `PIPA_RELEASE_TAG` | `latest` | Release tag to download |
| `PIPA_BOOT_URL` / `PIPA_ROOTFS_URL` | *(auto)* | Direct URL overrides |
| `OMARCHY_CHANNEL` | `edge` | `pkgs.omarchy.org` channel (`edge` recommended for `aarch64`) |
| `OMARCHY_REF` | `quattro` | Upstream `omacom/omarchy` branch to clone into `/opt/omarchy` |
| `ROOTFS_EXTRA_SIZE` | `14G` | Extra space appended before installing packages |
| `ROOTFS_FS` | `btrfs` | Root filesystem (`btrfs` with `zstd:1` + `snapper`, or `ext4`) |
| `DEFAULT_USER` / `DEFAULT_PASSWORD` | `omarchy` / `omarchy` | Initial non-root user (change password after first boot!) |
| `AUTO_LOGIN` | `1` | Auto-login `DEFAULT_USER` on `tty1` and auto-start Hyprland |
| `SKIP_OMARCHY_CLONE` | `0` | Set to `1` to skip cloning `omacom/omarchy` into `/opt/omarchy` |
| `MINIMIZE_ROOTFS` | `1` | Run `resize2fs -M` before compressing |
| `ZSTD_LEVEL` | `19` | Compression level for `omarchy-pipa-rootfs.img.zst` |
| `CREATE_SPARSE` | `0` | Set to `1` to also emit an Android sparse `.simg` (doubles download size) |
| `ENABLE_SPLIT` / `SPLIT_SIZE` | `1` / `1900M` | Split output files over `1900M` into `.part-00`, `.part-01`, ... for GitHub Releases' 2 GiB limit |

## Default Image Notes

- **Hostname:** `omarchy-pipa`
- **Default credentials:** `omarchy` / `omarchy` (in `wheel` with `sudo`) — **change immediately on first login**
- **Auto-login & lock screen:** Enabled by default (`AUTO_LOGIN=1`) via `omarchy-system-login` (`greetd` with `text_mode = false`, `service = "omarchy-login"`, Omarchy's Quickshell splash greeter, and `login-session` launching `/usr/bin/start-hyprland`), with `omarchy-apply-lock` configuring `omarchy.lock` PAM, `plymouth-quit --retain-splash`, and `force_default_wallpaper = 0` for a seamless boot-to-desktop splash handoff.
- **Display config:** `config/pipa-hyprland.conf` configures `DSI-1` at `2880x1800@144` with scale `2` (`1440x900` logical), 3-finger horizontal swipe (`Hyprland 0.51+` syntax), `SUPER+SHIFT+R` landscape/portrait toggle, and `SUPER+K` toggle for `wvkbd-mobintl` if installed.
- **Packages:** Pulled directly from upstream `omacom/omarchy` (`quattro` branch): `install/omarchy-base.packages` + `install/omarchy-aarch64.packages`, excluding `install/omarchy-x86_64-only.packages`, plus only the `pipa` hardware packages in [extra-packages.txt](packages/extra-packages.txt).
- **Note on missing packages:** Arch Linux ARM and `pkgs.omarchy.org/edge/aarch64` evolve continuously; any unavailable package is logged to `out/missing-packages.txt` instead of aborting the image build.

## Flashing Overview

Exact partition names depend on whether you use a dual-boot/UEFI layout or a dedicated `linux` partition on UFS:

1. Verify checksums:
   ```bash
   sha256sum -c out/SHA256SUMS
   ```
2. If the rootfs was split into parts (for GitHub Releases' 2 GiB limit), reassemble it using the bundled `merge-parts.sh` helper (pass `--delete-parts` to remove the `.part-*` files afterward):
   ```bash
   chmod +x out/merge-parts.sh
   ./out/merge-parts.sh
   ```
   *(Or manually: `cat out/omarchy-pipa-rootfs.img.zst.part-* > out/omarchy-pipa-rootfs.img.zst && sha256sum -c out/UNSPLIT_SHA256SUMS --ignore-missing`)*
3. Decompress the rootfs (if you need an Android sparse image for `fastboot`, convert it locally afterward with `img2simg omarchy-pipa-rootfs.img omarchy-pipa-rootfs.simg`):
   ```bash
   zstd -d out/omarchy-pipa-rootfs.img.zst
   ```
4. Boot into Fastboot mode (**Volume Down + Power**) and test the kernel safely first:
   ```bash
   fastboot boot out/boot.img
   ```
5. Once your Linux partition is prepared (see upstream `pipa` partitioning guides), flash the rootfs image to that partition (do **not** overwrite Android partitions unless you intend to replace Android).

## Thanks & Upstream Credits

This project is only possible thanks to the hard work of these developers and communities:

- **[maakiopus/pipa-alarm](https://github.com/maakiopus/pipa-alarm)** — Arch Linux ARM base images and `boot.img` for Xiaomi Pad 6 (`pipa`)
- **[maakiopus/PKGBUILDs-pipa](https://github.com/maakiopus/PKGBUILDs-pipa)** & **[maakiopus/linux-pipa-patches](https://github.com/maakiopus/linux-pipa-patches)** — `pipa`-specific PKGBUILDs (`linux-pipa`, `mesa-pipa`, `firmware-xiaomi-pipa`, `device-xiaomi-pipa`) and kernel patches
- **[pipa-mainline/linux](https://github.com/pipa-mainline/linux)** & **[pipa-mainline/xiaomi-pipa-firmware](https://github.com/pipa-mainline/xiaomi-pipa-firmware)** — mainline Linux kernel and firmware for Xiaomi Pad 6 (`SM8250`)
- **[TheMojoMan/xiaomi-pipa](https://github.com/TheMojoMan/xiaomi-pipa)** — Linux disk images and community guides for `pipa`
- **[omacom/omarchy](https://github.com/omacom/omarchy)** & **[omacom/omarchy-pkgs](https://github.com/omacom/omarchy-pkgs)** — Omarchy OS, themes, Quickshell shell, and `pkgs.omarchy.org`
- **[Arch Linux ARM](https://archlinuxarm.org/)** — base `aarch64` Arch Linux distribution
- **[Hyprland](https://hyprland.org/)** & **[Quickshell](https://quickshell.outfoxxed.me/)** — Wayland compositor and QML shell framework
- **[Mesa (Freedreno / Turnip)](https://www.mesa3d.org/)** — open-source Qualcomm Adreno 650 graphics drivers
- **[ydotool](https://github.com/ReimuNotMoe/ydotool)** — `/dev/uinput` evdev input injection used by `omarchy-osk`
- **[wvkbd](https://github.com/jjsullivan5196/wvkbd)** — mobile Wayland on-screen keyboard inspiration/fallback
- **[elytraVIII/omarchy-osk](https://github.com/elytraVIII/omarchy-osk)** — native theme-aware Quickshell on-screen keyboard plugin
