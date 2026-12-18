#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
TARGET_DIR="/opt/xdu-auto-net"
if [ ! -f "$TARGET_DIR/scripts/auto_net.py" ]; then
    TARGET_DIR="$SCRIPT_DIR"
fi

CONFIG_PATH="$TARGET_DIR/config.json"
if [ ! -f "$CONFIG_PATH" ] && [ -f "$TARGET_DIR/config.example.json" ]; then
    CONFIG_PATH="$TARGET_DIR/config.example.json"
fi
SECRET_PATH="$TARGET_DIR/secrets/credentials.json"
STATE_PATH="$TARGET_DIR/state/last-state.json"
LOGS_DIR="$TARGET_DIR/logs"

MODE_VAL="$(python3 -c "import json; print(json.load(open('$CONFIG_PATH')).get('mode', 'auto'))" 2>/dev/null || echo 'auto')"
PORTAL_URL="$(python3 -c "import json; print((json.load(open('$CONFIG_PATH')).get('portal') or {}).get('url', 'https://w.xidian.edu.cn'))" 2>/dev/null || echo 'https://w.xidian.edu.cn')"

echo ""
echo "================ xdu-auto-net 状态总览 (Linux) ================"
echo "工作目录   : $TARGET_DIR"
echo "工作模式   : $MODE_VAL | 网关: $PORTAL_URL"

echo ""
echo "--- [1] 开机自启与定时状态 ---"
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    if [ -f /etc/systemd/system/xdu-auto-net.timer ]; then
        SVC_EN="$(systemctl is-enabled xdu-auto-net.service 2>/dev/null || echo 'unknown')"
        TMR_EN="$(systemctl is-enabled xdu-auto-net.timer 2>/dev/null || echo 'unknown')"
        TMR_ACT="$(systemctl is-active xdu-auto-net.timer 2>/dev/null || echo 'unknown')"
        echo "systemd    : service=$SVC_EN | timer=$TMR_EN ($TMR_ACT)"
        systemctl list-timers --all --no-pager xdu-auto-net.timer 2>/dev/null | sed -n '1,3p' || true
    else
        echo "systemd    : 尚未安装服务/定时器（请运行 sudo bash install.sh）"
    fi
    [ -f /etc/NetworkManager/dispatcher.d/99-xdu-auto-net ] && echo "NM 钩子    : 已启用 (/etc/NetworkManager/dispatcher.d/99-xdu-auto-net)"
    [ -f /etc/networkd-dispatcher/routable.d/99-xdu-auto-net ] && echo "networkd   : 已启用 (/etc/networkd-dispatcher/routable.d/99-xdu-auto-net)"
elif [ -f /etc/cron.d/xdu-auto-net ]; then
    echo "cron 任务  : 已启用 (/etc/cron.d/xdu-auto-net)"
else
    echo "自启任务   : 尚未注册（请运行 sudo bash install.sh）"
fi

echo ""
echo "--- [2] 凭据与网络接口状态 ---"
if [ -f "$SECRET_PATH" ]; then
    PERMS="$(stat -c '%a' "$SECRET_PATH" 2>/dev/null || echo '?')"
    echo "凭据文件   : $SECRET_PATH (存在=True, 权限=$PERMS)"
elif [ "$(id -u)" -ne 0 ] && [ -d "$TARGET_DIR/secrets" ]; then
    echo "凭据文件   : $SECRET_PATH (非 root 无法检查 0700 目录)"
else
    echo "凭据文件   : $SECRET_PATH (存在=False)"
fi
python3 "$TARGET_DIR/scripts/auto_net.py" --root "$TARGET_DIR" --show-net

echo ""
echo "--- [3] 检查模式探测 (Dry-Run) ---"
if [ "$(id -u)" -eq 0 ]; then
    python3 "$TARGET_DIR/scripts/auto_net.py" --root "$TARGET_DIR" --dry-run || true
else
    echo "当前为非 root 权限，无法读取 0600 凭据文件；请运行 sudo bash $0 执行完整 Dry-Run。"
fi

echo ""
echo "--- [4] 本地状态缓存 (state/last-state.json) ---"
if [ -f "$STATE_PATH" ]; then
    cat "$STATE_PATH"
else
    echo "尚无状态缓存文件。"
fi

echo ""
echo "--- [5] 最近日志（末尾 25 行） ---"
LATEST_LOG="$(ls -1t "$LOGS_DIR"/autonet-*.log 2>/dev/null | head -n 1 || true)"
if [ -n "$LATEST_LOG" ] && [ -f "$LATEST_LOG" ]; then
    echo "日志文件: $LATEST_LOG"
    tail -n 25 "$LATEST_LOG"
else
    echo "暂无日志文件。"
fi
echo "================================================================"
