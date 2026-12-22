#!/usr/bin/env python3
"""A Homebrew the macOS scripts install or find stays on PATH in new terminals (#247, #229 item 6).

Homebrew's installer only prints the line that puts Homebrew on PATH for new shells, and
ensure_brew_in_path's `eval "$(brew shellenv)"` lasts only for the run. On Apple silicon
/opt/homebrew/bin isn't on macOS's default PATH, so without the line a new terminal found no brew,
gh, node or npm. Both macOS installers now add Homebrew's line to ~/.zprofile when nothing of the
user's sets Homebrew up, and the work tools' "shell configuration has been updated" banner is shown
only when a run did that. It used to be shown on every run, and named a ~/.zshrc nothing wrote to.

The functions run here are extracted from macos-ai-tools.sh and macos-work-tools.sh, against a
temporary HOME. `brew`, `uname`, `curl` and whether a directory is on the default PATH are
stand-ins.

`--self-test` (ADR-005) runs the cases against the scripts broken on purpose.

    python3 tests/test_brew_shellenv.py [--self-test]
"""
from __future__ import annotations

import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

SCRIPTS = pathlib.Path(__file__).resolve().parent.parent / "scripts"
NAMES = ("macos-ai-tools.sh", "macos-work-tools.sh")
LINE = 'eval "$(/opt/homebrew/bin/brew shellenv)"'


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

# $PREFIX: what `brew --prefix` says (empty: it fails). $HAS_BREW: brew is found before the run.
# $ARCH: what `uname -m` says. $DEFAULT_PATH: the one directory on the default PATH besides
# /usr/local/bin, standing in for /etc/paths and /etc/paths.d.
STUBS = r"""
info()    { printf '==> %s\n' "$*"; }
success() { printf '==> %s\n' "$*"; }
warn()    { printf 'Warning: %s\n' "$*"; }
abort()   { printf 'Error: %s\n' "$*"; exit 1; }
has_command() { [[ "$1" == brew && -n "${HAS_BREW-}" ]]; }
brew() {
  case "$1" in
    --prefix) if [[ -n "${PREFIX-}" ]]; then echo "$PREFIX"; else return 1; fi ;;
    *) return 0 ;;
  esac
}
uname() { echo "${ARCH:-arm64}"; }
curl() { echo true; }
repair_brew_access() { :; }
ensure_brew_in_path() { HAS_BREW=1; }
"""
DEFAULT_PATH = r"""
csa_brew_on_default_path() { [[ "$1" == /usr/local/bin || "$1" == "${DEFAULT_PATH-}" ]]; }
"""
WORK_SUMMARY_STUBS = r"""
has_app() { return 1; }
get_version() { echo 1.0; }
gh() { return 0; }
git() { echo set; }
BOLD="" BLUE="" GREEN="" YELLOW="" RED="" RESET=""
INSTALL_DEV=false
"""
BANNER = "IMPORTANT: Your shell configuration has been updated."


def _block(text: str, start: str, name: str) -> str:
    match = re.search(r"^" + re.escape(start) + r"\n(?:.*\n)*?^[})]\n", text, re.M)
    if not match:
        raise AssertionError(f"{name}: cannot find `{start}`")
    return match.group(0)


def run(text: str, name: str, call: str, home: pathlib.Path, env: dict[str, str]) -> str:
    """Output of `call`, then `path_updated=<n>`, run on the script's own functions."""
    parts = ["set -euo pipefail", "path_updated=0", STUBS]
    for start in ("csa_brew_shellenv_target() {", "csa_brew_shellenv_plan_target() {",
                  "csa_tilde() {", "csa_persist_brew_shellenv() {", "install_homebrew() {"):
        parts.append(_block(text, start, name))
    parts.append(DEFAULT_PATH)
    if call.endswith("summary"):
        parts += [WORK_SUMMARY_STUBS,
                  _block(text, "CSA_CORE_APPS=(", name), _block(text, "CSA_DEV_TOOLS=(", name),
                  _block(text, "csa_labels() {", name), _block(text, "summary_line() {", name),
                  _block(text, "summary() {", name)]
    parts.append(f'{call}\necho "path_updated=$path_updated"')
    with tempfile.TemporaryDirectory() as tmp:
        program = pathlib.Path(tmp) / "run.sh"
        program.write_bytes("\n".join(parts).encode("utf-8") + b"\n")
        clean = {k: v for k, v in os.environ.items()
                 if not (k.startswith(("BASH_FUNC_", "CSA_")) or
                         k in {"BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS", "ZDOTDIR", "NONINTERACTIVE",
                               "PREFIX", "HAS_BREW", "ARCH", "DEFAULT_PATH"})}
        base = {"HOME": str(home), "SHELL": "/bin/zsh", "PREFIX": "/opt/homebrew", "HAS_BREW": "1"}
        done = subprocess.run([BASH, str(program)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              encoding="utf-8", env={**clean, **base, **env}, timeout=60)
    if done.returncode != 0:
        raise AssertionError(f"{name}: `{call}` exited {done.returncode}: {done.stdout.strip()[-300:]}")
    return done.stdout


def problems(text: str, name: str) -> list[str]:
    found = []

    def case(label: str, call: str, env: dict[str, str] | None = None, files: dict[str, str] | None = None,
             expect_files: dict[str, str] | None = None, updated: int = 0, says: str = "") -> str:
        with tempfile.TemporaryDirectory() as tmp:
            home = pathlib.Path(tmp)
            for rel, body in (files or {}).items():
                target = home / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                if body == "<dir>":
                    target.mkdir()
                else:
                    target.write_text(body, encoding="utf-8")
            out = run(text, name, call, home, {k: v.replace("<home>", tmp) for k, v in (env or {}).items()})
            for rel, body in (expect_files or {}).items():
                path = home / rel
                got = path.read_text(encoding="utf-8") if path.is_file() else None
                if got != body:
                    found.append(f"{name}: {label}: {rel} is {got!r}, not {body!r}")
            if f"path_updated={updated}" not in out:
                found.append(f"{name}: {label}: path_updated is not {updated}")
            if says and says not in out:
                found.append(f"{name}: {label}: doesn't say {says!r}")
            return out

    fresh = f"\n{LINE}\n"
    # Both ways install_homebrew ends: Homebrew already there, and installed by this run.
    case("Homebrew found: the line is added", "install_homebrew",
         expect_files={".zprofile": fresh}, updated=1, says="Adding Homebrew to PATH in ~/.zprofile")
    case("Homebrew installed by this run: the line is added", "install_homebrew", env={"HAS_BREW": ""},
         expect_files={".zprofile": fresh}, updated=1)
    case("a second run adds nothing", "install_homebrew",
         files={".zprofile": fresh}, expect_files={".zprofile": fresh}, updated=0)
    # The user's own setup, in any of the files zsh reads, in any form.
    for rel, body in ((".zprofile", "export PATH=/opt/homebrew/bin:$PATH\n"),
                      (".zshrc", "eval $(/opt/homebrew/bin/brew shellenv)\n"),
                      (".zshenv", 'eval "$(brew shellenv)"\n'),
                      (".zlogin", "path=(/opt/homebrew/bin $path)\n")):
        case(f"Homebrew already set up in {rel}: nothing written", "install_homebrew",
             files={rel: body}, expect_files={rel: body, **({} if rel == ".zprofile" else {".zprofile": None})})
    case("Intel's /usr/local: nothing written", "install_homebrew", env={"PREFIX": "/usr/local"},
         expect_files={".zprofile": None})
    case("a prefix on the default PATH (Homebrew's .pkg): nothing written", "install_homebrew",
         env={"DEFAULT_PATH": "/opt/homebrew/bin"}, expect_files={".zprofile": None})
    case("brew --prefix fails: nothing written", "install_homebrew", env={"PREFIX": ""},
         expect_files={".zprofile": None})
    case("another login shell: told the line, nothing written", "install_homebrew",
         env={"SHELL": "/bin/bash"}, expect_files={".zprofile": None, ".bash_profile": None},
         says=LINE)
    case("ZDOTDIR: written there", "install_homebrew", env={"ZDOTDIR": "<home>/zdot"},
         files={"zdot/.keep": ""}, expect_files={"zdot/.zprofile": fresh, ".zprofile": None}, updated=1)
    case("ZDOTDIR already set up: nothing written", "install_homebrew", env={"ZDOTDIR": "<home>/zdot"},
         files={"zdot/.zprofile": 'eval "$(/opt/homebrew/bin/brew shellenv)"\n'},
         expect_files={".zprofile": None}, updated=0)
    case("the file can't be written: told the line, not counted", "install_homebrew",
         files={".zprofile": "<dir>"}, updated=0, says=LINE)

    # The plan says what the run will do, from the same function.
    for label, env, want in (("brew found", {}, "~/.zprofile"),
                             ("no brew, Apple silicon", {"HAS_BREW": "", "ARCH": "arm64"}, "~/.zprofile"),
                             ("no brew, Intel", {"HAS_BREW": "", "ARCH": "x86_64"}, ""),
                             ("another shell", {"SHELL": "/bin/bash"}, "-")):
        out = case(f"the plan, {label}", 'csa_tilde "$(csa_brew_shellenv_plan_target)" || true', env=env)
        first = out.splitlines()[0] if out.splitlines() else ""
        if first != want:
            found.append(f"{name}: the plan, {label}: says {first!r}, not {want!r}")
    for preflight_text in [_block(text, "preflight() {", name)]:
        if not re.search(r'brew_rc="\$\(csa_brew_shellenv_plan_target\)"', preflight_text):
            found.append(f"{name}: preflight doesn't take its Homebrew-on-PATH line from csa_brew_shellenv_plan_target")

    if name == "macos-work-tools.sh":
        for updated in (0, 1):
            out = case(f"the summary, path_updated={updated}", f"path_updated={updated}; summary",
                       updated=updated)
            if (BANNER in out) != bool(updated):
                found.append(f"{name}: the summary {'omits' if updated else 'shows'} the banner "
                             f"with path_updated={updated}")
            if "source ~/.zshrc" in out:
                found.append(f"{name}: the summary still names ~/.zshrc")
    return found


def check(texts: dict[str, str]) -> list[str]:
    found = []
    for name, text in texts.items():
        try:
            found += problems(text, name)
        except AssertionError as e:
            found.append(str(e))
    return found


def self_test() -> bool:
    texts = {n: (SCRIPTS / n).read_text(encoding="utf-8") for n in NAMES}
    real = check(texts)
    if real:
        print("SELF-TEST FAILED - the real scripts do not pass:\n  " + "\n  ".join(real))
        return False
    mutants = [
        ("not run when Homebrew was already there",
         '    brew update || warn "brew update failed; continuing"\n    csa_persist_brew_shellenv\n',
         '    brew update || warn "brew update failed; continuing"\n'),
        ("not run after installing Homebrew", "  ensure_brew_in_path\n  csa_persist_brew_shellenv\n}\n",
         "  ensure_brew_in_path\n}\n"),
        ("the user's setup not looked for",
         '    if grep -qs -e \'brew shellenv\' -e "$prefix/bin" "$f"; then return 0; fi\n', "    :\n"),
        ("only Homebrew's exact line counted as a setup",
         "grep -qs -e 'brew shellenv' -e \"$prefix/bin\" \"$f\"",
         "grep -qsF \"eval \\\"\\$($prefix/bin/brew shellenv)\\\"\" \"$f\""),
        ("the default PATH not consulted",
         '  if csa_brew_on_default_path "$prefix/bin"; then return 0; fi\n', ""),
        ("path_updated not set", "    path_updated=1\n  else\n    warn \"Could not write",
         "    :\n  else\n    warn \"Could not write"),
        ("written to ~/.zshrc", '    */zsh) printf \'%s\\n\' "$dir/.zprofile" ;;',
         '    */zsh) printf \'%s\\n\' "$dir/.zshrc" ;;'),
        ("ZDOTDIR ignored", 'local prefix="$1" dir="${ZDOTDIR:-$HOME}" f', 'local prefix="$1" dir="$HOME" f'),
        ("written for any shell", "    *)     printf '%s\\n' \"-\" ;;\n", "    *)     printf '%s\\n' \"$dir/.zprofile\" ;;\n"),
        ("counted even when the write failed",
         '  if printf \'\\n%s\\n\' "$line" >> "$target"; then\n    path_updated=1\n',
         '  path_updated=1\n  if printf \'\\n%s\\n\' "$line" >> "$target"; then\n    :\n'),
        ("the plan guesses Intel on Apple silicon", '  elif [[ "$(uname -m)" == arm64 ]]; then',
         '  elif [[ "$(uname -m)" == never ]]; then'),
        ("the plan's line not from the shared function",
         'brew_rc="$(csa_brew_shellenv_plan_target)"', 'brew_rc=""'),
    ]
    work_mutants = [
        ("the work-tools banner shown on every run", '  if [[ "${path_updated}" == "1" ]]; then\n    echo ""\n    printf',
         '  if true; then\n    echo ""\n    printf'),
        ("the work-tools banner never shown", '  if [[ "${path_updated}" == "1" ]]; then\n    echo ""\n    printf',
         '  if false; then\n    echo ""\n    printf'),
    ]
    ok = True
    for label, old, new in mutants + work_mutants:
        names = ("macos-work-tools.sh",) if (label, old, new) in work_mutants else NAMES
        for name in names:
            text = texts[name]
            if text.count(old) != 1 or old == new:
                print(f"  BROKEN {name}: {label}: the mutation matches {text.count(old)} times")
                ok = False
                continue
            found = check({name: text.replace(old, new)})
            setup = [f for f in found if "exited" in f or "cannot find" in f]
            caught = bool(found) and not setup
            print(("  ok    " if caught else "  MISSED ") + f"{name}: {label}" + (f" (setup: {setup[0]})" if setup else ""))
            ok &= caught
    print("self-test passed" if ok else "SELF-TEST FAILED - this test cannot be trusted")
    return ok


def main() -> int:
    if "--self-test" in sys.argv[1:]:
        return 0 if self_test() else 1
    found = check({n: (SCRIPTS / n).read_text(encoding="utf-8") for n in NAMES})
    for line in found:
        print(f"  FAIL  {line}")
    if found:
        return 1
    print("Homebrew on PATH: added to ~/.zprofile once, only when needed, by both macOS installers; "
          "the work-tools banner only when a run changed a shell config")
    return 0


if __name__ == "__main__":
    sys.exit(main())
