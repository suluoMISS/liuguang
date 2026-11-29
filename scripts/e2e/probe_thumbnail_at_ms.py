#!/usr/bin/env python3
"""`get_thumbnail.at_ms` 定点取帧的端到端探针（**纯 stdlib**，可复跑）。

## 这个脚本在验什么

GUI 的悬停动效要"视频第 N 毫秒的画面"（0 / 25% / 50% / 75% 四点），走的是
IPC `get_thumbnail` 的 `at_ms` 参数。t10 修的那次回归里，**所有视频**的
`at_ms > 0` 都返回 `FILE_UNAVAILABLE: 管线无法预滚到 PAUSED`，卡片永远停在
第 0 帧。这个脚本就是那条判据：

1. 起一个**完全独立**的沙箱 daemon（自己的 config/socket/state，`--backend mock`，
   不碰系统 daemon、不碰 DRM、不碰 GUI 进程）；
2. 用**原始 NDJSON socket**（不经过 `liuguangctl`，避免 CLI 帮我们兜底）对同一个
   视频连发三次 `get_thumbnail`：`at_ms = 0 / 1000 / 3000`；
3. 自己解码返回的 PNG（zlib + 逐行反滤波），断言三帧**都 ok**、尺寸一致、
   且像素**不完全相同**——其中 `1000` 与 `3000` 必须不同，否则说明 seek 没生效
   （三次都拿到首帧也能骗过"ok"这个判据，这条路必须堵死）；
4. 顺带回归图片：png/jpg 带 `at_ms = 2500` 仍返回 ok，且与 `at_ms = 0`
   **像素完全一致**（图片只有一帧，该参数必须被忽略）。

## 用法

```bash
# 默认挑 `~/Pictures/Wallpapers/hoyo` 里第一个视频，取 0/1000/3000ms 三帧
python3 scripts/e2e/probe_thumbnail_at_ms.py --media ~/Pictures/Wallpapers/hoyo

# 指定素材与时刻（4K/8K 素材 seek 更慢，可以放宽 --timeout）
python3 scripts/e2e/probe_thumbnail_at_ms.py \
  --media ~/Pictures/Wallpapers/hoyo \
  --video genshin-raiden-shogun-1080p60-h264.mp4 \
  --at-ms 0,500,1500,4500 --timeout 120

# 显式指定二进制（默认先看 $LIUGUANG，再看仓库里的 .work/build 与 target 构建）
LIUGUANG=.work/build/debug/liuguang \
  python3 scripts/e2e/probe_thumbnail_at_ms.py --media ~/Pictures/Wallpapers/hoyo --keep
```

退出码：0 = 全部判据通过；1 = 有判据失败（会打印 daemon 日志尾巴）。

依赖：只有 Python 标准库 + 一个能解码该视频的 liuguang 构建（**必须带
`gstreamer` feature**，`--features vaapi` 已隐含它；否则视频定点取帧会明确报
`需要 --features gstreamer 构建`）。素材只读：脚本不会往素材目录写任何东西。
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import shutil
import socket
import struct
import subprocess
import sys
import time
import zlib
from pathlib import Path

PROTOCOL_VERSION = 1

#: 悬停动效默认取的三个时刻（毫秒）：首帧 / 1s / 3s。
DEFAULT_AT_MS = (0, 1000, 3000)

#: 缩略图目标尺寸（与 GUI 卡片同量级，走的是 daemon 的默认 clamp 路径附近）。
THUMB_W = 160
THUMB_H = 90

#: 一张 32x18 的纯色 JPEG（229 字节，base64 内联）。用来验证"图片带 at_ms 不回归"，
#: 又不必让脚本依赖 ffmpeg/ImageMagick。
JPEG_FIXTURE_B64 = (
    "/9j/4AAQSkZJRgABAgAAAQABAAD//gAPTGF2YzYzLjEuMTAyAP/bAEMACAQEBAQEBQUFBQUFBgYGBgYG"
    "BgYGBgYGBgcHBwgICAcHBwYGBwcICAgICQkJCAgICAkJCgoKDAwLCw4ODhERFP/EAE0AAQEAAAAAAAAA"
    "AAAAAAAAAAAFAQEBAQAAAAAAAAAAAAAAAAAABgcQAQAAAAAAAAAAAAAAAAAAAAARAQAAAAAAAAAAAAAA"
    "AAAAAAD/wAARCAASACADASIAAhEAAxEA/9oADAMBAAIRAxEAPwCKA0JJgAAAAAP/2Q=="
)

#: `--media` 指向目录时，按这些扩展名挑"视频"（与 liuguang-core 的默认一致）。
VIDEO_EXTENSIONS = (".mp4", ".mkv", ".webm", ".mov", ".m4v")

FAILS: list[str] = []


# ---------------------------------------------------------------------------
# 判据与打印
# ---------------------------------------------------------------------------


def check(cond: bool, msg: str) -> bool:
    """记一条判据（同 mock_e2e.py 的风格：✓/✗ + 末尾汇总）。"""
    if cond:
        print(f"  ✓ {msg}")
    else:
        print(f"  ✗ {msg}")
        FAILS.append(msg)
    return bool(cond)


def info(msg: str) -> None:
    print(f"  · {msg}")


class ProbeError(RuntimeError):
    """daemon 起不来 / socket 没响应之类的硬错误（直接中止，不再判据）。"""


# ---------------------------------------------------------------------------
# PNG 编解码（只覆盖 daemon 实际会返回的形状：8bit RGBA，无隔行）
# ---------------------------------------------------------------------------


def png_chunk(tag: bytes, data: bytes) -> bytes:
    return (
        struct.pack(">I", len(data))
        + tag
        + data
        + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    )


def png_encode_rgba(width: int, height: int, rgba: bytes) -> bytes:
    """生成一张 RGBA8 PNG（滤镜全 0，够做回归夹具）。"""
    stride = width * 4
    raw = b"".join(
        b"\x00" + rgba[y * stride : (y + 1) * stride] for y in range(height)
    )
    return (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
        + png_chunk(b"IDAT", zlib.compress(raw))
        + png_chunk(b"IEND", b"")
    )


def png_decode(blob: bytes) -> tuple[int, int, bytes]:
    """解码 PNG → (宽, 高, RGBA8 像素)。

    支持位深 8 的颜色类型 0/2/4/6（灰度/RGB/灰度+A/RGBA）与全部 5 种行滤波
    （None/Sub/Up/Average/Paeth）。隔行、16bit、调色板一律显式报错——daemon 侧
    的编码器固定输出 8bit RGBA、无隔行，真遇到别的形状说明契约变了，应该炸。
    """
    if blob[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("不是 PNG（魔数不对）")
    pos = 8
    width = height = depth = color = interlace = 0
    idat = bytearray()
    while pos + 8 <= len(blob):
        (length,) = struct.unpack(">I", blob[pos : pos + 4])
        tag = blob[pos + 4 : pos + 8]
        data = blob[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if tag == b"IHDR":
            width, height, depth, color, _comp, _filt, interlace = struct.unpack(
                ">IIBBBBB", data
            )
        elif tag == b"IDAT":
            idat += data
        elif tag == b"IEND":
            break
    if depth != 8:
        raise ValueError(f"只支持 8bit PNG（实际 {depth}bit）")
    if interlace != 0:
        raise ValueError("不支持隔行 PNG")
    channels = {0: 1, 2: 3, 4: 2, 6: 4}.get(color)
    if channels is None:
        raise ValueError(f"不支持的颜色类型 {color}（调色板/未知）")

    raw = zlib.decompress(bytes(idat))
    stride = width * channels
    if len(raw) < height * (stride + 1):
        raise ValueError(f"IDAT 数据不足：{len(raw)} < {height * (stride + 1)}")

    out = bytearray()
    prev = bytearray(stride)
    p = 0
    for _y in range(height):
        filt = raw[p]
        p += 1
        line = bytearray(raw[p : p + stride])
        p += stride
        if filt == 0:
            pass
        elif filt == 1:  # Sub
            for i in range(channels, stride):
                line[i] = (line[i] + line[i - channels]) & 0xFF
        elif filt == 2:  # Up
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif filt == 3:  # Average
            for i in range(stride):
                left = line[i - channels] if i >= channels else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif filt == 4:  # Paeth
            for i in range(stride):
                a = line[i - channels] if i >= channels else 0
                b = prev[i]
                c = prev[i - channels] if i >= channels else 0
                pa = abs(a + b - c - a)
                pb = abs(a + b - c - b)
                pc = abs(a + b - c - c)
                if pa <= pb and pa <= pc:
                    pred = a
                elif pb <= pc:
                    pred = b
                else:
                    pred = c
                line[i] = (line[i] + pred) & 0xFF
        else:
            raise ValueError(f"未知的行滤波类型 {filt}")
        out += line
        prev = line

    # 统一展开成 RGBA（daemon 目前只会给 RGBA，其余形状这里补 alpha=255，
    # 让"比较像素"这件事对所有图片输入都成立）。
    if channels == 4:
        pixels = bytes(out)
    else:
        pixels = bytearray()
        for i in range(0, len(out), channels):
            if channels == 1:
                pixels += bytes((out[i], out[i], out[i], 255))
            elif channels == 2:
                pixels += bytes((out[i], out[i], out[i], out[i + 1]))
            else:
                pixels += bytes((out[i], out[i + 1], out[i + 2], 255))
        pixels = bytes(pixels)
    return width, height, pixels


def mean_abs_diff(a: bytes, b: bytes) -> float:
    """两帧像素的平均绝对差（0–255，越大越不同）。"""
    if len(a) != len(b):
        raise ValueError("尺寸不同，无法比较")
    if not a:
        return 0.0
    return sum(abs(x - y) for x, y in zip(a, b)) / len(a)


# ---------------------------------------------------------------------------
# 沙箱 daemon
# ---------------------------------------------------------------------------


def resolve_daemon(explicit: str | None) -> str:
    """找 liuguang 二进制：显式参数 > $LIUGUANG > 仓库里的构建 > PATH。"""
    if explicit:
        return explicit
    env = os.environ.get("LIUGUANG")
    if env:
        return env
    repo = Path(__file__).resolve().parents[2]
    for candidate in (
        repo / ".work/build/debug/liuguang",
        repo / ".work/build/release/liuguang",
        repo / "target/debug/liuguang",
        repo / "target/release/liuguang",
    ):
        if candidate.is_file():
            return str(candidate)
    found = shutil.which("liuguang")
    if found:
        return found
    raise ProbeError("找不到 liuguang：请用 --daemon 或 $LIUGUANG 指定")


class Sandbox:
    """独立 socket/state/config 的 mock 后端 daemon（不碰系统 daemon 与 DRM）。"""

    def __init__(self, root: Path, daemon: str, roots: list[Path]) -> None:
        self.dir = root
        self.daemon = daemon
        self.roots = roots
        self.config = root / "config.toml"
        self.socket = root / "control.sock"
        self.state = root / "state.json"
        self.log_path = root / "daemon.log"
        self.proc: subprocess.Popen[bytes] | None = None
        self.log_handle = None

    # -- 配置 ---------------------------------------------------------
    def write_config(self) -> None:
        self.dir.mkdir(parents=True, exist_ok=True)
        allowed = ", ".join(json.dumps(str(r)) for r in self.roots)
        media = json.dumps(str(self.roots[0]))
        # mock 后端：不需要 Wayland/DRM，CI 与桌面会话都能跑（不影响正在用的
        # 系统 daemon —— socket/state/config 全在这个沙箱目录里）。
        self.config.write_text(
            f"""\
# 由 scripts/e2e/probe_thumbnail_at_ms.py 生成：一个完全独立的沙箱 daemon。
[display]
backend = "mock"
vsync = false

[media]
allowed_roots = [{allowed}]
hardware_decode = "auto"
video_fps_limit = 30
software_decode_fallback = true

[performance]
preload_next = false
pause_when_display_off = false
pause_on_fullscreen = false

[slideshow]
enabled = false
directory = {media}
interval_seconds = 3600
order = "sequential"

[transition]
effect = "none"
duration_ms = 0
""",
            encoding="utf-8",
        )

    # -- 生命周期 -----------------------------------------------------
    def start(self) -> None:
        self.write_config()
        for stale in (self.socket, self.state):
            stale.unlink(missing_ok=True)
        self.log_handle = open(self.log_path, "wb")  # noqa: SIM115 - 进程活着时要一直拿着
        env = os.environ.copy()
        for key in (
            "LIUGUANG_VIDEO_DMABUF",
            "LIUGUANG_DMABUF_RGB",
            "LIUGUANG_VIDEO_VAAPI",
            "LIUGUANG_RGB_STATS",
            "LIUGUANG_SOCKET",
        ):
            env.pop(key, None)
        env.setdefault("RUST_LOG", "liuguang=warn")
        self.proc = subprocess.Popen(
            [
                self.daemon,
                "--config",
                str(self.config),
                "--socket",
                str(self.socket),
                "--state-file",
                str(self.state),
                "--backend",
                "mock",
            ],
            stdout=self.log_handle,
            stderr=subprocess.STDOUT,
            stdin=subprocess.DEVNULL,
            env=env,
        )
        # socket 在 IPC 监听建立后才出现；进程提前退出就立刻报（带日志尾巴）。
        deadline = time.time() + 30
        while time.time() < deadline:
            if self.proc.poll() is not None:
                raise ProbeError(f"daemon 提前退出（exit={self.proc.returncode}）\n{self.log_tail()}")
            if self.socket.exists():
                try:
                    self.request("status", {}, timeout=5)
                    return
                except (OSError, ProbeError):
                    pass
            time.sleep(0.05)
        raise ProbeError(f"等待 IPC socket 超时：{self.socket}\n{self.log_tail()}")

    def stop(self) -> None:
        if self.proc is not None and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=5)
        if self.log_handle is not None:
            self.log_handle.close()
            self.log_handle = None

    def alive(self) -> bool:
        return self.proc is not None and self.proc.poll() is None

    def log_tail(self, limit: int = 40) -> str:
        try:
            lines = self.log_path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            return "(没有日志)"
        return "\n".join(lines[-limit:]) or "(日志为空)"

    # -- IPC ----------------------------------------------------------
    def request(
        self, method: str, params: dict | None = None, timeout: float = 60.0
    ) -> dict:
        """走**原始 NDJSON socket**（不经 liuguangctl），一次连接一条请求。"""
        req = {
            "v": PROTOCOL_VERSION,
            "id": f"thumb-probe-{method}",
            "method": method,
            "params": params or {},
        }
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(timeout)
        try:
            sock.connect(str(self.socket))
            sock.sendall((json.dumps(req) + "\n").encode())
            buf = b""
            while b"\n" not in buf:
                chunk = sock.recv(1 << 20)
                if not chunk:
                    break
                buf += chunk
        except OSError as e:
            raise ProbeError(f"{method} 传输出错: {e}") from e
        finally:
            sock.close()
        if b"\n" not in buf:
            raise ProbeError(f"{method} 没有收到完整响应行（{len(buf)} 字节）")
        return json.loads(buf.split(b"\n", 1)[0])


# ---------------------------------------------------------------------------
# 判据
# ---------------------------------------------------------------------------


def error_text(reply: dict) -> str:
    err = reply.get("error") or {}
    return f"{err.get('code', '?')}: {err.get('message', '')}"


def fetch_thumbnail(
    sandbox: Sandbox, path: Path, at_ms: int, timeout: float
) -> tuple[float, dict]:
    started = time.time()
    reply = sandbox.request(
        "get_thumbnail",
        {
            "id": str(path),
            "max_width": THUMB_W,
            "max_height": THUMB_H,
            "at_ms": at_ms,
        },
        timeout=timeout,
    )
    return time.time() - started, reply


def decode_thumb(reply: dict) -> tuple[int, int, bytes]:
    result = reply.get("result") or {}
    fmt = result.get("format")
    if fmt != "png":
        raise ValueError(f"缩略图格式应为 png，实际 {fmt!r}")
    blob = base64.b64decode(result.get("data_b64") or "")
    width, height, pixels = png_decode(blob)
    if (width, height) != (result.get("width"), result.get("height")):
        raise ValueError(
            f"PNG 实际尺寸 {width}x{height} 与响应声明 "
            f"{result.get('width')}x{result.get('height')} 不一致"
        )
    return width, height, pixels


def detect_missing_gstreamer(sandbox: Sandbox, video: Path, timeout: float) -> str | None:
    """先用一次定点取帧探一下这个构建到底有没有编入 gstreamer。

    没有该 feature 的构建**不该**被当成"修坏了"：它的错误文案本身就是判据
    （必须点明 `--features gstreamer`，且进程不能崩）。返回错误文案表示"缺 feature"，
    `None` 表示构建有解码能力、继续跑完整判据。
    """
    _elapsed, reply = fetch_thumbnail(sandbox, video, 1000, timeout)
    if reply.get("ok"):
        return None
    text = error_text(reply)
    if "--features gstreamer" in text:
        return text
    return None


def probe_video(sandbox: Sandbox, video: Path, at_ms_list: list[int], timeout: float) -> dict[int, bytes]:
    """对同一视频连取多帧，返回 {at_ms: 像素}。"""
    frames: dict[int, bytes] = {}
    print(f"\n[视频定点取帧] {video.name}")
    for at_ms in at_ms_list:
        elapsed, reply = fetch_thumbnail(sandbox, video, at_ms, timeout)
        if not reply.get("ok"):
            check(False, f"at_ms={at_ms} 返回 ok（{elapsed:.2f}s，{error_text(reply)}）")
            continue
        try:
            width, height, pixels = decode_thumb(reply)
        except (ValueError, zlib.error) as e:
            check(False, f"at_ms={at_ms} 的 PNG 可解码（{e}）")
            continue
        frames[at_ms] = pixels
        digest = hashlib.sha256(pixels).hexdigest()[:12]
        info(f"at_ms={at_ms:<5d} ok {width}x{height} 像素 sha256:{digest} 用时 {elapsed:.2f}s")
        check(True, f"at_ms={at_ms} 返回 ok 且 PNG 可解码（{width}x{height}）")

    if len(frames) != len(at_ms_list):
        return frames

    # 尺寸一致才谈得上"像素不同"。
    sizes = {len(f) for f in frames.values()}
    check(len(sizes) == 1, f"各时刻缩略图尺寸一致（{len(sizes)} 种字节数）")

    # 首帧之外必须至少有一条不同；否则说明 seek 根本没生效（只判 ok 会漏）。
    others = [ms for ms in at_ms_list if ms != 0]
    for ms in others:
        if 0 in frames:
            diff = mean_abs_diff(frames[0], frames[ms])
            check(
                diff > 0.0,
                f"at_ms={ms} 与首帧像素不同（平均绝对差 {diff:.3f}）",
            )
    # 硬判据：1000 与 3000 必须不同（防止"往前/往后都返回同一张"的实现）。
    nonzero = [ms for ms in others if ms in frames]
    for i, left in enumerate(nonzero):
        for right in nonzero[i + 1 :]:
            diff = mean_abs_diff(frames[left], frames[right])
            check(
                diff > 0.0,
                f"at_ms={left} 与 at_ms={right} 像素不同（平均绝对差 {diff:.3f}）",
            )

    # 定点取帧还要**可复现**：同一个时刻再取一次必须拿到同一帧。
    # （踩过的坑：sink 用 sync=false 时解码器会"跑过头"，同一 at_ms 两次取到
    #   不同帧，悬停动效会看到画面乱跳。）
    repeat_ms = nonzero[0]
    _elapsed, reply = fetch_thumbnail(sandbox, video, repeat_ms, timeout)
    if reply.get("ok"):
        try:
            _w, _h, again = decode_thumb(reply)
            check(
                again == frames[repeat_ms],
                f"at_ms={repeat_ms} 重复请求得到同一帧（定点取帧可复现）",
            )
        except (ValueError, zlib.error) as e:
            check(False, f"at_ms={repeat_ms} 重复请求的 PNG 可解码（{e}）")
    else:
        check(False, f"at_ms={repeat_ms} 重复请求返回 ok（{error_text(reply)}）")
    return frames


def probe_images(sandbox: Sandbox, image_dir: Path, timeout: float) -> None:
    """图片回归：带 at_ms 仍 ok，且与 at_ms=0 像素一致（该参数被忽略）。"""
    print("\n[图片回归] png / jpg 带 at_ms 仍返回 ok 且忽略该参数")
    image_dir.mkdir(parents=True, exist_ok=True)

    png_path = image_dir / "probe-hover.png"
    # 左右两半不同色：既能验证尺寸，也能让"误当成视频去 seek"这种实现露馅。
    w, h = 64, 36
    pixels = bytearray()
    for _y in range(h):
        for x in range(w):
            pixels += bytes((220, 40, 40, 255)) if x < w // 2 else bytes((40, 120, 220, 255))
    png_path.write_bytes(png_encode_rgba(w, h, bytes(pixels)))

    jpg_path = image_dir / "probe-hover.jpg"
    jpg_path.write_bytes(base64.b64decode(JPEG_FIXTURE_B64))

    for path in (png_path, jpg_path):
        base: bytes | None = None
        ok_all = True
        for at_ms in (0, 2500):
            elapsed, reply = fetch_thumbnail(sandbox, path, at_ms, timeout)
            if not reply.get("ok"):
                check(
                    False,
                    f"{path.suffix} at_ms={at_ms} 返回 ok（{elapsed:.2f}s，{error_text(reply)}）",
                )
                ok_all = False
                continue
            try:
                _w, _h, frame = decode_thumb(reply)
            except (ValueError, zlib.error) as e:
                check(False, f"{path.suffix} at_ms={at_ms} 的 PNG 可解码（{e}）")
                ok_all = False
                continue
            if base is None:
                base = frame
                check(True, f"{path.suffix} at_ms={at_ms} 返回 ok 且 PNG 可解码")
            else:
                same = frame == base
                check(
                    same,
                    f"{path.suffix} at_ms={at_ms} 与 at_ms=0 像素一致（图片忽略 at_ms）",
                )
        if not ok_all:
            continue
        # 尺寸也要对：64x36 的图不该被当成视频去解码。
        if path == png_path and base is not None:
            check(len(base) > 0, f"{path.suffix} 至少解出一帧像素（{len(base)} 字节）")


# ---------------------------------------------------------------------------
# 入口
# ---------------------------------------------------------------------------


def parse_at_ms(raw: str) -> list[int]:
    values: list[int] = []
    for part in raw.split(","):
        part = part.strip()
        if not part:
            continue
        try:
            value = int(part)
        except ValueError as e:
            raise argparse.ArgumentTypeError(f"at-ms 必须是整数: {part!r}") from e
        if value < 0:
            raise argparse.ArgumentTypeError(f"at-ms 不能为负: {value}")
        values.append(value)
    if 0 not in values:
        values.insert(0, 0)
    if len({v for v in values if v != 0}) < 2:
        raise argparse.ArgumentTypeError("至少需要两个非零时刻，才能证明 seek 真的生效")
    return values


def pick_video(media: Path, want: str | None) -> Path:
    if media.is_file():
        return media
    candidates = sorted(
        p for p in media.iterdir() if p.is_file() and p.suffix.lower() in VIDEO_EXTENSIONS
    )
    if not candidates:
        raise ProbeError(f"{media} 里没有视频文件（{'/'.join(VIDEO_EXTENSIONS)}）")
    if want:
        for p in candidates:
            if want in p.name:
                return p
        raise ProbeError(f"{media} 里没有匹配 {want!r} 的视频：{[p.name for p in candidates]}")
    # 默认优先 1080p30 的"正常"素材：seek 判据与分辨率无关，但小文件更快。
    for token in ("1080p30", "1080p", "720p"):
        for p in candidates:
            if token in p.name:
                return p
    return candidates[0]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="get_thumbnail.at_ms 定点取帧端到端探针（沙箱 daemon + 原始 socket）",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )
    parser.add_argument(
        "--media",
        required=True,
        help="素材目录（或单个视频文件）；目录里第一个 / --video 匹配的视频用于取帧",
    )
    parser.add_argument("--video", help="按子串挑视频（默认取名字里带 1080p30 的那个）")
    parser.add_argument(
        "--at-ms",
        type=parse_at_ms,
        default=list(DEFAULT_AT_MS),
        help=f"逗号分隔的时刻（毫秒），默认 {','.join(str(v) for v in DEFAULT_AT_MS)}",
    )
    parser.add_argument("--daemon", help="liuguang 二进制（默认 $LIUGUANG 或仓库里的构建）")
    parser.add_argument(
        "--sandbox",
        default=".work/e2e/thumb-at-ms",
        help="沙箱目录（config/socket/state/日志，默认 .work/e2e/thumb-at-ms）",
    )
    parser.add_argument("--timeout", type=float, default=90.0, help="单次请求超时秒数（默认 90）")
    parser.add_argument("--keep", action="store_true", help="保留沙箱目录（默认跑完清理）")
    args = parser.parse_args(argv)

    media = Path(args.media).expanduser().resolve()
    if not media.exists():
        print(f"素材不存在: {media}", file=sys.stderr)
        return 2
    video = pick_video(media, args.video)
    daemon = resolve_daemon(args.daemon)
    sandbox_dir = Path(args.sandbox).expanduser().resolve()
    shutil.rmtree(sandbox_dir, ignore_errors=True)
    sandbox_dir.mkdir(parents=True, exist_ok=True)
    image_dir = sandbox_dir / "images"

    print("== get_thumbnail.at_ms 定点取帧探针 ==")
    info(f"daemon  : {daemon}")
    info(f"素材    : {media}")
    info(f"视频    : {video.name}")
    info(f"时刻(ms): {args.at_ms}")
    info(f"目标尺寸: {THUMB_W}x{THUMB_H}")
    info(f"沙箱    : {sandbox_dir}")

    sandbox = Sandbox(sandbox_dir, daemon, [media if media.is_dir() else media.parent, sandbox_dir])
    try:
        try:
            sandbox.start()
        except ProbeError as e:
            print(f"\n沙箱 daemon 起不来：{e}", file=sys.stderr)
            return 1
        info(f"沙箱 daemon 就绪（backend=mock，socket={sandbox.socket}）")

        missing = detect_missing_gstreamer(sandbox, video, args.timeout)
        if missing is not None:
            # 构建没编入 gstreamer：视频取帧本来就不可用，此时判据变成"文案必须
            # 点明缺哪个 feature，且 daemon 不 panic"（验收里的第 3 条）。
            print("\n[构建能力] 该 liuguang 未编入 gstreamer，跳过取帧判据")
            check(True, f"视频定点取帧给出明确原因（{missing}）")
            check("--features gstreamer" in missing, "错误文案点明需要 --features gstreamer")
            check(sandbox.alive(), "缺 feature 时 daemon 不崩溃（不 panic）")
            verdict_skip = True
        else:
            verdict_skip = False
            probe_video(sandbox, video, args.at_ms, args.timeout)
            probe_images(sandbox, image_dir, args.timeout)

            if not sandbox.alive():
                check(False, "取帧期间 daemon 没有崩溃")
    finally:
        sandbox.stop()
        # 日志尾巴要在删沙箱**之前**抓下来（失败时它就是唯一的现场）。
        log_tail = sandbox.log_tail()
        if args.keep:
            info(f"沙箱已保留：{sandbox_dir}")
        else:
            shutil.rmtree(sandbox_dir, ignore_errors=True)

    print()
    if FAILS:
        print(f"判定：失败 {len(FAILS)} 项")
        for f in FAILS:
            print(" -", f)
        print("\ndaemon 日志尾巴：")
        print(log_tail)
        return 1
    if verdict_skip:
        print("判定：构建未编入 gstreamer —— 已按“错误文案明确 + 不 panic”判据通过")
        print("     （要用真判据请换带 --features vaapi/gstreamer 的构建：--daemon <path>）")
        return 0
    print("判定：get_thumbnail.at_ms 定点取帧全部通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
