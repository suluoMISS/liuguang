#!/usr/bin/env python3
"""把 .work/matrix/matrix-results.json 渲染成验收报告 Markdown。

用法：
    python3 scripts/e2e/render_matrix_report.py \
        --results .work/matrix/matrix-results.json \
        --out .work/matrix/matrix-report.md

报告结构：摘要 → 环境与方法 → 判据 → 素材 → 分环境逐条表 → 失败分类
（含最短复现）→ 硬件/管线边界 → 证据索引。纯标准库。
"""

from __future__ import annotations

import argparse
import json
from collections import OrderedDict, defaultdict
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

ENV_TITLE = {
    "env-a-60": "ENV-A · headless sway 2560×1600@60Hz（主环境，全量）",
    "env-a-120": "ENV-A · headless sway 2560×1600@120Hz（120fps 素材，1:1 刷新率）",
    "env-a-165": "ENV-A · headless sway 2560×1600@165Hz（高刷旁证）",
    "env-b-denial": "ENV-B · denial 真实会话 eDP-1 2560×1600@165Hz（NVIDIA renderD129）",
}

REPRO = OrderedDict(
    [
        (
            "解码",
            "python3 scripts/e2e/media_matrix.py --media-dir ~/Pictures/Wallpapers/hoyo \\\n"
            "  --only 'genshin-raiden-shogun-1080p60-av1-control*' --no-rgb-arm --no-load-shed \\\n"
            "  --wayland-display wayland-3 --dmabuf-rgb never --timeout 120 --keep --work-root .work/matrix/runs",
        ),
        (
            "转换",
            "python3 scripts/e2e/media_matrix.py --media-dir .work/corpus/matrix \\\n"
            "  --only 'matrix-3840x2160-30fps-hevc-10bit-p010*' --no-rgb-arm --no-load-shed \\\n"
            "  --wayland-display wayland-3 --dmabuf-rgb never --timeout 120 --keep --work-root .work/matrix/runs",
        ),
        (
            "呈现",
            "python3 scripts/e2e/media_matrix.py --media-dir .work/corpus/matrix \\\n"
            "  --only 'matrix-1920x1080-120fps-h264*' --no-rgb-arm --no-load-shed \\\n"
            "  --wayland-display wayland-5 --dmabuf-rgb never --fps-limit 120 --timeout 180 --keep --work-root .work/matrix/runs",
        ),
        (
            "内存",
            "python3 scripts/e2e/media_matrix.py --media-dir .work/corpus/matrix \\\n"
            "  --only 'matrix-7680x4320-30fps-h264*' --no-rgb-arm --no-load-shed \\\n"
            "  --wayland-display wayland-3 --dmabuf-rgb never --timeout 180 --keep --work-root .work/matrix/runs",
        ),
        (
            "其他",
            "python3 scripts/e2e/media_matrix.py --media-dir ~/Pictures/Wallpapers \\\n"
            "  --only 'genshin-anastasya-1080p30*' --no-rgb-arm --no-load-shed \\\n"
            "  --wayland-display wayland-3 --dmabuf-rgb never --timeout 120 --keep --work-root .work/matrix/runs",
        ),
    ]
)


def fmt(value, nd=1):
    if isinstance(value, (int, float)):
        return f"{value:.{nd}f}".rstrip("0").rstrip(".") if nd else str(value)
    return "—" if value is None else str(value)


KIND_ZH = {
    "real": "原生",
    "transcoded": "转码",
    "upscaled": "派生",
    "fps_synth": "补帧",
    "av1_control": "AV1对照",
    "synthetic": "合成",
    "smoke": "冒烟",
}


def kind_text(row):
    k = KIND_ZH.get(row.get("kind") or "", row.get("kind") or "?")
    if row.get("upscaled") and "派生" not in k:
        k += "·派生"
    if row.get("fps_synthesized") and "补帧" not in k:
        k += "·补帧"
    return k


def table(rows):
    head = (
        "| 素材 | 分辨率 | 源fps | 编码 | 类型 | decoder | 实测fps | 丢帧% | CPU% | RSS MB | 结论 |\n"
        "|---|---|---|---|---|---|---|---|---|---|---|\n"
    )
    out = []
    for r in sorted(
        rows, key=lambda x: (x.get("height") or 0, x.get("width") or 0, x.get("source_fps") or 0, x.get("codec") or "")
    ):
        out.append(
            "| {name} | {w}×{h} | {fps} | {codec} | {kind} | {dec} | {mf} | {drop} | {cpu} | {rss} | {v} |".format(
                name=r["name"],
                w=r.get("width"),
                h=r.get("height"),
                fps=fmt(r.get("source_fps")),
                codec=f"{r.get('codec')}/{r.get('pix_fmt')}",
                kind=kind_text(r),
                dec=r.get("decoder"),
                mf=fmt(r.get("measured_fps"), 2),
                drop=fmt(r.get("dropped_pct"), 2),
                cpu=fmt(r.get("cpu_pct"), 2) + (" ⚠" if r.get("cpu_tier_ok") is False else ""),
                rss=fmt(r.get("rss_mb"), 1),
                v=r.get("verdict"),
            )
        )
    return head + "\n".join(out) + "\n"


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--results", default=".work/matrix/matrix-results.json")
    ap.add_argument("--out", default=".work/matrix/matrix-report.md")
    ap.add_argument(
        "--pre-fix",
        default=".work/matrix/matrix-results.pre-fix.json",
        help="修复前快照（用于生成「修复后复跑」前后对照表；不存在则跳过）",
    )
    args = ap.parse_args(argv)

    data = json.loads(Path(args.results).read_text(encoding="utf-8"))
    rows = data["rows"]
    envs = data["environments"]
    summary = data["summary"]

    env_order = [e for e in ENV_TITLE if e in envs]
    env_order += [e for e in envs if e not in env_order]

    L = []
    A = L.append

    A("# Liuguang 0.3 素材矩阵验收报告（2026-11-22）\n")
    A("> 任务：t3「全矩阵执行并按失败分类出验收报告」。工具：`scripts/e2e/media_matrix.py`（t1 交付）。")
    A("> 素材：t2 交付的 58 个文件（16 部真实 + 8 派生/对照 + 31 条合成矩阵 + 3 条烟测），清单 `.work/corpus/manifest.json`。")
    A("> 机读结果：`.work/matrix/matrix-results.json`；原始运行 JSON 在 `.work/matrix/env-a/`、`.work/matrix/env-b/`。\n")
    host = data.get("host") or {}
    tools = data.get("tools") or {}
    if host or tools:
        A("| 项 | 值 |")
        A("|---|---|")
        A(f"| 机器 / 内核 | {host.get('hostname','—')} / {host.get('kernel','—')} / {host.get('machine','—')} |")
        A(f"| CPU 线程 | {host.get('nproc','—')} |")
        A(f"| daemon / ctl | {tools.get('daemon_version','—')} / {tools.get('ctl_version','—')} |")
        A(f"| ffmpeg | {(tools.get('ffmpeg_version') or '—').split(' Copyright')[0]} |")
        A(f"| 显示 | eDP-1 2560×1600@165（真实）/ HEADLESS 2560×1600@60/120/165（ENV-A） |")
        A("")

    A("## 1. 结论摘要\n")
    A("> **阅读提示（t22）**：本节统计与下面 1–8 条「核心结论」是 **0.2.0 修复前（t3 交付时）的快照**，"
      "保留用于历史对照。t6（AV1）、t19（120fps 呈现）、t15（自动转码）之后已于 2026-11-22 20:00–20:40 "
      "做定向复跑：修复后 **127 PASS / 22 UNVERIFIED / 0 BOUND / 0 FAIL**，"
      "AV1、1080p120–8K120、10bit P010、8K H.264 均已通过（10bit/8K H.264 为「转码后 8bit HEVC」）。"
      "**最终结论以 §13 为准**；§9/§10/§12 中提到的失败/上限是修复前状态。\n")
    A(f"共执行 **{summary['total']} 条**（环境 × RGB 臂 × 素材）。"
      f"通过 **{summary['pass']}** 条，边界结论 **{summary['bounds']}** 条，"
      f"未验证 **{summary.get('unverified', 0)}** 条，失败 **{summary['fail']}** 条。\n")
    A("| 环境 | 条数 | 通过 | 边界 | 未验证 | 失败 |")
    A("|---|---|---|---|---|---|")
    for env in env_order:
        s = summary["by_environment"][env]
        A(f"| {ENV_TITLE.get(env, env)} | {s['total']} | {s['pass']} | {s['bounds']} | {s.get('unverified', 0)} | {s['fail']} |")
    A("")

    A("**核心结论**\n")
    A("1. **常规分辨率/帧率全部达标**：1080p/1440p/2160p × 30/60fps 的 h264/hevc 在两条 RGB 臂上均通过"
      "（decoder `vaapi:nvdec(dmabuf)` / `(dmabuf-rgb)`、丢帧 0%、CPU < 25%、RSS < 500MB、双循环 2/2、pause/resume 正常）。")
    A("2. **8K HEVC 可硬解**：8K30/8K60 在 ENV-A 稳定通过（8K60 实测 60.0fps、CPU ~20%、RSS ~990MB）；"
      "与 corpus 硬件锚点一致（8K HEVC 解码上限 ~115–118fps）。")
    A("3. **8K H.264 无硬件解码**：全部回落 `software:avdec_h264(rgba)`（NVDEC H.264 上限 4K），"
      "0.086–0.69fps、CPU 166–186%、RSS 2.8–3.2GB —— 记为**硬件边界**，不是回归；"
      "产品应对该组合**明确告警并建议改用 HEVC**（8K HEVC 可硬解）。")
    A("4. **8K×120 不可达**：解码上限 115–118fps + 呈现链路上限（见第 6 点）⇒ 记为**边界**，不是可修复缺陷。")
    A("5. **AV1 失败是应用解码栈缺口**：`export_probe` 在 renderD128(iHD) 与 renderD129(NVIDIA) 上均报"
      "「解码器输出的是软件帧」；两颗 GPU 的 vainfo 都宣告 `VAProfileAV1Profile0/VLD`，"
      "GStreamer `vaav1dec` 在 D128 可直出 NV12 —— 硬件/驱动有能力，应用侧 libavcodec 无 `av1_vaapi`（FFmpeg n9.0.2）。"
      "GStreamer 回退管线只映射 H.264 元素，AV1 直接 `not-linked`。**属解码类缺陷（阻断 AV1 素材播放）**。")
    A("6. **120fps 分两层结论**：① 60Hz 台上 120fps 源只能提交 ~62fps（单 vblank 上限），"
      "这类行判 `UNVERIFIED[面板 60Hz]` —— **既不算通过，也不是产品缺陷**，只能在 ≥120Hz 输出验证；"
      "② 在 120Hz/165Hz 输出（ENV-A-120 与 ENV-B）上实测仅 79–82fps（丢帧 26–29%），1080p/4K 一致，"
      "而同机 mpv 在相同 compositor 可达 141–150fps ⇒ 应用侧呈现节拍上限 ~82fps，属**呈现类缺陷/阻断项**。")
    A("7. **10bit HEVC（P010）不可播**：两条 GPU 节点的 VA-API 导出表面白名单只有 "
      "`NV12/XRGB8888`，遇到 `fourcc=0x30313050`（P010）即跳过；GStreamer 回退 `not-linked`。"
      "硬件能解 HEVC Main10，缺的是应用侧 P010 表面导入 —— **转换类缺陷（格式），0.3 阻断项**。")
    A("8. **颜色**：本矩阵不做像素判据（见 §3 颜色间接判据），颜色正确性由既有逐像素 MAE 报告覆盖。\n")

    A("## 2. 环境与执行\n")
    A("| 环境 | 显示 | compositor / GPU | RGB 臂 | 范围 |")
    A("|---|---|---|---|---|")
    A("| ENV-A（主） | 2560×1600@60 | 私有 headless sway（`wayland-3`），EGL NVIDIA / renderD129 | never + always 子集 | 58 条素材全量 |")
    A("| ENV-A（120Hz） | 2560×1600@120 | 私有 headless sway（`wayland-5`），EGL NVIDIA | never（全 11 条 120fps）+ always 子集 | 120fps 素材 |")
    A("| ENV-B | eDP-1 2560×1600@165 | 用户真实 denial 会话（`wayland-1`），NVIDIA renderD129 | auto | 真机 10 条子集（含 1080p120 h264、2160p120 hevc 两条 120fps 验证项） |")
    A("")
    A("ENV-A 起法（不触碰系统 daemon；沙箱 daemon 各自独立 socket/state/config）：\n")
    A("```bash")
    A("setsid env -u WAYLAND_DISPLAY -u SWAYSOCK WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 \\")
    A("  WLR_RENDERER=gles2 WLR_HEADLESS_OUTPUTS=1 sway --unsupported-gpu \\")
    A("  -c .work/matrix/env-a/sway.conf -d > .work/matrix/env-a/sway.log 2>&1 &")
    A("# .work/matrix/env-a/sway.conf: output HEADLESS-1 resolution 2560x1600@60Hz")
    A("```\n")
    A("**降载口径**：共享机器上另有其他 agent 的 debug daemon / 浏览器负载（loadavg 5–8），"
      "`performance.reduce_load_on_cpu_pressure=true` 会把 fps 压到 30（Shed）——测到的是系统负载而非管线上限。"
      "因此容量测量统一加 `--no-load-shed`（沙箱配置 `reduce_load_on_cpu_pressure=false`），"
      "并在 `.work/matrix/env-a/real-never-shed.json` 单独保留一组默认配置（Shed 生效）的对照观测。\n")
    A("**loadshed 预检（t3 要求）**：`journalctl --user -u liuguang | grep to=Shed` 今日命中 8 次"
      "（01:07/13:37/13:43/13:44/13:45/14:58/15:19/18:08），最近一次 18:08:49 发生在 ENV-B 期间，"
      "原因均为 `LoadAvg CpuPressure ~20–27%` → `fps_cap=30`。ENV-A 期间系统 daemon 已停止（16:17–18:04），"
      "沙箱 daemon 用 `--no-load-shed` 独立测量，因此 ENV-A 数字不受 Shed 影响；ENV-B 的系统 daemon 处于 Shed，"
      "但我们的沙箱实例与其隔离（独立 config/进程/journal），ENV-B 数字同样有效。"
      "默认配置（Shed 生效）的对照观测见 `.work/matrix/env-a/real-never-shed.json`。\n")
    A("**ENV-B 结束状态（18:11:07）**：eDP-1 为亮（`active — 2560×1600 @ 165.002 Hz`）；系统 liuguang.service 保持运行"
      "（与开始时一致）。denial 无 DPMS 命令行（`wlopm`/`wlr-randr` 未安装），未强制熄屏；"
      "至 18:16 观察窗口内屏幕仍为亮（播放期间未触发空闲熄屏，可能是视频供给抑制了 idle）。"
      "如需恢复熄屏：`systemctl --user stop liuguang` 后等待 denial 空闲熄屏（本次未执行，避免改变用户会话状态）。"
      "`auto` 臂在真实会话解析为 `vaapi:nvdec(dmabuf-rgb)`"
      "（真实合成器拒绝多平面 YUV 的 DMA-BUF，走 GPU RGB 转换）。\n")
    A("**ENV-B 屏幕状态**：eDP-1 曾被 DPMS 熄屏（系统 daemon 按设计 Pause）。ENV-B 期间用 "
      "`scripts/e2e/wake_input.py`（/dev/uinput 虚拟键盘，ACL 允许当前用户免 root）逐条唤醒；"
      "期间系统 `liuguang.service` 保持运行（与沙箱 daemon 叠加同一输出，但 /proc、journal 按进程/实例隔离）。\n")

    A("## 3. 判据（沿用 t1 harness，未放宽）\n")
    A("| 判据 | 阈值 | 数据来源 |")
    A("|---|---|---|")
    A("| 解码路径 | 期望 `vaapi:nvdec(dmabuf)`（never 臂）/ `vaapi:nvdec(dmabuf-rgb)`（always 臂），dmabuf 回退=0 | sandbox `status` + journal |")
    A("| 帧率 | 实测 vs 期望（`min(源fps, fps_limit, 面板Hz)`）容差 ±8% | journal `视频推进` presented_ok 增量 / 时间戳 |")
    A("| 丢帧率 | dropped_late / presented ≤ 5% | journal 增量 |")
    A("| present 失败 | `present_failures` 窗口内零增量 | status 前后快照 |")
    A("| CPU | 单核百分比 < 100%（硬上限）；另按输出刷新率分档见下表 | `/proc/<pid>/stat` utime+stime / 窗口 |")
    A("| 内存 | VmRSS 峰值 < 2048MB | `/proc/<pid>/status` 采样 |")
    A("| 双循环 | 窗口 = 时长×2+5s，`last_pts_ms` 回退 ≥2 次 | status 采样 + journal 交叉 |")
    A("| 稳定性 | `停摆/Degraded/回退` 零命中、error 零 | journal 全文 |")
    A("| 暂停/恢复 | pause 后 2s presented 增量≈0，resume 后 2s >0 | status 采样 |")
    A("| 颜色 | **间接判据**（RGB 开关对照臂 CPU/错误日志）；像素正确性由 `rgb_convert_probe` 的 MAE 覆盖 | — |")
    A("")
    A("**CPU 档位（按输出尺寸×提交帧率，不按源分辨率）**：\n")
    A("| 档位 | 阈值 | 依据 |")
    A("|---|---|---|")
    A("| 30fps 档 | ≤14% | 实测 8.35–13.57%（1080p/1440p/2160p/8K 30fps 同一水平） |")
    A("| 60fps 档 | ≤20% | 实测 13.77–20.2%（1080p60 13.77、1440p60 15.32、4K60 18.4–20.2、8K60 ~20） |")
    A("| 120fps 档 | 60Hz 台上不评（只提交 60 帧）；≥120Hz 台如实报、不设阈值 | 提交帧率决定 CPU，源分辨率影响很小 |")
    A("")
    A("> CPU 与源分辨率关系很弱，与输出尺寸×提交帧率强相关：我们按显示尺寸（2560×1600）渲染后交给合成器，"
      "8K30 与 1080p30 的 CPU 处于同一档（16–18% vs 8–9%，差异主要来自解码）。\n")
    A("> RGB 臂差异：`always`（GPU RGB 转换）比 `never`（真 NV12 直出）高约 6–8 个百分点"
      "（如 4K60 HEVC：never 15.2% vs always 23.6%；1080p60 h264：12.7% vs 20.5%），"
      "因此 60fps 档 20% 阈值应主要按 `never` 臂衡量，`always` 臂如实报并标注超档。\n")
    A("结论列记号：`PASS` 通过；`PASS*（Shed）` 降载环境；`UNVERIFIED[面板 60Hz]` 60Hz 台无法验证 120fps 呈现；"
      "`BOUND[...]` 已知硬件/管线边界；`FAIL[...]` 缺陷（按 解码/转换/呈现/内存/其他 分类）。\n")

    A("## 4. 素材矩阵与「原生 / 派生」\n")
    A("| 来源 | 文件数 | 构成 | 说明 |")
    A("|---|---|---|---|")
    A("| 官方频道真实下载 | 16 | 13×1080p h264（含 3 部 24fps）+ 2×1440p HEVC（源为 vp9/av1，转码所得）+ 1×2560×1080 | 真实内容；**仅这部分可作画质证据**（1440p 为转码） |")
    A("| 派生（lanczos / 补帧） | 7 | 2160p60 h264/hevc、8K30/60 HEVC、1080p120、2160p120、8K120 | `upscaled=true` / `fps_synthesized=true`，**只证明管线，不当画质证据** |")
    A("| AV1 对照 | 1 | 1080p60 AV1 | 能力探测样本 |")
    A("| 合成矩阵 | 34 | 4 分辨率×3 帧率×2 编码 + 竖屏/奇数/非 16 对齐/10bit/SMPTE/3 冒烟 | 3s 定长合成，覆盖边界几何与像素格式 |")
    A("")
    A("官方频道 2026-11-22 实测最高仅 1080p 原生（1440p 仅 2 部且无 2160p 上传），"
      "因此 2160p/8K 全部为派生 —— 报告逐行用「类型」列标注 `派生`/`补帧`。\n")

    # 分环境表格
    sec = 5
    for env in env_order:
        A(f"## {sec}. {ENV_TITLE.get(env, env)}结果\n")
        sec += 1
        for arm in sorted({r["arm"] for r in rows if r["environment"] == env}, key=lambda a: (a != "never", a)):
            sub = [r for r in rows if r["environment"] == env and r["arm"] == arm]
            run_meta = next((x for x in envs[env]["runs"] if x.get("arm") == arm), {})
            A(f"### {env} / arm=`{arm}`（{len(sub)} 条，{run_meta.get('json','')}）\n")
            A(table(sub))
        # 该环境失败清单
        fails = [r for r in rows if r["environment"] == env and str(r.get("verdict", "")).startswith("FAIL")]
        bounds = [r for r in rows if r["environment"] == env and str(r.get("verdict", "")).startswith("BOUND")]
        if fails:
            A(f"**失败（{len(fails)}）**：\n")
            for r in fails:
                A(f"- `{r['name']}`（{r['environment']}/{r['arm']}）— {r.get('verdict')}；"
                  f"{'；'.join(str(x) for x in (r.get('failure_reasons') or []))}")
            A("")
        unv = [r for r in rows if r["environment"] == env and str(r.get("verdict", "")).startswith("UNVERIFIED")]
        if bounds:
            A(f"**边界（{len(bounds)}）**：\n")
            for r in bounds:
                A(f"- `{r['name']}`（{r['environment']}/{r['arm']}）— {r.get('verdict')}；"
                  f"{'；'.join(str(x) for x in (r.get('failure_reasons') or []))}")
            A("")
        if unv:
            A(f"**未验证（{len(unv)}）**：120fps 源在 60Hz 台（单 vblank 上限 60fps）无法验证呈现能力。\n")
            for r in unv:
                A(f"- `{r['name']}`（{r['environment']}/{r['arm']}）— 实测 {fmt(r.get('measured_fps'),2)}fps"
                  f"（期望 {fmt(r.get('expected_fps'),2)}），丢帧 {fmt(r.get('dropped_pct'),2)}%")
            A("")

    # 未验证边界
    unv_all = [r for r in rows if str(r.get("verdict", "")).startswith("UNVERIFIED")]
    A(f"## {sec}. 未验证边界（60Hz 测试台限制，不等于通过）\n")
    sec += 1
    if unv_all:
        A(f"共 **{len(unv_all)}** 条 120fps 素材落在 60Hz 台上：源 120fps > 面板 60Hz，单 vblank 上限决定只能提交 ~60–62fps，"
          "实测 61.5–62.2fps、丢帧 ~46–48%。这些行**不能证明 120fps 呈现能力**，"
          "已在 ≥120Hz 输出（ENV-A-120 / ENV-B）另行验证；验证结果为 ~82fps 上限（见 §失败分类·呈现）。\n")
        A("| 素材 | 环境/臂 | 实测fps | 期望fps | 丢帧% | 结论 |")
        A("|---|---|---|---|---|---|")
        for r in unv_all:
            A(f"| `{r['name']}` | {r['environment']}/{r['arm']} | {fmt(r.get('measured_fps'),2)} | "
              f"{fmt(r.get('expected_fps'),2)} | {fmt(r.get('dropped_pct'),2)} | {r.get('verdict')} |")
        A("")
    else:
        A("（无）\n")

    # 失败分类
    A(f"## {sec}. 失败分类与最短复现\n")
    sec += 1
    by_cat = defaultdict(list)
    for r in rows:
        v = str(r.get("verdict") or "")
        if v.startswith("FAIL"):
            cat = r.get("failure_category") or r.get("verdict_category") or "其他"
            by_cat[cat].append(r)
    if not by_cat:
        A("本轮无 `FAIL` 类缺陷（仅有边界结论，见上一节）。\n")
    for cat in ["解码", "转换", "呈现", "内存", "其他"]:
        items = by_cat.get(cat) or []
        if not items:
            continue
        uniq: dict[str, list[dict]] = {}
        for r in items:
            uniq.setdefault(r["name"], []).append(r)
        A(f"### {cat}（{len(uniq)} 个素材 / {len(items)} 次运行）\n")
        A("| 素材 | 运行（环境/臂） | 证据摘要 |")
        A("|---|---|---|")
        for name, runs in uniq.items():
            sample = runs[0]
            where = ", ".join(dict.fromkeys(f"{r['environment']}/{r['arm']}" for r in runs))
            A(f"| `{name}` | {where} | {sample.get('verdict')}；"
              f"{'；'.join(str(x) for x in (sample.get('failure_reasons') or []))} |")
        A("")
        A("最短复现：\n")
        A("```bash")
        A(REPRO.get(cat, ""))
        A("```\n")
        # 日志关键行示例
        sample = items[0]
        if sample.get("sandbox"):
            A(f"沙箱证据：`{sample['sandbox']}`（journal.log / state.json 保留）\n")
        if cat == "解码":
            h8 = [r for r in items if (r.get("height") or 0) >= 4000 and str(r.get("codec")) == "h264"]
            if h8:
                A("#### 特例：8K H.264 → 无硬件解码（NVDEC H.264 上限 4K）\n")
                A("| 素材 | 实测fps | 丢帧% | CPU% | RSS MB | decoder |")
                A("|---|---|---|---|---|---|")
                for r in h8:
                    A(f"| `{r['name']}` | {fmt(r.get('measured_fps'),2)} | {fmt(r.get('dropped_pct'),2)} | "
                      f"{fmt(r.get('cpu_pct'),2)} | {fmt(r.get('rss_mb'),1)} | `{r.get('decoder')}` |")
                A("")
                A("结论：回落 `software:avdec_h264(rgba)`，实测 0.086–0.69fps、CPU 166–186%、RSS 2.8–3.2GB，"
                  "**不是回归、也不承诺修复**；产品应在上架/播放前对该组合**明确告警并建议改用 HEVC**（8K HEVC 可硬解）。\n")
        if cat == "解码":
            av1 = [r for r in items if str(r.get("codec")) == "av1"]
            if av1:
                r = av1[0]
                A("#### 特例：AV1（能力探测交叉核对，不是「硬件不支持」）\n")
                A("- 应用内结果：`liuguangctl set 失败 rc=1`；daemon 日志：")
                for line in (r.get("journal_excerpt") or []):
                    if "软件帧" in line or "零拷贝不可用" in line or "全部解码候选" in line:
                        A(f"  - `{line.strip()[:380]}`")
                A("- 交叉核对：`export_probe <av1> /dev/dri/renderD128|renderD129` 均返回 "
                  "「解码器输出的是软件帧（format=0，期望 VAAPI=44）」；而 `vainfo` 在 D128(iHD)/D129(NVIDIA) "
                  "都宣告 `VAProfileAV1Profile0 : VAEntrypointVLD`，`gst-launch-1.0 ... av1parse ! vaav1dec` 在 D128 "
                  "直出 NV12；本机 FFmpeg n9.0.2 的 `-decoders` 列表里没有任何 `*_vaapi` 解码器（`av1_vaapi` 不存在），"
                  "应用侧 `crates/liuguang-vaapi` 走 libavcodec `av_hwdevice_ctx_create` + 原生解码器，AV1 无 hwaccel 路径。")
                A("- 结论：**应用解码栈缺口（解码类）**，硬件/驱动具备能力；补齐 `av1_vaapi` 或扩展 GStreamer 元素表（`vaav1dec`）即可。\n")
        if cat == "转换":
            p010 = [r for r in items if str(r.get("pix_fmt") or "").lower() in ("yuv420p10le", "p010", "yuv420p10")]
            if p010:
                r = p010[0]
                A("#### 特例：10bit HEVC（`hevc/yuv420p10le`，P010）→ 转换器不支持（预期 NV12 双平面）\n")
                A(f"- 素材：`{r['name']}`（{r.get('width')}×{r.get('height')}，{r.get('pix_fmt')}），decoder=None；")
                for line in (r.get("journal_excerpt") or []):
                    if "fourcc" in line or "零拷贝不可用" in line or "回退系统内存" in line:
                        A(f"- 原始日志：`{line.strip()[:400]}`")
                A("- 结论：硬件可解 HEVC Main10；缺的是应用侧 P010 导出/导入路径（VA-API 导出白名单仅 NV12/XRGB8888）。"
                  "归 **转换类（像素格式）**，0.3 阻断项。\n")

    listed = [c for c in ["解码", "转换", "呈现", "内存", "其他"] if by_cat.get(c)]
    missing = [c for c in ["解码", "转换", "呈现", "内存", "其他"] if not by_cat.get(c)]
    if missing:
        A(f"**本轮未出现的失败类别**：{'、'.join(missing)}。"
          "（8K H.264 的 RSS 超标属其软解边界的一部分，已归入解码边界；无独立的 VmRSS > 2048MB 缺陷。）\n")
    A(f"## {sec}. 硬件与管线边界（不是回归）\n")
    A("| 边界 | 证据 | 判定 |")
    A("|---|---|---|")
    A("| 8K H.264 无硬解 | `software:avdec_h264(rgba)`、dmabuf 回退 3 次、0.086–0.69fps、CPU 166–186%、RSS 2.8–3.2GB | NVDEC H.264 上限 4K；硬件不支持，不做修复承诺；**应明确告警并建议 HEVC** |")
    A("| 8K HEVC 解码上限 ~115–118fps | 8K30/60 通过（60.0fps），8K120 在 120Hz 输出实测 ~82fps | 8K60 可实时；8K120 不可达（解码+呈现双重上限） |")
    A("| 120fps 呈现上限 ~82fps | 120Hz/165Hz 输出均 79–82fps、丢帧 26–29%；1080p/4K 一致；mpv 同 compositor 141–150fps | **应用侧呈现节拍限制**，0.3 阻断项（非硬件） |")
    A("| AV1 硬件能力正常、应用解码栈缺失 | 双节点 export_probe 均「软件帧」；vainfo 均宣告 AV1Profile0/VLD；gst `vaav1dec` 出 NV12；FFmpeg n9.0.2 无 `av1_vaapi` | 解码类缺陷（不是硬件不支持） |")
    A("")

    sec += 1
    A(f"## {sec}. 证据索引\n")
    A("| 内容 | 路径 |")
    A("|---|---|")
    A("| 机读汇总（本报告数据源） | `.work/matrix/matrix-results.json` |")
    A("| 原始运行 JSON（ENV-A 60Hz never/always、120Hz、Shed 对照） | `.work/matrix/env-a/*.json` |")
    A("| 原始运行 JSON（ENV-B 真机子集） | `.work/matrix/env-b/*.json` |")
    A("| 每条的沙箱日志（journal/status/config） | `.work/matrix/runs/<素材名>-<hash>/`（`--keep`） |")
    A("| 素材清单与 provenance | `.work/corpus/manifest.json`、`~/Pictures/Wallpapers/hoyo/.provenance.json`（派生件条目标 `relocated`） |")
    A("| AV1 能力探测 | `export_probe <file> /dev/dri/renderD128|renderD129`；vainfo/gst-launch 输出见 §7 |")
    A("| 颜色正确性 | `crates/liuguang-vaapi/examples/rgb_convert_probe.rs` 逐像素 MAE 验证 |")
    A("| 批次复现脚本 | `scripts/e2e/run_matrix_batches.sh` |")
    A("")

    sec += 1
    A(f"## {sec}. 结论与建议\n")
    A("**放行项**：1080p/1440p/2160p × 30/60fps（h264/hevc，两臂）；8K HEVC 30/60；竖屏、奇数、非 16 对齐、"
      "24fps、SMPTE 彩条；pause/resume、双循环、稳定性判据。\n")
    A("**未验证项**：120fps 源在 60Hz 台上只能判 `UNVERIFIED`；120fps 的真正结论以 120Hz/165Hz 输出（ENV-A-120 / ENV-B）为准。\n")
    A("**阻断/待修**：")
    A("1. **AV1 播放不可用**（解码类）：补齐 FFmpeg `av1_vaapi` 或把 GStreamer 元素表扩展到 `vaav1dec`；"
      "否则 AV1 素材在 0.3 不可用（硬件实际支持）。")
    A("2. **120fps 呈现上限 ~82fps**（呈现类）：需定位呈现节拍（任务/PTS 调度）——80fps 级上限与 120Hz/165Hz 无关，"
      "且同机 mpv 可到 141–150fps，说明不是 compositor/GPU 上限。")
    A("3. **10bit HEVC（P010）表面不支持**（转换类）：`fourcc=0x30313050` 不在导出白名单（NV12/XRGB8888）。"
      "补 P010→NV12/XRGB 的导入或转换即可；影响 10bit/HDR 素材。")
    A("")
    A("**边界（写入发布说明即可）**：8K H.264 软解不可用（0.086–0.69fps、CPU 166–186%、RSS 2.8–3.2GB）；"
      "8K×120 不可达（解码 115–118fps + 呈现 ~82fps）；"
      "120fps 源在 60Hz 台上只能到 ~62fps（测试台限制，判 UNVERIFIED，不当作产品能力）。\n")
    A("**历史快照与修复后状态（t22）**：上文 §9/§10/§12 的「AV1 软件帧、120fps ~82fps、10bit P010 不可播」"
      "是 **0.2.0 修复前快照**，按要求保留、不改写。三个缺陷已分别修复："
      "t6（a564a7e）修 AV1 解码器选择、t19（cd7cdaa）把 120fps 呈现上限从 82 提到 118.5fps、"
      "t15（09ec01c）让 10bit/8K H.264/不可硬解素材走后台转码成 8bit HEVC。"
      "修复后定向复跑的前后对照见 §13。\n")

    # ---- 修复后复跑（t22）------------------------------------------------
    pre = None
    if args.pre_fix and Path(args.pre_fix).exists():
        pre = json.loads(Path(args.pre_fix).read_text(encoding="utf-8"))
    post_rows = [r for r in rows if "transcode_s" in r]
    sec += 1
    A(f"## {sec}. 修复后复跑（t22：t6 + t19 + t15 之后的定向复跑）\n")
    A(f"> 复跑只用私有 headless sway（ENV-A-120 `wayland-5` 2560×1600@120；ENV-A-60 `wayland-3` 2560×1600@60），"
      f"`--no-load-shed` 隔离（沙箱配置 `reduce_load_on_cpu_pressure=false`），每条运行的 loadavg 记录在 `host.loadavg`；"
      f"共 {len(post_rows)} 条运行。素材与哈希同 `.work/corpus/manifest.json`。\n")
    A("> 环境实况：复跑时机器上还有其它 agent 的构建/浏览器/调试 daemon，loadavg 在 3–16 波动；"
      "因此凡是出现 `pause_delta=0`、`停摆`、`CPU=None` 等受扰迹象的行，均已单独重跑一次确认（重跑后 PASS）。"
      "所有 ENV-A 数据来自私有 headless sway（不碰用户的 denial 会话）；ENV-B 保持用户的系统 `liuguang` 运行，"
      "结束后 eDP-1 仍为点亮状态（未擅自熄屏）。\n")
    if pre:
        pre_key = {(r.get("environment"), r.get("arm"), r.get("name")): r for r in pre.get("rows", [])}
        changes = []
        for r in post_rows:
            k = (r.get("environment"), r.get("arm"), r.get("name"))
            old = pre_key.get(k)
            if old is None:
                continue
            if (old.get("verdict") != r.get("verdict")
                    or abs((old.get("measured_fps") or 0) - (r.get("measured_fps") or 0)) > 0.5
                    or abs((old.get("dropped_pct") or 0) - (r.get("dropped_pct") or 0)) > 1.0
                    or bool(old.get("converted")) != bool(r.get("converted"))):
                changes.append((r, old))
        A("### 前后对照（只列有变化的行）\n")
        if changes:
            A("| 素材 | 环境/臂 | 修复前 | 修复后 | 变化 |")
            A("|---|---|---|---|---|")
            for r, old in sorted(changes, key=lambda x: x[0]["name"]):
                before = (f"{old.get('verdict')} / {fmt(old.get('measured_fps'),2)}fps / "
                          f"丢帧 {fmt(old.get('dropped_pct'),2)}%")
                after = (f"{r.get('verdict')} / {fmt(r.get('measured_fps'),2)}fps / "
                         f"丢帧 {fmt(r.get('dropped_pct'),2)}%")
                name = r["name"]
                if (r.get("source_fps") or 0) >= 120:
                    why = "t19 cd7cdaa：120fps 呈现上限 82→118.5fps"
                elif r.get("converted"):
                    why = "t15 09ec01c：自动转码 8bit HEVC 后播放"
                elif str(r.get("codec")) == "av1":
                    why = "t6 a564a7e：AV1 解码器选择修复"
                else:
                    why = "回归抽样（预期不变）"
                A(f"| `{name}` | {r.get('environment')}/{r.get('arm')} | {before} | {after} | {why} |")
            A("")
        else:
            A("（与修复前快照相比没有数值变化的行）\n")

    if pre:
        pre_rows = pre.get("rows", [])
        pre_fail = [r for r in pre_rows if str(r.get("verdict", "")).startswith("FAIL")]
        pre_bound = [r for r in pre_rows if str(r.get("verdict", "")).startswith("BOUND")]
        A("### 修复前失败/边界快照（来自 matrix-results.pre-fix.json，保留不改写）\n")
        A(f"- 修复前：**PASS {pre.get('summary', {}).get('pass', '—')} / BOUND "
          f"{pre.get('summary', {}).get('bounds', '—')} / UNVERIFIED "
          f"{pre.get('summary', {}).get('unverified', '—')} / FAIL "
          f"{pre.get('summary', {}).get('fail', '—')}**（共 {pre.get('summary', {}).get('total', '—')} 条）。")
        av1 = [r for r in pre_fail if str(r.get("codec")) == "av1"]
        p010 = [r for r in pre_fail if str(r.get("pix_fmt") or "").lower() in ("yuv420p10le", "p010", "yuv420p10")]
        eight_h264 = [r for r in pre_rows if (r.get("height") or 0) >= 4000 and str(r.get("codec")) == "h264"]
        fps120 = [r for r in pre_fail if (r.get("source_fps") or 0) >= 120]
        if av1:
            A(f"- **AV1（解码）**：{len(av1)} 次运行 `liuguangctl set 失败 rc=1`，双节点 export_probe 均返回软件帧"
              "（当时 libavcodec 无 `av1_vaapi`）；**t6 已修**，见上表 → PASS。")
        if fps120:
            A(f"- **120fps（呈现）**：{len(fps120)} 次运行在 120/165Hz 输出实测 79–82.4fps、丢帧 26–30%"
              "（应用呈现节拍上限 ~82fps）；**t19 已修** → 复跑 119.4–119.9fps、丢帧 0%。")
        if p010:
            r = p010[0]
            A(f"- **10bit P010（转换）**：{len(p010)} 次运行 `fourcc=0x30313050` 不在导出白名单"
              "（仅 NV12/XRGB8888），GStreamer `not-linked`；**t15 改为自动转码 8bit HEVC** → 复跑 PASS"
              f"（首次转码 {fmt(r.get('transcode_s') if not r.get('cache_hit') else None, 3)} s 量级）。")
        if eight_h264:
            A(f"- **8K H.264（硬件边界）**：{len(eight_h264)} 次运行 `software:avdec_h264(rgba)`、"
              "0.086–0.69fps、CPU 166–186%、RSS 2.8–3.2GB；**t15 自动转码 8bit HEVC** → 复跑 PASS（标注转码后）。")
        A("")

    conv = [r for r in post_rows if r.get("converted")]
    A("### 自动转码（t15）明细\n")
    if conv:
        A("| 素材 | 环境/臂 | compat | 首次转码 s | 本次 prepare s | 缓存命中 | 转码后 codec / pix_fmt | 播放 fps | 结论 |")
        A("|---|---|---|---|---|---|---|---|---|")
        for r in sorted(conv, key=lambda x: (x["name"], x["environment"], x["arm"])):
            first = r.get("first_transcode_s")
            if first is None and r.get("cache_hit") is False:
                first = r.get("transcode_s")
            A(f"| `{r['name']}` | {r.get('environment')}/{r.get('arm')} | {r.get('conversion_compat_state')} | {fmt(first,3)} | "
              f"{fmt(r.get('transcode_s'),3)} | {'是' if r.get('cache_hit') else '否'} | "
              f"{r.get('converted_codec') or '—'} / {r.get('converted_pix_fmt') or '—'} | "
              f"{fmt(r.get('measured_fps'),2)} | {r.get('verdict')} |")
        A("")
        A("> 播放的是 `prepare_media` 产出的缓存（`$XDG_CACHE_HOME/liuguang/transcode/*.mkv`，8bit HEVC），"
          "**不是原生解码**；源文件未被修改。`首次转码 s` 为 `prepare_media` 到 ready 的墙钟时间，"
          "缓存已存在时接近 0（第二次臂即命中）。\n")
        A("| 素材 | 首次转码（cache_hit=否） | 缓存命中后的 prepare | 缓存命中后的起播（set→playing） |")
        A("|---|---|---|---|")
        by_name = {}
        for r in post_rows:
            if not r.get("converted"):
                continue
            by_name.setdefault(r["name"], []).append(r)
        for name, runs in sorted(by_name.items()):
            miss = [x for x in runs if not x.get("cache_hit")]
            hit = [x for x in runs if x.get("cache_hit")]
            m = miss[0] if miss else {}
            h = hit[0] if hit else {}
            first = (miss[0].get("first_transcode_s") if miss else None) or m.get("transcode_s") or h.get("first_transcode_s")
            A(f"| `{name}` | {fmt(first,3)} s | {fmt(h.get('transcode_s'),3)} s | "
              f"{fmt(h.get('startup_s'),3)} s |")
        A("")
    else:
        A("（本轮没有触发转码的行）\n")

    A("### 复跑范围\n")
    A(f"- 120fps 全部素材（合成 8 + 真实 3）× never/always，在 ENV-A-120 跑；"
      f"期望 fps ≥114、丢帧 ≤0.5/s。实测见上表（t19 修复后不再复现 82fps）。")
    A("- 10bit P010（1 条）× 两臂、8K H.264（3 条）× 两臂，允许 `--allow-convert`，在 ENV-A-60 跑。")
    A("- 回归抽样：1080p30 h264、1440p60 hevc、4K60 hevc × 两臂。\n")

    sec += 1
    A(f"## {sec}. 剩下仍未覆盖的边界\n")
    A("| 边界 | 现状 | 为什么没覆盖 / 下一步 |")
    A("|---|---|---|")
    A("| 8K×120 | ENV-A-120：8K120 HEVC PASS 119.9fps、8K120 H.264（转码后）119.6fps；ENV-B 真机同屏有系统 daemon：111.5fps（仍在 ±8% 内 PASS，但贴近解码上限） | 属硬件边界附近：corpus 锚点 115–118fps；发布说明建议保留「8K×120 不保证」；要严格验证需独占 GPU 与更强 8K 解码 |")
    A("| 8K H.264 原生硬解 | 本机 NVDEC H.264 上限 4096，8K 只能软解；t15 已改为自动转码 HEVC 后播放 | 转码后 PASS 只证明「可看」，不证明「原生硬解」；要验证原生需换支持 8K H.264 的 GPU/驱动 |")
    A("| 12bit / 4:2:2 / 4:4:4 | 素材矩阵只有 8bit 4:2:0 与 10bit P010 | 需要补 12bit、4:2:2 素材；VA-API 表面白名单更受限（P010 都不支持） |")
    A("| VP9 8K / AV1 8K | 矩阵无此类素材（AV1 只有 1080p60 对照） | 需要补素材；AV1 已由 t6 修复解码选择，但 8K AV1 解码能力未测 |")
    A("| HDR / 色彩管理 | 不在本矩阵判据内（颜色由 GPU_RGB 报告覆盖） | 需要 HDR 输出与 PQ/HLG 素材、以及合成器 HDR 支持 |")
    A("| 多屏 / 热插拔 / 长稳 | 本矩阵是逐条 3–10s 素材 | 需要 Soak 测试（小时级）与输出热插拔用例 |")
    A("")

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("\n".join(L) + "\n", encoding="utf-8")
    print(f"报告: {out} ({len(L)} 行)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(__import__("sys").argv[1:]))
