#!/usr/bin/env node
'use strict';
// AmbientD 薄包装：平台检查 + 友好报错 + 透明转发参数与退出码。
// 真正的可执行文件在包内 vendor/ 下（Linux x86_64 预编译）。
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const NAME = 'ambientctl';
const EXE = path.join(__dirname, '..', 'vendor', NAME);

function die(msg, code) {
  process.stderr.write(`[${NAME}] ${msg}\n`);
  process.exit(code === undefined ? 1 : code);
}

if (process.platform !== 'linux' || process.arch !== 'x64') {
  die(
    `本包只提供 Linux x86_64 的预编译二进制（当前检测到 ${process.platform}/${process.arch}）。\n` +
    `      请从源码构建：CARGO_HOME=<...> cargo build --release -p ambientd --features ambientd/gstreamer`
  );
}
if (!fs.existsSync(EXE)) {
  die(`包内缺少二进制：${EXE}\n      可能是打包时 files 白名单遗漏，或安装被裁剪（--ignore-scripts/--no-optional）。`);
}
try {
  fs.accessSync(EXE, fs.constants.X_OK);
} catch {
  die(`二进制没有可执行位：${EXE}\n      修复：chmod +x "${EXE}"（或重装本包）。`);
}

const child = spawn(EXE, process.argv.slice(2), { stdio: 'inherit' });
for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
  process.on(sig, () => { try { child.kill(sig); } catch { /* 已退出 */ } });
}
child.on('error', (e) => die(`无法执行 ${EXE}：${e.message}`));
child.on('exit', (code, signal) => {
  if (signal) { process.kill(process.pid, signal); return; }
  process.exit(code === null ? 1 : code);
});
