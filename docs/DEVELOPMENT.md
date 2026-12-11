# 开发与构建指南（v0.4.2）

**流光（Liuguang）v0.4.2** 使用 **Zig 0.17.1** 统一构建守护进程（`liuguang`）、控制端（`liuguangctl`）及图形界面（`liuguang-gui`）。

---

## 1. 环境准备

### 安装 Zig 0.17.1

推荐使用官方预编译压缩包解压至 `~/.local/zig-0.17.1` 并软链 `~/.local/bin/zig -> ~/.local/zig-0.17.1/zig`（CI 中通过 `mlugg/setup-zig@v2` 安装 `0.17.1`），或使用 Nix：

```bash
nix develop
```

### 处理 Vulkan 头文件（可选）

`build.zig` 默认检索系统头文件（如 `/usr/include/vulkan/vulkan.h`）。如果目标主机没有安装系统的 `vulkan-headers` 包，可克隆官方仓库并通过环境变量注入：

```bash
git clone --depth 1 https://github.com/KhronosGroup/Vulkan-Headers.git /tmp/Vulkan-Headers
export LIUGUANG_VULKAN_INCLUDE=/tmp/Vulkan-Headers/include
# build.zig 同时兼容 RYN_VULKAN_INCLUDE
```

或使用仓库内置辅助脚本 `./dev.sh`（如存在并指向本地头文件与缓存路径）。

---

## 2. 常用构建命令

```bash
# 完整默认构建（Debug 模式，生成 zig-out/bin/{liuguang,liuguangctl,liuguang-gui}）
zig build

# ReleaseFast 生产构建（体积最优、自动 strip）
zig build -Doptimize=ReleaseFast

# 仅构建守护进程与控制端（无头服务器/无 GUI 依赖场景）
zig build -Doptimize=ReleaseFast -Dgui=false

# 一键构建 ReleaseFast 并执行产物大小 / strip / 关键扩展符号自检
bash scripts/build-release.sh

# 仅构建并测试 GUI 控制面板
bash scripts/build-gui.sh --check
bash scripts/build-gui.sh --release
```

### `build.zig` 支持的构建选项

| 选项 | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `-Doptimize=...` | enum | `Debug` | 标准 Zig 优化等级，发布请使用 `ReleaseFast` |
| `-Dgui=bool` | `bool` | `true` | 是否编译 `liuguang-gui`（`false` 可跳过 freetype/harfbuzz/fontconfig/xkb/png 依赖） |
| `-Ddaemon=bool` | `bool` | `true` | 是否编译 `liuguang` |
| `-Dctl=bool` | `bool` | `true` | 是否编译 `liuguangctl` |
| `-Dweb=bool` | `bool` | `false` | 是否为守护进程启用 WPE WebKit 离屏网页壁纸支持（需系统提供 `wpe-webkit-2.0`） |
| `-Dzui-dir=<path>` | `string` | `""` | 可选覆盖内置 `deps/zui` 目录（等价于环境变量 `LIUGUANG_ZUI_DIR`） |

---

## 3. 测试与质量门禁

### 静态检查与单元测试（`zig build check`）

`zig build check` 一次串联执行以下检查：
1. **零拷贝 AST 静态检查**（扫描热路径是否有不允许的堆/帧拷贝违例）；
2. **`zig fmt --check` 格式校验**；
3. **全模块单元测试**：覆盖 `core`（配置/TOML/路径边界/IPC/双语）、`daemon`（H.264 解析/MP4 解复用/Vulkan Video/VA-API/Policy/转码）、`ctl`（CLI/TUI 状态机）、`gui`（主题/布局/网格/虚拟滚动/状态）。

```bash
zig build check
```

### 完整 CI 门禁与组合构建矩阵（`scripts/ci.sh`）

与 GitHub Actions [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) 对齐，执行：
- 阶段 A：`zig build check`；
- 阶段 B：`scripts/feature-matrix.sh`（验证仅 `ctl`、仅 `daemon`、仅 `gui` 与 `ReleaseFast` 全量组合构建均无条件编译断裂）。

```bash
bash scripts/ci.sh
```

### 无头 Mock 守护进程冒烟验证

不依赖实体显示器或 Wayland 会话即可完整验证后端 → IPC → CLI → TUI 链路：

```bash
TMP="$(mktemp -d)"
mkdir -p "$TMP/media" "$TMP/cache"
printf '[display]\nbackend = "mock"\n[library]\nroot = "%s/media"\nimage_dirs = ["%s/media"]\nvideo_dirs = ["%s/media"]\n' "$TMP" "$TMP" "$TMP" > "$TMP/config.toml"

XDG_CACHE_HOME="$TMP/cache" ./zig-out/bin/liuguang \
  --backend mock --headless --socket "$TMP/control.sock" --config "$TMP/config.toml" --state-file "$TMP/state.json" &
DPID=$!
sleep 0.3

./zig-out/bin/liuguangctl --socket "$TMP/control.sock" status
./zig-out/bin/liuguangctl --socket "$TMP/control.sock" --json status
./zig-out/bin/liuguangctl --socket "$TMP/control.sock" tui --dump 120x36
kill "$DPID"
```

---

## 4. 关键开发约定

1. **只读依赖目录**：`deps/zui/`、`deps/zui-kit/` 与 `protocols/` 除非显式同步上游框架或协议 XML，否则禁止在业务提交中修改。
2. **Wayland 协议绑定**：`build.zig` 在构建期自动调用 `wayland-scanner` 将 `protocols/{wayland,wlr}/*.xml` 生成 C/Zig 绑定并编入静态产物。
3. **Vulkan 校验层调试**：调试 `vk_video.zig` 或 `src/gui/` 时，在确保已安装 `vulkan-validation-layers` 的机器上运行：
   ```bash
   VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation ./zig-out/bin/liuguang --backend wayland
   ```
4. **发布打包脚本**：
   - Arch：`packaging/arch/PKGBUILD`、`packaging/arch/gui/PKGBUILD`
   - Debian：`scripts/deb-build.sh`（`LIUGUANG_WEB=1` 含 WPE 网页壁纸，
     `THREE_RT_SRC=<ThreeRT checkout>` 捆绑 3D sidecar）
   - RPM：`scripts/rpm-build.sh`（Web 默认开启，`--with threert` 需
     `THREE_RT_SRC` 预构建产物）
