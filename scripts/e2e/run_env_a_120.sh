#!/usr/bin/env bash
# ENV-A 120Hz 段：11 条 120fps 素材（never 臂全量 + always 臂子集）。
# 需要私有 headless sway 2560x1600@120 在 wayland-5 上运行。
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1

OUT=.work/matrix/env-a
DISP=${ENV_A120_DISPLAY:-wayland-5}
NOTE_NEVER="ENV-A: headless sway 2560x1600@120 (${DISP}), NVIDIA EGL gles2, arm=never, no-load-shed"
NOTE_ALWAYS="ENV-A: headless sway 2560x1600@120 (${DISP}), NVIDIA EGL gles2, arm=always 子集, no-load-shed"
SYN=.work/corpus/matrix
HOYO="$HOME/Pictures/Wallpapers/hoyo"
# 120fps 素材全是派生件（fps_synth），已迁出用户壁纸库
DER=.work/corpus/hoyo-derived
COMMON=(--no-rgb-arm --no-load-shed --fps-limit 120 --timeout 240 --keep --work-root .work/matrix/runs --wayland-display "$DISP")

echo "=== A3 synthetic never  $(date +%H:%M:%S)"
python3 scripts/e2e/media_matrix.py --media-dir "$SYN" "${COMMON[@]}" \
  --dmabuf-rgb never --expected-decoder "vaapi:nvdec(dmabuf)" --environment-note "$NOTE_NEVER" \
  --only 'matrix-1920x1080-120fps-h264*' --only 'matrix-1920x1080-120fps-hevc*' \
  --only 'matrix-2560x1440-120fps-h264*' --only 'matrix-2560x1440-120fps-hevc*' \
  --only 'matrix-3840x2160-120fps-h264*' --only 'matrix-3840x2160-120fps-hevc*' \
  --only 'matrix-7680x4320-120fps-h264*' --only 'matrix-7680x4320-120fps-hevc*' \
  --out "$OUT/a120-never-synth.json" 2>&1 | tail -4

echo "=== A3 real never  $(date +%H:%M:%S)"
python3 scripts/e2e/media_matrix.py --media-dir "$DER" "${COMMON[@]}" \
  --dmabuf-rgb never --expected-decoder "vaapi:nvdec(dmabuf)" --environment-note "$NOTE_NEVER" \
  --only 'zzz-ellen-1080p120*' --only 'genshin-furina-2160p120*' --only 'genshin-raiden-shogun-4320p120*' \
  --out "$OUT/a120-never-real.json" 2>&1 | tail -4

echo "=== B2 synthetic always  $(date +%H:%M:%S)"
python3 scripts/e2e/media_matrix.py --media-dir "$SYN" "${COMMON[@]}" \
  --dmabuf-rgb always --expected-decoder "vaapi:nvdec(dmabuf-rgb)" --environment-note "$NOTE_ALWAYS" \
  --only 'matrix-1920x1080-120fps-h264*' --only 'matrix-3840x2160-120fps-hevc*' --only 'matrix-7680x4320-120fps-hevc*' \
  --out "$OUT/a120-always-synth.json" 2>&1 | tail -4

echo "=== B2 real always  $(date +%H:%M:%S)"
python3 scripts/e2e/media_matrix.py --media-dir "$DER" "${COMMON[@]}" \
  --dmabuf-rgb always --expected-decoder "vaapi:nvdec(dmabuf-rgb)" --environment-note "$NOTE_ALWAYS" \
  --only 'zzz-ellen-1080p120*' \
  --out "$OUT/a120-always-real.json" 2>&1 | tail -4

echo "=== ENV-A 120Hz 段完成 $(date +%H:%M:%S)"
