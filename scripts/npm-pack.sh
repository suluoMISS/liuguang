#!/usr/bin/env bash
# 从源码产出本地 npm tarball（不入库构建产物）。
#
# 用法：
#   scripts/npm-pack.sh            构建（缺 vendor/ 或 BUILD-INFO 时）→ npm pack
#   scripts/npm-pack.sh --dry-run  只看 tarball 清单
#   scripts/npm-pack.sh --rebuild  强制重新构建二进制与 BUILD-INFO
#   scripts/npm-pack.sh --verify   不打包，只校验 vendor/ 与 BUILD-INFO/package.json 一致
#
# 为什么要这个脚本：
#   * 只读 $HOME 的环境（容器/CI）里 npm 无法写 ~/.npm ⇒ 这里把 cache/logs 放到仓库内可写目录；
#   * `vendor/`（预编译二进制）、`BUILD-INFO`、`*.tgz` 是构建产物，**不入库**，由本脚本生成。
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
MODE=${1:-pack}

export npm_config_cache="$ROOT/.audit/verify/t60-npm/cache"
export npm_config_logs_dir="$ROOT/.audit/verify/t60-npm/logs"
export npm_config_update_notifier=false
mkdir -p "$npm_config_cache" "$npm_config_logs_dir"

# 与仓库约定一致：本地 cargo 复用 .cargo-home
if [ -z "${CARGO_HOME:-}" ] && [ -d "$ROOT/.cargo-home" ]; then
  export CARGO_HOME="$ROOT/.cargo-home"
fi

gen_build_info() {
  local commit short dirty built sa sc ba bc
  commit=$(git rev-parse HEAD 2>/dev/null || echo unknown)
  short=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
  dirty=$(git status --porcelain 2>/dev/null | wc -l)
  built=$(date -Is)
  sa=$(sha256sum vendor/liuguang | cut -d' ' -f1);  ba=$(stat -c%s vendor/liuguang)
  sc=$(sha256sum vendor/liuguangctl | cut -d' ' -f1); bc=$(stat -c%s vendor/liuguangctl)
  cat > BUILD-INFO <<EOF
package: liuguang@$(node -p "require('./package.json').version")
platform: linux-x64 (Fedora / glibc；仅此平台有预编译二进制)
commit: $commit
commitShort: $short
repoDirtyFiles: $dirty   # 构建时工作树未提交文件数（仅记录，不阻断）
builtAt: $built
buildCommand: CARGO_HOME=\${CARGO_HOME:-.cargo-home} cargo build --release -p liuguang -p liuguangctl --features liuguang/gstreamer
vendor/liuguang     sha256=$sa  bytes=$ba
vendor/liuguangctl   sha256=$sc  bytes=$bc
EOF
}

sync_pkg_json() {
  # 让 tarball 内的 package.json#liuguangBuild 与 BUILD-INFO 一致（可追溯）
  node -e '
    const fs=require("fs");const t=fs.readFileSync("BUILD-INFO","utf8");
    const g=(k)=>{const m=t.match(new RegExp("^"+k+": (.*)$","m"));return m?m[1]:null;};
    const pick=(p)=>{const m=t.match(new RegExp("^"+p+"\\s+sha256=([0-9a-f]+)\\s+bytes=(\\d+)$","m"));return m?{sha256:m[1],bytes:+m[2]}:null;};
    const a=pick("vendor/liuguang"), c=pick("vendor/liuguangctl");
    const pkg=JSON.parse(fs.readFileSync("package.json","utf8"));
    pkg.liuguangBuild={commit:g("commit"),commitShort:g("commitShort"),builtAt:g("builtAt"),
      platform:"linux-x64",features:["liuguang/gstreamer"],buildCommand:g("buildCommand"),
      binaries:{liuguang:a&&a.sha256,liuguangctl:c&&c.sha256},
      sizes:{liuguang:a&&a.bytes,liuguangctl:c&&c.bytes},
      note:"预编译二进制来自本仓库该 commit 的 release 构建；只支持 Linux x86_64。sha256 亦见 BUILD-INFO。"};
    fs.writeFileSync("package.json",JSON.stringify(pkg,null,2)+"\n");
  '
}

need_build=0
[ -x vendor/liuguang ] && [ -x vendor/liuguangctl ] && [ -f BUILD-INFO ] || need_build=1
[ "$MODE" = "--rebuild" ] && need_build=1

if [ "$need_build" = 1 ]; then
  echo "[npm-pack] 缺少构建产物 ⇒ 从源码构建（--release --features liuguang/gstreamer）"
  cargo build --release -p liuguang -p liuguangctl --features liuguang/gstreamer
  mkdir -p vendor
  # 用 install（不要 mv）：跨文件系统 mv 在本机曾导致文件标签/权限异常
  install -m 0755 target/release/liuguang  vendor/liuguang
  install -m 0755 target/release/liuguangctl vendor/liuguangctl
  gen_build_info
  sync_pkg_json
fi

if [ "$MODE" = "--verify" ]; then
  node -e '
    const fs=require("fs"),crypto=require("crypto");
    const sha=(p)=>crypto.createHash("sha256").update(fs.readFileSync(p)).digest("hex");
    const t=fs.readFileSync("BUILD-INFO","utf8");
    const pick=(p)=>{const m=t.match(new RegExp("^"+p+"\\s+sha256=([0-9a-f]+)","m"));return m&&m[1];};
    const pkg=JSON.parse(fs.readFileSync("package.json","utf8"));
    const rows=[["vendor/liuguang",pick("vendor/liuguang"),pkg.liuguangBuild.binaries.liuguang],
                ["vendor/liuguangctl",pick("vendor/liuguangctl"),pkg.liuguangBuild.binaries.liuguangctl]];
    let bad=0;
    for(const [p,a,b] of rows){
      const real=sha(p);
      const ok = a===real && b===real;
      if(!ok) bad++;
      console.log(`${ok?"✓":"✗"} ${p}  磁盘=${real.slice(0,16)}…  BUILD-INFO=${String(a).slice(0,16)}…  package.json=${String(b).slice(0,16)}…`);
    }
    console.log(`platform=${pkg.liuguangBuild.platform} commit=${pkg.liuguangBuild.commitShort} builtAt=${pkg.liuguangBuild.builtAt}`);
    process.exit(bad?1:0);
  '
  echo "[npm-pack] --verify 通过（vendor 与 BUILD-INFO/package.json 一致）"
  exit 0
fi

if [ "$MODE" = "--dry-run" ]; then
  npm pack --dry-run 2>&1 | tail -20
else
  npm pack --loglevel=error 2>&1 | tail -3
  ls -l ./*.tgz | tail -1
  sha256sum ./*.tgz | tail -1
fi
