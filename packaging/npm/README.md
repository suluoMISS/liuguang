> ## ⚠️ 已弃用（2026-10-20）
>
> **Liuguang 的正式交付形态是 RPM，不是 npm。**
> 见 [`packaging/RPM.md`](../RPM.md) 与 `scripts/rpm-build.sh`。
>
> 保留这份文档与 `scripts/npm-pack.sh` 仅作历史参考（当时的验证记录仍然有效：
> 安装→命令→setup→`master=y`+`VideoPlaying`→卸载全链路跑通过）。生产部署请用 RPM。

---

# Liuguang（npm 分发，Linux x86_64）

本目录是 **npm 包**的安装向资源：`liuguang.service.template` + `config.toml.template`。
它**不修改**仓库原有的 `packaging/liuguang.service`（RPM/手工部署向），只是它的副本。

## 平台限制

**只提供 Linux x86_64 预编译二进制**（`os: linux` / `cpu: x64`）。其它平台请从源码构建：

```bash
zig build -Doptimize=ReleaseFast -Dgui=false
```

## 安装（不动 systemd）

```bash
npm i -g ./liuguang-0.1.0.tgz     # 本地 tarball；得到 liuguang / liuguangctl / liuguang-setup
liuguang --help && liuguangctl --help
```

`npm i` **不需要 root**（没有 postinstall 脚本）。装服务是**显式**的第二步。

## 装服务（需要 root）

```bash
sudo liuguang-setup --dry-run          # 先看计划（不需要 root 也能跑）
sudo liuguang-setup                    # 生成 unit + 建用户/组 + SELinux 标签
sudo systemctl enable --now liuguang
liuguangctl --socket /run/liuguang/control.sock status
```

### Fedora Server / SELinux（**必须**）

从 `/tmp` 或其它位置 **`mv`** 二进制到 `/usr/local/bin` 会把 `tmp_t` 标签带过去，
systemd 启动时会报 `203/EXEC`。`liuguang-setup` 内部等价于下面三条，**已内置**：

```bash
install -m 0755 <包内 vendor/liuguang> /usr/local/bin/liuguang   # 用 install，不要 mv
restorecon /usr/local/bin/liuguang
ls -Z /usr/local/bin/liuguang                                    # 期望结尾是 bin_t
```

手工安装时请照做（`liuguangctl` 同理）。

### 用户/组

用户 `liuguang`、组 `liuguang-ctl` 由 `packaging/liuguang.sysusers` 声明（Fedora 原生方式）：

```bash
systemd-sysusers /usr/local/lib/node_modules/liuguang/packaging/liuguang.sysusers
```

**控制权限 = 你在不在 `liuguang-ctl` 组**（控制 socket 是 `liuguang:liuguang-ctl 0660`）：

```bash
sudo usermod -aG liuguang-ctl "$USER"   # 之后需重新登录
```

DRM 访问：`liuguang` 必须在 `video`/`render` 组（`/dev/dri/card*` 与 `/dev/dri/renderD*` 的属组），unit 里已加 `SupplementaryGroups=video render`。

### 实例与共存

默认 unit 名 `liuguang.service`，路径为 `/etc/liuguang/config.toml`、
`/run/liuguang/control.sock`、`/var/lib/liuguang/state.json`。

**若已存在同名 unit 或 `/usr/local/bin/liuguang`，`liuguang-setup` 不会静默覆盖**：
它会改用版本化文件名（`liuguang-<version>`）或在需要时提示你加 `--force`。
想并存一个测试实例：

```bash
sudo liuguang-setup --instance npmtest        # unit: liuguang-npmtest.service，独立 socket/state
```

### 卸载

```bash
sudo systemctl disable --now liuguang
npm uninstall -g liuguang
```

`npm uninstall` **不会**删除已生成的 unit、用户/组与配置。清理：

```bash
sudo rm -f /etc/systemd/system/liuguang.service && sudo systemctl daemon-reload
sudo rm -rf /etc/liuguang /var/lib/liuguang /run/liuguang
sudo rm -f /usr/local/bin/liuguang /usr/local/bin/liuguangctl
sudo userdel liuguang 2>/dev/null; sudo groupdel liuguang-ctl 2>/dev/null
```

## 打包（仓库内）

```bash
scripts/npm-pack.sh            # ⇒ liuguang-0.1.0.tgz（自动把 npm 缓存放到仓库内可写目录）
scripts/npm-pack.sh --dry-run  # 只看 tarball 清单
```

> 若 `$HOME` 只读（容器/CI），字面 `npm pack` 会因 `~/.npm/_cacache` EROFS 失败：npm 的 `cache` 属
> global-type 配置，项目级 `.npmrc` 里的 `cache=` **不生效**，必须用环境变量或全局 npmrc。
