#!/usr/bin/env bash
# 构建 Debian/Ubuntu 的 .deb 包（守护进程 / CLI / GUI 三个包）。
#
# 为什么不用 dpkg-deb：构建机（Arch）上没有 dpkg。.deb 本身是 `ar` 归档，
# 结构就是 debian-binary + control.tar.xz + data.tar.xz —— 三条命令就能打出来，
# 比为一台机器装整套 Debian 工具链可靠。
#
# 用法：
#   bash scripts/deb-build.sh            # 构建三个包到 dist/deb/
#   OUT_DIR=/tmp/deb bash scripts/deb-build.sh
#
# 与 Arch 包的差异（有意的）：
#   * 依赖名用 Debian 系的（gstreamer1.0-plugins-*、libgtk-4-1 …）；
#   * 带 vaapi 编译（Debian/Ubuntu 有 ffmpeg 与 libva 开发包）；
#   * GUI 单独成包，避免服务器被拖进 GTK 依赖。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION=$(sed -n 's/^version = "\([^"]*\)"/\1/p' Cargo.toml | head -1)
REL=1
OUT_DIR="${OUT_DIR:-$ROOT/dist/deb}"
mkdir -p "$OUT_DIR"

if [ -z "${CARGO_HOME:-}" ] && [ -d "$ROOT/.cargo-home" ]; then
  export CARGO_HOME="$ROOT/.cargo-home"
fi

echo "==> 构建二进制（liuguang / liuguangctl，vaapi + gstreamer）"
cargo build --release --locked -p liuguang -p liuguangctl --features liuguang/vaapi

echo "==> 构建 GUI（apps/liuguang-gui 是独立 workspace）"
(cd apps/liuguang-gui && cargo build --release --locked)

WORK=$(mktemp -d /tmp/liuguang-deb.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------- 目录骨架
stage_docs() {
  local pkgdir="$1"
  install -Dm0644 README.md "$pkgdir/usr/share/doc/liuguang/README.md"
  for doc in ARCHITECTURE USAGE CONFIGURATION GUI DEPLOYMENT IPC_PROTOCOL \
             VERIFICATION PROGRESS DEVELOPMENT TUI; do
    install -Dm0644 "docs/$doc.md" "$pkgdir/usr/share/doc/liuguang/$doc.md"
  done
  install -Dm0755 scripts/install.sh "$pkgdir/usr/share/doc/liuguang/install.sh"
  install -Dm0755 scripts/install-user-session.sh \
    "$pkgdir/usr/share/doc/liuguang/install-user-session.sh"
  install -Dm0755 scripts/build-gui.sh "$pkgdir/usr/share/doc/liuguang/build-gui.sh"
  install -Dm0644 LICENSE "$pkgdir/usr/share/doc/liuguang/copyright"
}

stage_daemon() {
  local pkgdir="$1"
  install -Dm0755 target/release/liuguang "$pkgdir/usr/bin/liuguang"
  # 单元里 ExecStart 写的是 /usr/local/bin（面向手工部署），包内必须是 /usr/bin。
  sed 's|/usr/local/bin/liuguang|/usr/bin/liuguang|g' packaging/liuguang.service \
    | install -Dm0644 /dev/stdin "$pkgdir/usr/lib/systemd/system/liuguang.service"
  install -Dm0644 packaging/liuguang-user.service \
    "$pkgdir/usr/lib/systemd/user/liuguang.service"
  install -Dm0644 packaging/liuguang.sysusers "$pkgdir/usr/lib/sysusers.d/liuguang.conf"
  install -Dm0644 packaging/liuguang.tmpfiles "$pkgdir/usr/lib/tmpfiles.d/liuguang.conf"
  install -d "$pkgdir/usr/lib/systemd/system-preset"
  printf '# Liuguang：桌面请用 `systemctl --user`（见 docs 里的 install-user-session.sh）。\n# 无头装饰屏机器：`sudo systemctl enable --now liuguang`。\ndisable liuguang.service\n' \
    > "$pkgdir/usr/lib/systemd/system-preset/90-liuguang.preset"
  install -Dm0644 config/example.toml "$pkgdir/etc/liuguang/config.toml"
  install -Dm0644 LICENSE "$pkgdir/usr/share/licenses/liuguang/LICENSE"
  stage_docs "$pkgdir"
}

stage_ctl() {
  local pkgdir="$1"
  install -Dm0755 target/release/liuguangctl "$pkgdir/usr/bin/liuguangctl"
}

stage_gui() {
  local pkgdir="$1"
  install -Dm0755 apps/liuguang-gui/target/release/liuguang-gui \
    "$pkgdir/usr/bin/liuguang-gui"
  install -Dm0644 packaging/liuguang-gui.desktop \
    "$pkgdir/usr/share/applications/liuguang-gui.desktop"
  install -Dm0644 packaging/icons/liuguang.svg \
    "$pkgdir/usr/share/icons/hicolor/scalable/apps/liuguang.svg"
  for size in 16 24 32 48 64 128 256 512; do
    install -Dm0644 "packaging/icons/liuguang-$size.png" \
      "$pkgdir/usr/share/icons/hicolor/${size}x${size}/apps/liuguang.png"
  done
  install -Dm0644 LICENSE "$pkgdir/usr/share/licenses/liuguang-gui/LICENSE"
}

# ---------------------------------------------------------------- 打一个 deb
# $1 包名 $2 架构 $3 Section $4 Depends $5 Recommends $6 Description $7 暂存目录
build_deb() {
  local name="$1" arch="$2" section="$3" depends="$4" recommends="$5"
  local desc="$6" pkgdir="$7"
  local work="$WORK/$name"
  rm -rf "$work"; mkdir -p "$work/control" "$work/data"

  local installed
  installed=$(du -sk "$pkgdir" | cut -f1)

  {
    echo "Package: $name"
    echo "Version: $VERSION-$REL"
    echo "Architecture: $arch"
    echo "Homepage: https://github.com/suluoMISS/liuguang"
    echo "Section: $section"
    echo "Priority: optional"
    echo "Maintainer: suluoMISS <suluoMISS@users.noreply.github.com>"
    echo "Installed-Size: $installed"
    echo "Depends: $depends"
    [ -n "$recommends" ] && echo "Recommends: $recommends"
    echo "Description: $desc"
    echo " Liuguang 流光：Linux 动态壁纸引擎，支持 Wayland 壁纸层与无头 DRM/KMS 直出。"
  } > "$work/control/control"

  cp -a "$pkgdir/." "$work/data/"
  (cd "$work/control" && tar -cJf "$work/control.tar.xz" .)
  (cd "$work/data" && tar -cJf "$work/data.tar.xz" .)
  printf '2.0\n' > "$work/debian-binary"

  local out="$OUT_DIR/${name}_${VERSION}-${REL}_${arch}.deb"
  (cd "$work" && ar rcs "$out" debian-binary control.tar.xz data.tar.xz)
  echo "  -> $out ($(stat -c %s "$out") B)"
}

echo "==> 打包（版本 $VERSION-$REL）"
D="$WORK/pkgs"; mkdir -p "$D"/{daemon,ctl,gui}
stage_daemon "$D/daemon"
stage_ctl "$D/ctl"
stage_gui "$D/gui"

build_deb liuguang amd64 x11 \
  "gstreamer1.0-libav, gstreamer1.0-plugins-bad, gstreamer1.0-plugins-base, gstreamer1.0-plugins-good, libdrm2, libgbm1, libgstreamer1.0-0, libwayland-client0" \
  "gstreamer1.0-vaapi, ffmpeg" \
  "Liuguang 动态壁纸守护进程（Wayland 壁纸层 / DRM-KMS 直出）" "$D/daemon"

build_deb liuguangctl amd64 utils "libc6" "" \
  "Liuguang 控制端 CLI / TUI（通过 Unix socket 与 liuguang 通信）" "$D/ctl"

build_deb liuguang-gui amd64 x11 \
  "libadwaita-1-0, libgdk-pixbuf-2.0-0, libgtk-4-1, liuguang" "" \
  "流光（Liuguang）桌面壁纸配置 GUI（GTK4；通过 IPC 控制守护进程）" "$D/gui"

echo "==> 完成："
(cd "$OUT_DIR" && ls -l ./*.deb | tail -3)
