#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "错误：需要 root 权限安装系统级开机自动认证服务。" >&2
    echo "请运行：sudo bash $0" >&2
    exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "错误：未检测到 python3，请先安装 Python 3。" >&2
    exit 1
fi

PY_BIN="$(command -v python3)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
INSTALL_DIR="/opt/xdu-auto-net"

RECONFIG=0
for arg in "$@"; do
    case "$arg" in
        --reconfig) RECONFIG=1 ;;
    esac
done

echo ""
echo "=== 安装 xdu-auto-net 西电全场景自动认证工具 ($INSTALL_DIR) ==="

mkdir -p "$INSTALL_DIR/scripts" "$INSTALL_DIR/secrets" "$INSTALL_DIR/logs" "$INSTALL_DIR/state" "$INSTALL_DIR/backup"
chmod 755 "$INSTALL_DIR" "$INSTALL_DIR/scripts" "$INSTALL_DIR/logs" "$INSTALL_DIR/state" "$INSTALL_DIR/backup"
chmod 700 "$INSTALL_DIR/secrets"

if [ "$SCRIPT_DIR" != "$INSTALL_DIR" ]; then
    cp -f "$SCRIPT_DIR/scripts/auto_net.py" "$INSTALL_DIR/scripts/auto_net.py"
    for f in install.sh setup-wizard.sh auth-now.sh status.sh uninstall.sh; do
        cp -f "$SCRIPT_DIR/$f" "$INSTALL_DIR/$f"
    done
    if [ -f "$SCRIPT_DIR/config.example.json" ]; then
        cp -f "$SCRIPT_DIR/config.example.json" "$INSTALL_DIR/config.example.json"
    fi
    if [ ! -f "$INSTALL_DIR/config.json" ]; then
        if [ -f "$SCRIPT_DIR/config.json" ]; then
            cp -f "$SCRIPT_DIR/config.json" "$INSTALL_DIR/config.json"
        elif [ -f "$SCRIPT_DIR/config.example.json" ]; then
            cp -f "$SCRIPT_DIR/config.example.json" "$INSTALL_DIR/config.json"
        fi
    else
        echo "检测到已有配置文件 $INSTALL_DIR/config.json，保留现有配置。"
    fi
fi

chmod 755 "$INSTALL_DIR/scripts/auto_net.py" \
    "$INSTALL_DIR/install.sh" "$INSTALL_DIR/setup-wizard.sh" \
    "$INSTALL_DIR/auth-now.sh" "$INSTALL_DIR/status.sh" "$INSTALL_DIR/uninstall.sh"
if [ -f "$INSTALL_DIR/config.json" ]; then
    chmod 644 "$INSTALL_DIR/config.json"
    cp -f "$INSTALL_DIR/config.json" "$INSTALL_DIR/backup/config-latest.json"
fi

CRED_FILE="$INSTALL_DIR/secrets/credentials.json"
if [ ! -f "$CRED_FILE" ] || [ "$RECONFIG" -eq 1 ]; then
    "$PY_BIN" "$INSTALL_DIR/scripts/auto_net.py" --root "$INSTALL_DIR" --setup
else
    echo "检测到已有凭据文件 $CRED_FILE，跳过配置向导（如需修改模式或账号请运行 sudo bash $INSTALL_DIR/setup-wizard.sh）。"
fi

REP_MIN="$("$PY_BIN" -c "import json; c=json.load(open('$INSTALL_DIR/config.json')); print(int(c.get('repeatIntervalMinutes') or 5))")"
BOOT_DELAY="$("$PY_BIN" -c "import json; c=json.load(open('$INSTALL_DIR/config.json')); print(int(c.get('bootDelaySeconds') or 15))")"

if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    cat > /etc/systemd/system/xdu-auto-net.service <<EOF
[Unit]
Description=Xidian University Campus Auto-Net (Ethernet Portal / Wi-Fi Portal / PPPoE)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=root
WorkingDirectory=$INSTALL_DIR
ExecStart=$PY_BIN $INSTALL_DIR/scripts/auto_net.py --root $INSTALL_DIR
TimeoutStartSec=120

[Install]
WantedBy=multi-user.target
EOF

    cat > /etc/systemd/system/xdu-auto-net.timer <<EOF
[Unit]
Description=Periodic & Boot check for Xidian Auto-Net

[Timer]
OnBootSec=${BOOT_DELAY}s
OnUnitActiveSec=${REP_MIN}min
AccuracySec=10s
Persistent=true

[Install]
WantedBy=timers.target
EOF

    chmod 644 /etc/systemd/system/xdu-auto-net.service /etc/systemd/system/xdu-auto-net.timer
    systemctl daemon-reload
    systemctl enable xdu-auto-net.service >/dev/null
    systemctl enable --now xdu-auto-net.timer >/dev/null
    echo "已注册并启用 systemd 服务与定时器 (开机延迟 ${BOOT_DELAY}s + 每 ${REP_MIN} 分钟巡检)。"

    if [ -d /etc/NetworkManager/dispatcher.d ]; then
        cat > /etc/NetworkManager/dispatcher.d/99-xdu-auto-net <<'EOF'
#!/bin/sh
IFACE="$1"
ACTION="$2"
case "$IFACE" in
    lo|docker*|br-*|veth*|virbr*|vmnet*|tailscale*|zt*|tun*|tap*|wg*|ppp*)
        exit 0
        ;;
esac
case "$ACTION" in
    up|dhcp4-change)
        systemctl start --no-block xdu-auto-net.service >/dev/null 2>&1 || true
        ;;
esac
exit 0
EOF
        chmod 755 /etc/NetworkManager/dispatcher.d/99-xdu-auto-net
        echo "已部署 NetworkManager 有线/Wi-Fi 接网触发钩子 (/etc/NetworkManager/dispatcher.d/99-xdu-auto-net)。"
    fi

    if [ -d /etc/networkd-dispatcher/routable.d ]; then
        cat > /etc/networkd-dispatcher/routable.d/99-xdu-auto-net <<'EOF'
#!/bin/sh
systemctl start --no-block xdu-auto-net.service >/dev/null 2>&1 || true
exit 0
EOF
        chmod 755 /etc/networkd-dispatcher/routable.d/99-xdu-auto-net
        echo "已部署 networkd-dispatcher 接网触发钩子 (/etc/networkd-dispatcher/routable.d/99-xdu-auto-net)。"
    fi

    if [ -f "$CRED_FILE" ]; then
        echo "正在执行首次服务试跑..."
        systemctl start xdu-auto-net.service || true
    fi
else
    cat > /etc/cron.d/xdu-auto-net <<EOF
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
@reboot root sleep ${BOOT_DELAY} && $PY_BIN $INSTALL_DIR/scripts/auto_net.py --root $INSTALL_DIR >/dev/null 2>&1
*/${REP_MIN} * * * * root $PY_BIN $INSTALL_DIR/scripts/auto_net.py --root $INSTALL_DIR >/dev/null 2>&1
EOF
    chmod 644 /etc/cron.d/xdu-auto-net
    echo "未检测到 systemd，已降级写入 cron 任务 (/etc/cron.d/xdu-auto-net)。"
    if [ -f "$CRED_FILE" ]; then
        "$PY_BIN" "$INSTALL_DIR/scripts/auto_net.py" --root "$INSTALL_DIR" --manual || true
    fi
fi

echo ""
echo "安装完成！日常查看状态与日志请运行："
echo "  sudo bash $INSTALL_DIR/status.sh"
