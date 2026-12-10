#!/usr/bin/env bash
# 构建**部署用** Zig ReleaseFast 产物，并做体积 / debug_info / 解码与 Wayland 符号自检。
#
# 用法：
#   scripts/build-release.sh                       # 构建并自检全部产物（zig-out/bin/）
#   BUILD_GUI=0 scripts/build-release.sh           # 仅构建 daemon + ctl（无头服务器）
#   OUT_DIR=/tmp/liuguang-dist scripts/build-release.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUILD_GUI="${BUILD_GUI:-1}"
MAX_BYTES=$((16 * 1024 * 1024))

run_zig() {
  if [ -x "$ROOT/dev.sh" ]; then
    "$ROOT/dev.sh" zig "$@"
  else
    zig "$@"
  fi
}

gui_flag=true
[ "$BUILD_GUI" = "0" ] && gui_flag=false

web_args=()
[ "${LIUGUANG_WEB:-0}" = "1" ] && web_args+=(-Dweb=true)
echo "==> zig build -Doptimize=ReleaseFast -Dgui=$gui_flag ${web_args[*]:-}"
run_zig build -Doptimize=ReleaseFast -Dgui="$gui_flag" "${web_args[@]}"

status=0

check_binary() {
  local bin="$1"
  [ -f "$bin" ] || { echo "❌ 缺少产物: $bin"; status=1; return; }
  local bytes size_mb kind
  bytes=$(stat -c %s "$bin")
  size_mb=$(awk -v b="$bytes" 'BEGIN{printf "%.2f", b/1048576}')
  kind=$(file -b "$bin" 2>/dev/null || true)
  echo "--- $bin: ${size_mb} MB"

  if [ "$bytes" -gt "$MAX_BYTES" ]; then
    echo "❌ 体积 ${size_mb} MB 超过上限 $((MAX_BYTES / 1048576)) MB（请确认使用了 ReleaseFast 且已 strip）。"
    status=1
  fi
  if printf '%s' "$kind" | grep -q "with debug_info"; then
    echo "❌ 二进制带 debug_info（未 strip）：$kind"
    status=1
  fi
}

# Optional ThreeRT sidecar bundle: set THREE_RT_SRC=<ThreeRT checkout> to build
# threert-wallpaper + runtime.js into zig-out/bin/ next to liuguang (the daemon
# looks up threert-wallpaper as a sibling binary, runtime.js beside it).
if [ -n "${THREE_RT_SRC:-}" ]; then
  echo "==> building ThreeRT sidecar from $THREE_RT_SRC"
  cargo build --release --manifest-path "$THREE_RT_SRC/webgpu/wallpaper/Cargo.toml" \
    && (cd "$THREE_RT_SRC" && node tools/build.ts --renderer webgpu) \
    || { echo "❌ ThreeRT sidecar 构建失败"; exit 1; }
  cp "$THREE_RT_SRC/webgpu/wallpaper/target/release/threert-wallpaper" zig-out/bin/
  cp "$THREE_RT_SRC/out/webgpu/runtime.js" zig-out/bin/
  echo "    bundled: zig-out/bin/threert-wallpaper + zig-out/bin/runtime.js"
else
  echo "==> THREE_RT_SRC 未设置，跳过 ThreeRT sidecar 打包（three 壁纸需手动放 threert-wallpaper + runtime.js 到二进制同目录，或用 threert_binary/threert_runtime 配置项）"
fi

check_binary zig-out/bin/liuguang
check_binary zig-out/bin/liuguangctl
if [ "$BUILD_GUI" != "0" ]; then
  check_binary zig-out/bin/liuguang-gui
fi

# 解码与 Wayland 链路自检：使用 grep -a -F -q 直接检索二进制（避免 set -o pipefail 下 strings|grep -q 的 SIGPIPE 误报）。
missing=0
for token in VK_KHR_video_decode_h264 avcodec_open2 zwlr_layer_shell_v1; do
  if ! grep -a -F -q "$token" zig-out/bin/liuguang; then
    echo "❌ 守护进程中找不到关键符号/扩展名 \`$token\`"
    missing=1
  fi
done
if [ "$missing" -eq 0 ]; then
  echo "✅ 视频解码与 Wayland 壁纸层自检通过（VK_KHR_video_decode_h264 / avcodec_open2 / zwlr_layer_shell_v1）"
else
  status=1
fi

if [ "$status" -ne 0 ]; then
  echo "❌ 部署产物自检失败（见上）。"
  exit 1
fi

echo
echo "✅ 部署产物自检通过。"
echo "   部署（建议先停止已有实例，避免与手工实例抢 DRM master）："
echo "     sudo systemctl stop liuguang 2>/dev/null || true"
echo "     sudo install -m 0755 zig-out/bin/liuguang     /usr/local/bin/liuguang"
echo "     sudo install -m 0755 zig-out/bin/liuguangctl  /usr/local/bin/liuguangctl"
if [ "$BUILD_GUI" != "0" ]; then
  echo "     sudo install -m 0755 zig-out/bin/liuguang-gui /usr/local/bin/liuguang-gui"
fi
if [ -n "${OUT_DIR:-}" ]; then
  mkdir -p "$OUT_DIR"
  install -m 0755 zig-out/bin/liuguang "$OUT_DIR/liuguang"
  install -m 0755 zig-out/bin/liuguangctl "$OUT_DIR/liuguangctl"
  if [ "$BUILD_GUI" != "0" ] && [ -f zig-out/bin/liuguang-gui ]; then
    install -m 0755 zig-out/bin/liuguang-gui "$OUT_DIR/liuguang-gui"
  fi
  echo "   已复制到 $OUT_DIR/"
fi
