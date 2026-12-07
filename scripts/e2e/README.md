# 端到端验收脚本（E2E）

这些脚本用**真实二进制 + 真实 Socket** 验证 CLI/TUI/IPC/事件契约，不修改仓库代码，也不属于 `scripts/ci.sh` 的默认无头门禁（它们需要运行中的守护进程、Wayland 会话或真实 DRM 设备）。

| 脚本 | 用途 | 前置条件 |
|---|---|---|
| `headless_ipc.py` | 无显示器（HeadlessReady）下 IPC 正向/负向矩阵 | daemon 在跑，且**当前无已连接输出** |
| `tui_pty.py` | 在 pty 中跑 `liuguangctl tui`，逐页断言 5 个页面渲染、`Q` 退出 | daemon 在跑（真 socket）；`liuguangctl` 在 PATH 或由 `LIUGUANGCTL` 指定 |
| `mock_e2e.py` | 独立 mock 后端实例：set → `WALLPAPER_APPLIED`（`request_id` 对账）→ pause/resume → next → SIGTERM | `liuguang` 在 PATH 或由 `LIUGUANG` 指定；不碰 DRM |
| `competitor_master.py` | 占住 DRM master，用于验证 daemon 的自愈（无显示器也可测） | 对目标 `/dev/dri/cardN` 有读写权限（通常在 `video` 组） |
| `wayland_layer_check.py` | **桌面人格**：layer surface 必须铺满整块输出（像素判据，专防分数缩放覆盖不全回归） | 运行中的 wlr-layer-shell 合成器（niri/sway…）+ `grim` |
| `nested_sway_bench.sh` | **零拷贝基准**：headless sway 里对照 dmabuf 与软回退的 CPU 占用 | `sway`、Mesa、`liuguang`/`liuguangctl` ReleaseFast 构建 |
| `user_persona_check.py` | **用户会话人格**：无参数启动时配置/状态/socket 全落 XDG；`liuguangctl` 免 `--socket` 能连上；退出后 socket 被清理 | 运行中的 Wayland 会话（`WAYLAND_DISPLAY`）+ 两个二进制 |
| `media_matrix.py` | **素材矩阵判据**：每个素材起独立沙箱 daemon，采样 decoder、帧率、丢帧、CPU、VmRSS、循环、pause/resume；参考 `.work/corpus/manifest.json` | `liuguang`/`liuguangctl`（v0.4.0+）、`ffmpeg`/`ffprobe`、Wayland 会话 |

---

## 用法示例

> 构建后所有二进制位于 `./zig-out/bin/`（ReleaseFast 可通过 `zig build -Doptimize=ReleaseFast` 生成）。

```bash
# 1) 无显示器状态（无头测试机默认状态）
LIUGUANG_SOCKET=/run/liuguang/control.sock python3 scripts/e2e/headless_ipc.py

# 2) TUI（真 socket）
LIUGUANGCTL=./zig-out/bin/liuguangctl \
LIUGUANG_SOCKET="$XDG_RUNTIME_DIR/liuguang/control.sock" \
LIUGUANG_SERVICE_CHECK=1 \
python3 scripts/e2e/tui_pty.py

# 3) mock 后端 E2E（不接触 DRM；自建临时目录/socket/state）
LIUGUANG=./zig-out/bin/liuguang LIUGUANGCTL=./zig-out/bin/liuguangctl \
python3 scripts/e2e/mock_e2e.py

# 4) 桌面人格：壁纸层是否铺满（自建临时 config/socket/state，不碰系统 daemon）
LIUGUANG=./zig-out/bin/liuguang LIUGUANGCTL=./zig-out/bin/liuguangctl \
python3 scripts/e2e/wayland_layer_check.py --switch-workspace

#    仅检验判据自身逻辑（不需要合成器）
python3 scripts/e2e/wayland_layer_check.py --self-check

# 5) 用户会话人格（临时 XDG 沙箱，不碰 ~/.config 与 /run）
LIUGUANG=./zig-out/bin/liuguang LIUGUANGCTL=./zig-out/bin/liuguangctl \
python3 scripts/e2e/user_persona_check.py

# 6) 零拷贝基准：headless sway 里对照 dmabuf 与 CPU 回退
LIUGUANG=./zig-out/bin/liuguang LIUGUANGCTL=./zig-out/bin/liuguangctl \
  scripts/e2e/nested_sway_bench.sh --media clip-1080p.mp4 --media clip-4k.mp4 --seconds 15

# 7) DRM master 竞争（两个终端）
LIUGUANG_CARD=/dev/dri/card1 python3 scripts/e2e/competitor_master.py &
sudo systemctl restart liuguang      # 观察 status.master=false + 每 2s 自愈尝试
kill %1                              # SIGTERM → DROP_MASTER → 观察 master 恢复

# 8) 素材矩阵判据（独立沙箱，不碰系统 daemon；素材在 .work/corpus）
scripts/e2e/gen_matrix.sh                    # 重建合成测试矩阵（需 ffmpeg/libx264/libx265）
python3 scripts/e2e/build_media_manifest.py  # 生成 .work/corpus/manifest.json
python3 scripts/e2e/media_matrix.py --list
python3 scripts/e2e/media_matrix.py --only 'smoke-*' --keep --wait-normal \
  --timeout 240 --out .work/matrix/report-small.json

#    只看素材探测、不起 daemon
python3 scripts/e2e/media_matrix.py --dry-run --limit 3
```

### 在无头环境中启动私有 headless sway 进行矩阵压测

```bash
mkdir -p .work/matrix/_sway
printf 'output HEADLESS-1 resolution 1920x1080@60Hz\n' > .work/matrix/_sway/sway.conf
WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=gles2 \
  WLR_HEADLESS_OUTPUTS=1 sway --unsupported-gpu -c .work/matrix/_sway/sway.conf -d \
  > .work/matrix/_sway/sway.log 2>&1 &

# 日志中的 Running compositor on wayland display 'wayland-N' 即为 --wayland-display 参数值
python3 scripts/e2e/media_matrix.py --only 'smoke-*' --keep \
  --wayland-display wayland-3 --dmabuf-rgb always --timeout 240 \
  --environment-note '私有 headless sway，1920x1080@60Hz' \
  --out .work/matrix/report-small.json
```

---

## 环境变量

| 变量 | 默认值 | 说明 |
|---|---|---|
| `LIUGUANG_SOCKET` | `/run/liuguang/control.sock` | daemon 控制 socket |
| `LIUGUANG` | PATH 中的 `liuguang` | daemon 二进制路径（可设为 `./zig-out/bin/liuguang`） |
| `LIUGUANGCTL` | PATH 中的 `liuguangctl` | 控制端二进制路径（可设为 `./zig-out/bin/liuguangctl`） |
| `LIUGUANG_OUTPUT` | 第一个输出 | `wayland_layer_check.py` 目标输出名（如 `eDP-1`） |
| `LIUGUANG_GRIM` | PATH 里的 `grim` | 截图工具路径 |
| `LIUGUANG_CARD` | `/dev/dri/card1` | master 竞争脚本打开的 DRM 设备 |
| `LIUGUANG_SERVICE_CHECK` | 未设置 | `tui_pty.py`：设为 `1` 时用 `systemctl is-active liuguang` 复核服务未被 TUI 退出带崩 |

---

## 判定口径

- 成功路径必须**真的成功**（事件里的 `request_id` 与受理响应一致，状态真的变了）；
- 无法完成的写操作必须返回**明确错误码**（如无输出时的 `UNKNOWN_OUTPUT`），不接受"假受理"；
- 退出码：全部通过 = `0`，任一断言不符 = `1`。
