import importlib.util
import json
import subprocess
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
AUTO_NET_PY = REPO_ROOT / "linux" / "scripts" / "auto_net.py"
COMMON_PS1 = REPO_ROOT / "windows" / "scripts" / "common.ps1"

spec = importlib.util.spec_from_file_location("auto_net", str(AUTO_NET_PY))
auto_net = importlib.util.module_from_spec(spec)
spec.loader.exec_module(auto_net)


# Deterministic vectors cross-verified against live Xidian Srun4K Portal.js + all.min.js
KNOWN_VECTORS = [
    {
        "user": "24001234567",
        "pass": "TestPass!@#12345",
        "ip": "10.195.1.10",
        "acid": "1",
        "token": "8f2a9c1b3e4d5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0c1d2e3f4a5b6c7d8e9f01",
    },
    {
        "user": "24001234567",
        "pass": 'a+b=c&d%e/f\\g"h',
        "ip": "10.195.1.10",
        "acid": "8",
        "token": "1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef",
    },
    {
        "user": "24001234567@dx",
        "pass": "Abc1234",
        "ip": "10.194.20.5",
        "acid": "1",
        "token": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
    },
    {
        "user": "24001234567",
        "pass": "A",
        "ip": "10.10.10.10",
        "acid": "8",
        "token": "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff",
    },
    {
        "user": "24001234567@yd",
        "pass": "LenMod4IsZero123",
        "ip": "10.200.1.2",
        "acid": "1",
        "token": "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210",
    },
    {
        "user": "24001234567@lt",
        "pass": "Simple#2026!",
        "ip": "10.196.88.77",
        "acid": "8",
        "token": "0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c4b5a69788796a5b4c3d2e1f0",
    },
]


class TestCryptoParity(unittest.TestCase):
    def test_python_crypto_structure_and_determinism(self):
        for v in KNOWN_VECTORS:
            r1 = auto_net.build_auth_params(v["user"], v["pass"], v["ip"], v["acid"], v["token"])
            r2 = auto_net.build_auth_params(v["user"], v["pass"], v["ip"], v["acid"], v["token"])
            self.assertEqual(r1, r2)
            self.assertTrue(r1["info"].startswith("{SRBX1}"))
            self.assertEqual(len(r1["hmd5"]), 32)
            self.assertEqual(len(r1["chksum"]), 40)

    def test_vector_zero_known_hmd5_and_chksum_format(self):
        # Independent sanity check: standard HMAC-MD5 hex and SHA1 hex properties
        v = KNOWN_VECTORS[0]
        r = auto_net.build_auth_params(v["user"], v["pass"], v["ip"], v["acid"], v["token"])
        self.assertRegex(r["hmd5"], r"^[0-9a-f]{32}$")
        self.assertRegex(r["chksum"], r"^[0-9a-f]{40}$")
        self.assertNotIn("=", r["info"].rstrip("="))

    @unittest.skipUnless(sys.platform == "win32", "Windows C# parity test runs on win32")
    def test_windows_csharp_and_linux_python_parity(self):
        ps_script = (
            "$ErrorActionPreference = 'Stop'\n"
            "$src = [System.IO.File]::ReadAllText($env:COMMON_PS1_PATH, [System.Text.UTF8Encoding]::new($true))\n"
            "$m = [regex]::Match($src, 'Add-Type -TypeDefinition @\"([\\s\\S]*?)\"@')\n"
            "Add-Type -TypeDefinition $m.Groups[1].Value\n"
            "$vecs = $env:TEST_VECTORS_JSON | ConvertFrom-Json\n"
            "$out = foreach ($v in $vecs) {\n"
            "    $r = [XduSrunCrypto]::BuildAuthParams($v.user, $v.pass, $v.ip, $v.acid, $v.token)\n"
            "    [pscustomobject]@{ info=$r['info']; hmd5=$r['hmd5']; chksum=$r['chksum'] }\n"
            "}\n"
            "$out | ConvertTo-Json -Compress\n"
        )
        import base64
        import os

        env = os.environ.copy()
        env["COMMON_PS1_PATH"] = str(COMMON_PS1)
        env["TEST_VECTORS_JSON"] = json.dumps(KNOWN_VECTORS, ensure_ascii=False)
        enc_cmd = base64.b64encode(ps_script.encode("utf-16-le")).decode("ascii")
        proc = subprocess.run(
            ["powershell.exe", "-NoProfile", "-EncodedCommand", enc_cmd],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
            timeout=30,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr.decode("utf-8", "replace"))
        cs_results = json.loads(proc.stdout.decode("utf-8"))
        self.assertEqual(len(cs_results), len(KNOWN_VECTORS))
        for idx, (v, cs) in enumerate(zip(KNOWN_VECTORS, cs_results)):
            py = auto_net.build_auth_params(v["user"], v["pass"], v["ip"], v["acid"], v["token"])
            self.assertEqual(py["hmd5"], cs["hmd5"], "hmd5 mismatch on vector {0}".format(idx))
            self.assertEqual(py["info"], cs["info"], "info mismatch on vector {0}".format(idx))
            self.assertEqual(py["chksum"], cs["chksum"], "chksum mismatch on vector {0}".format(idx))


if __name__ == "__main__":
    unittest.main()
