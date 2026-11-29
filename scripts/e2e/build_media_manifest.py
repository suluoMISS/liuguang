#!/usr/bin/env python3
"""生成素材矩阵的 provenance 清单（真实素材 + 派生素材 + 合成素材）。

为什么需要两个清单：
  - `~/Pictures/Wallpapers/hoyo/.provenance.json` 跟着**真实素材**走，记录每部片子
    的来源（频道/视频 URL/截取区间）与派生关系（上采样、补帧、转码），换机器拷走
    素材时来源信息不丢；
  - `.work/corpus/manifest.json` 是**测试矩阵索引**：用户壁纸库只留真实素材
    （hoyo，16 部），派生/合成/烟测素材放仓库内 `.work/corpus`
    （`hoyo-derived/` 8 部、`matrix/` 31 部、`smoke/` 3 部），供 media_matrix.py
    与报告引用。
  两份清单共用同一套字段，真实素材额外带 source_url / section / derived_from。

字段（任务要求）：
  file, title, source_url, channel, width, height, fps, codec, pix_fmt, duration,
  size_bytes, sha256, upscaled, fps_synthesized, downloaded_at
外加：
  kind（real / transcoded / upscaled / fps_synth / synthetic）、
  video_id、section、derived_from、transcode_from、upscale_from、note。

用法：
    python3 scripts/e2e/build_media_manifest.py
    python3 scripts/e2e/build_media_manifest.py --hoyo-dir ~/Pictures/Wallpapers/hoyo \\
        --corpus-dir .work/corpus --out .work/corpus/manifest.json
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
HOME = Path.home()

# 真实素材：文件名 -> 来源。section 是 yt-dlp --download-sections 的区间（秒）。
# 全部来自米哈游官方频道；角色相关 PV / 角色演示 / 动画短片。
REAL_SPEC: dict[str, dict] = {
    "genshin-raiden-shogun-1080p60-h264.mp4": {
        "title": 'Character Demo - "Raiden Shogun: Judgment of Euthymia"',
        "video_id": "mvrW4aKwAXw", "channel": "Genshin Impact", "section": "25-35",
    },
    "genshin-hu-tao-1080p60-h264.mp4": {
        "title": 'Character Demo - "Hu Tao: Let the Living Beware"',
        "video_id": "qrH9vMZBwAk", "channel": "Genshin Impact", "section": "20-30",
    },
    "genshin-furina-1080p60-h264.mp4": {
        "title": 'Character Demo - "Furina: All the World\'s a Stage"',
        "video_id": "EN79SfbcvIE", "channel": "Genshin Impact", "section": "30-40",
    },
    "genshin-yelan-1080p60-h264.mp4": {
        "title": 'Character Demo - "Yelan: Shadow in the Rain"',
        "video_id": "MDpYYzMvnHI", "channel": "Genshin Impact", "section": "20-30",
    },
    "genshin-vesna-1080p30-h264.mp4": {
        "title": 'Character Trailer - "Vesna: Spring Morning Dance"',
        "video_id": "DBgFuu5Lrww", "channel": "Genshin Impact", "section": "25-35",
    },
    "genshin-anastasya-1080p30-h264.mp4": {
        "title": 'Story Teaser: "The Bestowed Love" (Anastasya)',
        "video_id": "YtQhSfoC_SE", "channel": "Genshin Impact", "section": "20-30",
    },
    "hsr-sparkle-1080p30-h264.mp4": {
        "title": 'Sparkle Trailer — "Monodrama"',
        "video_id": "RC6wQ-75uQU", "channel": "Honkai: Star Rail", "section": "25-35",
    },
    "hsr-kafka-1080p30-h264.mp4": {
        "title": 'Kafka Trailer — "A Dramatic Irony"',
        "video_id": "AEUffI4nAIM", "channel": "Honkai: Star Rail", "section": "20-30",
    },
    "hsr-sparxie-1080p30-h264.mp4": {
        "title": 'Sparxie Character Trailer — "Ravings"',
        "video_id": "NU6J88t4luM", "channel": "Honkai: Star Rail", "section": "25-35",
    },
    "zzz-ellen-1080p60-h264.mp4": {
        "title": 'Ellen Character Demo - "Uniform, Shark Tail, Scissors"',
        "video_id": "iOW8XhUce38", "channel": "Zenless Zone Zero", "section": "30-40",
    },
    "zzz-jane-1080p60-h264.mp4": {
        "title": 'Jane Character Demo - "Deadly Interrogation"',
        "video_id": "5WCl2mtL4eE", "channel": "Zenless Zone Zero", "section": "25-35",
    },
    "zzz-qingyi-1080p60-h264.mp4": {
        "title": 'Qingyi Character Demo - "Youthful Appearance, Old Soul"',
        "video_id": "AO-QnJ-NvKA", "channel": "Zenless Zone Zero", "section": "25-35",
    },
    "hoyofair-kaidan-1080p24-h264.mp4": {
        "title": "昼夜の怪談 [Genshin HoYoFair]",
        "video_id": "d8bQDsH6vPw", "channel": "HoYoFair", "section": "40-50",
    },
    # 1440p：官方只提供 vp9/av1，NVDEC 无法硬解，转成 hevc 以保留原生分辨率
    "genshin-vodyanitsa-1440p30-hevc.mp4": {
        "title": 'Character Trailer - "Vodyanitsa: Tonight, We Sink as One"',
        "video_id": "8Ty-Btue6OI", "channel": "Genshin Impact", "section": "25-35",
        "kind": "transcoded", "transcode_from": "vp9 (YouTube 1440p 无 h264/hevc)",
        "note": "原生 1440p30 截面，vp9→hevc 仅为让 NVDEC 能吃；非上采样",
    },
    "hi3-luoxing-1440p60-hevc.mp4": {
        "title": "Part 2 Commemorative Trailer: Luoxing of Tomorrow",
        "video_id": "swFEgaLegdQ", "channel": "Honkai Impact 3rd", "section": "20-30",
        "kind": "transcoded", "transcode_from": "vp9 (YouTube 1440p 无 h264/hevc)",
        "note": "原生 1440p60 截面，vp9→hevc 仅为让 NVDEC 能吃；非上采样",
    },
    "hoyofair-blade-2560x1080p24-h264.mp4": {
        "title": "Blade Upon Fallen Stars [Genshin HoYoFair]",
        "video_id": "Sjhy-BwO244", "channel": "HoYoFair", "section": "30-40",
        "kind": "transcoded", "transcode_from": "vp9 (YouTube 该片仅 vp9/av1)",
        "note": "2560x1080 超宽非 16:9 样本，vp9→h264",
    },
    # AV1 对照组（全矩阵仅 1 条）：团队在 Liuguang 中观察到 AV1 回退软件帧
    # （format=0，期望 VAAPI=44）。但本机 ffmpeg/VAAPI(iHD) 对 1080p60 AV1 实测
    # 可直接出 vaapi 表面（1390fps，速度 23x），所以这条样本按“能力交叉核对”处理：
    # 不预设应用侧一定失败，只用来对照应用探测结论与 ffmpeg 直解结论是否一致。
    "genshin-raiden-shogun-1080p60-av1-control.mp4": {
        "title": 'Character Demo - "Raiden Shogun: Judgment of Euthymia" (AV1 对照)',
        "video_id": "mvrW4aKwAXw", "channel": "Genshin Impact", "section": "25-35",
        "kind": "av1_control", "codec_intent": "av01",
        "note": "AV1 对照样本： Liuguang 侧曾观察到回退软件帧，ffmpeg/VAAPI 侧 1080p60 可硬解；"
                "用于核对能力探测结论，不参与硬解通过统计",
    },
}

# 派生素材：文件名 -> 派生说明
DERIVED_SPEC: dict[str, dict] = {
    "genshin-raiden-shogun-2160p60-h264-upscaled-2160p.mp4": {
        "derived_from": "genshin-raiden-shogun-1080p60-h264.mp4",
        "kind": "upscaled", "upscaled": True, "upscale_from": "1920x1080",
        "filter": "scale=3840:2160:flags=lanczos", "encoder": "libx264 -crf 20",
        "note": "官方频道无 2160p 原生上传（2026-11-22 实测多 client 均 <=1080p），2160p 档由 1080p60 主素材 lanczos 上采样",
    },
    "genshin-furina-2160p60-hevc-upscaled-2160p.mp4": {
        "derived_from": "genshin-furina-1080p60-h264.mp4",
        "kind": "upscaled", "upscaled": True, "upscale_from": "1920x1080",
        "filter": "scale=3840:2160:flags=lanczos", "encoder": "libx265 -preset medium -crf 20",
        "note": "2160p60 hevc 上采样派生",
    },
    "genshin-raiden-shogun-4320p30-hevc-upscaled-8k.mp4": {
        "derived_from": "genshin-raiden-shogun-2160p60-h264-upscaled-2160p.mp4",
        "kind": "upscaled", "upscaled": True, "upscale_from": "3840x2160",
        "filter": "scale=7680:4320:flags=lanczos, fps=30", "encoder": "libx265 -preset ultrafast -b:v 40M",
        "note": "8K 档：2160p 派生再 lanczos 到 7680x4320（链路 1080p→2160p→4320p），30fps，40Mbps ABR 贴近真实 8K 壁纸码率",
    },
    "genshin-raiden-shogun-4320p60-hevc-upscaled-8k.mp4": {
        "derived_from": "genshin-raiden-shogun-2160p60-h264-upscaled-2160p.mp4",
        "kind": "upscaled", "upscaled": True, "upscale_from": "3840x2160",
        "filter": "scale=7680:4320:flags=lanczos", "encoder": "libx265 -preset ultrafast -b:v 40M",
        "note": "8K60 档，链路同 8K30（2160p60 → 8K60）",
    },
    "zzz-ellen-1080p120-h264-fps-synth.mp4": {
        "derived_from": "zzz-ellen-1080p60-h264.mp4",
        "kind": "fps_synth", "fps_synthesized": True,
        "filter": "-r 120", "encoder": "libx264 -preset fast -crf 20",
        "note": "120fps 无官方素材，60fps 源按 -r 120 重采样（重复帧），只用于帧率/呈现路径回归",
    },
    "genshin-furina-2160p120-hevc-upscaled-fps-synth.mp4": {
        "derived_from": "genshin-furina-2160p60-hevc-upscaled-2160p.mp4",
        "kind": "fps_synth", "fps_synthesized": True, "upscaled": True,
        "upscale_from": "1920x1080", "filter": "-r 120", "encoder": "libx265 -preset ultrafast -crf 24",
        "note": "2160p120：上采样 + 补帧组合样本（upscaled 与 fps_synthesized 同时为 true）",
    },
    "genshin-raiden-shogun-4320p120-hevc-upscaled-8k-fps-synth.mp4": {
        "derived_from": "genshin-raiden-shogun-2160p60-h264-upscaled-2160p.mp4",
        "kind": "fps_synth", "fps_synthesized": True, "upscaled": True,
        "upscale_from": "3840x2160",
        "filter": "scale=7680:4320:flags=lanczos", "encoder": "libx265 -preset ultrafast -b:v 40M, -r 120",
        "note": "8K120：上采样 + -r 120 补帧，覆盖 7680x4320@120 的解码/呈现极限档",
    },
}


# 用户壁纸库只保留「真实素材」：real 13 + transcoded 3（1440p/超宽转 hevc，非上采样）。
# 派生与对照样本（上采样 4 + 补帧 3 + AV1 对照 1）迁到 .work/corpus/hoyo-derived：
# 它们是测试矩阵的输入，不该混进用户的壁纸库。
AV1_CONTROL_SPEC: dict[str, dict] = {
    name: spec for name, spec in REAL_SPEC.items()
    if spec.get("kind") == "av1_control"
}
HOYO_KEEP_SPEC: dict[str, dict] = {
    name: spec for name, spec in REAL_SPEC.items()
    if spec.get("kind") != "av1_control"
}
HOYO_DERIVED_SPEC: dict[str, dict] = {**DERIVED_SPEC, **AV1_CONTROL_SPEC}


def ffprobe(path: Path) -> dict:
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_streams",
         "-show_format", "-of", "json", str(path)],
        capture_output=True, text=True, check=True,
    ).stdout
    data = json.loads(out)
    st = data["streams"][0]
    fmt = data.get("format", {})
    num, _, den = (st.get("avg_frame_rate") or st.get("r_frame_rate") or "0/1").partition("/")
    try:
        fps = float(num) / float(den or 1)
    except (ValueError, ZeroDivisionError):
        fps = 0.0
    return {
        "width": int(st.get("width") or 0),
        "height": int(st.get("height") or 0),
        "fps": round(fps, 3),
        "fps_rational": f"{num}/{den or 1}",
        "codec": st.get("codec_name") or "",
        "profile": st.get("profile") or "",
        "pix_fmt": st.get("pix_fmt") or "",
        "duration": round(float(fmt.get("duration") or st.get("duration") or 0), 3),
    }


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def iso_mtime(path: Path) -> str:
    return dt.datetime.fromtimestamp(path.stat().st_mtime).astimezone().isoformat(timespec="seconds")


def build_entry(path: Path, base: Path, kind: str, spec: dict) -> dict:
    info = ffprobe(path)
    upscaled = bool(spec.get("upscaled", False))
    fps_synth = bool(spec.get("fps_synthesized", False))
    entry = {
        "file": str(path),
        "rel_path": str(path.relative_to(base)) if path.is_relative_to(base) else path.name,
        "title": spec.get("title") or path.stem,
        "source_url": (f"https://www.youtube.com/watch?v={spec['video_id']}"
                       if spec.get("video_id") else None),
        "channel": spec.get("channel") or ("lavfi (ffmpeg testsrc2)" if kind == "synthetic" else None),
        "width": info["width"],
        "height": info["height"],
        "fps": info["fps"],
        "fps_rational": info["fps_rational"],
        "codec": info["codec"],
        "profile": info["profile"],
        "pix_fmt": info["pix_fmt"],
        "duration": info["duration"],
        "size_bytes": path.stat().st_size,
        "sha256": sha256(path),
        "upscaled": upscaled,
        "fps_synthesized": fps_synth,
        "downloaded_at": iso_mtime(path),
        "kind": kind,
    }
    for key in ("video_id", "section", "derived_from", "transcode_from", "upscale_from",
                "filter", "encoder", "note"):
        if spec.get(key):
            entry[key] = spec[key]
    return entry


def coverage(entries: list[dict]) -> dict:
    rows: dict[tuple[int, int], dict] = {}
    for e in entries:
        key = (e["height"], int(round(e["fps"])))
        row = rows.setdefault(key, {"height": e["height"], "fps": int(round(e["fps"])),
                                    "files": 0, "codecs": set()})
        row["files"] += 1
        row["codecs"].add(e["codec"])
    table = []
    for key in sorted(rows):
        row = rows[key]
        table.append({"height": row["height"], "fps": row["fps"],
                      "files": row["files"], "codecs": sorted(row["codecs"])})
    return {
        "files": len(entries),
        "total_bytes": sum(e["size_bytes"] for e in entries),
        "by_kind": {k: sum(1 for e in entries if e["kind"] == k)
                    for k in sorted({e["kind"] for e in entries})},
        "distinct_resolutions": sorted({f'{e["width"]}x{e["height"]}' for e in entries}),
        "distinct_fps": sorted({e["fps"] for e in entries}),
        "distinct_codecs": sorted({e["codec"] for e in entries}),
        "distinct_pix_fmts": sorted({e["pix_fmt"] for e in entries}),
        "resolution_x_fps": table,
    }


def collect(dir_path: Path, specs: dict[str, dict], kind: str) -> list[dict]:
    entries = []
    if not dir_path.is_dir():
        return entries
    for path in sorted(dir_path.glob("*.mp4")):
        spec = specs.get(path.name, {})
        k = spec.get("kind", kind)
        try:
            entries.append(build_entry(path, dir_path, k, spec))
        except subprocess.CalledProcessError as exc:  # 损坏/不完整文件不静默丢弃
            print(f"WARN: ffprobe 失败 {path}: {exc.stderr.strip()[:200]}", file=sys.stderr)
    return entries


def _entry_table(entries: list[dict]) -> list[str]:
    lines = [
        "| 文件 | 分辨率 | fps | 编码 | 像素格式 | 时长 | 类别 |",
        "| --- | --- | --- | --- | --- | --- | --- |",
    ]
    for e in entries:
        lines.append(f"| {e['rel_path']} | {e['width']}x{e['height']} | {e['fps']:g} | {e['codec']} | "
                     f"{e['pix_fmt']} | {e['duration']:g}s | {e['kind']} |")
    return lines


def md_summary(manifest: dict) -> str:
    src = manifest["sources"]
    hoyo, derived, synth = src["hoyo"], src["hoyo_derived"], src["synthetic"]
    lines = [
        "# Liuguang 测试素材矩阵",
        "",
        f"生成时间：{manifest['generated_at']}",
        "",
        f"- 用户壁纸库（只放真实素材）：`{hoyo['root']}`，{hoyo['coverage']['files']} 个文件；",
        f"- 测试语料（仓库内，不进用户库）：`{manifest['corpus_root']}`，"
        f"{derived['coverage']['files'] + synth['coverage']['files']} 个文件。",
        "",
        "## 真实素材（~/Pictures/Wallpapers/hoyo，16 部）",
        "",
        f"共 {hoyo['coverage']['files']} 个文件，{hoyo['coverage']['total_bytes'] / 2**30:.2f} GiB；"
        f"类别 {hoyo['coverage']['by_kind']}。",
        "",
    ]
    lines += _entry_table(hoyo["entries"])
    lines += [
        "",
        "## 派生/对照样本（.work/corpus/hoyo-derived，8 部）",
        "",
        f"共 {derived['coverage']['files']} 个文件；上采样 4 / 补帧 3 / AV1 对照 1。"
        "它们是测试矩阵的输入，不放进用户壁纸库。",
        "",
    ]
    lines += _entry_table(derived["entries"])
    lines += [
        "",
        "## 合成素材（.work/corpus/matrix 31 + .work/corpus/smoke 3）",
        "",
        f"共 {synth['coverage']['files']} 个文件，{synth['coverage']['total_bytes'] / 2**30:.2f} GiB；"
        "由 `scripts/e2e/gen_matrix.sh` 重建。",
        "",
        "| 分辨率 | fps | 文件数 | 编码 |",
        "| --- | --- | --- | --- |",
    ]
    for row in synth["coverage"]["resolution_x_fps"]:
        lines.append(f"| {row['height']}p | {row['fps']} | {row['files']} | {', '.join(row['codecs'])} |")
    lines += [
        "",
        "## 覆盖说明",
        "",
        "- 官方频道（原神 / 星穹铁道 / 崩坏3 / 绝区零 / HoYoFair）2026-11-22 实测最高 1080p；"
        "1440p 仅 2 部且只有 vp9/av1；**没有 2160p 原生上传**。",
        "- 2160p / 8K 由 1080p 素材 lanczos 上采样派生（`upscaled=true`），"
        "120fps 由 60fps 源 `-r 120` 重采样（`fps_synthesized=true`），清单里逐条标注。",
        "- `av1_control` 是唯一的 AV1 样本：Liuguang 侧曾观察到回退软件帧，"
        "而本机 ffmpeg/VAAPI 对 1080p60 AV1 实测可硬解——用来交叉核对能力探测，不预设结论。",
        "- 10bit P010、8K、竖屏、奇数尺寸、非 16 对齐等回归档由合成矩阵覆盖。",
    ]
    return "\n".join(lines) + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--hoyo-dir", default=str(HOME / "Pictures" / "Wallpapers" / "hoyo"),
                    help="用户壁纸库，只应含真实素材（16 部）")
    ap.add_argument("--corpus-dir", default=str(REPO / ".work" / "corpus"),
                    help="仓库内测试语料根（hoyo-derived/、matrix/、smoke/）")
    ap.add_argument("--media-dir", default="",
                    help="[兼容] 旧合成素材目录；非空时只扫它并跳过 corpus/matrix|smoke")
    ap.add_argument("--out", default=str(REPO / ".work" / "corpus" / "manifest.json"))
    ap.add_argument("--provenance", default=None,
                    help="默认 <hoyo-dir>/.provenance.json；传空串跳过")
    ap.add_argument("--md", default=str(REPO / ".work" / "corpus" / "README.md"),
                    help="Markdown 摘要输出；传空串跳过")
    args = ap.parse_args()

    hoyo_dir = Path(args.hoyo_dir).expanduser()
    corpus_dir = Path(args.corpus_dir).expanduser()
    out = Path(args.out).expanduser()
    if args.provenance is None:
        prov_path: Path | None = hoyo_dir / ".provenance.json"
    elif args.provenance == "":
        prov_path = None
    else:
        prov_path = Path(args.provenance).expanduser()

    hoyo_entries = collect(hoyo_dir, HOYO_KEEP_SPEC, "real")
    derived_entries = collect(corpus_dir / "hoyo-derived", HOYO_DERIVED_SPEC, "upscaled")
    if args.media_dir:
        print("WARN: --media-dir 是兼容参数；新布局请用 --corpus-dir", file=sys.stderr)
        matrix_entries = collect(Path(args.media_dir).expanduser(), {}, "synthetic")
        smoke_entries: list[dict] = []
    else:
        matrix_entries = collect(corpus_dir / "matrix", {}, "synthetic")
        smoke_entries = collect(corpus_dir / "smoke", {}, "synthetic")
    synth_entries = sorted(matrix_entries + smoke_entries, key=lambda e: e["file"])
    if not hoyo_entries and not derived_entries and not synth_entries:
        print("没有找到任何素材：先跑 scripts/e2e/gen_matrix.sh，或检查 --hoyo-dir/--corpus-dir",
              file=sys.stderr)
        return 1

    generated_at = dt.datetime.now().astimezone().isoformat(timespec="seconds")
    manifest = {
        "schema": "liuguang.media-matrix/v1",
        "generated_at": generated_at,
        "generator": "scripts/e2e/build_media_manifest.py",
        "corpus_root": str(corpus_dir),
        "sources": {
            "hoyo": {
                "root": str(hoyo_dir),
                "role": "user-wallpaper-library (real assets only)",
                "coverage": coverage(hoyo_entries),
                "entries": hoyo_entries,
            },
            "hoyo_derived": {
                "root": str(corpus_dir / "hoyo-derived"),
                "role": "derived/control samples moved out of the user library",
                "coverage": coverage(derived_entries),
                "entries": derived_entries,
            },
            "matrix": {
                "root": str(corpus_dir / "matrix"),
                "generator_script": "scripts/e2e/gen_matrix.sh",
                "coverage": coverage(matrix_entries),
                "entries": matrix_entries,
            },
            "smoke": {
                "root": str(corpus_dir / "smoke"),
                "coverage": coverage(smoke_entries),
                "entries": smoke_entries,
            },
            # 兼容旧字段（matrix + smoke 合并），下游按 synthetic 遍历仍可用
            "synthetic": {
                "root": str(corpus_dir),
                "generator_script": "scripts/e2e/gen_matrix.sh",
                "coverage": coverage(synth_entries),
                "entries": synth_entries,
            },
        },
        "coverage": coverage(hoyo_entries + derived_entries + synth_entries),
    }

    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"manifest: {out} ({len(hoyo_entries)} 真实 + {len(derived_entries)} 派生 + "
          f"{len(synth_entries)} 合成)")

    if prov_path is not None:
        prov_entries = hoyo_entries + derived_entries
        prov = {
            "schema": "liuguang.provenance/v1",
            "generated_at": generated_at,
            "note": "真实素材来源与派生关系；派生/对照样本已迁仓库内 .work/corpus/hoyo-derived"
                    "（见 relocated），文件本身不入 git",
            "root": str(hoyo_dir),
            "coverage": coverage(prov_entries),
            "entries": prov_entries,
            "relocated": [
                {"rel_path": e["rel_path"], "kind": e["kind"], "file": e["file"],
                 "sha256": e["sha256"]}
                for e in derived_entries
            ],
        }
        prov_path.write_text(json.dumps(prov, ensure_ascii=False, indent=2) + "\n",
                             encoding="utf-8")
        print(f"provenance: {prov_path} "
              f"({len(prov_entries)} 条，relocated {len(derived_entries)})")

    if args.md:
        md_path = Path(args.md).expanduser()
        md_path.parent.mkdir(parents=True, exist_ok=True)
        md_path.write_text(md_summary(manifest), encoding="utf-8")
        print(f"summary: {md_path}")

    cov = manifest["coverage"]
    print(f"合计 {cov['files']} 个文件 / {cov['total_bytes'] / 2**30:.2f} GiB / "
          f"{len(cov['distinct_resolutions'])} 种分辨率 / fps {cov['distinct_fps']} / "
          f"编码 {cov['distinct_codecs']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
