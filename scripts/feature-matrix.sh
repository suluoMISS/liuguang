#!/usr/bin/env bash
# Liuguang 目标组合构建矩阵（Zig 0.17.1）
#
# 验证各独立发行构型都能单独编译与通过单元测试：
#   1. ctl-only（最小客户端 / 服务器 SSH 管理端，仅依赖 libc）
#   2. daemon-only（无头 DRM-KMS / Wayland 守护进程，不拉 GUI 依赖）
#   3. gui-only（ZUI / Vulkan 1.3 控制面板）
#   4. ReleaseFast 全量集成构建
#
# 用法：scripts/feature-matrix.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

run_zig() {
  if [ -x "$ROOT/dev.sh" ]; then
    "$ROOT/dev.sh" zig "$@"
  else
    zig "$@"
  fi
}

echo "──────────────────────────────────────────────────────────────"
echo "[矩阵 1/4] ctl-only（-Ddaemon=false -Dgui=false test）"
run_zig build -Ddaemon=false -Dgui=false test

echo "──────────────────────────────────────────────────────────────"
echo "[矩阵 2/4] daemon-only（-Dctl=false -Dgui=false test）"
run_zig build -Dctl=false -Dgui=false test

echo "──────────────────────────────────────────────────────────────"
echo "[矩阵 3/4] gui-only（-Ddaemon=false -Dctl=false test）"
run_zig build -Ddaemon=false -Dctl=false test

echo "──────────────────────────────────────────────────────────────"
echo "[矩阵 4/4] ReleaseFast 全量构建（daemon + ctl + gui）"
run_zig build -Doptimize=ReleaseFast

echo "──────────────────────────────────────────────────────────────"
echo "✅ 构建矩阵全绿（ctl / daemon / gui 独立构建与 ReleaseFast 全量构建均通过）"
