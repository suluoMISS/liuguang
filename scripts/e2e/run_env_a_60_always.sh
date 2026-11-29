#!/usr/bin/env bash
# ENV-A 60Hz always 臂全量（58 条）：RGB 转换路径。
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1

OUT=.work/matrix/env-a
NOTE="ENV-A: headless sway 2560x1600@60 (wayland-3), NVIDIA EGL gles2, arm=always 全量, no-load-shed"
COMMON=(--no-rgb-arm --no-load-shed --fps-limit 120 --timeout 240 --keep --work-root .work/matrix/runs
        --wayland-display wayland-3 --environment-note "$NOTE"
        --dmabuf-rgb always --expected-decoder "vaapi:nvdec(dmabuf-rgb)")

echo "=== always 合成矩阵 31 条 $(date +%H:%M:%S)"
python3 scripts/e2e/media_matrix.py --media-dir .work/corpus/matrix "${COMMON[@]}" \
  --out "$OUT/synth-always.json" 2>&1 | tail -5

echo "=== always 烟测 3 条 $(date +%H:%M:%S)"
python3 scripts/e2e/media_matrix.py --media-dir .work/corpus/smoke "${COMMON[@]}" \
  --out "$OUT/smoke-always.json" 2>&1 | tail -3

echo "=== always 真实素材 16 条 $(date +%H:%M:%S)"
python3 scripts/e2e/media_matrix.py --media-dir "$HOME/Pictures/Wallpapers/hoyo" "${COMMON[@]}" \
  --out "$OUT/real-always.json" 2>&1 | tail -5

echo "=== always 派生/对照 8 条 $(date +%H:%M:%S)"
python3 scripts/e2e/media_matrix.py --media-dir .work/corpus/hoyo-derived "${COMMON[@]}" \
  --out "$OUT/derived-always.json" 2>&1 | tail -3

echo "=== always 全量完成（31+3+16+8=58）$(date +%H:%M:%S)"
