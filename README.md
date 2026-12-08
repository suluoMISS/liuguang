# 流光（Liuguang）

> 极低显存 · 零拷贝 · 纯 Zig + ZUI / Vulkan 1.3 Linux Wayland 与 DRM/KMS 动态壁纸引擎。

[![Zig 0.17.1](https://img.shields.io/badge/Zig-0.17.1-f7a41d?logo=zig&logoColor=white)](https://ziglang.org/)
[![ZUI + Vulkan 1.3](https://img.shields.io/badge/UI-ZUI%20%2B%20Vulkan%201.3-ac162c?logo=vulkan&logoColor=white)](https://www.vulkan.org/)
[![Wayland & DRM/KMS](https://img.shields.io/badge/Display-Wayland%20%26%20DRM%2FKMS-00add8)](https://wayland.freedesktop.org/)
[![Version v0.4.1](https://img.shields.io/badge/release-v0.4.1-10b981)](https://github.com/suluoMISS/liuguang/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

![流光 Liuguang 英雄横幅](docs/assets/hero-banner.png)

**流光（Liuguang）** 使用 **纯 Zig 0.17.1** 编写，专为 Linux 桌面与无桌面显示终端打造：内置 **Vulkan Video 零拷贝硬解**、**ZUI + Vulkan 1.3** 自研控制面板与 **原生 ANSI/SGR** 终端控制台。在 RTX 4060 Laptop + 2560×1600@165Hz（Wayland `niri`）上播放 4K60 H.264 视频壁纸仅占用 **167 MiB VRAM / 167.6 MiB RSS / 114.1 MiB PSS**（暂停卸载快照模式下降至 **0 MiB VRAM / 35.9 MiB RSS / 29.1 MiB PSS**），守护进程 ReleaseFast 二进制体积仅 **1.15 MiB**。

---

## 核心特性（v0.4.1）

- **纯 Zig 0.17.1 + 极微静态体积**：彻底告别 Rust / GStreamer / GTK4 / libadwaita / Ratatui 重量级运行时；ReleaseFast + strip 后三端产物总计不足 **2.4 MiB**（`liuguang` `1.15 MiB`、`liuguang-gui` `817 KiB`、`liuguangctl` `360 KiB`）。
- **Vulkan Video 零拷贝与多后端硬解**：
  - 原生实现 `VK_KHR_video_decode_h264`（同时支持 NVIDIA / Intel 的 **COINCIDE** 与 **DISTINCT** DPB 模式），配合 SPIR-V 计算着色器 `nv12_bgra.spv` 与 2→3 槽 **DMA-BUF 导出池**，零拷贝直推 Wayland 合成器（`vulkan:h264(dmabuf-xrgb)`）；
  - 按需 `dlopen` 加载 **VA-API**（`libva` / `libva-drm`，含 VPP RGB 提升）与 **FFmpeg**（HEVC / AV1 / VP9 / MKV / WebM 与 `AVVkFrame` 零拷贝桥接），软解作为可控兜底。
- **双模式架构，同一套内核**：
  - **桌面人格（User）**：Wayland `zwlr_layer_shell_v1` 壁纸层常驻渲染（支持 `bottom` / `background` 层级及 `liuguangctl layer` / GUI 实时热切换），支持多显示器、分数缩放（`wp_fractional_scale_v1` + `wp_viewporter`）、Linux DMA-BUF v4 feedback 与平滑 GPU 转场（`fade` / `slide` / `wipe` / `circle` / `random`），同时支持 `liuguang show` 多实例并发 CLI 直出。
  - **大屏人格（System）**：无桌面环境直占 **DRM/KMS** 渲染动态壁纸，支持 DRM Master 抢占自愈与 systemd 隔离运行。
- **ZUI + Vulkan 1.3 控制面板（`liuguang-gui`）**：
  - 暗色 **Obsidian Crystal** 视觉风格，Mondrian 4/6 列自适应媒体网格、GPU 丝滑惯性滚动、可见优先异步缩略图加载（带失败自动退避重试）、可选 Wayland 毛玻璃背景（`ext-background-effect-v1`）与动态主题色；设置项全部实时生效并自动原子持久化（含自动探测 `/dev/dri/renderD*` 的 VA-API 节点下拉与 Wayland 层级切换）。
  - FreeType + HarfBuzz + Fontconfig 清晰中英混排，内置矢量图标集；空闲时 `epoll + eventfd` 零 CPU 唤醒，单实例互斥锁。
- **原生 ANSI/SGR 交互控制台（`liuguangctl tui`）**：5 页双栏排版，支持鼠标与完整键盘控制，SSH 远程/无桌面立即可用。
- **7 维智能让路仲裁**：全屏应用、最大化窗口、显示器熄屏、游戏进程识别（Steam/Proton/Wine/模拟器/自定义进程）、显存阈值、电池供电与 CPU 压力降载自动暂停并按需释放显存。
- **HDR10/HLG 线性光色调映射与转码缓存**：对超规格（如 8K/10-bit）素材自动转码并持久化缓存（支持 VA-API / NVENC / x264），全量内置 **简体中文 (`zh-Hans`) / English (`en-US`)** 零分配双语切换。

![流光双模式运行架构示意图](docs/assets/dual-mode-diagram.png)

---

## 实测对比（4K60 H.264 @ 2560×1600, RTX 4060 + niri）

| 指标 | v0.3.x（Rust + VA-API/EGL） | v0.4.1（Zig 0.17.1 + Vulkan Video） |
|---|---|---|
| 解码输出路径 | `vaapi` + EGL 上传 | `vulkan:h264(dmabuf-xrgb)` 直通合成器 |
| 实测帧率 / 丢帧 | 60 fps | **60.0 fps**（`dropped_late = 0`，`present_fail = 0`） |
| 守护进程显存（VRAM） | ~581 MiB | **167 MiB**（↓ ~71%；暂停卸载快照后 **0 MiB**） |
| 守护进程内存（RSS） | ~170+ MiB（Rust+GStreamer） | **167.6 MiB**（暂停卸载后 **35.9 MiB**，`Swap = 0`） |
| 守护进程内存（PSS） | — | **114.1 MiB**（暂停卸载后 **29.1 MiB**，`Swap = 0`） |
| 守护进程 CPU 占用 | ~7%+ | **~5.2%**（暂停卸载后 **~1.0%**） |
| 守护进程二进制体积 | >15 MB | **1.15 MiB**（`1,210,048 B`） |
| GUI 图形面板 | GTK4 + libadwaita | **ZUI + Vulkan 1.3**（`817 KiB`，**88 MiB VRAM**，**115.8–119.6 MiB RSS**，**57.3–65.1 MiB PSS**，空闲 ~0.4%–0.7% CPU） |

---

## 快速开始

### 1. 安装

#### Arch Linux（推荐）

从 [Releases](https://github.com/suluoMISS/liuguang/releases) 下载 `liuguang-0.4.1-1-x86_64.pkg.tar.zst` 与 `liuguang-gui-0.4.1-1-x86_64.pkg.tar.zst`：

```bash
sudo pacman -U liuguang-0.4.1-1-x86_64.pkg.tar.zst liuguang-gui-0.4.1-1-x86_64.pkg.tar.zst
```

或使用 `packaging/arch/PKGBUILD` / `packaging/arch/gui/PKGBUILD` 本地构建，见 [Arch 打包说明](packaging/arch/README.md)。

#### Debian / Ubuntu

从 Releases 下载 `.deb` 包或使用 `scripts/deb-build.sh` 构建：

```bash
sudo apt install ./liuguang_0.4.1-1_amd64.deb ./liuguangctl_0.4.1-1_amd64.deb ./liuguang-gui_0.4.1-1_amd64.deb
```

#### Fedora / RPM 与 NixOS

- RPM：`scripts/rpm-build.sh`（详见 [RPM 打包指南](packaging/RPM.md)）。
- Nix Flake：仓库根目录提供 `flake.nix`，可直接 `nix build .#liuguang` / `nix build .#liuguang-gui` 或接入 NixOS 模块。

#### 从源码编译（Zig 0.17.1）

```bash
# 安装构建依赖后（详见 docs/DEPLOYMENT.md）
zig build -Doptimize=ReleaseFast
# 或执行完整打包体积与符号自检：
bash scripts/build-release.sh
```

> 若系统 `/usr/include/vulkan/vulkan.h` 不在默认包含路径，可通过 `LIUGUANG_VULKAN_INCLUDE=/path/to/Vulkan-Headers/include` 或 `RYN_VULKAN_INCLUDE` 指定，详见 [开发指南](docs/DEVELOPMENT.md)。

### 2. 配置与启动桌面服务

```bash
mkdir -p ~/.config/liuguang
cp /usr/share/doc/liuguang/example.toml ~/.config/liuguang/config.toml
# 或从源码复制：cp config/example.toml ~/.config/liuguang/config.toml
```

编辑 `~/.config/liuguang/config.toml` 设置你的 `[library].root`、`image_dirs`、`video_dirs` 以及 `[outputs."<输出名>"]`（用 `liuguangctl outputs` 查看实际输出名，也可用 `scripts/gen-outputs-config.sh` 生成片段），然后校验并启动：

```bash
liuguang check-config ~/.config/liuguang/config.toml
systemctl --user enable --now liuguang.service
```

### 3. 日常控制

```bash
# 查看守护进程与零拷贝通道状态
liuguangctl status

# 枚举显示器输出
liuguangctl outputs

# 应用壁纸并调整显示适配、旋转与亮度
liuguangctl set ~/Pictures/wallpapers/demo.mp4 --fit cover --brightness 1.0 --pin

# 切换 / 暂停 / 恢复 / 切换转场
liuguangctl next
liuguangctl pause && liuguangctl resume
liuguangctl transition fade --duration 400 --easing ease-in-out

# 切换界面语言（CLI / TUI / GUI 全局同步）
liuguangctl lang zh-Hans   # 或 en-US / system

# 打开 ZUI + Vulkan 1.3 控制面板
liuguang-gui

# 打开原生 ANSI/SGR 终端交互控制台（SSH 友好）
liuguangctl tui
```

---

## 控制面板预览

![流光控制面板 ZUI 展示](docs/assets/ui-editorial-showcase.png)

> 左侧侧栏切换 **媒体库 / 播放列表 / 显示器 / 设置 / 关于** 5 个核心页面；右键或点击卡片右上角即可快速准备/预览，单击卡片立即应用壁纸，右侧实时调节亮度（0.1–1.5）、适配方式、缩放、偏移与旋转，无需写配置文件。详情参见 [GUI 控制面板指南](docs/GUI.md)。

---

## 文档导航

| 文档 | 内容 |
|---|---|
| [docs/README.md](docs/README.md) | 文档总索引 |
| [docs/USAGE.md](docs/USAGE.md) | `liuguang` / `liuguangctl` / `liuguang-gui` 全参数命令行手册 |
| [docs/CONFIGURATION.md](docs/CONFIGURATION.md) | `config.toml` 全字段说明与环境变量 |
| [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) | Arch / Fedora / Debian / NixOS 依赖与 systemd 部署 |
| [docs/GUI.md](docs/GUI.md) | ZUI + Vulkan 1.3 控制面板指南与快捷键 |
| [docs/TUI.md](docs/TUI.md) | 终端 ANSI/SGR 交互控制台操作手册 |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Zig 模块划分、Vulkan Video 零拷贝与双模式架构 |
| [docs/IPC_PROTOCOL.md](docs/IPC_PROTOCOL.md) | Unix Socket NDJSON 控制协议（32 个 IPC 方法与事件） |
| [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) | 开发环境、构建矩阵与自检指南 |
| [docs/VERIFICATION.md](docs/VERIFICATION.md) | CI 门禁、硬件真机验收指标与无头测试 |
| [docs/PROGRESS.md](docs/PROGRESS.md) | v0.4.1 演进里程碑与后续路线 |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 贡献规范与提交要求 |

---

## 开源协议

基于 [MIT License](LICENSE) 开源。
