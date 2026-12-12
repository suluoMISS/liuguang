<div align="center">

<img src="packaging/icons/liuguang-128.png" width="88" alt="流光 Liuguang">

# 流光 · Liuguang

Linux 零拷贝动态壁纸引擎——支持 Wayland 壁纸层与无头 DRM/KMS，纯 Zig + Vulkan Video + ZUI 构建。

简体中文 · [English](README.en.md)

[![Release v0.4.2](https://img.shields.io/badge/release-v0.4.2-10b981?style=flat-square)](https://github.com/suluoMISS/liuguang/releases/tag/v0.4.2)
[![CI](https://github.com/suluoMISS/liuguang/actions/workflows/ci.yml/badge.svg)](https://github.com/suluoMISS/liuguang/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue?style=flat-square)](LICENSE)

</div>

![流光控制面板 — 媒体库](docs/assets/gui-library.jpg)

**流光（Liuguang）** 使用纯 **Zig 0.17.1** 编写，将后台守护进程、命令行 / TUI 与桌面控制面板收拢到同一份无运行时包袱的代码库中，在桌面 Wayland 会话与无桌面 DRM/KMS 终端上共享一套零拷贝播放内核。

## 设计要点

- **原生 Vulkan Video 零拷贝**：手写 H.264 解析器 + MP4 解复用器 + `VK_KHR_video_decode_h264`（兼容 NVIDIA/Intel `COINCIDE` 与 AMD `DISTINCT` DPB），经 SPIR-V 计算着色器 `nv12_bgra.spv` 与 2→3 槽 DMA-BUF 导出池直交合成器；`VA-API`（含 VPP RGB 提升）与 `FFmpeg`（HEVC/AV1/VP9/HDR）按需 `dlopen` 兜底。
- **桌面与无头双模式**：Wayland 下走 `zwlr_layer_shell_v1`（支持 `bottom` / `background` 层级热切换、分数缩放与转场），无桌面环境直占 DRM/KMS 输出；同时提供独立无状态 CLI `liuguang show` 多实例直出。
- **ZUI 0.1.2 + zui-kit + Vulkan 1.3 液态玻璃控制面板**：`liuguang-gui` 基于 240Hz 按页场景引擎绘制，全面应用 `zui-kit` **Vulkan Liquid Glass** 实时折射材质（悬浮媒体库工具胶囊、顶栏无缝融合玻璃组、交互式帧率药丸、高透光学弹层与滚动边缘渐进模糊）、可开关界面动效（`Prefs.animations`）、**`Ctrl + K` 快捷命令面板**，以及设置实时原子持久化（可一键切换/回退液态玻璃与 Wayland 毛玻璃）；远程/SSH 环境可用内置原生 ANSI/SGR 终端台 `liuguangctl tui`。
- **纸质滤镜**：支持输出级宣纸 / 棉纸 / 细颗粒纸质滤镜（`paper_filter` + `filter_intensity`），Vulkan 计算着色器与 CPU 静态图双路径。
- **7 维让路与零黑屏快照**：检测全屏应用、最大化窗口、熄屏、游戏进程、电池供电、CPU 压力或显存阈值时自动暂停，保留 0-VRAM 静帧快照后卸载全部解码与显卡上下文。
- **极微静态体积**：`ReleaseFast` 裁剪后三端累计 `~2.36 MB`（`liuguang` `1.15 MB`、`liuguang-gui` `0.86 MB`、`liuguangctl` `0.35 MB`），不依赖 Rust、GStreamer、GTK4、`libdbus` 或 Ratatui。

## 零拷贝管线

```text
  H.264 / MP4 ──▶ Vulkan Video 解码 ──▶ nv12_bgra.spv ──▶ DMA-BUF 导出池 ──▶ Wayland / DRM-KMS
                        │                                                         ▲
                        ├─(HEVC/AV1/回退)─▶ VA-API (VPP RGB) / FFmpeg ────────────┘
                        └─(显存/游戏暂停)─▶ 0-VRAM 静帧快照 ──▶ 卸载 vk/va 显存归零
```

## 实测占用（v0.4.1 基线）

测试环境：NVIDIA RTX 4060 Laptop + Intel RPL-S，Wayland `niri`（2560×1600@165Hz），4K60 H.264（3840×2160@60fps）直出，已确认 `Swap = 0.0 MiB`（`VmRSS` 取自 `/proc/<pid>/status`，`PSS` 取自 `/proc/<pid>/smaps_rollup`，`VRAM` 取自 `nvidia-smi`）。

| 进程 / 状态 | 解码输出路径 | VRAM | RSS | PSS | CPU | 二进制体积 |
|---|---|---:|---:|---:|---:|---:|
| `liuguang`（4K60 播放中） | `vulkan:h264(dmabuf-xrgb)` 60.0 fps / 0 丢帧 | **167 MiB** | **167.6 MiB** | **114.1 MiB** | **~5.2%** | `1.15 MB` |
| `liuguang`（暂停卸载快照） | `idle`（0-VRAM 静帧保活） | **0 MiB** | **35.9 MiB** | **29.1 MiB** | **~1.0%** | `1.15 MB` |
| `liuguang-gui`（常驻面板） | ZUI 0.1.2 + zui-kit + Vulkan 1.3 | **88 MiB** | **115.8–119.6 MiB** | **57.3–65.1 MiB** | **~0.4%–0.7%** | `0.86 MB` |
| `v0.3.x` 旧版参考（Rust） | `vaapi` + EGL 上传 | ~581 MiB | ~170+ MiB | — | ~7%+ | >15 MB |

<details>
<summary>更多界面截图（显示器监控、解码与 HDR、7 维性能让路与桌面集成）</summary>

![流光控制面板 — 显示器](docs/assets/gui-displays.jpg)

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/assets/gui-settings-decode.jpg" alt="解码与 HDR"><br>
<img src="docs/assets/gui-settings-ui.jpg" alt="界面与桌面集成">
</td>
<td width="50%" valign="top">
<img src="docs/assets/gui-settings-perf.jpg" alt="性能与 7 维让路">
</td>
</tr>
</table>

</details>

## 快速开始

### 安装

**Arch Linux**（从 [Releases](https://github.com/suluoMISS/liuguang/releases) 下载 `.pkg.tar.zst`，或用 `packaging/arch/PKGBUILD` 本地构建）：

```bash
sudo pacman -U liuguang-0.4.2-11-x86_64.pkg.tar.zst liuguang-gui-0.4.2-2-x86_64.pkg.tar.zst
```

**Debian / Ubuntu**（Releases 提供 `.deb`，或执行 `bash scripts/deb-build.sh`）：

```bash
sudo apt install ./liuguang_0.4.2-1_amd64.deb ./liuguangctl_0.4.2-1_amd64.deb ./liuguang-gui_0.4.2-1_amd64.deb
```

**Fedora / RPM & NixOS**：RPM 见 [packaging/RPM.md](packaging/RPM.md)；Nix 可直接 `nix build .#liuguang` / `nix build .#liuguang-gui`。

**源码编译（Zig 0.17.1）**：

```bash
zig build -Doptimize=ReleaseFast
# 若系统无 /usr/include/vulkan/vulkan.h，可指定 LIUGUANG_VULKAN_INCLUDE=/path/to/Vulkan-Headers/include
```

### 配置与运行

```bash
mkdir -p ~/.config/liuguang
cp /etc/liuguang/config.toml ~/.config/liuguang/config.toml
liuguang check-config ~/.config/liuguang/config.toml
systemctl --user enable --now liuguang.service
```

```bash
liuguangctl status                                       # 查看解码路径、帧率与显存/暂停状态
liuguangctl set ~/Pictures/Wallpapers/demo.mp4 --pin     # 设定并锁定当前壁纸
liuguangctl layer background                             # 热切换 Wayland 层级（bottom / background）
liuguang show ~/Pictures/Wallpapers/hero.png --layer bottom  # 独立 CLI 直出（可与守护进程并存）
liuguangctl tui                                          # 打开终端交互控制台
liuguang-gui                                             # 打开图形控制面板
```

## 文档

| 文档 | 说明 |
|---|---|
| [docs/USAGE.md](docs/USAGE.md) | `liuguang` / `liuguangctl` / `liuguang-gui` 命令与参数 |
| [docs/CONFIGURATION.md](docs/CONFIGURATION.md) | `config.toml` 全字段说明与环境变量 |
| [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) | Arch / Debian / Fedora / NixOS 依赖与 systemd 部署 |
| [docs/GUI.md](docs/GUI.md) & [docs/TUI.md](docs/TUI.md) | 图形面板与 ANSI 终端台说明 |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Zig 模块划分、Vulkan Video 与双模式实现细节 |
| [docs/IPC_PROTOCOL.md](docs/IPC_PROTOCOL.md) | Unix Socket NDJSON 控制协议（32 个 RPC 方法） |
| [docs/VERIFICATION.md](docs/VERIFICATION.md) & [docs/PROGRESS.md](docs/PROGRESS.md) | CI 门禁、实测基线与版本演进 |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 贡献规范 |
| [archive/v0.4.2-web-three/README.md](archive/v0.4.2-web-three/README.md) | Web / ThreeRT 已归档补丁与清单（不随 0.4.2 发行） |

## 开源协议

基于 [MIT License](LICENSE) 开源。
