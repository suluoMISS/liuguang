# IPC 控制协议规范（v1，Zig 0.17.1）

**流光（Liuguang）** 守护进程通过本机 Unix Domain Socket 对 `liuguangctl`（CLI/TUI）、`liuguang-gui` 及外部自动化脚本提供轻量级控制接口。协议定义源码位于 [src/core/protocol.zig](../src/core/protocol.zig)，服务端路由实现位于 [src/daemon/main.zig](../src/daemon/main.zig)。

---

## 1. 传输层与帧格式

- **监听路径**：
  - Desktop User 人格：`$XDG_RUNTIME_DIR/liuguang/control.sock`
  - System DRM 人格：`/run/liuguang/control.sock`
- **访问控制**：Socket 权限 `0600`，并在连接建立时通过 `SO_PEERCRED` 校验客户端 UID（仅允许同 UID 或 `root`；`0600` 之外组内其他用户不可连接）。
- **消息帧**：单行 JSON（**NDJSON**，以 `\n` 结尾），单条消息上限 **1 MiB**（`MAX_MESSAGE_BYTES`）。
- **协议版本号**：`v = 1`（`PROTOCOL_VERSION = 1`）。

### 请求包结构

```json
{"v":1,"id":"req-1","method":"status","params":{}}
```

### 响应包结构

成功响应：
```json
{"v":1,"id":"req-1","ok":true,"result":{ ... }}
```

错误响应：
```json
{
  "v": 1,
  "id": "req-1",
  "ok": false,
  "error": {
    "code": "INVALID_PARAMS",
    "detail_code": "INVALID_FILTER",
    "message": "invalid filter"
  }
}
```

### 异步推送事件（`subscribe` 后下发）

调用 `subscribe` 后，同一条长连接将保持打开并接收事件行：

```json
{"v":1,"kind":"STATE_CHANGED","at_ms":1796646129493,...}
```

常见事件类型包括 `STATE_CHANGED`、`WALLPAPER_APPLIED`、`SCAN_PROGRESS`、`PREPARE_PROGRESS`、`OUTPUT_CHANGED` 等。

---

## 2. 全部 32 个 IPC 方法列表

### 播放与显示状态控制

| 方法 | 主要参数 | 说明 |
|---|---|---|
| `status` | `{}` | 返回守护进程全局状态、后端、主输出、各通道 `channels[]` 帧率/丢帧/`is_dmabuf`/解码路径与暂停原因 |
| `outputs` | `{}` | 枚举全部输出设备、`connected`、分辨率模式与所属频道状态 |
| `set_wallpaper` | `path`, `output?`, `fit?`, `zoom?`, `offset_x?`, `offset_y?`, `rotation?`, `brightness?`, `paper_filter?`, `filter_intensity?`, `layer?`, `pin?`, `clear_static?` | 在单路或全部输出上立即应用壁纸（可附带 `layer` 热切换 `bottom`/`background` 及纸质滤镜参数） |
| `next` | `output?` | 切换到播放列表或目录中的下一项 |
| `pause` | `output?` | 暂停壁纸播放 |
| `resume` | `output?` | 恢复壁纸播放（Zig 枚举名 `resume_play`，线上传输名 `"resume"`） |
| `set_pinned` | `pinned` (`bool` / 省略则切换), `output?` | 锁定或解锁当前壁纸 |
| `reload` | `{}` | 热重载 `config.toml` |
| `transition` | `effect?`, `duration_ms?`, `easing?`, `direction?` | 运行时更新转场效果与缓动曲线 |
| `subscribe` | `{}` | 将当前连接升级为事件订阅流 |
| `get_metrics` | `{}` | 返回进程 RSS/线程数/CPU%、CPU 压力等级、缩略图/转码磁盘缓存大小、当前帧率与呈递计数 |

### 媒体库与缩略图 / 转码准备

| 方法 | 主要参数 | 说明 |
|---|---|---|
| `list_sources` | `{}` | 返回 `[library]` 规范化去重后的全部媒体来源目录与可用状态 |
| `add_source` | `path`, `kind?`, `recursive?` | 添加新来源目录（受安全边界校验）并触发异步扫描 |
| `remove_source` | `path` 或 `id` | 移除运行期来源目录 |
| `scan_source` | `path` 或 `id` | 扫描指定来源目录 |
| `rescan_library` | `{}` | 启动后台全量媒体库重扫 |
| `list_media` | `filter?` (`all`\|`image`\|`video`), `source_id?`, `search?`, `sort?` (`name`\|`size`\|`modified`), `page?`, `page_size?` (`1..500`) | 分页检索媒体库索引 |
| `get_media` | `id` 或 `path` | 查询单个媒体详细元信息、转码缓存及兼容判定 |
| `get_thumbnail` | `id` 或 `path`, `size?` | 异步生成并缓存 PNG 缩略图，返回 `format` / `width` / `height` / `cache_hit` / `data_b64` |
| `prepare_media` | `id` 或 `path`, `output?` | 对 HDR / 超规格视频触发或查询后台转码进度（`state`, `progress`, `cache_path`） |
| `delete_media` | `id` 或 `path` | 从媒体库与本地安全移除或清理缓存文件 |

### 播放列表管理

| 方法 | 主要参数 | 说明 |
|---|---|---|
| `list_playlists` | `{}` | 返回全部已配置/新建播放列表 |
| `update_playlist` | `playlist_id?`, `name`, `entries[]`, `mode?`/`order?`, `interval_seconds?`, `on_video_end?`, `no_repeat?`, `output?` | 创建或覆盖更新播放列表 |
| `delete_playlist` | `playlist_id` 或 `id` | 删除指定播放列表 |

### 输出参数、设置与静态全局配置

| 方法 | 主要参数 | 说明 |
|---|---|---|
| `set_output_transform` | `output`, `fit?`, `zoom?`, `offset_x?`, `offset_y?`, `rotation?`, `brightness?`, `paper_filter?`, `filter_intensity?` | 实时调整单个显示器的适配、旋转、亮度与纸质滤镜（即刻生效于渲染线程） |
| `save_config` | `{}` | 以保留注释的方式将运行期全部变更原子写入 `config.toml` |
| `get_media_options` | `id` 或 `path` | 查询单条媒体的独立播放设置覆盖 |
| `set_media_options` | `id` 或 `path`, `fit?`, `zoom?`, ... | 保存单条媒体的独立适配参数 |
| `get_settings` | `{}` | 读取守护进程全量可在线调节设置（解码/转码/HDR/策略/转场） |
| `set_settings` | `preferred_decoder?`, `hardware_decode?`, `video_vaapi?`, `video_dmabuf_rgb?`, `wayland_layer?`, `hdr_tonemap?`, `hdr_peak_nits?`, `transcode_encoder?`, `pause_on_*?`, `transition_*?`, `game_processes?`, ... | 在线校验、实时生效（含层切换与视频解码器重开）并自动原子保存核心设置字段 |
| `set_static_wallpaper` | `path` 或 `id`, `output?` | 设置持久静态兜底/覆盖壁纸模式 |
| `clear_static_wallpaper` | `output?` | 清除静态壁纸覆盖并恢复轮换/播放列表 |

---

## 3. 常见错误码

| `code` | 含义 |
|---|---|
| `INVALID_PARAMS` | 参数缺失、类型错误、枚举非法或超出合法边界（常附带 `detail_code` 如 `NOT_CONFIGURED` / `INVALID_FILTER`） |
| `UNKNOWN_METHOD` | 未知的 `method` 名称 |
| `UNKNOWN_OUTPUT` | 指定的 `output` 输出不存在或尚未连接 |
| `FILE_UNAVAILABLE` | 文件不存在、不可读或超过 `max_file_bytes` |
| `PERMISSION_DENIED` | 文件位于 `[library].root` / `allowed_roots` 安全边界之外 |
| `BUSY` | 后台任务队列忙（如并发扫描或转码冲突） |
| `INTERNAL` | 守护进程内部系统调用错误 |

---

## 4. Python 调用示例

```python
import json, os, socket

sock_path = os.path.join(
    os.environ.get("XDG_RUNTIME_DIR", "/run"),
    "liuguang/control.sock"
)

with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
    s.connect(sock_path)
    req = {"v": 1, "id": "py-1", "method": "status", "params": {}}
    s.sendall((json.dumps(req) + "\n").encode("utf-8"))
    line = s.makefile("r", encoding="utf-8").readline()
    print(json.loads(line))
```
