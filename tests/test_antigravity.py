#!/usr/bin/env python3
"""Antigravity CLI (agy) is installed with Google's install script, and kept only when Google signed it (#167).

The functions are extracted from the shipping scripts, not copied. curl hands bash a stand-in installer that
writes a stand-in agy; codesign is a stand-in that answers as told and records the requirement it was asked.

What this does not prove: that codesign accepts the real agy. CI's fresh-mac job installs it on a real Mac
and asks (.github/workflows/fresh-mac.yml).

    python3 tests/test_antigravity.py
"""
from __future__ import annotations

import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile


def _posix_bash() -> str:
    r"""Absolute path to a POSIX bash, never a bare "bash": on Windows that resolves to
    C:\Windows\System32\bash.exe, the WSL launcher. Git Bash is preferred; CSA_TEST_BASH
    overrides. The same helper as the other tests/*.py files."""
    override = os.environ.get("CSA_TEST_BASH")
    if override:
        return override
    if os.name != "nt":
        return "/bin/bash"
    # usr\bin first: Git\bin\bash.exe is a launcher that puts /mingw64/bin:/usr/bin
    # ahead of the PATH it is given, so a stub curl, sed or brew there was hidden behind the
    # real one, and a "stubbed" download fetched and ran the real script. usr\bin\bash.exe
    # keeps PATH as given. Measured on Git for Windows, Windows 11, 2026-12-23 (#163).
    for candidate in (r"C:\Program Files\Git\usr\bin\bash.exe",
                      r"C:\Program Files\Git\bin\bash.exe"):
        if os.path.exists(candidate):
            return candidate
    found = shutil.which("bash")
    if found and "System32" not in found:      # never the WSL launcher
        return found
    raise SystemExit("no POSIX bash found - install Git for Windows, or set CSA_TEST_BASH")


BASH = _posix_bash()
SCRIPTS = pathlib.Path(__file__).resolve().parent.parent / "scripts"

DRIVER = r"""set -euo pipefail
cd "$HOME"
say() { echo "$*" >> "$HOME/log"; }
info() { :; }
warn() { say "warn: $*"; }
csa_todo_add() { say "todo $1: $2"; }
get_version() { echo 1; }
has_command() { command -v "$1" >/dev/null 2>&1; }
codesign() { say "codesign $*"; [[ "@@SIGNED@@" == yes ]]; }
curl() {
  say "download $*"
  case "@@MODE@@" in
    half) echo 'mkdir -p "$HOME/.local/bin"; echo half > "$HOME/.local/bin/agy"; exit 1' ;;
    offline) return 6 ;;
    nothing) echo ':' ;;
    works) echo 'mkdir -p "$HOME/.local/bin"; printf "#!/bin/sh\necho \"agy \$*\" >> \"\$HOME/log\"\n" > "$HOME/.local/bin/agy"; chmod +x "$HOME/.local/bin/agy"' ;;
  esac
}
if [[ "@@THERE@@" == yes ]]; then curl | bash; : > log; fi
@@FUNCTIONS@@
@@CALL@@
"""


def extract(script: str, name: str) -> str:
    text = (SCRIPTS / script).read_text(encoding="utf-8")
    match = re.search(rf"^{re.escape(name)}\(\) \{{.*?^\}}", text, re.S | re.M)
    if not match:
        raise SystemExit(f"could not find {name}() in {script}")
    return match.group(0)


def run(script: str, call: str, mode: str = "works", signed: bool = True, there: bool = False, stuck: bool = False) -> tuple[int, str, bool]:
    """(exit code, the log, whether agy is there afterwards)."""
    functions = extract(script, "agy_signed_by_google") + "\n" + extract(script, "agy_keep_if_signed") + "\n" + extract(script, call)
    with tempfile.TemporaryDirectory(prefix="csa-agy-") as work:
        home = pathlib.Path(work)
        text = DRIVER
        for key, value in (("MODE", mode), ("SIGNED", "yes" if signed else "no"), ("THERE", "yes" if there else "no"),
                           ("FUNCTIONS", functions), ("CALL", ("mv() { return 1; }\nrm() { return 1; }\n" if stuck else "") + call + '\nsay "blocked=${AGY_BLOCKED:-}"')):
            text = text.replace(f"@@{key}@@", value)
        (home / "driver.sh").write_bytes(text.encode())
        proc = subprocess.run([BASH, "driver.sh"], cwd=work, env={"PATH": "/usr/bin:/bin", "HOME": home.as_posix()},
                              capture_output=True, text=True, timeout=60)
        if proc.stderr.strip():
            print("      stderr:", proc.stderr.strip()[:300])
        log = home / "log"
        return proc.returncode, log.read_text(encoding="utf-8") if log.exists() else "", (home / ".local/bin/agy").exists()


def main() -> int:
    failures = 0

    def check(ok: bool, label: str, got: object = "") -> None:
        nonlocal failures
        failures += not ok
        print(f"    {'ok  ' if ok else 'FAIL'}  {label}" + ("" if ok else f" ({got})"))

    ai, up = "macos-ai-tools.sh", "macos-update.sh"
    print("\ninstall_antigravity")
    rc, log, there = got = run(ai, "install_antigravity")
    check(rc == 0 and there and "todo 20: Sign in to Antigravity CLI with your CSA Google account" in log
          and "Don't use a personal account with CSA data" in log, "signed by Google: kept, with the sign-in to-do", got)
    check("https://antigravity.google/cli/install.sh" in log, "it comes from Google's address", log)
    check('certificate leaf[subject.OU] = "EQHXZ8M8AV"' in log and "--verify --strict" in log, "codesign is asked for Google's team", log)
    rc, log, there = got = run(ai, "install_antigravity", signed=False)
    check(rc == 0 and not there and "not signed by Google" in log and "todo 20" not in log, "not signed by Google: set aside, and it says so", got)
    rc, log, there = got = run(ai, "install_antigravity", mode="half", signed=False)
    check(rc == 0 and not there and "Tell CSA IT" in log, "the script fails and leaves an unsigned file: set aside too", got)
    rc, log, there = got = run(ai, "install_antigravity", there=True, signed=False)
    check(rc == 0 and not there and "agy " not in log.replace("/agy", "") .split("warn")[0] and "Tell CSA IT" in log,
          "already there and not signed by Google: set aside, never run", got)
    for mode in ("offline", "nothing"):
        rc, log, there = got = run(ai, "install_antigravity", mode=mode)
        check(rc == 0 and not there and "todo 43: Run this script again" in log, f"{mode}: the run carries on, with a to-do", got)
    rc, log, there = got = run(ai, "install_antigravity", there=True)
    check(rc == 0 and there and "download" not in log, "already there: nothing is downloaded", got)

    print("\nupdate_antigravity")
    rc, log, there = got = run(up, "update_antigravity", there=True)
    order = [line.split()[0] for line in log.splitlines()]
    check(rc == 0 and order == ["codesign", "agy", "codesign", "blocked="], "checked, updated, then checked again", got)
    rc, log, there = got = run(up, "update_antigravity", there=True, signed=False)
    check(rc == 0 and not there and "Don't run it" in log and "agy update" not in log,
          "not signed by Google: set aside, and never run", got)
    rc, log, there = got = run(up, "update_antigravity")
    check(rc == 0 and log == "blocked=\n", "not installed: nothing happens", got)
    for script, call in ((ai, "install_antigravity"), (up, "update_antigravity")):
        rc, log, there = got = run(script, call, there=True, signed=False, stuck=True)
        check(rc == 0 and there and "could not be removed" in log and "set aside" not in log and "blocked=1" in log
              and "agy update" not in log, f"{call}: an unsigned copy that can't be moved or deleted: it says so, and blocks it", got)
    for script in (ai, up):
        text = (SCRIPTS / script).read_text(encoding="utf-8")
        check(re.search(r'if \[\[ -z "\$\{AGY_BLOCKED:-\}" \]\] && has_command agy; then\n\s*echo "  Antigravity CLI \.\.\. \$\(', text) is not None,
              f"{script}'s summary doesn't run a blocked copy")
    print(f"\nFAIL: {failures} check(s) failed" if failures else "\nall Antigravity CLI checks passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
