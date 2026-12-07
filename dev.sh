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

ws_bin=""
vk_inc=""
vk_lib=""
va_lib=""
wp=""
wlr=""

if [[ -d /nix/store ]]; then
    for pat in \
        "/nix/store/*-ffmpeg-9*-dev/lib/pkgconfig" \
        "/nix/store/*-ffmpeg-*-dev/lib/pkgconfig" \
        "/nix/store/*-wayland-1*-dev/lib/pkgconfig" \
        "/nix/store/*-libdrm-2*-dev/lib/pkgconfig" \
        "/nix/store/*-freetype-2*-dev/lib/pkgconfig" \
        "/nix/store/*-harfbuzz-*-dev/lib/pkgconfig" \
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
            [[ -d "$d" ]] || continue
            case "$d" in
                *ryn-ffmpeg-audio*|*mingw*|*darwin*|*aarch64*) continue ;;
            esac
            if [[ "$d" == */share/pkgconfig ]]; then
                pc="${pc:+$pc:}$d"
            else
                add_pc_if_so "$d"
            fi
        done
    done

    ws_path="$(pick_first /nix/store/*-wayland-scanner-*-bin/bin/wayland-scanner || true)"
    [[ -n "$ws_path" ]] && ws_bin="$(dirname "$ws_path")"
    vk_inc="$(pick_first /nix/store/*-vulkan-headers-1.4.*/include /nix/store/*-vulkan-headers-*/include || true)"
    vk_so="$(pick_first /nix/store/*-vulkan-loader-*/lib/libvulkan.so.1 || true)"
    [[ -n "$vk_so" ]] && vk_lib="$(dirname "$vk_so")"
    va_so="$(pick_first /nix/store/*-libva-*/lib/libva-drm.so.2 || true)"
    [[ -n "$va_so" ]] && va_lib="$(dirname "$va_so")"
    wp="$(pick_first /nix/store/*-wayland-protocols-1.50/share/wayland-protocols /nix/store/*-wayland-protocols-1.49/share/wayland-protocols /nix/store/*-wayland-protocols-*/share/wayland-protocols || true)"
    wlr="$(pick_first /nix/store/*-wlr-protocols-*/share/wlr-protocols || true)"
fi

if [[ -z "$wp" ]]; then
    wp="$(pkg-config --variable=pkgdatadir wayland-protocols 2>/dev/null || true)"
    [[ -z "$wp" && -d /usr/share/wayland-protocols ]] && wp="/usr/share/wayland-protocols"
fi
if [[ -z "$wlr" ]]; then
    if [[ -d /usr/share/wlr-protocols ]]; then
        wlr="/usr/share/wlr-protocols"
    else
        wlr="$repo_root/protocols/wlr"
    fi
fi
if [[ -d "$repo_root/deps/zui" ]]; then
    zui_dir="$repo_root/deps/zui"
elif [[ -d "$repo_root/../zui" ]]; then
    zui_dir="$(cd "$repo_root/../zui" && pwd)"
else
    zui_dir="$repo_root/deps/zui"
fi

mkdir -p "$repo_root/.zig-cache"
{
    [[ -n "$pc" ]] && printf 'export PKG_CONFIG_PATH="%s${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"\n' "$pc"
    [[ -n "$ws_bin" ]] && printf 'export PATH="%s:$PATH"\n' "$ws_bin"
    [[ -n "$vk_inc" ]] && printf 'export RYN_VULKAN_INCLUDE="%s"\n' "$vk_inc"
    [[ -n "$vk_lib" ]] && printf 'export LIUGUANG_VULKAN_LOADER_LIB="%s"\n' "$vk_lib"
    [[ -n "$va_lib" ]] && printf 'export LIUGUANG_LIBVA_LIB="%s"\n' "$va_lib"
    [[ -n "$wp" ]] && printf 'export LIUGUANG_WAYLAND_PROTOCOLS="%s"\n' "$wp"
    [[ -n "$wlr" ]] && printf 'export LIUGUANG_WLR_PROTOCOLS="%s"\n' "$wlr"
    printf 'export LIUGUANG_ZUI_DIR="%s"\n' "$zui_dir"
    if [[ -n "$vk_lib" || -n "$va_lib" ]]; then
        ld_extra="${vk_lib}${vk_lib:+${va_lib:+:}}${va_lib}"
        printf 'export LD_LIBRARY_PATH="%s${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"\n' "$ld_extra"
    fi
} > "$cache_file"

# shellcheck disable=SC1090
source "$cache_file"
exec "$@"
