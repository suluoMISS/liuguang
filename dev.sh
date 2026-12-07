#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cache_file="$repo_root/.zig-cache/dev-env.sh"

if [[ -z "${LIUGUANG_REFRESH_ENV:-}" && -f "$cache_file" ]]; then
    # shellcheck disable=SC1090
    source "$cache_file"
    exec "$@"
fi

pick_first() {
    local p
    for p in "$@"; do
        if [[ -e "$p" ]]; then
            printf '%s' "$p"
            return 0
        fi
    done
    return 1
}

pc=""
add_pc_if_so() {
    local d="$1"
    [[ -d "$d" ]] || return 0
    local f libdir
    for f in "$d"/*.pc; do
        [[ -f "$f" ]] || continue
        libdir=$(PKG_CONFIG_PATH="$d" pkg-config --variable=libdir "$(basename "$f" .pc)" 2>/dev/null || true)
        if [[ -n "$libdir" && -d "$libdir" ]] && compgen -G "$libdir/*.so*" >/dev/null 2>&1; then
            pc="${pc:+$pc:}$d"
            return 0
        fi
    done
}

for pat in \
    "/nix/store/*-ffmpeg-9*-dev/lib/pkgconfig" \
    "/nix/store/*-wayland-1*-dev/lib/pkgconfig" \
    "/nix/store/*-libdrm-2*-dev/lib/pkgconfig" \
    "/nix/store/*-freetype-2*-dev/lib/pkgconfig" \
    "/nix/store/*-harfbuzz-14*-dev/lib/pkgconfig" \
    "/nix/store/*-fontconfig-2*-dev/lib/pkgconfig" \
    "/nix/store/*-libxkbcommon-1*-dev/lib/pkgconfig" \
    "/nix/store/*-libpng-apng-*-dev/lib/pkgconfig" \
    "/nix/store/*-zlib-*-dev/lib/pkgconfig" \
    "/nix/store/*-bzip2-*-dev/lib/pkgconfig" \
    "/nix/store/*-brotli-*-dev/lib/pkgconfig" \
    "/nix/store/*-expat-*-dev/lib/pkgconfig" \
    "/nix/store/*-glib-*-dev/lib/pkgconfig" \
    "/nix/store/*-graphite2-*-dev/lib/pkgconfig" \
    "/nix/store/*-libffi-*-dev/lib/pkgconfig" \
    "/nix/store/*-pcre2-*-dev/lib/pkgconfig" \
    "/nix/store/*-libxml2-*-dev/lib/pkgconfig" \
    "/nix/store/*-libX*-dev/lib/pkgconfig" \
    "/nix/store/*-libxcb-*-dev/lib/pkgconfig" \
    "/nix/store/*-xorgproto-*/share/pkgconfig" \
    "/nix/store/*-xkeyboard-config-*/share/pkgconfig"; do
    for d in $pat; do
        case "$d" in
            *ryn-ffmpeg-audio*|*mingw*|*darwin*|*aarch64*) continue ;;
        esac
        if [[ "$d" == */share/pkgconfig && -d "$d" ]]; then
            pc="${pc:+$pc:}$d"
        else
            add_pc_if_so "$d"
        fi
    done
done

ws_bin="$(dirname "$(pick_first /nix/store/*-wayland-scanner-*-bin/bin/wayland-scanner)")"
vk_inc="$(pick_first /nix/store/*-vulkan-headers-1.4.*/include /nix/store/*-vulkan-headers-*/include)"
vk_lib="$(dirname "$(pick_first /nix/store/*-vulkan-loader-*/lib/libvulkan.so.1)")"
va_lib="$(dirname "$(pick_first /nix/store/*-libva-*/lib/libva-drm.so.2)")"
wp="$(pick_first /nix/store/*-wayland-protocols-1.50/share/wayland-protocols /nix/store/*-wayland-protocols-1.49/share/wayland-protocols /nix/store/*-wayland-protocols-*/share/wayland-protocols)"
wlr="$(pick_first /nix/store/*-wlr-protocols-*/share/wlr-protocols)"
if [[ -d "$repo_root/deps/zui" ]]; then
    zui_dir="$repo_root/deps/zui"
else
    zui_dir="$(cd "$repo_root/../zui" && pwd)"
fi

mkdir -p "$repo_root/.zig-cache"
cat > "$cache_file" <<EOF
export PKG_CONFIG_PATH="$pc"
export PATH="$ws_bin:\$PATH"
export RYN_VULKAN_INCLUDE="$vk_inc"
export LIUGUANG_VULKAN_LOADER_LIB="$vk_lib"
export LIUGUANG_LIBVA_LIB="$va_lib"
export LIUGUANG_WAYLAND_PROTOCOLS="$wp"
export LIUGUANG_WLR_PROTOCOLS="$wlr"
export LIUGUANG_ZUI_DIR="$zui_dir"
export LD_LIBRARY_PATH="$vk_lib:$va_lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
EOF

# shellcheck disable=SC1090
source "$cache_file"
exec "$@"
