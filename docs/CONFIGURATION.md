# 配置指南（v0.4.2）

**流光（Liuguang）** 使用 TOML 格式配置文件。完整带注释模板位于仓库 [config/example.toml](../config/example.toml)（安装后默认部署至 `/etc/liuguang/config.toml`）。

## 配置文件路径与优先级

### 运行人格（Persona）
- **User（桌面用户人格）**：当存在 `WAYLAND_DISPLAY` 或使用 `--persona user` 时激活：
  - 配置文件：`$XDG_CONFIG_HOME/liuguang/config.toml`（默认 `~/.config/liuguang/config.toml`）
  - 控制 Socket：`$XDG_RUNTIME_DIR/liuguang/control.sock`
  - 运行态文件：`$XDG_STATE_HOME/liuguang/state.json`
  - 语言偏好文件：`$XDG_CONFIG_HOME/liuguang/prefs.toml`
- **System（系统/DRM 大屏人格）**：无桌面会话或指定 `--persona system` 时激活：
  - 配置文件：`/etc/liuguang/config.toml`
  - 控制 Socket：`/run/liuguang/control.sock`
  - 运行态文件：`/var/lib/liuguang/state.json`

也可通过命令行 `--config PATH`、`--socket PATH`、`--state-file PATH` 显式覆盖。通过 GUI 修改设置时会立即实时生效并自动以**保留原注释的原子替换**方式写回配置文件。

---

## 配置校验与生成器

```bash
# 校验配置语法、字段范围与路径安全边界
liuguang check-config ~/.config/liuguang/config.toml

# 根据本机实际连接显示器快速生成 [outputs] 配置段
scripts/gen-outputs-config.sh
```

---

## 全量配置字段说明

### `[display]` — 显示后端

| 字段 | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `backend` | `string` | `"auto"` | `auto`（有 Wayland 用 Wayland，否则 DRM）\| `wayland` \| `drm` \| `mock` |
| `device` | `string` | `"auto"` | DRM 设备路径（如 `/dev/dri/card0`），仅 DRM 模式生效 |
| `mode` | `string` | `"preferred"` | `preferred` 或 `宽x高[@刷新率]`（Wayland 下随合成器当前输出模式） |
| `vsync` | `bool` | `true` | 是否对齐垂直同步展示 |
| `layer` | `string` | `"bottom"` | Wayland `wlr-layer-shell` 壁纸层级：`bottom` \| `background`（支持运行时热切换） |

### `[media]` — 解码、色调映射与转码

| 字段 | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `hardware_decode` | `string` | `"auto"` | `auto` \| `required` \| `disabled`（或 `off`） |
| `preferred_decoder` | `string` | `"auto"` | `auto`（NVIDIA/AMD 优先 Vulkan Video，Intel 优先 VA-API）\| `vulkan` \| `vaapi` \| `vaapi-force` \| `cuda` \| `nvdec` \| `software` |
| `video_fps_limit` | `u32` | `0` | `0` = 跟随源帧率（不超过屏幕刷新率）；正数则限制最大帧率 |
| `mute` | `bool` | `true` | 保留兼容字段（壁纸引擎始终不输出音频） |
| `software_decode_fallback` | `bool` | `true` | 硬解不可用时是否允许自动回退软解 |
| `video_vaapi` | `string` | `"auto"` | `auto` \| `off` \| 指定 render 节点（如 `/dev/dri/renderD129`） |
| `video_dmabuf_rgb` | `string` | `"auto"` | `auto` \| `always` \| `never`，控制是否将 NV12 通过 GPU 着色器转为 XRGB DMA-BUF |
| `refresh_matched_pacing` | `bool` | `false` | 高刷屏下将播放帧率对齐刷新率整数分频以消除抖动 |
| `transcode` | `string` | `"auto"` | `auto`（自动转码超规格/10-bit HDR 素材并缓存）\| `off` \| ffmpeg 可执行文件路径 |
| `transcode_max_width` | `u32` | `0` | `0` = 跟随目标输出宽度等比缩放；非 0 则限定最大宽度 |
| `transcode_crf_or_bitrate` | `string` | `"hevc_nvenc -b:v 20M"` | 首词为编码器，其余参数透传给 ffmpeg；失败自动回退通用编码器 |
| `transcode_encoder` | `string` | `"auto"` | `auto`（GPU 优先）\| `gpu`（仅硬编）\| `cpu`（仅 libx265/libx264） |
| `hdr_tonemap` | `string` | `"auto"` | HDR10/HLG 转 SDR 曲线：`auto` \| `hable` \| `mobius` \| `reinhard` \| `none` |
| `hdr_peak_nits` | `u32` | `1000` | HDR 母版峰值亮度参考（`100..=10000`） |
| `hdr_reference_white_nits` | `u32` | `100` | SDR 白点映射亮度（`50..=500`） |
| `hdr_desaturation` | `f64` | `1.0` | 高光去饱和强度（`0.0..=2.0`） |
| `web_enabled` | `bool` | `true` | 是否允许播放 `kind=web` 网页壁纸包（需以 `-Dweb=true` 构建） |
| `web_interactive` | `bool` | `true` | 是否允许网页壁纸在光标区域接管点击交互（见下文说明） |
| `threert_binary` | `string` | `""` | 外置 `threert-wallpaper` 可执行文件路径（留空则查找同目录兄弟文件） |
| `threert_runtime` | `string` | `""` | ThreeRT `runtime.js` 路径（留空则查找 sidecar 同目录 `runtime.js`） |
| `allowed_roots` | `[]string` | `[]` | IPC `set_wallpaper` 允许访问的额外根目录白名单 |

### `[performance]` — 缓存与 7 维让路策略

| 字段 | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `preload_next` | `bool` | `true` | 轮换时预先准备下一项静态素材 |
| `max_cache_mb` | `u32` | `128` | 内存预加载缓存软上限（MiB） |
| `frame_queue_size` | `u32` | `3` | 视频帧缓冲队列深度（`1..=16`） |
| `pause_when_display_off` | `bool` | `true` | 显示器熄屏时自动暂停拉帧 |
| `pause_on_fullscreen` | `bool` | `true` | 检测到全屏窗口时暂停（约 5 秒后可释放显存） |
| `pause_on_maximized` | `bool` | `false` | 检测到任意非最小化窗口最大化时暂停 |
| `reduce_load_on_cpu_pressure` | `bool` | `true` | CPU 压力升高时降低提交频次并停用预加载 |
| `pause_when_gpu_memory_above` | `u32` | `85` | 显存占用超过该百分比（`0..=100`）时暂停，给游戏/渲染让路 |
| `resume_when_gpu_memory_below` | `u32` | `75` | 显存回落至该百分比以下自动恢复（`0` 或不设则关闭） |
| `detect_games` | `bool` | `true` | 自动识别常见游戏/Proton/Steam/gamescope 进程并暂停 |
| `game_processes` | `[]string` | `[]` | 额外视为游戏的进程关键词（忽略大小写子串匹配） |
| `game_ignore_processes` | `[]string` | `[]` | 明确忽略（不当作游戏）的进程名，如 `["QQ", "chromium"]` |
| `pause_on_battery` | `bool` | `true` | 笔记本断开电源切换电池供电时暂停视频壁纸 |

### `[slideshow]` — 默认轮换列表

| 字段 | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `enabled` | `bool` | `true` | 是否开启目录自动轮换（不影响单个播放列表内置定时） |
| `directory` | `string` | - | 默认壁纸目录路径 |
| `interval_seconds` | `u64` | `600` | 轮换间隔（秒） |
| `order` | `string` | `"shuffle"` | `shuffle` \| `sequential` |
| `avoid_repeat` | `bool` | `true` | 随机轮换时尽量避免连续重复 |

### `[library]` — 媒体库与安全边界（强烈建议配置）

> 若省略整个 `[library]` 段，`list_media` / `list_sources` 将无法提供媒体目录并提示未配置，但 `[slideshow].directory` 仍作为单源展示。

| 字段 | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `root` | `string` | - | 允许根路径（所有扫描源与文件必须在其之下） |
| `image_dirs` | `[]string` | `[]` | 图片目录列表（支持相对 `root` 的路径） |
| `video_dirs` | `[]string` | `[]` | 视频目录列表（图片和视频可指向同一目录，系统按扩展名自动分类并去重） |
| `recursive` | `bool` | `true` | 是否递归扫描子目录 |
| `allowed_extensions` | `[]string` | `[]` | 留空使用默认支持（png/jpg/jpeg/webp/bmp/gif + mp4/mkv/webm/mov） |
| `max_file_bytes` | `u64` | `2147483648` | 单文件大小上限（字节，`0` 表示不限制） |

同时支持多个额外来源条目：

```toml
[[library.sources]]
path = "/srv/wallpapers/extra"
kind = "all"       # image | video | all | mixed
recursive = true
```

### `[transition]` — 转场效果

| 字段 | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `enabled` | `bool` | `true` | 是否启用切换转场动画 |
| `effect` | `string` | `"fade"` | `fade` \| `slide` \| `wipe` \| `circle` \| `random` \| `none` |
| `duration_ms` | `u32` | `350` | 转场耗时（毫秒，`0..=10000`） |
| `easing` | `string` | `"ease-in-out"` | `linear` \| `ease-in` \| `ease-out` \| `ease-in-out` |
| `direction` | `string` | `"left"` | `left` \| `right` \| `up` \| `down`（用于 `slide` / `wipe`） |

### `[outputs."<输出名>"]` — 逐输出个性化设置

输出名以 `liuguangctl outputs` 返回结果为准（如 `DP-1`、`eDP-1`、`HDMI-A-1`）：

| 字段 | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `fit` | `string` | `"cover"` | `cover` \| `contain` \| `stretch` \| `center` |
| `zoom` | `f64` | `1.0` | 缩放倍率（`(0, 10.0]`） |
| `offset_x` / `offset_y` | `f64` | `0.0` | 像素偏移 |
| `rotation` | `string` | `"0"` | 顺时针旋转角度：`"0"` \| `"90"` \| `"180"` \| `"270"`（兼容无引号数字） |
| `brightness` | `f64` | `1.0` | 画面亮度倍率（`0.1..=1.5`，支持实时热更新） |
| `paper_filter` | `string` | `"none"` | 纸质滤镜：`none` \| `xuan`（宣纸）\| `cotton`（棉纸）\| `grain`（细颗粒） |
| `filter_intensity` | `f64` | `1.0` | 纸质滤镜强度缩放（`0.0..=1.0`） |
| `fallback_image` | `string` | - | 无播放源或失败时的静态兜底图片 |
| `media_directory` | `string` | - | 覆盖该输出独立的轮换目录 |
| `interval_seconds` | `u64` | - | 覆盖该输出独立轮换间隔 |
| `order` | `string` | - | 覆盖该输出独立顺序 |

### `[playlists]`、`[ipc]` 与 `[runtime]`

- `[[playlists]]`：由 GUI/TUI/IPC 自动维护，支持字段 `id`、`name`、`entries`、`order`（`sequential` \| `shuffle` \| `random`）、`interval_seconds`、`video_end`（`next` \| `loop`）、`avoid_repeat`、`output`。
- `[ipc].socket_path` / `[runtime].state_file`：显式覆盖控制 Socket 或状态持久化路径（支持旧版本 v0.3.x 顶层兼容键，如 `[static_wallpaper]`、`[language].locale`）。

---

### ThreeRT 3D 壁纸（`[media]`）

含 `scene.js` 的自包含包目录会被识别为 3D 壁纸（kind=three），由外置
`threert-wallpaper` sidecar 呈现（流光只管启停/暂停）。两个可选键指定
sidecar 位置，留空则找 `liuguang` 同目录的兄弟文件：

```toml
threert_binary = "/usr/bin/threert-wallpaper"   # 默认同目录兄弟文件
threert_runtime = "/usr/share/liuguang/runtime.js"  # 默认 binary 同目录 runtime.js
```

sidecar 缺失时 3D 壁纸明确拒绝播放；打包时可用 `THREE_RT_SRC` 环境变量让
`scripts/build-release.sh` 自动构建并捆绑 sidecar + runtime.js。
构建期 `-Dweb=true` 的 WPE Web 壁纸与本节无关（那是 webpage 包，kind=web）。

相关 `[media]` / 输出级键：

- `web_enabled`（默认 `true`）：关闭后拒绝 kind=web 网页包。
- `web_interactive`（默认 `true`）：为 true 时网页壁纸接管光标区域点击（可点网页控件），代价是同层下方桌面控件点不到；false 时点击直达桌面。在 niri 上背景层按其 backdrop 规则不可点击，请使用 bottom 层。
- `paper_filter`（默认 `none`）：纸质滤镜，设在对应输出的 `[outputs."<输出名>"]` 段中（或经 GUI 详情页 / IPC `set_output_transform`）。取值 `none` / `xuan`（宣纸）/ `cotton`（棉纸）/ `grain`（细颗粒）。
- `filter_intensity`（默认 `1.0`）：纸滤镜强度缩放，范围 0.0–1.0。

## 环境变量速查

### 运行时变量

| 变量 | 可选值 | 说明 |
|---|---|---|
| `LIUGUANG_LANG` | `zh-Hans` / `en-US` / `system` | 覆盖 CLI / TUI / GUI / Daemon 默认界面语言 |
| `LIUGUANG_VIDEO_VULKAN` | `off` / `0` / `false` | 显式禁用纯 Zig Vulkan Video 硬解 |
| `LIUGUANG_VIDEO_VAAPI` | `auto` / `off` / `/dev/dri/renderD*` | 覆盖配置文件的 VA-API 策略或指定渲染节点 |
| `LIUGUANG_DMABUF_RGB` | `auto` / `always` / `never` | 覆盖 NV12 → XRGB DMA-BUF 转换策略 |
| `LIUGUANG_TRANSCODE` | `auto` / `off` / ffmpeg 路径 | 临时关闭或指定转码使用的 ffmpeg 路径 |

### 构建期变量（供 `build.zig` 使用）

| 变量 | 说明 |
|---|---|
| `LIUGUANG_VULKAN_INCLUDE` / `RYN_VULKAN_INCLUDE` | 指定包含 `vulkan/vulkan.h` 的头文件根目录 |
| `LIUGUANG_WAYLAND_PROTOCOLS` | 自定义系统 `wayland-protocols` 路径 |
| `LIUGUANG_WLR_PROTOCOLS` | 自定义 wlr 协议路径（默认使用仓库内 `protocols/wlr`） |
| `LIUGUANG_ZUI_DIR` | 覆盖默认的内置 `deps/zui` 目录 |
| `LIUGUANG_LIBVA_LIB` / `LIUGUANG_VULKAN_LOADER_LIB` | 为 Nix / 非标准系统补充动态库 rpath 搜索路径 |
