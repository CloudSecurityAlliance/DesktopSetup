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
    # usr\bin first: Git\bin\bash.exe is a launcher that puts /mingw64/bin:/usr/bin
    # ahead of the PATH it is given, so a stub curl, sed or brew there was hidden behind the
    # real one, and a "stubbed" download fetched and ran the real script. usr\bin\bash.exe
    # keeps PATH as given. Measured on Git for Windows, Windows 11, 2026-12-23 (#163).
    for candidate in (r"C:\Program Files\Git\usr\bin\bash.exe",
                      r"C:\Program Files\Git\bin\bash.exe"):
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


# Around the command: its exit status is kept, and the person's own `s` must come through it.
BEFORE = "s=THEIRS\n"
AFTER = '\nrc=$?; [ "$s" = THEIRS ] || echo "CHANGED s"; exit $rc'


def commands() -> list[tuple[str, str, str, str]]:
    """(where, command, the arguments and the CSA_DEBUG the script must get). What is expected comes
    from which script it is and where it was found, never from the command itself."""
    found = []

    def add(where: str, command: str, hint: bool = False) -> None:
        args = "ORG/REPO" if "/clone-and-claude.sh" in command else ""
        if "Training-" in command:           # the worked example
            args = "CloudSecurityAlliance-Internal/Training-Documentation"
        found.append((where, command, args, "1" if hint else ""))

    for path in [ROOT / "README.md", ROOT / "ENGINEERING.md", *sorted((ROOT / "scripts").glob("*.sh"))]:
        before = ""   # the last heading, which is how the README's debug command is known
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if path.suffix == ".md" and line.startswith("## "):
                before = line
            command = line.lstrip("# ").strip() if path.suffix == ".sh" else line.strip()
            if RAW in command and "curl" in command and "bash -c" in command:
                if command.startswith("echo "):  # one the script prints: take what it would print
                    command = subprocess.run([BASH, "-c", command], capture_output=True,
                                             text=True).stdout.strip()
                add(f"{path.name}:{number}", command, hint="## Debug mode" in before)
        if path.suffix == ".sh":
            text = path.read_text(encoding="utf-8")
            hint = re.search(r"^csa_debug_hint\(\) \{\n.*?^\}\n", text, re.S | re.M)
            if hint:
                script = (f'CSA_RAW_BASE=https://{RAW}HEAD/scripts\nSCRIPT_LABEL={path.name}\n'
                          "info() { :; }\n" + hint.group(0))
                slug = re.search(r'^REPO_SLUG=.*?^fi\n', text, re.S | re.M)
                script += (slug.group(0) if slug else "") + "csa_debug_hint\n"
                env = {k: v for k, v in os.environ.items() if not k.startswith("CSA_LOG")}
                out = subprocess.run([BASH, "-c", script, "bash", "ORG/REPO"], capture_output=True,
                                     text=True, env=env).stdout
                lines = [ln.strip() for ln in out.splitlines() if "curl" in ln]
                add(f"{path.name} hint", lines[0] if len(lines) == 1 else f"echo bad hint: {lines}", hint=True)
    return found


def problems(command: str, args: str, debug: str, shell: str = BASH) -> list[str]:
    bad = []
    with tempfile.TemporaryDirectory(prefix="csa-command-") as t:
        fake = pathlib.Path(t) / "curl"
        fake.write_text(CURL, encoding="utf-8")
        fake.chmod(0o755)

        def go(mode: str) -> tuple[int, str]:
            env = {**os.environ, "CURL_MODE": mode, "PATH": f"{t}{os.pathsep}{os.environ['PATH']}"}
            env.pop("CSA_DEBUG", None)
            r = subprocess.run([shell, "-c", BEFORE + command + AFTER], input="yes\n", capture_output=True, text=True,
                               env=env, timeout=30)
            return r.returncode, r.stdout + r.stderr

        for mode in ("fails", "partial"):
            rc, out = go(mode)
            if rc == 0:
                bad.append(f"exits 0 when the download {mode}")
            if "CHANGED s" in out:
                bad.append(f"changes the person's s when the download {mode}")
            if "RAN" in out:
                bad.append(f"runs something when the download {mode}")
        rc, out = go("ok")
        want = f"RAN args={args} debug={debug}\nANSWER yes\n"
        if rc != 0 or out != want:
            bad.append(f"a good download gave exit {rc}: {out!r}, not {want!r}")
    return bad


def main() -> int:
    if "--self-test" in sys.argv:
        old = f'bash -c "$(curl -fsSL https://{RAW}HEAD/scripts/macos-ai-tools.sh)"'
        found = problems(old, "", "")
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
    if sum(where.startswith("README") and debug == "1" for where, _, _, debug in all_commands) != 1:
        print("  FAIL  the README's debug command was not found")
        failed += 1
    zsh = shutil.which("zsh")                # what a Mac's Terminal runs
    if sys.platform == "darwin" and not zsh:
        print("  FAIL  no zsh on a Mac")
        failed += 1
    for where, command, args, debug in all_commands:
        bad = problems(command, args, debug)
        if zsh:
            bad += [f"zsh: {b}" for b in problems(command, args, debug, zsh)]
        failed += bool(bad)
        print(f"  {'FAIL' if bad else 'ok  '}  {where}" + (f": {'; '.join(bad)}" if bad else ""))
    print(f"\n{'FAILED: ' + str(failed) if failed else 'all ' + str(len(all_commands)) + ' command(s) passed'}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
