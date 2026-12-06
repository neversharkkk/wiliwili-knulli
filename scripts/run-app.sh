#!/bin/bash
# ============================================================================
#  Knulli 通用应用启动器 (run-app.sh)
# ----------------------------------------------------------------------------
#  作用：在 Knulli / Batocera 上启动一个非模拟器应用（视频、阅读器、客户端等）
#        正确处理三件事：
#          1. 停掉 EmulationStation，释放 DRM/KMS 与音频设备
#          2. 设置无桌面环境所需的 SDL / GLES 环境变量
#          3. 应用退出后恢复 EmulationStation
#
#  用法（由各 port 的 .sh 调用，不直接运行）：
#      run-app.sh --name "KOReader" --workdir /userdata/roms/ports/koreader \
#                 --exec "/userdata/roms/ports/koreader/koreader.sh"
#
#  日志：/userdata/system/logs/port-<name>.log
# ============================================================================

set -u

APP_NAME="Application"
WORKDIR=""
EXEC_CMD=""
EXTRA_ENV_FILE=""

# ---- 解析参数 --------------------------------------------------------------
while [ $# -gt 0 ]; do
    case "$1" in
        --name)      APP_NAME="$2"; shift 2 ;;
        --workdir)   WORKDIR="$2"; shift 2 ;;
        --exec)      EXEC_CMD="$2"; shift 2 ;;
        --env-file)  EXTRA_ENV_FILE="$2"; shift 2 ;;
        -h|--help)
            echo "usage: $0 --name NAME --workdir DIR --exec CMD [--env-file FILE]"
            exit 0 ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done

if [ -z "$EXEC_CMD" ]; then
    echo "run-app.sh: --exec is required" >&2
    exit 2
fi

LOG_DIR="/userdata/system/logs"
mkdir -p "$LOG_DIR" 2>/dev/null || LOG_DIR="/tmp"
# 文件名安全化：小写 + 非字母数字转下划线（避免空格/连字符进日志名）
SAFE_NAME=$(printf '%s' "$APP_NAME" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9]/_/g')
LOG="$LOG_DIR/port-${SAFE_NAME}.log"

# 日志轮转：保留最近一次，避免无限增长
[ -f "$LOG" ] && mv -f "$LOG" "${LOG}.prev" 2>/dev/null

log() { echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

log "=== 启动 $APP_NAME ==="
log "workdir : ${WORKDIR:-<none>}"
log "exec    : $EXEC_CMD"

# ---- 基础环境 --------------------------------------------------------------
# Knulli 是只读 squashfs 根，可写区只有 /userdata 与 /tmp
export HOME="/userdata/system"
export XDG_CONFIG_HOME="/userdata/system/configs"
export XDG_DATA_HOME="/userdata/system/share"
export XDG_CACHE_HOME="/tmp/cache"
export TMPDIR="/tmp"
mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" 2>/dev/null

# 无桌面环境：强制 SDL 走 KMS/DRM，禁用 X11 / Wayland 探测
# 注意：若应用自己不支持 kmsdrm，这里要换成 fbdev
export SDL_VIDEODRIVER="${SDL_VIDEODRIVER:-kmsdrm}"
export SDL_AUDIODRIVER="${SDL_AUDIODRIVER:-alsa}"
export SDL_VIDEO_KMSDRM_DEVICE="${SDL_VIDEO_KMSDRM_DEVICE:-/dev/dri/card0}"
export SDL_RENDER_DRIVER="${SDL_RENDER_DRIVER:-opengles2}"
unset DISPLAY WAYLAND_DISPLAY 2>/dev/null

# Mali-G31 走 GLES2/GLES3
export MESA_GL_VERSION_OVERRIDE="${MESA_GL_VERSION_OVERRIDE:-3.2}"
export MESA_GLSL_VERSION_OVERRIDE="${MESA_GLSL_VERSION_OVERRIDE:-320}"

# H700 是 Cortex-A53 四核，别让单线程吃满导致掉帧
export MALLOC_ARENA_MAX="${MALLOC_ARENA_MAX:-2}"

if [ -n "$EXTRA_ENV_FILE" ] && [ -f "$EXTRA_ENV_FILE" ]; then
    log "加载额外环境变量: $EXTRA_ENV_FILE"
    # shellcheck disable=SC1090
    . "$EXTRA_ENV_FILE"
fi

if [ -n "$WORKDIR" ] && [ -d "$WORKDIR" ]; then
    cd "$WORKDIR" || { log "无法进入 $WORKDIR"; }
fi

# ---- 停止 EmulationStation -------------------------------------------------
log "停止 EmulationStation ..."
ES_STOPPED=0

if [ -x /etc/init.d/S31emulationstation ]; then
    /etc/init.d/S31emulationstation stop >>"$LOG" 2>&1 && ES_STOPPED=1
fi

# 兜底：直接杀进程
if pgrep -f "emulationstation" >/dev/null 2>&1; then
    pkill -TERM -f "emulationstation" 2>/dev/null
    for _i in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -f "emulationstation" >/dev/null 2>&1 || break
        sleep 0.3
    done
    pgrep -f "emulationstation" >/dev/null 2>&1 && pkill -KILL -f "emulationstation" 2>/dev/null
    ES_STOPPED=1
fi

if [ "$ES_STOPPED" -eq 0 ]; then
    log "警告：未检测到正在运行的 EmulationStation（可能已停止）"
fi

# 等 DRM master 释放，太急会拿到 EBUSY
sleep 1

# ---- 恢复函数 --------------------------------------------------------------
restore_es() {
    log "恢复 EmulationStation ..."
    if command -v batocera-es-swissknife >/dev/null 2>&1; then
        batocera-es-swissknife --restart >>"$LOG" 2>&1 && return 0
    fi
    if [ -x /etc/init.d/S31emulationstation ]; then
        /etc/init.d/S31emulationstation start >>"$LOG" 2>&1 && return 0
    fi
    log "警告：无法自动恢复 EmulationStation，请手动重启设备"
}
trap restore_es EXIT INT TERM

# ---- 执行 ------------------------------------------------------------------
log "开始执行 ..."
trap '' INT TERM          # 前台应用优先接管信号
eval "$EXEC_CMD" >>"$LOG" 2>&1
RC=$?
trap restore_es EXIT INT TERM

log "应用退出，返回码 $RC"
if [ "$RC" -ne 0 ]; then
    log "查看失败原因：$LOG"
fi

exit 0
