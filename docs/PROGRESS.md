# 项目进度与演进路线

当前版本：**0.3.7**（协议：`MIT`，主仓库：<https://github.com/suluoMISS/liuguang>）。

## 1. 当前状态（0.3.7）

- **全屏 / 最大化 / 熄屏退出零黑屏与极速恢复**：除显存紧急告警（`GpuMemory` >85%）外，全屏、最大化、熄屏、游戏等暂停在 `5s` 卸载解码管线前先按需回读最后一帧 CPU 快照并释放 DMA-BUF，退出全屏时壁纸层 **0 ms 无黑屏衔接**；对直通 DMA-BUF 回读帧补全旋转/亮度/`fit` 裁切，并将 4K 快照双线性缩至面板物理像素（如 `2560×1600`），避免拉伸/亮度跳变且将暂停期共享内存减半；全屏/最大化激活后以 `150 ms`（`OCCLUDED_RESUME_POLL`）收紧空闲唤醒并加快退出恢复，在途构建/暖机返回时若已重新进入暂停则直接落入 `paused_video_media` 并释放解码器；
- **Vulkan ICD 过滤、导出池收缩与 glibc 堆阈值调优**：单线程启动阶段过滤排除软件 `lvp`/`lavapipe`/`swiftshader`（阻断 `libvulkan_lvp.so` 与 `libLLVM.so` 进入常驻内存）并按显示 GPU 节点厂商收敛 ICD，Vulkan Video 可用时跳过启动期外部 `vainfo` 探测；`VulkanExportPool` `MAX_SLOTS` 由 `5` 降到 `3`，复用最小空闲索引并对超过 `10s` 的第 3 槽自动回收（保留 `2` 槽双缓冲与 `last_slot`）；systemd 单元新增 `MALLOC_TRIM_THRESHOLD_=131072` 与 `MALLOC_MMAP_THRESHOLD_=131072`；同步新增可选开关 `[performance].pause_on_maximized = false` 与修正 `status.decoder` 上报 `vulkan:<codec>(dmabuf)`；

- **FFmpeg Vulkan Video 硬解与显存优化**：新增原生 Vulkan Video（`AV_HWDEVICE_TYPE_VULKAN`）解码 + `VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT` DMA-BUF 导出路径，支持直通 NV12 与 `RgbConverter` 转换链路；采用按需单槽启动（`INITIAL_SLOTS=1`，最多惰性扩至 5 槽）、按节点扩展核对 `H.264/HEVC/AV1/VP9` 能力及失败 60s TTL、`VK_ERROR_DEVICE_LOST` / `VK_TIMEOUT` 失效标记与自动清理，不支持时安静回退 VA-API；
- **HDR10 tone map 精度与 10bit 稳定性修复**：修正 `ffmpeg` `tonemap` 滤镜 `peak` 参数为相对参考白倍数（`peak_nits / reference_white_nits`）、`max_width == 0` 时保留源分辨率、无 VUI 标签 10bit SDR 改用 `zscale=d=error_diffusion,format=yuv420p` 避免 `code 3074` 崩溃、缓存链版本号升为 `FILTER_REVISION = "v3"`、MP4 `colr/nclx` 优先提取视频轨、`Config::validate()` 与 `set_media_options` 事务式校验回滚，以及 `transcode_max_width` 与输出屏幕宽度联动；
- **可见暂停全分辨率快照与 DMA-BUF 及时释放**：桌面可见暂停改为回读最后一帧全分辨率 GPU 像素并释放解码/导出缓冲，恢复后透明切回零拷贝播放；

- **壁纸层改 Bottom，压过桌面壳的 Background 壁纸**：此前与 DMS/Quickshell 等桌面壳的壁纸同为 `WlrLayer.Background`，同层后创建者在上——桌面壳一重启就把壁纸盖住（用户只能靠包装脚本重启 daemon 兜底）。改到 `Bottom`（在 Background 壁纸之上、普通窗口之下）后与创建顺序无关，headless sway 用三层对照 surface 验证过：Background 新 surface 仍在壁纸下，Top 对照正常；
- **重启恢复的壁纸不再被"启动首帧"覆盖**：恢复上次显示状态是异步建管线，而首帧补偿只避让待上屏队列，会在恢复期间先铺一张媒体库首项。现在恢复成功即标记 `primed_first_frame`，且补偿会避让正在后台建管线的视频；
- **桌面兼容性以协议为准，不再猜桌面名**：新增 `liuguang wayland-caps`（探测 `zwlr_layer_shell_v1`，输出 `layer_shell=yes missing=- interfaces=N`），安装脚本改为协议优先；文档明确 KDE Plasma（KWin 6 实现了 `zwlr_layer_shell_v1`）可用，仅 GNOME（Mutter）不支持；
- **游戏识别暂停不再"只生效一次"**：扫描结果消费后曾把常驻扫描通道的接收端丢掉，线程静默退出且不再重建，命中永远到不了确认次数。现在消费不丢通道、只在断连时重建，并补 `csrss.exe`/`lsass.exe` 到 Wine 基础设施过滤，避免只开 Steam/Epic 就误暂停；
- **空闲时更快释放 VA-API 设备缓存**：静态壁纸期间设备缓存闲置回收由 45 秒缩到 15 秒（检查间隔 30 秒→2 秒）；恢复播放走后台建管线，重新初始化的 200–400 ms 不会变成可见停顿；
- **移除合成器专用转译层**：删除 Denial 帧时间线/刷新率匹配代码（`timeline`、`refresh_match`、私有协议 XML 与 CLI），保留通用的提交节拍观测；配置里的旧键 `display.match_content_refresh` 读入后忽略、保存时不再写出。
- **10bit HDR 素材自动转为 SDR 不再截断高光**：10bit HEVC/AV1（HDR10、PQ/BT.2020）走自动转码时，此前直接 `format=yuv420p` 压到 8bit，高光一片死白；现在滤镜链先到线性光再 tone map（默认 `hable`，可选 `mobius`/`reinhard`/`none`），可调 `hdr_peak_nits`、`hdr_reference_white_nits`、`hdr_desaturation`。同一帧实测：naive 直转 `YAVG=170.4 / YMAX=255`（顶死），tone map 后 `YAVG=117.8 / YMAX=186`，缓存产物与参考帧一致（`117.5 / 184`）。色彩元数据从 MP4 `colr/nclx` 与 MKV `Colour` 元素解析，IPC 的 `MediaDetails` 暴露 `color_transfer` / `color_primaries` 与 `is_hdr()`；
- **HDR 转码按屏幕宽度产出、滤镜链提速**：`media.transcode_max_width = 0` 现在是"跟随屏幕"——按该输出的显示宽度转码（源更小不放大），4K 素材在 1440p/1600p 屏上不再白转 4K，缓存体积与解码/合成负担一起下降（真机 4K60 HDR 缓存播放 `dropped_late` 由 169 降到 0）。同一条链把 `zscale`/`tonemap` 放到 1920–2560 的中间分辨率上再收尾缩放，4K HDR 8 秒片段转码 21.5s→7.6s，与"先 tone map 再缩放"的参考帧 SSIM 0.994；
- **补齐 CPU 转码编码器**：新增 `[media].transcode_encoder = "auto" | "gpu" | "cpu"`。此前只有 GPU 编码失败后的兜底分支，用户无法主动选 CPU；现在 `cpu` 直接走 `libx265`/`libx264`（`veryfast`/`crf 20`），`gpu` 明确不回退（适合排查驱动问题），`auto` 保持"先硬件、失败再兜底"。真机验证：`cpu` 时日志编码器为 `libx264`、滤镜链为 tone map 宏块，转码完成后自动播放；
- **HDR/转码设置可配置（GUI + TUI + IPC）**：GUI 设置页新增 HDR 映射、峰值亮度、转码编码器三项；TUI 系统页用 `t` / `e` 即时切换（只改运行时），`S` 落盘；IPC 新增 `get_media_options` / `set_media_options`（未知值回 `INVALID_PARAMS` 并列出可选值），旧 daemon 上 TUI 失败时静默保留默认值；
- **真 HDR10 素材实测通过**：用 Jellyfin 官方测试库的 1080p60 10bit HDR10 片（HEVC 36.8MB / AV1 37.4MB，BT.2020 + PQ）跑完整链路：首次自动转码 19s / 20s（软件解码 + 线性光 tone map + NVENC），之后以缓存 60fps 播放，`presented` 持续增长、`dropped_late` 仅启动 3 帧；缓存帧与"同参数参考帧"（缩放对齐后）**SSIM 0.998**，naive 直转则高光整体压暗。
- **缓存被外部删掉后不再"假命中"**：转码任务在内存里是 `Ready`、产物文件却被清理掉时，`submit` 现在会按 key 重新排队（此前会把不存在的缓存路径交给播放器，表现为切了壁纸没画面）。

- **零门槛桌面首启与 GUI 服务控制**：桌面首次启动自动初始化默认配置与壁纸库目录，GUI 内置 `systemd --user` 启停/自启/初始化面板与一键处理横幅，并支持热加载手工补写的 `[library]` 配置；

- **核心引擎与双形态运行**：一套 Rust 代码支持 Wayland 桌面壁纸层（`user` 人格）与无头 DRM/KMS 展示屏（`system` 人格），两者安装策略与权限严格隔离；
- **零拷贝解码与色彩修正**：完成 `liuguang-vaapi`（FFmpeg VA-API + libva 导出）及合成器兼容用 GPU NV12→RGB 着色器，支持无闪烁实时调节亮度与画面适配；
- **循环重播不再冻结一轮开头**：时间轴重锚改为按队首帧自己的 PTS（`epoch = now − pts`）。此前 `epoch = now` 只在首帧 pts=0 时成立；某些 30fps 素材 seek 回起点后首帧 pts=1.3 s 的情况，会把整轮开头推迟整整一个 pts，真机表现是每播完一轮（约 12 s）冻结 0.3–1.3 秒，且不同素材偏移不同所以"卡顿时间不规律"；
- **高帧率素材不再做无效转换**：VA-API 生产者实现源侧跳帧（`set_drop_horizon`），水位之下的源帧在导出/GPU 转换前丢弃；4K120 源配 60fps 输出时 `dropped_late` 由每秒 45 帧降为 0；
- **显示翻转节拍可观测**：Wayland 后端记录每次 `wl_surface.frame` 回调的间隔与"提交→翻转"延迟，随视频推进日志每 4 秒输出 median/p95/max，用来区分"提交慢"与"合成器/面板慢"；
- **缩略图不再依赖 GStreamer**：PNG 封面走内置流式解码器（边解码边降采样），默认构型即可出图；非 PNG 图片在缺少 GStreamer 时给出明确提示；
- **结构拆分试点与可观测性**：daemon 顶部纯函数族迁至 `daemon/util`（首个拆分落点），`remove_source` 清单有界；TUI 系统页与 GUI 遥测浮层展示缩略图/转码磁盘缓存占用；
- **CI 覆盖补齐**：公开流水线安装 Ubuntu 构建依赖，并新增 GUI 独立 workspace job（GTK4 + libadwaita + xvfb）；
- **五重自动让路与内存控制**：覆盖全屏、游戏进程、显存阈值、电池供电与熄屏暂停，并支持长暂停自动卸载管线、静默 2 秒后释放闲置 `wl_shm` 内存池（动画/播放期间不打洞，避免下一帧重新缺页带来的帧抖动）与缩略图内存压缩；
- **曜晶流光 GUI 与对等 TUI**：
  - `liuguang-gui`（GTK4 + libadwaita）：4/6 列无间隙画报墙排版、侧栏检查器与实时滑杆调节、播放列表、多输出管理、设置与关于弹窗；
  - `liuguangctl tui`（Ratatui）：全面对齐 GUI 的曜晶调色板、顶栏实时遥测与暂停胶囊、媒体兼容性与正在使用状态、亮度及重置快捷键；
- **资源生命周期收口**：缩略图与转码磁盘缓存按预算/年龄后台清理（默认 256 MiB 与 2 GiB，均 30 天），待上屏壁纸队列（64）、等转码自动播放记录（256）与运行时新增来源（256）均有界并回 `BUSY`，daemon 退出走显式 `Runtime::shutdown()` 固定释放顺序；清理结果与当前占用可从 `get_metrics` 的 `thumb_disk_bytes` / `transcode_disk_bytes` 核对，两次扫描之间每 5 分钟兜底巡检一次缩略图缓存；
- **切壁纸少付一次设备探测**：VA-API 渲染节点的能力探测按节点缓存（成功永久、失败 60 秒后重试，设备或驱动重置时自动失效），切换视频壁纸不再重复付 230–350 ms 的 `vaInitialize`，已出过帧的节点直接跳过探测；
- **切换不再先拆后建**：切视频壁纸时新管线（VA 显示/解码器/RGB 转换缓冲，200–400 ms）先在后台开好再原子换手，打开失败时保留原画面；同时不再在切换瞬间丢弃进程级共享 VA 设备（闲置 15 秒才回收），每次切换少付一次 `vaInitialize` + `av_hwdevice_ctx_create`；
- **换壁纸不再占住主线程**：VA-API 建管线（冷启动 1.2s、热 60–140ms 的 `vaInitialize`/`avcodec_open2`/首帧校验）整体搬到 `liuguang-video-open` 后台线程，旧画面持续出帧；代号守卫丢弃过期结果，主线程只做修饰符验收与换手（真机 4–14ms），无可用节点/超时都保留原画面并回落 GStreamer；**换手再等首帧**：播放器准备完先挂在 `pending_warmup`，第一个 `Ready` 帧出现才拆旧管线安装，旧视频一直动到新画面能出帧（真机可见空档由 150–200 ms 降到 1–2 帧，2 秒兜底）；
- **零拷贝路径不再被一次超时永久闩死**：DMA-BUF 导入超时（合成器忙/正在改模式时常见）现在是**可重试的临时错误**——不闩锁、下一 tick 重试；确实被拒才闩锁，并每 20 秒自动解锁重试一次。此前一次 250 ms 超时就会把整条通道永久降到 CPU 拷贝（真机：切几次壁纸后 4K 视频一路发顿，重启才恢复）；
- **主线程不再每 2 秒被 `/proc` 扫描耽误**：游戏进程探测（`performance.detect_games`）原先在主线程每 2 秒扫一次 `/proc`，真机实测单次 8–12 ms——期间 `wl_surface.frame` 回调的派发被推迟，壁纸每 2 秒出现一次 43–47 ms 的保持（帧间隔中位数 33.4 ms，最大值却到 46 ms）。扫描移到 `liuguang-game-scan` 后台线程、结果下一 tick 取回后，同素材同场景的 `gap_max` 从 **46–48 ms 降到 34.2–34.5 ms**（= 5/6 个刷新周期，符合 165 Hz ÷ 30 fps 的理论值）；
- **切壁纸不再现探容器**：库扫描完成后，`liuguang-probe-warm` 后台线程对视频素材预热容器探测缓存（真机 14 个视频 271 ms 完成，不占主线程）；此后 `set_wallpaper` 的受理路径不再付 ffprobe 的 70–140 ms 冷探测，真机 IPC 往返由冷启动的上百毫秒降到 5–9 ms；

- **30/60/120 完整播放（默认）**：`media.video_fps_limit` 默认改为 `0`（跟随源帧率，只受输出刷新率收窄），120 fps 素材不再被历史默认值 60 减半；固定上限仍可显式指定（用于省电），CPU 降载在该基准上再减半；
- **高刷屏节拍可对齐（可选）**：`media.refresh_matched_pacing = true` 时把呈现节奏压到刷新率的整数分频（165 Hz + 30 fps ⇒ 27.5 fps，每帧恒定 6 个刷新周期、慢 8.3%），消除"慢摇一顿一顿"；只接受放慢不超过 10% 的情形，从不提速，默认关闭；
- **帧率与刷新率不匹配可解释**：首次挂上某个视频时，若内容帧率不是输出刷新率的整数倍（如 30 fps 接 165 Hz），日志会给出原因与"切到整数倍刷新率"的建议——这不是丢帧，daemon 侧仍按内容帧率稳定提交；
- **切换瞬间几乎无感**：后台建好的新管线一旦拿到首帧就先提交上屏、再拆旧管线，视频→视频切换的可见空档从约 70–96 ms 降到 10–31 ms（虚拟屏逐帧实测 12 次切换，9 次 ≤31 ms）；
- **首次切视频不用现建 VA 设备**：启动后台线程完成 `vaInitialize` 与 `av_hwdevice_ctx_create`（真机各 190–400 ms），开机后第一次切到视频壁纸的总耗时从约 1.2–3.7 s 降到 176 ms（虚拟屏实测）；
- **切完那一下不再冻住**：旧 VA-API 管线（join 预读线程 + 释放解码器/EGL image/输出池）在主线程要 40–150 ms，以前正好卡在新画面刚上屏之后。现在旧播放器 `pause()` 后交给 `liuguang-video-retire` 后台线程析构，换手这一 tick 的主线程耗时从 37–143 ms 降到 6–17 ms（虚拟屏实测）；
- **开箱即用安装与权限体系**：`scripts/install.sh` 支持环境体检、显式权限申请（`sudo` / `pkexec`）、`CacheDirectory=liuguang` 自动授权、`video/render/liuguang-ctl` 组管理及 Arch/RPM 打包配置。

---

## 2. 后续计划

1. **10bit HEVC / AV1 硬解直通扩展**：在支持的 GPU 驱动与合成器上直接导出 P010 DMA-BUF，减少高色深视频转码需求；
2. **更多桌面环境生态适配**：探索针对非 wlroots 合成器的扩展/插件协议支持与更多发行版软件源打包；
3. **VRR / 按内容切换刷新率**：165 Hz 面板上 30/60/120 fps 都不是整数分频，若合成器开放 VRR 或输出模式切换，可让每帧落点均匀（当前受面板只有 60/165 Hz 两档限制）。
