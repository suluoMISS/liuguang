# 验收标准与实测基线（v0.4.2）

本文档定义 **流光（Liuguang）v0.4.2（Zig 0.17.1 + ZUI/Vulkan 1.3）** 的构建门禁、功能测试集及硬件真机性能验收基线。

---

## 1. 自动化代码与构建门禁

每次发布前必须全部通过以下四类自动化验证（已接入 GitHub Actions [`.github/workflows/ci.yml`](../.github/workflows/ci.yml)）：

1. **格式与静态零拷贝扫描 + 全量单元测试**：
   ```bash
   zig fmt --check src/ build.zig
   zig build check
   ```
   - 覆盖 `core`（TOML 解析与注释保留写回、`pathguard` 边界、NDJSON 协议、双语 `locale`）、`daemon`（H.264 SPS/PPS/DPB 解析、MP4 解复用、Vulkan Video COINCIDE/DISTINCT 管线、VA-API、7 维策略、转码与缓存上限）、`ctl`（CLI 与 5 页 TUI 状态机）、`gui`（Obsidian Crystal 布局、Mondrian 网格、虚拟滚动、缩略图排队逻辑）。
2. **全目标组合构建矩阵**：
   ```bash
   bash scripts/ci.sh
   ```
   验证 `ctl-only`、`daemon-only`、`gui-only` 与完整 `ReleaseFast` 构建均可独立通过。
3. **产物体积与符号自检**：
   ```bash
   bash scripts/build-release.sh
   ```
   - 校验 ReleaseFast 二进制已 strip（不含 `debug_info`）且体积远低于 16 MiB 上限；
   - 校验守护进程包含 `VK_KHR_video_decode_h264`、`avcodec_open2` 与 `zwlr_layer_shell_v1` 关键标识。
4. **无头 Mock 端到端冒烟**：
   以 `--backend mock --headless` 拉起守护进程，确认 `liuguangctl status`、`--json status` 与 `liuguangctl tui --dump 120x36` 全部成功。

---

## 2. 真机性能与可靠性实测基线（v0.4.1 基线）

**实测硬件与桌面环境**：NVIDIA GeForce RTX 4060 Laptop + Intel Raptor Lake-S，`niri` Wayland 合成器（2560×1600@165Hz，开启分数缩放与 `zwlr_layer_shell_v1`）。

> 采集口径：`VmRSS` 取自 `/proc/<pid>/status`，`Pss` 取自 `/proc/<pid>/smaps_rollup`（已确认 `Swap = 0.0 MiB`），单进程 `VRAM` 取自 `nvidia-smi`。

### 实测运行数据（4K60 H.264 素材 `3840×2160@60fps`）

| 验收项 | 目标标准 | v0.4.1 实测值 |
|---|---|---|
| 硬解直通路径 | 零拷贝 DMA-BUF | `vulkan:h264(dmabuf-xrgb)` |
| 实测输出帧率 | 稳定贴近源帧率 | **`60.0 fps`** |
| 渲染丢帧与呈递失败 | `dropped_late == 0`, `present_failures == 0` | **`0` / `0`** |
| 守护进程显存（VRAM，播放中 / 暂停卸载后） | 远低于旧版（581 MiB），暂停释放显存 | **`167 MiB` / `0 MiB`** |
| 守护进程内存（RSS，播放中 / 暂停卸载后） | `< 200 MiB` | **`167.6 MiB` / `35.9 MiB`** |
| 守护进程按比例内存（PSS，播放中 / 暂停卸载后） | 控制多进程共享开销 | **`114.1 MiB` / `29.1 MiB`** |
| 守护进程 CPU 占用（播放中 / 暂停卸载后） | 4K60 播放期间 `< 10%` | **`~5.2%` / `~1.0%`** |
| 守护进程产物体积 | ReleaseFast stripped | **`1.15 MiB`**（`1,210,048 B`） |
| GUI 面板资源占用 | 常驻媒体库页面 | `liuguang-gui` **`817 KiB`**、**`88 MiB` VRAM**、**`115.8–119.6 MiB` RSS**、**`57.3–65.1 MiB` PSS**、空闲 `~0.4%–0.7%` CPU |
| 控制端 CLI/TUI 体积 | ReleaseFast stripped | `liuguangctl` **`360 KiB`**（`368,320 B`） |
| 生命周期清理（SIGTERM） | 无 UAF / SEGFAULT / coredump | `systemd` 停止与重启 **0 coredump** |

---

## 3. 核心场景验收清单

- **Vulkan Video DPB 双模式兼容**：在报告 `DPB_AND_OUTPUT_COINCIDE` 的驱动（NVIDIA / Intel）与 `DPB_AND_OUTPUT_DISTINCT` 的驱动上均能正确解码含参考帧与非参考 B 帧的 H.264 视频，无绿屏、花屏或校验层 `VkCmdFail`。
- **分数缩放覆盖完整性**：在 125% / 150% / 175% 缩放下，壁纸表面严格铺满整块输出像素区域，无底边或右侧透明缝隙。
- **GUI 可见优先缩略图**：快速滚屏或打开含上百个壁纸的媒体库时，当前视口内卡片在毫秒~秒级优先加载，无“未缩放不加载”或首屏长期空白现象。
- **7 维暂停与零黑屏恢复**：全屏打开全屏应用或游戏后，视频平稳暂停并于约 5 秒后保留快照释放显存；退出全屏后瞬时恢复播放且不黑屏。
- **双语即时一致**：通过 `liuguangctl lang zh-Hans` / `en-US` 或 GUI 设置切换后，四端组件界面文本完全一致。

更多专题端到端脚本（Layer 像素校验、Nested Sway 基准测试、DRM Master 抢占自愈等）用法参见 [scripts/e2e/README.md](../scripts/e2e/README.md)。
