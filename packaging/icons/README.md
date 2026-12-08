# 流光（Liuguang）应用图标

[`liuguang.svg`](liuguang.svg) 是唯一矢量源文件，其余 `liuguang-<尺寸>.png` 均由其栅格化生成。

设计元素：星夜深空紫樱圆角方底 + 渐细 3D 星光环 + 晶面三角播放标识与水绿流光丝带（无 `<clipPath>` / `<filter>`，兼容 QtSvg 启动器）。

## 修改后重新渲染

```bash
for s in 16 24 32 48 64 128 256 512; do
    rsvg-convert -w "$s" -h "$s" liuguang.svg -o "liuguang-$s.png"
done
```

需安装 `librsvg`（Arch: `pacman -S librsvg`；Fedora: `dnf install librsvg2-tools`）。
