# 流光（Liuguang）v0.4.2 文档索引

欢迎查阅 **流光（Liuguang）v0.4.2** 技术与使用文档。自 v0.4.0 起项目已全面迁移至 **纯 Zig 0.17.1** 内核与 **ZUI + Vulkan 1.3** 自研界面，移除 Rust、Cargo、GStreamer 与 GTK4/libadwaita 依赖。

## 用户指南

- [使用手册 (USAGE)](USAGE.md) — `liuguang` 守护进程、`liuguangctl` 控制端、`liuguang-gui` 面板全部命令与退出码说明。
- [配置指南 (CONFIGURATION)](CONFIGURATION.md) — `config.toml` 全字段定义、硬件解码策略、转码与 HDR 色调映射、纸质滤镜、7 维暂停仲裁与环境变量。
- [ZUI 图形控制面板 (GUI)](GUI.md) — ZUI + Vulkan 1.3 控制面板 5 页功能、液态玻璃与界面动画、Mondrian 网格、可见优先缩略图、毛玻璃与快捷键。
- [终端控制台 (TUI)](TUI.md) — 原生 ANSI/SGR 5 页控制台按键与鼠标交互，支持 SSH 无桌面运维。
- [部署与打包指南 (DEPLOYMENT)](DEPLOYMENT.md) — Arch / Fedora / Debian / NixOS 构建运行依赖、桌面用户模式与 DRM/KMS 系统服务部署。

## 架构与开发

- [系统架构设计 (ARCHITECTURE)](ARCHITECTURE.md) — Zig 模块划分、Vulkan Video COINCIDE/DISTINCT 零拷贝管线、Wayland / DRM-KMS 双模式与策略状态机。
- [IPC 控制协议 (IPC_PROTOCOL)](IPC_PROTOCOL.md) — 基于 Unix Socket 的 NDJSON 协议规范，涵盖全部 32 个 RPC 方法与异步事件订阅。
- [开发与构建指南 (DEVELOPMENT)](DEVELOPMENT.md) — Zig 0.17.1 工具链配置、Vulkan 头文件设定、组合构建矩阵与 `./dev.sh` 用法。
- [验收与测试标准 (VERIFICATION)](VERIFICATION.md) — `zig build check` 静态/单元测试、ReleaseFast 产物自检与真机性能基线。
- [项目演进记录 (PROGRESS)](PROGRESS.md) — v0.4.x 重构与演进里程碑汇总与后续规划。
- [Web / ThreeRT 归档补丁](../archive/v0.4.2-web-three/README.md) — 已回滚至 v0.4.1 基线的可复原补丁与清单（不随 0.4.2 发行）。
