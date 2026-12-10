#!/usr/bin/env bash
# 构建 Debian/Ubuntu 的 .deb 包（守护进程 / CLI / GUI 三个包，Zig 0.17.1）。
#
# 为什么不用 dpkg-deb：跨发行版构建机上不一定装 dpkg。.deb 本身是 `ar` 归档，
# 结构就是 debian-binary + control.tar.xz + data.tar.xz —— 三条命令就能打出来。
#
# 用法：
#   bash scripts/deb-build.sh            # 构建三个包到 dist/deb/
#   OUT_DIR=/tmp/deb bash scripts/deb-build.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION=$(sed -n 's/.*\.version = "\([^"]*\)".*/\1/p' build.zig.zon | head -1)
REL=1
OUT_DIR="${OUT_DIR:-$ROOT/dist/deb}"
mkdir -p "$OUT_DIR"

run_zig() {
  if [ -x "$ROOT/dev.sh" ]; then
    "$ROOT/dev.sh" zig "$@"
  else
    zig "$@"
  fi
}

web_args=()
[ "${LIUGUANG_WEB:-0}" = "1" ] && web_args+=(-Dweb=true)
echo "==> 构建二进制（Zig ReleaseFast：liuguang / liuguangctl / liuguang-gui）"
run_zig build -Doptimize=ReleaseFast "${web_args[@]}"

WORK=$(mktemp -d /tmp/liuguang-deb.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------- 目录骨架
stage_docs() {
  local pkgdir="$1"
  install -Dm0644 README.md "$pkgdir/usr/share/doc/liuguang/README.md"
  for doc in ARCHITECTURE USAGE CONFIGURATION GUI DEPLOYMENT IPC_PROTOCOL \
             VERIFICATION PROGRESS DEVELOPMENT TUI; do
    [ -f "docs/$doc.md" ] && install -Dm0644 "docs/$doc.md" "$pkgdir/usr/share/doc/liuguang/$doc.md"
  done
  install -Dm0755 scripts/install.sh "$pkgdir/usr/share/doc/liuguang/install.sh"
  install -Dm0755 scripts/install-user-session.sh \
    "$pkgdir/usr/share/doc/liuguang/install-user-session.sh"
  install -Dm0755 scripts/build-gui.sh "$pkgdir/usr/share/doc/liuguang/build-gui.sh"
  install -Dm0644 LICENSE "$pkgdir/usr/share/doc/liuguang/copyright"
}

stage_daemon() {
  local pkgdir="$1"
  install -Dm0755 zig-out/bin/liuguang "$pkgdir/usr/bin/liuguang"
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
  if [ -n "${THREE_RT_SRC:-}" ]; then
    cargo build --release --manifest-path "$THREE_RT_SRC/webgpu/wallpaper/Cargo.toml" \
      && (cd "$THREE_RT_SRC" && node tools/build.ts --renderer webgpu)
    install -Dm0755 "$THREE_RT_SRC/webgpu/wallpaper/target/release/threert-wallpaper" \
      "$pkgdir/usr/bin/threert-wallpaper"
    install -Dm0644 "$THREE_RT_SRC/out/webgpu/runtime.js" "$pkgdir/usr/bin/runtime.js"
  fi
  stage_docs "$pkgdir"
}

stage_ctl() {
  local pkgdir="$1"
  install -Dm0755 zig-out/bin/liuguangctl "$pkgdir/usr/bin/liuguangctl"
}

stage_gui() {
  local pkgdir="$1"
  install -Dm0755 zig-out/bin/liuguang-gui "$pkgdir/usr/bin/liuguang-gui"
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

DAEMON_DEPENDS="libc6, libwayland-client0, libva2, libva-drm2, libvulkan1"
[ "${LIUGUANG_WEB:-0}" = "1" ] && DAEMON_DEPENDS="$DAEMON_DEPENDS, libwpewebkit-2.0-1"

build_deb liuguang amd64 x11 \
  "$DAEMON_DEPENDS" \
  "ffmpeg" \
  "Liuguang 动态壁纸守护进程（Wayland 壁纸层 / DRM-KMS 直出，Zig 零拷贝引擎）" "$D/daemon"

build_deb liuguangctl amd64 utils "libc6" "" \
  "Liuguang 控制端 CLI / TUI（通过 Unix socket 与 liuguang 通信）" "$D/ctl"

build_deb liuguang-gui amd64 x11 \
  "libc6, libwayland-client0, libvulkan1, libfreetype6, libharfbuzz0b, libfontconfig1, libxkbcommon0, libpng16-16 | libpng16-16t64, liuguang" "" \
  "流光（Liuguang）桌面壁纸控制面板（ZUI / Vulkan 1.3；通过 IPC 控制守护进程）" "$D/gui"

echo "==> 完成："
(cd "$OUT_DIR" && ls -l ./*.deb | tail -3)
