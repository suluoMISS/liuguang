#!/usr/bin/env bash
# t22 修复后定向复跑：120fps 全量（ENV-A-120）× 两臂；10bit/8K H.264（ENV-A-60，允许转码）；
# 常规回归抽样。只用私有 headless sway，不与别人抢 /dev/dri。
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
export LIUGUANG="$ROOT/.work/build/release/liuguang"
export LIUGUANGCTL="$ROOT/.work/build/release/liuguangctl"
export RUST_LOG=liuguang=info
OUT="$ROOT/.work/matrix/env-a"
mkdir -p "$OUT"
COMMON=(--no-rgb-arm --no-load-shed --allow-convert --fps-limit 120 --timeout 300 --keep --work-root .work/matrix/runs)
NEVER=(--dmabuf-rgb never --expected-decoder "vaapi:nvdec(dmabuf)")
ALWAYS=(--dmabuf-rgb always --expected-decoder "vaapi:nvdec(dmabuf-rgb)")
NOTE120="ENV-A-120: private headless sway 2560x1600@120, t22 复跑（t19 修复后）"
NOTE60="ENV-A-60: private headless sway 2560x1600@60, t22 复跑（t15 转码语义，允许 prepare_media）"

run() {  # run <outfile> <note> <display> <dir> <arm...> -- <patterns...>
  local out="$1" note="$2" disp="$3" dir="$4"; shift 4
  local arm=() ; while [ "$1" != "--" ]; do arm+=("$1"); shift; done; shift
  local pats=()
  for p in "$@"; do pats+=(--only "$p"); done
  echo "=== $(date +%H:%M:%S) $out (load $(cut -d' ' -f1 /proc/loadavg)) ==="
  python3 scripts/e2e/media_matrix.py --media-dir "$dir" "${pats[@]}" "${COMMON[@]}" "${arm[@]}" \
    --wayland-display "$disp" --environment-note "$note" --out "$out" --md-out "${out%.json}.md"
}

SYN="$ROOT/.work/corpus/matrix"
# 120fps 素材全是补帧派生件（已迁出用户壁纸库）
DER="$ROOT/.work/corpus/hoyo-derived"
REAL="$HOME/Pictures/Wallpapers/hoyo"
S120=(matrix-1920x1080-120fps-h264-8bit* matrix-1920x1080-120fps-hevc-8bit* matrix-2560x1440-120fps-h264-8bit* matrix-2560x1440-120fps-hevc-8bit* matrix-3840x2160-120fps-h264-8bit* matrix-3840x2160-120fps-hevc-8bit* matrix-7680x4320-120fps-h264-8bit* matrix-7680x4320-120fps-hevc-8bit*)
R120=(zzz-ellen-1080p120* genshin-furina-2160p120* genshin-raiden-shogun-4320p120*)

run "$OUT/t22-120-never-synth.json" "$NOTE120 臂=never" wayland-5 "$SYN" "${NEVER[@]}" -- "${S120[@]}"
run "$OUT/t22-120-never-real.json"  "$NOTE120 臂=never" wayland-5 "$DER" "${NEVER[@]}" -- "${R120[@]}"
run "$OUT/t22-120-always-synth.json" "$NOTE120 臂=always" wayland-5 "$SYN" "${ALWAYS[@]}" -- "${S120[@]}"
run "$OUT/t22-120-always-real.json"  "$NOTE120 臂=always" wayland-5 "$DER" "${ALWAYS[@]}" -- "${R120[@]}"

C60=(matrix-3840x2160-30fps-hevc-10bit-p010* matrix-7680x4320-30fps-h264-8bit* matrix-7680x4320-60fps-h264-8bit* matrix-7680x4320-120fps-h264-8bit*)
run "$OUT/t22-convert-never.json" "$NOTE60 臂=never 转码" wayland-3 "$SYN" "${NEVER[@]}" -- "${C60[@]}"
run "$OUT/t22-convert-always.json" "$NOTE60 臂=always 转码" wayland-3 "$SYN" "${ALWAYS[@]}" -- "${C60[@]}"

REG=()
run "$OUT/t22-regress-never.json" "$NOTE60 臂=never 回归抽样" wayland-3 "$SYN" "${NEVER[@]}" -- matrix-3840x2160-60fps-hevc-8bit*
run "$OUT/t22-regress-never-real.json" "$NOTE60 臂=never 回归抽样" wayland-3 "$REAL" "${NEVER[@]}" -- genshin-anastasya-1080p30* hi3-luoxing-1440p60*
run "$OUT/t22-regress-always.json" "$NOTE60 臂=always 回归抽样" wayland-3 "$SYN" "${ALWAYS[@]}" -- matrix-3840x2160-60fps-hevc-8bit*
run "$OUT/t22-regress-always-real.json" "$NOTE60 臂=always 回归抽样" wayland-3 "$REAL" "${ALWAYS[@]}" -- genshin-anastasya-1080p30* hi3-luoxing-1440p60*
echo "=== ALL DONE $(date +%H:%M:%S) ==="
