#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Repository integrity checks: encodings, line endings, syntax, and privacy sanitization."""

import ast
import json
import py_compile
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

SKIP_DIRS = {".git", "__pycache__", "secrets", "logs", "state", "backup", "dist"}

PRIVACY_PATTERNS = [
    r"26071213504",
    r"mmddskq",
    r"ddns",
    r"C:\\Users\\hp",
    r"10\.195\.171\.201",
    r"10\.194\.124\.136",
    r"f8:ed:fc",
    r"Cloudflare",
    r"skq04",
    r"skqfly-win",
    r"skqfly-space",
    r"skqfly-nas",
    r"SKQ-Auto",
    r"SKQ_AUTO",
]
PRIVACY_RE = re.compile("|".join(PRIVACY_PATTERNS), re.IGNORECASE)
PRIVACY_EXEMPT = {"LICENSE", "tests/check_repo.py"}


def iter_repo_files():
    for p in sorted(REPO_ROOT.rglob("*")):
        if not p.is_file():
            continue
        rel = p.relative_to(REPO_ROOT).as_posix()
        if any(part in SKIP_DIRS for part in p.relative_to(REPO_ROOT).parts):
            continue
        yield p, rel


def check_encoding_and_eol():
    errors = []
    for p, rel in iter_repo_files():
        data = p.read_bytes()
        has_bom = data.startswith(b"\xef\xbb\xbf")
        has_cr = b"\r" in data

        # Validate UTF-8 decodability
        try:
            data[3:].decode("utf-8") if has_bom else data.decode("utf-8")
        except UnicodeDecodeError as exc:
            errors.append("{0}: invalid UTF-8: {1}".format(rel, exc))
            continue

        if rel.startswith("windows/") and p.suffix == ".ps1":
            if not has_bom:
                errors.append("{0}: Windows .ps1 must have UTF-8 BOM".format(rel))
            # Check for bare LF not preceded by CR
            if re.search(rb"(?<!\r)\n", data):
                errors.append("{0}: Windows .ps1 must use CRLF".format(rel))
        elif rel.startswith("windows/") and p.suffix in (".bat", ".json"):
            if has_bom:
                errors.append("{0}: Windows {1} must NOT have BOM".format(rel, p.suffix))
            if re.search(rb"(?<!\r)\n", data):
                errors.append("{0}: Windows {1} must use CRLF".format(rel, p.suffix))
        else:
            if has_bom:
                errors.append("{0}: must NOT have UTF-8 BOM".format(rel))
            if has_cr:
                errors.append("{0}: must use pure LF (found CR)".format(rel))

        if p.suffix == ".json":
            try:
                json.loads((data[3:] if has_bom else data).decode("utf-8"))
            except Exception as exc:
                errors.append("{0}: invalid JSON: {1}".format(rel, exc))

    return errors


def check_python():
    errors = []
    py_files = [
        REPO_ROOT / "linux" / "scripts" / "auto_net.py",
        REPO_ROOT / "tests" / "test_crypto_parity.py",
        REPO_ROOT / "tests" / "test_state_machine.py",
        REPO_ROOT / "tests" / "check_repo.py",
    ]
    tmp_pyc = Path(tempfile.gettempdir()) / "xdu_auto_net_check.pyc"
    for pf in py_files:
        try:
            py_compile.compile(str(pf), cfile=str(tmp_pyc), doraise=True)
        except Exception as exc:
            errors.append("{0}: py_compile failed: {1}".format(pf.name, exc))
            continue
        finally:
            if tmp_pyc.exists():
                tmp_pyc.unlink()

        if pf.name == "auto_net.py":
            tree = ast.parse(pf.read_text(encoding="utf-8"), filename=str(pf))
            for node in ast.walk(tree):
                tname = type(node).__name__
                if tname in ("NamedExpr", "Match", "TryStar"):
                    errors.append("auto_net.py: unsupported Python 3.6 AST node {0}".format(tname))
                if tname == "FunctionDef" and getattr(node.args, "posonlyargs", []):
                    errors.append("auto_net.py: positional-only args not supported in Python 3.6")
    return errors


def check_shell():
    errors = []
    bash_exe = shutil.which("bash")
    if not bash_exe:
        print("INFO: bash not found, skipping bash -n")
        return errors
    for sh in sorted((REPO_ROOT / "linux").glob("*.sh")):
        proc = subprocess.run([bash_exe, "-n"], input=sh.read_bytes(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if proc.returncode != 0:
            errors.append("{0}: bash -n failed: {1}".format(sh.name, proc.stderr.decode("utf-8", "replace")))
    return errors


def check_powershell():
    errors = []
    if sys.platform != "win32":
        return errors
    ps_exe = shutil.which("powershell.exe")
    if not ps_exe:
        return errors
    script = (
        "$ErrorActionPreference = 'Stop'\n"
        "$dir = $env:WIN_SCRIPTS_DIR\n"
        "Get-ChildItem -LiteralPath $dir -Filter '*.ps1' | ForEach-Object {\n"
        "    $t = $null; $e = $null\n"
        "    [void][System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$t, [ref]$e)\n"
        "    if ($e -and $e.Count -gt 0) { throw \"Parse error in $($_.Name): $($e[0].Message)\" }\n"
        "}\n"
    )
    import os

    env = os.environ.copy()
    env["WIN_SCRIPTS_DIR"] = str(REPO_ROOT / "windows" / "scripts")
    proc = subprocess.run(
        [ps_exe, "-NoProfile", "-Command", "-"],
        input=script.encode("utf-8"),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
    )
    if proc.returncode != 0:
        errors.append("PowerShell AST check failed: {0}".format(proc.stderr.decode("utf-8", "replace")))
    return errors


def check_privacy():
    errors = []
    for p, rel in iter_repo_files():
        if rel in PRIVACY_EXEMPT:
            continue
        raw = p.read_bytes()
        if raw.startswith(b"\xef\xbb\xbf"):
            raw = raw[3:]
        text = raw.decode("utf-8")
        for m in PRIVACY_RE.finditer(text):
            errors.append("{0}: privacy/leak pattern matched '{1}'".format(rel, m.group(0)))
    return errors


def main():
    all_errors = []
    all_errors.extend(check_encoding_and_eol())
    all_errors.extend(check_python())
    all_errors.extend(check_shell())
    all_errors.extend(check_powershell())
    all_errors.extend(check_privacy())

    if all_errors:
        for err in all_errors:
            print("FAIL: " + err, file=sys.stderr)
        return 1
    print("ALL REPO CHECKS PASSED.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
