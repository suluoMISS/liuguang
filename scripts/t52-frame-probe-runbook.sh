#!/bin/bash
# t52 真机判据（机器离线时未执行 ⇒ **UNVERIFIED**）
#
# 目的：区分"缓冲内容错"与"显示读取错"。
# 用法（机器回来后）：
#   1) 起一个实例播放同一素材，分别在 直通臂 / CPU 臂 抓取每帧摘要：
#        LIUGUANG_FRAME_PROBE_DIR=/tmp/probe-dmabuf liuguang --config ... --backend drm
#        LIUGUANG_VIDEO_DMABUF=off LIUGUANG_FRAME_PROBE_DIR=/tmp/probe-cpu liuguang ...
#   2) 比对同一 pts 的 CRC：
set -euo pipefail
DMABUF_DIR=${1:?直通臂 dump 目录}
CPU_DIR=${2:?CPU 臂 dump 目录}
python3 - "$DMABUF_DIR" "$CPU_DIR" <<'PY'
import sys, pathlib
d = pathlib.Path(sys.argv[1]); c = pathlib.Path(sys.argv[2])
def load(p):
    out = {}
    for f in sorted(p.glob("*.crc")):
        pts, crc, top, bot = f.read_text().split()
        out[int(pts)] = (int(crc), int(top), int(bot))
    return out
D, C = load(d), load(c)
common = sorted(set(D) & set(C))
print(f"共同 pts = {len(common)}（直通 {len(D)} / CPU {len(C)}）")
same = sum(1 for p in common if D[p][0] == C[p][0])
print(f"同 pts CRC 相同 = {same}/{len(common)}")
print("判据：")
print("  * 同 pts CRC 全同 ⇒ **缓冲内容正确**；若画面仍重影 ⇒ **显示读取**（tiling/modifier 解释）")
print("  * 同 pts CRC 不同 ⇒ **缓冲内容错**（转换/格式），与显示读取无关")
diff = [p for p in common if D[p][0] != C[p][0]]
if diff:
    p = diff[0]
    print(f"  首个不同 pts={p}: dmabuf={D[p][0]:#x} cpu={C[p][0]:#x}")
    print(f"    上半 dmabuf={D[p][1]:#x} cpu={C[p][1]:#x}")
    print(f"    下半 dmabuf={D[p][2]:#x} cpu={C[p][2]:#x}")
    # 上下半区来源检测：下半等于另一帧的上半 ⇒ 时序；两半都等于同一源帧 ⇒ 空间误读
    for q in common:
        if q == p: continue
        if D[p][2] == D[q][1] and D[p][1] != D[q][1]:
            print(f"    ⇒ 下半等于 pts={q} 的上半：**时序撕裂**")
            break
    else:
        for q in common:
            if q == p: continue
            if D[p][1] == D[q][1] and D[p][2] == D[q][2]:
                print(f"    ⇒ 上下半区都等于 pts={q}：**空间误读（tiling/布局）**")
                break
PY
