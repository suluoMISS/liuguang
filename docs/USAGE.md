# 命令行使用手册（v0.4.2）

**流光（Liuguang）** 安装后包含三个纯 Zig 静态构建的核心可执行文件：
1. `liuguang` — 后台动态壁纸守护进程与配置检查工具
2. `liuguangctl` — 命令行控制工具与内置 5 页 TUI 入口
3. `liuguang-gui` — ZUI + Vulkan 1.3 桌面控制面板

---

## 1. 守护进程 `liuguang`

```text
用法:
  liuguang [--backend auto|wayland|drm|mock] [--persona auto|user|system]
           [--layer bottom|background] [--namespace NAME]
           [--lang system|zh-Hans|en-US] [--config PATH] [--socket PATH]
           [--state-file PATH] [--device DEV] [--headless]
  liuguang wayland-caps
  liuguang check-config [PATH]
  liuguang show <PATH> [--output NAME] [--layer bottom|background] [--namespace NAME]
                [--fit cover|contain|stretch|center] [--zoom N] [--offset-x N]
                [--offset-y N] [--rotation 0|90|180|270] [--brightness 0.1..1.5]
```

### 常用运维命令

```bash
# 查看当前 Wayland 合成器对 wlr-layer-shell / dma-buf / fractional-scale / foreign-toplevel 的支持度
liuguang wayland-caps

# 校验配置文件语法、字段范围与路径越界守卫
liuguang check-config ~/.config/liuguang/config.toml

# 独立 CLI 直出图片或视频到指定输出（不依赖/不冲突后台守护进程，可多实例并存）
liuguang show ~/Pictures/wallpapers/hero.png --output DP-1 --layer background --namespace hero-bg --fit cover

# 在无物理显示器的 CI 或容器中以 mock 后端启动调试
liuguang --backend mock --headless --socket /tmp/liuguang.sock
```

---

## 2. 控制端 `liuguangctl`

```text
用法:
  liuguangctl [--socket PATH] [--persona auto|user|system] [--media-dir DIR]
              [--lang system|zh-Hans|en-US] [--json] <command> [args...]
```

### 子命令一览

| 命令 | 示例 | 说明 |
|---|---|---|
| `status` | `liuguangctl status` / `liuguangctl --json status` | 查询运行态、输出、当前壁纸、帧率、丢帧、解码器及显存/策略暂停原因 |
| `outputs` | `liuguangctl outputs` | 枚举已连接的显示输出名称、连接状态与当前模式 |
| `set` | `liuguangctl set <PATH> [--output DP-1] [--fit cover] [--zoom 1.0] [--offset-x 0] [--offset-y 0] [--rotation 0] [--brightness 1.0] [--layer bottom\|background] [--pin\|--no-pin]` | 将指定图片或视频立即设为壁纸（相对路径默认参考 `[library]` / `--media-dir`） |
| `next` | `liuguangctl next [--output DP-1]` | 切换到播放列表或目录中的下一项 |
| `pin` | `liuguangctl pin [on\|off\|toggle] [--output DP-1]` | 锁定或解锁当前壁纸（锁定后暂停自动定时轮换） |
| `pause` | `liuguangctl pause [--output DP-1]` | 手动暂停播放（如长时间暂停会自动释放显存并保留全分辨率快照） |
| `resume` | `liuguangctl resume [--output DP-1]` | 恢复动态壁纸播放 |
| `layer` | `liuguangctl layer [get\|bottom\|background]` | 查询或热切换 Wayland 壁纸层（`bottom` \| `background`） |
| `transition` | `liuguangctl transition fade --duration 350 --easing ease-in-out --direction left` | 实时更新转场特效（`fade` \| `slide` \| `wipe` \| `circle` \| `random` \| `none`） |
| `reload` | `liuguangctl reload` | 热重载 `config.toml` |
| `rescan` | `liuguangctl rescan` | 通知守护进程立即后台重新扫描全量媒体库目录 |
| `lang` | `liuguangctl lang [get\|system\|zh-Hans\|en-US]` | 查看或设置 CLI / TUI / GUI / Daemon 全局语言偏好（写入 `prefs.toml`） |
| `tui` | `liuguangctl tui` / `liuguangctl tui --dump 120x36` | 打开原生 ANSI/SGR 交互控制台 |

### `status` 典型输出示例（v0.4.2 Vulkan Video 零拷贝）

```text
状态:       Playing (来源: playlist, 后端: wayland, 解码: vulkan:h264(dmabuf-xrgb))
主输出:     eDP-1 (2560x1600@165Hz)
当前媒体:   /home/user/Videos/demo.mp4
视频帧率:   60.0 fps (已呈递: 3600, 丢帧: 0, 失败: 0, 零拷贝 DMA-BUF: true)
暂停原因:   无
```

---

## 3. 图形面板 `liuguang-gui`

```bash
# 打开控制中心（默认打开媒体库页）
liuguang-gui

# 直接打开特定页面或快捷键弹窗
liuguang-gui --open-page settings
liuguang-gui --show-shortcuts

# 切换液态玻璃或合成器毛玻璃（liquid_glass 默认开启，frosted_glass 默认关闭）
liuguang-gui --no-liquid-glass
liuguang-gui --frosted-glass
```

全部图形界面命令行开关与快捷键参见 [docs/GUI.md](GUI.md)。

---

## 4. `liuguangctl` 退出码约定

| 退出码 | 含义 | 说明 |
|---|---|---|
| `0` | 成功 (`EXIT_OK`) | 命令执行成功或 `--help` / `--version` |
| `1` | 运行期错误 (`EXIT_ERROR`) | 权限拒绝、文件不可读、配置/参数校验失败、输出名未知等 |
| `2` | 命令行用法错误 (`EXIT_USAGE`) | 未知选项、缺少必需参数或参数格式无效 |
| `3` | 守护进程不可达 (`EXIT_UNAVAILABLE`) | 控制 Socket 不存在或连接被拒绝（守护进程未启动） |
