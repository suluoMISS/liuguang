#!/usr/bin/env python3
"""自动兼容（t15/t26）端到端探针：能力判定 → 后台转码 → 缓存播放。

**产物格式跟着实际解码路径走**（t26）：探针不假设固定格式，而是按
`get_media.compat.target` 决定该期待 `.mkv` 还是 `.mp4`，并要求产物能被
**当前二进制真的能用的解码路径**打开：

- VA-API 构型（`--features vaapi`）→ `hevc 8bit` + `.mkv`；
- 纯 GStreamer 构型（打包默认，`--features gstreamer`）→ `h264 8bit (mp4)` + `.mp4`
  （管线写死的 `filesrc ! qtdemux ! h264parse ! <h264 解码器>` 只认 MP4/H.264，
  MKV/HEVC 会报 `atom has bogus size`）。

判据（全部满足才算 PASS，退出码 0）：

1. `get_media` 对目标素材给出 `compat.state = needs_conversion`，`target` 里
   写明编码与容器，`reason` 点明原因（10bit / 超出 NVDEC 的 H.264 上限 / 管线不支持）。
2. `prepare_media` 首次调用进入队列（`queued`/`running`），随后轮询到 `ready`，
   `progress_permille = 1000`，`cache_path` 指向**真实存在**、扩展名与 `target`
   一致的缓存文件，且同级目录没有残留 `.part`。
3. 转码期间订阅连接必须收到至少一条 `MEDIA_PREPARED` 事件，事件里
   `media` = 源路径、`cache_path` = 缓存路径。
4. `prepare_media` 幂等：缓存就绪后再调用一次仍是 `ready`，不重新转码
   （缓存 mtime 不变）。
5. `set_wallpaper` 指向**源路径**时直接播缓存：响应 ok，`status` 的
   `channels[].media` 等于缓存路径 —— 而不是回 `NEEDS_PREPARATION`；
   真实合成器（`--wayland-display`）下还必须真的在出帧（decoder 非空、
   日志里没有 `atom has bogus size` / `Internal data stream error`）。
6. 源文件从未被修改（大小与 mtime 不变）。

用法（不带参数也能跑：默认取矩阵里的 10bit P010 与 8K H.264 两条）：

    python3 scripts/e2e/probe_transcode.py
    python3 scripts/e2e/probe_transcode.py \
        --media .work/corpus/matrix/matrix-3840x2160-30fps-hevc-10bit-p010.mp4 \
        --media .work/corpus/matrix/matrix-7680x4320-30fps-h264-8bit.mp4 \
        --limit-seconds 3

只依赖标准库：沙箱 daemon + 原始 NDJSON UNIX socket（不经 liuguangctl）。
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

PROTOCOL_VERSION = 1
REPO = Path(__file__).resolve().parents[2]
DEFAULT_SANDBOX = REPO / ".work/e2e/transcode"
# 默认素材：两条"硬件解不动"的代表（10bit P010 / 8K H.264）。矩阵素材缺失时
# 回落到 hoyo 里的 8K H.264 与 10bit 片段；都没有就明确报错。
DEFAULT_MEDIA = (
    REPO / ".work/corpus/matrix/matrix-3840x2160-30fps-hevc-10bit-p010.mp4",
    REPO / ".work/corpus/matrix/matrix-7680x4320-30fps-h264-8bit.mp4",
)
DEFAULT_BINARY_CANDIDATES = (
    ".work/build/release/liuguang",
    ".work/build/debug/liuguang",
    "target/release/liuguang",
    "target/debug/liuguang",
)

FAILS: list[str] = []
CHECKS = 0


def check(condition: bool, message: str) -> bool:
    """记一条判据。返回 condition 方便就地短路。"""
    global CHECKS
    CHECKS += 1
    if condition:
        print(f"  ok   {message}")
    else:
        print(f"  FAIL {message}")
        FAILS.append(message)
    return condition


def info(message: str) -> None:
    print(f"  --   {message}")


def skip(message: str) -> None:
    """记一条「环境不具备」的跳过（不算失败，也不计入判据数）。"""
    print(f"  SKIP {message}")


class Sandbox:
    """一个自包含的 daemon 沙箱（配置 / socket / state / 日志全在 `root` 下）。"""

    def __init__(
        self,
        root: Path,
        daemon: Path,
        media_roots: list[Path],
        backend: str = "mock",
        env_overrides: dict[str, str] | None = None,
    ) -> None:
        self.root = root
        self.backend = backend
        self.env_overrides = dict(env_overrides or {})
        # `--vaapi-off` 场景：播放路径被环境变量按到 GStreamer，即使二进制带 vaapi。
        self.vaapi_off = self.env_overrides.get("LIUGUANG_VIDEO_VAAPI", "").strip().lower() in (
            "off",
            "0",
            "false",
            "no",
            "none",
        )
        self.daemon = daemon
        self.config = root / "liuguang.toml"
        self.socket = root / "liuguang.sock"
        self.state = root / "state.json"
        self.log = root / "daemon.log"
        self.cache_home = root / "cache"
        self.process: subprocess.Popen[bytes] | None = None
        self._next_id = 0
        self._lock = threading.Lock()
        self.events: list[dict] = []
        self._event_sock: socket.socket | None = None
        self._event_thread: threading.Thread | None = None
        self._media_roots = media_roots

    # ---- 配置 -------------------------------------------------------------

    def write_config(self, library_root: Path) -> None:
        roots = [str(p) for p in self._media_roots] + [str(library_root)]
        quoted = ", ".join(f'"{p}"' for p in roots)
        self.config.write_text(
            "[display]\n"
            f'backend = "{self.backend}"\n'
            'device = "auto"\n'
            'mode = "preferred"\n'
            "vsync = true\n"
            "\n"
            "[media]\n"
            f"allowed_roots = [{quoted}]\n"
            "hardware_decode = \"auto\"\n"
            "transcode = \"auto\"\n"
            "transcode_max_width = 0\n"
            'transcode_crf_or_bitrate = "hevc_nvenc -b:v 20M"\n'
            "video_fps_limit = 60\n"
            "\n"
            "[library]\n"
            f'root = "{library_root}"\n'
            f'video_dirs = ["{library_root}"]\n'
            "image_dirs = []\n"
            "recursive = true\n"
            "\n"
            "[slideshow]\n"
            "enabled = false\n"
            f'directory = "{library_root}"\n'
            "interval_seconds = 3600\n"
            'order = "sequential"\n'
            "\n"
            "[transition]\n"
            'effect = "none"\n'
            "duration_ms = 0\n",
            encoding="utf-8",
        )

    # ---- 进程 -------------------------------------------------------------

    def start(
        self, limit_seconds: int, timeout: float = 30.0, wayland_display: str | None = None
    ) -> bool:
        for stale in (self.socket, self.state):
            try:
                stale.unlink()
            except FileNotFoundError:
                pass
        self.cache_home.mkdir(parents=True, exist_ok=True)
        env = dict(os.environ)
        # 沙箱化：缓存落在沙箱里，且不继承外部对 daemon 的覆盖。
        env["XDG_CACHE_HOME"] = str(self.cache_home)
        env["RUST_LOG"] = "liuguang=warn"
        env["LIUGUANG_TRANSCODE_LIMIT_SECONDS"] = str(limit_seconds)
        if wayland_display:
            env["WAYLAND_DISPLAY"] = wayland_display
        for key in (
            "LIUGUANG_TRANSCODE",
            "LIUGUANG_VIDEO_DMABUF",
            "LIUGUANG_DMABUF_RGB",
            "LIUGUANG_VIDEO_VAAPI",
            "LIUGUANG_RGB_STATS",
            "LIUGUANG_SOCKET",
        ):
            env.pop(key, None)
        # 显式覆盖放在清理之后（t37：用 `LIUGUANG_VIDEO_VAAPI=off` 制造
        # "VAAPI 构建但播放走 GStreamer"的受支持配置）。
        env.update(self.env_overrides)
        log = self.log.open("wb")
        self.process = subprocess.Popen(
            [
                str(self.daemon),
                "--config",
                str(self.config),
                "--socket",
                str(self.socket),
                "--state-file",
                str(self.state),
                "--backend",
                self.backend,
            ],
            stdout=log,
            stderr=log,
            env=env,
        )
        log.close()

        deadline = time.time() + timeout
        while time.time() < deadline:
            if self.process.poll() is not None:
                return False
            if self.socket.exists():
                try:
                    self.request("status")
                    return True
                except (OSError, RuntimeError):
                    pass
            time.sleep(0.05)
        return False

    def stop(self) -> None:
        if self._event_sock is not None:
            try:
                self._event_sock.close()
            except OSError:
                pass
        if self.process is None or self.process.poll() is not None:
            return
        self.process.terminate()
        try:
            self.process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait(timeout=5)

    def alive(self) -> bool:
        return self.process is not None and self.process.poll() is None

    def log_tail(self, lines: int = 40) -> str:
        try:
            text = self.log.read_text(encoding="utf-8", errors="replace")
        except OSError:
            return ""
        return "\n".join(text.splitlines()[-lines:])

    # ---- 协议 -------------------------------------------------------------

    def request(
        self, method: str, params: dict | None = None, timeout: float = 30.0
    ) -> dict:
        """一次一问一答（每条连接只发一条请求，避免与订阅连接抢读）。"""
        with self._lock:
            self._next_id += 1
            request_id = f"probe-{self._next_id}"
        line = json.dumps(
            {
                "v": PROTOCOL_VERSION,
                "id": request_id,
                "method": method,
                "params": params or {},
            }
        )
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(timeout)
        try:
            sock.connect(str(self.socket))
            sock.sendall(line.encode("utf-8") + b"\n")
            buffer = b""
            while b"\n" not in buffer:
                chunk = sock.recv(65536)
                if not chunk:
                    raise RuntimeError("连接被 daemon 关闭（没有响应）")
                buffer += chunk
            return json.loads(buffer.split(b"\n", 1)[0].decode("utf-8"))
        finally:
            sock.close()

    def call(self, method: str, params: dict | None = None, timeout: float = 30.0) -> dict:
        """发请求，失败（`ok=false`）返回响应体而不是抛异常。"""
        return self.request(method, params, timeout)

    def subscribe(self) -> None:
        """开一条长连接订阅事件，后台线程把事件收集到 `self.events`。"""
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(1.0)
        sock.connect(str(self.socket))
        request = {
            "v": PROTOCOL_VERSION,
            "id": "probe-subscribe",
            "method": "subscribe",
            "params": {},
        }
        sock.sendall(json.dumps(request).encode("utf-8") + b"\n")
        self._event_sock = sock

        def reader() -> None:
            buffer = b""
            while True:
                try:
                    chunk = sock.recv(65536)
                except socket.timeout:
                    continue
                except OSError:
                    return
                if not chunk:
                    return
                buffer += chunk
                while b"\n" in buffer:
                    raw, buffer = buffer.split(b"\n", 1)
                    raw = raw.strip()
                    if not raw:
                        continue
                    try:
                        self.events.append(json.loads(raw.decode("utf-8")))
                    except ValueError:
                        continue

        self._event_thread = threading.Thread(target=reader, name="probe-events", daemon=True)
        self._event_thread.start()

    def mark_events(self) -> int:
        """记下当前事件条数，作为后续 `wait_for_event` 的起点（避免拿到旧事件）。"""
        return len(self.events)

    def wait_for_event(
        self, kind: str, timeout: float, since: int = 0, media: str | None = None
    ) -> dict | None:
        """等一条事件；给了 `media` 就只认该源文件的事件。

        为什么要过滤：daemon 启动时会预播媒体库里的第一条，如果它恰好也需要转码，
        它的 `MEDIA_PREPARED` 会和本探针目标的混在一条订阅流里（并发上限 1，
        完成顺序不保证）。按 `media` 精确定位才是"这条素材转完了"。
        """
        deadline = time.time() + timeout
        while time.time() < deadline:
            for event in list(self.events)[since:]:
                if event.get("kind") != kind:
                    continue
                if media is None or Path(event.get("media") or "").resolve() == Path(media).resolve():
                    return event
            time.sleep(0.05)
        return None


# ---------------------------------------------------------------------------
# 参数与环境
# ---------------------------------------------------------------------------


def resolve_daemon(explicit: str | None) -> Path | None:
    if explicit:
        path = Path(explicit).expanduser()
        return path if path.is_file() else None
    from_env = os.environ.get("LIUGUANG")
    if from_env:
        path = Path(from_env).expanduser()
        if path.is_file():
            return path
    for candidate in DEFAULT_BINARY_CANDIDATES:
        path = REPO / candidate
        if path.is_file():
            return path
    found = shutil.which("liuguang")
    return Path(found) if found else None


def common_parent(paths: list[Path]) -> Path:
    parents = [str(p.resolve().parent) for p in paths]
    return Path(os.path.commonpath(parents))


def describe_compat(compat: dict | None) -> str:
    if not compat:
        return "（无 compat 字段）"
    state = compat.get("state", "?")
    reason = compat.get("reason") or ""
    target = compat.get("target") or ""
    return f"{state} target={target or '-'} reason={reason[:70]}"


def probe_one(sandbox: Sandbox, media: Path, deadline: float) -> None:
    print(f"\n== {media.name}")
    size_before = media.stat().st_size
    mtime_before = media.stat().st_mtime
    event_cursor = sandbox.mark_events()

    # 1) 能力判定
    response = sandbox.call("get_media", {"id": str(media)})
    if not check(response.get("ok") is True, f"get_media ok: {response.get('error')}"):
        return
    result = response.get("result") or {}
    compat = result.get("compat")
    info(f"compat = {describe_compat(compat)}")
    check(
        (compat or {}).get("state") == "needs_conversion",
        f"{media.name} 应被判为 needs_conversion，实际 {describe_compat(compat)}",
    )
    target = (compat or {}).get("target") or ""
    check(
        target.startswith(("hevc ", "h264 ")) and "bit" in target,
        f"target 应写明目标编码（hevc/h264 + 位深），实际 {target!r}",
    )
    # 产物格式跟着实际解码路径走（t26）：MP4 目标必须给 .mp4，HEVC 目标给 .mkv。
    expected_codec = "h264" if target.startswith("h264") else "hevc"
    expected_container = ".mp4" if "mp4" in target else ".mkv"
    info(f"expected artifact = {expected_codec} {expected_container}")
    if sandbox.vaapi_off:
        # t37：VAAPI 构建 + `LIUGUANG_VIDEO_VAAPI=off` 时播放端是 GStreamer，
        # 读接口必须已经据此判定（产物 MP4/H.264），否则就会"读完说 playable、
        # 一播才要转码"或"转出 .mkv 却打不开"。
        check(
            "mp4" in target and expected_codec == "h264",
            f"--vaapi-off 时 target 必须是 h264 + MP4（实际 {target!r}）",
        )
    reason = (compat or {}).get("reason") or ""
    check(
        ("10bit" in reason)
        or ("H.264" in reason)
        or ("7680" in reason)
        or ("MP4/H.264" in reason)
        or ("无法打开" in reason),
        f"reason 应点明原因（10bit / 超出 H.264 上限 / 管线不支持），实际 {reason}",
    )
    details = (result.get("item") or {}).get("details") or {}
    info(
        f"details = {details.get('width')}x{details.get('height')} "
        f"codec={details.get('codec')} pix_fmt={details.get('pix_fmt')}"
    )

    # 2) 首次 prepare：应进入队列
    response = sandbox.call("prepare_media", {"path": str(media)})
    if not check(response.get("ok") is True, f"prepare_media 受理: {response.get('error')}"):
        return
    state = (response.get("result") or {}).get("state")
    info(f"prepare → {state}")
    check(state in ("queued", "running", "ready"), f"首次 prepare 不应失败，实际 {state}")

    # 3) 轮询到 ready
    cache_path = None
    progress_seen: list[int] = []
    while time.time() < deadline:
        response = sandbox.call("prepare_media", {"path": str(media)})
        if not response.get("ok"):
            check(False, f"轮询 prepare_media 失败: {response.get('error')}")
            return
        result = response.get("result") or {}
        progress = int(result.get("progress_permille") or 0)
        progress_seen.append(progress)
        if result.get("state") == "ready":
            cache_path = result.get("cache_path")
            break
        if result.get("state") == "failed":
            check(False, f"转码失败: {result.get('message')}")
            return
        time.sleep(0.4)
    info(f"progress 采样 = {progress_seen[:12]}{' …' if len(progress_seen) > 12 else ''}")
    if not check(cache_path is not None, "必须在超时前转码完成（state=ready）"):
        return
    cache = Path(cache_path)
    check(cache.is_file(), f"缓存文件应存在: {cache}")
    if cache.is_file():
        check(cache.stat().st_size > 1024, f"缓存不应是空文件（{cache.stat().st_size} 字节）")
        check(
            cache.suffix == expected_container,
            f"缓存扩展名应为 {expected_container}（target={target}），实际 {cache}",
        )
    check(not cache.with_name(cache.name + ".part").exists(), "不得残留 .part 中间文件")
    check(
        (sandbox.cache_home / "liuguang/transcode") in cache.parents
        or str(cache).startswith(str(sandbox.cache_home)),
        f"缓存应落在 $XDG_CACHE_HOME/liuguang/transcode 下: {cache}",
    )

    # 4) MEDIA_PREPARED 事件
    event = sandbox.wait_for_event(
        "MEDIA_PREPARED", 10.0, since=event_cursor, media=str(media)
    )
    if check(event is not None, "应收到 MEDIA_PREPARED 事件"):
        check(
            Path(event.get("media", "")).resolve() == media.resolve(),
            f"事件 media 应为源路径，实际 {event.get('media')}",
        )
        check(
            Path(event.get("cache_path", "")).resolve() == cache.resolve(),
            f"事件 cache_path 应为缓存路径，实际 {event.get('cache_path')}",
        )

    # 5) 幂等：再问一次仍是 ready，且不重新转码
    first_mtime = cache.stat().st_mtime if cache.is_file() else 0.0
    response = sandbox.call("prepare_media", {"path": str(media)})
    again = (response.get("result") or {}) if response.get("ok") else {}
    check(again.get("state") == "ready", f"二次 prepare 应仍为 ready，实际 {again.get('state')}")
    check(
        again.get("progress_permille") == 1000,
        f"ready 时 progress 应为 1000‰，实际 {again.get('progress_permille')}",
    )
    if cache.is_file():
        check(cache.stat().st_mtime == first_mtime, "幂等调用不得重新转码（缓存 mtime 不变）")

    # 6) set_wallpaper 指向源路径 → 决策必须是"播缓存"
    output = "HEADLESS-1" if sandbox.backend == "wayland" else "HDMI-A-1"
    response = sandbox.call("set_wallpaper", {"path": str(media), "output": output})
    error = response.get("error") or {}
    if response.get("ok") is True:
        status = sandbox.call("status")
        channels = ((status.get("result") or {}).get("channels")) or []
        playing = [channel for channel in channels if channel.get("output") == output]
        if check(bool(playing), f"status 应包含 {output} 通道"):
            media_now = playing[0].get("media") or ""
            check(
                Path(media_now).resolve() == cache.resolve() if media_now else False,
                f"播放路径应为缓存（而不是源文件），实际 {media_now}",
            )
            decoder = playing[0].get("decoder") or ""
            info(f"decoder = {decoder or '（空）'}")
            check(bool(decoder), f"必须有解码路径（decoder 非空），实际 {decoder!r}")
            # t26 的根因现象：产物与解码路径不匹配。
            log = sandbox.log_tail(300)
            for marker in (
                "atom has bogus size",
                "Internal data stream error",
                "无法播放转码缓存",
                "VA-API 构型的产物",
            ):
                check(marker not in log, f"日志不得出现 {marker!r}（产物应能被当前解码路径打开）")
    elif "视频支持未编入" in (error.get("message") or ""):
        # 这个二进制根本没编 gstreamer：它没有任何视频解码链路，播放判据不适用
        # （错误发生在"看路径"之前，所以连缓存路径也不会出现在文案里）。
        # 产物格式/缓存正确性上面已经判过；播放实测请用 `--features gstreamer` 构建
        # （发行包默认构型，见 scripts/build-release.sh）。
        skip(
            "该二进制没编 gstreamer（无任何视频解码链路），播放判据不适用 —— "
            "产物格式与缓存判据已判过；播放实测请用 --features gstreamer 构建"
        )
    else:
        # 关键判据：**不得**再回 NEEDS_PREPARATION（那说明缓存没被用上）。
        check(
            error.get("code") != "NEEDS_PREPARATION",
            f"缓存就绪后不得再回 NEEDS_PREPARATION: {error}",
        )
        # 播放失败的报错必须指向**缓存路径**，证明走的是缓存而不是源文件。
        check(
            str(cache) in (error.get("message") or ""),
            f"失败信息应指向缓存路径（证明用了缓存）: {error.get('message')}",
        )
        # HEVC/MKV 产物在"没有 VA-API 的软件路径"上播不了，是文档写明的边界
        # （GStreamer 管线只认 MP4/H.264）；MP4/H.264 产物播不了则是 t26 的回归，必须红。
        if expected_codec == "hevc" and sandbox.backend == "mock":
            skip(
                "纯软件路径（mock 后端）只支持 H.264/MP4 解码，8bit HEVC 缓存播不了 —— "
                "这是文档里写明的边界；要验证真播放请加 --wayland-display（真实合成器 + VA-API）"
            )
        else:
            log = sandbox.log_tail(300)
            for marker in ("atom has bogus size", "Internal data stream error"):
                check(marker not in log, f"日志不得出现 {marker!r}: {error}")
            check(
                False,
                f"缓存必须能被当前解码路径打开（target={target}，backend={sandbox.backend}）: {error}",
            )

    # 7) 源文件没被动过
    after = media.stat()
    check(after.st_size == size_before, "源文件大小不得改变")
    check(after.st_mtime == mtime_before, "源文件 mtime 不得改变")


def main() -> int:
    parser = argparse.ArgumentParser(description="自动兼容（能力判定 + 后台转码缓存）端到端探针")
    parser.add_argument(
        "--media",
        action="append",
        default=[],
        help="目标素材（可重复；也可写通配符）",
    )
    parser.add_argument(
        "--limit-seconds",
        type=int,
        default=3,
        help="只转前 N 秒（默认 3；验证的是链路，不需要整片）",
    )
    parser.add_argument("--daemon", "--binary", dest="daemon", default=None, help="liuguang 路径")
    parser.add_argument("--sandbox", default=str(DEFAULT_SANDBOX), help="沙箱目录")
    parser.add_argument(
        "--wayland-display",
        default=None,
        help="在指定合成器上跑（真实播放断言；缺省用 mock 后端，只验证到决策层）",
    )
    parser.add_argument("--timeout", type=float, default=240.0, help="每个素材的转码等待上限（秒）")
    parser.add_argument(
        "--vaapi-off",
        action="store_true",
        help="用 LIUGUANG_VIDEO_VAAPI=off 跑（VAAPI 构建但播放走 GStreamer；素材须是 .mkv/.webm）",
    )
    parser.add_argument("--keep", action="store_true", help="结束时保留沙箱")
    args = parser.parse_args()

    daemon = resolve_daemon(args.daemon)
    if daemon is None:
        print("FAIL 找不到 liuguang 二进制（用 --daemon 指定）")
        return 2
    print(f"daemon = {daemon}")

    patterns = list(args.media)
    if not patterns:
        patterns = [str(path) for path in DEFAULT_MEDIA if path.is_file()]
        if not patterns:
            print("FAIL 没有 --media，也找不到默认矩阵素材（.work/corpus/matrix/…）")
            return 2
        print(f"未指定 --media，使用默认素材：{len(patterns)} 条")

    sources: list[Path] = []
    for pattern in patterns:
        matches = sorted(Path().glob(pattern)) if any(c in pattern for c in "*?[") else [Path(pattern)]
        for match in matches:
            path = match.expanduser().resolve()
            if path.is_file():
                sources.append(path)
            else:
                print(f"FAIL 素材不存在: {pattern}")
                return 2
    if not sources:
        print("FAIL 至少给一个存在的 --media")
        return 2

    env_overrides: dict[str, str] = {}
    if args.vaapi_off:
        non_mkv = [p.name for p in sources if p.suffix.lower() not in (".mkv", ".webm")]
        if non_mkv:
            print(
                "FAIL --vaapi-off 需要 .mkv/.webm 素材（只有容器打不开的素材才会被判 needs_conversion）："
                + ", ".join(non_mkv)
            )
            return 2
        env_overrides["LIUGUANG_VIDEO_VAAPI"] = "off"
        print("env: LIUGUANG_VIDEO_VAAPI=off（VAAPI 构建但播放走 GStreamer）")

    sandbox_dir = Path(args.sandbox).expanduser().resolve()
    if sandbox_dir.exists():
        shutil.rmtree(sandbox_dir)
    sandbox_dir.mkdir(parents=True, exist_ok=True)
    backend = "wayland" if args.wayland_display else "mock"
    sandbox = Sandbox(
        sandbox_dir, daemon, [p.parent for p in sources], backend, env_overrides
    )
    library_root = common_parent(sources)
    sandbox.write_config(library_root)
    print(f"sandbox = {sandbox_dir}")
    print(f"library = {library_root}")

    started = sandbox.start(args.limit_seconds, wayland_display=args.wayland_display)
    ok = start_ok = started
    if not start_ok:
        print("FAIL daemon 没能启动（见下方日志）")
        print(sandbox.log_tail())
        sandbox.stop()
        return 1

    try:
        sandbox.subscribe()
        for media in sources:
            probe_one(sandbox, media, time.time() + args.timeout)
    finally:
        alive = sandbox.alive()
        check(alive, "探针期间 daemon 必须存活（不得崩溃）")
        if not alive:
            print(sandbox.log_tail())
        sandbox.stop()
        if not args.keep:
            shutil.rmtree(sandbox_dir, ignore_errors=True)

    print()
    if FAILS:
        print(f"RESULT FAIL：{len(FAILS)}/{CHECKS} 条判据未通过")
        for item in FAILS:
            print(f"  - {item}")
        return 1
    print(f"RESULT PASS：{CHECKS}/{CHECKS} 条判据通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
