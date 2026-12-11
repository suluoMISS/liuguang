# Arch Linux 打包说明（`makepkg`）

提供两个独立软件包以适应不同部署需求：

| 包名 | 内容 | 说明 |
|---|---|---|
| `liuguang` | `liuguang` 守护进程 + `liuguangctl`（CLI/TUI）、systemd 单元、sysusers、tmpfiles、配置与文档 | Zig 零拷贝引擎，默认 `preferred_decoder = "auto"`（NVIDIA 优先 Vulkan Video，Intel/AMD 支持 VA-API 零拷贝），构建开启 `-Dweb=true`（依赖 `wpewebkit` 支持网页壁纸），并支持在打包时通过 `THREE_RT_SRC` 一并捆绑 `threert-wallpaper` + `runtime.js`，系统服务默认 `disable` |
| `liuguang-gui` | ZUI + Vulkan 1.3 图形控制面板 `liuguang-gui`、桌面项与图标 | 依赖 `liuguang`、`wayland`、`vulkan-icd-loader`、`freetype2`、`harfbuzz`、`fontconfig`、`libxkbcommon`、`libpng` |

## 构建与安装

```bash
# 1. 构建主包与 GUI 包
(cd packaging/arch     && BUILDDIR="$PWD/../../.work/archpkg"     PKGDEST="$PWD/../../dist/arch" makepkg -f)
(cd packaging/arch/gui && BUILDDIR="$PWD/../../../.work/archpkg-gui" PKGDEST="$PWD/../../../dist/arch" makepkg -f)

# 2. 本地安装
sudo pacman -U dist/arch/liuguang-*.pkg.tar.zst dist/arch/liuguang-gui-*.pkg.tar.zst

# 3. 按当前形态启用服务（二选一）：
# 桌面形态：
/usr/share/doc/liuguang/install-user-session.sh
# 无头展示屏形态：
# sudo systemctl enable --now liuguang && sudo usermod -aG liuguang-ctl "$USER"
```

## 卸载

```bash
sudo pacman -Rns liuguang-gui liuguang
```

配置文件 `/etc/liuguang/`、`~/.config/liuguang/` 与壁纸目录 `/srv/wallpapers/` 默认保留。如需彻底清理系统账号可运行 `sudo userdel liuguang; sudo groupdel liuguang-ctl`。
