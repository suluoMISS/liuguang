#!/usr/bin/env bash
# Liuguang 0.3 素材矩阵验收：分批执行脚本（2026-11-22，t3）。
#
# 环境配置说明：
#   ENV-A  headless sway 2560x1600@60  → wayland-3（主环境，全量 58 条）
#   ENV-A' headless sway 2560x1600@120 → wayland-5（120fps 素材，1:1 刷新率）
#   ENV-A''headless sway 2560x1600@165 → wayland-4（高刷旁证，只做诊断）
#   ENV-B  denial 真实会话 eDP-1 2560x1600@165 → wayland-1（真机 NVIDIA 子集）
#
# 两条 RGB 臂：
#   never  = video_dmabuf_rgb=false，真 NV12 直通（主臂，全量）
#   always = video_dmabuf_rgb=true，RGB 转换路径（子集，覆盖各分辨率/编码边界）
#
# 共享机器上的容量测量一律加 --no-load-shed：否则 reduce_load_on_cpu_pressure
# 会把 fps 降到 30（Shed），测到的是系统负载而不是管线上限。
set -u
cd "$(dirname "$0")/../.." || exit 1

HOYO="$HOME/Pictures/Wallpapers/hoyo"          # 用户壁纸库：只有 16 部真实素材
CORPUS=".work/corpus"
SYNTH="$CORPUS/matrix"                          # 31 条合成
SMOKE="$CORPUS/smoke"                           # 3 条烟测
DER="$CORPUS/hoyo-derived"                      # 8 条派生/对照（4K/8K 上采样、120fps 补帧、AV1 对照）
COMMON=(--no-rgb-arm --no-load-shed --wait-normal --fps-limit 120 --timeout 240 --keep --work-root .work/matrix/runs)
NOTE_A60="ENV-A: headless sway 2560x1600@60 (wayland-3), NVIDIA EGL gles2, no-load-shed"
NOTE_A120="ENV-A: headless sway 2560x1600@120 (wayland-5), NVIDIA EGL gles2, no-load-shed"
NOTE_B="ENV-B: real denial eDP-1 2560x1600@165 (wayland-1), NVIDIA renderD129, auto"

run() { # run <out> <media-dir> <wayland> <arm> <note> [--only ...]
  local out="$1" dir="$2" wl="$3" arm="$4" note="$5"; shift 5
  python3 scripts/e2e/media_matrix.py \
    --media-dir "$dir" "${COMMON[@]}" \
    --wayland-display "$wl" --dmabuf-rgb "$arm" \
    --environment-note "$note" --out "$out" "$@"
}

case "${1:-all}" in
  a1) # 真实素材 16 条 + 派生/对照 8 条，never 臂，60Hz
    run .work/matrix/env-a/real-never.json "$HOYO" wayland-3 never "$NOTE_A60" \
      --expected-decoder 'vaapi:nvdec(dmabuf)'
    run .work/matrix/env-a/derived-never.json "$DER" wayland-3 never "$NOTE_A60" \
      --expected-decoder 'vaapi:nvdec(dmabuf)' ;;
  a2) # 合成矩阵 31 条 + 烟测 3 条，never 臂，60Hz
    run .work/matrix/env-a/synth-never.json "$SYNTH" wayland-3 never "$NOTE_A60" \
      --expected-decoder 'vaapi:nvdec(dmabuf)'
    run .work/matrix/env-a/smoke-never.json "$SMOKE" wayland-3 never "$NOTE_A60" \
      --expected-decoder 'vaapi:nvdec(dmabuf)' ;;
  a3) # 120fps 素材 11 条，never 臂，120Hz（1:1 刷新率，排除面板上限）
    run .work/matrix/env-a/synth-never-120hz.json "$SYNTH" wayland-5 never "$NOTE_A120" \
      --expected-decoder 'vaapi:nvdec(dmabuf)' --only 'matrix-*-120fps-*'
    run .work/matrix/env-a/derived-never-120hz.json "$DER" wayland-5 never "$NOTE_A120" \
      --expected-decoder 'vaapi:nvdec(dmabuf)' \
      --only 'genshin-furina-2160p120*' --only 'genshin-raiden-shogun-4320p120*' --only 'zzz-ellen-1080p120*' ;;
  b1) # always 臂子集（12 合成 + 2 真实 + 3 派生），60Hz
    run .work/matrix/env-a/synth-always.json "$SYNTH" wayland-3 always "$NOTE_A60" \
      --only 'matrix-1920x1080-30fps-h264-8bit*' --only 'matrix-1920x1080-60fps-hevc-8bit*' \
      --only 'matrix-2560x1440-30fps-hevc-8bit*' --only 'matrix-2560x1440-60fps-h264-8bit*' \
      --only 'matrix-3840x2160-30fps-h264-8bit*' --only 'matrix-3840x2160-60fps-hevc-8bit*' \
      --only 'matrix-3840x2160-30fps-hevc-10bit-p010*' --only 'matrix-7680x4320-30fps-hevc-8bit*' \
      --only 'matrix-7680x4320-60fps-hevc-8bit*' --only 'matrix-7680x4320-30fps-h264-8bit*' \
      --only 'matrix-1912x1080-30fps-h264-8bit*' --only 'matrix-1080x1920-30fps-hevc-8bit*'
    run .work/matrix/env-a/real-always.json "$HOYO" wayland-3 always "$NOTE_A60" \
      --only 'genshin-anastasya-1080p30*' --only 'genshin-furina-1080p60*'
    run .work/matrix/env-a/derived-always.json "$DER" wayland-3 always "$NOTE_A60" \
      --only 'genshin-raiden-shogun-2160p60-h264-upscaled*' \
      --only 'genshin-raiden-shogun-4320p60-hevc*' --only 'zzz-ellen-1080p120*' ;;
  b2) # always 臂，120fps 子集，120Hz
    run .work/matrix/env-a/synth-always-120hz.json "$SYNTH" wayland-5 always "$NOTE_A120" \
      --only 'matrix-1920x1080-120fps-h264*' --only 'matrix-3840x2160-120fps-hevc*' \
      --only 'matrix-7680x4320-120fps-hevc*'
    run .work/matrix/env-a/derived-always-120hz.json "$DER" wayland-5 always "$NOTE_A120" \
      --only 'zzz-ellen-1080p120*' ;;
  c)  # ENV-B 真机子集（10 条），auto 臂；每条约 35s，跑前用 wake_input.py 唤醒屏幕
    python3 scripts/e2e/wake_input.py
    for spec in \
      "$SYNTH|matrix-7680x4320-30fps-h264-8bit*|env-b-8k-h264.json" \
      "$SYNTH|matrix-3840x2160-30fps-hevc-10bit-p010*|env-b-10bit.json" \
      "$DER|genshin-raiden-shogun-1080p60-av1-control*|env-b-av1.json" \
      "$HOYO|genshin-anastasya-1080p30*|env-b-1080p30.json" \
      "$HOYO|genshin-furina-1080p60*|env-b-1080p60.json" \
      "$HOYO|hi3-luoxing-1440p60*|env-b-1440p60.json" \
      "$DER|genshin-raiden-shogun-2160p60-h264-upscaled*|env-b-4k60-h264.json" \
      "$DER|genshin-raiden-shogun-4320p60-hevc*|env-b-8k60.json" \
      "$DER|zzz-ellen-1080p120*|env-b-1080p120.json" \
      "$SYNTH|matrix-1920x1080-60fps-hevc-8bit*|env-b-1080p60-hevc.json" ; do
      dir="${spec%%|*}"; rest="${spec#*|}"; pat="${rest%%|*}"; out="${rest##*|}"
      python3 scripts/e2e/wake_input.py
      run ".work/matrix/env-b/$out" "$dir" wayland-1 auto "$NOTE_B" --only "$pat"
    done ;;
  *) echo "用法: $0 {a1|a2|a3|b1|b2|c}"; exit 2 ;;
esac
