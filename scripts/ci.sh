#!/usr/bin/env bash
# Liuguang 回归门禁（Zig 0.17.1）：静态检查 + 单元测试 + 目标组合构建矩阵。
#
# **判定标准**：只有同时打印出
#     ✅ [阶段] 零拷贝静态检查与单元测试全绿
#     ✅ [阶段] 矩阵阶段完成
# 才算通过。
#
# 用法：scripts/ci.sh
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

echo "══════════════════════════════════════════════════════════════"
echo "阶段 A：零拷贝 AST 检查、格式检查与全模块单元测试（zig build check）"
echo "══════════════════════════════════════════════════════════════"

echo "==> zig build check"
run_zig build check

echo "✅ [阶段] 零拷贝静态检查与单元测试全绿"

echo
echo "══════════════════════════════════════════════════════════════"
echo "阶段 B：目标组合构建矩阵（ctl / daemon / gui / ReleaseFast）"
echo "══════════════════════════════════════════════════════════════"
bash "$ROOT/scripts/feature-matrix.sh"

echo
echo "✅ [阶段] 矩阵阶段完成"
echo "✅ 门禁通过：静态检查、单元测试与目标组合构建矩阵全绿"
