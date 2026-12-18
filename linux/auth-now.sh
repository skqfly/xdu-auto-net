#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "错误：需要 root 权限读取凭据并执行认证或拨号。请运行：sudo bash $0" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
TARGET_DIR="/opt/xdu-auto-net"
if [ ! -f "$TARGET_DIR/scripts/auto_net.py" ]; then
    TARGET_DIR="$SCRIPT_DIR"
fi

python3 "$TARGET_DIR/scripts/auto_net.py" --root "$TARGET_DIR" --manual "$@"
