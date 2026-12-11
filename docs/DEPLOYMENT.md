# 部署与安装指南（v0.4.2）

自 **v0.4.0** 起，**流光（Liuguang）** 使用纯 **Zig 0.17.1** 与 **ZUI + Vulkan 1.3** 构建，不再依赖 Rust、Cargo、GStreamer 或 GTK4/libadwaita。

---

## 1. 系统依赖矩阵

### 运行时依赖

| 发行版 | 守护进程 + 控制端（`liuguang` + `liuguangctl`） | 图形控制面板（`liuguang-gui`，可选） |
|---|---|---|
| **Arch Linux** | `wayland` `libdrm` `libva` `ffmpeg` `vulkan-icd-loader` `wpewebkit`（仅网页壁纸） | `freetype2` `harfbuzz` `fontconfig` `libxkbcommon` `libpng` |
| **Debian / Ubuntu** | `libwayland-client0` `libdrm2` `libva2` `libva-drm2` `libvulkan1` `libavcodec*` `libavformat*` `libavutil*` `libswscale*` `libwpewebkit-2.0-1`（仅网页壁纸） | `libfreetype6` `libharfbuzz0b` `libfontconfig1` `libxkbcommon0` `libpng16-16` |
| **Fedora** | `wayland` `libdrm` `libva` `ffmpeg-free`（或 `ffmpeg`）`vulkan-loader` `wpewebkit`（仅网页壁纸） | `freetype` `harfbuzz` `fontconfig` `libxkbcommon` `libpng` |

> 可选硬件加速：NVIDIA 需匹配 `nvidia-utils`（支持 Vulkan Video）；AMD/Intel 推荐安装 `mesa` / `vulkan-radeon` / `vulkan-intel` 及对应 VA-API 驱动（如 `intel-media-driver`、`libva-mesa-driver`）。若仅使用 Wayland + Vulkan Video H.264 硬解，`ffmpeg` 仍作为 HEVC/AV1/MKV/HDR 转码与缩略图兜底推荐安装。

### 构建期额外依赖（从源码编译时）

- **Zig 编译器**：`0.17.1`（官方 tarball 或发行版包）
- **核心构建工具与头文件**：
  - Arch：`pkgconf wayland wayland-protocols libdrm libva ffmpeg vulkan-headers`（无 GUI 构建可省略下文 GUI 头文件）
  - Debian/Ubuntu：`pkg-config wayland-protocols libwayland-dev libwayland-bin libdrm-dev libva-dev libvulkan-dev libavformat-dev libavcodec-dev libavutil-dev libswscale-dev`
  - Fedora：`pkgconf-pkg-config wayland-devel wayland-protocols-devel libdrm-devel libva-devel vulkan-headers ffmpeg-devel`
- **GUI 构建额外头文件**：
  - Arch：`freetype2 harfbuzz fontconfig libxkbcommon libpng`
  - Debian/Ubuntu：`libfreetype-dev libharfbuzz-dev libfontconfig-dev libxkbcommon-dev libpng-dev`
  - Fedora：`freetype-devel harfbuzz-devel fontconfig-devel libxkbcommon-devel libpng-devel`
- **Web 壁纸构建（可选）**：`wpewebkit` 开发包（pkg-config `wpe-webkit-2.0`；Arch `wpewebkit`、Debian/Ubuntu `libwpewebkit-dev`、Fedora `wpewebkit-devel`），构建时以 `-Dweb=true` 启用；ThreeRT sidecar 打包需 Rust `cargo` 与 `node`（或 `bun`）构建 `runtime.js`，经 `THREE_RT_SRC` 环境变量注入发行版包。

---

## 2. 发行版安装包构建与部署

### Arch Linux（`.pkg.tar.zst`）

```bash
# 使用发布包安装：
sudo pacman -U liuguang-0.4.2-11-x86_64.pkg.tar.zst liuguang-gui-0.4.2-2-x86_64.pkg.tar.zst

# 或从仓库本地打包（详见 packaging/arch/README.md）：
makepkg -p packaging/arch/PKGBUILD -si
makepkg -p packaging/arch/gui/PKGBUILD -si
```

### Debian / Ubuntu（`.deb`）

```bash
bash scripts/deb-build.sh
# 含 WPE 网页壁纸 + ThreeRT sidecar 的完整包：
LIUGUANG_WEB=1 THREE_RT_SRC=/path/to/ThreeRT bash scripts/deb-build.sh
sudo apt install ./dist/deb/liuguang_0.4.2-1_amd64.deb \
                 ./dist/deb/liuguangctl_0.4.2-1_amd64.deb \
                 ./dist/deb/liuguang-gui_0.4.2-1_amd64.deb
```

### Fedora / openSUSE（`.rpm`）

```bash
bash scripts/rpm-build.sh
# 产物位于 ~/rpmbuild/RPMS/x86_64/（RPM_TOPDIR 可覆盖），详见 packaging/RPM.md
sudo dnf install ~/rpmbuild/RPMS/x86_64/liuguang-0.4.2-1.*.x86_64.rpm \
                 ~/rpmbuild/RPMS/x86_64/liuguangctl-0.4.2-1.*.x86_64.rpm \
                 ~/rpmbuild/RPMS/x86_64/liuguang-gui-0.4.2-1.*.x86_64.rpm
# 含 ThreeRT sidecar：THREE_RT_SRC=/path/to/ThreeRT bash scripts/rpm-build.sh
```

### 通用二进制包 / 源码包（`.tar.gz`）

```bash
# 通用二进制包（无需包管理器；含 threert-wallpaper + runtime.js）：
tar xzf liuguang-0.4.2-linux-x86_64.tar.gz
sudo install -m0755 liuguang-0.4.2-linux-x86_64/bin/* /usr/local/bin/

# 源码包（在 Fedora 上构建 RPM；也可直接 zig build）：
tar xzf liuguang-0.4.2.tar.gz && cd liuguang-0.4.2
```

### Nix / NixOS（Flake）

```bash
nix build .#liuguang
nix build .#liuguang-gui
nix develop   # 进入完整 Zig 0.17.1 + Wayland/Vulkan 开发环境
```

---

## 3. 运行人格与 systemd 部署

### 模式 A：Wayland 桌面用户人格（日常桌面推荐）

支持 `zwlr_layer_shell_v1` 的合成器，包括 `niri`、`Sway`、`Hyprland`、`River`、`Wayfire`、`labwc`、`KDE Plasma 6` 等：

```bash
# 1. 检测合成器能力（可选）
liuguang wayland-caps

# 2. 准备个人配置
mkdir -p ~/.config/liuguang
cp /etc/liuguang/config.toml ~/.config/liuguang/config.toml
liuguang check-config ~/.config/liuguang/config.toml

# 3. 启用用户级 systemd 服务
systemctl --user daemon-reload
systemctl --user enable --now liuguang.service
systemctl --user status liuguang.service
```

> 服务模板位于仓库 `packaging/liuguang-user.service`（安装包会自动安装到 `/usr/lib/systemd/user/liuguang.service`）。

### 模式 B：无桌面 DRM/KMS 系统人格（数字标牌 / TTY / 展示机）

在无 Wayland 合成器的纯终端主机运行：

```bash
# 1. 创建专用系统用户或把运行用户加入 video / render 组
sudo cp config/example.toml /etc/liuguang/config.toml
sudo liuguang check-config /etc/liuguang/config.toml

# 2. 启用系统级 systemd 服务（packaging/liuguang.service，安装包会自动安装至 /usr/lib/systemd/system/liuguang.service）
sudo systemctl daemon-reload
sudo systemctl enable --now liuguang.service
```

Systemd 服务模板已预置 `ProtectSystem=strict`、`NoNewPrivileges=true`、`PrivateTmp=true`、`PrivateDevices=false`（按需仅访问 DRM 与 GPU 设备）、`RestrictAddressFamilies=AF_UNIX AF_NETLINK` 等隔离加固配置。

---

## 4. 安全边界说明

- **Unix Socket 权限**：控制 Socket（`$XDG_RUNTIME_DIR/liuguang/control.sock` 或 `/run/liuguang/control.sock`）默认权限为 `0600`（仅同用户进程可连），并在 `ipc.zig` 内校验客户端 `SO_PEERCRED` UID（允许同用户及 `root`，纵深防御）。
- **路径边界（`pathguard.zig`）**：守护进程禁止越界路径与 `..` 目录遍历；媒体库扫描及 IPC `set_wallpaper` 均限制在 `[library].root` 与 `[media].allowed_roots` 之内（注意：Linux 文件系统硬链接到允许目录内的同名 inode 仍可被读取，系统服务部署时请为壁纸目录设置合理的只读/独立分区挂载）。

---

## 5. 常见部署故障排查

| 现象 | 排查方式 |
|---|---|
| `liuguangctl` 报连不上 Socket | 检查 `systemctl --user status liuguang.service`（桌面）或 `systemctl status liuguang`（系统），确认同人格启动 |
| `vulkan:h264` 未启用，走了 `vaapi` 或 `ffmpeg` | 检查 `preferred_decoder` 是否被设成非 `auto`、环境变量 `LIUGUANG_VIDEO_VULKAN`、驱动是否暴露 `VK_KHR_video_decode_h264` |
| 桌面环境 `niri`/`Sway` 刚升级/重启后服务失败次数过多 | 运行 `systemctl --user reset-failed liuguang.service && systemctl --user restart liuguang.service` |
| 缩放 125%/150% 下壁纸尺寸异常 | 运行 `liuguang wayland-caps`，确认合成器已通告 `wp_fractional_scale_v1` 与 `wp_viewporter` |
| GUI 缩略图为空白或超时 | 检查 `[library]` 是否已配置，以及目录读权限、磁盘缓存 `~/.cache/liuguang/thumbs` 是否可写 |
