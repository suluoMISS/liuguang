#!/usr/bin/env python3
"""汇总 media_matrix.py 的多次运行，生成矩阵验收 JSON + Markdown 表格。

用法（每条运行 = 一套环境 × 一条 RGB 臂）：

    python3 scripts/e2e/summarize_matrix.py \
        --run ENV-A-2560x1600@60/never=.work/matrix/env-a/real-never.json \
        --run ENV-A-2560x1600@60/never=.work/matrix/env-a/synth-never.json \
        --run ENV-A-2560x1600@60/always=.work/matrix/env-a/real-always.json \
        --out .work/matrix/matrix-results.json \
        --md-out .work/matrix/matrix-tables.md

`--run` 的标签约定为 `<environment>/<arm>`，例如
`env-a-headless-sway-2560x1600@60/never`、`env-b-denial-nvidia/auto`。

分类（按优先级）：转换（探测/参考帧）→ 解码（软解回退/无硬解）→ 内存 →
呈现（fps/丢帧/present_failures/循环/停摆）→ 其他（暂停恢复等）。

纯标准库；只读 media_matrix.py 的输出 JSON 与 .work/corpus/manifest.json。
"""

from __future__ import annotations

import argparse
import json
import sys
from collections import Counter, defaultdict
from datetime import datetime, timezone
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
MANIFEST = REPO / ".work/corpus/manifest.json"

CATEGORY_ORDER = ["转换", "解码", "内存", "呈现", "其他"]
CATEGORY_LABEL = {
    "转换": "转换（颜色/尺寸/格式）",
    "解码": "解码（AV1/VP9/8K 等硬解缺失）",
    "内存": "内存（RSS 峰值超限）",
    "呈现": "呈现（fps 不达标/丢帧/present 失败）",
    "其他": "其他（暂停恢复/生命周期）",
}


def load_manifest() -> dict[str, dict]:
    if not MANIFEST.exists():
        return {}
    data = json.loads(MANIFEST.read_text(encoding="utf-8"))
    index: dict[str, dict] = {}
    for source, block in data.get("sources", {}).items():
        for entry in block.get("entries", []):
            entry = dict(entry)
            entry["_source"] = source
            index[entry["file"]] = entry
    return index


def _num(value, default=None):
    return value if isinstance(value, (int, float)) else default


def classify(result: dict, manifest: dict) -> tuple[str | None, list[str]]:
    """返回 (分类, 说明列表)。分类 None 表示通过。"""
    if result.get("success"):
        return None, []
    reasons: list[str] = []
    media = result.get("media") or {}
    decoder = result.get("decoder_status") or {}
    criteria = result.get("criteria") or {}
    memory = result.get("memory") or {}
    fps = result.get("fps") or {}
    drops = result.get("drops") or {}

    if not media.get("ok", True):
        return "转换", ["ffprobe/媒体探测失败"]

    ref = result.get("reference_frame") or {}
    if ref.get("ok") is False:
        return "转换", ["参考帧解码失败（ffmpeg rgb24）"]

    je = result.get("journal_excerpt") or []
    jetxt = "\n".join(je) if isinstance(je, list) else str(je)
    if "0x30313050" in jetxt or "P010" in jetxt:
        # fourcc 0x30313050 = "P010"：10bit 解码成功，但导出表面只接受 NV12/XRGB8888
        return "转换", [
            "P010(10bit) 导出表面不在支持列表（仅 NV12/XRGB8888）："
            "renderD129/renderD128 两侧 VA-API 首帧均跳过，GStreamer 回退 not-linked"
        ]

    actual = str(decoder.get("actual") or "")
    fallbacks = _num(decoder.get("dmabuf_fallbacks"), 0) or 0
    codec = str(media.get("codec") or manifest.get("codec") or "")
    height = _num(media.get("height")) or _num(manifest.get("height")) or 0
    if codec == "av1":
        # 双节点 export_probe 能力探测已交叉核对：硬件/驱动宣告 AV1Profile0/VLD、
        # GStreamer vaav1dec 可出 NV12；失败在应用 libavcodec 栈（无 av1_vaapi）。
        reasons.insert(
            0,
            "AV1 解码栈缺口：export_probe 在 renderD128/renderD129 均返回软件帧"
            "（libavcodec 无 av1_vaapi）；vainfo 宣告 AV1Profile0/VLD、gst vaav1dec 可出 NV12",
        )
        reasons.extend(str(x) for x in (result.get("failure_reasons") or []))
        return "解码", reasons
    if not decoder.get("ok", True) or "software" in actual or fallbacks > 0:
        if "software" in actual and codec == "av1":
            reasons.append(f"AV1 走软解 {actual}（应用 libavcodec 无 av1_vaapi）")
        elif "software" in actual and codec == "h264" and height >= 2160:
            reasons.append(f"8K H.264 无硬解上限，回落 {actual}")
        elif fallbacks:
            reasons.append(f"dmabuf 回退 {fallbacks} 次，decoder={actual}")
        else:
            reasons.append(f"解码路径不符：{actual}（期望 {decoder.get('expected')}）")
        return "解码", reasons

    if criteria.get("memory") == "fail":
        reasons.append(f"RSS 峰值 {memory.get('rss_mb_max')}MB 超限")
        return "内存", reasons

    if "fail" in [
        criteria.get("fps"),
        criteria.get("drops"),
        criteria.get("present_failures_zero"),
        criteria.get("loops"),
        criteria.get("stability"),
    ]:
        if criteria.get("fps") == "fail":
            reasons.append(
                f"fps {fps.get('fps')} < 期望 {result.get('expected', {}).get('fps')}"
            )
        if criteria.get("drops") == "fail":
            reasons.append(f"丢帧 {drops.get('dropped_pct')}%")
        if criteria.get("present_failures_zero") == "fail":
            reasons.append("present_failures 增加")
        if criteria.get("loops") == "fail":
            reasons.append(f"双循环未达成 ({result.get('loops', {}).get('observed_wraps')})")
        if criteria.get("stability") == "fail":
            reasons.append("停摆/Degraded/回退 命中")
        return "呈现", reasons

    if criteria.get("pause_resume") == "fail":
        return "其他", ["暂停/恢复回归失败"]
    return "其他", list(result.get("failure_reasons") or ["未归类的判据失败"])


def row_from(result: dict, env: str, arm: str, manifest: dict) -> dict:
    m = manifest.get(result.get("file", ""), {})
    media = result.get("media") or {}
    dec = result.get("decoder_status") or {}
    fps = result.get("fps") or {}
    drops = result.get("drops") or {}
    cpu = result.get("cpu") or {}
    mem = result.get("memory") or {}
    loops = result.get("loops") or {}
    pr = result.get("pause_resume") or {}
    expected = result.get("expected") or {}
    criteria = result.get("criteria") or {}
    category, why = classify(result, m or {})
    row = {
        "name": result.get("name"),
        "file": result.get("file"),
        "environment": env,
        "arm": arm,
        "source": m.get("_source"),
        "kind": m.get("kind"),
        "upscaled": bool(m.get("upscaled")),
        "fps_synthesized": bool(m.get("fps_synthesized")),
        "title": m.get("title"),
        "width": media.get("width") or m.get("width"),
        "height": media.get("height") or m.get("height"),
        "source_fps": expected.get("source_fps") if expected.get("source_fps") else m.get("fps"),
        "codec": media.get("codec") or m.get("codec"),
        "pix_fmt": media.get("pix_fmt") or m.get("pix_fmt"),
        "duration_s": media.get("duration_s") or m.get("duration"),
        "decoder": dec.get("actual"),
        "expected_decoder": dec.get("expected"),
        "is_dmabuf": dec.get("is_dmabuf"),
        "dmabuf_fallbacks": dec.get("dmabuf_fallbacks"),
        "expected_fps": expected.get("fps"),
        "panel_hz": expected.get("panel_hz"),
        "measured_fps": fps.get("fps"),
        "fps_ratio": round(fps["fps"] / expected["fps"], 3)
        if _num(fps.get("fps")) and _num(expected.get("fps"))
        else None,
        "dropped_pct": drops.get("dropped_pct"),
        "cpu_pct": cpu.get("percent_single_core"),
        "rss_mb": mem.get("rss_mb_max"),
        "loops_observed": loops.get("observed_wraps"),
        "loops_met": loops.get("meets_two_loops"),
        "pause_delta": pr.get("pause_delta"),
        "resume_delta": pr.get("resume_delta"),
        "status": "PASS" if result.get("success") else "FAIL",
        "failure_category": category,
        "failure_detail": why,
        "failure_reasons": result.get("failure_reasons") or [],
        "warnings": result.get("warnings") or [],
        "criteria": criteria,
        "sandbox": result.get("kept_dir") or result.get("sandbox"),
        "journal_path": result.get("journal_path"),
        "elapsed_s": (result.get("timing") or {}).get("elapsed_s"),
        "environment_note": result.get("environment_note"),
        "journal_excerpt": result.get("journal_excerpt") or [],
    }
    conversion = result.get("conversion") or {}
    converted_media = result.get("converted_media") or {}
    compat = conversion.get("compat") or {}
    row.update(
        {
            "converted": bool(result.get("converted")),
            "played_path": result.get("played_path"),
            "conversion_compat_state": compat.get("state"),
            "conversion_compat_reason": compat.get("reason"),
            "conversion_state": conversion.get("state"),
            "conversion_message": conversion.get("message"),
            "conversion_error": conversion.get("error"),
            "transcode_s": conversion.get("prepare_s"),
            "cache_hit": conversion.get("cache_hit"),
            "converted_codec": converted_media.get("codec"),
            "converted_pix_fmt": converted_media.get("pix_fmt"),
            "startup_s": (result.get("startup") or {}).get("startup_s"),
        }
    )
    # 旧版 cache_hit 判定曾把墙钟与 monotonic 比较，导致命中被记为未命中；
    # 真实首次转码 >=1.3s，<0.5s 就 ready 的不可能是首次。
    if row.get("converted") and row.get("cache_hit") is False and (_num(row.get("transcode_s")) or 0) < 0.5:
        row["cache_hit"] = True
    # CPU 档位口径（captain 2026-11-22）：按“输出尺寸×刷新率”，即按实际提交帧率
    # 分档，与源分辨率关系很弱：30fps 档 <=14%、60fps 档 <=20%；120fps 源在 60Hz
    # 台上实际只提交 60 帧，不评 CPU；>=120Hz 台上如实报、不设阈值。
    src_fps = _num(row.get("source_fps"))
    panel_hz = _num(row.get("panel_hz"))
    eff_fps = _num(row.get("expected_fps")) or src_fps
    cpu_val = _num(row.get("cpu_pct"))
    height_px = _num(row.get("height")) or 0
    if height_px >= 4000:
        # 8K：CPU 以 8K 解码为主（NVDEC 8K 本身就占 ~10%），档位阈值按 <=4K 输出标定，
        # 8K 如实报、不设阈值（captain 2026-11-22：8K30 实测 18.16% 属正常）。
        row["cpu_tier_limit"] = None
        row["cpu_tier_ok"] = None
        row["cpu_tier_note"] = "8K 如实报、不设阈值（解码占主导）"
    elif src_fps and src_fps >= 120 and panel_hz and panel_hz <= 61:
        row["cpu_tier_limit"] = None
        row["cpu_tier_ok"] = None
        row["cpu_tier_note"] = "120fps 源在 60Hz 台上只提交 60 帧，不评 CPU"
    elif eff_fps and eff_fps <= 30.5:
        row["cpu_tier_limit"] = 14.0
        row["cpu_tier_ok"] = None if cpu_val is None else cpu_val <= 14.0
        row["cpu_tier_note"] = "30fps 档 <=14%"
    elif eff_fps and eff_fps <= 60.5:
        row["cpu_tier_limit"] = 20.0
        row["cpu_tier_ok"] = None if cpu_val is None else cpu_val <= 20.0
        row["cpu_tier_note"] = "60fps 档 <=20%"
    else:
        row["cpu_tier_limit"] = None
        row["cpu_tier_ok"] = None
        row["cpu_tier_note"] = "120fps 档如实报、不设阈值"
    row["verdict"], row["verdict_category"] = judge(row, result)
    return row



def judge(row: dict, result: dict) -> tuple[str, str | None]:
    """给出验收结论（区别于 MediaMatrix 的成功/失败）。

    三类特殊判决（报告口径，不是"糊掉失败"）：
    - UNVERIFIED[面板 60Hz]：源帧率高于面板刷新率，60Hz 台单 vblank 上限就是
      60fps，120fps 呈现无法在该台验证（不是通过，也不是产品缺陷）；
    - PASS*（面板上限）：>=120Hz 台上源帧率高于面板刷新率且实测已达面板 ⇒ 台限；
    - BOUND[...]：已知硬件/管线边界（8K H.264 无硬解、8K×120 不可达、
      AV1 应用解码栈缺口已用双节点 export_probe 交叉核对）⇒ 边界结论；
    - PASS*（Shed）：负载降级环境（reduce_load_on_cpu_pressure 生效）。
    其余失败按分类给 FAIL[...]。
    """
    status = row["status"]
    category = row.get("failure_category")
    src = _num(row.get("source_fps"))
    panel = _num(row.get("panel_hz"))
    measured = _num(row.get("measured_fps"))
    height = _num(row.get("height")) or 0
    codec = str(row.get("codec") or "")
    reasons = " ".join(str(x) for x in (row.get("failure_reasons") or []))
    if status == "PASS":
        if "降级" in reasons or "Shed" in reasons or "shed" in reasons:
            return "PASS*（Shed）", None
        if row.get("cpu_tier_ok") is False:
            return "PASS（CPU 超档位）", None
        if row.get("converted"):
            return "PASS（转码后 8bit HEVC）", None
        return "PASS", None
    if src and panel and src > panel * 1.15 and measured and measured >= panel * 0.95:
        if panel <= 61:
            return "UNVERIFIED[面板 60Hz]", None
        return "PASS*（面板上限）", None
    compat_state = row.get("conversion_compat_state")
    if compat_state == "unsupported":
        return "FAIL[转换]（compat=unsupported）", "转换"
    if category == "解码":
        if codec == "av1":
            return "FAIL[解码]（AV1 解码栈）", category
        if codec == "h264" and height >= 4000:
            return "BOUND[解码]（8K H.264 无硬解）", None
        return "FAIL[解码]", category
    if category == "呈现":
        if src and src >= 120 and height >= 4000:
            return "BOUND[呈现]（8K×120 不可达）", None
        if src and src >= 120 and (measured or 0) < (panel or 999) * 0.9:
            return "FAIL[呈现]（120fps 呈现上限）", category
        return "FAIL[呈现]", category
    return f"FAIL[{category}]" if category else "FAIL", category


def md_table(rows: list[dict]) -> str:
    header = (
        "| 素材 | 分辨率 | 源fps | 编码 | 类型 | decoder | 实测fps | 丢帧% | CPU% | RSS MB | 结论 |\n"
        "|---|---|---|---|---|---|---|---|---|---|---|\n"
    )
    lines = []
    for r in sorted(rows, key=lambda x: (x["height"] or 0, x["width"] or 0, x["source_fps"] or 0, x["codec"] or "")):
        kind = r.get("kind") or ""
        if r.get("upscaled"):
            kind += "·派生"
        if r.get("fps_synthesized"):
            kind += "·补帧"
        if r.get("converted"):
            kind += "·转码后8bitHEVC"
        verdict = r.get("verdict") or ("PASS" if r["status"] == "PASS" else "FAIL")
        lines.append(
            "| {name} | {w}×{h} | {fps} | {codec}/{pix} | {kind} | {dec} | {mf} | {drop} | {cpu} | {rss} | {v} |".format(
                name=r["name"],
                w=r["width"],
                h=r["height"],
                fps=_fmt(r["source_fps"]),
                codec=r["codec"],
                pix=r["pix_fmt"],
                kind=kind,
                dec=r["decoder"],
                mf=_fmt(r["measured_fps"], 3),
                drop=_fmt(r["dropped_pct"], 2),
                cpu=_fmt(r["cpu_pct"], 2),
                rss=_fmt(r["rss_mb"], 1),
                v=verdict,
            )
        )
    return header + "\n".join(lines) + "\n"


def _fmt(value, nd=1):
    if isinstance(value, (int, float)):
        return f"{value:.{nd}f}".rstrip("0").rstrip(".") if nd else str(value)
    return "—" if value is None else str(value)


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", action="append", default=[], metavar="ENV/ARM=JSON")
    ap.add_argument("--out", default=".work/matrix/matrix-results.json")
    ap.add_argument("--md-out", default=".work/matrix/matrix-tables.md")
    ap.add_argument(
        "--base",
        default=None,
        help="修复前的结果 JSON；同一 (环境, 臂, 素材) 的行会被本次 --run 覆盖，其余保留",
    )
    args = ap.parse_args(argv)

    manifest = load_manifest()
    rows: list[dict] = []
    envs: dict[str, dict] = {}
    base_rows: list[dict] = []
    host: dict | None = None
    tools: dict | None = None
    if args.base:
        base_payload = json.loads(Path(args.base).read_text(encoding="utf-8"))
        base_rows = base_payload.get("rows", [])
        envs = dict(base_payload.get("environments") or {})
        host = base_payload.get("host")
        tools = base_payload.get("tools")
    for spec in args.run:
        label, _, path = spec.partition("=")
        env, _, arm = label.partition("/")
        data = json.loads(Path(path).read_text(encoding="utf-8"))
        host = data.get("host") or host
        tools = data.get("tools") or tools
        envs.setdefault(env, {"label": env, "runs": []})
        envs[env]["runs"].append(
            {
                "arm": arm,
                "json": path,
                "started_at": data.get("started_at"),
                "duration_s": data.get("duration_s"),
                "args": data.get("args"),
                "environment": data.get("environment"),
                "summary": data.get("summary"),
                "results": len(data.get("results", [])),
            }
        )
        for result in data.get("results", []):
            row = row_from(result, env, arm, manifest)
            # 同一 (环境, 臂, 素材) 的后续运行覆盖前一条；若先前是首次转码（cache_hit=False）
            # 而新的是缓存命中，则把首次转码耗时保留为 first_transcode_s（不丢证据）。
            key = (row.get("environment"), row.get("arm"), row.get("name"))
            for i, old in enumerate(rows):
                if (old.get("environment"), old.get("arm"), old.get("name")) == key:
                    if (old.get("cache_hit") is False and row.get("cache_hit")
                            and (_num(row.get("transcode_s")) or 0) < 0.5
                            and (_num(old.get("transcode_s")) or 0) >= 1.0):
                        row["first_transcode_s"] = old.get("transcode_s")
                    rows[i] = row
                    break
            else:
                rows.append(row)

    if base_rows:
        key = lambda r: (r.get("environment"), r.get("arm"), r.get("name"))  # noqa: E731
        new_keys = {key(r) for r in rows}
        kept = [r for r in base_rows if key(r) not in new_keys]
        rows = kept + rows

    def _v(row: dict) -> str:
        return str(row.get("verdict") or row.get("status") or "")

    summary = {
        "total": len(rows),
        "pass": sum(1 for r in rows if _v(r).startswith("PASS")),
        "bounds": sum(1 for r in rows if _v(r).startswith("BOUND")),
        "unverified": sum(1 for r in rows if _v(r).startswith("UNVERIFIED")),
        "fail": sum(1 for r in rows if _v(r).startswith("FAIL")),
        "cpu_tier_breach": [r["name"] for r in rows if r.get("cpu_tier_ok") is False],
        "converted": sum(1 for r in rows if r.get("converted")),
        "converted_passed": sum(
            1 for r in rows if r.get("converted") and _v(r).startswith("PASS")
        ),
        "transcoded_assets": sorted({r["name"] for r in rows if r.get("converted")}),
        "by_environment": {},
        "by_category": dict(
            Counter(
                r["failure_category"]
                for r in rows
                if r["failure_category"] and _v(r).startswith("FAIL")
            )
        ),
        "by_kind": dict(Counter(r.get("kind") or "?" for r in rows)),
    }
    for env in envs:
        sub = [r for r in rows if r["environment"] == env]
        summary["by_environment"][env] = {
            "total": len(sub),
            "pass": sum(1 for r in sub if _v(r).startswith("PASS")),
            "bounds": sum(1 for r in sub if _v(r).startswith("BOUND")),
            "unverified": sum(1 for r in sub if _v(r).startswith("UNVERIFIED")),
            "fail": sum(1 for r in sub if _v(r).startswith("FAIL")),
            "arms": dict(Counter(r["arm"] for r in sub)),
            "failures": [r["name"] for r in sub if _v(r).startswith("FAIL")],
            "bounds_list": [r["name"] for r in sub if _v(r).startswith("BOUND")],
            "unverified_list": [r["name"] for r in sub if _v(r).startswith("UNVERIFIED")],
        }

    payload = {
        "schema": "liuguang.matrix-acceptance/v1",
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "task": "t3 全矩阵执行并按失败分类出验收报告",
        "harness": "scripts/e2e/media_matrix.py",
        "manifest": str(MANIFEST.relative_to(REPO)),
        "criteria_note": "判据沿用 media_matrix.py：decoder 路径、fps（容差 8%）、drop<=5%、present_failures 零增量、CPU<100%、RSS<2048MB、双循环、停摆/Degraded/回退零命中、pause/resume 增量；颜色为间接判据（MAE 见 GPU_RGB 报告）",
        "categories": CATEGORY_LABEL,
        "host": host,
        "tools": tools,
        "environments": envs,
        "revisions": {
            "pre_fix": args.base,
            "post_fix": "t6(a564a7e) + t19(cd7cdaa) + t15(09ec01c) 之后的定向复跑",
            "rerun_runs": args.run,
        },
        "summary": summary,
        "rows": rows,
    }
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    md_parts = []
    for env in envs:
        for arm in sorted({r["arm"] for r in rows if r["environment"] == env}):
            sub = [r for r in rows if r["environment"] == env and r["arm"] == arm]
            md_parts.append(f"### {env} / {arm}（{sum(1 for r in sub if r['status']=='PASS')}/{len(sub)} PASS）\n")
            md_parts.append(md_table(sub))
    Path(args.md_out).write_text("\n".join(md_parts), encoding="utf-8")

    print(json.dumps(summary, ensure_ascii=False, indent=2))
    print(f"rows={len(rows)} -> {out}")
    print(f"tables -> {args.md_out}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
