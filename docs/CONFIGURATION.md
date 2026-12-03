# 配置参考

流光使用 TOML 格式配置文件，默认路径取决于运行形态（参见 [DEPLOYMENT.md](DEPLOYMENT.md)）：

| 形态 | 配置文件 | 状态文件 | 控制 Socket |
|---|---|---|---|
| **桌面模式（`user`）** | `$XDG_CONFIG_HOME/liuguang/config.toml` | `$XDG_STATE_HOME/liuguang/state.json` | `$XDG_RUNTIME_DIR/liuguang/control.sock` |
| **无桌面模式（`system`）** | `/etc/liuguang/config.toml` | `/var/lib/liuguang/state.json` | `/run/liuguang/control.sock` |

修改后可用守护进程离线校验配置文件合法性：

```bash
liuguang check-config ~/.config/liuguang/config.toml
```

完整带注释示例见 [`config/example.toml`](../config/example.toml)。配置生效优先级为：`命令行参数 > 环境变量 > 配置文件 > 默认值`。GUI/TUI 或 IPC 产生的运行时修改会在确认保存后保留原注释与格式原子写回配置。

---

## `[display]`

| 键 | 默认值 | 说明 |
|---|---|---|
| `backend` | `"auto"` | `auto` / `wayland` / `drm` / `mock`；`auto` 检测到 `WAYLAND_DISPLAY` 优先走桌面层 |
| `device` | `"auto"` | 仅 `drm` 后端有效，指定 `/dev/dri/cardN` 或 `"auto"` 自动选卡 |
| `mode` | `"preferred"` | `preferred` 或 `宽x高[@刷新率]`（Wayland 下跟随合成器当前输出模式） |
| `vsync` | `true` | `drm` 后端启用垂直同步阻塞 flip |

## `[media]`

| 键 | 默认值 | 说明 |
|---|---|---|
| `hardware_decode` | `"auto"` | `auto` / `required` / `disabled` |
| `preferred_decoder` | `"vaapi"` | 解码器策略标识 |
| `video_fps_limit` | `0` | 视频提交帧率上限。`0` = 跟随源帧率、只受输出刷新率收窄（30/60/120 fps 素材都按自身帧率播放）；`1..=240` = 固定上限，会主动跳帧（仅在明确省电时使用）。CPU 降载档位在此基准上再减半 |
| `software_decode_fallback` | `true` | 硬件无法解码时是否允许退回软解（超规格素材建议配合 `transcode`） |
| `video_vaapi` | `"auto"` | `auto` / `off` / `/dev/dri/renderDNN`；同时作用于 Vulkan Video 与 VA-API 渲染节点选择，`auto` 优先挑选与显示同卡的渲染节点 |
| `video_dmabuf_rgb` | `"auto"` | `auto` / `always` / `never`；合成器仅采样亮度平面时自动开启 GPU NV12→RGB 转换 |
| `refresh_matched_pacing` | `false` | 把播放节奏压到刷新率的整数分频（165 Hz + 30 fps ⇒ 27.5 fps，慢 8.3% 但每帧恒定 6 个刷新周期）；只接受“放慢不超过 10%”，从不提速 |
| `transcode` | `"auto"` | `auto` / `off` / ffmpeg 路径；将 8K H.264 / 10bit 转成可硬解缓存 |
| `transcode_max_width` | `0` | 0 为跟随屏幕（按输出显示宽度转码，4K 源在 1440p/1600p 屏不白转 4K）；非 0 时等比限宽转码（如 `3840`，仍受屏幕宽度上限约束） |
| `transcode_crf_or_bitrate` | `"hevc_nvenc -b:v 20M"` | 转码编码器与参数（首词为主编码器，不可用时自动退回 `libx265`） |
| `transcode_encoder` | `"auto"` | 编码器策略：`auto` 先硬编、失败回 CPU；`gpu` 只硬编；`cpu` 只用 `libx265`/`libx264`（没有 NVENC、或不想让硬编抢 GPU 时用） |
| `hdr_tonemap` | `"auto"` | HDR10/HLG 素材转 SDR 时的 tone mapping 曲线：`auto`/`hable`/`mobius`/`reinhard`/`none`。`auto` 对 PQ/HLG 用 Hable；`none` 会直接截断到 8bit（丢高光，仅供排查）；当前转码缓存滤镜版本 `FILTER_REVISION = "v3"` |
| `hdr_peak_nits` | `1000` | 素材母版峰值亮度（合法校验区间 `100..=10000` nits）；主流 HDR10 母版为 1000，越大高光压得越多 |
| `hdr_reference_white_nits` | `100` | SDR 白点对应的 HDR 亮度（合法校验区间 `50..=500` nits），按 ITU-R BT.2408 推荐取 100 |
| `hdr_desaturation` | `1.0` | 高光去饱和强度（有限浮点，合法校验区间 `0.0..=2.0`）；`1.0` 尽量保留色相，`2.0` 接近 ffmpeg 默认（画面偏灰） |
| `allowed_roots` | `[]` | IPC `set_wallpaper` 允许访问的额外白名单根目录（空 = 继承媒体库目录） |

## `[performance]`

| 键 | 默认值 | 说明 |
|---|---|---|
| `preload_next` | `true` | 轮换模式自动预解码下一张图片（全部输出单曲锁定时自动释放预读缓存） |
| `max_cache_mb` | `128` | 预加载解码缓存预算上限（MiB） |
| `frame_queue_size` | `3` | 视频帧队列深度（1–16） |
| `pause_when_display_off` | `true` | 熄屏时暂停视频供给并亮屏恢复 |
| `pause_on_fullscreen` | `true` | 有全屏窗口时自动暂停（需合成器支持 `zwlr_foreign_toplevel_management`；5s 后切全分辨率快照释放显存，退出零黑屏） |
| `pause_on_maximized` | `false` | 可选：有非最小化窗口最大化时自动暂停（5s 后切全分辨率快照释放显存，退出零黑屏） |
| `reduce_load_on_cpu_pressure` | `true` | 高 CPU 压力（PSI / loadavg）时降频减载并暂停预读 |
| `pause_when_gpu_memory_above` | `85` | 显存占用超过该百分比时自动暂停视频（NVIDIA / AMD sysfs，0 = 关闭） |
| `resume_when_gpu_memory_below` | `75` | 显存回落至该百分比以下自动恢复（需小于暂停阈值） |
| `pause_on_battery` | `true` | 笔记本拔电切换电池供电时自动暂停，接通电源自动恢复 |
| `detect_games` | `true` | 探测游戏进程（Steam/Proton/Wine/Lutris/模拟器）运行期间自动让路 |
| `game_processes` | `[]` | 额外补充的游戏进程名子串（不区分大小写） |
| `game_ignore_processes` | `[]` | 强制排除的非游戏特征，优先级最高（例如 `["electron"]`） |

## `[slideshow]` 与 `[library]`

| 段/键 | 默认值 | 说明 |
|---|---|---|
| `slideshow.enabled` | `true` | 是否按间隔自动轮换目录内容（`false` 时只保留手动切换与播放列表轮换） |
| `slideshow.directory` | `"/srv/wallpapers"` | 默认轮换目录，同时自动合并为媒体库来源 |
| `slideshow.interval_seconds` | `600` | 轮换时间间隔（秒） |
| `slideshow.order` | `"shuffle"` | `"sequential"` 或 `"shuffle"` |
| `slideshow.avoid_repeat` | `true` | 避免连续两次播放同一媒体 |
| `library.root` | — | **启用媒体库必填**：所有扫描目录均限制在此根路径内 |
| `library.image_dirs` | `[]` | 图片目录列表 |
| `library.video_dirs` | `[]` | 视频目录列表 |
| `library.recursive` | `true` | 是否递归扫描子目录 |
| `library.max_file_bytes` | `2147483648` | 单文件索引上限（默认 2 GiB） |

## `[transition]` 与 `[outputs."<输出名>"]`

| 段/键 | 默认值 | 说明 |
|---|---|---|
| `transition.enabled` | `true` | 是否开启壁纸切换过渡动画 |
| `transition.effect` | `"fade"` | `fade` / `slide` / `wipe` / `circle` |
| `transition.duration_ms` | `350` | 过渡时长（0–10000 毫秒） |
| `transition.easing` | `"ease-in-out"` | `linear` / `ease-in` / `ease-out` / `ease-in-out` |
| `outputs.<name>.fit` | `"cover"` | `cover`（裁切填充）/ `contain`（完整显示）/ `stretch`（拉伸铺满）/ `center`（居中原始） |
| `outputs.<name>.zoom` | `1.0` | 缩放倍数，区间 `(0, 10]` |
| `outputs.<name>.offset_x` / `offset_y` | `0.0` | 画面输出像素偏移 |
| `outputs.<name>.rotation` | `"0"` | `"0"` / `"90"` / `"180"` / `"270"`（顺时针旋转角度） |
| `outputs.<name>.brightness` | `1.0` | 画面亮度倍率 `0.1..=1.0`（10%–100%，实时生效、无闪烁） |
| `outputs.<name>.fallback_image` | 无 | 视频初始化或解码失败时的静态兜底图片 |

## 环境变量覆盖

| 变量名 | 作用 |
|---|---|
| `LIUGUANG_VIDEO_VAAPI` | 覆盖 `[media].video_vaapi`（`auto` / `off` / 渲染节点路径） |
| `LIUGUANG_VIDEO_VULKAN` | 设为 `0` / `off` / `false` / `no` 时禁用 Vulkan Video 后端并强制回退 VA-API |
| `LIUGUANG_DMABUF_RGB` | 覆盖 `[media].video_dmabuf_rgb`（`auto` / `always` / `never`） |
| `LIUGUANG_TRANSCODE` | 覆盖 `[media].transcode`（如设为 `off`） |
| `LIUGUANG_VIDEO_PREFETCH` | 预读深度覆盖（`0` 退回同步解码链路） |
| `LIUGUANG_THUMB_WORKERS` | 缩略图工作线程数（默认 2，上限 8） |
| `LIUGUANG_RGB_STATS=1` | 在日志输出 GPU RGB 转换分段耗时 |
| `LIUGUANG_VAAPI_PROFILE=1` | 在 stderr 输出 VA-API 管线冷启动阶段耗时 |
| `LIUGUANG_GUI_DEBUG=1` | 开启 GUI 详细调试日志 |
