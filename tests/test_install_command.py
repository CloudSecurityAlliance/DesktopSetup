#!/usr/bin/env python3
"""Every documented macOS command fails when its download fails (#222).

`bash -c "$(curl ...)"` runs an empty program and exits 0 when curl fails, so a script or an AI
agent that checked the exit status saw a success. The commands now download first and run second.

Each command is run as written, from README.md, ENGINEERING.md, the scripts' own headers and the
commands they print, with a stand-in curl. Checked: a failed download exits non-zero and runs
nothing, even when part of the script arrived; a good one runs with its arguments, CSA_DEBUG and
stdin intact. `--self-test` (ADR-005) runs the old form through the same check.

    python3 tests/test_install_command.py [--self-test]
"""
from __future__ import annotations

import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
RAW = "raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/"


def _posix_bash() -> str:
    r"""Absolute path to a POSIX bash, never a bare "bash": on Windows that resolves to
    C:\Windows\System32\bash.exe, the WSL launcher. The same helper as the other tests."""
    override = os.environ.get("CSA_TEST_BASH")
    if override:
        return override
    if os.name != "nt":
        return "/bin/bash"
    for candidate in (r"C:\Program Files\Git\bin\bash.exe",
                      r"C:\Program Files\Git\usr\bin\bash.exe"):
        if os.path.exists(candidate):
            return candidate
    found = shutil.which("bash")
    if found and "System32" not in found:
        return found
    raise SystemExit("no POSIX bash found - install Git for Windows, or set CSA_TEST_BASH")


BASH = _posix_bash()


CURL = """#!/bin/sh
case "$CURL_MODE" in
  ok) printf '%s\\n' 'echo "RAN args=$* debug=${CSA_DEBUG:-}"; read -r answer; echo "ANSWER $answer"' ;;
  partial) echo 'echo RAN-PARTIAL'; exit 18 ;;
  *) exit 22 ;;
esac
"""


def commands() -> list[tuple[str, str]]:
    found = []
    for path in [ROOT / "README.md", ROOT / "ENGINEERING.md", *sorted((ROOT / "scripts").glob("*.sh"))]:
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            command = line.lstrip("# ").strip() if path.suffix == ".sh" else line.strip()
            if RAW in command and "curl" in command and "bash -c" in command:
                if command.startswith("echo "):  # one the script prints: take what it would print
                    command = subprocess.run([BASH, "-c", command], capture_output=True,
                                             text=True).stdout.strip()
                found.append((f"{path.name}:{number}", command))
        if path.suffix == ".sh":
            text = path.read_text(encoding="utf-8")
            hint = re.search(r"^csa_debug_hint\(\) \{\n.*?^\}\n", text, re.S | re.M)
            if hint:
                script = (f'CSA_RAW_BASE=https://{RAW}HEAD/scripts\nSCRIPT_LABEL={path.name}\n'
                          "info() { :; }\n" + hint.group(0) + "csa_debug_hint\n")
                env = {k: v for k, v in os.environ.items() if not k.startswith("CSA_LOG")}
                out = subprocess.run([BASH, "-c", script], capture_output=True, text=True, env=env).stdout
                lines = [ln.strip() for ln in out.splitlines() if "curl" in ln]
                found.append((f"{path.name} hint", lines[0] if len(lines) == 1 else f"echo bad hint: {lines}"))
    return found


def problems(command: str) -> list[str]:
    bad = []
    with tempfile.TemporaryDirectory(prefix="csa-command-") as t:
        fake = pathlib.Path(t) / "curl"
        fake.write_text(CURL, encoding="utf-8")
        fake.chmod(0o755)

        def go(mode: str) -> tuple[int, str]:
            env = {**os.environ, "CURL_MODE": mode, "PATH": f"{t}{os.pathsep}{os.environ['PATH']}"}
            env.pop("CSA_DEBUG", None)
            r = subprocess.run([BASH, "-c", command], input="yes\n", capture_output=True, text=True,
                               env=env, timeout=30)
            return r.returncode, r.stdout + r.stderr

        for mode in ("fails", "partial"):
            rc, out = go(mode)
            if rc == 0:
                bad.append(f"exits 0 when the download {mode}")
            if "RAN" in out:
                bad.append(f"runs something when the download {mode}")
        rc, out = go("ok")
        args = "ORG/REPO" if "ORG/REPO" in command else ""
        args = "CloudSecurityAlliance-Internal/Training-Documentation" if "Training-" in command else args
        want = f"RAN args={args} debug={'1' if 'CSA_DEBUG=1' in command else ''}\nANSWER yes\n"
        if rc != 0 or not re.sub(r"args=CloudSecurityAlliance-Internal/\S+", f"args={args}", out) == want:
            bad.append(f"a good download gave exit {rc}: {out!r}")
    return bad


def main() -> int:
    if "--self-test" in sys.argv:
        old = f'bash -c "$(curl -fsSL https://{RAW}HEAD/scripts/macos-ai-tools.sh)"'
        found = problems(old)
        want = {"exits 0 when the download fails", "runs something when the download partial"}
        ok = want <= set(found)
        print(f"  {'ok  ' if ok else 'FAIL'}  the old command: {found}")
        print("self-test " + ("passed" if ok else "FAILED"))
        return 0 if ok else 1
    all_commands, failed = commands(), 0
    # Found on 2026-12-21. Fewer means the search has stopped seeing some; more is fine.
    if len(all_commands) < 28:
        print(f"  FAIL  found only {len(all_commands)} commands")
        failed += 1
    for where, command in all_commands:
        bad = problems(command)
        failed += bool(bad)
        print(f"  {'FAIL' if bad else 'ok  '}  {where}" + (f": {'; '.join(bad)}" if bad else ""))
    print(f"\n{'FAILED: ' + str(failed) if failed else 'all ' + str(len(all_commands)) + ' command(s) passed'}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
