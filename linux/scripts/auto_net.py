#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Unattended Xidian University campus auto-net (Ethernet Portal / Wi-Fi Portal / PPPoE) for Linux."""

import argparse
import base64
from collections import OrderedDict
from datetime import datetime
try:
    import fcntl
except ImportError:
    fcntl = None
import getpass
import hashlib
import hmac
import json
import math
import os
from pathlib import Path
import re
import shutil
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


SRUN_ALPHA = "LVoJPiCN2R8G90yg+hmFHuacZ1OWMnrsSTXkYpUq/3dlbfKwv6xztjI7DeBE45QA"
STD_ALPHA = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
B64_TRANS = str.maketrans(STD_ALPHA, SRUN_ALPHA)

EXCLUDE_WIRED_RE = re.compile(
    r"^(lo|wl|wlan|wifi|docker|br-|veth|virbr|vmnet|tailscale|zt|tun|tap|wg|"
    r"mihomo|meta|clash|utun|ppp|cni|flannel|kube|podman|dummy|bond|sit|gre|ip6tnl)",
    re.IGNORECASE,
)

DEFAULT_WIFI_SSIDS = ["stu-xdwlan", "tea-xdwlan", "xdwlan", "stu-wlan"]
PPP_BEGIN_MARK = "# BEGIN XDU-AUTO-NET"
PPP_END_MARK = "# END XDU-AUTO-NET"


def is_excluded_wired_name(name):
    return bool(EXCLUDE_WIRED_RE.match(name or ""))


def ssid_matches(ssid, allowed_ssids):
    if not ssid:
        return False
    if not allowed_ssids:
        return False
    target = ssid.strip().lower()
    for item in allowed_ssids:
        pat = str(item or "").strip()
        if not pat:
            continue
        if pat == "*":
            return True
        if pat.lower() == target:
            return True
    return False


def str_to_uint_array(s, include_len):
    length = len(s)
    n_words = (length + 3) >> 2
    size = n_words + 1 if include_len else max(n_words, 4)
    v = [0] * size
    for i, ch in enumerate(s):
        v[i >> 2] |= (ord(ch) & 0xFF) << ((i & 3) << 3)
    if include_len:
        v[n_words] = length & 0xFFFFFFFF
    return v


def xencode(msg, key):
    if not msg:
        return b""
    v = str_to_uint_array(msg, True)
    k = str_to_uint_array(key, False)
    n = len(v) - 1
    z = v[n]
    y = v[0]
    c = 0x9E3779B9
    d = 0
    q = int(math.floor(6.0 + 52.0 / (n + 1)))
    while q > 0:
        q -= 1
        d = (d + c) & 0xFFFFFFFF
        e = (d >> 2) & 3
        for p in range(n):
            y = v[p + 1]
            m = ((z >> 5) ^ ((y << 2) & 0xFFFFFFFF)) & 0xFFFFFFFF
            m = (m + (((y >> 3) ^ ((z << 4) & 0xFFFFFFFF)) ^ (d ^ y))) & 0xFFFFFFFF
            m = (m + (k[(p & 3) ^ e] ^ z)) & 0xFFFFFFFF
            z = v[p] = (v[p] + m) & 0xFFFFFFFF
        y = v[0]
        m2 = ((z >> 5) ^ ((y << 2) & 0xFFFFFFFF)) & 0xFFFFFFFF
        m2 = (m2 + (((y >> 3) ^ ((z << 4) & 0xFFFFFFFF)) ^ (d ^ y))) & 0xFFFFFFFF
        m2 = (m2 + (k[(n & 3) ^ e] ^ z)) & 0xFFFFFFFF
        z = v[n] = (v[n] + m2) & 0xFFFFFFFF
    out = bytearray(len(v) * 4)
    for i, word in enumerate(v):
        out[i * 4 + 0] = word & 0xFF
        out[i * 4 + 1] = (word >> 8) & 0xFF
        out[i * 4 + 2] = (word >> 16) & 0xFF
        out[i * 4 + 3] = (word >> 24) & 0xFF
    return bytes(out)


def custom_base64(data):
    std = base64.b64encode(data).decode("ascii")
    return std.translate(B64_TRANS)


def hmac_md5_hex(password, token):
    return hmac.new(
        token.encode("utf-8"),
        password.encode("utf-8"),
        hashlib.md5,
    ).hexdigest()


def sha1_hex(text):
    return hashlib.sha1(text.encode("utf-8")).hexdigest()


def build_auth_params(user, password, ip, ac_id, token):
    payload_obj = OrderedDict([
        ("username", user),
        ("password", password),
        ("ip", ip),
        ("acid", str(ac_id)),
        ("enc_ver", "srun_bx1"),
    ])
    payload = json.dumps(payload_obj, separators=(",", ":"), ensure_ascii=False)
    info = "{SRBX1}" + custom_base64(xencode(payload, token))
    hmd5 = hmac_md5_hex(password, token)
    chk_str = (
        token + user + token + hmd5 + token + str(ac_id) + token
        + ip + token + "200" + token + "1" + token + info
    )
    chksum = sha1_hex(chk_str)
    return {"info": info, "hmd5": hmd5, "chksum": chksum}


def decide_action(config, obs, force=False):
    """Pure routing state machine matching Windows Get-AutoNetDecision."""
    mode = str(config.get("mode") or "auto").strip().lower()
    if mode not in ("auto", "portal", "pppoe", "hybrid"):
        mode = "auto"

    portal_cfg = config.get("portal") or {}
    pppoe_cfg = config.get("pppoe") or {}

    enable_portal_eth = bool(portal_cfg.get("enableEthernet", True))
    enable_portal_wifi = bool(portal_cfg.get("enableWifi", True))
    enable_pppoe = bool(pppoe_cfg.get("enabled", True))

    pppoe_connected = bool(obs.get("pppoe_connected"))
    pppoe_entry = str(obs.get("pppoe_entry") or pppoe_cfg.get("entryName") or "XDU-PPPoE")
    eth_name = str(obs.get("eth_name") or "以太网")
    eth_up = bool(obs.get("eth_up"))
    eth_campus_ip = str(obs.get("eth_campus_ip") or "")
    wifi_up = bool(obs.get("wifi_up"))
    wifi_ssid = str(obs.get("wifi_ssid") or "")
    wifi_ssid_matched = bool(obs.get("wifi_ssid_matched"))
    wifi_campus_ip = str(obs.get("wifi_campus_ip") or "")

    if mode in ("auto", "pppoe", "hybrid") and pppoe_connected and not force:
        return ("SKIP", "ALREADY_CONNECTED_PPPOE", "PPPoE '{0}' 已连接".format(pppoe_entry))

    if mode == "pppoe":
        if not eth_up:
            return ("SKIP", "ETHERNET_DOWN", "有线网卡 '{0}' 未连接，跳过 PPPoE 拨号".format(eth_name))
        return ("DIAL_PPPOE", "PPPOE_MODE", "PPPoE 模式：通过 '{0}' 拨号 '{1}'".format(eth_name, pppoe_entry))

    if mode == "hybrid":
        if eth_up:
            return ("DIAL_PPPOE", "HYBRID_ETHERNET_PPPOE", "Hybrid 模式：有线已连接，优先 PPPoE 拨号 '{0}'".format(pppoe_entry))
        if wifi_up:
            if not wifi_ssid_matched:
                return ("SKIP", "WIFI_NON_CAMPUS", "Wi-Fi '{0}' 不在校园网白名单内，跳过".format(wifi_ssid))
            if not wifi_campus_ip:
                return ("SKIP", "WIFI_NO_LAN_IP", "Wi-Fi '{0}' 尚未获取到 10.x IP，跳过".format(wifi_ssid))
            return ("PORTAL_WIFI", "HYBRID_WIFI_PORTAL", "Hybrid 模式：Wi-Fi '{0}' 网页认证".format(wifi_ssid))
        return ("SKIP", "NO_CAMPUS_LINK", "有线未接入且无校园网 Wi-Fi 连接")

    if mode == "portal":
        if enable_portal_eth and eth_up and eth_campus_ip:
            return ("PORTAL_ETHERNET", "PORTAL_ETHERNET", "Portal 模式：有线 '{0}' ({1})".format(eth_name, eth_campus_ip))
        if enable_portal_wifi and wifi_up and wifi_ssid_matched and wifi_campus_ip:
            return ("PORTAL_WIFI", "PORTAL_WIFI", "Portal 模式：Wi-Fi '{0}' ({1})".format(wifi_ssid, wifi_campus_ip))
        if enable_portal_eth and eth_up and not eth_campus_ip:
            return ("SKIP", "ETHERNET_NO_LAN_IP", "有线网卡 '{0}' 尚未获取到 10.x IP（Portal 模式不拨 PPPoE）".format(eth_name))
        if enable_portal_wifi and wifi_up and not wifi_ssid_matched:
            return ("SKIP", "WIFI_NON_CAMPUS", "Wi-Fi '{0}' 不在校园网白名单内，跳过".format(wifi_ssid))
        if enable_portal_wifi and wifi_up and not wifi_campus_ip:
            return ("SKIP", "WIFI_NO_LAN_IP", "Wi-Fi '{0}' 尚未获取到 10.x IP，跳过".format(wifi_ssid))
        return ("SKIP", "NO_CAMPUS_LINK", "无可用的校园网有线或 Wi-Fi 连接")

    # auto mode
    if eth_up:
        if enable_portal_eth and eth_campus_ip:
            return ("PORTAL_ETHERNET", "AUTO_ETHERNET_PORTAL", "有线 '{0}' 已获取 {1}，走网页认证".format(eth_name, eth_campus_ip))
        if enable_pppoe:
            return ("WAIT_OR_DIAL_PPPOE", "AUTO_ETHERNET_NO_DHCP", "有线 '{0}' 未获取到 10.x DHCP，准备探测/拨号 PPPoE".format(eth_name))
        return ("SKIP", "ETHERNET_NO_LAN_IP", "有线网卡 '{0}' 尚未获取到 10.x IP".format(eth_name))

    if enable_portal_wifi and wifi_up:
        if not wifi_ssid_matched:
            return ("SKIP", "WIFI_NON_CAMPUS", "Wi-Fi '{0}' 不在校园网白名单内，跳过".format(wifi_ssid))
        if not wifi_campus_ip:
            return ("SKIP", "WIFI_NO_LAN_IP", "Wi-Fi '{0}' 尚未获取到 10.x IP，跳过".format(wifi_ssid))
        return ("PORTAL_WIFI", "AUTO_WIFI_PORTAL", "Wi-Fi '{0}' 已获取 {1}，走网页认证".format(wifi_ssid, wifi_campus_ip))

    return ("SKIP", "NO_CAMPUS_LINK", "有线未接入且无校园网 Wi-Fi 连接")


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def make_ssl_context(insecure_tls):
    if insecure_tls:
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        return ctx
    return ssl.create_default_context()


def invoke_direct_http(url, timeout_sec=8, allow_redirect=True, insecure_tls=False):
    ctx = make_ssl_context(insecure_tls)
    handlers = [
        urllib.request.ProxyHandler({}),
        urllib.request.HTTPSHandler(context=ctx),
    ]
    if not allow_redirect:
        handlers.append(_NoRedirectHandler())
    opener = urllib.request.build_opener(*handlers)
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36"},
        method="GET",
    )
    try:
        with opener.open(req, timeout=timeout_sec) as resp:
            loc = resp.headers.get("Location", "") or ""
            body = resp.read().decode("utf-8", errors="replace")
            return {"status": resp.status, "location": loc, "body": body}
    except urllib.error.HTTPError as exc:
        loc = exc.headers.get("Location", "") if exc.headers else ""
        try:
            body = exc.read().decode("utf-8", errors="replace")
        except Exception:
            body = ""
        return {"status": exc.code, "location": loc or "", "body": body}
    except urllib.error.URLError as exc:
        if isinstance(exc.reason, ssl.SSLError):
            raise RuntimeError(
                "TLS 证书校验失败 ({0})。请安装/更新系统 ca-certificates，"
                "或在 config.json 中将 portal.insecureTls 设为 true。".format(exc.reason)
            )
        raise


def parse_jsonp(raw):
    if not raw:
        return None
    trim = raw.strip()
    start = trim.find("(")
    end = trim.rfind(")")
    if start >= 0 and end > start:
        return json.loads(trim[start + 1 : end])
    return json.loads(trim)


def read_sys_text(path):
    try:
        return path.read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return ""


def is_iface_up(iface_path):
    oper = read_sys_text(iface_path / "operstate").lower()
    if oper == "up":
        return True
    if oper in ("down", "lowerlayerdown", "notpresent", "dormant"):
        return False
    return read_sys_text(iface_path / "carrier") == "1"


def get_iface_speed(iface_path):
    raw = read_sys_text(iface_path / "speed")
    if raw and raw.lstrip("-").isdigit() and int(raw) > 0:
        return "{0} Mbps".format(raw)
    return "unknown"


def get_iface_addrs(iface_name):
    v4 = []
    v6 = []
    try:
        proc = subprocess.run(
            ["ip", "-o", "addr", "show", "dev", iface_name],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            universal_newlines=True,
            timeout=3,
        )
        if proc.returncode == 0:
            for line in proc.stdout.splitlines():
                m4 = re.search(r"\binet\s+(\d+\.\d+\.\d+\.\d+)/", line)
                if m4:
                    v4.append(m4.group(1))
                m6 = re.search(r"\binet6\s+([0-9a-fA-F:]+)/", line)
                if m6 and re.match(r"^[23][0-9a-fA-F]{3}:", m6.group(1)):
                    v6.append(m6.group(1))
            return v4, v6
    except Exception:
        pass

    try:
        proc = subprocess.run(
            ["ifconfig", iface_name],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            universal_newlines=True,
            timeout=3,
        )
        if proc.returncode == 0:
            for m in re.finditer(r"\binet(?:\s+addr:|\s+)(\d+\.\d+\.\d+\.\d+)\b", proc.stdout):
                v4.append(m.group(1))
    except Exception:
        pass
    return v4, v6


def resolve_ethernet_interface(configured_name):
    sys_net = Path("/sys/class/net")
    if not sys_net.exists():
        return None
    cfg_name = (configured_name or "").strip()
    if cfg_name and cfg_name.lower() != "auto":
        p = sys_net / cfg_name
        if p.exists():
            v4, _ = get_iface_addrs(cfg_name)
            return {"name": cfg_name, "up": is_iface_up(p), "speed": get_iface_speed(p), "ips": v4}
        return None

    candidates = []
    for p in sorted(sys_net.iterdir(), key=lambda x: x.name):
        name = p.name
        if is_excluded_wired_name(name):
            continue
        if read_sys_text(p / "type") != "1":
            continue
        if (p / "wireless").exists() or (p / "phy80211").exists():
            continue
        if not (p / "device").exists():
            continue
        v4, _ = get_iface_addrs(name)
        candidates.append({"name": name, "up": is_iface_up(p), "speed": get_iface_speed(p), "ips": v4})

    if not candidates:
        return None
    up_list = [c for c in candidates if c["up"]]
    for c in up_list:
        if any(ip.startswith("10.") for ip in c["ips"]):
            return c
    if up_list:
        return up_list[0]
    return candidates[0]


def get_wifi_ssid(iface_name):
    if shutil.which("nmcli"):
        try:
            proc = subprocess.run(
                ["nmcli", "-t", "-f", "DEVICE,ACTIVE,SSID", "dev", "wifi"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                universal_newlines=True,
                timeout=3,
            )
            if proc.returncode == 0:
                for line in proc.stdout.splitlines():
                    parts = line.split(":", 2)
                    if len(parts) == 3 and parts[0] == iface_name and parts[1] == "yes" and parts[2]:
                        return parts[2].strip()
        except Exception:
            pass
    if shutil.which("iwgetid"):
        try:
            proc = subprocess.run(
                ["iwgetid", "-r", iface_name],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                universal_newlines=True,
                timeout=3,
            )
            if proc.returncode == 0 and proc.stdout.strip():
                return proc.stdout.strip()
        except Exception:
            pass
    if shutil.which("iw"):
        try:
            proc = subprocess.run(
                ["iw", "dev", iface_name, "link"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                universal_newlines=True,
                timeout=3,
            )
            if proc.returncode == 0:
                m = re.search(r"^\s*SSID:\s*(.+)$", proc.stdout, re.MULTILINE)
                if m:
                    return m.group(1).strip()
        except Exception:
            pass
    return ""


def resolve_wifi_interface(configured_name):
    sys_net = Path("/sys/class/net")
    if not sys_net.exists():
        return None
    cfg_name = (configured_name or "").strip()
    targets = []
    if cfg_name and cfg_name.lower() != "auto":
        p = sys_net / cfg_name
        if p.exists():
            targets.append(p)
    else:
        for p in sorted(sys_net.iterdir(), key=lambda x: x.name):
            if (p / "wireless").exists() or (p / "phy80211").exists():
                targets.append(p)

    best = None
    for p in targets:
        name = p.name
        up = is_iface_up(p)
        ssid = get_wifi_ssid(name) if up else ""
        v4, _ = get_iface_addrs(name)
        item = {"name": name, "up": up, "ssid": ssid, "ips": v4}
        if up and ssid:
            return item
        if best is None or (up and not best["up"]):
            best = item
    return best


def is_nm_running():
    if not shutil.which("nmcli"):
        return False
    try:
        proc = subprocess.run(
            ["nmcli", "-t", "-f", "RUNNING", "general"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            universal_newlines=True,
            timeout=3,
        )
        return proc.returncode == 0 and proc.stdout.strip().lower() == "running"
    except Exception:
        return False


def get_active_pppoe_status(entry_name):
    if is_nm_running():
        try:
            proc = subprocess.run(
                ["nmcli", "-t", "-f", "NAME,TYPE,DEVICE", "connection", "show", "--active"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                universal_newlines=True,
                timeout=3,
            )
            if proc.returncode == 0:
                for line in proc.stdout.splitlines():
                    parts = line.split(":", 2)
                    if len(parts) == 3 and (parts[0] == entry_name or parts[1] == "pppoe"):
                        dev = parts[2] or "ppp0"
                        v4, v6 = get_iface_addrs(dev)
                        return {
                            "connected": True,
                            "entry": parts[0],
                            "device": dev,
                            "ipv4": v4[0] if v4 else "",
                            "ipv6": v6[0] if v6 else "",
                        }
        except Exception:
            pass

    sys_net = Path("/sys/class/net")
    if sys_net.exists():
        for p in sorted(sys_net.iterdir(), key=lambda x: x.name):
            if p.name.startswith("ppp"):
                v4, v6 = get_iface_addrs(p.name)
                if v4 or v6:
                    return {
                        "connected": True,
                        "entry": entry_name,
                        "device": p.name,
                        "ipv4": v4[0] if v4 else "",
                        "ipv6": v6[0] if v6 else "",
                    }
    return {"connected": False, "entry": entry_name, "device": "", "ipv4": "", "ipv6": ""}


def initialize_config_if_missing(root_dir):
    cfg_path = root_dir / "config.json"
    ex_path = root_dir / "config.example.json"
    if not cfg_path.exists():
        if ex_path.exists():
            shutil.copyfile(str(ex_path), str(cfg_path))
        else:
            raise RuntimeError("找不到配置文件: {0}（也未找到 {1}）".format(cfg_path, ex_path))
    return cfg_path


def load_config(root_dir):
    cfg_path = initialize_config_if_missing(root_dir)
    return json.loads(cfg_path.read_text(encoding="utf-8"))


def save_config(root_dir, config):
    cfg_path = root_dir / "config.json"
    cfg_path.write_text(json.dumps(config, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def write_log(log_file, level, message, echo=False):
    ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    line = "[{0}] [{1}] {2}".format(ts, level, message)
    log_file.parent.mkdir(parents=True, exist_ok=True)
    with log_file.open("a", encoding="utf-8") as fh:
        fh.write(line + "\n")
    if echo:
        print(line)


def cleanup_old_logs(logs_dir, retention_days):
    cutoff = time.time() - retention_days * 86400
    for p in logs_dir.glob("autonet-*.log"):
        try:
            if p.is_file() and p.stat().st_mtime < cutoff:
                p.unlink()
        except OSError:
            pass


def read_state(state_path):
    if state_path.exists():
        try:
            raw = state_path.read_text(encoding="utf-8").strip()
            if raw:
                return json.loads(raw)
        except Exception:
            pass
    return {}


def save_state(state_path, data):
    state_path.parent.mkdir(parents=True, exist_ok=True)
    state_path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def load_credentials(secret_path):
    if not secret_path.exists():
        raise RuntimeError("未找到凭据文件: {0} ，请运行 sudo bash setup-wizard.sh 进行配置。".format(secret_path))
    try:
        obj = json.loads(secret_path.read_text(encoding="utf-8"))
    except PermissionError:
        raise RuntimeError("无权读取凭据文件 {0}（需要 root 权限，请使用 sudo）。".format(secret_path))
    user = str(obj.get("user") or "").strip()
    password = str(obj.get("pass") or "")
    domain = str(obj.get("domain") or "").strip()
    if not user or not password:
        raise RuntimeError("凭据文件内容为空或不完整。")
    if password == "*" * 16:
        raise RuntimeError("凭据中保存的是星号占位符（****************），并非真实密码，请运行 sudo bash setup-wizard.sh 重新输入真实密码。")
    return {"user": user, "pass": password, "domain": domain}


def save_credentials(secret_path, user, password, domain=""):
    if not user:
        raise RuntimeError("账号不能为空。")
    if not password:
        raise RuntimeError("密码不能为空。")
    if password == "*" * 16:
        raise RuntimeError("检测到 16 个星号占位符（****************），请输入真实校园网密码。")

    secret_dir = secret_path.parent
    secret_dir.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(str(secret_dir), 0o700)
    except OSError:
        pass

    payload = json.dumps({"user": user, "pass": password, "domain": domain}, ensure_ascii=False, indent=2) + "\n"
    fd = os.open(str(secret_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(payload)
    finally:
        payload = ""
    try:
        os.chmod(str(secret_path), 0o600)
    except OSError:
        pass


def setup_wizard_interactive(root_dir, cred_only=False):
    config = load_config(root_dir)
    secret_path = root_dir / "secrets" / "credentials.json"

    if not cred_only:
        cur_mode = str(config.get("mode") or "auto")
        print("")
        print("================ 西电校园网自动认证配置向导 ================")
        print("当前工作模式: {0}".format(cur_mode))
        print("  [1] auto   - 智能自动（默认推荐：有线拿到 10.x 走网页认证，无 10.x 走 PPPoE；无有线走校园 Wi-Fi）")
        print("  [2] portal - 仅网页认证（实验室/教研室推荐：支持有线 + Wi-Fi，绝不拨 PPPoE）")
        print("  [3] pppoe  - 仅宿舍有线 PPPoE 拨号")
        print("  [4] hybrid - 有线固定走 PPPoE + 无线走校园 Wi-Fi 网页认证")
        choice = input("请选择工作模式 [1-4，直接回车保持 '{0}']: ".format(cur_mode)).strip()
        mode_map = {"1": "auto", "2": "portal", "3": "pppoe", "4": "hybrid"}
        if choice:
            if choice not in mode_map:
                raise RuntimeError("无效选择: {0}".format(choice))
            config["mode"] = mode_map[choice]

        portal_cfg = config.setdefault("portal", {})
        pppoe_cfg = config.setdefault("pppoe", {})
        if config["mode"] == "portal":
            print("")
            print(
                "Portal 模式接入开关（当前：有线={0}, Wi-Fi={1}）：".format(
                    portal_cfg.get("enableEthernet", True), portal_cfg.get("enableWifi", True)
                )
            )
            print("  [1] 有线 + Wi-Fi 都启用（推荐）")
            print("  [2] 仅启用有线网页认证")
            print("  [3] 仅启用 Wi-Fi 网页认证")
            sub = input("请选择 [1-3，直接回车保持当前设置]: ").strip()
            if sub == "1":
                portal_cfg["enableEthernet"] = True
                portal_cfg["enableWifi"] = True
            elif sub == "2":
                portal_cfg["enableEthernet"] = True
                portal_cfg["enableWifi"] = False
            elif sub == "3":
                portal_cfg["enableEthernet"] = False
                portal_cfg["enableWifi"] = True
            elif sub != "":
                raise RuntimeError("无效选择: {0}".format(sub))

        pppoe_cfg["enabled"] = config["mode"] in ("auto", "pppoe", "hybrid")

    print("")
    print("=== 录入西电校园网账号与密码 (权限 0600) ===")
    user = input("请输入校园网学号/账号（如 24001234567）: ").strip()
    if not user:
        raise RuntimeError("账号不能为空。")
    password = getpass.getpass("请输入校园网密码（输入内容隐藏，回车确认）: ")
    domain = input("运营商域后缀（普通校园网直接回车留空；电信输入 @dx / 联通 @lt / 移动 @yd）: ").strip()
    if domain and not domain.startswith("@"):
        domain = "@" + domain

    save_credentials(secret_path, user, password, domain)
    password = ""
    config["domain"] = domain
    save_config(root_dir, config)
    print("已保存配置至: {0} (mode={1})".format(root_dir / "config.json", config["mode"]))
    print("已安全保存凭据至: {0} (权限 0600)".format(secret_path))


def get_candidate_ac_ids(portal_url, portal_cfg, insecure_tls):
    items = []
    try:
        r1 = invoke_direct_http(portal_url + "/", timeout_sec=5, allow_redirect=False, insecure_tls=insecure_tls)
        loc = r1.get("location", "")
        m1 = re.search(r"ac_id=(\d+)", loc)
        if m1:
            items.append(m1.group(1))
        else:
            m2 = re.search(r"index_(\d+)\.html", loc)
            if m2:
                idx_ac_id = m2.group(1)
                idx_url = loc if loc.startswith("http") else "{0}/{1}".format(portal_url, loc.lstrip("/"))
                r2 = invoke_direct_http(idx_url, timeout_sec=5, allow_redirect=False, insecure_tls=insecure_tls)
                m3 = re.search(r"ac_id=(\d+)", r2.get("body", ""))
                items.append(m3.group(1) if m3 else idx_ac_id)
    except Exception:
        pass

    if portal_cfg.get("defaultAcId"):
        items.append(str(portal_cfg["defaultAcId"]))
    for x in portal_cfg.get("fallbackAcIds") or []:
        items.append(str(x))
    if not items:
        items.append("1")

    uniq = []
    for x in items:
        if x and x not in uniq:
            uniq.append(x)
    return uniq


def _update_ppp_secrets_file(path_str, user, password):
    p = Path(path_str)
    p.parent.mkdir(parents=True, exist_ok=True)
    existing = p.read_text(encoding="utf-8") if p.exists() else ""
    escaped_begin = re.escape(PPP_BEGIN_MARK)
    escaped_end = re.escape(PPP_END_MARK)
    cleaned = re.sub(
        r"(?ms)^" + escaped_begin + r".*?^" + escaped_end + r"\n?",
        "",
        existing,
    )
    safe_user = user.replace('"', '\\"')
    safe_pass = password.replace('"', '\\"')
    block = "{0}\n\"{1}\" * \"{2}\" *\n{3}\n".format(
        PPP_BEGIN_MARK, safe_user, safe_pass, PPP_END_MARK
    )
    new_text = cleaned.rstrip("\n")
    new_text = (new_text + "\n" + block) if new_text else block
    fd = os.open(str(p), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(new_text)
    try:
        os.chmod(str(p), 0o600)
    except OSError:
        pass


def dial_pppoe(entry_name, eth_name, full_user, password, force=False):
    if is_nm_running():
        exists_proc = subprocess.run(
            ["nmcli", "-t", "-f", "NAME", "connection", "show"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            universal_newlines=True,
            timeout=5,
        )
        existing_names = set(exists_proc.stdout.splitlines()) if exists_proc.returncode == 0 else set()
        if entry_name in existing_names:
            if force:
                subprocess.run(["nmcli", "connection", "down", entry_name], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=8)
            mod_cmd = [
                "nmcli", "connection", "modify", entry_name,
                "pppoe.parent", eth_name,
                "pppoe.username", full_user,
                "pppoe.password", password,
                "pppoe.password-flags", "0",
                "connection.autoconnect", "no",
            ]
            p_mod = subprocess.run(mod_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, timeout=8)
            if p_mod.returncode != 0:
                raise RuntimeError("更新 nmcli PPPoE 连接失败: {0}".format(p_mod.stderr.strip() or p_mod.stdout.strip()))
        else:
            add_cmd = [
                "nmcli", "connection", "add",
                "type", "pppoe",
                "con-name", entry_name,
                "ifname", "ppp0",
                "pppoe.parent", eth_name,
                "pppoe.username", full_user,
                "pppoe.password", password,
                "pppoe.password-flags", "0",
                "connection.autoconnect", "no",
            ]
            p_add = subprocess.run(add_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, timeout=8)
            if p_add.returncode != 0:
                raise RuntimeError("创建 nmcli PPPoE 连接失败: {0}".format(p_add.stderr.strip() or p_add.stdout.strip()))

        p_up = subprocess.run(
            ["nmcli", "connection", "up", entry_name],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            universal_newlines=True,
            timeout=25,
        )
        if p_up.returncode != 0:
            raise RuntimeError("nmcli PPPoE 拨号失败: {0}".format(p_up.stderr.strip() or p_up.stdout.strip()))
        return

    if shutil.which("pppd"):
        if force:
            subprocess.run(["poff", "xdu-pppoe"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
            time.sleep(1)
        peer_path = Path("/etc/ppp/peers/xdu-pppoe")
        peer_path.parent.mkdir(parents=True, exist_ok=True)
        peer_cfg = (
            "plugin rp-pppoe.so {0}\n"
            "user \"{1}\"\n"
            "noipdefault\n"
            "usepeerdns\n"
            "defaultroute\n"
            "replacedefaultroute\n"
            "persist\n"
            "noauth\n"
            "hide-password\n"
        ).format(eth_name, full_user.replace('"', '\\"'))
        fd = os.open(str(peer_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(peer_cfg)
        _update_ppp_secrets_file("/etc/ppp/chap-secrets", full_user, password)
        _update_ppp_secrets_file("/etc/ppp/pap-secrets", full_user, password)
        proc = subprocess.run(
            ["pppd", "call", "xdu-pppoe", "updetach"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            universal_newlines=True,
            timeout=25,
        )
        if proc.returncode != 0:
            raise RuntimeError("pppd 拨号失败 (rc={0}): {1}".format(proc.returncode, proc.stderr.strip() or proc.stdout.strip()))
        return

    raise RuntimeError("未检测到可用的 Linux PPPoE 客户端，请安装 NetworkManager (含 ppp) 或 ppp (pppd + rp-pppoe)。")


def cleanup_pppoe(entry_name):
    if shutil.which("nmcli"):
        try:
            subprocess.run(["nmcli", "connection", "down", entry_name], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=8)
            subprocess.run(["nmcli", "connection", "delete", entry_name], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=8)
        except Exception:
            pass
    if shutil.which("poff"):
        try:
            subprocess.run(["poff", "xdu-pppoe"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
        except Exception:
            pass
    peer_path = Path("/etc/ppp/peers/xdu-pppoe")
    if peer_path.exists():
        try:
            peer_path.unlink()
        except OSError:
            pass
    for sec in ("/etc/ppp/chap-secrets", "/etc/ppp/pap-secrets"):
        p = Path(sec)
        if p.exists():
            try:
                old = p.read_text(encoding="utf-8")
                cleaned = re.sub(
                    r"(?ms)^" + re.escape(PPP_BEGIN_MARK) + r".*?^" + re.escape(PPP_END_MARK) + r"\n?",
                    "",
                    old,
                )
                if cleaned != old:
                    p.write_text(cleaned, encoding="utf-8")
            except Exception:
                pass


def collect_observation(config):
    portal_cfg = config.get("portal") or {}
    pppoe_cfg = config.get("pppoe") or {}

    eth_cfg = str(portal_cfg.get("ethernetInterface") or "auto")
    if eth_cfg.lower() == "auto" and pppoe_cfg.get("ethernetInterface"):
        eth_cfg = str(pppoe_cfg.get("ethernetInterface") or "auto")
    eth = resolve_ethernet_interface(eth_cfg)
    eth_name = eth["name"] if eth else (eth_cfg if eth_cfg.lower() != "auto" else "有线以太网")
    eth_up = bool(eth and eth["up"])
    eth_campus_ip = next((ip for ip in (eth["ips"] if eth else []) if ip.startswith("10.")), "")

    wifi_cfg = str(portal_cfg.get("wifiInterface") or "auto")
    wifi = resolve_wifi_interface(wifi_cfg)
    allowed_ssids = portal_cfg.get("wifiSsids") or DEFAULT_WIFI_SSIDS
    wifi_up = bool(wifi and wifi["up"])
    wifi_ssid = wifi["ssid"] if wifi else ""
    wifi_ssid_matched = ssid_matches(wifi_ssid, allowed_ssids) if wifi_up else False
    wifi_campus_ip = next((ip for ip in (wifi["ips"] if wifi else []) if ip.startswith("10.")), "")

    pppoe_entry = str(pppoe_cfg.get("entryName") or "XDU-PPPoE")
    pppoe = get_active_pppoe_status(pppoe_entry)

    return {
        "eth": eth,
        "eth_name": eth_name,
        "eth_up": eth_up,
        "eth_campus_ip": eth_campus_ip,
        "wifi": wifi,
        "wifi_up": wifi_up,
        "wifi_ssid": wifi_ssid,
        "wifi_ssid_matched": wifi_ssid_matched,
        "wifi_campus_ip": wifi_campus_ip,
        "pppoe": pppoe,
        "pppoe_entry": pppoe_entry,
        "pppoe_connected": bool(pppoe["connected"]),
    }


def show_network_summary(root_dir):
    config = load_config(root_dir)
    obs = collect_observation(config)
    eth = obs["eth"]
    if eth:
        ip4 = obs["eth_campus_ip"] or (eth["ips"][0] if eth["ips"] else "(无)")
        print("有线网卡   : {0} | Status={1} | Speed={2} | IPv4={3}".format(
            eth["name"], "Up" if eth["up"] else "Down", eth["speed"], ip4
        ))
    else:
        print("有线网卡   : 未检测到可用有线网卡")

    wifi = obs["wifi"]
    if wifi:
        ssid_text = "{0} (校园网白名单={1})".format(wifi["ssid"], obs["wifi_ssid_matched"]) if wifi["ssid"] else "(未连接)"
        wip = obs["wifi_campus_ip"] or (wifi["ips"][0] if wifi["ips"] else "(无)")
        print("无线网卡   : {0} | Status={1} | SSID={2} | IPv4={3}".format(
            wifi["name"], "Up" if wifi["up"] else "Down", ssid_text, wip
        ))
    else:
        print("无线网卡   : 未检测到可用无线网卡")

    pppoe = obs["pppoe"]
    print("PPPoE 拨号 : 条目='{0}' | 已连接={1} | IPv4={2} | IPv6={3}".format(
        obs["pppoe_entry"], pppoe["connected"], pppoe["ipv4"], pppoe["ipv6"]
    ))


def run_auto_net(root_dir, force=False, manual=False, dry_run=False):
    config = load_config(root_dir)
    secret_path = root_dir / "secrets" / "credentials.json"
    state_path = root_dir / "state" / "last-state.json"
    logs_dir = root_dir / "logs"

    for d in (secret_path.parent, state_path.parent, logs_dir):
        d.mkdir(parents=True, exist_ok=True)

    lock_path = state_path.parent / "auto-net.lock"
    lock_fh = lock_path.open("w", encoding="utf-8")
    try:
        if fcntl is not None:
            try:
                fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                if manual or dry_run:
                    print("已有自动认证实例正在运行，本次跳过。")
                return 0

        log_file = logs_dir / ("autonet-{0}.log".format(datetime.now().strftime("%Y-%m")))
        cleanup_old_logs(logs_dir, int(config.get("logRetentionDays") or 60))
        state = read_state(state_path)
        prev_result = str(state.get("lastResult") or "")
        now_iso = datetime.now().astimezone().isoformat()
        echo = manual or dry_run

        try:
            obs = collect_observation(config)
            action, reason, detail = decide_action(config, obs, force=force)

            if action == "WAIT_OR_DIAL_PPPOE":
                pppoe_cfg = config.get("pppoe") or {}
                dhcp_wait = int(pppoe_cfg.get("dhcpWaitSeconds", 3))
                if not dry_run and dhcp_wait > 0 and obs["eth"]:
                    time.sleep(dhcp_wait)
                    v4_now, _ = get_iface_addrs(obs["eth"]["name"])
                    recheck_ip = next((ip for ip in v4_now if ip.startswith("10.")), "")
                    if recheck_ip:
                        obs["eth_campus_ip"] = recheck_ip
                        action = "PORTAL_ETHERNET"
                        reason = "AUTO_ETHERNET_PORTAL"
                        detail = "等待 {0}s 后有线获取到 {1}，走网页认证".format(dhcp_wait, recheck_ip)
                    else:
                        action = "DIAL_PPPOE"
                        reason = "AUTO_PPPOE_FALLBACK"
                        detail = "等待 {0}s 后仍无 10.x DHCP，走 PPPoE 拨号 '{1}'".format(dhcp_wait, obs["pppoe_entry"])
                else:
                    action = "DIAL_PPPOE"

            if action == "SKIP":
                state["lastCheckedAt"] = now_iso
                state["lastResult"] = reason
                save_state(state_path, state)
                if echo or prev_result != reason:
                    lvl = "INFO" if reason == "ALREADY_CONNECTED_PPPOE" else "SKIP"
                    write_log(log_file, lvl, "{0}: {1}".format(reason, detail), echo=echo)
                return 0

            if action in ("PORTAL_ETHERNET", "PORTAL_WIFI"):
                portal_cfg = config.get("portal") or {}
                portal_url = str(portal_cfg.get("url") or "https://w.xidian.edu.cn").rstrip("/")
                insecure_tls = bool(portal_cfg.get("insecureTls", False))
                iface_label = "Wi-Fi '{0}'".format(obs["wifi_ssid"]) if action == "PORTAL_WIFI" else "有线 '{0}'".format(obs["eth_name"])
                client_ip = obs["wifi_campus_ip"] if action == "PORTAL_WIFI" else obs["eth_campus_ip"]

                ts_ms = int(time.time() * 1000)
                info_url = "{0}/cgi-bin/rad_user_info?callback=jQuery11240_{1}&_={1}".format(portal_url, ts_ms)
                info_resp = invoke_direct_http(info_url, timeout_sec=6, insecure_tls=insecure_tls)
                info_obj = parse_jsonp(info_resp["body"])
                online_ip = str((info_obj or {}).get("online_ip") or "")
                is_online = bool(info_obj and str(info_obj.get("error") or "") == "ok" and online_ip)

                if is_online and not force:
                    state["lastCheckedAt"] = now_iso
                    state["lastResult"] = "ALREADY_ONLINE"
                    state["onlineIp"] = online_ip
                    state["channel"] = action
                    save_state(state_path, state)
                    if echo or prev_result != "ALREADY_ONLINE":
                        write_log(
                            log_file,
                            "INFO",
                            "ALREADY_ONLINE: {0} 已认证在线 (online_ip={1})，无需重复登录。".format(iface_label, online_ip),
                            echo=echo,
                        )
                    return 0

                cred = load_credentials(secret_path)
                domain_suffix = str(config.get("domain") or cred["domain"] or "")
                full_user = cred["user"] + domain_suffix

                if dry_run:
                    write_log(
                        log_file,
                        "DRYRUN",
                        "Dry-Run: 目标={0} | {1} IP={2} | Online={3} | CredLoaded=True (userLen={4})".format(
                            action, iface_label, client_ip, is_online, len(full_user)
                        ),
                        echo=True,
                    )
                    return 0

                ac_ids = get_candidate_ac_ids(portal_url, portal_cfg, insecure_tls)
                max_retries = int(config.get("maxRetries") or 3)
                retry_delay = int(config.get("retryDelaySeconds") or 5)
                post_delay = int(config.get("postConnectDelaySeconds") or 2)

                login_success = False
                used_ac_id = ""
                last_err_text = ""
                abort_msg = ""

                for attempt in range(1, max_retries + 1):
                    round_errors = []
                    round_e2620 = False
                    round_e2553 = False
                    for ac_id in ac_ids:
                        try:
                            ts = int(time.time() * 1000)
                            chal_qs = urllib.parse.urlencode(OrderedDict([
                                ("callback", "jQuery11240_{0}".format(ts)),
                                ("username", full_user),
                                ("ip", client_ip),
                                ("_", str(ts)),
                            ]))
                            chal_raw = invoke_direct_http(
                                "{0}/cgi-bin/get_challenge?{1}".format(portal_url, chal_qs),
                                timeout_sec=6,
                                insecure_tls=insecure_tls,
                            )
                            chal_obj = parse_jsonp(chal_raw["body"]) or {}
                            token = str(chal_obj.get("challenge") or "")
                            if not token:
                                round_errors.append("ac_id={0} get_challenge 未返回 challenge (error={1})".format(ac_id, chal_obj.get("error")))
                                continue

                            ap = build_auth_params(full_user, cred["pass"], client_ip, ac_id, token)
                            ts2 = int(time.time() * 1000)
                            login_qs = urllib.parse.urlencode(OrderedDict([
                                ("callback", "jQuery11240_{0}".format(ts2)),
                                ("action", "login"),
                                ("username", full_user),
                                ("password", "{MD5}" + ap["hmd5"]),
                                ("os", "Linux"),
                                ("name", "Linux"),
                                ("double_stack", "0"),
                                ("chksum", ap["chksum"]),
                                ("info", ap["info"]),
                                ("ac_id", str(ac_id)),
                                ("ip", client_ip),
                                ("n", "200"),
                                ("type", "1"),
                                ("_", str(ts2)),
                            ]))
                            login_raw = invoke_direct_http(
                                "{0}/cgi-bin/srun_portal?{1}".format(portal_url, login_qs),
                                timeout_sec=8,
                                insecure_tls=insecure_tls,
                            )
                            login_obj = parse_jsonp(login_raw["body"]) or {}
                            if (
                                str(login_obj.get("res") or "") == "ok"
                                or str(login_obj.get("error") or "") == "ok"
                                or str(login_obj.get("ecode") or "") == "0"
                            ):
                                login_success = True
                                used_ac_id = str(ac_id)
                                break

                            ec = str(login_obj.get("ecode") or "")
                            em = str(login_obj.get("error_msg") or "")
                            if ec == "E2620" or "E2620" in em or "online_num" in em:
                                round_e2620 = True
                            if ec == "E2553":
                                round_e2553 = True
                            round_errors.append(
                                "ac_id={0} 认证拒绝: res={1} error={2} ecode={3} msg={4}".format(
                                    ac_id, login_obj.get("res"), login_obj.get("error"), ec, em
                                )
                            )
                        except Exception as exc:
                            round_errors.append("ac_id={0} 请求异常: {1}".format(ac_id, exc))

                    if login_success:
                        break
                    last_err_text = " | ".join(round_errors)
                    write_log(log_file, "WARN", "认证第 {0}/{1} 轮未成功: {2}".format(attempt, max_retries, last_err_text), echo=echo)
                    if round_e2620:
                        abort_msg = "账号在线设备数已达上限 (E2620)，请前往 https://zfw.xidian.edu.cn 自助下线闲置设备后重试。({0})".format(last_err_text)
                        break
                    if round_e2553:
                        abort_msg = "校园网密码校验失败 (E2553)，请运行 sudo bash setup-wizard.sh 重新输入正确密码。({0})".format(last_err_text)
                        break
                    if attempt < max_retries:
                        time.sleep(retry_delay)

                cred = None
                if not login_success:
                    raise RuntimeError(abort_msg or "校园网 Srun4K 自动认证连续 {0} 轮失败: {1}".format(max_retries, last_err_text))

                time.sleep(post_delay)
                state["lastCheckedAt"] = now_iso
                state["lastAuthedAt"] = now_iso
                state["lastResult"] = "AUTHENTICATED"
                state["channel"] = action
                state["onlineIp"] = client_ip
                state["acId"] = used_ac_id
                save_state(state_path, state)
                write_log(log_file, "INFO", "AUTHENTICATED: {0} 校园网认证成功 (IP={1}, ac_id={2})。".format(iface_label, client_ip, used_ac_id), echo=echo)
                return 0

            if action == "DIAL_PPPOE":
                cred = load_credentials(secret_path)
                domain_suffix = str(config.get("domain") or cred["domain"] or "")
                full_user = cred["user"] + domain_suffix

                if dry_run:
                    write_log(
                        log_file,
                        "DRYRUN",
                        "Dry-Run: 目标=DIAL_PPPOE | 网卡='{0}'(Up) | 条目='{1}' | CredLoaded=True (userLen={2})".format(
                            obs["eth_name"], obs["pppoe_entry"], len(full_user)
                        ),
                        echo=True,
                    )
                    return 0

                max_retries = int(config.get("maxRetries") or 3)
                retry_delay = int(config.get("retryDelaySeconds") or 5)
                post_delay = int(config.get("postConnectDelaySeconds") or 2)

                last_dial_err = ""
                dial_ok = False
                for i in range(1, max_retries + 1):
                    try:
                        dial_pppoe(obs["pppoe_entry"], obs["eth_name"], full_user, cred["pass"], force=(force and i == 1))
                        dial_ok = True
                        break
                    except Exception as exc:
                        last_dial_err = str(exc)
                        write_log(log_file, "WARN", "PPPoE 拨号 '{0}' 第 {1}/{2} 次失败: {3}".format(obs["pppoe_entry"], i, max_retries, last_dial_err), echo=echo)
                        if i < max_retries:
                            time.sleep(retry_delay)

                cred = None
                if not dial_ok:
                    raise RuntimeError("PPPoE 拨号 '{0}' 连续 {1} 次失败: {2}".format(obs["pppoe_entry"], max_retries, last_dial_err))

                time.sleep(post_delay)
                pppoe_now = get_active_pppoe_status(obs["pppoe_entry"])
                state["lastCheckedAt"] = now_iso
                state["lastAuthedAt"] = now_iso
                state["lastResult"] = "DIALED"
                state["channel"] = "DIAL_PPPOE"
                state["onlineIp"] = pppoe_now["ipv4"]
                state["lastIPv6"] = pppoe_now["ipv6"]
                save_state(state_path, state)
                write_log(
                    log_file,
                    "INFO",
                    "DIALED: PPPoE '{0}' 拨号成功 (IPv4={1}, IPv6={2})。".format(obs["pppoe_entry"], pppoe_now["ipv4"], pppoe_now["ipv6"]),
                    echo=echo,
                )
                return 0
        except Exception as exc:
            err_msg = str(exc)
            try:
                st = read_state(state_path)
                st["lastCheckedAt"] = datetime.now().astimezone().isoformat()
                st["lastResult"] = "ERROR: " + err_msg
                save_state(state_path, st)
            except Exception:
                pass
            write_log(log_file, "ERROR", "自动认证异常: " + err_msg, echo=True)
            return 1
    finally:
        if fcntl is not None:
            try:
                fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)
            except Exception:
                pass
        lock_fh.close()


def main():
    parser = argparse.ArgumentParser(description="Xidian University Campus Auto-Net (Ethernet / Wi-Fi / PPPoE) for Linux")
    parser.add_argument(
        "--root",
        default=str(Path(__file__).resolve().parent.parent),
        help="Root directory of the xdu-auto-net installation",
    )
    parser.add_argument("--force", action="store_true", help="Force portal login or PPPoE redial")
    parser.add_argument("--manual", action="store_true", help="Echo log lines to stdout")
    parser.add_argument("--dry-run", action="store_true", help="Inspect interfaces, mode decision, and credentials without connecting")
    parser.add_argument("--setup", action="store_true", help="Run interactive mode + credential wizard")
    parser.add_argument("--set-cred", action="store_true", help="Update credentials only")
    parser.add_argument("--show-net", action="store_true", help="Print wired, Wi-Fi, and PPPoE summary")
    parser.add_argument("--cleanup-pppoe", action="store_true", help="Remove managed PPPoE profiles/secrets")
    args = parser.parse_args()

    root_dir = Path(args.root).resolve()
    if args.show_net:
        show_network_summary(root_dir)
        return 0
    if args.cleanup_pppoe:
        cfg = load_config(root_dir)
        entry = str((cfg.get("pppoe") or {}).get("entryName") or "XDU-PPPoE")
        cleanup_pppoe(entry)
        return 0
    if args.setup:
        setup_wizard_interactive(root_dir, cred_only=False)
        return 0
    if args.set_cred:
        setup_wizard_interactive(root_dir, cred_only=True)
        return 0
    return run_auto_net(root_dir, force=args.force, manual=args.manual, dry_run=args.dry_run)


if __name__ == "__main__":
    sys.exit(main())
