#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "错误：需要 root 权限卸载系统服务与自启配置。请运行：sudo bash $0" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
TARGET_DIR="/opt/xdu-auto-net"
if [ ! -f "$TARGET_DIR/scripts/auto_net.py" ]; then
    TARGET_DIR="$SCRIPT_DIR"
fi

remove_services() {
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        systemctl stop xdu-auto-net.timer >/dev/null 2>&1 || true
        systemctl disable xdu-auto-net.timer >/dev/null 2>&1 || true
        systemctl stop xdu-auto-net.service >/dev/null 2>&1 || true
        systemctl disable xdu-auto-net.service >/dev/null 2>&1 || true
    fi
    rm -f /etc/systemd/system/xdu-auto-net.timer /etc/systemd/system/xdu-auto-net.service
    rm -f /etc/NetworkManager/dispatcher.d/99-xdu-auto-net
    rm -f /etc/networkd-dispatcher/routable.d/99-xdu-auto-net
    rm -f /etc/cron.d/xdu-auto-net
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    echo "已卸载开机自启服务、定时器、网卡钩子及 cron 任务。"
}

clear_creds_and_pppoe() {
    python3 "$TARGET_DIR/scripts/auto_net.py" --root "$TARGET_DIR" --cleanup-pppoe >/dev/null 2>&1 || true
    rm -f "$TARGET_DIR/secrets/credentials.json" "$TARGET_DIR/state/last-state.json" "$TARGET_DIR/state/auto-net.lock"
    rm -f "$TARGET_DIR"/logs/autonet-*.log
    echo "已清理 PPPoE 配置、凭据、状态缓存与日志文件。"
}

echo ""
echo "=== 卸载 / 清理 $TARGET_DIR ==="
echo "  [1] 仅卸载服务/定时器/网卡钩子（保留脚本、配置、凭据与日志）"
echo "  [2] 卸载服务 + 清理 PPPoE 连接、凭据、状态缓存与日志（保留脚本与配置）"
echo "  [3] 彻底卸载服务、清理 PPPoE 并永久删除整个 $TARGET_DIR 目录（不可恢复）"
echo "  [0] 取消退出"
echo ""
read -r -p "请选择操作 [0-3]: " CHOICE

case "$CHOICE" in
    1)
        remove_services
        echo "如需重新启用，请运行：sudo bash $TARGET_DIR/install.sh"
        ;;
    2)
        remove_services
        clear_creds_and_pppoe
        echo "如需重新启用，请先运行 sudo bash $TARGET_DIR/setup-wizard.sh，再运行 sudo bash $TARGET_DIR/install.sh"
        ;;
    3)
        if [ "$TARGET_DIR" != "/opt/xdu-auto-net" ] && [ ! -f "$TARGET_DIR/scripts/auto_net.py" ]; then
            echo "安全校验失败，拒绝删除未知目录: $TARGET_DIR" >&2
            exit 1
        fi
        echo ""
        echo "警告：即将永久删除整个目录：$TARGET_DIR"
        read -r -p "如确认彻底删除，请输入大写 DELETE 后回车: " CONFIRM
        if [ "$CONFIRM" != "DELETE" ]; then
            echo "确认口令不匹配，已取消。"
            exit 0
        fi
        remove_services
        clear_creds_and_pppoe
        cd /
        rm -rf "$TARGET_DIR"
        echo "已彻底删除 $TARGET_DIR。"
        ;;
    *)
        echo "已取消。"
        exit 0
        ;;
esac
