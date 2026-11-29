#!/usr/bin/env bash
# 合成素材矩阵：给解码/合成/判据回归用的 **可重建** 测试片（不是真实壁纸素材）。
#
# 为什么合成而不是全用真实素材：
#   - 真实频道没有 8K/120fps 的上传，也不能保证每一档分辨率×帧率×编码都有覆盖；
#   - 回归要的是**确定性**：同样尺寸/帧率/编码的最小样本，能复现某个解码器路径
#     或某个对齐问题（奇数尺寸、非 16 对齐、10bit P010），而不是画面内容。
#   真实/派生素材矩阵见 .work/corpus/manifest.json（由 scripts/e2e/build_media_manifest.py 生成）。
#
# 覆盖：
#   1920x1080 / 2560x1440 / 3840x2160 / 7680x4320  ×  30 / 60 / 120fps  ×  h264 / hevc
#   外加回归样本：
#     - 竖屏 1080x1920
#     - 奇数尺寸 1918x1078（yuv420p 的偶数边界，但不是 16 的倍数）
#     - 非 16 对齐 1080p：1912x1080
#     - 非 16 对齐 1530p：2720x1530
#     - 10bit HEVC P010（yuv420p10le）
#     - SMPTE 彩条（颜色判据用）
#   每个文件 3s，无音轨（判据只看视频路径）。
#
# 用法：
#   scripts/e2e/gen_matrix.sh                    # 生成到 .work/corpus/matrix
#   OUT=/tmp/matrix scripts/e2e/gen_matrix.sh    # 换输出目录
#   scripts/e2e/gen_matrix.sh --only '*-4320-*'  # 只重建 8K 档
#   scripts/e2e/gen_matrix.sh --force            # 覆盖已存在文件
#   scripts/e2e/gen_matrix.sh --dry-run          # 只打印将执行的动作
#
# 依赖：ffmpeg（需 libx264 + libx265）。
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
OUT=${OUT:-$REPO/.work/corpus/matrix}
DURATION=${DURATION:-3}
CODECS=${CODECS:-"h264 hevc"}
FORCE=0
DRY_RUN=0
ONLY=()

usage() {
    sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --force) FORCE=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --only)
            [ $# -ge 2 ] || { echo "--only 需要一个 glob" >&2; exit 2; }
            ONLY+=("$2"); shift 2 ;;
        --list)
            ONLY=("*"); SHOW_LIST=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "未知参数: $1" >&2; exit 2 ;;
    esac
done

command -v ffmpeg >/dev/null || { echo "缺 ffmpeg" >&2; exit 1; }
if ! ffmpeg -hide_banner -encoders 2>/dev/null | grep -q libx264; then
    echo "缺 libx264 编码器" >&2; exit 1
fi
if ! ffmpeg -hide_banner -encoders 2>/dev/null | grep -q libx265; then
    echo "缺 libx265 编码器" >&2; exit 1
fi

COMMON=(-hide_banner -nostdin -loglevel error -y
        -color_primaries bt709 -color_trc bt709 -colorspace bt709 -color_range tv)

# 每个作业：名称|宽|高|fps|编码|像素格式|额外 lavfi 图源（空=testsrc2）
#
# 8K 用 ultrafast：libx264/libx265 在 7680x4320 上用高质量 preset 会让
# "跑一次回归" 变成 "等十分钟"，而这里要的只是能被解码器吃下的合法码流。
JOBS=()
for res in "1920x1080" "2560x1440" "3840x2160" "7680x4320"; do
    W=${res%x*}; H=${res#*x}
    for fps in 30 60 120; do
        for codec in $CODECS; do
            JOBS+=("matrix-${res}-${fps}fps-${codec}-8bit|$W|$H|$fps|$codec|yuv420p|")
        done
    done
done

# 竖屏 / 奇数 / 非 16 对齐 / 10bit / 彩条
JOBS+=(
    "matrix-1080x1920-60fps-h264-8bit|1080|1920|60|h264|yuv420p|"
    "matrix-1080x1920-30fps-hevc-8bit|1080|1920|30|hevc|yuv420p|"
    "matrix-1918x1078-30fps-h264-8bit|1918|1078|30|h264|yuv420p|"
    "matrix-1912x1080-30fps-h264-8bit|1912|1080|30|h264|yuv420p|"
    "matrix-2720x1530-30fps-h264-8bit|2720|1530|30|h264|yuv420p|"
    "matrix-3840x2160-30fps-hevc-10bit-p010|3840|2160|30|hevc|yuv420p10le|"
    "matrix-1920x1080-30fps-h264-smptebars|1920|1080|30|h264|yuv420p|smptebars"
)

matches() {
    [ ${#ONLY[@]} -eq 0 ] && return 0
    local name=$1 pat
    for pat in "${ONLY[@]}"; do
        # shellcheck disable=SC2053  # 有意做 glob 匹配
        [[ $name == $pat ]] && return 0
    done
    return 1
}

encode() {
    local name=$1 w=$2 h=$3 fps=$4 codec=$5 pix=$6 src=$7
    local file="$OUT/$name.mp4"
    local size
    if [ -s "$file" ] && [ "$FORCE" -ne 1 ]; then
        echo "skip  $name"
        return 0
    fi

    local -a input
    if [ -n "$src" ]; then
        input=(-f lavfi -i "$src=size=${w}x${h}:rate=${fps}:duration=${DURATION}")
    else
        input=(-f lavfi -i "testsrc2=size=${w}x${h}:rate=${fps}:duration=${DURATION}")
    fi

    local -a enc
    case "$codec" in
        h264)
            # 8K 只有 ultrafast 能在秒级出片；<=2160p 用 veryfast 让体积/质量更实际
            local preset=veryfast
            [ "$h" -ge 4320 ] && preset=ultrafast
            enc=(-c:v libx264 -preset "$preset" -crf 23 -pix_fmt "$pix"
                 -profile:v high -g $((fps * 2)) -movflags +faststart -an) ;;
        hevc)
            local preset=fast
            [ "$h" -ge 4320 ] && preset=ultrafast
            enc=(-c:v libx265 -preset "$preset" -crf 26 -pix_fmt "$pix"
                 -tag:v hvc1 -g $((fps * 2)) -x265-params log-level=error -movflags +faststart -an) ;;
        *) echo "未知编码: $codec" >&2; return 1 ;;
    esac
    echo "encode $name  ${w}x${h}@${fps} ${codec}/${pix}"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '  ffmpeg %s %s %s\n' "${COMMON[*]}" "${input[*]}" "${enc[*]}"
        return 0
    fi
    ffmpeg "${COMMON[@]}" "${input[@]}" "${enc[@]}" "$file"
    size=$(stat -c %s "$file")
    awk -v n="$(basename "$file")" -v s="$size" \
        'BEGIN { printf "  -> %s (%.2f MiB)\n", n, s / 1048576 }'
}

if [ "${SHOW_LIST:-0}" -eq 1 ]; then
    for job in "${JOBS[@]}"; do
        IFS='|' read -r name _ _ _ _ _ _ <<<"$job"
        matches "$name" && echo "$name"
    done
    exit 0
fi

mkdir -p "$OUT"
echo "输出目录: $OUT   时长: ${DURATION}s   编码: $CODECS"
count=0
for job in "${JOBS[@]}"; do
    IFS='|' read -r name w h fps codec pix src <<<"$job"
    matches "$name" || continue
    encode "$name" "$w" "$h" "$fps" "$codec" "$pix" "$src"
    count=$((count + 1))
done

if [ "$DRY_RUN" -eq 0 ]; then
    total=$(du -sh "$OUT" 2>/dev/null | cut -f1)
    n=$(find "$OUT" -maxdepth 1 -name 'matrix-*.mp4' | wc -l)
    echo "完成: ${count} 个作业，目录内 ${n} 个 matrix-*.mp4，合计 ${total}"
fi
