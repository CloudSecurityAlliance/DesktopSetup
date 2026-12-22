#!/usr/bin/env python3
"""A Homebrew the macOS scripts install or find stays on PATH in new terminals (#247, #229 item 6).

On Apple silicon Homebrew lives in /opt/homebrew, which isn't on macOS's default PATH. Homebrew's
installer adds /etc/paths.d/homebrew when it can (since mid-2025, with sudo); one installed before
that, or without sudo, is on PATH in a new terminal only if the user added the line the installer
printed, and ensure_brew_in_path's `eval "$(brew shellenv)"` lasts only for the run. Both macOS
installers now add Homebrew's line when nothing the login shell reads puts Homebrew's bin on PATH,
and the work tools' "shell configuration has been updated" banner is shown only when a run did
that. It used to be shown on every run, and named a ~/.zshrc nothing wrote to.

The functions run here are extracted from macos-ai-tools.sh and macos-work-tools.sh, against a
temporary HOME and a temporary stand-in for /etc (paths, paths.d). `brew`, `uname` and `curl` are
stand-ins.

`--self-test` (ADR-005) runs the cases against the scripts broken on purpose, and refuses a mutant
caught only because the script stopped working.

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
WRITTEN = f"\n{LINE}\n"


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
# $ARCH: what `uname -m` says.
STUBS = r"""
info()    { printf '==> %s\n' "$*"; }
success() { printf '==> %s\n' "$*"; }
warn()    { printf 'Warning: %s\n' "$*"; }
abort()   { printf 'Error: %s\n' "$*"; exit 1; }
plan_line() { printf "  %-22s %s\n" "$1" "$2"; }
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
BOLD="" BLUE="" GREEN="" YELLOW="" RED="" RESET=""
"""
WORK_SUMMARY_STUBS = r"""
has_app() { return 1; }
get_version() { echo 1.0; }
gh() { return 0; }
git() { echo set; }
INSTALL_DEV=false
"""
SHARED = ("csa_brew_on_default_path() {", "csa_shell_startup_files() {", "csa_file_names_dir() {",
          "csa_brew_shellenv_target() {", "csa_brew_shellenv_line() {", "csa_brew_shellenv_plan_target() {",
          "csa_tilde() {", "csa_persist_brew_shellenv() {", "install_homebrew() {")
BANNER = "IMPORTANT: Your shell configuration has been updated."
NOTE = "Homebrew's line is in ~/zdot/.zprofile"


def _block(text: str, start: str, name: str) -> str:
    match = re.search(r"^" + re.escape(start) + r"\n(?:.*\n)*?^[})]\n", text, re.M)
    if not match:
        raise AssertionError(f"{name}: cannot find `{start}`")
    return match.group(0)


def _plan_row(text: str, name: str) -> str:
    """The lines of preflight that print the Homebrew-on-PATH row, as a function."""
    match = re.search(r"^  local brew_rc\n(?:.*\n)*?^  fi\n", _block(text, "preflight() {", name), re.M)
    if not match:
        raise AssertionError(f"{name}: preflight has no Homebrew-on-PATH row")
    return "plan_row() {\n" + match.group(0) + "}\n"


def _banner(text: str, name: str) -> str:
    """The summary's PATH reload banner, as a function."""
    match = re.search(r"^  # PATH reload banner.*\n(?:.*\n)*?^  fi\n", text, re.M)
    if not match:
        raise AssertionError(f"{name}: no PATH reload banner")
    return "banner() {\n" + match.group(0) + "}\n"


def run(text: str, name: str, call: str, home: pathlib.Path, etc: pathlib.Path, env: dict[str, str]) -> str:
    """Output of `call`, then `path_updated=<n>`, run on the script's own functions."""
    parts = ["set -euo pipefail", "path_updated=0", 'CSA_BREW_RC_WRITTEN=""', STUBS]
    for start in SHARED:
        parts.append(_block(text, start, name))
    parts += [_plan_row(text, name), _banner(text, name)]
    if call.endswith("summary"):
        parts += [WORK_SUMMARY_STUBS,
                  _block(text, "CSA_CORE_APPS=(", name), _block(text, "CSA_DEV_TOOLS=(", name),
                  _block(text, "csa_labels() {", name), _block(text, "summary_line() {", name),
                  _block(text, "summary() {", name)]
    parts.append(f'{call}\necho "path_updated=$path_updated"')
    program = home.parent / "run.sh"
    script = "\n".join(parts).replace("/etc/paths", f"{etc}/paths")
    program.write_bytes(script.encode("utf-8") + b"\n")
    clean = {k: v for k, v in os.environ.items()
             if not (k.startswith(("BASH_FUNC_", "CSA_")) or
                     k in {"BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS", "ZDOTDIR", "NONINTERACTIVE",
                           "PREFIX", "HAS_BREW", "ARCH"})}
    base = {"HOME": str(home), "SHELL": "/bin/zsh", "PREFIX": "/opt/homebrew", "HAS_BREW": "1"}
    done = subprocess.run([BASH, str(program)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          encoding="utf-8", env={**clean, **base, **env}, timeout=60)
    if done.returncode != 0:
        raise AssertionError(f"{name}: `{call}` exited {done.returncode}: {done.stdout.strip()[-300:]}")
    return done.stdout


def problems(text: str, name: str) -> list[str]:
    found = []

    def case(label: str, call: str = "install_homebrew", env: dict[str, str] | None = None,
             files: dict[str, str] | None = None, links: dict[str, str] | None = None,
             etc_d: dict[str, str] | None = None, no_paths_d: bool = False,
             expect: dict[str, str | None] | None = None, updated: int = 0,
             says: str = "", not_says: str = "") -> str:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            home, etc = root / "home", root / "etc"
            home.mkdir()
            etc.mkdir()
            (etc / "paths").write_text("/usr/local/bin\n/usr/bin\n/bin\n/usr/sbin\n/sbin\n", encoding="utf-8")
            if not no_paths_d:
                (etc / "paths.d").mkdir()
                for rel, body in (etc_d or {}).items():
                    (etc / "paths.d" / rel).write_text(body, encoding="utf-8")
            for rel, body in (files or {}).items():
                target = home / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(body, encoding="utf-8")
            for rel, to in (links or {}).items():
                (home / rel).parent.mkdir(parents=True, exist_ok=True)
                (home / rel).symlink_to(to.replace("<home>", str(home)))
            out = run(text, name, call.replace("<home>", str(home)), home, etc,
                      {k: v.replace("<home>", str(home)) for k, v in (env or {}).items()})
            for rel, body in (expect or {}).items():
                path = home / rel
                got = path.read_text(encoding="utf-8") if path.is_file() else None
                if got != body:
                    found.append(f"{name}: {label}: {rel} is {got!r}, not {body!r}")
            if f"path_updated={updated}" not in out:
                found.append(f"{name}: {label}: path_updated is not {updated}")
            if says and says not in out:
                found.append(f"{name}: {label}: doesn't say {says!r}")
            if not_says and not_says in out:
                found.append(f"{name}: {label}: says {not_says!r}")
            return out

    # Both ways install_homebrew ends: Homebrew already there, and installed by this run.
    case("Homebrew found: the line is added", expect={".zprofile": WRITTEN}, updated=1,
         says="Adding Homebrew to PATH in ~/.zprofile")
    case("Homebrew installed by this run: the line is added", env={"HAS_BREW": ""},
         expect={".zprofile": WRITTEN}, updated=1)
    case("a second run adds nothing", files={".zprofile": WRITTEN}, expect={".zprofile": WRITTEN},
         not_says="Adding Homebrew")
    # The user's own setup, in any file zsh reads, in any form that names the prefix's bin.
    for rel, body in ((".zprofile", "export PATH=/opt/homebrew/bin:$PATH\n"),
                      (".zshrc", "eval $(/opt/homebrew/bin/brew shellenv)\n"),
                      (".zshenv", "  path=(/opt/homebrew/bin $path)\n"),
                      (".zlogin", 'eval "$(/opt/homebrew/bin/brew shellenv zsh)"\n')):
        case(f"Homebrew already set up in {rel}: nothing written", files={rel: body},
             expect={rel: body, **({} if rel == ".zprofile" else {".zprofile": None})})
    # What doesn't set Homebrew up: a comment, and a bare brew a new shell can't find.
    case("a commented-out line: the line is added", files={".zshrc": f"# {LINE}\n"},
         expect={".zprofile": WRITTEN, ".zshrc": f"# {LINE}\n"}, updated=1)
    case("a bare `brew shellenv`: the line is added", files={".zshrc": 'eval "$(brew shellenv)"\n'},
         expect={".zprofile": WRITTEN}, updated=1)
    # What's on every shell's PATH already.
    case("Intel's /usr/local, in /etc/paths: nothing written", env={"PREFIX": "/usr/local"},
         expect={".zprofile": None})
    case("a prefix in /etc/paths.d (Homebrew's installer, or .pkg): nothing written",
         etc_d={"homebrew": "/opt/homebrew/bin\n"}, expect={".zprofile": None})
    case("brew --prefix fails: nothing written", env={"PREFIX": ""}, expect={".zprofile": None})
    # ZDOTDIR: zsh reads ~/.zshenv, then its files from $ZDOTDIR.
    case("ZDOTDIR: written there", env={"ZDOTDIR": "<home>/zdot"}, files={"zdot/.keep": ""},
         expect={"zdot/.zprofile": WRITTEN, ".zprofile": None}, updated=1,
         says="Adding Homebrew to PATH in ~/zdot/.zprofile")
    case("ZDOTDIR, with a leftover ~/.zshrc zsh doesn't read: written there",
         env={"ZDOTDIR": "<home>/zdot"}, files={"zdot/.keep": "", ".zshrc": f"{LINE}\n"},
         expect={"zdot/.zprofile": WRITTEN}, updated=1)
    case("ZDOTDIR, set up in ~/.zshenv: nothing written", env={"ZDOTDIR": "<home>/zdot"},
         files={"zdot/.keep": "", ".zshenv": f"{LINE}\n"}, expect={"zdot/.zprofile": None})
    # Other login shells: told the line in their form, unless their own files set Homebrew up.
    case("bash: told the line, nothing written", env={"SHELL": "/bin/bash"},
         expect={".zprofile": None, ".bash_profile": None}, says=LINE)
    case("bash, set up in ~/.bash_profile: nothing said", env={"SHELL": "/bin/bash"},
         files={".bash_profile": f"{LINE}\n"}, not_says="isn't on PATH")
    case("bash, with a leftover ~/.zprofile it doesn't read: told the line", env={"SHELL": "/bin/bash"},
         files={".zprofile": f"{LINE}\n"}, says=LINE)
    case("fish: told fish's form", env={"SHELL": "/opt/homebrew/bin/fish"},
         says="/opt/homebrew/bin/brew shellenv | source", not_says="eval")
    case("fish, set up in conf.d: nothing said", env={"SHELL": "/opt/homebrew/bin/fish"},
         files={".config/fish/conf.d/brew.fish": "/opt/homebrew/bin/brew shellenv | source\n"},
         not_says="isn't on PATH")
    # Where the line goes.
    case("~/.zprofile links to a regular file: written through it",
         files={"dotfiles/zprofile": "# mine\n"}, links={".zprofile": "<home>/dotfiles/zprofile"},
         expect={"dotfiles/zprofile": "# mine\n" + WRITTEN}, updated=1)
    case("~/.zprofile links to /dev/null: left alone, told the line", links={".zprofile": "/dev/null"},
         says=LINE, not_says="Adding Homebrew")
    case("~/.zprofile is a directory: left alone, told the line", files={".zprofile/x": ""},
         says=LINE, not_says="Adding Homebrew")
    # A write that fails (here, into a directory that doesn't exist; chmod would not stop root).
    case("the write fails: told the line, not counted", env={"ZDOTDIR": "<home>/missing"},
         says="Could not write ~/missing/.zprofile")
    spaced = 'eval "$(/opt/home\\ brew/bin/brew shellenv)"'
    case("a prefix with a space: quoted", env={"PREFIX": "/opt/home brew"},
         expect={".zprofile": f"\n{spaced}\n"}, updated=1)

    # The plan says what the run will do, from the same functions, in the preflight's own row.
    add, tell = "add to ~/.zprofile, for new terminals", "tell you the line to add (your shell isn't zsh)"
    for label, env, no_paths_d, want in (
            ("brew found", {}, False, add),
            ("no brew, Apple silicon: its installer adds /etc/paths.d/homebrew",
             {"HAS_BREW": "", "ARCH": "arm64"}, False, ""),
            ("no brew, Apple silicon, no /etc/paths.d", {"HAS_BREW": "", "ARCH": "arm64"}, True, add),
            ("no brew, Intel", {"HAS_BREW": "", "ARCH": "x86_64"}, False, ""),
            ("another shell", {"SHELL": "/bin/bash"}, False, tell)):
        out = case(f"the plan, {label}", call="plan_row", env=env, no_paths_d=no_paths_d)
        rows = [line for line in out.splitlines() if "Homebrew on PATH" in line]
        if want and (len(rows) != 1 or not rows[0].endswith(want)):
            found.append(f"{name}: the plan, {label}: shows {rows!r}, not a row ending {want!r}")
        if not want and rows:
            found.append(f"{name}: the plan, {label}: shows {rows!r}, not nothing")

    # The banners: only when a run changed a shell config, and naming a file that isn't ~/.zprofile.
    for updated in (0, 1):
        call = f"path_updated={updated}; " + ("summary" if name == "macos-work-tools.sh" else "banner")
        out = case(f"the banner, path_updated={updated}", call=call, updated=updated)
        if (BANNER in out) != bool(updated):
            found.append(f"{name}: the banner is {'missing' if updated else 'shown'} with path_updated={updated}")
        if "source ~/.zshrc" in out:
            found.append(f"{name}: the banner still names ~/.zshrc")
    for written, note in (("<home>/zdot/.zprofile", True), ("<home>/.zprofile", False)):
        out = case(f"the banner's note, Homebrew's line in {written}", updated=1,
                   call=f'path_updated=1; CSA_BREW_RC_WRITTEN="{written}"; banner')
        if (NOTE in out) != note:
            found.append(f"{name}: the banner {'omits' if note else 'shows'} the note for {written}")
    return found


def check(texts: dict[str, str]) -> list[str]:
    found = []
    for name, text in texts.items():
        try:
            found += problems(text, name)
        except AssertionError as e:
            found.append(f"SETUP {e}")
    return found


def self_test() -> bool:
    texts = {n: (SCRIPTS / n).read_text(encoding="utf-8") for n in NAMES}
    real = check(texts)
    if real:
        print("SELF-TEST FAILED - the real scripts do not pass:\n  " + "\n  ".join(real))
        return False
    both = [
        ("not run when Homebrew was already there",
         '    brew update || warn "brew update failed; continuing"\n    csa_persist_brew_shellenv\n',
         '    brew update || warn "brew update failed; continuing"\n'),
        ("not run after installing Homebrew", "  ensure_brew_in_path\n  csa_persist_brew_shellenv\n}\n",
         "  ensure_brew_in_path\n}\n"),
        ("the user's setup not looked for",
         '    if csa_file_names_dir "$f" "$prefix/bin"; then return 0; fi\n', "    :\n"),
        ("comments counted as a setup", "'!/^[[:space:]]*#/ && index($0, d)", "'index($0, d)"),
        ("a bare `brew shellenv` counted as a setup", "index($0, d) { found",
         "(index($0, d) || /brew shellenv/) { found"),
        ("/etc/paths.d not read", 'grep -qsxF "$1" /etc/paths /etc/paths.d/* 2>/dev/null',
         'grep -qsxF "$1" /etc/paths 2>/dev/null'),
        ("the default PATH not consulted",
         '  if csa_brew_on_default_path "$prefix/bin"; then return 0; fi\n', ""),
        ("path_updated not set", "    path_updated=1\n    CSA_BREW_RC_WRITTEN", "    CSA_BREW_RC_WRITTEN"),
        ("written to ~/.zshrc", '    */zsh) printf \'%s\\n\' "${ZDOTDIR:-$HOME}/.zprofile" ;;',
         '    */zsh) printf \'%s\\n\' "${ZDOTDIR:-$HOME}/.zshrc" ;;'),
        ("ZDOTDIR's files not read", '  local dir="${ZDOTDIR:-$HOME}"\n', '  local dir="$HOME"\n'),
        ("ZDOTDIR's ~/.zshenv not read", '"$HOME/.zshenv" "$dir/.zshenv"', '"$dir/.zshenv"'),
        ("zsh's files read for every shell", "    */bash) printf '%s\\n' \"$HOME/.bash_profile\"",
         "    */nothing) printf '%s\\n' \"$HOME/.bash_profile\""),
        ("written for any shell", "    *)     printf '%s\\n' \"-\" ;;\n",
         "    *)     printf '%s\\n' \"${ZDOTDIR:-$HOME}/.zprofile\" ;;\n"),
        ("fish told the eval form", "    */fish) printf '%s shellenv | source\\n' \"$brew_q\" ;;\n", ""),
        ("the prefix not quoted", "brew_q=\"$(printf '%q' \"$1/bin/brew\")\"", 'brew_q="$1/bin/brew"'),
        ("written into anything", '  if [[ -e "$target" && ! -f "$target" ]]; then', "  if false; then"),
        ("counted even when the write failed",
         '  if printf \'\\n%s\\n\' "$line" >> "$target"; then\n    path_updated=1\n',
         '  path_updated=1\n  if printf \'\\n%s\\n\' "$line" >> "$target"; then\n'),
        ("the plan guesses Intel on Apple silicon", '  elif [[ "$(uname -m)" == arm64 ]]; then',
         '  elif [[ "$(uname -m)" == never ]]; then'),
        ("the plan ignores Homebrew's own /etc/paths.d entry",
         "    if [[ -d /etc/paths.d ]]; then return 0; fi\n", ""),
        ("the plan's row not from the shared function", 'brew_rc="$(csa_brew_shellenv_plan_target)"', 'brew_rc=""'),
        ("the banner's note left out", "      echo \"  Homebrew's line is in", "      : \"  Homebrew's line is in"),
    ]
    one = [
        ("the plan's row dropped", "macos-ai-tools.sh",
         '    echo "  Homebrew on PATH .. add to $(csa_tilde "$brew_rc"), for new terminals"\n', "    :\n"),
        ("the plan's row dropped", "macos-work-tools.sh",
         '    plan_line "Homebrew on PATH" "add to $(csa_tilde "$brew_rc"), for new terminals"\n', "    :\n"),
        ("the banner shown on every run", "macos-work-tools.sh",
         '  if [[ "${path_updated}" == "1" ]]; then\n    echo ""\n    printf', '  if true; then\n    echo ""\n    printf'),
        ("the banner never shown", "macos-work-tools.sh",
         '  if [[ "${path_updated}" == "1" ]]; then\n    echo ""\n    printf', '  if false; then\n    echo ""\n    printf'),
        ("the summary leaves the banner out", "macos-work-tools.sh",
         "  # PATH reload banner: only when", "  return 0\n  # PATH reload banner: only when"),
    ]
    runs = [(label, name, old, new) for label, old, new in both for name in NAMES] + one
    ok = True
    for label, name, old, new in runs:
        text = texts[name]
        if text.count(old) != 1 or old == new:
            print(f"  BROKEN {name}: {label}: the mutation matches {text.count(old)} times")
            ok = False
            continue
        found = check({name: text.replace(old, new)})
        setup = [f for f in found if f.startswith("SETUP ")]
        caught = bool(found) and not setup
        print(("  ok    " if caught else "  MISSED ") + f"{name}: {label}" + (f" ({setup[0][:150]})" if setup else ""))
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
    print("Homebrew on PATH: added once, only when nothing the login shell reads sets it up, by both "
          "macOS installers; the plan says so first; the banners only when a run changed a shell config")
    return 0


if __name__ == "__main__":
    sys.exit(main())
