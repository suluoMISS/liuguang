#!/usr/bin/env bash
# 构建 Liuguang 的 RPM（源码包：Zig 0.17.1，deps/zui 与 protocols/ 已随树内嵌，无需联网）
#
# 用法（Fedora 上普通用户即可，不需要 root）：
#   bash scripts/rpm-build.sh            # 生成 tarball + rpmbuild -ba
#   bash scripts/rpm-build.sh --tarball  # 只生成 tarball（可在无 rpmbuild 的机器上跑）
#   bash scripts/rpm-build.sh --srpm     # 只构建 SRPM（投 COPR / mock 用）
#   RPM_TOPDIR=/somewhere bash scripts/rpm-build.sh    # 指定 _topdir
#
# 设计要点：
#   * 入包内容用 **白名单**，避免带入大体积本地测试素材、.zig-cache/、zig-out/、.git/。
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT=$PWD

VERSION=$(sed -n 's/.*\.version = "\([^"]*\)".*/\1/p' build.zig.zon | head -1)
NAME=liuguang
MODE="${1:-}"

# rpmbuild 的 _topdir 需可写；部分部署环境的 $HOME 只读。
if [ -n "${RPM_TOPDIR:-}" ]; then
    TOPDIR="$RPM_TOPDIR"
elif mkdir -p "$HOME/rpmbuild" 2>/dev/null && [ -w "$HOME/rpmbuild" ]; then
    TOPDIR="$HOME/rpmbuild"
else
    TOPDIR="$ROOT/.rpmbuild"
    echo "[rpm-build] \$HOME 不可写 ⇒ 使用 $TOPDIR（RPM_TOPDIR=... 可覆盖）"
fi

echo "[rpm-build] $NAME $VERSION  topdir=$TOPDIR"

# ------------------------------------------------------------ 1. staging tree
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
PKGDIR="$STAGE/$NAME-$VERSION"
mkdir -p "$PKGDIR"

# 白名单：只有 Zig 构建与打包真正需要的源码和资产
for item in build.zig build.zig.zon build-support deps protocols src config packaging docs dev.sh LICENSE README.md; do
    [ -e "$ROOT/$item" ] || { echo "[rpm-build] 缺少 $item" >&2; exit 1; }
    cp -a "$ROOT/$item" "$PKGDIR/"
done
mkdir -p "$PKGDIR/scripts"
for script in install.sh install-user-session.sh build-gui.sh gen-outputs-config.sh; do
    [ -e "$ROOT/scripts/$script" ] || { echo "[rpm-build] 缺少 scripts/$script" >&2; exit 1; }
    cp -a "$ROOT/scripts/$script" "$PKGDIR/scripts/"
done
# 内部归档与旧版 npm 目录不属于源码包
rm -rf "$PKGDIR/packaging/npm" "$PKGDIR/docs/archive"
# 清理可能残留的构建缓存
find "$PKGDIR" -depth -type d \( -name .zig-cache -o -name zig-out -o -name target \) -prune -exec rm -rf {} +

# ThreeRT sidecar 预构建产物（THREE_RT_SRC 指向 ThreeRT checkout；
# --tarball 纯源码模式不打包预编译产物）
if [ -n "${THREE_RT_SRC:-}" ] && [ "$MODE" != "--tarball" ]; then
    cargo build --release --manifest-path "$THREE_RT_SRC/webgpu/wallpaper/Cargo.toml" \
        && (cd "$THREE_RT_SRC" && node tools/build.ts --renderer webgpu)
    mkdir -p "$PKGDIR/sidecar"
    cp "$THREE_RT_SRC/webgpu/wallpaper/target/release/threert-wallpaper" "$PKGDIR/sidecar/"
    cp "$THREE_RT_SRC/out/webgpu/runtime.js" "$PKGDIR/sidecar/"
    echo "[rpm-build] ThreeRT sidecar 已 staged 到 sidecar/"
fi

mkdir -p "$TOPDIR/SOURCES"
TARBALL="$TOPDIR/SOURCES/$NAME-$VERSION.tar.gz"
tar -C "$STAGE" -czf "$TARBALL" "$NAME-$VERSION"
echo "[rpm-build] tarball: $TARBALL ($(du -h "$TARBALL" | cut -f1))"

[ "$MODE" = "--tarball" ] && { echo "[rpm-build] 只生成 tarball，结束"; exit 0; }

# ------------------------------------------------------------ 2. rpmbuild
command -v rpmbuild >/dev/null || {
    echo "缺少 rpmbuild：sudo dnf install rpm-build rpmdevtools" >&2; exit 1; }

mkdir -p "$TOPDIR"/{BUILD,BUILDROOT,RPMS,SRPMS}
SPEC_ARGS=(-ba)
[ "$MODE" = "--srpm" ] && SPEC_ARGS=(-bs)
[ -n "${THREE_RT_SRC:-}" ] && [ "$MODE" != "--tarball" ] && SPEC_ARGS+=(--with threert)

rpmbuild "${SPEC_ARGS[@]}" --define "_topdir $TOPDIR" \
    "$ROOT/packaging/liuguang.spec" 2>&1 | tail -40

echo
echo "[rpm-build] 产物："
find "$TOPDIR/SRPMS" "$TOPDIR/RPMS" -name "$NAME-$VERSION-*.rpm" -newer "$TARBALL" 2>/dev/null | sed 's/^/  /'
echo "安装： sudo dnf install <上面列出的 rpm>"
echo "查询： rpm -q $NAME && rpm -ql $NAME"
echo "卸载： sudo dnf remove $NAME liuguangctl"
