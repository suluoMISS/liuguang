#!/usr/bin/env bash
# ENV-B：真实 denial 会话（eDP-1 2560x1600@165，NVIDIA renderD129）真机确认子集。
#
# 前置：系统 liuguang.service 运行中（真实环境），屏幕可能处于 DPMS 熄屏。
# 每条素材前用 scripts/e2e/wake_input.py 唤醒屏幕；采样期间保持系统 daemon 运行。
# 输出：.work/matrix/env-b/<slug>.json（每条一个文件），最后汇总由
#       scripts/e2e/summarize_matrix.py 读取。
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1

OUT=.work/matrix/env-b
mkdir -p "$OUT"
DISP=${ENV_B_DISPLAY:-wayland-1}
NOTE="ENV-B: real denial session eDP-1 2560x1600@165 (${DISP}), NVIDIA renderD129, arm=auto, no-load-shed, system liuguang running"

# 确保系统 daemon 在跑（ENV-A 隔离时停过），并等它稳定。
systemctl --user start liuguang 2>/dev/null || true
sleep 2
systemctl --user is-active liuguang || echo "警告：liuguang.service 未运行（继续，报告里注明）"

wake() {
  python3 scripts/e2e/wake_input.py >/dev/null 2>&1 || true
}

run_item() {
  local slug="$1"; shift
  local only="$1"; shift
  local media_dir="$1"; shift
  echo "=== ${slug}  ($(date +%H:%M:%S))"
  wake; sleep 1
  python3 scripts/e2e/media_matrix.py \
    --media-dir "$media_dir" \
    --only "$only" \
    --no-rgb-arm --no-load-shed \
    --wayland-display "$DISP" \
    --dmabuf-rgb auto --fps-limit 120 --timeout 240 \
    --keep --work-root .work/matrix/runs \
    --environment-note "$NOTE" \
    --out "$OUT/${slug}.json" 2>&1 | tail -6
  wake
}

HOYO="$HOME/Pictures/Wallpapers/hoyo"
SYN=".work/corpus/matrix"
# 4K/8K 上采样、120fps 补帧、AV1 对照都是派生件，已迁出用户壁纸库
DER=".work/corpus/hoyo-derived"

# 真机子集（captain 2026-11-22 口径）：120fps 只能在 >=120Hz 的真实输出上验证，
# 因此必须包含 1080p120 h264 与 2160p120 hevc 两条；其余为常规放行项 + 已知边界/缺陷项。
run_item 1080p30-h264           'genshin-anastasya-1080p30*'                   "$HOYO"
run_item 2160p60-h264-upscaled  'genshin-raiden-shogun-2160p60-h264-upscaled*'  "$DER"
run_item 2160p60-hevc-upscaled  'genshin-furina-2160p60-hevc-upscaled*'         "$DER"
run_item 8k60-hevc              'genshin-raiden-shogun-4320p60-hevc*'          "$DER"
run_item 8k120-hevc             'genshin-raiden-shogun-4320p120-hevc*'         "$DER"
run_item 1080p120-h264-real     'zzz-ellen-1080p120-h264*'                     "$DER"
run_item 2160p120-hevc-real     'genshin-furina-2160p120-hevc*'                "$DER"
run_item av1-1080p60            'genshin-raiden-shogun-1080p60-av1-control*'   "$DER"
run_item 8k30-h264-synth        'matrix-7680x4320-30fps-h264*'                 "$SYN"
run_item 2160p30-hevc-10bit     'matrix-3840x2160-30fps-hevc-10bit-p010*'      "$SYN"

echo "=== ENV-B 完成 $(date +%H:%M:%S)；屏幕当前状态："
denialctl outputs 2>&1 | head -3
