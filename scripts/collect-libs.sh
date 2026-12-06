#!/usr/bin/env bash
# 递归收集二进制的运行时依赖库，但排除 glibc 与图形栈。
#
# 为什么要排除图形栈：
#   libEGL / libGLESv2 / libgbm / libdrm 必须用设备自带的那一份，
#   它们要和设备的 kernel DRM 驱动、GPU 节点匹配。
#   把构建机的 mesa 拷过去 = 直接黑屏或 EGL 初始化失败。
#
# 为什么要排除 glibc：
#   动态链接器与 libc 必须由设备提供，混版会直接段错误。
set -euo pipefail

BIN="${1:?用法: collect-libs.sh <binary> <outdir>}"
OUT="${2:?用法: collect-libs.sh <binary> <outdir>}"
mkdir -p "$OUT"

# 设备必须自己提供的（不打包）
# 注意 libvulkan 不在此列：libmpv / libplacebo 对它也是硬 NEEDED，
# 缺了就是加载期直接失败；而我们渲染走 OpenGL 不走 Vulkan，
# 打包一份 loader 进去无害。
EXCLUDE_RE='^(ld-linux.*|libc\.so.*|libm\.so.*|libdl\.so.*|libpthread\.so.*|librt\.so.*|libresolv\.so.*|libutil\.so.*|libnsl\.so.*|libanl\.so.*|libmvec\.so.*|libthread_db.*|libEGL.*|libGLESv2.*|libGLESv1.*|libGL\.so.*|libGLX.*|libgbm\.so.*|libdrm.*|libwayland.*|libgallium.*|libglapi.*)$'

declare -A DONE=()
QUEUE=("$BIN")
COUNT=0

while [ ${#QUEUE[@]} -gt 0 ]; do
  cur="${QUEUE[0]}"
  QUEUE=("${QUEUE[@]:1}")

  # 只解析 ELF
  if ! head -c4 "$cur" 2>/dev/null | grep -q ELF; then
    continue
  fi

  while IFS= read -r line; do
    case "$line" in
      *"=> /"*)
        lib=$(printf '%s' "$line" | sed -E 's/.*=> (\/[^ ]*).*/\1/')
        ;;
      /*)
        # 形如 "/lib/ld-linux-aarch64.so.1 (0x...)"
        lib=$(printf '%s' "$line" | sed -E 's/^(\/[^ ]*).*/\1/')
        ;;
      *) continue ;;
    esac

    [ -f "$lib" ] || continue
    base=$(basename "$lib")
    # 跟随符号链接拿到实体文件
    real=$(readlink -f "$lib")

    if printf '%s' "$base" | grep -Eq "$EXCLUDE_RE"; then
      continue
    fi
    [ -n "${DONE[$base]:-}" ] && continue
    DONE[$base]=1

    cp -L "$real" "$OUT/$base"
    COUNT=$((COUNT + 1))
    QUEUE+=("$OUT/$base")
  done < <(ldd "$cur" 2>/dev/null || true)
done

echo "收集到 $COUNT 个运行时库，合计 $(du -sh "$OUT" | cut -f1)"
echo "--- 已打包 ---"
ls -1 "$OUT" | sort | sed 's/^/  /'
