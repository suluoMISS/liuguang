# 系统架构设计（v0.4.2）

**流光（Liuguang）v0.4.2** 采用 **Pure Zig 0.17.1** 单仓库多模块架构，核心设计目标是：**极简依赖、极低显存/内存占用、硬解帧零拷贝直通、桌面与大屏模式共享一套稳定内核**。

---

## 1. 模块布局（`src/` & `deps/`）

```text
liuguang/
├── build.zig / build.zig.zon    # Zig 0.17.1 构建脚本与产物定义（liuguang / liuguangctl / liuguang-gui）
├── deps/{zui,zui-kit}/           # vendored ZUI + zui-kit（Vulkan 1.3 / Liquid Glass / WPE WebView，只读依赖）
├── protocols/{wayland,wlr}/     # Wayland 与 wlr-layer-shell / foreign-toplevel / output-power 协议 XML
└── src/
    ├── core/                    # 共享基础库（无图形与解码依赖）
    │   ├── config.zig           # TOML 解析、校验、保留注释的原子回写（saveAtomic）
    │   ├── protocol.zig         # 32 个 IPC 方法签名、协议版本与 NDJSON 编码辅助
    │   ├── ipc.zig              # Unix Domain Socket 客户端连接与服务端监听封装
    │   ├── locale.zig           # 零堆分配内置双语支持（zh-Hans / en-US / system）
    │   ├── loop.zig             # Linux epoll / timerfd / eventfd / signalfd 高效事件循环
    │   ├── pathguard.zig        # 路径规范化与库/白名单根越界守卫
    │   ├── persona.zig          # auto / user / system 人格探测与 XDG / 系统路径路由
    │   ├── proc.zig             # 进程名/cmdline 探测与系统压力/电池读取
    │   └── json_util.zig        # 轻量 JSON 字段提取器
    ├── daemon/                  # 后台壁纸守护进程（liuguang）
    │   ├── main.zig             # 主调度循环、Channel 状态机、32 个 IPC 处理器、转场编排
    │   ├── vk_video.zig         # 纯 Zig Vulkan Video H.264 硬解器 + SPIR-V 计算管线 + DMA-BUF 导出池
    │   ├── h264.zig             # 纯 Zig H.264 Annex-B / AVCC SPS/PPS/Slice/POC/DPB 解析器
    │   ├── mp4.zig              # 纯 Zig MP4/MOV/BMFF 解复用器与静态图快速头信息探测
    │   ├── vaapi.zig            # 按需 dlopen libva/libva-drm 解码与 VPP NV12→RGB 转换
    │   ├── media.zig            # 按需 dlopen FFmpeg 回退解码（HEVC/AV1/VP9/MKV/静态图）与 AVVkFrame 桥接
    │   ├── wayland.zig          # wlr-layer-shell Bottom 壁纸层、分数缩放、DMA-BUF v4、toplevel/power 监控
    │   ├── drm_kms.zig          # 无桌面 DRM/KMS 原子/传统提交、多输出枚举与 DRM Master 自愈
    │   ├── policy.zig           # 7 维让路仲裁（全屏/最大化/熄屏/游戏/显存/电池/手动）与快照释放定时器
    │   ├── library.zig          # 异步后台媒体库扫描、去重与元信息索引
    │   ├── thumb.zig            # 流式/FFmpeg 异步缩略图生成与磁盘 LRU 缓存（上限 256 MiB / 30 天）
    │   └── transcode.zig        # HDR10/HLG 线性光色调映射 + VA-API/NVENC/x264 转码磁盘缓存（2 GiB / 30 天）
    ├── ctl/                     # 控制端工具（liuguangctl）
    │   ├── main.zig             # CLI 参数解析、--json 输出、语言偏好管理
    │   └── tui.zig              # 纯 Zig 原生 ANSI/SGR 5 页终端交互台（无 ncurses/Ratatui 依赖）
    └── gui/                     # 图形控制面板（liuguang-gui）
        ├── main.zig             # ZUI/Vulkan 入口、单实例 flock、ICD 过滤、epoll+eventfd 主循环
        ├── window.zig           # 窗口事件桥接、分数缩放（wp_fractional_scale_v1）与合成器毛玻璃（ext-background-effect-v1）
        ├── ui.zig / pages.zig   # Obsidian Crystal 主题渲染与 5 页 UI 布局
        ├── grid.zig / virtual.zig # Mondrian 4/6 列响应网格与 GPU 平滑惯性滚动
        ├── icons.zig / text.zig # 内置矢量图标 + libpng16 + FreeType/HarfBuzz/Fontconfig 文本排印
        ├── theme.zig            # 深色玻璃配色、基于当前壁纸的动态主题色提取
        ├── state.zig / ipc_worker.zig # 前端状态与异步 IPC / 可见优先缩略图请求线程
        └── self_test.zig        # 无图形会话 UI 布局与回归自测套件
```

---

## 2. 硬解零拷贝视频管线（Vulkan Video 优先）

v0.4.0 默认（`preferred_decoder = "auto"`）在支持 Vulkan Video 的显卡上优先启用**纯 Zig Vulkan Video 管线**，失败时按策略平滑降级至 VA-API 或 FFmpeg：

```text
  [.mp4/.mov 容器]
         │
         ▼  src/daemon/mp4.zig（纯 Zig 解复用，无需 libavformat 启动常驻扫描）
  [H.264 码流 / SPS+PPS]
         │
         ▼  src/daemon/h264.zig（POC / DPB 参考帧槽状态机）
  [VK_KHR_video_decode_h264]
         │  ├── DPB_AND_OUTPUT_COINCIDE（NVIDIA / Intel 等）──▶ DPB 槽兼作解码输出，barrier 至 GENERAL
         │  └── DPB_AND_OUTPUT_DISTINCT（AMD RADV 等）    ──▶ 独立 DPB 与输出图像
         ▼
  [Vulkan Compute 着色器 nv12_bgra.spv]
         │  将 NV12 Y+UV 色彩转换并写回 XRGB8888 / ABGR8888 DMA-BUF
         ▼
  [2→3 槽 DMA-BUF 导出池（DRM_FORMAT_XRGB8888 + modifier）]
         │  零 CPU 拷贝！通过 zwp_linux_dmabuf_v1 / drmModeAddFB2 绑定到显示层
         ▼
  [Wayland Layer Surface / DRM-KMS CRTC]
```

### 关键优化点

1. **COINCIDE 与 DISTINCT 双模式 DPB 支持**：真实 GPU 硬件报告 `COINCIDE` 时（如 NVIDIA RTX 4060、Intel RPL-S），`vk_video.zig` 为非参考 B 帧仍保留合法 `pSetupReferenceSlot` 与 `VK_IMAGE_LAYOUT_VIDEO_DECODE_DPB_KHR`，避免同步校验或驱动报 `VkCmdFail`，并在需要读取同一槽位时于图形队列做 `GENERAL ↔ SHADER_READ_ONLY_OPTIMAL` 同步迁移。
2. **动态按需 `dlopen`**：VA-API（`libva`、`libva-drm`）和 FFmpeg（`libavcodec`、`libavformat`、`libavutil`、`libswscale`）均通过按需动态加载，静态与纯 Wayland+Vulkan H.264 场景下几乎不产生多余内存包袱。
3. **自动超规转码与 HDR 色调映射**：遇到 10-bit HDR10/HLG 或超过显卡硬解上限（如 8K）的素材时，后台 `transcode.zig` 自动完成线性光色调映射（默认 `hable`）并生成 8-bit 硬件友好缓存，下次切回实现毫秒级缓存命中。

---

## 3. 显示双模式（Wayland & DRM/KMS）

### Wayland 桌面人格（`backend = "wayland"`）
- 锚定 `zwlr_layer_shell_v1` 的 `Bottom` 层，铺满每个 `wl_output`，独占键盘聚焦设为 `NONE` 避免抢夺焦点；
- 通过 `wp_fractional_scale_v1` 与 `wp_viewporter` 实现像素级分数缩放对齐（消除 125%/150% 缩放下的黑边或裁切漂移）；
- 通过 `zwp_linux_dmabuf_v1` (v4 feedback) 主动协商与合成器同卡兼容的格式及 modifier；
- 监听 `zwlr_foreign_toplevel_management_v1` 与 `zwlr_output_power_management_v1` 感知全屏、最大化与熄屏状态。

### DRM/KMS 大屏人格（`backend = "drm"`）
- 无 `WAYLAND_DISPLAY` 或显式指定 `backend = "drm"` 时自动切换；
- 枚举 `/dev/dri/card*` 连接器与首选分辨率模式，支持 Atomic 与 Legacy KMS 双路径提交；
- 若其他进程临时占用了 DRM Master，守护进程自动以非阻塞状态进入自愈重试队列，并在对手释放后秒级恢复画面。

---

## 4. 7 维策略仲裁与显存按需释放

`src/daemon/policy.zig` 持续采样以下 7 项状态，任意一条触发暂停时，视频通道立即停止拉帧；若持续超过约 **5 秒** 且当前有足够显示的静止画面，将自动保留全分辨率快照纹理并**销毁解码器以释放显存**；恢复时无缝重开解码器（零黑屏切换）：

| 维度 | 探测机制 | 默认状态 |
|---|---|---|
| `user` | `liuguangctl pause` / GUI 暂停 | 手动控制 |
| `screen_off` | `zwlr_output_power_management_v1` + sysfs DPMS | 开启 |
| `fullscreen` | `zwlr_foreign_toplevel_management_v1`（及 Hyprland 兜底） | 开启 |
| `maximized` | `zwlr_foreign_toplevel_management_v1` 最大化状态 | 关闭（可选） |
| `game_running` | `/proc` 进程扫描（Steam/Proton/`.exe`/gamescope/自定义白黑名单，含迟滞防抖） | 开启 |
| `gpu_memory` | 显存占用百分比上下限滞回（默认 `>85%` 暂停、`<75%` 恢复） | 开启 |
| `battery` | `/sys/class/power_supply` AC/电池切换检测 | 开启 |

另配合 `reduce_load_on_cpu_pressure`（读取 PSI/loadavg）：高 CPU 压力时主动减半提交速率并暂缓下一张预加载。

---

## 5. 异步媒体库、缩略图与控制面板协同

- **守护进程内异步队列**：媒体库全量扫描（`library.zig`）与 256px 缩略图生成（`thumb.zig`）均在独立后台任务完成，避免阻塞主渲染帧时钟。
- **GUI 可见优先调度（`src/gui/pages.zig` + `ipc_worker.zig`）**：滚动媒体库时先将可视区域卡片反向压入 LIFO 队列，再补充前后缓冲区，确保视口左上角首选卡片优先显示；超时或失败自动标记 `.thumb_failed` 并在约 `1.2s` 后触发退避重试。
- **零唤醒空闲**：`liuguang-gui` 与 `liuguang` 均基于 `core.loop` 的 `epoll + eventfd + signalfd` 构建，在静止显示或待机界面下 CPU 占用稳定接近 **0%**。

## 6. 纸质滤镜、Web 壁纸与界面动画（v0.4.2）

- **纸质滤镜**（`paper_filter = none|xuan|cotton|grain` + `filter_intensity`，每输出独立）：
  参数表在 `src/core/config.zig`（`PaperParams`/`paperParamsFor`）。Vulkan 路径在
  `nv12_bgra.comp` 着色器内完成（push 常量扩展，intensity≈0 与原始转换一致）；
  静态图走 CPU 镜像 `applyPaperFilterBgr0`（`src/daemon/media.zig`，两行环形缓冲，
  零拷贝 lint 约束下不做整图拷贝）。VA-API/软件视频路径无法跑滤镜时置
  `paperBypassed` 标记而非静默假装。GUI 详情页有四档选项片 + 强度滑杆，
  IPC `set_wallpaper`/`set_output_transform` 接受两键并持久化。
- **Web 壁纸**（构建期可选 `-Dweb=true`，默认关）：自包含包目录（含 `index.html`）
  在扫描期发为单条 `kind=web` 条目；`src/daemon/media.zig` 的 `WebDecoder` 用
  zui-kit 的 WPE 离屏屏渲染并经现有 dmabuf 通道呈现——实例数据须挂 WPEView
  本体、发布后调 `buffer_rendered` 流控、空 error 会触发上游崩溃须显式设错。
  完整 Web 能力（网络/JS/WebGL/媒体/存储）即 WPE 默认设置；运行时开关为
  `[media] web_enabled`。无头验证在虚拟屏（headless sway）完成。
- **GUI 动效**：`Prefs.animations`（默认开、设置页可关）驱动页面转场
  （tag 900 组 translation+opacity）、库卡片入场 stagger/hover lift/press tone，
  全部复用 zui `Scene.animate`（同滚动 glide 机制），关闭时不建组不建轨道。

## 7. ThreeRT 3D 壁纸（v0.4.2，sidecar）

ThreeRT（three.js WebGPU 离线运行时）以**外置 sidecar 进程**集成：流光不链接其库、
不跑它的 JS，只负责启停与暂停。含 `scene.js` 的自包含包目录在扫描期发为单条
`kind=three` 条目；`setChannelMedia` 校验 Wayland 环境后用
`core.proc.spawnTracked` 拉起 `threert-wallpaper --runtime <runtime.js> --script
<pkg>/scene.js --assets <pkg>/assets --output <name> --layer <layer>
--no-occlusion-pause`，stderr 落到状态目录 `logs/threert-<output>.log`。
二进制与 runtime.js 的解析顺序：`[media] threert_binary`/`threert_runtime`
优先，否则同目录兄弟文件（`siblingBinBuf`）；`scripts/build-release.sh` 在设置
`THREE_RT_SRC` 时构建并打包两者，缺失时 3D 壁纸明确拒绝（`UnsupportedMedia`）。

呈现面互斥：`WlOutput.external` 置位期间 daemon 销毁自身 layer surface
（`WaylandHost.setExternal`），sidecar 独占输出直绘 swapchain；恢复时重建
layer surface 并在首次 commit 前 `wl_surface_attach(ps, null)`——父面残留的
black_buf 若在未配置的 layer surface 上提交会触发 wlroots error 2 并被合成器
断连（setLayer 重建路径有同样的既有修复）。暂停 = SIGSTOP、恢复 = SIGCONT、
暂停超时卸载 = SIGTERM（复用既有 pause/unload 策略通道）；存活巡检每帧
reap，崩溃后 streak<3 自动重生，手动 set_wallpaper 才重置计数。
虚拟屏（headless sway）E2E 已验证：上墙、SIGSTOP 冻结、20s 卸载、切图杀进程、
切回重生、daemon 退出无残留。已知限制：sidecar 的 `--output` 匹配存在上游
竞态（surface 可能落到合成器默认输出），多输出精确定向待上游修复；
本机 Steam 运行时进程会触发游戏检测误暂停（既有行为，与 sidecar 无关，
可用 `detect_games=false` 或 `game_ignore_processes` 规避）。

发行版打包（0.4.2 起与 Arch 同发）：`scripts/deb-build.sh` 与 RPM spec 均支持
`LIUGUANG_WEB=1` / `%bcond_without web` 启用 WPE 后端，并在设置
`THREE_RT_SRC` 时捆绑预构建的 `threert-wallpaper` + `runtime.js`；RPM 中
GUI 为 `liuguang-gui` 子包。未设置 `THREE_RT_SRC` 时 3D 壁纸在对应发行版
明确不可用（`UnsupportedMedia`），网页壁纸则取决于是否以 `-Dweb=true` 构建。
