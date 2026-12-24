#!/usr/bin/env python3
"""The work tools name and join their apps the same way on macOS and Windows (#229).

macOS's menu and summary are rendered here from the shipping macos-work-tools.sh on a POSIX bash
(/bin/bash 3.2 on a Mac). The lines they show are required to be exactly the ones that
tests/WorkToolsLabels.Tests.ps1 requires of Windows, with macOS's "—" for Windows's "-"
(check-same-words.py records why). So a change to either platform's text alone fails: on Windows
in that Pester file, on macOS here, and a Windows change made in the script and its test together
fails here too.

Lines checked:
- the menu's two profile lines, once each and in order;
- the next steps' sign-in line, once, for both profiles, with and without gh and VS Code;
- the editor's summary line, only for the developer profile and only when VS Code is installed.

`--self-test` (ADR-005) runs the cases against the script, and the Pester file's expectations,
broken on purpose.

    python3 tests/test_work_tools_labels.py [--self-test]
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
SCRIPT = ROOT / "scripts" / "macos-work-tools.sh"
PESTER = ROOT / "tests" / "WorkToolsLabels.Tests.ps1"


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

# What the rendered functions call. gh and VS Code are there when $GH / $VSCODE are 1; git has a
# name and email, so its next steps stay quiet; nothing else is installed.
STUBS = r"""
info()    { printf '==> %s\n' "$*"; }
success() { printf '==> %s\n' "$*"; }
warn()    { printf 'Warning: %s\n' "$*"; }
has_command() { [[ "$1" == gh && "${GH:-0}" == 1 ]]; }
has_app() { [[ "$1" == "Visual Studio Code" && "${VSCODE:-0}" == 1 ]]; }
get_version() { echo 1.0; }
gh() { return 0; }
git() { echo set; }
BOLD="" BLUE="" GREEN="" YELLOW="" RED="" RESET=""
"""


def _block(text: str, start: str) -> str:
    """The block that starts at the line `start` and ends at the next line that is just `}` or `)`."""
    match = re.search(r"^" + re.escape(start) + r"\n(?:.*\n)*?^[})]\n", text, re.M)
    if not match:
        raise SystemExit(f"{SCRIPT.name}: cannot find `{start}`")
    return match.group(0)


def render(text: str, call: str, env: dict[str, str], stdin: str = "") -> list[str]:
    """The lines `call` prints, run on the script's own functions and lists under set -euo pipefail."""
    # The globals the summary reads for its PATH reload banner (#247), as the script itself sets them.
    inits = [m.group(0) for m in re.finditer(r"^(?:path_updated|CSA_BREW_RC_WRITTEN)=.*$", text, re.M)]
    if len(inits) != 2:
        raise SystemExit(f"{SCRIPT.name}: cannot find path_updated's and CSA_BREW_RC_WRITTEN's initializers")
    parts = ["set -euo pipefail", STUBS] + inits + [
             _block(text, "CSA_CORE_APPS=("), _block(text, "CSA_DEV_TOOLS=("),
             _block(text, "csa_labels() {"), _block(text, "summary_line() {"),
             _block(text, "select_profile() {"), _block(text, "summary() {"), call]
    with tempfile.TemporaryDirectory() as tmp:
        program = pathlib.Path(tmp) / "render.sh"
        program.write_bytes("\n".join(parts).encode("utf-8") + b"\n")
        clean = {k: v for k, v in os.environ.items()
                 if not (k.startswith("BASH_FUNC_") or k in {"BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS",
                                                              "NONINTERACTIVE", "INSTALL_DEV"})}
        # Both streams, in order, as a terminal shows them; UTF-8 whatever the host's code page.
        done = subprocess.run([BASH, str(program)], input=stdin, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, encoding="utf-8", env={**clean, **env}, timeout=60)
    if done.returncode != 0:
        raise AssertionError(f"`{call}` exited {done.returncode}: {done.stdout.strip()[-300:]}")
    return done.stdout.splitlines()


def windows_expects(pester: str) -> dict[str, str]:
    """The lines WorkToolsLabels.Tests.ps1 requires of Windows, by name."""
    found = {}
    for name, pattern in (("sign_in", r"\$script:CoreSignIn = '([^']*)'"),
                          ("editor", r"\$script:EditorLine = '([^']*)'"),
                          ("core", r"\$core = '([^']*)'"), ("dev", r"\$dev = '([^']*)'")):
        match = re.search(pattern, pester)
        if not match:
            raise SystemExit(f"{PESTER.name}: cannot find the expected {name} line")
        found[name] = match.group(1)
    return found


def problems(text: str, pester: str) -> list[str]:
    """Every way macOS's lines differ from what the Windows test requires, or are shown wrongly."""
    found = []
    windows = windows_expects(pester)
    want = {name: line.replace(" - ", " — ", 1) if name in ("core", "dev") else line
            for name, line in windows.items()}

    def once(lines: list[str], line: str, where: str) -> None:
        n = lines.count(line)
        if n != 1:
            found.append(f"{where}: {line!r} shown {n} times, not once")

    # `read` is wrapped to mark, among the lines shown, where the menu asked for its answer: only
    # a read that prompts (-p), so a read that parses data, as `IFS=: read` does, is left alone.
    prompt = "<<the profile prompt>>"
    wrapper = f'read() {{ case " $* " in *" -p "*) echo "{prompt}" ;; esac; builtin read "$@"; }}'
    menu = render(text, f"{wrapper}; select_profile", {},
                  stdin="1\n1\n")  # a second answer, so a menu that asks twice is judged by its order
    once(menu, want["core"], "the menu")
    once(menu, want["dev"], "the menu")
    if want["core"] in menu and want["dev"] in menu:
        if menu.index(want["core"]) > menu.index(want["dev"]):
            found.append("the menu: option 2 is shown before option 1")
        if prompt not in menu or menu.index(want["dev"]) > menu.index(prompt):
            found.append("the menu: it asks for a profile before both options are shown")

    editor = want["editor"]
    for dev in ("false", "true"):
        for gh in ("0", "1"):
            for vscode in ("0", "1"):
                where = f"the summary (developer={dev}, gh={gh}, VS Code={vscode})"
                lines = render(text, f"INSTALL_DEV={dev}; summary", {"GH": gh, "VSCODE": vscode})
                once(lines, want["sign_in"], where)
                expected = 1 if (dev == "true" and vscode == "1") else 0
                if lines.count(editor) != expected:
                    found.append(f"{where}: {editor!r} shown {lines.count(editor)} times, not {expected}")
    unattended = render(text, "INSTALL_DEV=false; summary", {"NONINTERACTIVE": "1"})
    once(unattended, want["sign_in"], "the unattended Core summary")
    return found


def check(text: str, pester: str) -> list[str]:
    try:
        return problems(text, pester)
    except AssertionError as e:
        return [str(e)]


def self_test() -> bool:
    text = SCRIPT.read_text(encoding="utf-8")
    pester = PESTER.read_text(encoding="utf-8")
    real = check(text, pester)
    if real:
        print("SELF-TEST FAILED - the real script and test do not pass:\n  " + "\n  ".join(real))
        return False
    sign = """  echo "  - Sign in to $(csa_labels ', and ' "${CSA_CORE_APPS[@]}")"\n"""
    menu1 = """  echo "  1) Core — $(csa_labels ', ' "${CSA_CORE_APPS[@]}"), Git, GitHub CLI"\n"""
    menu2 = """  echo "  2) Core + Developer — adds $(csa_labels ', ' "${CSA_DEV_TOOLS[@]}")"\n"""
    mutants = [
        ("macOS loses the Oxford comma", "script", sign, sign.replace("', and '", "', '")),
        ("macOS calls the editor Visual Studio Code", "script",
         '  "VS Code:cask:visual-studio-code:Visual Studio Code"',
         '  "Visual Studio Code:cask:visual-studio-code:Visual Studio Code"'),
        ("macOS lists Git first in the menu", "script", menu1,
         """  echo "  1) Core — Git, GitHub CLI, $(csa_labels ', ' "${CSA_CORE_APPS[@]}")"\n"""),
        ("macOS shows the menu's options in reverse order", "script", menu1 + menu2, menu2 + menu1),
        ("macOS tells only gh users to sign in", "script", sign,
         "  if has_command gh; then\n  " + sign + "  fi\n"),
        ("macOS reports VS Code whatever is installed", "script",
         '        if has_app "$probe"; then\n          summary_line "$label" "installed"\n        fi\n',
         '        summary_line "$label" "installed"\n'),
        ("Windows's test expects a different sign-in line", "pester",
         "Google Chrome, and Microsoft Office'", "Google Chrome, Microsoft Office'"),
        ("Windows's test expects the editor's full name", "pester",
         "adds VS Code, AWS CLI, Wrangler'", "adds Visual Studio Code, AWS CLI, Wrangler'"),
        ("Windows's test expects a differently padded editor row", "pester",
         "$script:EditorLine = '  VS Code ........... installed'", "$script:EditorLine = '  VS Code .... installed'"),
        ("macOS asks for a profile before showing the options", "script",
         '  echo ""\n  info "Select a profile:"\n',
         '  local early\n  read -r -p "Profile [1/2]: " early\n  echo ""\n  info "Select a profile:"\n'),
        ("macOS prints a second menu copy on stderr", "script", menu2, menu2 + menu2.replace('")"\n', '")" >&2\n')),
        ("macOS skips the next steps when unattended", "script",
         '  echo ""\n  info "Next steps:"\n',
         '  if [[ -n "${NONINTERACTIVE-}" ]]; then return 0; fi\n  echo ""\n  info "Next steps:"\n'),
    ]
    ok = True
    for name, where, old, new in mutants:
        source = text if where == "script" else pester
        if source.count(old) != 1 or old == new:
            print(f"  BROKEN {name}: the mutation matches {source.count(old)} times")
            ok = False
            continue
        mutated = source.replace(old, new)
        found = check(mutated, pester) if where == "script" else check(text, mutated)
        print(("  ok    " if found else "  MISSED ") + name)
        ok &= bool(found)
    print("self-test passed" if ok else "SELF-TEST FAILED - this test cannot be trusted")
    return ok


def main() -> int:
    if "--self-test" in sys.argv[1:]:
        return 0 if self_test() else 1
    found = check(SCRIPT.read_text(encoding="utf-8"), PESTER.read_text(encoding="utf-8"))
    for line in found:
        print(f"  FAIL  {line}")
    if found:
        return 1
    print("work tools: macOS names and joins its apps as the Windows test requires of Windows, "
          "in the menu and both profiles' summaries")
    return 0


if __name__ == "__main__":
    sys.exit(main())
