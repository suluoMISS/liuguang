# 验收与基准指标

本文记录流光（Liuguang）v0.3.7 的核心验收口径、实测表现与本地复现方式。

## 1. 验收判据

| 维度 | 达标标准 |
|---|---|
| **解码路径** | `liuguangctl status` 报告零拷贝路径（`vulkan:<codec>(dmabuf)` / `vulkan:<codec>(dmabuf-rgb)` 或 `vaapi:nvdec(dmabuf)` / `vaapi:nvdec(dmabuf-rgb)`） |
| **帧率与丢帧** | 实测帧率偏差 ≤5%；稳态 `dropped_late` ≈ 0，`dropped_queue_full = 0` |
| **颜色准确性** | 与 FFmpeg 参考帧逐像素平均绝对误差（MAE）≤ 2.0 |
| **提交健康度** | `present.failures = 0`、`keepalive_len` 有界不泄漏 |
| **单核 CPU 预算** | 1080p60 ≤8%、1440p60 ≤12%、4K60 ≤19%、8K60 ≤35% |
| **图形界面** | 4/6 列曜晶画报墙任意数量（`1..=35` 章节组合）无空洞；`liuguang-gui --self-test` 全绿 |

---

## 2. 实测结果摘要

- **桌面 Wayland 分数缩放**：通过 `scripts/e2e/wayland_layer_check.py` 像素级验证，1.5× 缩放下壁纸层（Bottom）铺满全输出无黑边；
- **4K60 / 4K120 零拷贝播放**：1080p60 单核约 4.5–6%，4K60 单核约 12–19%（`dropped_late=0`），120Hz+ 输出实测可达 **118.6 fps**；
- **GPU NV12→RGB 色彩修正**：针对仅读取亮度平面的合成器，GPU 着色器输出实测 MAE **1.214**（颜色正确且单核保持 ~13.7%）；
- **自动让路叠加仲裁**：全屏、游戏进程、显存阈值（85%/75%）、电池供电及熄屏均独立生效、恢复不误放；
- **Vulkan Video 显存、内存与精度实测（RTX 4060 `/dev/dri/renderD129`，4K60 H.264 播在 `2560×1600@165Hz`）**：
  - 线上守护进程（`0.3.7`）：活跃播放 VRAM 由 `250 MiB` 降至 **`210 MiB`**（`-40 MiB`），`dmabufs` 由 `7` 降至 `3`，`libLLVM`/`libvulkan_lvp`/`libvulkan_intel` 映射为 **`0`**，`status.decoder` 正确报告 `vulkan:h264(dmabuf)`；进入全屏 `5s` 卸载后 `nvidia-smi` 显存归 **`0 MiB`**，底层保留面板裁缩快照实现退出全屏零黑屏；
  - `vulkan_probe` 直通 NV12（600 帧，`max_slots=3`，开启 ICD 过滤与 MALLOC 阈值）：VRAM `185 MiB`、PSS **`141812 kB`**（较 `0.3.6` baseline `163997 kB` 降 `21.7 MiB`）、RSS **`207052 kB`**（较 `245284 kB` 降 `37.3 MiB`）、`dmabuf_fds=1`、`201.4 fps`、`MAE(vs ffmpeg)=1.1274`；
  - `rgb_convert_probe`（Vulkan + EGL RGB，4K→4K）：VRAM `187 MiB`（较 VA-API+EGL `581 MiB` 降 **`394 MiB` / `-67.8%`**），PSS **`227995 kB`**（较 `0.3.6` `269471 kB` 降 `40.5 MiB`），RSS **`318396 kB`**（较 `362468 kB` 降 `43.0 MiB`），`dmabuf_fds=4`、`MAE(vk_rgb vs vaapi_rgb)=0.0000`、`MAE(vk_rgb vs ffmpeg)=1.6119`；
- **HDR10 真素材与滤镜链验证**：
  - Jellyfin 1080p60 10bit HDR10 HEVC/AV1（36.8MB / 37.4MB，PQ + BT.2020）：首次转码 `19s / 20s`、`60 fps` 稳定播放，缩放对齐后与参考帧 `SSIM 0.998`；
  - 合成 1000 nits PQ/BT.2020 验证：`tonemap` 传 `peak=10.000`（`peak_nits / reference_white_nits`）与 `peak=0` 输出亮度分布一致（`YMIN: 21, YAVG: 123.683, YMAX: 194`）；无 VUI 色彩标签 10bit SDR 经 `zscale=d=error_diffusion,format=yuv420p` 正常退出（退出码 `0`）；
- **内存与冷加载优化**：缩略图 worker 并发 + `malloc_trim` 堆回收、`MALLOC_TRIM_THRESHOLD_/MALLOC_MMAP_THRESHOLD_=131072`、全屏/最大化/熄屏/桌面可见暂停统一保留裁缩全分辨率快照并释放 DMA-BUF/解码上下文（仅显存 >85% 紧急卸载直释空白占位）、退出全屏 `150ms` 极速唤醒与在途构建竞态防护，UI 交互延迟保持流畅；
- **全套自动化门禁**：`./scripts/ci.sh`（默认构型 + `gstreamer` / `gles` feature 矩阵）、`liuguang-vaapi`（61 项）、`liuguang --features vaapi --lib`（370 项）、`liuguang-core`（128 项）及 `liuguang-gui`（68 项单测）全部通过。

---

## 3. 快速复现验证

```bash
export CARGO_HOME=$PWD/.cargo-home CARGO_TARGET_DIR=$PWD/.work/build

# 1. 工作区 + Feature 矩阵门禁
./scripts/ci.sh

# 2. GUI 编译、Clippy 与全部单测
(cd apps/liuguang-gui && cargo fmt --all -- --check && cargo clippy --all-targets -- -D warnings && cargo test)

# 3. 首次安装脚本体检与沙箱模拟
./scripts/install.sh --check
./scripts/install.sh --mode user --dry-run

# 4. systemd 单元语法校验
systemd-analyze verify packaging/liuguang.service
systemd-analyze --user verify packaging/liuguang-user.service
```

---

## 4. 已知支持边界

- **合成器支持范围**：桌面模式依赖 `zwlr_layer_shell_v1`（niri / sway / Hyprland / KDE Plasma（KWin）等），原生 GNOME（Mutter）不支持该协议；无桌面设备请使用 `--mode system`（DRM/KMS）。
- **显卡硬件**：端到端高帧率与零拷贝路径已重点在 NVIDIA + Intel 环境下验证；AMD 显存压力读取已通过 sysfs 接入。
- **RPM 构建**：`packaging/liuguang.spec` 随版本同步维护，请在具备 `rpmbuild` 的 Fedora/RHEL 环境构建实测。
