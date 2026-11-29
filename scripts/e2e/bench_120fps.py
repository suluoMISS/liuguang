#!/usr/bin/env python3
"""Benchmark the 120 Hz presentation ceiling of liuguang (stdlib only).

Why this exists
---------------
The 2026-11-22 matrix found that 1920x1080..3840x2160 120 fps sources all
present at ~79..83 fps on a 120 Hz output, while mpv on the same compositor
reaches 141..150 fps.  The root cause is in the Wayland presentation path:
``present_dmabuf`` waits for the previous frame callback with a *10 ms* pump
slice and only re-checks ``frame_pending`` after that slice.  At 120 Hz a
vsync is 8.33 ms, so every present burns 10 ms and the effective cadence
becomes ~12.2 ms (82 fps).  A 1 ms slice raises the measured rate to
119.5 fps; a predicate-aware pump should reach 120 fps.

This tool starts a private headless sway (120 Hz), a sandbox daemon, sets one
video and samples ``liuguangctl status`` plus the daemon journal.  It does not
build or patch anything and never touches the user's compositor or daemon.
Use ``--binary`` to point at an instrumented debug build if you want the
``T16 present_dmabuf`` wait timings in the JSON.

Typical use
-----------
::

    # 2560x1600@120Hz, 1080p120 H.264, no RGB conversion
    python3 scripts/e2e/bench_120fps.py \
        --duration 10 --label base-2560-never

    # 1280x800@120Hz, RGB conversion on
    python3 scripts/e2e/bench_120fps.py \
        --output-mode 1280x800@120Hz --dmabuf-rgb always \
        --duration 10 --label base-1280-rgb

    # Reuse an already running 120 Hz headless sway (do not spawn one)
    python3 scripts/e2e/bench_120fps.py \
        --no-spawn-sway --wayland-display wayland-3 --duration 10

Exit status is 0 for a completed measurement.  Pass ``--expect-fps N`` to
make a low result exit 2 (useful in CI / before-after comparisons).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

REPO = Path(__file__).resolve().parents[2]
DEFAULT_MEDIA = REPO / ".work/corpus/matrix/matrix-1920x1080-120fps-h264-8bit.mp4"
DEFAULT_WORK_ROOT = REPO / ".work/120fps/bench"
DEFAULT_OUTPUT_MODE = "2560x1600@120Hz"
DEFAULT_DURATION = 10.0
DEFAULT_FPS_LIMIT = 120
DEFAULT_RGB = "never"
DEFAULT_RUNTIME_DIR = "/run/user/1000"


# --------------------------------------------------------------------------
# small process / text helpers
# --------------------------------------------------------------------------


class BenchError(RuntimeError):
    """A setup or measurement step failed."""


def log(msg: str) -> None:
    print(f"[bench120] {msg}", flush=True)


def run(cmd: list[str], *, env: dict[str, str] | None = None, timeout: float = 30.0,
        cwd: Path | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        env=env,
        cwd=str(cwd) if cwd else None,
        capture_output=True,
        text=True,
        timeout=timeout,
    )


def tail(path: Path, n: int = 25) -> str:
    try:
        lines = path.read_text(errors="replace").splitlines()
    except OSError:
        return ""
    return "\n".join(lines[-n:])


def wait_until(predicate, timeout: float, interval: float = 0.05,
               description: str = "condition") -> None:
    deadline = time.monotonic() + timeout
    last_exc: Exception | None = None
    while time.monotonic() < deadline:
        try:
            if predicate():
                return
        except Exception as exc:  # noqa: BLE001 - retried until the deadline
            last_exc = exc
        time.sleep(interval)
    msg = f"等待超时（{timeout:.0f}s）：{description}"
    if last_exc:
        msg += f"；最后一次错误：{last_exc}"
    raise BenchError(msg)


def read_text(path: Path) -> str:
    try:
        return path.read_text(errors="replace")
    except OSError:
        return ""


def kill_group(proc: subprocess.Popen, name: str) -> None:
    """Stop exactly the child process group, never a pattern like pkill -f."""
    if proc.poll() is not None:
        return
    try:
        os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        proc.wait(timeout=6)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
        except ProcessLookupError:
            pass
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            log(f"警告：{name} (pid {proc.pid}) 仍未退出")


def stat_cpu_ticks(pid: int) -> int | None:
    """utime + stime from /proc/<pid>/stat, in clock ticks."""
    try:
        data = Path(f"/proc/{pid}/stat").read_text()
        rparen = data.rfind(")")
        fields = data[rparen + 2:].split()
        # fields[0] is state; utime is field 14 overall => index 11 here.
        return int(fields[11]) + int(fields[12])
    except (OSError, ValueError, IndexError):
        return None


def read_rss_mb(pid: int) -> float | None:
    try:
        text = Path(f"/proc/{pid}/status").read_text()
    except OSError:
        return None
    m = re.search(r"^VmRSS:\s+(\d+)\s+kB", text, re.M)
    return int(m.group(1)) / 1024.0 if m else None


# --------------------------------------------------------------------------
# status / journal parsing
# --------------------------------------------------------------------------


def _kv_pairs(text: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for token in text.split():
        if "=" in token:
            key, value = token.split("=", 1)
            out[key] = value
    return out


def parse_status(text: str) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key in ("state", "output", "media", "mode", "backend", "decoder"):
        m = re.search(rf"^{key}:\s*(.+)$", text, re.M)
        if m:
            result[key] = m.group(1).strip()
    m = re.search(r"^paused:\s*(\w+)", text, re.M)
    result["paused"] = (m.group(1).lower() == "true") if m else None

    channel = re.search(r"^channel\[([^\]]+)\]:\s*(.*)$", text, re.M)
    if channel:
        result["channel"] = channel.group(1)
        result["channel_fields"] = _kv_pairs(channel.group(2))

    m = re.search(r"^\s*video:\s*(.*)$", text, re.M)
    if m:
        video = _kv_pairs(m.group(1))
        result["presented"] = int(video["presented"]) if "presented" in video else None
        result["dropped_late"] = int(video["dropped_late"]) if "dropped_late" in video else None
        result["dropped_queue"] = int(video["dropped_queue"]) if "dropped_queue" in video else None
        result["queue_len"] = int(video["queue_len"]) if "queue_len" in video else None
        result["last_pts_ms"] = video.get("last_pts_ms")

    m = re.search(r"^\s*present:\s*(.*)$", text, re.M)
    if m:
        raw = m.group(1).split("（", 1)[0]
        present = _kv_pairs(raw)
        result["present_ok"] = int(present["ok"]) if "ok" in present else None
        result["present_failures"] = int(present["failures"]) if "failures" in present else None

    m = re.search(r"^\s*dmabuf:\s*(.*)$", text, re.M)
    if m:
        dmabuf = _kv_pairs(m.group(1).split("（", 1)[0])
        result["is_dmabuf"] = dmabuf.get("is_dmabuf")
        result["fallbacks"] = int(dmabuf["fallbacks"]) if "fallbacks" in dmabuf else None

    mode = result.get("mode", "")
    mm = re.match(r"(\d+)x(\d+)@([\d.]+)", mode)
    if mm:
        result["width"] = int(mm.group(1))
        result["height"] = int(mm.group(2))
        result["refresh_hz"] = float(mm.group(3))
    return result


_TS = re.compile(r"^(?P<ts>\S+Z)\s+(?P<level>\w+)\s+(?P<target>\S+):\s(?P<rest>.*)$")
_T16 = re.compile(
    r"T16 present_dmabuf 分段\s+wait_us=(?P<wait>\d+)\s+total_us=(?P<total>\d+)"
    r"\s+backpressure_ok=(?P<ok>\w+)\s+warm=(?P<warm>\w+)"
)
_FRAME = re.compile(
    r"视频帧分段耗时.*?rotate_ms=(?P<rotate>\d+)\s+fit_ms=(?P<fit>\d+)"
    r"\s+commit_ms=(?P<commit>\d+)\s+total_ms=(?P<total>\d+)"
)
_RGB = re.compile(
    r"RGB 转换统计\s+frames=(?P<frames>\d+)\s+avg_total_us=(?P<avg>\d+)"
    r"\s+max_total_us=(?P<max>\d+)\s+avg_image_us=(?P<image>\d+)"
    r"\s+avg_draw_us=(?P<draw>\d+)\s+avg_finish_us=(?P<finish>\d+)"
)


def parse_journal_chunk(text: str) -> dict[str, Any]:
    """Parse one slice of daemon stderr into timing / health counters."""
    out: dict[str, Any] = {
        "lines": 0,
        "video_frame_logs": 0,
        "commit_ms": [],
        "t16_wait_us": [],
        "t16_total_us": [],
        "rgb_stats": [],
        "shed": 0,
        "shed_normal": 0,
        "stall_keywords": 0,
        "errors": 0,
    }
    for line in text.splitlines():
        if not line.strip():
            continue
        out["lines"] += 1
        if " to=Shed" in line:
            out["shed"] += 1
        if " to=Normal" in line:
            out["shed_normal"] += 1
        if re.search(r"停摆|Degraded|回退", line):
            out["stall_keywords"] += 1
        if re.search(r"\bERROR\b", line):
            out["errors"] += 1
        m = _FRAME.search(line)
        if m:
            out["video_frame_logs"] += 1
            out["commit_ms"].append(int(m.group("commit")))
            continue
        m = _T16.search(line)
        if m:
            out["t16_wait_us"].append(int(m.group("wait")))
            out["t16_total_us"].append(int(m.group("total")))
            continue
        m = _RGB.search(line)
        if m:
            out["rgb_stats"].append({k: int(v) for k, v in m.groupdict().items()})
    return out


def _summary(values: list[int]) -> dict[str, float | int | None]:
    if not values:
        return {"count": 0, "avg": None, "min": None, "max": None, "p50": None}
    return {
        "count": len(values),
        "avg": sum(values) / len(values),
        "min": min(values),
        "max": max(values),
        "p50": statistics.median(values),
    }


# --------------------------------------------------------------------------
# private headless sway
# --------------------------------------------------------------------------


class HeadlessSway:
    def __init__(self, work_root: Path, output_mode: str, runtime_dir: str) -> None:
        self.work_root = work_root
        self.output_mode = output_mode
        self.runtime_dir = runtime_dir
        self.proc: subprocess.Popen | None = None
        self.display: str | None = None
        self.socket_path: str | None = None
        self.sway_socket: str | None = None
        self.log_path = work_root / "sway.log"
        self.config_path = work_root / "sway-120.conf"

    def start(self) -> None:
        self.work_root.mkdir(parents=True, exist_ok=True)
        self.config_path.write_text(
            "# generated by scripts/e2e/bench_120fps.py\n"
            f"output HEADLESS-1 resolution {self.output_mode}\n"
        )
        env = os.environ.copy()
        env.update(
            {
                "WLR_BACKENDS": "headless",
                "WLR_LIBINPUT_NO_DEVICES": "1",
                "WLR_RENDERER": "gles2",
                "WLR_HEADLESS_OUTPUTS": "1",
                "XDG_RUNTIME_DIR": self.runtime_dir,
            }
        )
        env.pop("WAYLAND_DISPLAY", None)
        env.pop("SWAYSOCK", None)
        logf = self.log_path.open("w")
        self.proc = subprocess.Popen(
            ["sway", "--unsupported-gpu", "-c", str(self.config_path), "-d"],
            stdout=logf,
            stderr=subprocess.STDOUT,
            env=env,
            start_new_session=True,
        )
        self._wait_for_display()

    def _wait_for_display(self) -> None:
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            if self.proc is not None and self.proc.poll() is not None:
                raise BenchError(
                    "sway 启动失败（退出码 "
                    f"{self.proc.returncode}）：\n{tail(self.log_path)}"
                )
            text = read_text(self.log_path)
            m = re.search(r"Running compositor on wayland display '([^']+)'", text)
            if m:
                self.display = m.group(1)
                break
            time.sleep(0.1)
        if not self.display:
            raise BenchError(f"未能从 sway 日志解析 wayland display：\n{tail(self.log_path)}")

        self.socket_path = str(Path(self.runtime_dir) / self.display)
        wait_until(
            lambda: Path(self.socket_path).exists(),
            10,
            0.05,
            f"sway socket {self.socket_path}",
        )
        # sway IPC socket name includes sway's pid; ask the child itself.
        m = re.search(r"sway-ipc\.[0-9]+\.[0-9]+\.sock", read_text(self.log_path))
        candidates = sorted(Path(self.runtime_dir).glob(f"sway-ipc.*.{self.proc.pid}.sock"))
        self.sway_socket = str(candidates[0]) if candidates else (m.group(0) if m else None)
        if self.sway_socket and not Path(self.sway_socket).is_absolute():
            self.sway_socket = str(Path(self.runtime_dir) / self.sway_socket)

    def outputs(self) -> list[dict[str, Any]]:
        if not self.sway_socket:
            return []
        cp = run(
            ["swaymsg", "-s", self.sway_socket, "-r", "-t", "get_outputs"],
            timeout=10,
        )
        if cp.returncode != 0:
            return []
        try:
            return json.loads(cp.stdout)
        except json.JSONDecodeError:
            return []

    def ensure_mode(self) -> dict[str, Any]:
        """Return the active output and force the requested mode if possible."""
        outputs = self.outputs()
        active = [o for o in outputs if o.get("active")] or outputs
        if not active:
            raise BenchError(f"sway 没有活动输出：\n{tail(self.log_path)}")
        output = active[0]
        name = output.get("name", "HEADLESS-1")
        mode = self.output_mode
        # runtime syntax uses "mode"; config uses "resolution".
        cp = run(
            ["swaymsg", "-s", self.sway_socket, "output", name, "mode", mode],
            timeout=10,
        )
        if cp.returncode != 0:
            log(f"警告：设置输出 mode={mode} 失败：{cp.stderr.strip()}")
        wait_until(lambda: bool(self.outputs()), 5, 0.1, "sway 输出重新枚举")
        outputs = self.outputs()
        active = [o for o in outputs if o.get("active")] or outputs
        current = active[0] if active else {}
        cm = current.get("current_mode") or {}
        return {
            "name": current.get("name", name),
            "width": cm.get("width"),
            "height": cm.get("height"),
            "refresh_mhz": cm.get("refresh"),
            "requested": mode,
        }

    def stop(self) -> None:
        if self.proc is not None:
            kill_group(self.proc, "headless sway")


# --------------------------------------------------------------------------
# sandbox daemon
# --------------------------------------------------------------------------


class Daemon:
    def __init__(self, *, binary: Path, ctl: Path, media: Path, wayland_display: str,
                 work_dir: Path, fps_limit: int, dmabuf_rgb: str, prefetch: str | None,
                 log_level: str) -> None:
        self.binary = binary
        self.ctl = ctl
        self.media = media
        self.wayland_display = wayland_display
        self.work_dir = work_dir
        self.fps_limit = fps_limit
        self.dmabuf_rgb = dmabuf_rgb
        self.prefetch = prefetch
        self.log_level = log_level
        self.proc: subprocess.Popen | None = None
        self.socket = work_dir / "liuguang.sock"
        self.state_file = work_dir / "state.json"
        self.config = work_dir / "config.toml"
        self.log_path = work_dir / "journal.log"

    def write_config(self) -> None:
        media_dir = str(self.media.parent)
        root = json.dumps(media_dir)
        text = f"""# generated by scripts/e2e/bench_120fps.py
[display]
backend = "wayland"
vsync = true

[media]
allowed_roots = [{root}]
hardware_decode = "auto"
video_fps_limit = {self.fps_limit}
video_dmabuf_rgb = "{self.dmabuf_rgb}"
software_decode_fallback = true

[performance]
preload_next = false
frame_queue_size = 3
max_cache_mb = 128
pause_when_display_off = false
pause_on_fullscreen = false
reduce_load_on_cpu_pressure = false

[library]
root = {root}
video_dirs = [{root}]
image_dirs = []
recursive = true

[slideshow]
enabled = false
directory = {root}
interval_seconds = 3600
order = "sequential"

[transition]
effect = "none"
duration_ms = 0
"""
        self.work_dir.mkdir(parents=True, exist_ok=True)
        self.config.write_text(text)

    def start(self) -> None:
        self.work_dir.mkdir(parents=True, exist_ok=True)
        self.write_config()
        for path in (self.socket, self.state_file):
            try:
                path.unlink()
            except FileNotFoundError:
                pass
        self.log_path.write_text("")
        env = os.environ.copy()
        env["WAYLAND_DISPLAY"] = self.wayland_display
        env["XDG_RUNTIME_DIR"] = os.environ.get("XDG_RUNTIME_DIR", DEFAULT_RUNTIME_DIR)
        # Explicit rules: a bare "debug" is overridden by the binary's own
        # liuguang=info directive.  LIUGUANG_RGB_STATS also forces
        # liuguang_vaapi=info in the daemon.
        env["RUST_LOG"] = self.log_level
        env["LIUGUANG_RGB_STATS"] = "1"
        if self.prefetch is not None:
            env["LIUGUANG_VIDEO_PREFETCH"] = self.prefetch
        logf = self.log_path.open("w")
        self.proc = subprocess.Popen(
            [
                str(self.binary),
                "--config", str(self.config),
                "--socket", str(self.socket),
                "--state-file", str(self.state_file),
                "--backend", "wayland",
            ],
            stdout=logf,
            stderr=subprocess.STDOUT,
            env=env,
            cwd=str(REPO),
            start_new_session=True,
        )
        wait_until(
            lambda: self.proc is not None and self.proc.poll() is not None
            or self.socket.exists(),
            12,
            0.05,
            "liuguang IPC socket",
        )
        if self.proc.poll() is not None:
            raise BenchError(
                f"liuguang 启动失败（退出码 {self.proc.returncode}）：\n"
                f"{tail(self.log_path)}"
            )

    def status_text(self) -> str:
        cp = run([str(self.ctl), "--socket", str(self.socket), "status"], timeout=10)
        if cp.returncode != 0:
            raise BenchError(f"liuguangctl status 失败：{cp.stderr.strip()}")
        return cp.stdout

    def status(self) -> dict[str, Any]:
        return parse_status(self.status_text())

    def set_media(self) -> None:
        cp = run(
            [str(self.ctl), "--socket", str(self.socket), "set", str(self.media), "--pin"],
            timeout=20,
        )
        if cp.returncode != 0:
            raise BenchError(f"liuguangctl set 失败：{cp.stderr.strip()}")
        if "accepted" not in cp.stdout.lower() and cp.stdout.strip():
            log(f"set 输出：{cp.stdout.strip()}")
        wait_until(
            lambda: self.status().get("state") in {"VideoPlaying", "Paused"},
            15,
            0.1,
            "VideoPlaying",
        )

    def log_offset(self) -> int:
        try:
            return self.log_path.stat().st_size
        except FileNotFoundError:
            return 0

    def log_since(self, offset: int) -> str:
        try:
            with self.log_path.open("r", errors="replace") as fh:
                fh.seek(offset)
                return fh.read()
        except OSError:
            return ""

    def stop(self) -> None:
        if self.proc is not None:
            kill_group(self.proc, "sandbox liuguang")


# --------------------------------------------------------------------------
# measurement
# --------------------------------------------------------------------------


def sample(d: Daemon, duration: float, interval: float) -> dict[str, Any]:
    statuses: list[dict[str, Any]] = []
    mono: list[float] = []
    cpu_ticks: list[int | None] = []
    rss: list[float | None] = []
    pid = d.proc.pid if d.proc else 0
    offset = d.log_offset()
    start = time.monotonic()
    while True:
        now = time.monotonic()
        st = d.status()
        statuses.append(st)
        mono.append(now)
        cpu_ticks.append(stat_cpu_ticks(pid))
        rss.append(read_rss_mb(pid))
        if now - start >= duration:
            break
        time.sleep(min(interval, max(0.0, duration - (now - start))))
    time.sleep(0.2)
    journal = parse_journal_chunk(d.log_since(offset))

    first, last = statuses[0], statuses[-1]
    dt = mono[-1] - mono[0]
    ok_delta = (last.get("present_ok") or 0) - (first.get("present_ok") or 0)
    deq_delta = (last.get("presented") or 0) - (first.get("presented") or 0)
    drop_delta = (last.get("dropped_late") or 0) - (first.get("dropped_late") or 0)
    fail_delta = (last.get("present_failures") or 0) - (first.get("present_failures") or 0)
    fps_ok = ok_delta / dt if dt > 0 else None
    fps_deq = deq_delta / dt if dt > 0 else None
    denom = ok_delta + drop_delta
    drop_pct = (100.0 * drop_delta / denom) if denom > 0 else None

    clk = os.sysconf("SC_CLK_TCK")
    cpu_pct = None
    valid_ticks = [t for t in cpu_ticks if t is not None]
    if len(valid_ticks) >= 2 and dt > 0:
        cpu_pct = 100.0 * (valid_ticks[-1] - valid_ticks[0]) / clk / dt
    valid_rss = [r for r in rss if r is not None]

    return {
        "duration_s": dt,
        "samples": len(statuses),
        "fps_present_ok": fps_ok,
        "fps_presented": fps_deq,
        "present_ok_delta": ok_delta,
        "presented_delta": deq_delta,
        "dropped_late_delta": drop_delta,
        "dropped_pct": drop_pct,
        "present_failures_delta": fail_delta,
        "cpu_percent": cpu_pct,
        "rss_mb": (sum(valid_rss) / len(valid_rss)) if valid_rss else None,
        "decoder": last.get("decoder"),
        "state": last.get("state"),
        "mode": last.get("mode"),
        "width": last.get("width"),
        "height": last.get("height"),
        "refresh_hz": last.get("refresh_hz"),
        "is_dmabuf": last.get("is_dmabuf"),
        "fallbacks": last.get("fallbacks"),
        "queue_len_last": last.get("queue_len"),
        "present_failures_total": last.get("present_failures"),
        "journal": {
            "shed": journal["shed"],
            "shed_normal": journal["shed_normal"],
            "stall_keywords": journal["stall_keywords"],
            "errors": journal["errors"],
            "video_frame_logs": journal["video_frame_logs"],
            "commit_ms": _summary(journal["commit_ms"]),
            "t16_wait_us": _summary(journal["t16_wait_us"]),
            "t16_total_us": _summary(journal["t16_total_us"]),
            "rgb_stats_last": journal["rgb_stats"][-1] if journal["rgb_stats"] else None,
            "rgb_stats_count": len(journal["rgb_stats"]),
        },
        "statuses": statuses,
        "monotonic": mono,
    }


def build_report(args: argparse.Namespace, media: Path, binary: Path, ctl: Path,
                 sway_info: dict[str, Any] | None, measurement: dict[str, Any],
                 sway: HeadlessSway | None) -> dict[str, Any]:
    return {
        "task": "t16-120fps-presentation-ceiling",
        "generated_at": datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds"),
        "host": os.uname().nodename,
        "media": {
            "path": str(media),
            "size_bytes": media.stat().st_size if media.exists() else None,
        },
        "binary": str(binary),
        "liuguangctl": str(ctl),
        "config": {
            "fps_limit": args.fps_limit,
            "dmabuf_rgb": args.dmabuf_rgb,
            "prefetch": args.prefetch,
            "log_level": args.log_level,
        },
        "sway": sway_info,
        "sway_managed_by_script": sway is not None,
        "measurement": measurement,
        "verdict": {
            "fps_ok": measurement.get("fps_present_ok"),
            "expected_fps": args.expect_fps,
            "pass": (
                None if not args.expect_fps or measurement.get("fps_present_ok") is None
                else measurement["fps_present_ok"] >= args.expect_fps * (1 - args.tolerance)
            ),
        },
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description="Measure liuguang 120 Hz presentation ceiling in a private headless sway.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    ap.add_argument("--media", type=Path, default=DEFAULT_MEDIA,
                    help="video to play (absolute or repo-relative)")
    ap.add_argument("--work-root", type=Path, default=DEFAULT_WORK_ROOT,
                    help="benchmark work directory")
    ap.add_argument("--label", default=None, help="result label (default: timestamp)")
    ap.add_argument("--binary", type=Path, default=REPO / "target/debug/liuguang",
                    help="liuguang binary (use an instrumented build for T16 wait timings)")
    ap.add_argument("--ctl", type=Path, default=REPO / "target/debug/liuguangctl",
                    help="liuguangctl binary")
    ap.add_argument("--no-spawn-sway", action="store_true",
                    help="reuse an existing compositor (requires --wayland-display)")
    ap.add_argument("--wayland-display", default=None,
                    help="existing Wayland display, e.g. wayland-3")
    ap.add_argument("--output-mode", default=DEFAULT_OUTPUT_MODE,
                    help="requested mode, e.g. 2560x1600@120Hz or 1280x800@120Hz")
    ap.add_argument("--fps-limit", type=int, default=DEFAULT_FPS_LIMIT,
                    help="media.video_fps_limit (valid 1..240; 240 = effectively uncapped)")
    ap.add_argument("--dmabuf-rgb", choices=("auto", "always", "never"), default=DEFAULT_RGB)
    ap.add_argument("--prefetch", default=None,
                    help="LIUGUANG_VIDEO_PREFETCH (0 disables prefetch, 1..4)")
    ap.add_argument("--duration", type=float, default=DEFAULT_DURATION,
                    help="sample seconds after playback starts")
    ap.add_argument("--interval", type=float, default=0.5, help="status sample interval")
    ap.add_argument("--settle", type=float, default=2.0, help="seconds after set before sampling")
    ap.add_argument("--log-level", default="liuguang=debug,liuguang_vaapi=info,liuguang_wayland::t16=info",
                    help="RUST_LOG passed to the sandbox daemon")
    ap.add_argument("--expect-fps", type=float, default=0.0,
                    help="optional pass threshold (0 disables)")
    ap.add_argument("--tolerance", type=float, default=0.05,
                    help="allowed relative shortfall for --expect-fps")
    ap.add_argument("--keep", action="store_true", help="keep sandbox files and logs")
    ap.add_argument("--json", type=Path, default=None,
                    help="JSON output path (default: <work-root>/<label>.json)")
    args = ap.parse_args(argv)

    media = args.media if args.media.is_absolute() else (REPO / args.media)
    binary = args.binary if args.binary.is_absolute() else (REPO / args.binary)
    ctl = args.ctl if args.ctl.is_absolute() else (REPO / args.ctl)
    work_root = args.work_root if args.work_root.is_absolute() else (REPO / args.work_root)
    label = args.label or datetime.now().strftime("%Y%m%d-%H%M%S")
    result_path = args.json or (work_root / f"{label}.json")

    if not media.exists():
        print(f"错误：素材不存在：{media}", file=sys.stderr)
        return 2
    for path, name in ((binary, "liuguang"), (ctl, "liuguangctl")):
        if not path.exists():
            print(f"错误：{name} 不存在：{path}", file=sys.stderr)
            return 2
    if args.no_spawn_sway and not args.wayland_display:
        print("错误：--no-spawn-sway 需要 --wayland-display", file=sys.stderr)
        return 2
    if not (1 <= args.fps_limit <= 240):
        print("错误：--fps-limit 必须在 1..240（配置层拒绝 0）", file=sys.stderr)
        return 2

    work_root.mkdir(parents=True, exist_ok=True)
    sandbox_dir = work_root / f"sandbox-{label}"
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR", DEFAULT_RUNTIME_DIR)
    sway: HeadlessSway | None = None
    daemon: Daemon | None = None
    sway_info: dict[str, Any] | None = None
    try:
        if args.no_spawn_sway:
            display = args.wayland_display
            sway_info = {
                "name": None,
                "width": None,
                "height": None,
                "refresh_mhz": None,
                "requested": args.output_mode,
                "reused_display": display,
            }
            log(f"复用 Wayland display {display}")
        else:
            sway = HeadlessSway(work_root / f"sway-{label}", args.output_mode, runtime_dir)
            log(f"启动私有 headless sway（目标 {args.output_mode}）…")
            sway.start()
            display = sway.display
            sway_info = sway.ensure_mode()
            log(f"sway display={display} output={sway_info}")
        assert display is not None

        daemon = Daemon(
            binary=binary,
            ctl=ctl,
            media=media.resolve(),
            wayland_display=display,
            work_dir=sandbox_dir,
            fps_limit=args.fps_limit,
            dmabuf_rgb=args.dmabuf_rgb,
            prefetch=args.prefetch,
            log_level=args.log_level,
        )
        log(f"启动沙箱 daemon（socket={daemon.socket}）…")
        daemon.start()
        daemon.set_media()
        log(f"播放已建立，settle {args.settle:.1f}s 后采样 {args.duration:.1f}s")
        time.sleep(args.settle)
        measurement = sample(daemon, args.duration, args.interval)
        report = build_report(args, media, binary, ctl, sway_info, measurement, sway)
        result_path.parent.mkdir(parents=True, exist_ok=True)
        result_path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")

        m = measurement
        print()
        print(f"结果: {result_path}")
        print(f"  mode      : {m.get('mode')}  decoder={m.get('decoder')}  is_dmabuf={m.get('is_dmabuf')}")
        print(f"  fps(ok)   : {m.get('fps_present_ok')}  fps(dequeued)={m.get('fps_presented')}")
        print(f"  dropped   : {m.get('dropped_pct')}%  late+={m.get('dropped_late_delta')}")
        print(f"  failures  : {m.get('present_failures_delta')}  queue_len={m.get('queue_len_last')}")
        print(f"  CPU/RSS   : {m.get('cpu_percent')}%  {m.get('rss_mb')} MB")
        wait = m["journal"]["t16_wait_us"]
        commit = m["journal"]["commit_ms"]
        rgb = m["journal"]["rgb_stats_last"]
        print(f"  present   : wait_us avg={wait.get('avg')} p50={wait.get('p50')} max={wait.get('max')}"
              f"  commit_ms avg={commit.get('avg')} max={commit.get('max')}"
              f"  T16 logs={wait.get('count')}")
        if rgb:
            print(f"  RGB stats : avg_total_us={rgb['avg']} max={rgb['max']} frames={rgb['frames']}")
        else:
            print("  RGB stats : 无（未走 RGB 转换或不支持统计）")
        if report["verdict"]["pass"] is not None:
            print(f"  verdict   : {'PASS' if report['verdict']['pass'] else 'FAIL'}"
                  f" (expect >= {args.expect_fps * (1 - args.tolerance):.1f} fps)")
        return 0 if report["verdict"]["pass"] is not False else 2
    except BenchError as exc:
        print(f"错误：{exc}", file=sys.stderr)
        if daemon is not None:
            print(f"--- liuguang 日志尾部 ---\n{tail(daemon.log_path)}", file=sys.stderr)
        if sway is not None:
            print(f"--- sway 日志尾部 ---\n{tail(sway.log_path)}", file=sys.stderr)
        return 1
    finally:
        if daemon is not None:
            daemon.stop()
        if sway is not None:
            sway.stop()
        if daemon is not None and not args.keep:
            shutil.rmtree(sandbox_dir, ignore_errors=True)
        if sway is not None and not args.keep:
            shutil.rmtree(sway.work_root, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
