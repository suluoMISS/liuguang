#!/usr/bin/env python3
"""通过 /dev/uinput 注入一次无害按键，用于唤醒 DPMS 熄屏的会话（ENV-B）。

只依赖标准库。创建临时虚拟键盘 → 按一下 KEY_LEFTSHIFT → 销毁设备。
本机 /dev/uinput 对当前测试用户有 ACL rw，无需 root。

用法：
    python3 scripts/e2e/wake_input.py            # 默认 Shift
    python3 scripts/e2e/wake_input.py --times 2 --interval 2
"""

from __future__ import annotations

import argparse
import fcntl
import os
import struct
import time

KEY_LEFTSHIFT = 42
EV_SYN = 0
EV_KEY = 1

UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502

# struct input_event (64-bit): timeval(long,long) + __u16 type + __u16 code + __s32 value
# 注意：struct 标准模式下 'l' 是 4 字节，64 位 timeval 必须用 'q'（各 8 字节），否则 16 字节被内核判 EINVAL。
EVENT_FMT = "<qqHHi"
EVENT_SIZE = struct.calcsize(EVENT_FMT)  # 24


def emit(fd: int, etype: int, code: int, value: int) -> None:
    os.write(fd, struct.pack(EVENT_FMT, 0, 0, etype, code, value))


def tap_shift(times: int, interval: float) -> str:
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    try:
        fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
        fcntl.ioctl(fd, UI_SET_KEYBIT, KEY_LEFTSHIFT)
        # legacy uinput_user_dev: name[80] + input_id{4*u16} + ff_effects_max(u32) + abs*[64]*4*4
        dev = struct.pack(
            "80sHHHHI", b"liuguang-matrix-wake", 0x03, 0x1209, 0x0001, 1, 0
        ) + b"\0" * (4 * 64 * 4)
        os.write(fd, dev)
        fcntl.ioctl(fd, UI_DEV_CREATE)
        time.sleep(0.25)
        for i in range(times):
            emit(fd, EV_KEY, KEY_LEFTSHIFT, 1)
            emit(fd, EV_SYN, 0, 0)
            time.sleep(0.05)
            emit(fd, EV_KEY, KEY_LEFTSHIFT, 0)
            emit(fd, EV_SYN, 0, 0)
            if i + 1 < times:
                time.sleep(interval)
        time.sleep(0.15)
    finally:
        try:
            fcntl.ioctl(fd, UI_DEV_DESTROY)
        except OSError:
            pass
        os.close(fd)
    return f"sent {times}x KEY_LEFTSHIFT"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--times", type=int, default=1)
    ap.add_argument("--interval", type=float, default=2.0)
    args = ap.parse_args()
    print(tap_shift(max(1, args.times), args.interval))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
