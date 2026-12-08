#!/usr/bin/env bash
# 从源码产出本地 npm tarball（Zig 0.17.1，不入库构建产物）。
#
# 用法：
#   scripts/npm-pack.sh            构建（缺 vendor/ 或 BUILD-INFO 时）→ npm pack
#   scripts/npm-pack.sh --dry-run  只看 tarball 清单
#   scripts/npm-pack.sh --rebuild  强制重新构建二进制与 BUILD-INFO
#   scripts/npm-pack.sh --verify   不打包，只校验 vendor/ 与 BUILD-INFO/package.json 一致
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
MODE=${1:-pack}

export npm_config_cache="$ROOT/.audit/verify/t60-npm/cache"
export npm_config_logs_dir="$ROOT/.audit/verify/t60-npm/logs"
export npm_config_update_notifier=false
mkdir -p "$npm_config_cache" "$npm_config_logs_dir"

run_zig() {
  if [ -x "$ROOT/dev.sh" ]; then
    "$ROOT/dev.sh" zig "$@"
  else
    zig "$@"
  fi
}

pkg_version() {
  if [ -f package.json ] && command -v node >/dev/null 2>&1; then
    node -p "require('./package.json').version"
  else
    sed -n 's/.*\.version = "\([^"]*\)".*/\1/p' build.zig.zon | head -1
  fi
}

gen_build_info() {
  local commit short dirty built sa sc ba bc ver
  commit=$(git rev-parse HEAD 2>/dev/null || echo unknown)
  short=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
  dirty=$(git status --porcelain 2>/dev/null | wc -l)
  built=$(date -Is)
  ver=$(pkg_version)
  sa=$(sha256sum vendor/liuguang | cut -d' ' -f1);  ba=$(stat -c%s vendor/liuguang)
  sc=$(sha256sum vendor/liuguangctl | cut -d' ' -f1); bc=$(stat -c%s vendor/liuguangctl)
  cat > BUILD-INFO <<EOF
package: liuguang@$ver
platform: linux-x64 (glibc；仅此平台有预编译二进制)
commit: $commit
commitShort: $short
repoDirtyFiles: $dirty   # 构建时工作树未提交文件数（仅记录，不阻断）
builtAt: $built
buildCommand: zig build -Doptimize=ReleaseFast -Dgui=false
vendor/liuguang     sha256=$sa  bytes=$ba
vendor/liuguangctl   sha256=$sc  bytes=$bc
EOF
}

sync_pkg_json() {
  [ -f package.json ] || return 0
  node -e '
    const fs=require("fs");const t=fs.readFileSync("BUILD-INFO","utf8");
    const g=(k)=>{const m=t.match(new RegExp("^"+k+": (.*)$","m"));return m?m[1]:null;};
    const pick=(p)=>{const m=t.match(new RegExp("^"+p+"\\s+sha256=([0-9a-f]+)\\s+bytes=(\\d+)$","m"));return m?{sha256:m[1],bytes:+m[2]}:null;};
    const a=pick("vendor/liuguang"), c=pick("vendor/liuguangctl");
    const pkg=JSON.parse(fs.readFileSync("package.json","utf8"));
    pkg.liuguangBuild={commit:g("commit"),commitShort:g("commitShort"),builtAt:g("builtAt"),
      platform:"linux-x64",toolchain:"zig-0.17.1",buildCommand:g("buildCommand"),
      binaries:{liuguang:a&&a.sha256,liuguangctl:c&&c.sha256},
      sizes:{liuguang:a&&a.bytes,liuguangctl:c&&c.bytes},
      note:"预编译二进制来自本仓库该 commit 的 Zig ReleaseFast 构建；只支持 Linux x86_64。sha256 亦见 BUILD-INFO。"};
    fs.writeFileSync("package.json",JSON.stringify(pkg,null,2)+"\n");
  '
}

need_build=0
[ -x vendor/liuguang ] && [ -x vendor/liuguangctl ] && [ -f BUILD-INFO ] || need_build=1
[ "$MODE" = "--rebuild" ] && need_build=1

if [ "$need_build" = 1 ]; then
  echo "[npm-pack] 缺少构建产物 ⇒ 从源码构建（zig build -Doptimize=ReleaseFast -Dgui=false）"
  run_zig build -Doptimize=ReleaseFast -Dgui=false
  mkdir -p vendor
  install -m 0755 zig-out/bin/liuguang    vendor/liuguang
  install -m 0755 zig-out/bin/liuguangctl vendor/liuguangctl
  gen_build_info
  sync_pkg_json
fi

if [ "$MODE" = "--verify" ]; then
  node -e '
    const fs=require("fs"),crypto=require("crypto");
    const sha=(p)=>crypto.createHash("sha256").update(fs.readFileSync(p)).digest("hex");
    const t=fs.readFileSync("BUILD-INFO","utf8");
    const pick=(p)=>{const m=t.match(new RegExp("^"+p+"\\s+sha256=([0-9a-f]+)","m"));return m&&m[1];};
    const pkg=fs.existsSync("package.json")?JSON.parse(fs.readFileSync("package.json","utf8")):null;
    const rows=[["vendor/liuguang",pick("vendor/liuguang"),pkg&&pkg.liuguangBuild&&pkg.liuguangBuild.binaries&&pkg.liuguangBuild.binaries.liuguang],
                ["vendor/liuguangctl",pick("vendor/liuguangctl"),pkg&&pkg.liuguangBuild&&pkg.liuguangBuild.binaries&&pkg.liuguangBuild.binaries.liuguangctl]];
    let bad=0;
    for(const [p,a,b] of rows){
      const real=sha(p);
      const ok = a===real && (!pkg || b===real);
      if(!ok) bad++;
      console.log(`${ok?"✓":"✗"} ${p}  磁盘=${real.slice(0,16)}…  BUILD-INFO=${String(a).slice(0,16)}…`);
    }
    process.exit(bad?1:0);
  '
  echo "[npm-pack] --verify 通过（vendor 与 BUILD-INFO 一致）"
  exit 0
fi

if [ ! -f package.json ]; then
  STAGE="$ROOT/.audit/verify/t60-npm/stage"
  rm -rf "$STAGE"
  mkdir -p "$STAGE/vendor" "$STAGE/packaging/npm"
  install -m 0755 vendor/liuguang    "$STAGE/vendor/liuguang"
  install -m 0755 vendor/liuguangctl "$STAGE/vendor/liuguangctl"
  cp -a BUILD-INFO LICENSE README.md "$STAGE/"
  cp -a packaging/npm/. "$STAGE/packaging/npm/"
  ver="$(pkg_version)"
  cat > "$STAGE/package.json" <<EOF
{
  "name": "liuguang",
  "version": "${ver:-0.4.1}",
  "description": "Zero-copy Linux live wallpaper daemon (Wayland / DRM-KMS)",
  "license": "MIT",
  "os": ["linux"],
  "cpu": ["x64"],
  "files": ["vendor/", "BUILD-INFO", "packaging/npm/", "LICENSE", "README.md"]
}
EOF
  (
    cd "$STAGE"
    if [ "$MODE" = "--dry-run" ]; then
      npm pack --dry-run 2>&1 | tail -20
    else
      tgz="$(npm pack --loglevel=error | tail -1)"
      mv -f "$STAGE/$tgz" "$ROOT/$tgz"
    fi
  )
  if [ "$MODE" != "--dry-run" ]; then
    ls -l "$ROOT"/*.tgz | tail -1
    sha256sum "$ROOT"/*.tgz | tail -1
  fi
  exit 0
fi

if [ "$MODE" = "--dry-run" ]; then
  npm pack --dry-run 2>&1 | tail -20
else
  npm pack --loglevel=error 2>&1 | tail -3
  ls -l ./*.tgz | tail -1
  sha256sum ./*.tgz | tail -1
fi
