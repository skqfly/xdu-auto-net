import importlib.util
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
AUTO_NET_PY = REPO_ROOT / "linux" / "scripts" / "auto_net.py"

spec = importlib.util.spec_from_file_location("auto_net", str(AUTO_NET_PY))
auto_net = importlib.util.module_from_spec(spec)
spec.loader.exec_module(auto_net)


def make_config(mode="auto", enable_eth=True, enable_wifi=True, pppoe_enabled=True):
    return {
        "mode": mode,
        "portal": {
            "url": "https://w.xidian.edu.cn",
            "enableEthernet": enable_eth,
            "enableWifi": enable_wifi,
            "wifiSsids": ["stu-xdwlan", "tea-xdwlan", "xdwlan", "stu-wlan"],
        },
        "pppoe": {
            "enabled": pppoe_enabled,
            "entryName": "XDU-PPPoE",
            "dhcpWaitSeconds": 3,
        },
    }


def make_obs(**kwargs):
    obs = {
        "pppoe_connected": False,
        "pppoe_entry": "XDU-PPPoE",
        "eth_name": "eth0",
        "eth_up": False,
        "eth_campus_ip": "",
        "wifi_up": False,
        "wifi_ssid": "",
        "wifi_ssid_matched": False,
        "wifi_campus_ip": "",
    }
    obs.update(kwargs)
    return obs


class TestSsidAndInterfaceHelpers(unittest.TestCase):
    def test_ssid_whitelist(self):
        allowed = ["stu-xdwlan", "tea-xdwlan", "xdwlan", "stu-wlan"]
        self.assertTrue(auto_net.ssid_matches("stu-xdwlan", allowed))
        self.assertTrue(auto_net.ssid_matches("STU-XDWLAN", allowed))
        self.assertTrue(auto_net.ssid_matches("xdwlan", allowed))
        self.assertFalse(auto_net.ssid_matches("MyHomeWiFi", allowed))
        self.assertFalse(auto_net.ssid_matches("", allowed))
        self.assertTrue(auto_net.ssid_matches("AnyCampusWifi", ["*"]))
        self.assertFalse(auto_net.ssid_matches("", ["*"]))

    def test_excluded_wired_names(self):
        for bad in ("lo", "wlan0", "wlp3s0", "docker0", "br-1234", "vethabc", "tailscale0", "tun0", "wg0", "Meta"):
            self.assertTrue(auto_net.is_excluded_wired_name(bad), bad)
        for good in ("eth0", "enp3s0", "eno1", "enx00e04c680001"):
            self.assertFalse(auto_net.is_excluded_wired_name(good), good)


class TestRoutingStateMachine(unittest.TestCase):
    def test_auto_wired_dhcp_uses_ethernet_portal(self):
        cfg = make_config("auto")
        obs = make_obs(eth_up=True, eth_campus_ip="10.195.1.20", wifi_up=True, wifi_ssid="stu-xdwlan", wifi_ssid_matched=True, wifi_campus_ip="10.196.2.3")
        action, reason, _ = auto_net.decide_action(cfg, obs)
        self.assertEqual(action, "PORTAL_ETHERNET")
        self.assertEqual(reason, "AUTO_ETHERNET_PORTAL")

    def test_auto_wired_without_dhcp_falls_back_to_pppoe(self):
        cfg = make_config("auto")
        obs = make_obs(eth_up=True, eth_campus_ip="")
        action, reason, _ = auto_net.decide_action(cfg, obs)
        self.assertEqual(action, "WAIT_OR_DIAL_PPPOE")
        self.assertEqual(reason, "AUTO_ETHERNET_NO_DHCP")

    def test_auto_wifi_campus_uses_wifi_portal(self):
        cfg = make_config("auto")
        obs = make_obs(eth_up=False, wifi_up=True, wifi_ssid="stu-xdwlan", wifi_ssid_matched=True, wifi_campus_ip="10.195.8.9")
        action, reason, _ = auto_net.decide_action(cfg, obs)
        self.assertEqual(action, "PORTAL_WIFI")
        self.assertEqual(reason, "AUTO_WIFI_PORTAL")

    def test_auto_wifi_home_network_skips_silently(self):
        cfg = make_config("auto")
        obs = make_obs(eth_up=False, wifi_up=True, wifi_ssid="Home5G", wifi_ssid_matched=False, wifi_campus_ip="10.0.0.5")
        action, reason, _ = auto_net.decide_action(cfg, obs)
        self.assertEqual(action, "SKIP")
        self.assertEqual(reason, "WIFI_NON_CAMPUS")

    def test_portal_mode_never_dials_pppoe(self):
        cfg = make_config("portal")
        obs = make_obs(eth_up=True, eth_campus_ip="")
        action, reason, _ = auto_net.decide_action(cfg, obs)
        self.assertEqual(action, "SKIP")
        self.assertEqual(reason, "ETHERNET_NO_LAN_IP")

    def test_portal_mode_ethernet_disabled_uses_wifi(self):
        cfg = make_config("portal", enable_eth=False, enable_wifi=True)
        obs = make_obs(eth_up=True, eth_campus_ip="10.195.1.20", wifi_up=True, wifi_ssid="tea-xdwlan", wifi_ssid_matched=True, wifi_campus_ip="10.194.2.9")
        action, reason, _ = auto_net.decide_action(cfg, obs)
        self.assertEqual(action, "PORTAL_WIFI")
        self.assertEqual(reason, "PORTAL_WIFI")

    def test_pppoe_mode_ignores_wifi(self):
        cfg = make_config("pppoe")
        obs = make_obs(eth_up=False, wifi_up=True, wifi_ssid="stu-xdwlan", wifi_ssid_matched=True, wifi_campus_ip="10.195.5.6")
        action, reason, _ = auto_net.decide_action(cfg, obs)
        self.assertEqual(action, "SKIP")
        self.assertEqual(reason, "ETHERNET_DOWN")

    def test_hybrid_mode_wired_pppoe_wireless_wifi(self):
        cfg = make_config("hybrid")
        obs_wired = make_obs(eth_up=True, eth_campus_ip="10.195.1.1")
        action, reason, _ = auto_net.decide_action(cfg, obs_wired)
        self.assertEqual(action, "DIAL_PPPOE")
        self.assertEqual(reason, "HYBRID_ETHERNET_PPPOE")

        obs_wifi = make_obs(eth_up=False, wifi_up=True, wifi_ssid="stu-xdwlan", wifi_ssid_matched=True, wifi_campus_ip="10.195.3.4")
        action2, reason2, _ = auto_net.decide_action(cfg, obs_wifi)
        self.assertEqual(action2, "PORTAL_WIFI")
        self.assertEqual(reason2, "HYBRID_WIFI_PORTAL")

    def test_already_connected_pppoe_skips_unless_forced(self):
        cfg = make_config("auto")
        obs = make_obs(pppoe_connected=True, eth_up=True)
        action, reason, _ = auto_net.decide_action(cfg, obs, force=False)
        self.assertEqual(action, "SKIP")
        self.assertEqual(reason, "ALREADY_CONNECTED_PPPOE")

        action_f, _, _ = auto_net.decide_action(cfg, obs, force=True)
        self.assertEqual(action_f, "WAIT_OR_DIAL_PPPOE")


if __name__ == "__main__":
    unittest.main()
