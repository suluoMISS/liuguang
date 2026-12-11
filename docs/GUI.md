# 图形控制面板指南（`liuguang-gui`，v0.4.2）

**`liuguang-gui`** 是采用纯 Zig 图形基座 **ZUI 0.1.2 + zui-kit 0.1.0 + Vulkan 1.3** 构建的桌面控制中心（二进制仅 **0.86 MB**，取代旧版 GTK4/libadwaita），采用暗色 **Obsidian Crystal + Liquid Glass** 视觉语言。

---

## 1. 核心特性

- **ZUI 0.1.2 + Vulkan 1.3 原生渲染**：引入 240Hz 按页上传的场景图/画布引擎，空闲状态下通过 `epoll + eventfd` 零 CPU 唤醒等待事件（后台仅微弱状态同步 ~`0.4%–0.7%` CPU），v0.4.1 真机实测显存占用 **88 MiB VRAM**、**115.8–119.6 MiB RSS**、**57.3–65.1 MiB PSS**。
- **Vulkan Liquid Glass 与滚动边缘渐进模糊**：接入 `zui-kit` 实时光学玻璃着色器，覆盖侧边栏激活导航胶囊、顶栏交互式帧率药丸、双控件无缝融合玻璃组（视图切换 + 属性面板）、媒体库顶部悬浮控制胶囊与滚动边缘渐进模糊（Progressive Scroll-Edge Blur），以及高透光学折射弹层/弹窗/菜单/Toast（可在「设置 → 界面与桌面集成」或通过 `--no-liquid-glass` 一键回退为纯色平面）；并支持界面动画（页面转场、卡片错峰入场与微交互，默认开启，可在设置页关闭）。
- **`Ctrl + K` 快捷命令面板**：内置 Liquid Glass 浮动命令面板，支持中文子串与英文模糊匹配，一键执行播放控制、视图/毛玻璃/液态玻璃/层级切换、页面跳转及直搜应用壁纸。
- **可见优先缩略图引擎**：滚动媒体库时优先加载视口可见卡片（左上优先逆序压入异步请求队列，队列容量 96），失败自动标记 `.thumb_failed` 并在约 `1.2 秒` 后退避重试，连接重连时自动清理失败缓存。
- **GPU 平滑惯性滚动与 Mondrian 网格**：支持 4 列 / 6 列响应式瀑布排布、列表视图及实时 FPS/VRAM/解码路径遥测栏。
- **可选毛玻璃合成背景**：支持 Wayland `ext-background-effect-v1` 毛玻璃（默认关闭，可在「设置 → 界面与桌面集成」或通过 `--frosted-glass` / `--no-frosted-glass` 开关）。
- **动态主题色 & 全双语同步**：根据当前壁纸提取动态强调色（Accent），实时切换 `zh-Hans` / `en-US` 并同步到守护进程、CLI 与 TUI。
- **单实例互斥与智能 ICD 过滤**：使用 `flock` 保护同 Socket 会话只开一个控制窗；启动前主动屏蔽 `lavapipe` / `swiftshader` 软件 Vulkan 驱动避免误加载 `libLLVM`。

---

## 2. 五大功能页面

| 页面 ID | 中文名称 | 主要功能 |
|---|---|---|
| `library` | 媒体库 | 搜索过滤（名称/视频/图片/大小/修改时间排序）、单击即设壁纸、右键/操作按钮准备缓存（Prepare）或移除、管理来源目录、右侧即时参数微调（输出适配/缩放/水平垂直偏移/旋转/亮度/纸质滤镜 `none`/`xuan`/`cotton`/`grain` 与滤镜强度） |
| `playlists` | 播放列表 | 新建/编辑/删除播放列表，设置切换模式（`sequential`/`shuffle`/`random`）、间隔、视频播完行为（`next`/`loop`）、去重及绑定指定显示器，支持一键启停播放 |
| `displays` | 显示器 | 枚举已连接显示输出、状态与分辨率模式，按屏幕独立设定适配方式、旋转、亮度、转场参数并持久化写回 `config.toml` |
| `settings` | 设置 | 实时调整并自动原子持久化解码器偏好（`auto`/`vulkan`/`vaapi`/`software`）、自动探测 `/dev/dri/renderD*` 的 VA-API 节点下拉选择、Wayland 层级切换（`bottom`/`background`）、DMA-BUF RGB 转换、HDR 色调映射（曲线与峰值亮度）、转码策略、7 维暂停策略、游戏白黑名单、界面语言、毛玻璃、液态玻璃材质与界面动画 |
| `about` | 关于 | 查看版本、架构与运行时信息，打开交互式快捷键弹窗 |

---

## 3. 命令行参数

```text
liuguang-gui [--persona auto|user|system] [--lang system|zh-Hans|en-US]
             [--socket PATH] [--config PATH]
             [--open-page library|playlists|displays|settings|about]
             [--show-shortcuts] [--frosted-glass|--no-frosted-glass]
             [--liquid-glass|--no-liquid-glass]
             [--scroll-y PX] [--dump-layout PATH] [--demo-prepare ITEM]
             [--demo-apply ITEM] [--self-test]
```

| 选项 | 说明 |
|---|---|
| `--open-page <page>` | 启动后直接跳转到指定页面 |
| `--show-shortcuts` | 启动后自动弹出快捷键说明弹窗 |
| `--frosted-glass` / `--no-frosted-glass` | 强制开启或关闭背景毛玻璃效果 |
| `--liquid-glass` / `--no-liquid-glass` | 临时开启或关闭控制面板液态玻璃光学折射材质（默认开启） |
| `--lang <pref>` | 临时覆盖界面语言（`system` / `zh-Hans` / `en-US`） |
| `--scroll-y <px>` | 调试或截图时指定初始滚动位置 |
| `--dump-layout <path>` | 导出当前 UI 控件布局坐标（用于自动化视觉/布局验证） |
| `--self-test` | 在无桌面环境中执行 UI 布局、队列与状态机自检后退出 |

---

## 4. 快捷键速查

| 快捷键 | 作用域 | 功能 |
|---|---|---|
| `Ctrl + K` | 全局 | 打开或关闭快捷命令与壁纸面板（`↑`/`↓` 选择，`Enter` 执行） |
| `Ctrl + F` | 媒体库 | 聚焦搜索输入框 |
| `Esc` | 全局 / 媒体库 | 关闭弹窗 / 右键菜单 / 清空搜索关键词 |
| `F5` | 媒体库 | 触发守护进程异步重扫媒体库 |
| `Space` | 播放控制 | 暂停 / 恢复动态壁纸播放 |
| `→` / `←` | 播放控制 | 切换到下一张 / 返回上一张壁纸 |
| `F1` | 全局 | 打开或关闭内置快捷键弹窗 |

---

## 5. 界面实机截图

![媒体库](assets/gui-library.jpg)

![显示器状态](assets/gui-displays.jpg)

<table>
<tr>
<td width="50%" valign="top">
<img src="assets/gui-settings-decode.jpg" alt="解码与 HDR"><br>
<img src="assets/gui-settings-ui.jpg" alt="界面与桌面集成">
</td>
<td width="50%" valign="top">
<img src="assets/gui-settings-perf.jpg" alt="性能与 7 维让路">
</td>
</tr>
</table>
