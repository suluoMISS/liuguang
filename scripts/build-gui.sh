#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
profile=debug
check_only=0
do_install=0
for arg in "$@"; do
    case "$arg" in
        --release) profile=release ;;
        --check) check_only=1 ;;
        --install) do_install=1 ;;
        -h|--help) echo "Usage: scripts/build-gui.sh [--release] [--check] [--install]"; exit 0 ;;
        *) echo "未知参数：$arg" >&2; exit 2 ;;
    esac
done

command -v zig >/dev/null 2>&1 || { echo "缺少 zig 0.17.1" >&2; exit 1; }
if [[ "$check_only" == 1 ]]; then
    "$repo/dev.sh" pkg-config --modversion wayland-client freetype2 harfbuzz fontconfig xkbcommon libpng16
    exit 0
fi

opt=Debug
[[ "$profile" == release ]] && opt=ReleaseFast
(cd "$repo" && "$repo/dev.sh" zig build -Doptimize="$opt" -Ddaemon=false -Dctl=false -Dgui=true)

out_dir="$repo/.work/build-gui/$profile"
mkdir -p "$out_dir"
install -m0755 "$repo/zig-out/bin/liuguang-gui" "$out_dir/liuguang-gui"
echo "完成：$out_dir/liuguang-gui"

if [[ "$do_install" == 1 ]]; then
    bin_dir="$HOME/.local/bin"
    app_dir="$HOME/.local/share/applications"
    icon_dir="$HOME/.local/share/icons/hicolor"
    mkdir -p "$bin_dir" "$app_dir" "$icon_dir/scalable/apps"
    install -m0755 "$out_dir/liuguang-gui" "$bin_dir/liuguang-gui"
    [[ -f "$repo/packaging/liuguang-gui.desktop" ]] && install -m0644 "$repo/packaging/liuguang-gui.desktop" "$app_dir/liuguang-gui.desktop"
    [[ -f "$repo/packaging/icons/liuguang.svg" ]] && install -m0644 "$repo/packaging/icons/liuguang.svg" "$icon_dir/scalable/apps/liuguang.svg"
    for size in 16 24 32 48 64 128 256 512; do
        src_png="$repo/packaging/icons/liuguang-$size.png"
        if [[ -f "$src_png" ]]; then
            mkdir -p "$icon_dir/${size}x${size}/apps"
            install -m0644 "$src_png" "$icon_dir/${size}x${size}/apps/liuguang.png"
        fi
    done
fi
