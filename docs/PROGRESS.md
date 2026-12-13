# 项目进度与版本演进（v0.4.3）

## 版本里程碑总览

| 版本 | 核心阶段 | 状态 |
|---|---|---|
| **v0.1.x – v0.2.x** | 最初双人格（Wayland + DRM/KMS）守护进程与 IPC 原型 | 已完成（历史归档） |
| **v0.3.0 – v0.3.7** | 跨发行版打包、7 维让路策略、HDR 色调映射与 Rust + GTK4 生态调优 | 已归档（Tag `v0.3.7`） |
| **v0.4.0** | 全面迁移至纯 Zig 0.17.1 + ZUI/Vulkan 1.3 与零拷贝 Vulkan Video 重写 | 已发布（Tag `v0.4.0`） |
| **v0.4.1** | **设置实时生效、VA-API 节点下拉与解码重开、Wayland 层级热切换与并发 `show` CLI** | 已发布（Tag `v0.4.1`） |
| **v0.4.2** | **纸质滤镜（宣纸/棉纸/细颗粒）、GUI 界面动画与安全加固** | 已发布（Tag `v0.4.2`） |
| **v0.4.3（当前）** | **亮度调节全路径修复（0.1–1.5）、GUI 全量切换动效体系打磨与 ZUI 首帧入场修复** | **已发布并验证通过**（Arch/DEB/RPM/源码与二进制 tarball 全量资产同发） |

---

## v0.4.3 更新清单

- **壁纸亮度调节全路径修复（`0.1..=1.5`）**：
  - 修复仅依赖 `wp_alpha_modifier_v1` 导致在无该协议的 Wayland 合成器（如 `niri`）上亮度调节完全失效，以及全平台 `> 1.0`（105%–150%）增亮被 `[0, 1]` 夹断的问题。
  - 在 `nv12_bgra.comp`（SPIR-V 计算着色器，104 字节 `PushParams`）与 `media.zig`（256 项 LUT `applyBrightnessBgr0`）直接实现 `0.1..=1.5` 像素级亮度缩放，覆盖 Vulkan Video（`VkH264Decoder` 与 FFmpeg Vulkan）、FFmpeg 软解 / CUDA、静态图片、`liuguang show` 及 DRM/KMS。
  - 在 `wayland.zig` 增加 `pixel_brightness_applied` 追踪避免与 `wp_alpha_modifier_v1` / DRM `pl_alpha` 双重压暗；对于无 `wp_alpha_modifier_v1` 合成器下的 VA-API 直通 DMA-BUF，补充 1×1 `ARGB8888` 零开销遮罩子面实现 `< 1.0` 压暗兜底；修复静态图在 `set_output_transform` 调整亮度时未重渲染及重复触发转场的问题。

- **GUI 动效语言统一与重塑**：
  - **页面转场**：按导航方向执行 18px 横向滑移与轻微纵向补偿，配合每页独立 Tag 实现旧页面同步淡出与新页面淡入，顶栏标题/副标题随之错峰过渡。
  - **侧栏导航指示胶囊**：在菜单入口间使用克制弹簧曲线平滑迁移（跨页最大位移限幅）。
  - **媒体库卡片**：支持网格/列表视图切换重入、分批错峰缩放位移入场、双向悬停上浮及按压回弹反馈。
  - **详情侧栏与浮层体系**：详情面板横向滑入淡出；命令面板（`Ctrl + K`）、右键菜单、下拉列表、遥测浮层、通知条及各类模态弹窗均配备持久化独立入场时钟（`anim_layer_start_ns`）与关闭淡出，快速连击切换不跳变，并严格受「界面动画」开关控制。
- **ZUI 场景引擎首帧入场修复（`deps/zui/src/scene.zig`）**：修复 `Scene.known()` 在 `begin()`..`end()` 构建期尚未执行 `finish()` 建立标签索引时忽略新建组入场动画的问题，确保首次打开详情、菜单或弹窗即可完整播放入场动效，并补充回归单元测试。
- **元数据同步与敏感信息清理**：同步 Flake / `.SRCINFO` / spec / 双语文档版本至 `0.4.3`，清理 RPM 历史维护者占位域名与本地构建临时目录。

---

## v0.4.2 更新清单

- **纸质滤镜（宣纸 / 棉纸 / 细颗粒）与强度调节**：新增输出级 `paper_filter`（`none` / `xuan` / `cotton` / `grain`）与 `filter_intensity`（`0.0..=1.0`），提供 Vulkan `nv12_bgra.comp` 计算着色器与 CPU 静态图双路径（VA-API/软解路径无法运行时显式置 `filter_bypassed` 标记），GUI 详情页新增四档选项片与强度滑杆，IPC `set_wallpaper` / `set_output_transform` 支持下发并持久化。
- **GUI 动效与安全加固**：新增页面转场、媒体库卡片错峰入场与 hover/press 微交互（`Prefs.animations` 默认开启、设置页可关闭）；收紧 IPC Socket 权限至 `0600` 并加固原子写入与图像尺寸边界校验；同步产出 Arch / DEB / RPM / 源码与通用二进制 tarball 全量发行版资产。
- **Web / ThreeRT 已归档（不随 0.4.2 发行）**：Web（WPE）壁纸与 ThreeRT 3D 壁纸增量已回滚至 v0.4.1 基线并归档，可复原补丁与清单已在本地归档保存（不随仓库分发）；0.4.2 实际增量仅纸质滤镜、GUI 动效与安全加固。

---

## v0.4.1 更新清单

- **GUI 设置实时生效与布局重构**：移除"保存 / 重新读取配置 / 应用设置"按钮行，所有开关、步进、下拉与输入框失焦/回车即刻下发并原子写回配置；将宽文本 `VA-API 节点` 输入框重构为自动扫描 `/dev/dri/renderD*` 与 GPU 厂商标签的对齐下拉框。
- **VA-API 节点/解码偏好热重开**：显式选择 `preferred_decoder = "vaapi"` 或指定 `/dev/dri/renderD*` 节点时立即优先走 VA-API，并在配置变化后安全卸载并重开活动视频通道的解码器。
- **Wayland 层级热切换与并发 `liuguang show` CLI**：新增 `[display].layer`（`bottom` / `background`）、`liuguangctl layer`、`liuguangctl set --layer` 及 GUI 下拉实时切换（`wlr-layer-shell v2+` 热更新与 `v1` 重建兜底）；增强 `liuguang show` 支持视频零拷贝直出、`--layer`、`--namespace`、`--rotation`、`--brightness` 并与守护进程多实例自由并存。
- **暂停卸载零黑屏快照**：修复 `gpu_memory` 显存让路与 `game_running` / `fullscreen` 等暂停卸载时黑屏问题，补齐 Vulkan 帧读回一致性与队列屏障、卸载前 `wl_display_roundtrip` 同步及 0-VRAM 纯 CPU 封面帧兜底。

---

## v0.4.0 核心演进清单

### 1. 纯 Zig 0.17.1 内核重构
- 使用 **Zig 0.17.1** 彻底重写核心库（`src/core`）、守护进程（`src/daemon`）、控制端与原生 ANSI/SGR TUI（`src/ctl`），全面消除 Rust/Cargo、GStreamer、GTK4/libadwaita、Ratatui 运行时包袱。
- 三端 ReleaseFast 产物体积锐减：**守护进程 1.2 MB、GUI 814 KB、CLI/TUI 359 KB**。
- 内置 `zig build check` AST 静态检查防止热路径拷贝与退化，并维持对 v0.3.7 配置文件及 32 个 IPC 方法的无缝兼容。

### 2. 原生 Vulkan Video 零拷贝与低显存管线
- 自研纯 Zig H.264 解析器（`h264.zig`）+ MP4 解复用器（`mp4.zig`）+ `VK_KHR_video_decode_h264` 解码器（`vk_video.zig`）；
- 同时兼容 **COINCIDE**（NVIDIA / Intel 等 DPB 与输出重合）与 **DISTINCT**（AMD RADV 等）硬件能力模型，修复非参考 B 帧 Slot 布局校验与并发队列同步；
- 通过 SPIR-V 计算着色器 `nv12_bgra.spv` 与 2→3 槽 DMA-BUF 导出池直连合成器，将 4K60 H.264 守护进程 VRAM 从 **581 MiB 降至 167 MiB**；
- 保留按需 `dlopen` 加载 VA-API（含 VPP RGB 提升）与 FFmpeg（HEVC/AV1/VP9 + `AVVkFrame` 零拷贝桥接），软解透明兜底。

### 3. ZUI + Vulkan 1.3 Obsidian Crystal 控制面板
- 围绕内嵌 `deps/zui` + Vulkan 1.3 自研构建 **5 页控制中心**（媒体库 / 播放列表 / 显示器 / 设置 / 关于）；
- 支持 Mondrian 4/6 列网格、GPU 惯性滚动、动态壁纸主题色、Wayland 毛玻璃背景（`ext-background-effect-v1`）与单实例互斥；
- 实现可视区域优先 2-pass 异步缩略图调度（96 队列容量 + `.thumb_failed` 退避重试）与 `epoll + eventfd` 零 CPU 空闲架构。

### 4. 安全退出与系统集成打磨
- 修复 Wayland `WaylandHost.deinit()` 销毁顺序导致的关闭段错误，确保 `systemctl --user stop/restart` 稳定 0 coredump；
- 全量接入零分配 `zh-Hans` / `en-US` / `system` 双语切换（`liuguangctl lang` 与 GUI/TUI 同步）；
- 完善 Arch PKGBUILD、Debian `.deb`、RPM `.spec`、Nix Flake 与 GitHub Actions 全套自动化构建校验。

---

## v0.4.x 后续路线规划

1. **Vulkan Video HEVC / AV1 原生直解路径**：在现有 `vk_video.zig` 管线基础上进一步为 HEVC 与 AV1 接入纯 Zig 解析与硬件直解，摆脱高编码格式的 FFmpeg `AVVkFrame` 中转。
2. **多屏异步独立转场**：进一步优化跨异构刷新率（如 165Hz 内屏 + 60Hz 外屏）并发转场时的零阻塞帧时钟隔离。
3. **动态交互与音频频谱插件扩展**：在不增加守护进程基准显存的前提下，探讨可选低开销着色器预设与媒体元信息增强。
