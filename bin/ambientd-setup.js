#!/usr/bin/env node
'use strict';
// AmbientD 显式安装器：装 systemd 单元 + 建用户/组（sysusers）+ SELinux 标签（restorecon/install）。
// **与 npm postinstall 分离**：npm i 不需要 root；装服务由本命令显式执行（需要 root）。
const { spawnSync } = require('node:child_process');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const PKG_ROOT = path.join(__dirname, '..');
const VENDOR = path.join(PKG_ROOT, 'vendor');
const TEMPLATE = path.join(PKG_ROOT, 'packaging', 'npm', 'ambientd.service.template');
const CONFIG_TEMPLATE = path.join(PKG_ROOT, 'packaging', 'npm', 'config.toml.template');
const SYSUSERS = path.join(PKG_ROOT, 'packaging', 'ambientd.sysusers');
const PKG = JSON.parse(fs.readFileSync(path.join(PKG_ROOT, 'package.json'), 'utf8'));

// ---------- 参数 ----------
const argv = process.argv.slice(2);
function opt(name, def) {
  const i = argv.indexOf(name);
  if (i < 0) return def;
  const v = argv[i + 1];
  if (v === undefined || v.startsWith('--')) die(`${name} 缺少取值`);
  return v;
}
const has = (name) => argv.includes(name);
function die(msg, code) { process.stderr.write(`[ambientd-setup] ${msg}\n`); process.exit(code === undefined ? 1 : code); }
function note(msg) { process.stdout.write(`${msg}\n`); }
function warn(msg) { process.stderr.write(`[ambientd-setup] 警告：${msg}\n`); }

if (has('--help') || has('-h')) {
  note(`用法：ambientd-setup [选项]

  --unit-name <n>    单元名（默认 <slug>.service，slug 见 --instance）
  --instance <n>     实例名：路径与单元名加后缀（默认无），用于与现有部署并存
  --bin-dir <d>      二进制安装目录（默认 /usr/local/bin）
  --bin-mode <m>     auto|plain|versioned（默认 auto：目标被占用则用版本化文件名）
  --config <p>       daemon 配置路径（默认 /etc/<slug>/config.toml）
  --socket <p>       IPC socket（默认 /run/<slug>/control.sock）
  --state <p>        state.json（默认 /var/lib/<slug>/state.json）
  --media-dir <p>    生成配置时的媒体目录（默认 /var/lib/<slug>/media）
  --user <u>         需要控制权限的普通用户（默认 SUDO_USER/当前用户），用于检查组
  --force            允许覆盖已存在的单元/二进制/配置
  --dry-run          只打印计划，不做任何修改（不需要 root）
  --no-sysusers      跳过 systemd-sysusers
  --no-restorecon    跳过 restorecon（不推荐：SELinux 下可能 203/EXEC）
  --no-config        不生成配置模板（沿用已有配置）
  --no-daemon-reload 跳过 systemctl daemon-reload
`);
  process.exit(0);
}

const DRY = has('--dry-run');
const FORCE = has('--force');
const instance = opt('--instance', '');
const slug = instance ? `ambientd-${instance}` : 'ambientd';
const unitName = opt('--unit-name', `${slug}.service`);
const binDir = opt('--bin-dir', '/usr/local/bin');
const binMode = opt('--bin-mode', 'auto');
const configPath = opt('--config', `/etc/${slug}/config.toml`);
const runtimeDir = `/run/${slug}`;
const socketPath = opt('--socket', `${runtimeDir}/control.sock`);
const stateDir = `/var/lib/${slug}`;
const statePath = opt('--state', `${stateDir}/state.json`);
const mediaDir = opt('--media-dir', `${stateDir}/media`);
const invokingUser = opt('--user', process.env.SUDO_USER || os.userInfo().username);
const unitDir = '/etc/systemd/system';
const unitPath = path.join(unitDir, unitName);

const plan = [];
const doIt = (desc, fn) => { plan.push(desc); if (!DRY) fn(); };

// ---------- 前置检查 ----------
if (!DRY && process.getuid && process.getuid() !== 0) {
  die(`需要 root 才能安装 systemd 单元与用户/组。\n` +
      `      请以 root 重跑：sudo ambientd-setup ${argv.join(' ')}\n` +
      `      或先看计划（不需要 root）：ambientd-setup --dry-run ${argv.filter((a) => a !== '--dry-run').join(' ')}`);
}
if (!fs.existsSync(path.join(VENDOR, 'ambientd'))) die(`包内缺少 ${path.join(VENDOR, 'ambientd')}——安装被裁剪了？`);
if (!fs.existsSync(TEMPLATE)) die(`包内缺少单元模板：${TEMPLATE}`);
if (fs.existsSync(unitPath) && !FORCE) {
  die(`单元已存在：${unitPath}\n` +
      `      为避免静默覆盖正在使用的部署，我不会替换它。\n` +
      `      · 想并存：加 --instance <名字>（例如 --instance test）\n` +
      `      · 确实要替换：加 --force（会先备份为 ${unitPath}.bak-<时间戳>）`);
}
if (fs.existsSync(path.join('/usr/lib/systemd/system', unitName))) {
  warn(`/usr/lib/systemd/system/${unitName} 也存在（RPM 地盘）；本次会写入 ${unitPath}（管理员覆盖层），这符合预期。`);
}

function run(cmd, args, opts) {
  const r = spawnSync(cmd, args, { encoding: 'utf8', ...opts });
  if (r.error) return { ok: false, out: '', err: String(r.error.message) };
  return { ok: r.status === 0, out: r.stdout || '', err: r.stderr || '', status: r.status };
}
const sha256 = (p) => crypto.createHash('sha256').update(fs.readFileSync(p)).digest('hex');

// ---------- 1) 用户/组（Fedora 原生 sysusers）----------
if (has('--no-sysusers')) {
  note('· 跳过 systemd-sysusers（--no-sysusers）');
} else if (fs.existsSync(SYSUSERS)) {
  doIt(`systemd-sysusers ${SYSUSERS}`, () => {
    const r = run('systemd-sysusers', [SYSUSERS]);
    if (!r.ok) warn(`systemd-sysusers 失败：${r.err.trim() || r.status}`);
    for (const [what, cmd, args] of [['用户 ambient', 'getent', ['passwd', 'ambient']], ['组 ambientd-ctl', 'getent', ['group', 'ambientd-ctl']]]) {
      const q = run(cmd, args);
      note(`  ${q.ok ? '✓' : '✗'} ${what}${q.ok ? '' : ' 缺失'}`);
    }
  });
} else {
  warn(`未找到 ${SYSUSERS}（跳过用户/组创建）`);
}

// ---------- 2) 二进制（install + restorecon；不用 mv）----------
const installedBinaries = {};
function installBinary(name) {
  const src = path.join(VENDOR, name);
  const plain = path.join(binDir, name);
  const versioned = path.join(binDir, `${name}-${PKG.version}`);
  let dst = plain;
  if (fs.existsSync(plain)) {
    const same = sha256(plain) === sha256(src);
    if (same) { installedBinaries[name] = plain; note(`· ${plain} 已是最新（sha256 相同，跳过）`); return; }
    if (binMode === 'versioned' || (binMode === 'auto' && !FORCE)) {
      dst = versioned;
      note(`· ${plain} 已存在且内容不同（现有 sha256 ${sha256(plain).slice(0, 16)}）⇒ 保留它，改用 ${dst}`);
    }
  }
  doIt(`install -m 0755 ${src} ${dst}`, () => {
    const r = run('install', ['-m', '0755', src, dst]);
    if (!r.ok) die(`install 失败：${r.err.trim() || r.status}`);
  });
  if (!has('--no-restorecon')) {
    doIt(`restorecon ${dst}`, () => {
      const which = run('sh', ['-c', 'command -v restorecon']);
      if (!which.ok) { warn('系统没有 restorecon（SELinux 未启用？）；跳过标签修复'); return; }
      const r = run('restorecon', ['-v', dst]);
      if (!r.ok) warn(`restorecon 失败：${(r.err || r.out).trim()}`);
      const z = run('ls', ['-Z', dst]);
      const line = (z.out || '').trim();
      const okLabel = /\bbin_t\b/.test(line);
      note(`  SELinux 标签：${line || '(无法读取)'}`);
      if (!okLabel) warn(`标签不是 bin_t（systemd 可能 203/EXEC）：请检查 SELinux 上下文或手工执行 restorecon ${dst}`);
    });
  } else {
    warn('跳过 restorecon（--no-restorecon）——SELinux enforcing 下可能 203/EXEC');
  }
  installedBinaries[name] = dst;
}
installBinary('ambientd');
installBinary('ambientctl');

// ---------- 3) 配置模板（不存在才写）----------
function ensureDir(d, mode) { doIt(`mkdir -p ${d}（mode ${mode}）`, () => { fs.mkdirSync(d, { recursive: true, mode: parseInt(mode, 8) }); }); }
function chownAmbient(p) {
  doIt(`chown ambient:ambientd-ctl ${p}`, () => {
    const r = run('chown', ['ambient:ambientd-ctl', p]);
    if (!r.ok) warn(`chown 失败（用户/组可能未创建）：${(r.err || '').trim()}`);
  });
}
if (!has('--no-config')) {
  if (fs.existsSync(configPath)) {
    note(`· 保留现有配置：${configPath}`);
  } else {
    ensureDir(path.dirname(configPath), '0755');
    ensureDir(mediaDir, '0755');
    chownAmbient(mediaDir);
    doIt(`写配置模板 ${configPath}`, () => {
      const tpl = fs.readFileSync(CONFIG_TEMPLATE, 'utf8')
        .replaceAll('@MEDIA_DIR@', mediaDir)
        .replaceAll('@SOCKET@', socketPath)
        .replaceAll('@STATE@', statePath);
      fs.writeFileSync(configPath, tpl, { mode: 0o644 });
    });
  }
} else {
  note('· 跳过配置生成（--no-config）');
}

// ---------- 4) systemd 单元 ----------
doIt(`写单元 ${unitPath}`, () => {
  if (fs.existsSync(unitPath) && FORCE) {
    const bak = `${unitPath}.bak-${Date.now()}`;
    fs.copyFileSync(unitPath, bak);
    note(`  已备份旧单元 → ${bak}`);
  }
  const directives =
    `RuntimeDirectory=${slug}\nRuntimeDirectoryMode=0750\n` +
    `StateDirectory=${slug}\nStateDirectoryMode=0700\nConfigurationDirectory=${slug}`;
  const unit = fs.readFileSync(TEMPLATE, 'utf8')
    .replaceAll('@INSTANCE_LABEL@', instance ? `instance ${instance}` : 'default instance')
    .replaceAll('@EXEC@', installedBinaries.ambientd || path.join(binDir, 'ambientd'))
    .replaceAll('@CONFIG@', configPath)
    .replaceAll('@SOCKET@', socketPath)
    .replaceAll('@STATE@', statePath)
    .replaceAll('@DIRECTIVES@', directives);
  fs.mkdirSync(unitDir, { recursive: true });
  fs.writeFileSync(unitPath, unit, { mode: 0o644 });
});
if (!has('--no-daemon-reload')) {
  doIt('systemctl daemon-reload', () => {
    const r = run('systemctl', ['daemon-reload']);
    if (!r.ok) warn(`daemon-reload 失败：${(r.err || '').trim()}`);
  });
}

// ---------- 5) 权限自检（组/DRM）----------
const groupsOf = (u) => { const r = run('id', ['-nG', u]); return r.ok ? r.out.trim().split(/\s+/) : []; };
doIt('检查组成员与 DRM 权限', () => {
  const g = groupsOf(invokingUser);
  if (g.includes('ambientd-ctl')) note(`  ✓ 用户 ${invokingUser} 在 ambientd-ctl 组（可访问控制 socket）`);
  else warn(`用户 ${invokingUser} 不在 ambientd-ctl 组 ⇒ TUI/ambientctl 连不上 socket（0660）。修复：sudo usermod -aG ambientd-ctl ${invokingUser}（需重新登录）`);
  const ag = groupsOf('ambient');
  if (ag.length === 0) warn('用户 ambient 不存在（sysusers 未生效？）');
  else if (ag.includes('video')) note('  ✓ 用户 ambient 在 video 组（可打开 /dev/dri/card*）');
  else warn('用户 ambient 不在 video 组 ⇒ 可能拿不到 DRM 设备。修复：sudo usermod -aG video ambient');
});

// ---------- 6) 输出计划 / 后续步骤 ----------
note('');
note(DRY ? '【dry-run】以下是将要执行的步骤（未做任何修改）：' : '【已完成】');
for (const p of plan) note(`  · ${p}`);
note('');
note('后续步骤：');
note(`  sudo systemctl enable --now ${unitName}`);
note(`  systemctl is-active ${unitName}`);
note(`  ambientctl --socket ${socketPath} status`);
note('');
note(`说明：二进制 ${installedBinaries.ambientd || ''} / ${installedBinaries.ambientctl || ''}`);
note(`      unit ${unitPath}；配置 ${has('--no-config') ? '(未生成)' : configPath}`);
note('      卸载：systemctl disable --now ' + unitName + ' && npm uninstall -g ambientd');
note('      （npm uninstall 不会删 unit/用户/组/配置，详见 packaging/npm/README.md）');
