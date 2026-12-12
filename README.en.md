<div align="center">

<img src="packaging/icons/liuguang-128.png" width="88" alt="Liuguang">

# Liuguang (流光)

Zero-copy live wallpaper engine for Linux — Wayland layer-shell & headless DRM/KMS, built with pure Zig, Vulkan Video, and ZUI.

[简体中文](README.md) · English

[![Release v0.4.2](https://img.shields.io/badge/release-v0.4.2-10b981?style=flat-square)](https://github.com/suluoMISS/liuguang/releases/tag/v0.4.2)
[![CI](https://github.com/suluoMISS/liuguang/actions/workflows/ci.yml/badge.svg)](https://github.com/suluoMISS/liuguang/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue?style=flat-square)](LICENSE)

</div>

![Liuguang Control Panel — Media Library](docs/assets/gui-library.jpg)

**Liuguang** is written in pure **Zig 0.17.1**. It packs a background wallpaper daemon, CLI + native terminal UI, and Vulkan 1.3 desktop control panel into one dependency-light codebase, sharing a single zero-copy playback engine across Wayland compositors (`niri`, `Hyprland`, `Sway`, `KWin`) and headless DRM/KMS displays.

## Highlights

- **Native Vulkan Video Zero-Copy**: In-tree H.264 parser, MP4 demuxer, and `VK_KHR_video_decode_h264` decoder (supporting both `COINCIDE` and `DISTINCT` DPB layouts) feed a SPIR-V compute shader (`nv12_bgra.spv`) and a 2→3 slot DMA-BUF export pool directly to the compositor. Lazy-loaded `VA-API` (with VPP RGB promotion) and `FFmpeg` (HEVC/AV1/VP9/HDR) serve as fallbacks.
- **Wayland & Headless DRM/KMS**: Renders via `zwlr_layer_shell_v1` (with live `bottom` / `background` layer switching, fractional scaling, and GPU transitions) or directly to DRM/KMS without a compositor. Includes a stateless `liuguang show` CLI that runs concurrently without socket conflicts.
- **ZUI 0.1.2 + zui-kit + Vulkan 1.3 Liquid Glass GUI**: `liuguang-gui` renders on the 240Hz demand-paged scene engine with full `zui-kit` **Vulkan Liquid Glass** real-time refraction (floating library capsule, merged headerbar control group, interactive FPS pill, translucent optical overlays, and progressive scroll-edge blur), toggleable interface animations (`Prefs.animations`), a **`Ctrl+K` command & wallpaper palette**, live atomic `config.toml` updates, and a toggleable Settings switch (`--liquid-glass` / `--no-liquid-glass`); `liuguangctl tui` offers a 5-page ANSI/SGR interface over SSH or headless hosts.
- **Paper Filters**: Supports per-output `xuan` / `cotton` / `grain` paper filters with adjustable intensity (`paper_filter` + `filter_intensity`), via both a Vulkan compute shader path and a CPU static-image path.
- **7-Way Yield Policy with 0-VRAM Snapshots**: Automatically pauses on fullscreen apps, maximized windows, display off, running games, battery power, CPU pressure, or high VRAM usage — freezing a 0-VRAM static snapshot before unloading GPU decoders.
- **Compact Static Binaries**: Stripped `ReleaseFast` builds total `~2.36 MB` (`liuguang` `1.15 MB`, `liuguang-gui` `0.86 MB`, `liuguangctl` `0.35 MB`) with zero Rust, GStreamer, GTK4, `libdbus`, or Ratatui dependencies.

## Zero-Copy Pipeline

```text
  H.264 / MP4 ──▶ Vulkan Video Decode ──▶ nv12_bgra.spv ──▶ DMA-BUF Pool ──▶ Wayland / DRM-KMS
                        │                                                       ▲
                        ├─(HEVC/AV1/Fallback)─▶ VA-API (VPP RGB) / FFmpeg ──────┘
                        └─(VRAM / Game Pause)─▶ 0-VRAM Snapshot ──▶ Unload vk/va (0 MiB VRAM)
```

## Measured Footprint (v0.4.1 baseline)

Measured on NVIDIA RTX 4060 Laptop + Intel RPL-S under `niri` (2560×1600@165Hz) playing 4K60 H.264 (3840×2160@60fps) with `Swap = 0.0 MiB` (`VmRSS` from `/proc/<pid>/status`, `PSS` from `/proc/<pid>/smaps_rollup`, per-process `VRAM` from `nvidia-smi`).

| Process / State | Decode Path | VRAM | RSS | PSS | CPU | Binary Size |
|---|---|---:|---:|---:|---:|---:|
| `liuguang` (4K60 playing) | `vulkan:h264(dmabuf-xrgb)` 60.0 fps / 0 drops | **167 MiB** | **167.6 MiB** | **114.1 MiB** | **~5.2%** | `1.15 MB` |
| `liuguang` (paused & unloaded) | `idle` (0-VRAM snapshot) | **0 MiB** | **35.9 MiB** | **29.1 MiB** | **~1.0%** | `1.15 MB` |
| `liuguang-gui` (resident) | ZUI 0.1.2 + zui-kit + Vulkan 1.3 | **88 MiB** | **115.8–119.6 MiB** | **57.3–65.1 MiB** | **~0.4%–0.7%** | `0.86 MB` |
| `v0.3.x` reference (Rust) | `vaapi` + EGL upload | ~581 MiB | ~170+ MiB | — | ~7%+ | >15 MB |

<details>
<summary>More screenshots (Displays monitor, Decode &amp; HDR, 7-way Yield Policy, UI integration)</summary>

![Liuguang Control Panel — Displays](docs/assets/gui-displays.jpg)

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/assets/gui-settings-decode.jpg" alt="Decode &amp; HDR"><br>
<img src="docs/assets/gui-settings-ui.jpg" alt="UI &amp; Desktop Integration">
</td>
<td width="50%" valign="top">
<img src="docs/assets/gui-settings-perf.jpg" alt="Performance &amp; 7-way Yield Policy">
</td>
</tr>
</table>

</details>

## Quick Start

### Install

**Arch Linux** (download `.pkg.tar.zst` from [Releases](https://github.com/suluoMISS/liuguang/releases) or build via `packaging/arch/PKGBUILD`):

```bash
sudo pacman -U liuguang-0.4.2-11-x86_64.pkg.tar.zst liuguang-gui-0.4.2-2-x86_64.pkg.tar.zst
```

**Debian / Ubuntu** (download `.deb` from Releases or run `bash scripts/deb-build.sh`):

```bash
sudo apt install ./liuguang_0.4.2-1_amd64.deb ./liuguangctl_0.4.2-1_amd64.deb ./liuguang-gui_0.4.2-1_amd64.deb
```

**Fedora / RPM & NixOS**: See [packaging/RPM.md](packaging/RPM.md), or run `nix build .#liuguang` / `nix build .#liuguang-gui`.

**Build from source (Zig 0.17.1)**:

```bash
zig build -Doptimize=ReleaseFast
# Set LIUGUANG_VULKAN_INCLUDE=/path/to/Vulkan-Headers/include if /usr/include/vulkan/vulkan.h is absent
```

### Configure & Control

```bash
mkdir -p ~/.config/liuguang
cp /etc/liuguang/config.toml ~/.config/liuguang/config.toml
liuguang check-config ~/.config/liuguang/config.toml
systemctl --user enable --now liuguang.service
```

```bash
liuguangctl status                                       # Decoder path, FPS, VRAM, pause reason
liuguangctl set ~/Pictures/Wallpapers/demo.mp4 --pin     # Set and pin wallpaper
liuguangctl layer background                             # Switch Wayland layer live (bottom / background)
liuguang show ~/Pictures/Wallpapers/hero.png --layer bottom  # Standalone concurrent CLI output
liuguangctl tui                                          # Interactive terminal UI
liuguang-gui                                             # Vulkan 1.3 control panel
```

## Documentation

Documentation in `docs/` (Chinese) covers every subsystem in detail:

- [docs/USAGE.md](docs/USAGE.md) — `liuguang` / `liuguangctl` / `liuguang-gui` CLI reference
- [docs/CONFIGURATION.md](docs/CONFIGURATION.md) — Full `config.toml` schema & environment variables
- [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) — Dependencies, systemd user & DRM seat services
- [docs/GUI.md](docs/GUI.md) & [docs/TUI.md](docs/TUI.md) — Graphical panel & ANSI terminal UI guide
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Zig modules, Vulkan Video & Wayland/DRM internals
- [docs/IPC_PROTOCOL.md](docs/IPC_PROTOCOL.md) — Unix socket NDJSON protocol (32 methods)
- [docs/VERIFICATION.md](docs/VERIFICATION.md) & [docs/PROGRESS.md](docs/PROGRESS.md) — CI gates, benchmarks & changelog
- [CONTRIBUTING.md](CONTRIBUTING.md) — Contribution guidelines
- [archive/v0.4.2-web-three/README.md](archive/v0.4.2-web-three/README.md) — Archived Web / ThreeRT patches & inventory (not shipped in 0.4.2)

## License

[MIT](LICENSE)
