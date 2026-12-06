#!/usr/bin/env bash
# 把编译产物组装成 Knulli 可直接部署的端口目录
# 布局：
#   wiliwili-knulli/
#     wiliwili          主程序（静态内嵌 SDL2，动态依赖 libmpv → lib/）
#     wiliwili.sh       EmulationStation 入口 / 手动启动
#     resources/        字体、图标、i18n（13MB，必需）
#     lib/              运行时库（libmpv + ffmpeg 全家桶）
#     run-app.sh        通用启动器（停 ES / 设环境 / 恢复 ES）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/src"
BUILD="$ROOT/build"
PKG="$ROOT/package/wiliwili-knulli"

echo "== 清理旧包 =="
rm -rf "$PKG"
mkdir -p "$PKG/lib"

echo "== 主程序 =="
cp "$BUILD/wiliwili" "$PKG/wiliwili"
strip --strip-unneeded "$PKG/wiliwili" 2>/dev/null || true
chmod +x "$PKG/wiliwili"

echo "== 资源（字体/图标/多语言）=="
cp -a "$SRC/resources" "$PKG/resources"

echo "== 运行时库 =="
cp -a "$ROOT/package/lib/." "$PKG/lib/"
# 库也 strip 一遍省体积
find "$PKG/lib" -name '*.so*' -type f -exec strip --strip-unneeded {} \; 2>/dev/null || true

echo "== 设置 RPATH = \$ORIGIN/lib =="
if command -v patchelf >/dev/null 2>&1; then
  patchelf --set-rpath '$ORIGIN/lib' "$PKG/wiliwili"
  patchelf --print-rpath "$PKG/wiliwili"
else
  echo "警告：patchelf 不可用，将依赖 LD_LIBRARY_PATH"
fi

echo "== 启动器 =="
cp "$ROOT/scripts/run-app.sh" "$PKG/run-app.sh"
chmod +x "$PKG/run-app.sh"

cat > "$PKG/wiliwili.sh" <<'LAUNCHER'
#!/bin/bash
# ============================================================================
#  wiliwili for Knulli —— SDL2 + GLES3 + KMSDRM 构建
# ----------------------------------------------------------------------------
#  这是 EmulationStation「Ports」分类里的入口，也可以 ssh 直接运行。
#
#  设计要点（都是踩过的坑）：
#    · 必须用 SDL 的 kmsdrm 视频驱动，Knulli 没有 X11/Wayland
#    · 必须让 SDL 走 GLES 而不是桌面 GL，Mali-G31 只有 GLES
#    · 必须停掉 EmulationStation，否则它占着 DRM master，创建窗口会 EBUSY
#    · 根分区只读，配置只能写 /userdata
# ============================================================================
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="/userdata/ports-data/wiliwili"
mkdir -p "$DATA_DIR/home" "$DATA_DIR/config" "$DATA_DIR/cache" 2>/dev/null

export LD_LIBRARY_PATH="$HERE/lib:${LD_LIBRARY_PATH:-}"
export SDL_VIDEODRIVER=kmsdrm
export SDL_AUDIODRIVER="${SDL_AUDIODRIVER:-alsa}"
export SDL_VIDEO_KMSDRM_DEVICE="${SDL_VIDEO_KMSDRM_DEVICE:-/dev/dri/card0}"
# 不要把 GLES 版本往下压，borealis 的 nanovg 是按 GLES3 编译的
unset MESA_GL_VERSION_OVERRIDE MESA_GLSL_VERSION_OVERRIDE 2>/dev/null

# wiliwili 用 XDG 路径存配置/缓存，全部导向可写的 /userdata
export HOME="$DATA_DIR/home"
export XDG_CONFIG_HOME="$DATA_DIR/config"
export XDG_DATA_HOME="$DATA_DIR/home/.local/share"
export XDG_CACHE_HOME="$DATA_DIR/cache"
export TMPDIR=/tmp
mkdir -p "$XDG_DATA_HOME" 2>/dev/null

cd "$HERE" || exit 1

if [ -x "$HERE/run-app.sh" ]; then
    exec "$HERE/run-app.sh" --name "wiliwili" --workdir "$HERE" --exec "$HERE/wiliwili"
else
    exec "$HERE/wiliwili"
fi
LAUNCHER
chmod +x "$PKG/wiliwili.sh"

cat > "$PKG/README.txt" <<'DOC'
wiliwili for Knulli (AArch64, SDL2 + GLES3 + KMSDRM)
=====================================================

这是什么
  第三方 B 站客户端 wiliwili，为 Knulli（无桌面环境，裸 DRM/KMS）重新编译。
  上游官方 Linux 包走 GLFW，需要 X11/Wayland，在 Knulli 上起不来；
  这个版本改用 SDL2 + GLES3 + kmsdrm，Mali-G31 直接渲染。

安装
  cp -r wiliwili-knulli /userdata/roms/ports/
  # 回 EmulationStation → Game Settings → Update Gamelists
  # Ports 分类里出现「wiliwili」即可

手动启动（排查问题用）
  bash /userdata/roms/ports/wiliwili-knulli/wiliwili.sh
  日志：/userdata/system/logs/port-wiliwili.log

数据目录
  /userdata/ports-data/wiliwili/
    home/     登录态、播放记录
    config/   设置
    cache/    缓存的封面与视频分片

按键
  A 确认 / B 返回 / X 搜索 / Y 收藏
  L1 R1 切换分区    Start 菜单    Select 刷新

常见问题
  1) 黑屏但日志正常 → 设备不是 /dev/dri/card0，设 SDL_VIDEO_KMSDRM_DEVICE
  2) 报 libmpv 相关错误 → 确认 lib/ 整个目录都拷过去了，且未丢符号链接
  3) 花屏 / GL 报错 → 检查 /dev/dri/renderD128 权限
DOC

echo "== 完成 =="
du -sh "$PKG" "$PKG"/*
