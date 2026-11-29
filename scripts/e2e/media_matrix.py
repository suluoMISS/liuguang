#!/usr/bin/env python3
"""素材矩阵判据：每个视频一个**独立沙箱 daemon**，采集帧率/丢帧/CPU/内存/循环/暂停。

为什么必须独立沙箱
------------------
系统里通常已经有一个正在播放的 liuguang。用它的 socket 测矩阵会互相抢媒体、
抢 CPU，而且改它的配置/暂停会打扰用户桌面。本脚本给每个素材起一个
`--socket/--state-file/--config` 全独立的 daemon（日志也落在沙箱里），
测完 SIGTERM + 清理，不触碰系统 daemon。

判据（对应任务 t1）
-------------------
1. 解码路径：`liuguangctl status` 的 `decoder` 字段，默认期望
   `vaapi:nvdec(dmabuf-rgb)`；同时要求 `dmabuf.is_dmabuf=true` 且 fallbacks=0。
2. 帧率：journal（沙箱 daemon 的 stderr tracing，相当于该实例的 journalctl）
   里 `视频推进` 行的 `presented_ok` 增量 / 日志时间戳差。
3. 丢帧：同一对行的 `dropped_late` 增量，另加 status 的 present_failures 增量。
4. 颜色：**不做假像素判据**。denial 下 grim 截图不可靠，且 daemon 不暴露像素。
   本脚本做三件可验证的事：
     a) status/journal 确认解码路径（上面第 1 条）；
     b) ffmpeg 对同一素材抽一帧 rgb24 参考帧（证明源可解、给出通道统计）；
     c) 对比 `video_dmabuf_rgb` 开关（auto/RGB vs never/native）前后同一素材的
        CPU/错误日志，作为"RGB 转换确实在跑、没把管线搞坏"的间接证据。
   颜色正确性由既有逐像素 MAE 验证覆盖（`rgb_convert_probe` 回读 vs ffmpeg
   参考帧），本报告只标注覆盖关系，不伪造 daemon 像素对比。
5. CPU：`/proc/<pid>/stat` 的 utime+stime 增量 / 墙钟 / CLK_TCK（单核百分比）。
6. 内存：`/proc/<pid>/status` 的 VmRSS 周期采样（记录峰值与末值）。
7. 循环：等待 >= 2 个循环点（素材时长 x2 + 5s，受 --timeout 约束），统计
   journal 里 `停摆|Degraded|回退` 的条数。
8. 暂停/恢复：pause 后 2s、resume 后 2s 的 presented_ok 增量。

降级环境
--------
loadshed 在 PSI>=20 时把视频提交上限压到 30fps（journal 里
`CPU 压力档位变化 ... to=Shed`）。测量前必须确认没有 `to=Shed`：
- 默认：检测到就在报告里标 `degraded=true`。目标 <=30fps 时 30fps cap
  不改变该条有效上限，仍按实测判定（表中结果加 `*`）；目标 >30fps 时
  无法验证目标帧率，该条 fps 判据标 `degraded` 并失败；
- `--wait-normal`：最多轮询 180s，等一条 `to=Normal` 后继续。

用法
----
    python3 scripts/e2e/media_matrix.py --list
    python3 scripts/e2e/media_matrix.py --only 'smoke-*' --keep
    python3 scripts/e2e/media_matrix.py --timeout 240 --wait-normal
    python3 scripts/e2e/media_matrix.py --media-dir .work/corpus/matrix \
        --out .work/matrix/matrix-results.json --keep

二进制通过 `LIUGUANG` / `LIUGUANGCTL` 环境变量覆盖，默认 PATH 里的同名程序。
"""

from __future__ import annotations

import argparse
import fnmatch
import hashlib
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

# ---------------------------------------------------------------------------
# 路径与常量
# ---------------------------------------------------------------------------

REPO = Path(__file__).resolve().parents[2]
WORK_ROOT = REPO / ".work" / "matrix"
DEFAULT_MEDIA = REPO / ".work" / "corpus" / "matrix"
DEFAULT_OUT = WORK_ROOT / "matrix-results.json"
DEFAULT_EXPECTED_DECODER = "vaapi:nvdec(dmabuf-rgb)"

CLK_TCK = os.sysconf("SC_CLK_TCK") if hasattr(os, "sysconf") else 100

# 默认遵循产品默认（true）；--no-load-shed 关闭 CPU 压力降载阈值，
# 用于共享机器上的容量测量（否则测到的是系统负载而不是管线上限）。
REDUCE_LOAD_ON_CPU_PRESSURE = True

# --allow-convert（t15 自动兼容）：compat=needs_conversion 的素材先 prepare_media
# 转成 8bit HEVC 缓存，再用缓存起播测量。默认关闭，保持 0.2.0 旧语义。
ALLOW_CONVERT = False
CONVERT_CACHE = WORK_ROOT / "convert-cache"
PROTOCOL_VERSION = 1

VIDEO_PROGRESS = "视频推进"
SHED_MARK = "CPU 压力档位变化"
SHED_TO = "to=Shed"
SHED_FROM = "to=Normal"

# 停摆/降级/回退：任务要求的三个词；大小写敏感（源码就是这么写的）。
STABILITY_PATTERNS = ("停摆", "Degraded", "回退")

# 给 main window 之后的操作留的时间（秒）。pause 2 + resume 2 + 状态查询余量。
PAUSE_RESERVE = 7.0
DAEMON_STOP_RESERVE = 3.0
RGB_ARM_STARTUP_RESERVE = 14.0


# ---------------------------------------------------------------------------
# 小工具
# ---------------------------------------------------------------------------


def eprint(*args: object) -> None:
    print(*args, file=sys.stderr, flush=True)


def now_iso() -> str:
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def which_or_env(env_name: str, default: str) -> str:
    value = os.environ.get(env_name)
    if value:
        return value
    return shutil.which(default) or default


def run_cmd(
    argv: list[str],
    timeout: float = 20.0,
    env: dict[str, str] | None = None,
) -> tuple[int, str, str]:
    """跑一个短命令；超时/异常都折成 (rc, out, err)。"""
    try:
        proc = subprocess.run(
            argv,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            stdin=subprocess.DEVNULL,
            timeout=max(1.0, timeout),
            env=env,
            check=False,
        )
        return (
            proc.returncode,
            proc.stdout.decode("utf-8", "replace"),
            proc.stderr.decode("utf-8", "replace"),
        )
    except subprocess.TimeoutExpired:
        return (124, "", f"timeout after {timeout:.1f}s: {argv!r}")
    except OSError as exc:
        return (127, "", f"{exc}: {argv!r}")


def sha8(text: str) -> str:
    return hashlib.sha1(text.encode("utf-8")).hexdigest()[:8]


def slugify(name: str) -> str:
    slug = re.sub(r"[^A-Za-z0-9._-]+", "_", name).strip("._-")
    return (slug or "item")[:80]


def fmt_num(value: object, digits: int = 2) -> str:
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, (int, float)):
        if value != value:  # NaN
            return "nan"
        return f"{value:.{digits}f}"
    if value is None:
        return "-"
    return str(value)


# ---------------------------------------------------------------------------
# 媒体探测 / 参考帧
# ---------------------------------------------------------------------------


def ffprobe_media(ffprobe: str, path: Path) -> dict:
    argv = [
        ffprobe,
        "-v",
        "error",
        "-select_streams",
        "v:0",
        "-show_entries",
        "stream=codec_name,width,height,avg_frame_rate,r_frame_rate,pix_fmt",
        "-show_entries",
        "format=duration,size,format_name",
        "-of",
        "json",
        str(path),
    ]
    rc, out, err = run_cmd(argv, timeout=30)
    if rc != 0:
        return {"ok": False, "error": f"ffprobe rc={rc}: {err.strip()[:500]}"}
    try:
        data = json.loads(out)
    except json.JSONDecodeError as exc:
        return {"ok": False, "error": f"ffprobe JSON 解析失败: {exc}"}
    streams = data.get("streams") or []
    fmt = data.get("format") or {}
    if not streams:
        return {"ok": False, "error": "没有视频流"}
    st = streams[0]
    return {
        "ok": True,
        "codec": st.get("codec_name"),
        "width": int(st.get("width") or 0),
        "height": int(st.get("height") or 0),
        "avg_frame_rate": st.get("avg_frame_rate"),
        "r_frame_rate": st.get("r_frame_rate"),
        "pix_fmt": st.get("pix_fmt"),
        "duration_s": float(fmt.get("duration") or 0.0),
        "size_bytes": int(fmt.get("size") or 0),
        "format_name": fmt.get("format_name"),
    }


def parse_rate(text: str | None) -> float:
    if not text or text in ("0/0", "N/A"):
        return 0.0
    if "/" in text:
        num, _, den = text.partition("/")
        try:
            n = float(num)
            d = float(den)
        except ValueError:
            return 0.0
        return n / d if d else 0.0
    try:
        return float(text)
    except ValueError:
        return 0.0


def extract_reference_frame(
    ffmpeg: str,
    path: Path,
    pts_s: float,
    width: int,
    height: int,
    timeout: float = 60.0,
) -> dict:
    """ffmpeg 原地解码一帧 rgb24，流式计算通道统计（不落盘、不比较像素）。

    这是任务书第 4 条要求的参考帧抽取。它只能证明"源本身可解、给出源画面统计"，
    **不能**证明 daemon 上屏颜色正确（daemon 不暴露像素）。
    """
    argv = [
        ffmpeg,
        "-v",
        "error",
        "-nostdin",
        "-ss",
        f"{max(0.0, pts_s):.3f}",
        "-i",
        str(path),
        "-frames:v",
        "1",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-",
    ]
    started = time.monotonic()
    try:
        proc = subprocess.Popen(
            argv,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            stdin=subprocess.DEVNULL,
        )
    except OSError as exc:
        return {"ok": False, "error": f"{exc}: {argv!r}"}
    frame = bytearray()
    total = 0
    expected = max(0, width * height * 3)
    rc = -1
    err = ""
    try:
        assert proc.stdout is not None
        while True:
            if time.monotonic() - started > timeout:
                proc.kill()
                return {"ok": False, "error": f"ffmpeg 参考帧超时 {timeout:.1f}s"}
            chunk = proc.stdout.read(1 << 20)
            if not chunk:
                break
            total += len(chunk)
            frame.extend(chunk)
        rc = proc.wait(timeout=10)
        err = proc.stderr.read().decode("utf-8", "replace") if proc.stderr else ""
    finally:
        for stream in (proc.stdout, proc.stderr):
            if stream is not None:
                try:
                    stream.close()
                except OSError:
                    pass
    if rc != 0:
        return {
            "ok": False,
            "error": f"ffmpeg rc={rc}: {err.strip()[:500]}",
            "bytes": total,
            "expected_bytes": expected,
        }
    # 用切片做 C 级 sum/min/max；8K 一帧 100MB，逐字节 Python 循环会拖慢判据。
    data = bytes(frame)
    pixels = total // 3
    usable = min(pixels, expected // 3) if expected else pixels
    if usable <= 0:
        return {"ok": False, "error": "ffmpeg 没有输出完整帧", "bytes": total}
    planes = [data[0 : usable * 3 : 3], data[1 : usable * 3 : 3], data[2 : usable * 3 : 3]]
    sums = [sum(plane) for plane in planes]
    mins = [min(plane) for plane in planes]
    maxs = [max(plane) for plane in planes]
    means = [sums[i] / usable for i in range(3)]
    # 方差用抽样估计（≤ ~25 万点），避免 8K 再做 3300 万次 Python 乘法。
    stride = max(1, usable // 250_000)
    sq = [0.0, 0.0, 0.0]
    sampled = 0
    for i in range(0, usable, stride):
        base = i * 3
        r = data[base]
        g = data[base + 1]
        b = data[base + 2]
        sq[0] += r * r
        sq[1] += g * g
        sq[2] += b * b
        sampled += 1
    stdev = [
        max(0.0, (sq[i] / sampled) - means[i] * means[i]) ** 0.5 if sampled else 0.0
        for i in range(3)
    ]
    return {
        "ok": True,
        "pts_s": round(pts_s, 3),
        "width": width,
        "height": height,
        "bytes": total,
        "expected_bytes": expected,
        "size_matches": total == expected,
        "pixels": usable,
        "mean_rgb": [round(v, 2) for v in means],
        "stdev_rgb": [round(v, 2) for v in stdev],
        "stdev_sampled": sampled,
        "stdev_stride": stride,
        "min_rgb": mins,
        "max_rgb": maxs,
        "non_monochrome": (max(maxs) - min(mins)) > 16,
        "note": "源解码参考帧统计；不是 daemon 上屏像素（见报告 color 字段）",
    }


# ---------------------------------------------------------------------------
# journal（沙箱 daemon 的 tracing stderr）解析
# ---------------------------------------------------------------------------

_TS_RE = re.compile(
    r"^(?P<ts>\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z)\s+"
    r"(?P<level>[A-Z]+)\s+(?P<target>\S+):\s(?P<rest>.*)$"
)
_KV_RE = re.compile(r"(?P<key>[A-Za-z_][A-Za-z0-9_]*)=(?P<value>\"[^\"]*\"|\S+)")


def parse_timestamp(text: str) -> float:
    try:
        return datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


def parse_journal_line(raw: str) -> dict | None:
    m = _TS_RE.match(raw.rstrip("\n"))
    if not m:
        return None
    rest = m.group("rest")
    fields: dict[str, str] = {}
    for kv in _KV_RE.finditer(rest):
        value = kv.group("value")
        if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
            value = value[1:-1]
        fields[kv.group("key")] = value
    # 消息是字段之后的那段（tracing 把 message 放最后）；简单取最后一个引号串或无字段尾部。
    msg = ""
    quoted = re.findall(r'"([^"]*)"', rest)
    if quoted:
        msg = quoted[-1]
    else:
        # 没有引号的消息：去掉已识别 kv 之后的部分。
        tail = _KV_RE.sub("", rest).strip()
        msg = tail
    nums: dict[str, int] = {}
    for key in (
        "presented_dequeued",
        "presented_ok",
        "present_failures",
        "dropped_late",
        "dropped_queue_full",
        "skipped",
        "queue_len",
        "last_pts_ms",
    ):
        value = fields.get(key)
        if value is None:
            continue
        if value.startswith("Some(") and value.endswith(")"):
            value = value[5:-1]
        try:
            nums[key] = int(value)
        except ValueError:
            continue
    return {
        "ts": parse_timestamp(m.group("ts")),
        "ts_text": m.group("ts"),
        "level": m.group("level"),
        "target": m.group("target").strip(),
        "msg": msg,
        "fields": fields,
        "nums": nums,
        "raw": raw.rstrip("\n"),
    }


def read_journal(path: Path) -> list[dict]:
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return []
    lines = []
    for raw in text.splitlines():
        parsed = parse_journal_line(raw)
        if parsed is not None:
            lines.append(parsed)
    return lines


def video_lines(lines: list[dict]) -> list[dict]:
    return [line for line in lines if line["msg"] == VIDEO_PROGRESS]


def shed_state(lines: list[dict]) -> dict:
    transitions: list[dict] = []
    for line in lines:
        if SHED_MARK not in line["msg"]:
            continue
        frm = line["fields"].get("from")
        to = line["fields"].get("to")
        if to is None:
            # tracing 的 Debug 输出可能是 to=Shed / to="Shed"
            m = re.search(r"\bto=(?:Some\()?\"?([A-Za-z]+)\"?\)?", line["raw"])
            to = m.group(1) if m else None
        transitions.append(
            {
                "ts": line["ts"],
                "ts_text": line["ts_text"],
                "from": frm,
                "to": to,
                "raw": line["raw"],
            }
        )
    current = transitions[-1]["to"] if transitions else "Normal"
    return {
        "current": current,
        "degraded": current == "Shed",
        "transitions": transitions,
        "shed_events": sum(1 for t in transitions if t.get("to") == "Shed"),
        "normal_events": sum(1 for t in transitions if t.get("to") == "Normal"),
    }


def wait_normal(
    log_path: Path,
    max_seconds: float,
    is_alive,
) -> dict:
    started = time.monotonic()
    last_state = shed_state(read_journal(log_path))
    while time.monotonic() - started < max_seconds:
        last_state = shed_state(read_journal(log_path))
        if not last_state["degraded"]:
            return {
                "waited_s": round(time.monotonic() - started, 2),
                "resolved": True,
                "state": last_state,
            }
        if not is_alive():
            break
        time.sleep(1.0)
    return {
        "waited_s": round(time.monotonic() - started, 2),
        "resolved": not last_state["degraded"],
        "state": last_state,
    }


def count_stability(lines: list[dict]) -> dict:
    counts = {pattern: 0 for pattern in STABILITY_PATTERNS}
    samples: list[dict] = []
    errors: list[dict] = []
    error_total = 0
    warnings = 0
    for line in lines:
        for pattern in STABILITY_PATTERNS:
            if pattern in line["raw"]:
                counts[pattern] += 1
                if len(samples) < 8:
                    samples.append({"pattern": pattern, "raw": line["raw"]})
        if line["level"] == "ERROR":
            error_total += 1
            if len(errors) < 8:
                errors.append({"ts": line["ts_text"], "raw": line["raw"]})
        if line["level"] == "WARN":
            warnings += 1
    return {
        "counts": counts,
        "total": sum(counts.values()),
        "samples": samples,
        "error_count": error_total,
        "error_samples": errors,
        "warn_count": warnings,
    }


def error_count(lines: list[dict]) -> int:
    return sum(1 for line in lines if line["level"] == "ERROR")


# ---------------------------------------------------------------------------
# /proc 采样
# ---------------------------------------------------------------------------


def read_proc_ticks(pid: int) -> int | None:
    try:
        stat = Path(f"/proc/{pid}/stat").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    # comm 里可能有空格/括号；从最后一个 ") " 切，避免字段错位。
    _, _, rest = stat.rpartition(") ")
    parts = rest.split()
    if len(parts) < 13:
        return None
    try:
        return int(parts[11]) + int(parts[12])
    except ValueError:
        return None


def read_proc_rss_kb(pid: int) -> int | None:
    try:
        text = Path(f"/proc/{pid}/status").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    for line in text.splitlines():
        if line.startswith("VmRSS:"):
            try:
                return int(line.split()[1])
            except (IndexError, ValueError):
                return None
    return None


def pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    # 僵尸进程也算死了
    try:
        stat = Path(f"/proc/{pid}/stat").read_text(encoding="utf-8", errors="replace")
        _, _, rest = stat.rpartition(") ")
        return not rest.startswith("Z")
    except OSError:
        return False


# ---------------------------------------------------------------------------
# liuguangctl / status
# ---------------------------------------------------------------------------


def liuguangctl(ctl: str, socket: Path, *args: str, timeout: float = 20.0) -> tuple[int, str, str]:
    return run_cmd([ctl, "--socket", str(socket), *args], timeout=timeout)


def parse_status(text: str) -> dict:
    result: dict = {
        "raw": text,
        "channels": [],
        "video": {},
        "present": {},
        "dmabuf": {},
    }
    current_channel: dict | None = None
    for raw in text.splitlines():
        line = raw.rstrip()
        m = re.match(r"^channel\[([^\]]+)\]:\s*(.*)$", line)
        if m:
            body = m.group(2)
            ch = {
                "output": m.group(1),
                "state": _search(body, r"state=(\S+)"),
                "media": _search(body, r"media=(.*?) decoder="),
                "decoder": _search(body, r"decoder=(\S+)"),
                "paused": _search(body, r"paused=(\S+)") == "true",
                "pinned": _search(body, r"pinned=(\S+)") == "true",
            }
            result["channels"].append(ch)
            current_channel = ch
            continue
        m = re.match(r"^\s*video:\s*(.*)$", line)
        if m:
            body = m.group(1)
            result["video"] = {
                "presented": _int_search(body, r"presented=(\d+)"),
                "dropped_late": _int_search(body, r"dropped_late=(\d+)"),
                "dropped_queue_full": _int_search(body, r"dropped_queue=(\d+)"),
                "queue_len": _int_search(body, r"queue_len=(\d+)"),
                "last_pts_ms": _int_search(body, r"last_pts_ms=Some\((\d+)\)"),
            }
            continue
        m = re.match(r"^\s*present:\s*(.*)$", line)
        if m:
            body = m.group(1)
            result["present"] = {
                "presented_ok": _int_search(body, r"ok=(\d+)"),
                "present_failures": _int_search(body, r"failures=(\d+)"),
                "consecutive_failures": _int_search(body, r"consecutive_failures=(\d+)"),
            }
            continue
        m = re.match(r"^\s*dmabuf:\s*(.*)$", line)
        if m:
            body = m.group(1)
            result["dmabuf"] = {
                "is_dmabuf": _search(body, r"is_dmabuf=(true|false)") == "true",
                "fallbacks": _int_search(body, r"fallbacks=(\d+)"),
                "keepalive_len": _int_search(body, r"keepalive_len=(\d+)"),
            }
            continue
        m = re.match(r"^([A-Za-z_]+):\s+(.*)$", line)
        if m:
            result[m.group(1)] = m.group(2).strip()
    if current_channel is not None:
        # 顶层字段（output/decoder/…）只描述主通道；channel 块里也是同一份。
        pass
    if isinstance(result.get("paused"), str):
        result["paused"] = result["paused"].strip().lower() == "true"
    result["presented_ok"] = result["present"].get("presented_ok")
    result["present_failures"] = result["present"].get("present_failures")
    result["dropped_late"] = result["video"].get("dropped_late")
    result["last_pts_ms"] = result["video"].get("last_pts_ms")
    result["is_dmabuf"] = result["dmabuf"].get("is_dmabuf")
    result["dmabuf_fallbacks"] = result["dmabuf"].get("fallbacks")
    result["channel"] = result["channels"][0] if result["channels"] else {}
    return result


def _search(text: str, pattern: str) -> str | None:
    m = re.search(pattern, text)
    return m.group(1).strip() if m else None


def _int_search(text: str, pattern: str) -> int | None:
    value = _search(text, pattern)
    if value is None:
        return None
    try:
        return int(value)
    except ValueError:
        return None


def get_status(ctl: str, socket: Path, timeout: float = 15.0) -> dict | None:
    rc, out, err = liuguangctl(ctl, socket, "status", timeout=timeout)
    if rc != 0:
        return None
    return parse_status(out)


# ---------------------------------------------------------------------------
# 沙箱 daemon
# ---------------------------------------------------------------------------


class Sandbox:
    def __init__(
        self,
        name: str,
        daemon: str,
        ctl: str,
        media_dir: Path,
        backend: str,
        fps_limit: int,
        dmabuf_rgb: str,
        state_stem: str = "state",
        log_stem: str = "journal",
        socket_stem: str = "control",
        config_stem: str = "config",
    ) -> None:
        self.name = name
        self.dir = WORK_ROOT / name
        self.daemon = daemon
        self.ctl = ctl
        self.media_dir = media_dir
        self.backend = backend
        self.fps_limit = fps_limit
        self.dmabuf_rgb = dmabuf_rgb
        self.config = self.dir / f"{config_stem}.toml"
        self.socket = self.dir / f"{socket_stem}.sock"
        self.state = self.dir / f"{state_stem}.json"
        self.log = self.dir / f"{log_stem}.log"
        self.proc: subprocess.Popen | None = None
        self.log_handle = None
        self.daemon_argv: list[str] = []

    # -- 配置 ---------------------------------------------------------
    def write_config(self) -> None:
        self.dir.mkdir(parents=True, exist_ok=True)
        media = json.dumps(str(self.media_dir))
        cfg = f"""\
# 由 scripts/e2e/media_matrix.py 生成：一个素材一个完全独立的沙箱 daemon。
[display]
backend = {json.dumps(self.backend)}
vsync = true

[media]
allowed_roots = [{media}]
hardware_decode = "auto"
video_fps_limit = {int(self.fps_limit)}
video_dmabuf_rgb = {json.dumps(self.dmabuf_rgb)}
software_decode_fallback = true

[performance]
preload_next = false
frame_queue_size = 3
max_cache_mb = 128
pause_when_display_off = false
pause_on_fullscreen = false
reduce_load_on_cpu_pressure = {str(REDUCE_LOAD_ON_CPU_PRESSURE).lower()}

[library]
root = {media}
video_dirs = [{media}]
image_dirs = []
recursive = true

[slideshow]
enabled = false
directory = {media}
interval_seconds = 3600
order = "sequential"

[transition]
effect = "none"
duration_ms = 0
"""
        self.config.write_text(cfg, encoding="utf-8")

    def check_config(self) -> tuple[bool, str]:
        rc, out, err = run_cmd(
            [self.daemon, "check-config", str(self.config)], timeout=20
        )
        return rc == 0, (out + err).strip()

    # -- IPC（prepare_media 等 liuguangctl 没暴露的方法）-------------------
    def call(self, method: str, params: dict | None = None, timeout: float = 30.0) -> dict:
        """一次一问一答的 NDJSON 请求（与 scripts/e2e/probe_transcode.py 相同协议）。"""
        request = {
            "v": PROTOCOL_VERSION,
            "id": f"matrix-{int(time.time() * 1000)}-{self.name[-8:]}",
            "method": method,
            "params": params or {},
        }
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(timeout)
        try:
            sock.connect(str(self.socket))
            sock.sendall(json.dumps(request).encode("utf-8") + b"\n")
            buffer = b""
            while b"\n" not in buffer:
                chunk = sock.recv(65536)
                if not chunk:
                    raise RuntimeError("daemon 关闭了连接（没有响应）")
                buffer += chunk
            return json.loads(buffer.split(b"\n", 1)[0].decode("utf-8"))
        finally:
            sock.close()

    # -- 生命周期 -----------------------------------------------------
    def start(self, extra_env: dict[str, str] | None = None) -> tuple[bool, str]:
        env = os.environ.copy()
        # 清掉外部测试脚本可能残留的覆盖，保证本脚本的对照臂只由 config 决定。
        for key in (
            "LIUGUANG_VIDEO_DMABUF",
            "LIUGUANG_DMABUF_RGB",
            "LIUGUANG_VIDEO_VAAPI",
            "LIUGUANG_RGB_STATS",
            "LIUGUANG_SOCKET",
        ):
            env.pop(key, None)
        env.setdefault("RUST_LOG", "liuguang=info")
        env.pop("RUST_BACKTRACE", None)
        if ALLOW_CONVERT:
            # 所有沙箱共享同一个转码缓存：第二轮臂就是缓存命中，可分别记录
            # 「首次转码耗时」与「缓存命中后的启动耗时」。
            CONVERT_CACHE.mkdir(parents=True, exist_ok=True)
            env["XDG_CACHE_HOME"] = str(CONVERT_CACHE)
        if extra_env:
            env.update(extra_env)
        # 同一素材重跑时目录可能已存在（--keep 之后），先清掉上一轮的
        # socket/state/journal，避免旧日志混进本轮窗口、旧状态自动起播。
        for stale in (self.socket, self.state):
            try:
                stale.unlink()
            except OSError:
                pass
        self.log.write_bytes(b"")
        self.log_handle = open(self.log, "ab", buffering=0)
        self.daemon_argv = [
            self.daemon,
            "--config",
            str(self.config),
            "--socket",
            str(self.socket),
            "--state-file",
            str(self.state),
            "--backend",
            self.backend,
        ]
        try:
            self.proc = subprocess.Popen(
                self.daemon_argv,
                stdout=self.log_handle,
                stderr=self.log_handle,
                stdin=subprocess.DEVNULL,
                env=env,
                start_new_session=True,
                cwd=str(REPO),
            )
        except OSError as exc:
            return False, f"启动 daemon 失败: {exc}"
        # 等 socket 可用（IPC 监听在 Wayland 初始化之后）
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                return False, f"daemon 提前退出 rc={self.proc.returncode}: {self.log_tail()}"
            st = get_status(self.ctl, self.socket, timeout=5)
            if st is not None:
                return True, ""
            time.sleep(0.25)
        return False, f"等待 IPC socket 超时: {self.log_tail()}"

    def stop(self) -> dict:
        info = {"term": False, "kill": False}
        proc = self.proc
        if proc is not None and proc.poll() is None:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
                info["term"] = True
            except (ProcessLookupError, PermissionError):
                try:
                    proc.terminate()
                    info["term"] = True
                except OSError:
                    pass
            try:
                proc.wait(timeout=8)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                    info["kill"] = True
                except (ProcessLookupError, PermissionError):
                    try:
                        proc.kill()
                        info["kill"] = True
                    except OSError:
                        pass
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    pass
        if self.log_handle is not None:
            try:
                self.log_handle.close()
            except OSError:
                pass
            self.log_handle = None
        try:
            self.socket.unlink()
        except OSError:
            pass
        info["rc"] = proc.returncode if proc is not None else None
        return info

    def alive(self) -> bool:
        return self.proc is not None and self.proc.poll() is None and pid_alive(self.proc.pid)

    def log_tail(self, limit: int = 30) -> str:
        try:
            lines = self.log.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            return ""
        return "\n".join(lines[-limit:])

    def remove_dir(self) -> None:
        resolved = self.dir.resolve()
        if not str(resolved).startswith(str(WORK_ROOT.resolve()) + os.sep):
            raise RuntimeError(f"拒绝清理非沙箱路径: {resolved}")
        shutil.rmtree(resolved, ignore_errors=True)


# ---------------------------------------------------------------------------
# 测量
# ---------------------------------------------------------------------------


def wait_playing(
    ctl: str,
    socket: Path,
    media: Path,
    startup_timeout: float,
    alive,
) -> dict:
    started = time.monotonic()
    last: dict | None = None
    while time.monotonic() - started < startup_timeout:
        if not alive():
            return {"ok": False, "error": "daemon 在起播前退出", "last": last}
        st = get_status(ctl, socket)
        if st is not None:
            last = st
            dec = (st.get("decoder") or "").strip()
            ok = (
                dec not in ("", "none", "static")
                and (st.get("presented_ok") or 0) > 0
                and st.get("media")
                and os.path.realpath(st["media"]) == os.path.realpath(str(media))
            )
            if ok:
                return {"ok": True, "status": st, "waited_s": round(time.monotonic() - started, 2)}
        time.sleep(0.25)
    return {
        "ok": False,
        "error": f"等待起播超时（{startup_timeout:.0f}s）",
        "last": last,
        "waited_s": round(time.monotonic() - started, 2),
    }


def measure_window(
    ctl: str,
    socket: Path,
    pid: int,
    log: Path,
    window_target: float,
    item_deadline: float,
    ctl_timeout: float,
    args,
    alive,
) -> dict:
    """采样一个窗口：journal 行、CPU ticks、VmRSS、循环点。"""
    start_epoch = time.time()
    started = time.monotonic()
    ticks0 = read_proc_ticks(pid)
    rss_samples: list[int] = []
    journal_wraps = 0
    status_wraps = 0
    prev_pts: int | None = None
    # journal 是追加写的；每轮只处理新行，否则同一行会被反复计入循环点。
    initial_video = video_lines(read_journal(log))
    processed_video_lines = len(initial_video)
    for line in initial_video:
        if line["ts"] >= start_epoch - 0.05:
            break
        pts = line["nums"].get("last_pts_ms")
        if pts is not None:
            prev_pts = pts
    last_status: dict | None = None
    prev_status_pts: int | None = None
    init_status = get_status(ctl, socket, timeout=ctl_timeout)
    if init_status is not None:
        prev_status_pts = init_status.get("last_pts_ms")
    timed_out = False
    daemon_died = False
    window_cap = min(window_target, max(5.0, item_deadline - time.monotonic() - DAEMON_STOP_RESERVE))
    timeout_capped = window_cap + 0.01 < window_target

    while True:
        elapsed = time.monotonic() - started
        # 状态用于存活、内存兜底与循环点；帧率仍只认 journal 的时间戳。
        # 每轮都取 status：8K/短素材的日志节拍可能 4s 才一行，循环点靠它数不够。
        st = get_status(ctl, socket, timeout=ctl_timeout)
        if st is not None:
            st["_at"] = elapsed
            last_status = st
            pts = st.get("last_pts_ms")
            if pts is not None:
                if prev_status_pts is not None and pts + 250 < prev_status_pts:
                    status_wraps += 1
                prev_status_pts = pts
        rss = read_proc_rss_kb(pid)
        if rss is not None:
            rss_samples.append(rss)
        if not alive():
            daemon_died = True
            break
        lines = video_lines(read_journal(log))
        for line in lines[processed_video_lines:]:
            pts = line["nums"].get("last_pts_ms")
            if pts is None:
                continue
            if prev_pts is not None and pts + 250 < prev_pts:
                journal_wraps += 1
            prev_pts = pts
        processed_video_lines = max(processed_video_lines, len(lines))
        wraps = status_wraps if status_wraps > 0 else journal_wraps
        enough_time = elapsed >= window_cap
        enough_loops = wraps >= 2
        if enough_time and enough_loops:
            break
        # 时间到了但循环点没数够：最多再等 10s（日志节拍可能刚好跨过循环边界）。
        if enough_time and elapsed >= window_cap + 10.0:
            break
        if time.monotonic() >= item_deadline - DAEMON_STOP_RESERVE:
            timed_out = True
            break
        time.sleep(args.poll)

    window_s = time.monotonic() - started
    ticks1 = read_proc_ticks(pid)
    end_status = get_status(ctl, socket, timeout=ctl_timeout)
    lines = read_journal(log)
    all_video = video_lines(lines)
    window_video = [line for line in all_video if line["ts"] >= start_epoch - 0.05]
    baseline: dict | None = None
    for line in all_video:
        if line["ts"] < start_epoch - 0.05:
            baseline = line
        else:
            break
    # baseline 太旧就不用（比如 warmup 很长），避免把整段起播计进窗口。
    if baseline is not None and start_epoch - baseline["ts"] > max(10.0, window_s):
        baseline = None

    status_at_start = None
    start_status_ok = None
    if last_status is not None:
        # 找窗口开始时的状态：用窗口内第一条 journal 对应不了 status，故用测量前快照。
        status_at_start = None
    # 调用方会在窗口前后各取一次 status；这里用调用方传入的 before 不现实，
    # 因此用 journal 基线算增量（任务书要求的就是 journal 两行差值）。
    fps_info = compute_fps(window_video, baseline, window_s, end_status, ctl)
    return {
        "window_s": round(window_s, 3),
        "ticks0": ticks0,
        "ticks1": ticks1,
        "rss_kb_max": max(rss_samples) if rss_samples else None,
        "rss_kb_last": rss_samples[-1] if rss_samples else None,
        "rss_samples": len(rss_samples),
        "observed_wraps": status_wraps if status_wraps > 0 else journal_wraps,
        "status_wraps": status_wraps,
        "journal_wraps": journal_wraps,
        "window_journal_lines": len(window_video),
        "timed_out": timed_out,
        "timeout_capped": timeout_capped,
        "window_target_s": round(window_target, 2),
        "daemon_died": daemon_died,
        "end_status": end_status,
        "status_snapshots": last_status is not None,
        "fps": fps_info,
        "journal_line_count": len(lines),
    }


def compute_fps(
    window_video: list[dict],
    baseline: dict | None,
    window_s: float,
    end_status: dict | None,
    ctl: str,
) -> dict:
    if len(window_video) >= 2:
        first, last = window_video[0], window_video[-1]
        span = last["ts"] - first["ts"]
        d_ok = last["nums"].get("presented_ok", 0) - first["nums"].get("presented_ok", 0)
        d_drop = last["nums"].get("dropped_late", 0) - first["nums"].get("dropped_late", 0)
        d_fail = last["nums"].get("present_failures", 0) - first["nums"].get(
            "present_failures", 0
        )
        return {
            "source": "journal",
            "lines": len(window_video),
            "span_s": round(span, 3),
            "presented_ok_delta": d_ok,
            "dropped_late_delta": d_drop,
            "present_failures_delta": d_fail,
            "fps": round(d_ok / span, 3) if span > 0 else None,
            "first_ts": first["ts_text"],
            "last_ts": last["ts_text"],
            "first_pts_ms": first["nums"].get("last_pts_ms"),
            "last_pts_ms": last["nums"].get("last_pts_ms"),
        }
    if baseline is not None and window_video:
        last = window_video[-1]
        span = last["ts"] - baseline["ts"]
        d_ok = last["nums"].get("presented_ok", 0) - baseline["nums"].get("presented_ok", 0)
        d_drop = last["nums"].get("dropped_late", 0) - baseline["nums"].get("dropped_late", 0)
        d_fail = last["nums"].get("present_failures", 0) - baseline["nums"].get(
            "present_failures", 0
        )
        return {
            "source": "journal-baseline",
            "lines": len(window_video),
            "span_s": round(span, 3),
            "presented_ok_delta": d_ok,
            "dropped_late_delta": d_drop,
            "present_failures_delta": d_fail,
            "fps": round(d_ok / span, 3) if span > 0 else None,
            "baseline_ts": baseline["ts_text"],
            "last_ts": last["ts_text"],
        }
    # 日志行不够（素材太短/日志节拍还没到 120 帧）时退化为 status 增量 / 墙钟。
    return {
        "source": "status-fallback",
        "lines": len(window_video),
        "presented_ok_delta": None,
        "dropped_late_delta": None,
        "present_failures_delta": None,
        "fps": None,
        "note": "journal 内不足 2 条『视频推进』；该条 fps 不可判（窗口 %.1fs）" % window_s,
    }


def pause_resume_test(
    ctl: str,
    socket: Path,
    ctl_timeout: float,
    args,
    fps_hint: float = 0.0,
) -> dict:
    result: dict = {
        "pause_after_s": 2.0,
        "resume_after_s": 2.0,
        "ok": False,
        "errors": [],
    }
    st0 = get_status(ctl, socket, timeout=ctl_timeout)
    if st0 is None:
        result["errors"].append("pause 前 status 不可用")
        return result
    rc, out, err = liuguangctl(ctl, socket, "pause", timeout=ctl_timeout)
    result["pause_cmd_rc"] = rc
    if rc != 0:
        result["errors"].append(f"pause rc={rc}: {(err or out).strip()[:300]}")
    time.sleep(2.0)
    st1 = get_status(ctl, socket, timeout=ctl_timeout)
    rc2, out2, err2 = liuguangctl(ctl, socket, "resume", timeout=ctl_timeout)
    result["resume_cmd_rc"] = rc2
    if rc2 != 0:
        result["errors"].append(f"resume rc={rc2}: {(err2 or out2).strip()[:300]}")
    time.sleep(2.0)
    st2 = get_status(ctl, socket, timeout=ctl_timeout)
    if st1 is None or st2 is None:
        result["errors"].append("pause/resume 期间 status 不可用")
        result["status_after_pause"] = st1
        result["status_after_resume"] = st2
        return result
    ok0 = st0.get("presented_ok") or 0
    ok1 = st1.get("presented_ok") or 0
    ok2 = st2.get("presented_ok") or 0
    result.update(
        {
            "presented_ok_before": ok0,
            "presented_ok_after_pause": ok1,
            "presented_ok_after_resume": ok2,
            "pause_delta": ok1 - ok0,
            "resume_delta": ok2 - ok1,
            "paused_flag_after_pause": st1.get("paused"),
            "paused_flag_after_resume": st2.get("paused"),
            "state_after_pause": st1.get("state"),
            "state_after_resume": st2.get("state"),
        }
    )
    # pause 后允许在途队列继续上屏：绝对上限 4 帧，同时按 fps 给 0.2s 的管线余量
    # （60fps 下 pause 命令到真正停住之间可能有 6 帧在途）。resume 后 2s 至少要
    # 推进半秒的量，避免“恢复成 1fps”也判过；下限仍不低于 min_resume_frames。
    max_pause_allowed = max(float(args.max_pause_frames), fps_hint * 0.2)
    min_resume_required = max(float(args.min_resume_frames), fps_hint * 0.5)
    pause_ok = (ok1 - ok0) <= max_pause_allowed and st1.get("paused") is True
    resume_ok = (ok2 - ok1) >= min_resume_required and st2.get("paused") is False
    result["pause_ok"] = pause_ok
    result["resume_ok"] = resume_ok
    result["max_pause_allowed"] = round(max_pause_allowed, 2)
    result["min_resume_required"] = round(min_resume_required, 2)
    result["ok"] = pause_ok and resume_ok and not result["errors"]
    return result


def expected_fps(source_fps: float, fps_limit: int, panel_hz: float | None) -> float:
    candidates = [value for value in (source_fps, float(fps_limit), panel_hz or 0.0) if value > 0]
    return min(candidates) if candidates else float(fps_limit)


def measure_cpu_arm(
    sandbox: Sandbox,
    media: Path,
    expected_decoder: str,
    seconds: float,
    args,
) -> dict:
    """对照臂：只测 CPU/错误日志（RGB 开关前后），不重复整套判据。"""
    arm = {
        "enabled": True,
        "setting": sandbox.dmabuf_rgb,
        "expected_decoder": expected_decoder,
        "seconds": seconds,
        "sandbox": str(sandbox.dir),
        "journal_path": str(sandbox.log),
    }
    sandbox.write_config()
    ok, err = sandbox.check_config()
    if not ok:
        arm.update({"ok": False, "error": f"check-config 失败: {err}"})
        return arm
    ok, err = sandbox.start()
    if not ok:
        arm.update({"ok": False, "error": err})
        return arm
    try:
        rc, out, etxt = liuguangctl(sandbox.ctl, sandbox.socket, "status", timeout=15)
        # 等 IPC + 输出就绪
        deadline = time.monotonic() + 20
        st = None
        while time.monotonic() < deadline:
            st = get_status(sandbox.ctl, sandbox.socket)
            if st is not None and st.get("output"):
                break
            if not sandbox.alive():
                break
            time.sleep(0.25)
        rc, out, etxt = liuguangctl(
            sandbox.ctl, sandbox.socket, "set", str(media), "--pin", timeout=30
        )
        arm["set_rc"] = rc
        arm["set_out"] = (out + etxt).strip()[:300]
        playing = wait_playing(
            sandbox.ctl, sandbox.socket, media, args.startup_timeout, sandbox.alive
        )
        arm["playing"] = {
            "ok": playing.get("ok"),
            "waited_s": playing.get("waited_s"),
            "error": playing.get("error"),
        }
        if not playing.get("ok"):
            arm.update({"ok": False, "error": playing.get("error") or "未起播"})
            return arm
        time.sleep(min(2.0, max(0.5, args.warmup)))
        st0 = get_status(sandbox.ctl, sandbox.socket)
        ticks0 = read_proc_ticks(sandbox.proc.pid) if sandbox.proc else None
        t0 = time.monotonic()
        while time.monotonic() - t0 < seconds:
            if not sandbox.alive():
                break
            time.sleep(args.poll)
        elapsed = time.monotonic() - t0
        ticks1 = read_proc_ticks(sandbox.proc.pid) if sandbox.proc else None
        st1 = get_status(sandbox.ctl, sandbox.socket)
        lines = read_journal(sandbox.log)
        vids = video_lines(lines)
        span = (vids[-1]["ts"] - vids[0]["ts"]) if len(vids) >= 2 else 0.0
        d_ok = (
            vids[-1]["nums"].get("presented_ok", 0) - vids[0]["nums"].get("presented_ok", 0)
            if len(vids) >= 2
            else None
        )
        cpu = None
        if ticks0 is not None and ticks1 is not None and elapsed > 0:
            cpu = (ticks1 - ticks0) / CLK_TCK / elapsed * 100.0
        arm.update(
            {
                "ok": True,
                "window_s": round(elapsed, 3),
                "cpu_percent_single_core": round(cpu, 2) if cpu is not None else None,
                "decoder": (st1 or {}).get("decoder"),
                "decoder_ok": (st1 or {}).get("decoder") == expected_decoder,
                "is_dmabuf": (st1 or {}).get("is_dmabuf"),
                "presented_ok_delta_journal": d_ok,
                "fps_journal": round(d_ok / span, 3) if d_ok is not None and span > 0 else None,
                "presented_ok_delta_status": (
                    (st1 or {}).get("presented_ok", 0) - (st0 or {}).get("presented_ok", 0)
                    if st0 and st1
                    else None
                ),
                "fps_status": (
                    round(
                        ((st1 or {}).get("presented_ok", 0) - (st0 or {}).get("presented_ok", 0))
                        / elapsed,
                        3,
                    )
                    if st0 and st1 and elapsed > 0
                    else None
                ),
                "error_count": error_count(lines),
                "stability": count_stability(lines),
                "shed": shed_state(lines),
                "status_before": {
                    "decoder": (st0 or {}).get("decoder"),
                    "presented_ok": (st0 or {}).get("presented_ok"),
                },
                "status_after": {
                    "decoder": (st1 or {}).get("decoder"),
                    "presented_ok": (st1 or {}).get("presented_ok"),
                },
            }
        )
        arm["ok"] = bool(
            arm.get("decoder_ok")
            and arm.get("is_dmabuf")
            and (arm.get("error_count") or 0) == 0
            and (arm.get("stability") or {}).get("total") == 0
        )
        return arm
    finally:
        arm["stop"] = sandbox.stop()


def prepare_conversion(sandbox: "Sandbox", path: Path, args) -> dict:
    """t15 自动兼容：get_media 看 compat，prepare_media 等到 ready，返回缓存路径与耗时。

    - compat=needs_conversion：首次调用会后台转码，`prepare_s` 即首次转码耗时；
      缓存已存在时同一调用几乎立即返回（`cache_hit=True`）。
    - compat=playable：通常 ready 且 cache_path=源文件。
    - compat=unsupported：不测量，交回失败分类（BOUND）。
    """
    info: dict = {
        "requested": True,
        "compat": None,
        "state": None,
        "cache_path": None,
        "progress_permille": None,
        "progress_samples": [],
        "prepare_s": None,
        "cache_hit": None,
        "cache_size_bytes": None,
        "message": None,
        "error": None,
    }
    try:
        resp = sandbox.call("get_media", {"id": str(path)}, timeout=30)
    except Exception as exc:  # noqa: BLE001 - IPC 失败要原样进报告
        info["error"] = f"get_media 异常: {exc}"
        return info
    if resp.get("ok"):
        info["compat"] = (resp.get("result") or {}).get("compat")
    else:
        info["compat_error"] = resp.get("error")

    started = time.monotonic()
    started_wall = time.time()
    try:
        resp = sandbox.call("prepare_media", {"path": str(path)}, timeout=30)
    except Exception as exc:  # noqa: BLE001
        info["error"] = f"prepare_media 异常: {exc}"
        info["prepare_s"] = round(time.monotonic() - started, 3)
        return info
    if not resp.get("ok"):
        info["prepare_s"] = round(time.monotonic() - started, 3)
        compat_state = (info["compat"] or {}).get("state")
        if compat_state == "unsupported":
            info["state"] = "unsupported"
            info["message"] = (info["compat"] or {}).get("reason")
        else:
            info["error"] = f"prepare_media 失败: {resp.get('error')}"
        return info

    result = resp.get("result") or {}
    info["state"] = result.get("state")
    info["message"] = result.get("message")
    if result.get("progress_permille") is not None:
        info["progress_samples"].append(result.get("progress_permille"))
    deadline = started + max(60.0, float(args.convert_timeout))

    while True:
        state = info["state"]
        if state == "ready":
            info["prepare_s"] = round(time.monotonic() - started, 3)
            info["progress_permille"] = result.get("progress_permille")
            cache = result.get("cache_path")
            info["cache_path"] = cache
            if cache:
                try:
                    st = Path(cache).stat()
                    info["cache_size_bytes"] = st.st_size
                    # 注意：st_mtime 是墙钟，started 是 monotonic，不能用后者比较
                    info["cache_hit"] = bool(st.st_mtime < started_wall - 1.0)
                except OSError as exc:
                    info["error"] = f"缓存不可用: {exc}"
            break
        if state in ("failed", "unsupported", "unavailable"):
            info["prepare_s"] = round(time.monotonic() - started, 3)
            info["error"] = (
                f"prepare_media state={state}: {result.get('message') or resp.get('error')}"
            )
            break
        if time.monotonic() > deadline:
            info["prepare_s"] = round(time.monotonic() - started, 3)
            info["error"] = (
                f"转码等待超时（{float(args.convert_timeout):.0f}s，最后 state={state}）"
            )
            break
        time.sleep(0.25)
        try:
            resp = sandbox.call("prepare_media", {"path": str(path)}, timeout=30)
        except Exception as exc:  # noqa: BLE001
            info["error"] = f"轮询 prepare_media 异常: {exc}"
            break
        if not resp.get("ok"):
            info["error"] = f"轮询 prepare_media 失败: {resp.get('error')}"
            break
        result = resp.get("result") or {}
        info["state"] = result.get("state")
        info["message"] = result.get("message")
        prog = result.get("progress_permille")
        if prog is not None and (not info["progress_samples"] or info["progress_samples"][-1] != prog):
            info["progress_samples"].append(prog)
    return info


def measure_item(path: Path, args, tools: dict, index: int, total: int) -> dict:
    item_start = time.monotonic()
    deadline = item_start + args.timeout
    name = f"{slugify(path.stem)}-{sha8(str(path.resolve()))}"
    sandbox = Sandbox(
        name=name,
        daemon=tools["daemon"],
        ctl=tools["ctl"],
        media_dir=args.media_dir.resolve(),
        backend=args.backend,
        fps_limit=args.fps_limit,
        dmabuf_rgb=args.dmabuf_rgb,
    )
    result: dict = {
        "index": index,
        "file": str(path.resolve()),
        "name": path.stem,
        "sandbox": str(sandbox.dir),
        "kept": bool(args.keep),
        "success": False,
        "failure_reasons": [],
        "warnings": [],
        "argv": {
            "daemon": sandbox.daemon_argv,
            "liuguangctl_status": [tools["ctl"], "--socket", str(sandbox.socket), "status"],
        },
    }
    eprint(f"[{index}/{total}] {path.name}")

    media = ffprobe_media(tools["ffprobe"], path)
    result["media"] = media
    if not media.get("ok"):
        result["failure_reasons"].append(f"素材不可探测: {media.get('error')}")
        return result
    source_fps = parse_rate(media.get("avg_frame_rate")) or parse_rate(media.get("r_frame_rate"))
    duration = float(media.get("duration_s") or 0.0)
    result["expected"] = {
        "source_fps": round(source_fps, 3),
        "duration_s": round(duration, 3),
        "fps_limit": args.fps_limit,
        "decoder": args.expected_decoder,
    }

    # 参考帧在 daemon 启动前做，避免和采样窗口抢 CPU。
    pts = 2.0 if duration >= 4.0 else max(0.0, duration / 2.0)
    result["reference_frame"] = extract_reference_frame(
        tools["ffmpeg"],
        path,
        pts,
        int(media.get("width") or 0),
        int(media.get("height") or 0),
        timeout=min(90.0, max(10.0, args.timeout / 3)),
    )

    try:
        sandbox.write_config()
        ok, err = sandbox.check_config()
        if not ok:
            result["failure_reasons"].append(f"沙箱配置校验失败: {err}")
            return result
        result["sandbox_config"] = str(sandbox.config)
        ok, err = sandbox.start()
        if not ok:
            result["failure_reasons"].append(f"沙箱 daemon 启动失败: {err}")
            return result
        pid = sandbox.proc.pid
        result["daemon_pid"] = pid

        # 等输出就绪（wayland 后端会先报 eDP-1，再等 set 起播）
        deadline_output = time.monotonic() + 20
        st = None
        while time.monotonic() < deadline_output:
            st = get_status(tools["ctl"], sandbox.socket)
            if st is not None and st.get("output"):
                break
            if not sandbox.alive():
                break
            time.sleep(0.25)
        result["output"] = (st or {}).get("output")
        if not result["output"]:
            result["failure_reasons"].append("沙箱 daemon 没有可用输出")
            return result

        # t15 自动兼容（--allow-convert）：先准备/转码，再用缓存路径验证起播。
        # set 仍指向源路径（真实用户流程：daemon 自己把源码解析到缓存）。
        play_path = path
        if args.allow_convert:
            conversion = prepare_conversion(sandbox, path, args)
            result["conversion"] = conversion
            if conversion.get("state") == "unsupported":
                reason = conversion.get("message") or (
                    conversion.get("compat") or {}
                ).get("reason")
                result["failure_reasons"].append(f"compat=unsupported：{reason}")
                return result
            if conversion.get("error"):
                result["failure_reasons"].append(f"转码/准备失败: {conversion['error']}")
                return result
            cache = conversion.get("cache_path")
            compat_state = (conversion.get("compat") or {}).get("state")
            if cache:
                play_path = Path(cache)
            elif compat_state in (None, "playable"):
                # 无需转码：prepare_media ready 且 cache_path=null，直接播源文件
                play_path = path
            else:
                result["failure_reasons"].append(
                    f"prepare_media 返回 ready 但没有 cache_path（compat={compat_state}）"
                )
                return result
            result["played_path"] = str(play_path)
            result["converted"] = play_path.resolve() != path.resolve()
            if result["converted"]:
                # 证明缓存确实是 8bit HEVC（不是把源文件当缓存）。
                result["converted_media"] = ffprobe_media(tools["ffprobe"], play_path)
            eprint(
                f"    convert state={conversion.get('state')} "
                f"cache_hit={conversion.get('cache_hit')} "
                f"prepare={conversion.get('prepare_s')}s "
                f"converted={result['converted']}"
            )

        set_started = time.monotonic()
        rc, out, err = liuguangctl(
            tools["ctl"], sandbox.socket, "set", str(path), "--pin", timeout=30
        )
        result["set"] = {"rc": rc, "out": (out + err).strip()[:500]}
        if rc != 0:
            result["failure_reasons"].append(f"liuguangctl set 失败 rc={rc}")
            return result
        if "accepted: true" not in out:
            result["warnings"].append(f"set 未返回 accepted: true: {out.strip()[:200]}")

        playing = wait_playing(
            tools["ctl"], sandbox.socket, play_path, args.startup_timeout, sandbox.alive
        )
        result["startup"] = {k: v for k, v in playing.items() if k != "status"}
        result["startup"]["startup_s"] = round(time.monotonic() - set_started, 3)
        if not playing.get("ok"):
            result["failure_reasons"].append(playing.get("error") or "未起播")
            return result
        st_playing = playing["status"]
        result["decoder_status"] = {
            "actual": st_playing.get("decoder"),
            "expected": args.expected_decoder,
            "is_dmabuf": st_playing.get("is_dmabuf"),
            "dmabuf_fallbacks": st_playing.get("dmabuf_fallbacks"),
        }
        panel_hz = None
        mode = st_playing.get("mode") or ""
        m = re.search(r"@([0-9.]+)", mode)
        if m:
            try:
                panel_hz = float(m.group(1))
            except ValueError:
                panel_hz = None
        expected_fps_value = expected_fps(source_fps, args.fps_limit, panel_hz)
        result["expected"]["panel_hz"] = panel_hz
        result["expected"]["fps"] = round(expected_fps_value, 3)
        if source_fps > expected_fps_value + 0.5:
            result["warnings"].append(
                f"源 {source_fps:.1f}fps 的有效期望被 --fps-limit={args.fps_limit:g}"
                f" / 面板 {panel_hz or '?'}Hz 压到 {expected_fps_value:.1f}fps；"
                "本窗口只验证输出路径帧率，不验证源帧率（测 120fps 需 --fps-limit 120 且输出 >=120Hz）"
            )

        # 预热：起播瞬间有 dropped_late 的启动尖峰，不计入稳态判据。
        time.sleep(max(0.0, args.warmup))

        # loadshed 预检（任务硬要求：测量前确认 journal 无 to=Shed）
        pre_shed = shed_state(read_journal(sandbox.log))
        shed_info = {
            "precheck": pre_shed,
            "degraded": pre_shed["degraded"],
            "waited_s": 0.0,
            "wait_normal_requested": bool(args.wait_normal),
            "during_window": [],
        }
        if pre_shed["degraded"]:
            if args.wait_normal:
                # --timeout 是单条硬上限；给主窗口至少留 5s，不能被 180s 的
                # wait-normal 预算整个吃掉。
                wait_budget = max(
                    0.0,
                    min(
                        args.wait_normal_timeout,
                        deadline - time.monotonic() - 5.0,
                    ),
                )
                if wait_budget < 1.0:
                    waited = {
                        "waited_s": 0.0,
                        "resolved": not pre_shed["degraded"],
                        "state": pre_shed,
                        "skipped": "剩余 --timeout 预算不足 5s，跳过 wait-normal",
                    }
                    result["warnings"].append(waited["skipped"])
                else:
                    waited = wait_normal(sandbox.log, wait_budget, sandbox.alive)
                shed_info["waited_s"] = waited["waited_s"]
                shed_info["wait_normal_result"] = waited
                pre_shed = waited["state"]
                shed_info["precheck"] = pre_shed
                shed_info["degraded"] = pre_shed["degraded"]
            if shed_info["degraded"]:
                # 任务要求：检测到 Shed 要标注“降级环境”。是否失败取决于目标帧率：
                # 目标 <= 30fps 时 loadshed 的 30fps cap 不改变该条的有效上限，
                # 可继续按实测判定；目标 > 30fps 时无法验证目标帧率，判 degraded。
                result["warnings"].append(
                    f"降级环境：journal 出现 {SHED_TO}（loadshed 把 fps 上限压到 30）"
                )

        # 主窗口
        target_wait = (duration * 2.0 + 5.0) if duration > 0 else args.fallback_window
        reserve = 0.0
        if not args.skip_pause:
            reserve += PAUSE_RESERVE
        rgb_arm_budget = 0.0
        if args.rgb_arm:
            rgb_arm_budget = args.rgb_arm_seconds + RGB_ARM_STARTUP_RESERVE
        window_allowed = max(5.0, deadline - time.monotonic() - reserve - rgb_arm_budget - DAEMON_STOP_RESERVE)
        window_target = min(target_wait, window_allowed)
        result["loops"] = {
            "target_wait_s": round(target_wait, 2),
            "window_target_s": round(window_target, 2),
            "timeout_capped": window_target + 0.01 < target_wait,
        }
        if window_target + 0.01 < target_wait:
            result["warnings"].append(
                f"--timeout {args.timeout:.0f}s 不足以等待完整 {target_wait:.0f}s 双循环窗口；"
                "该条可能达不到 2 个循环点"
            )

        st_before = get_status(tools["ctl"], sandbox.socket)
        ticks_before = read_proc_ticks(pid)
        win = measure_window(
            tools["ctl"],
            sandbox.socket,
            pid,
            sandbox.log,
            window_target,
            deadline - reserve - rgb_arm_budget,
            ctl_timeout=10.0,
            args=args,
            alive=sandbox.alive,
        )
        st_after = win.get("end_status") or get_status(tools["ctl"], sandbox.socket)
        ticks_after = win.get("ticks1")
        window_s = win["window_s"]
        cpu_pct = None
        if ticks_before is not None and ticks_after is not None and window_s > 0:
            cpu_pct = (ticks_after - ticks_before) / CLK_TCK / window_s * 100.0
        result["window"] = {
            "measured_s": window_s,
            "target_s": round(window_target, 2),
            "status_before": _status_digest(st_before),
            "status_after": _status_digest(st_after),
            "journal_lines": win["journal_line_count"],
            "window_journal_lines": win["window_journal_lines"],
            "timed_out": win["timed_out"],
            "timeout_capped": win["timeout_capped"],
        }
        result["fps"] = win["fps"]
        fps_value = win["fps"].get("fps")
        d_ok = win["fps"].get("presented_ok_delta")
        d_drop = win["fps"].get("dropped_late_delta")
        d_fail_journal = win["fps"].get("present_failures_delta")

        # present_failures 也从 status 增量核对（journal 行可能还没到）
        status_fail_delta = None
        if st_before and st_after:
            b = st_before.get("present_failures")
            a = st_after.get("present_failures")
            if b is not None and a is not None:
                status_fail_delta = a - b
        present_fail_delta = d_fail_journal
        if present_fail_delta is None:
            present_fail_delta = status_fail_delta
        drop_pct = None
        if d_ok is not None and d_drop is not None and (d_ok + d_drop) > 0:
            drop_pct = d_drop / (d_ok + d_drop) * 100.0
        result["drops"] = {
            "dropped_late_delta": d_drop,
            "presented_ok_delta": d_ok,
            "dropped_pct": round(drop_pct, 3) if drop_pct is not None else None,
            "present_failures_delta_journal": d_fail_journal,
            "present_failures_delta_status": status_fail_delta,
            "present_failures_delta": present_fail_delta,
        }
        result["cpu"] = {
            "percent_single_core": round(cpu_pct, 2) if cpu_pct is not None else None,
            "ticks_delta": (ticks_after - ticks_before)
            if ticks_before is not None and ticks_after is not None
            else None,
            "clk_tck": CLK_TCK,
            "window_s": round(window_s, 3),
        }
        result["memory"] = {
            "rss_kb_max": win["rss_kb_max"],
            "rss_kb_last": win["rss_kb_last"],
            "rss_mb_max": round(win["rss_kb_max"] / 1024.0, 1) if win["rss_kb_max"] else None,
            "samples": win["rss_samples"],
        }
        result["loops"].update(
            {
                "observed_wraps": win["observed_wraps"],
                "meets_two_loops": win["observed_wraps"] >= 2,
                "waited_s": round(window_s, 2),
            }
        )
        lines_all = read_journal(sandbox.log)
        window_lines = [line for line in lines_all if line["ts"] >= time.time() - window_s - 0.5]
        # 保守：稳定性按整个 item 的 journal 统计（包含起播），更能暴露 "回退"。
        stability = count_stability(lines_all)
        result["stability"] = {
            "whole_run": stability,
            "window_lines": len(window_lines),
            "error_count": stability["error_count"],
            "stall_degraded_fallback_count": stability["total"],
            "matches": stability["samples"],
        }
        # 窗口内是否又发生 Shed
        during = shed_state(lines_all)
        if during["shed_events"] > pre_shed["shed_events"]:
            shed_info["during_window"] = during["transitions"][pre_shed["shed_events"] :]
            if not shed_info["degraded"]:
                result["warnings"].append(
                    "降级环境：测量窗口内出现 to=Shed（loadshed 把 fps 上限压到 30）"
                )
            shed_info["degraded"] = True
        result["shed"] = shed_info

        # 暂停/恢复
        remaining = deadline - time.monotonic() - rgb_arm_budget - DAEMON_STOP_RESERVE
        if args.skip_pause:
            result["pause_resume"] = {"skipped": True, "reason": "--skip-pause"}
        elif remaining < 6.0:
            result["pause_resume"] = {
                "skipped": True,
                "reason": f"剩余预算 {remaining:.1f}s 不足以做 pause/resume",
            }
            result["warnings"].append("pause/resume 因 --timeout 预算跳过")
        else:
            result["pause_resume"] = pause_resume_test(
                tools["ctl"], sandbox.socket, 10.0, args, fps_hint=expected_fps_value
            )

        # 判据
        decoder_actual = result["decoder_status"]["actual"]
        decoder_ok = decoder_actual == args.expected_decoder
        dmabuf_ok = bool(result["decoder_status"]["is_dmabuf"])
        fallback_ok = (result["decoder_status"]["dmabuf_fallbacks"] or 0) == 0
        result["decoder_status"]["ok"] = decoder_ok and dmabuf_ok and fallback_ok

        fps_ok = False
        fps_tolerance = max(2.0, expected_fps_value * args.fps_tolerance)
        if fps_value is not None and expected_fps_value > 0:
            fps_ok = abs(fps_value - expected_fps_value) <= fps_tolerance
        drop_ok = drop_pct is not None and drop_pct <= args.max_drop_pct
        fail_ok = present_fail_delta is not None and present_fail_delta == 0
        loop_ok = result["loops"]["meets_two_loops"]
        cpu_ok = cpu_pct is not None and cpu_pct <= args.max_cpu
        rss_mb = result["memory"]["rss_mb_max"]
        mem_ok = rss_mb is not None and rss_mb <= args.max_rss_mb
        stability_ok = stability["total"] == 0 and stability["error_count"] == 0
        pause_res = result["pause_resume"]
        pause_ok = bool(pause_res.get("skipped") or pause_res.get("ok"))
        degraded = bool(result["shed"].get("degraded"))

        # 降级环境的帧率判据：
        # - 目标 <= 30fps：30fps cap 不构成额外限制，按实测判 pass/fail；
        # - 目标 > 30fps：cap 会压低实测值，无法验证目标帧率，标 degraded 并失败。
        fps_criterion = "pass" if fps_ok else "fail"
        if degraded:
            if expected_fps_value > 30.5:
                fps_criterion = "degraded"
                result["failure_reasons"].append(
                    "降级环境：目标帧率 "
                    f"{expected_fps_value:.1f}fps > loadshed cap 30fps，无法验证目标帧率"
                )
            else:
                result["warnings"].append(
                    "降级环境（Shed），但目标帧率 <= 30fps，fps cap 不改变该条有效上限"
                )
        criteria = {
            "decoder_path": "pass" if result["decoder_status"]["ok"] else "fail",
            "fps": fps_criterion,
            "drops": "pass" if drop_ok else "fail",
            "present_failures_zero": "pass" if fail_ok else "fail",
            "cpu": "pass" if cpu_ok else "fail",
            "memory": "pass" if mem_ok else "fail",
            "loops": "pass" if loop_ok else "fail",
            "stability": "pass" if stability_ok else "fail",
            "pause_resume": "pass" if pause_ok else "fail",
            "color_indirect": "annotated",  # 见 color 字段：不做像素判据
        }
        result["criteria"] = criteria
        result["color"] = {
            "criterion": "indirect",
            "daemon_pixels_available": False,
            "reason": "合成器截图不可靠（denial 下 grim 尤甚）；daemon 不暴露上屏像素，故不做伪像素判据",
            "decoder_path_ok": result["decoder_status"]["ok"],
            "reference_frame_ok": bool(result["reference_frame"].get("ok")),
            "mae_coverage": (
                "颜色正确性由既有逐像素 MAE 验证覆盖："
                "crates/liuguang-vaapi/examples/rgb_convert_probe.rs 回读 PPM 与 ffmpeg 参考帧比对"
            ),
            "rgb_arm_note": "RGB 开关对照臂只验证 CPU/错误日志，不验证颜色",
        }
        if not result["decoder_status"]["ok"]:
            result["failure_reasons"].append(
                f"解码路径不符: actual={decoder_actual!r} expected={args.expected_decoder!r} "
                f"is_dmabuf={result['decoder_status']['is_dmabuf']} "
                f"fallbacks={result['decoder_status']['dmabuf_fallbacks']}"
            )
        if fps_criterion == "fail" and not fps_ok:
            result["failure_reasons"].append(
                f"帧率不符: measured={fps_value} expected={expected_fps_value} "
                f"(±{fps_tolerance:.1f})"
            )
        if not drop_ok:
            result["failure_reasons"].append(f"丢帧率过高/不可测: {drop_pct}")
        if not fail_ok:
            result["failure_reasons"].append(f"present_failures 增量={present_fail_delta}")
        if not loop_ok:
            result["failure_reasons"].append(
                f"未观察到 2 个循环点: wraps={result['loops']['observed_wraps']}"
            )
        if not cpu_ok:
            result["failure_reasons"].append(f"CPU 超阈值: {cpu_pct}% > {args.max_cpu}%")
        if not mem_ok:
            result["failure_reasons"].append(f"RSS 超阈值: {rss_mb}MB > {args.max_rss_mb}MB")
        if not stability_ok:
            result["failure_reasons"].append(
                f"稳定性关键字/ERROR: {stability['counts']} errors={stability['error_count']}"
            )
        if not pause_ok:
            result["failure_reasons"].append(
                f"pause/resume 判据失败: pause_delta={pause_res.get('pause_delta')} "
                f"resume_delta={pause_res.get('resume_delta')}"
            )

        # RGB 开关对照臂：重启一个同素材、不同 video_dmabuf_rgb 的 daemon。
        remaining = deadline - time.monotonic() - DAEMON_STOP_RESERVE
        if not args.rgb_arm:
            result["rgb_arm"] = {"enabled": False, "reason": "--no-rgb-arm"}
        elif remaining < args.rgb_arm_seconds + 10.0:
            result["rgb_arm"] = {
                "enabled": False,
                "reason": f"剩余预算 {remaining:.1f}s 不足（需要 ~{args.rgb_arm_seconds + 10:.0f}s）",
            }
            result["warnings"].append("RGB 对照臂因 --timeout 预算跳过")
        else:
            # 主臂是 RGB（auto 命中 denial）→ 对照臂关掉转换；否则反过来强制打开 RGB。
            main_is_rgb = (decoder_actual or "").endswith("(dmabuf-rgb)")
            contrast_setting = "never" if main_is_rgb else "always"
            contrast_expected = (
                "vaapi:nvdec(dmabuf)" if main_is_rgb else "vaapi:nvdec(dmabuf-rgb)"
            )
            contrast = Sandbox(
                name=f"{name}-rgb-{contrast_setting}",
                daemon=tools["daemon"],
                ctl=tools["ctl"],
                media_dir=args.media_dir.resolve(),
                backend=args.backend,
                fps_limit=args.fps_limit,
                dmabuf_rgb=contrast_setting,
                state_stem="state-arm",
                log_stem="journal-arm",
                socket_stem="control-arm",
                config_stem="config-arm",
            )
            contrast_seconds = min(
                args.rgb_arm_seconds, max(3.0, remaining - 12.0)
            )
            # stop() 主臂，腾出 socket/输出资源（对照臂用独立 socket，但同一合成器上
            # 两个 layer surface 同时刷新会互相干扰 CPU；顺序跑更干净）。
            result["main_stop_before_rgb_arm"] = sandbox.stop()
            arm = measure_cpu_arm(
                contrast,
                path,
                contrast_expected,
                contrast_seconds,
                args,
            )
            arm["contrast_setting"] = contrast_setting
            arm["main_setting"] = "auto"
            arm["main_decoder"] = decoder_actual
            main_cpu = result["cpu"]["percent_single_core"]
            arm_cpu = arm.get("cpu_percent_single_core")
            if main_cpu is not None and arm_cpu is not None:
                arm["cpu_delta_percent"] = round(arm_cpu - main_cpu, 2)
                arm["cpu_ratio"] = round(arm_cpu / main_cpu, 3) if main_cpu > 0 else None
            arm["note"] = (
                "只比较 RGB 开关前后的 CPU/错误日志；native 臂在 denial 下颜色不正确，"
                "不作为颜色判据（颜色由既有 MAE 验证覆盖）"
            )
            result["rgb_arm"] = arm
            if not args.keep:
                contrast.remove_dir()

        result["timing"] = {
            "elapsed_s": round(time.monotonic() - item_start, 2),
            "timeout_s": args.timeout,
        }
        result["success"] = not result["failure_reasons"]
        return result
    except Exception as exc:  # noqa: BLE001 - 单条素材失败不应中断整个矩阵
        result["failure_reasons"].append(f"未处理异常: {type(exc).__name__}: {exc}")
        result["success"] = False
        return result
    finally:
        result.setdefault("stop", {})
        if sandbox.proc is not None and sandbox.proc.poll() is None:
            result["stop"] = sandbox.stop()
        else:
            # 即使已 stop（RGB 臂前停过），也补一次清理 socket/句柄
            result["stop"] = sandbox.stop() if sandbox.log_handle else result.get("stop", {})
        if sandbox.dir.exists():
            result["journal_path"] = str(sandbox.log)
            result["journal_excerpt"] = tail_text(sandbox.log, 24)
            if args.keep:
                result["kept_dir"] = str(sandbox.dir)
            else:
                try:
                    sandbox.remove_dir()
                    result["kept_dir"] = None
                except Exception as exc:  # noqa: BLE001
                    result["warnings"].append(f"清理沙箱失败: {exc}")
        # 汇总 RGB 臂单独沙箱也在 finally 内清理（keep 时保留）
        rgb_dir = WORK_ROOT / f"{name}-rgb-never"
        rgb_dir_always = WORK_ROOT / f"{name}-rgb-always"
        for extra in (rgb_dir, rgb_dir_always):
            if extra.exists() and not args.keep:
                shutil.rmtree(extra, ignore_errors=True)


def tail_text(path: Path, limit: int) -> list[str]:
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return []
    return lines[-limit:]


def _status_digest(status: dict | None) -> dict | None:
    if status is None:
        return None
    return {
        "state": status.get("state"),
        "decoder": status.get("decoder"),
        "paused": status.get("paused"),
        "presented_ok": status.get("presented_ok"),
        "present_failures": status.get("present_failures"),
        "dropped_late": status.get("dropped_late"),
        "last_pts_ms": status.get("last_pts_ms"),
        "is_dmabuf": status.get("is_dmabuf"),
        "channel": status.get("channel"),
    }


# ---------------------------------------------------------------------------
# 报告
# ---------------------------------------------------------------------------


def human_table(results: list[dict]) -> str:
    headers = [
        "素材",
        "分辨率",
        "源fps",
        "期望fps",
        "测得fps",
        "丢帧%",
        "CPU%",
        "RSS MB",
        "循环",
        "pauseΔ",
        "resumeΔ",
        "decoder",
        "Shed",
        "结果",
    ]
    rows: list[list[str]] = []
    for r in results:
        media = r.get("media") or {}
        fps = r.get("fps") or {}
        drops = r.get("drops") or {}
        cpu = r.get("cpu") or {}
        mem = r.get("memory") or {}
        loops = r.get("loops") or {}
        pr = r.get("pause_resume") or {}
        dec = (r.get("decoder_status") or {}).get("actual") or "-"
        expected = r.get("expected") or {}
        rows.append(
            [
                r.get("name", "?"),
                f"{media.get('width', '?')}x{media.get('height', '?')}",
                fmt_num(expected.get("source_fps"), 1),
                fmt_num(expected.get("fps"), 1),
                fmt_num(fps.get("fps"), 1),
                fmt_num(drops.get("dropped_pct"), 2),
                fmt_num(cpu.get("percent_single_core"), 1),
                fmt_num(mem.get("rss_mb_max"), 0),
                f"{loops.get('observed_wraps', '?')}/2",
                fmt_num(pr.get("pause_delta")),
                fmt_num(pr.get("resume_delta")),
                dec,
                "yes" if (r.get("shed") or {}).get("degraded") else "no",
                (
                    "PASS*"
                    if r.get("success") and (r.get("shed") or {}).get("degraded")
                    else ("PASS" if r.get("success") else "FAIL")
                ),
            ]
        )
    widths = [max(len(head), *(len(row[i]) for row in rows)) if rows else len(head) for i, head in enumerate(headers)]
    sep = "+".join("-" * (w + 2) for w in widths)
    out = [sep]
    out.append("| " + " | ".join(head.ljust(widths[i]) for i, head in enumerate(headers)) + " |")
    out.append(sep)
    for row in rows:
        out.append("| " + " | ".join(row[i].ljust(widths[i]) for i in range(len(headers))) + " |")
    out.append(sep)
    failures = [r for r in results if not r.get("success")]
    if failures:
        out.append("")
        out.append("失败原因：")
        for r in failures:
            out.append(f"- {r.get('name')}: " + "; ".join(r.get("failure_reasons") or ["?"]))
    out.append("")
    if any(r.get("success") and (r.get("shed") or {}).get("degraded") for r in results):
        out.append("")
        out.append("* 降级环境：journal 出现 to=Shed（loadshed cap 30fps）；目标 <=30fps，fps cap 不改变该条有效上限。")
    out.append("")
    out.append(
        "颜色：本表不做像素判据；颜色正确性由 `rgb_convert_probe` 逐像素 MAE 验证覆盖。"
    )
    return "\n".join(out)


def build_report(args, tools: dict, results: list[dict], started_at: str) -> dict:
    passed = sum(1 for r in results if r.get("success"))
    failed = len(results) - passed
    return {
        "schema": "liuguang.media-matrix/v1",
        "generated_at": now_iso(),
        "started_at": started_at,
        "duration_s": round(time.time() - args._started_epoch, 2),
        "host": {
            "hostname": os.uname().nodename,
            "kernel": os.uname().release,
            "machine": os.uname().machine,
            "nproc": os.cpu_count(),
            "clk_tck": CLK_TCK,
            "wayland_display": os.environ.get("WAYLAND_DISPLAY"),
            "xdg_current_desktop": os.environ.get("XDG_CURRENT_DESKTOP"),
            "desktop_session": os.environ.get("DESKTOP_SESSION"),
            "cpu_pressure": _read_text("/proc/pressure/cpu"),
            "loadavg": _read_text("/proc/loadavg"),
        },
        "tools": tools,
        "environment": {
            "wayland_display": os.environ.get("WAYLAND_DISPLAY"),
            "dmabuf_rgb": args.dmabuf_rgb,
            "note": args.environment_note,
        },
        "args": {
            "media_dir": str(args.media_dir),
            "only": args.only,
            "timeout": args.timeout,
            "fps_limit": args.fps_limit,
            "expected_decoder": args.expected_decoder,
            "dmabuf_rgb": args.dmabuf_rgb,
            "wayland_display": args.wayland_display or os.environ.get("WAYLAND_DISPLAY"),
            "wait_normal": args.wait_normal,
            "keep": args.keep,
            "rgb_arm": args.rgb_arm,
            "skip_pause": args.skip_pause,
            "backend": args.backend,
            "max_cpu": args.max_cpu,
            "max_rss_mb": args.max_rss_mb,
            "max_drop_pct": args.max_drop_pct,
            "allow_convert": args.allow_convert,
            "convert_timeout": args.convert_timeout,
            "convert_cache": str(CONVERT_CACHE),
        },
        "summary": {
            "total": len(results),
            "passed": passed,
            "failed": failed,
            "converted": sum(1 for r in results if r.get("converted")),
            "transcode_failures": sum(
                1 for r in results if (r.get("conversion") or {}).get("error")
            ),
            "degraded": sum(1 for r in results if (r.get("shed") or {}).get("degraded")),
            "degraded_passed": sum(
                1
                for r in results
                if r.get("success") and (r.get("shed") or {}).get("degraded")
            ),
        },
        "results": results,
    }


def _read_text(path: str) -> str:
    try:
        return Path(path).read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return ""


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Liuguang 素材矩阵判据：每个视频一个独立沙箱 daemon",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--media-dir", default=str(DEFAULT_MEDIA), help="素材目录")
    parser.add_argument(
        "--only",
        action="append",
        default=[],
        metavar="GLOB",
        help="只测匹配的文件名/stem（可重复；fnmatch 语法）",
    )
    parser.add_argument("--limit", type=int, default=0, help="最多测前 N 个（0=全部）")
    parser.add_argument("--timeout", type=float, default=240.0, help="单条素材的总预算（秒）")
    parser.add_argument("--startup-timeout", type=float, default=30.0, help="等待起播上限（秒）")
    parser.add_argument("--warmup", type=float, default=2.0, help="起播后预热（秒）")
    parser.add_argument("--fallback-window", type=float, default=15.0, help="时长未知时的采样窗口")
    parser.add_argument("--poll", type=float, default=0.5, help="采样轮询间隔（秒）")
    parser.add_argument("--fps-limit", type=int, default=60, help="写进沙箱配置的 video_fps_limit")
    parser.add_argument(
        "--expected-decoder",
        default=DEFAULT_EXPECTED_DECODER,
        help="status.decoder 期望值（空字符串=只要求非 none/static）",
    )
    parser.add_argument("--fps-tolerance", type=float, default=0.08, help="帧率容差比例（且至少 ±2fps）")
    parser.add_argument("--max-drop-pct", type=float, default=5.0, help="丢帧率上限（百分比）")
    parser.add_argument("--max-cpu", type=float, default=100.0, help="CPU 单核百分比上限")
    parser.add_argument("--max-rss-mb", type=float, default=2048.0, help="VmRSS 峰值上限（MB）")
    parser.add_argument("--max-pause-frames", type=int, default=4, help="pause 后允许的在途帧数")
    parser.add_argument("--min-resume-frames", type=int, default=5, help="resume 后 2s 至少推进帧数")
    parser.add_argument("--wait-normal", action="store_true", help="检测到 Shed 时轮询等待 to=Normal")
    parser.add_argument("--wait-normal-timeout", type=float, default=180.0, help="等待 Normal 的上限（秒）")
    parser.add_argument("--rgb-arm", dest="rgb_arm", action="store_true", default=True, help="做 RGB 开关 CPU 对照臂（默认开）")
    parser.add_argument("--no-rgb-arm", dest="rgb_arm", action="store_false", help="跳过 RGB 开关对照臂")
    parser.add_argument("--rgb-arm-seconds", type=float, default=8.0, help="RGB 对照臂采样窗口（秒）")
    parser.add_argument(
        "--no-load-shed",
        action="store_true",
        help="沙箱配置关闭 [performance] reduce_load_on_cpu_pressure（容量测量用；默认开启）",
    )
    parser.add_argument("--skip-pause", action="store_true", help="跳过暂停/恢复判据")
    parser.add_argument("--backend", default="wayland", choices=["wayland", "auto", "mock"], help="沙箱 daemon 显示后端")
    parser.add_argument(
        "--dmabuf-rgb",
        default="auto",
        choices=["auto", "always", "never"],
        help="沙箱配置 [media] video_dmabuf_rgb；嵌套合成器（sway）需 always 才走 RGB 零拷贝",
    )
    parser.add_argument(
        "--wayland-display",
        default="",
        help="覆盖 WAYLAND_DISPLAY（例如私有 headless sway 的 wayland-3）；空=继承当前环境",
    )
    parser.add_argument("--keep", action="store_true", help="保留沙箱（config/journal/state/socket）")
    parser.add_argument(
        "--allow-convert",
        action="store_true",
        help="t15 自动兼容：compat=needs_conversion 的素材先 prepare_media 转码成 8bit HEVC 再测",
    )
    parser.add_argument(
        "--convert-timeout",
        type=float,
        default=600.0,
        help="等待 prepare_media 转码完成的上限（秒，默认 600）",
    )
    parser.add_argument(
        "--convert-cache",
        default=None,
        help="转码缓存根目录（默认 <work-root>/convert-cache；作为 XDG_CACHE_HOME 传给沙箱）",
    )
    parser.add_argument(
        "--work-root",
        default="",
        help="沙箱根目录（默认 <repo>/.work/matrix）；超长素材名可用短路径避免 IPC SUN_LEN 限制",
    )
    parser.add_argument(
        "--environment-note",
        default="",
        help="写进报告的运行环境说明（例如嵌套合成器/显示电源状态）",
    )
    parser.add_argument("--out", default=str(DEFAULT_OUT), help="JSON 输出路径")
    parser.add_argument("--md-out", default="", help="Markdown/表格输出路径（默认与 JSON 同名的 .md）")
    parser.add_argument("--list", action="store_true", help="只列出将测的素材")
    parser.add_argument("--dry-run", action="store_true", help="探测素材并打印计划，不起 daemon")
    parser.add_argument("--quiet", action="store_true", help="不打印表格（仍写 JSON/MD）")
    args = parser.parse_args(argv)
    args.media_dir = Path(args.media_dir).resolve()
    args.out = Path(args.out).resolve()
    if args.md_out:
        args.md_out = Path(args.md_out).resolve()
    else:
        args.md_out = args.out.with_suffix(".md")
    return args


def select_media(args) -> list[Path]:
    if not args.media_dir.is_dir():
        raise SystemExit(f"素材目录不存在: {args.media_dir}")
    exts = {".mp4", ".mkv", ".webm", ".mov", ".m4v", ".avi"}
    files = sorted(
        p for p in args.media_dir.iterdir() if p.is_file() and p.suffix.lower() in exts
    )
    if args.only:
        matched = []
        for path in files:
            names = (path.name, path.stem)
            if any(fnmatch.fnmatch(name, pattern) for pattern in args.only for name in names):
                matched.append(path)
        files = matched
    if args.limit and args.limit > 0:
        files = files[: args.limit]
    return files


def main(argv: list[str]) -> int:
    global WORK_ROOT, REDUCE_LOAD_ON_CPU_PRESSURE, ALLOW_CONVERT, CONVERT_CACHE
    args = parse_args(argv)
    if args.no_load_shed:
        REDUCE_LOAD_ON_CPU_PRESSURE = False
    if args.work_root:
        # 沙箱路径 = WORK_ROOT/<素材名>-<hash>/control.sock；长素材名会撞 SUN_LEN(108)。
        WORK_ROOT = Path(args.work_root).expanduser().resolve()
    if args.allow_convert:
        ALLOW_CONVERT = True
    if args.convert_cache:
        CONVERT_CACHE = Path(args.convert_cache).expanduser().resolve()
    else:
        CONVERT_CACHE = WORK_ROOT / "convert-cache"
    if ALLOW_CONVERT:
        CONVERT_CACHE.mkdir(parents=True, exist_ok=True)
    if args.wayland_display:
        os.environ["WAYLAND_DISPLAY"] = args.wayland_display
    args._started_epoch = time.time()
    started_at = now_iso()

    tools = {
        "daemon": which_or_env("LIUGUANG", "liuguang"),
        "ctl": which_or_env("LIUGUANGCTL", "liuguangctl"),
        "ffmpeg": shutil.which("ffmpeg") or "ffmpeg",
        "ffprobe": shutil.which("ffprobe") or "ffprobe",
        "python": sys.version.split()[0],
    }
    files = select_media(args)
    if not files:
        raise SystemExit(f"没有匹配的视频：{args.media_dir} --only={args.only}")
    if args.list:
        for path in files:
            print(path)
        return 0
    if args.dry_run:
        for path in files:
            media = ffprobe_media(tools["ffprobe"], path)
            print(json.dumps({"file": str(path), "media": media}, ensure_ascii=False))
        return 0

    # 前置检查：二进制/工具存在且版本可读。
    for key in ("daemon", "ctl"):
        path = tools[key]
        if not (Path(path).is_file() or shutil.which(path)):
            raise SystemExit(f"找不到 {key}: {path}")
        rc, out, err = run_cmd([path, "--version"], timeout=10)
        tools[f"{key}_version"] = (out or err).strip().splitlines()[0] if (out or err) else ""
        if rc != 0:
            raise SystemExit(f"{path} --version 失败 rc={rc}: {err.strip()[:300]}")
    for key in ("ffmpeg", "ffprobe"):
        if not shutil.which(tools[key]):
            raise SystemExit(f"找不到 {key}: {tools[key]}")
    rc, out, _ = run_cmd([tools["ffmpeg"], "-version"], timeout=10)
    tools["ffmpeg_version"] = out.splitlines()[0] if out else ""
    WORK_ROOT.mkdir(parents=True, exist_ok=True)

    # 全局 Ctrl-C：杀掉当前沙箱 daemon 再退出。
    def _sigint(_signum, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGINT, _sigint)

    results: list[dict] = []
    try:
        for idx, path in enumerate(files, start=1):
            result = measure_item(path, args, tools, idx, len(files))
            results.append(result)
            status = (
                "PASS*"
                if result.get("success") and (result.get("shed") or {}).get("degraded")
                else ("PASS" if result.get("success") else "FAIL")
            )
            fps = (result.get("fps") or {}).get("fps")
            eprint(f"    -> {status} fps={fps} reasons={result.get('failure_reasons')}")
    finally:
        report = build_report(args, tools, results, started_at)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        table = human_table(results)
        args.md_out.parent.mkdir(parents=True, exist_ok=True)
        args.md_out.write_text(table + "\n", encoding="utf-8")
        if not args.quiet:
            print(table)
        eprint(f"JSON: {args.out}")
        eprint(f"表格: {args.md_out}")
    return 0 if all(r.get("success") for r in results) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
