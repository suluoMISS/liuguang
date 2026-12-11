# 贡献指南（Contributing）

欢迎向 **流光（Liuguang）** 贡献代码、测试与文档！自 `v0.4.0` 起，整个工程完全基于 **Zig 0.17.1** 与 **ZUI + Vulkan 1.3** 构建，彻底移除了 Rust/Cargo、GStreamer 与 GTK4/libadwaita 依赖。

## 代码目录结构

```text
src/
├── core/        # 配置解析/原子回写、IPC NDJSON 协议、i18n 双语、epoll 事件循环、路径边界守卫
├── daemon/      # 守护进程：Vulkan Video H.264 硬解、SPIR-V 计算、DMA-BUF、VA-API/FFmpeg、Wayland/DRM-KMS、7 维策略
├── ctl/         # liuguangctl CLI 与原生 ANSI/SGR 5 页 TUI
└── gui/         # ZUI + Vulkan 1.3 Obsidian Crystal 控制面板
deps/{zui,zui-kit}/ # 内嵌 ZUI / zui-kit GUI 与 WPE 图形基座（请勿直接修改）
protocols/          # Wayland 与 wlr 协议 XML 声明
config/             # config/example.toml 示例配置
packaging/          # systemd 单元模板（liuguang.service / liuguang-user.service）、Arch PKGBUILD、Debian 脚本、RPM spec、Nix flake 与图标资源
scripts/         # CI 门禁、发布自检、E2E 与输出配置生成器
```

> ⚠️ **重要约定**：`deps/zui/` 与 `deps/zui-kit/` 为上游同步的内置图形库目录，常规业务 PR 与功能开发请勿直接修改；确需改动 UI 框架请单独说明原因。

## 提交前必检门禁

提交任何更改前，请确保在本地通过以下全部检查：

```bash
# 1. 代码格式化检查
zig fmt --check src/ build.zig

# 2. 静态检查（含零拷贝 AST lint）+ 全部核心/守护进程/控制端/GUI 单元测试
zig build check

# 3. 完整组合构建矩阵（ctl-only / daemon-only / gui-only / ReleaseFast）
bash scripts/ci.sh

# 4. 部署产物体积、strip 状态与关键扩展符号自检
bash scripts/build-release.sh
```

若本机系统头文件路径不含 `/usr/include/vulkan/vulkan.h`，请设置 `LIUGUANG_VULKAN_INCLUDE=/path/to/Vulkan-Headers/include` 或使用 `./dev.sh` 包装脚本运行（详见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)）。

## 编码规范与架构准则

1. **零拷贝与低内存优先**：
   - 保持视频帧从硬解池直接进入 DMA-BUF 导出，禁止在热路径引入整帧 CPU `memcpy` 或大对象高频堆分配；
   - 新增代码必须通过 `zig build check` 中内置的零拷贝 AST 静态检查。
2. **显式错误处理与路径安全**：
   - IPC 输入的文件路径必须经过 `src/core/pathguard.zig` 与 `[library]` / `allowed_roots` 校验边界；
   - 避免未检查的 `catch unreachable`，确保异常硬件或合成器能力缺失时优雅降级（如 Vulkan Video → VA-API → FFmpeg 软解）。
3. **双语国际化和用户配置保护**：
   - 所有面向用户的新增 CLI/TUI/GUI 文案应通过 `src/core/locale.zig` 提供 **简体中文（`zh-Hans`）** 与 **英文（`en-US`）** 双语词条；
   - 对配置文件的持久化修改使用保留注释的原子写入流程，绝不静默覆盖用户注释。
4. **文档同步**：
   - 增删配置字段、CLI 参数、环境变量或 IPC 方法时，同步更新 `config/example.toml` 及 `docs/` 对应章节。

## 分支与提交信息风格

- 仓库主开发分支为 `main`，使用简洁清晰的 Conventional Commits 提交信息：
  - `feat(daemon): ...` / `fix(gui): ...` / `perf(vk_video): ...` / `docs: ...` / `build: ...`
- PR 描述请注明验证环境（Wayland 合成器名称或 DRM-KMS 设备、GPU 型号及驱动）及 `zig build check` / 实机验证结果。
