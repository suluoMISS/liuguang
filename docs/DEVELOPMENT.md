# 开发与贡献指南

## 1. 环境准备

- **Rust**：`1.85+`（edition 2024）
- **工具链与系统依赖**：`pkg-config`、`wayland-client`、`libdrm`、GStreamer 开发包；推荐补充 `libva` + `ffmpeg`（零拷贝与转码）以及 `gtk4` + `libadwaita`（图形界面）。

建议将缓存与构建产物集中放在仓库工作目录下，保持外部环境整洁：

```bash
export CARGO_HOME=$PWD/.cargo-home
export CARGO_TARGET_DIR=$PWD/.work/build
```

---

## 2. 构建命令

```bash
# 1) 守护进程与控制端 CLI/TUI（带 VA-API 零拷贝与 GStreamer 视频链路）
cargo build --release -p liuguang -p liuguangctl --features liuguang/vaapi

# 2) 不含 VA-API 的纯 GStreamer 构型（用于极简依赖环境或 RPM 打包）
cargo build --release -p liuguang -p liuguangctl --features liuguang/gstreamer

# 3) GTK4 + libadwaita 图形界面（独立 workspace）
./scripts/build-gui.sh --release
./scripts/build-gui.sh --release --install   # 安装到 ~/.local/bin 与桌面图标目录
```

---

## 3. Feature 与门禁测试

直接运行不带 `--features` 的 `cargo test --workspace` 只覆盖核心状态机、IPC、TUI 等默认构型；**提交代码前必须同时验证非默认视频/GPU 渲染 feature 矩阵以及图形界面**：

```bash
# 完整工作区门禁（默认构型 + gstreamer / gles 矩阵）
./scripts/ci.sh

# 零拷贝模块与启用 vaapi 的守护进程测试
cargo test -p liuguang-vaapi
cargo test -p liuguang --features vaapi --lib

# GTK4 GUI 检查与单测
(cd apps/liuguang-gui && cargo fmt --all -- --check && cargo clippy --all-targets -- -D warnings && cargo test)
```

---

## 4. 调试环境变量

仅限开发排障时使用：

| 变量 | 用途 |
|---|---|
| `LIUGUANG_VAAPI_PROFILE=1` | 打印 VA-API 冷启动、节点挑选与首帧导出耗时 |
| `LIUGUANG_VIDEO_VULKAN=0` | 关闭 Vulkan Video 后端、强制走 VA-API（用于显存对比与驱动排障；可配合 `cargo run --release -p liuguang-vaapi --example vulkan_probe` / `rgb_convert_probe` 实测） |
| `LIUGUANG_RGB_STATS=1` | 周期性打印 GPU NV12→RGB 转换各阶段耗时 |
| `LIUGUANG_VIDEO_PREFETCH=0..4` | 调整视频解码预读缓冲队列深度（`0` 退回同步拉帧） |
| `LIUGUANG_DMABUF_IMMED=0` | 禁用 `zwp_linux_dmabuf_v1` 同步立即导入 |
| `LIUGUANG_VIDEO_DMABUF=off` | 强制视频回退系统内存共享路径，排查合成器兼容问题 |
| `LIUGUANG_GUI_DEBUG=1` | 输出 GUI 详细交互与缩略图缓存日志 |

---

## 5. 代码约束

1. **`unsafe_code = "deny"`**：工作区及 GUI 默认禁止 `unsafe`；仅 FFI 与少量底层的底层模块按模块/函数作用域申请并附安全注释。
2. **严禁业务代码 `unwrap()` / `expect()`**：非 `#[cfg(test)]` 代码开启了 Clippy `unwrap_used = "deny"` 与 `expect_used = "deny"`，所有运行时错误均应通过 `Result` 优雅降级并向用户返回可操作提示。
3. **`liuguang-core` 纯净边界**：禁止引入 GTK、DRM、GStreamer、Wayland 等重型系统依赖，保证纯逻辑可跨环境快速测试。
4. **中文交互文案**：用户可见提示、状态说明与错误提示统一使用清晰中文，明确告知原因与后续可操作动作。

---

## 6. 本仓库与公开仓库的关系

本仓库（本机开发主线，`main`）与公开仓库
[`suluoMISS/liuguang`](https://github.com/suluoMISS/liuguang)（`public/main`，跟踪
`origin/main`）是**两条独立历史**：本仓库从 `ambient-*` 时代延续，包含完整开发过程与
`docs/archive/` 等内部材料；公开仓库是从某个版本点导出的干净镜像。

因此：

- **不要**把 `main` 直接 `push` 到 `origin`（历史无关，`--force` 会覆盖公开主线与已发布 tag）。
- 发布镜像走 `public/main` 分支（`git branch --track public/main origin/main`，已建好）。
- `origin` 的 push refspec 已限定为 `refs/heads/public/main:refs/heads/main`，
  在 `main` 上误敲 `git push origin` 也只会推 `public/main`。

### CI 覆盖

公开仓库的 GitHub Actions（`.github/workflows/ci.yml`）跑两个 job：

- `checks`：装 `pkg-config` + glib/GStreamer/`gbm`/`libva`/FFmpeg 开发包与
  `gstreamer1.0-vaapi` 后，跑核心 workspace 的 fmt / clippy / test 以及
  gstreamer、gles 两条 feature 矩阵；
- `gui`：装 GTK4、libadwaita、gdk-pixbuf 与 `xvfb`，在 `apps/liuguang-gui`
  （独立 workspace）里跑 fmt / clippy / test（有头用例走 `xvfb-run`）。

本地复现：核心侧 `./scripts/ci.sh`；GUI 侧进 `apps/liuguang-gui` 跑
`cargo fmt --all -- --check && cargo clippy --all-targets -- -D warnings && cargo test`。

### 发布到公开仓库的推荐流程

```bash
# 1) 把要公开的改动以干净提交放进 public/main
git switch public/main
git checkout main -- <要公开的路径...>       # 只取需要的文件，不带内部材料
git status                                    # 确认没有 docs/archive/、.work/ 等
git commit -m "feat: …"

# 2) 本地校验（与 CI 同口径）
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace

# 3) 推送（凭证由本机 gh 提供）
git -c credential.helper='!f() { echo username=x-access-token; echo password='"$(gh auth token)"'; }; f' push origin public/main:main
```

只同步个别文件时，用 `git diff main public/main -- <路径>` 先看差异，再决定取舍；
**永远不要**用 `git push --force` 覆盖公开仓库。
