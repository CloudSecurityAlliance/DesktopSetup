#!/usr/bin/env python3
"""The Claude Code a Mac already has goes only once the new one runs (#271).

install_claude removed the Homebrew or npm copy first and downloaded the native installer after, so a
failed download left no Claude Code. It also trusted the installer's exit code. Measured on Linux on
2026-12-27 with 2.1.358 and a throwaway home folder: the installer removes an npm copy itself, and when
npm's prefix is ~/.local that deletes the command it just made. It printed "successfully installed",
exited 0, and ~/.local/bin/claude was gone. The `eats` installer below behaves that way.

The functions are extracted from the shipping script, not copied. curl hands bash a stand-in installer;
brew and npm are stand-ins that delete the old copy. A control runs the order as it stood before the fix
and must lose Claude Code.

What this does not prove: anything about a real Homebrew, or the real installer on a Mac.

    python3 tests/test_claude_migration.py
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
SOURCE = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "macos-ai-tools.sh"
TEXT = SOURCE.read_text(encoding="utf-8")

OLD_INSTALL = """install_claude() {
  if [[ -n "$claude_needs_migration" ]]; then migrate_claude; fi
  curl -fsSL https://claude.ai/install.sh | bash || abort "Claude Code installation failed."
}"""

DRIVER = r"""set -euo pipefail
cd "$HOME"; mkdir -p old .local/bin
export PATH="$HOME/old:$PATH" MODE=@@MODE@@
claude_needs_migration="@@FROM@@"
path_updated=0
say() { echo "$*" >> "$HOME/log"; }
info() { :; }
warn() { say "warn"; }
abort() { say "abort"; exit 1; }
csa_todo_add() { say "todo"; }
get_version() { echo 1; }
has_command() { command -v "$1" >/dev/null 2>&1; }
fake() { printf '#!/bin/sh\necho %s\n' "$1" > "$2"; chmod +x "$2"; }
export -f fake say
if [[ -n "$claude_needs_migration" ]]; then fake old old/claude; fi
brew() { say "remove-old"; rm -f "$HOME/old/claude"; }
npm() { if [[ "$3" == @anthropic-ai/claude-code ]]; then say "remove-old"; rm -f "$HOME/old/claude"; fi; }
curl() {
  say "install"
  case "$MODE" in
    offline) return 6 ;;
    works) echo 'fake new "$HOME/.local/bin/claude"' ;;
    broken) echo ':' ;;
    eats) echo 'if [ -e "$HOME/old/claude" ]; then rm "$HOME/old/claude"; else fake new "$HOME/.local/bin/claude"; fi' ;;
  esac
}
@@FUNCTIONS@@
install_claude
"""


def extract(name: str) -> str:
    """The function, on one line or many."""
    match = re.search(rf"^{re.escape(name)}\(\) \{{(?:[^\n]*\}}$|.*?^\}})", TEXT, re.S | re.M)
    if not match:
        raise SystemExit(f"could not find {name}() in {SOURCE.name}")
    return match.group(0)


def run(source: str, mode: str, old: bool = False) -> tuple[int, list[str], str]:
    """(exit code, what happened in order, which claude runs afterwards)."""
    functions = [extract("migrate_claude")]
    functions += [OLD_INSTALL] if old else [extract(n) for n in ("claude_native_runs", "claude_native_install", "install_claude")]
    with tempfile.TemporaryDirectory(prefix="csa-claude-") as work:
        home = pathlib.Path(work)
        script = DRIVER.replace("@@MODE@@", mode).replace("@@FROM@@", source).replace("@@FUNCTIONS@@", "\n".join(functions))
        (home / "driver.sh").write_bytes(script.encode())
        env = {"PATH": "/usr/bin:/bin", "HOME": home.as_posix()}
        proc = subprocess.run([BASH, "driver.sh"], cwd=work, env=env, capture_output=True, text=True, timeout=60)
        log = home / "log"
        steps = log.read_text(encoding="utf-8").split() if log.exists() else []
        left = next((n for n, f in (("new", home / ".local/bin/claude"), ("old", home / "old/claude")) if f.exists()), "none")
        if proc.stderr.strip():
            print("      stderr:", proc.stderr.strip()[:300])
        return proc.returncode, steps, left


CASES = [
    ("Homebrew copy: removed after the new one runs", ("brew", "works"), (0, ["install", "remove-old"], "new")),
    ("npm copy: removed after the new one runs", ("npm", "works"), (0, ["install", "remove-old"], "new")),
    ("the download fails: the Homebrew copy stays, with a to-do", ("brew", "offline"), (0, ["install", "warn", "todo"], "old")),
    ("the download fails: the npm copy stays, with a to-do", ("npm", "offline"), (0, ["install", "warn", "todo"], "old")),
    ("the installer says it worked and nothing runs: the old copy stays", ("brew", "broken"),
     (0, ["install", "install", "warn", "todo"], "old")),
    ("the installer deletes its own command with the npm copy: a second run puts it back", ("npm", "eats"),
     (0, ["install", "install", "remove-old"], "new")),
    ("nothing installed: a plain install", ("", "works"), (0, ["install"], "new")),
    ("nothing installed and the download fails: the run ends", ("", "offline"), (1, ["install", "abort"], "none")),
]


def main() -> int:
    failures = 0

    def check(ok: bool, label: str) -> None:
        nonlocal failures
        failures += not ok
        print(f"    {'ok  ' if ok else 'FAIL'}  {label}")

    print("\ninstall_claude / migrate_claude")
    for label, args, want in CASES:
        got = run(*args)
        check(got == want, f"{label} ({got})")
    print("\n  control: the order before #271 must lose Claude Code")
    got = run("brew", "offline", old=True)
    check(got[0] == 1 and got[2] == "none", f"a failed download left none ({got})")
    got = run("npm", "eats", old=True)
    check(got[1][0] == "remove-old", f"and the old copy went first ({got})")
    got = run("brew", "works", old=True)
    check(got[0] == 0 and got[2] == "new", f"but a good download worked, so the harness is not what differs ({got})")
    print(f"\nFAIL: {failures} check(s) failed" if failures else "\nall Claude Code migration checks passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
