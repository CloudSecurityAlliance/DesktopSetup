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
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile

SCRIPTS = pathlib.Path(__file__).resolve().parent.parent / "scripts"
NAMES = ("macos-ai-tools.sh", "macos-work-tools.sh")
LINE = 'eval "$(/opt/homebrew/bin/brew shellenv)"'
WRITTEN = f"\n{LINE}\n"
ZENV = "export ZDOTDIR=$HOME/zdot\n"  # ~/.zshenv setting ZDOTDIR, as zsh's documentation shows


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


def sh_path(p: pathlib.Path) -> str:
    """p as bash itself spells it: str(p) on POSIX, `cygpath -u` on a Windows host (#163)."""
    if os.name != "nt":
        return str(p)
    return subprocess.run([BASH, "-c", 'cygpath -u "$1"', "_", str(p)],
                          capture_output=True, text=True, check=True).stdout.strip()

# $PREFIX: what `brew --prefix` says (empty: it fails). $HAS_BREW: brew is there; empty, it isn't
# until ensure_brew_in_path, as on a fresh Mac.
# $ARCH: what `uname -m` says.
STUBS = r"""
info()    { printf '==> %s\n' "$*"; }
success() { printf '==> %s\n' "$*"; }
warn()    { printf 'Warning: %s\n' "$*"; }
abort()   { printf 'Error: %s\n' "$*"; exit 1; }
plan_line() { printf "  %-22s %s\n" "$1" "$2"; }
has_command() { [[ "$1" == brew && -n "${HAS_BREW-}" ]]; }
brew() {
  [[ -n "${HAS_BREW-}" ]] || return 127
  case "$1" in
    --prefix) if [[ -n "${PREFIX-}" ]]; then echo "$PREFIX"; else return 1; fi ;;
    *) return 0 ;;
  esac
}
uname() { echo "${ARCH:-arm64}"; }
curl() { echo true; }
repair_brew_access() { :; }
ensure_brew_in_path() { HAS_BREW=1; }
# $FAIL_APPEND: the append of Homebrew's line fails, after every check before it passed.
printf() {
  if [[ -n "${FAIL_APPEND-}" && "$1" == '\n%s\n' ]]; then return 1; fi
  builtin printf "$@"
}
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
          "csa_zshenv_sets_zdotdir() {", "csa_brew_shellenv_target() {", "csa_brew_shellenv_line() {", "csa_brew_shellenv_plan_target() {",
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
    match = re.search(r"^  local brew_rc.*\n(?:.*\n)*?^  elif \[\[ -n \"\$brew_rc\" \]\]; then\n.*\n^  fi\n",
                      _block(text, "preflight() {", name), re.M)
    if not match:
        raise AssertionError(f"{name}: preflight has no Homebrew-on-PATH row")
    return "plan_row() {\n" + match.group(0) + "}\n"


def _row_at_top_level(text: str, name: str) -> bool:
    """Whether preflight's Homebrew-on-PATH row runs on every plan: no if, case, loop or { } group
    is open before it. _plan_row runs the row alone, so a condition around it would go unseen."""
    body = _block(text, "preflight() {", name)
    before = body[body.index("\n") + 1:body.index("\n  local brew_rc")]  # after preflight's own {
    opened = len(re.findall(r"^\s*(?:if|case|for|while|until)\b", before, re.M))
    opened += len(re.findall(r"\{\s*$", before, re.M))
    closed = len(re.findall(r"(?:^\s*|;\s*)(?:fi|esac|done)\b", before, re.M))
    closed += len(re.findall(r"^\s*\}\s*;?\s*$", before, re.M))
    return opened == closed


def _banner(text: str, name: str) -> str:
    """The summary's PATH reload banner, as a function."""
    match = re.search(r"^  # PATH reload banner.*\n(?:.*\n)*?^  fi\n", text, re.M)
    if not match:
        raise AssertionError(f"{name}: no PATH reload banner")
    return "banner() {\n" + match.group(0) + "}\n"


def run(text: str, name: str, call: str, home: pathlib.Path, etc: pathlib.Path, env: dict[str, str]) -> str:
    """Output of `call`, then `path_updated=<n>`, run on the script's own functions."""
    # Each script's own initializers, so a run that writes nothing shows what the script starts with.
    inits = [re.search(r"^" + v + r"=.*$", text, re.M) for v in ("path_updated", "CSA_BREW_RC_WRITTEN")]
    if not all(inits):
        raise AssertionError(f"{name}: cannot find path_updated's or CSA_BREW_RC_WRITTEN's initializer")
    parts = ["set -euo pipefail"] + [m.group(0) for m in inits] + [STUBS]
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
    script = "\n".join(parts).replace("/etc/paths", shlex.quote(etc.as_posix()) + "/paths")
    program.write_bytes(script.encode("utf-8") + b"\n")
    clean = {k: v for k, v in os.environ.items()
             if not (k.startswith(("BASH_FUNC_", "CSA_")) or
                     k in {"BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS", "ZDOTDIR", "XDG_CONFIG_HOME",
                           "NONINTERACTIVE", "PREFIX", "HAS_BREW", "ARCH", "FAIL_APPEND", "LC_ALL"})}
    base = {"HOME": str(home), "SHELL": "/bin/zsh", "PREFIX": "/opt/homebrew", "HAS_BREW": "1"}
    if sys.platform == "darwin":  # Apple's awk, the one a Mac runs and fixture_still_bites checks
        base["PATH"] = "/usr/bin:/bin:" + clean.get("PATH", "")
    # Its own process group, so a hang (a FIFO read) can be ended with every process it started.
    group = {"start_new_session": True} if os.name != "nt" else {}
    proc = subprocess.Popen([BASH, str(program)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            encoding="utf-8", env={**clean, **base, **env}, **group)
    try:
        out, _ = proc.communicate(timeout=20)
    except subprocess.TimeoutExpired:
        if group:
            os.killpg(proc.pid, signal.SIGKILL)
        else:
            proc.kill()
        proc.communicate()
        return f"HUNG: `{call}` did not finish in 20 seconds"
    if proc.returncode != 0:
        raise AssertionError(f"{name}: `{call}` exited {proc.returncode}: {out.strip()[-300:]}")
    return out


def problems(text: str, name: str) -> list[str]:
    found = []

    def case(label: str, call: str = "install_homebrew", env: dict[str, str] | None = None,
             files: dict[str, str] | None = None, links: dict[str, str] | None = None,
             etc_d: dict[str, str] | None = None, no_paths_d: bool = False,
             paths: str = "/usr/local/bin\n/usr/bin\n/bin\n/usr/sbin\n/sbin\n", fifos: tuple[str, ...] = (),
             read_only: tuple[str, ...] = (), blobs: dict[str, bytes] | None = None,
             expect: dict[str, str | None] | None = None, updated: int = 0,
             says: str = "", not_says: str = "") -> str:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            home, etc = root / "home", root / "etc"
            home.mkdir()
            etc.mkdir()
            (etc / "paths").write_text(paths, encoding="utf-8")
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
            for rel, body in (blobs or {}).items():
                (home / rel).write_bytes(body)
            for rel in fifos:
                os.mkfifo(home / rel)
            for rel in read_only:
                (home / rel).chmod(0o444)
            # An env value gets home as bash spells it. Git Bash converts HOME from C:\... to its
            # own /tmp/... form but leaves ZDOTDIR alone, so "<home>/zdot" stopped being under
            # $HOME and the ZDOTDIR cases failed on a Windows host (#163).
            out = run(text, name, call.replace("<home>", str(home)), home, etc,
                      {k: v.replace("<home>", sh_path(home)) for k, v in (env or {}).items()})
            if out.startswith("HUNG: "):
                found.append(f"{name}: {label}: {out[6:]}")
                return out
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
    case("an alias for a command in the prefix's bin: the line is added",
         files={".zshrc": "alias py=/opt/homebrew/bin/python3\n"}, expect={".zprofile": WRITTEN}, updated=1)
    case("a command in the prefix's bin, not the bin itself: the line is added",
         files={".zshrc": "export PYTHON=/opt/homebrew/bin/python3\n"}, expect={".zprofile": WRITTEN}, updated=1)
    # Homebrew on demand, in an alias or a function, is the user's own setup: left alone.
    for rel, body in ((".zshrc", "alias brewon='eval \"$(/opt/homebrew/bin/brew shellenv)\"'\n"),
                      (".zshrc", 'brew_on() { eval "$(/opt/homebrew/bin/brew shellenv)"; }\n')):
        case(f"Homebrew on demand ({body.split()[0]}): left alone", files={rel: body},
             expect={".zprofile": None}, not_says="Adding Homebrew")
    case("the prefix's bin with a trailing slash: nothing written",
         files={".zprofile": 'export PATH="/opt/homebrew/bin/:$PATH"\n'},
         expect={".zprofile": 'export PATH="/opt/homebrew/bin/:$PATH"\n'}, not_says="Adding Homebrew")
    case("a byte that isn't UTF-8 before Homebrew's line, in a UTF-8 locale: nothing written",
         blobs={".zprofile": b"# Andr\xe9\n" + LINE.encode() + b"\n"}, env={"LC_ALL": "en_US.UTF-8"},
         not_says="Adding Homebrew")
    case("another tree's bin ending in the prefix's: the line is added",
         files={".zshrc": "export PATH=/Volumes/Build/opt/homebrew/bin:$PATH\n"}, expect={".zprofile": WRITTEN},
         updated=1)
    case("the prefix's bin in a zsh path array: nothing written",
         files={".zshrc": "path=(/opt/homebrew/bin $path)\n"}, expect={".zprofile": None})
    case("the prefix only in a trailing comment: the line is added",
         files={".zshrc": "export EDITOR=vim # /opt/homebrew/bin\n"}, expect={".zprofile": WRITTEN}, updated=1)
    if hasattr(os, "mkfifo"):
        case("a FIFO among the startup files: skipped, not waited on", fifos=(".zshrc",),
             expect={".zprofile": WRITTEN}, updated=1)
    # What's on every shell's PATH already.
    case("Intel's /usr/local, in /etc/paths: nothing written", env={"PREFIX": "/usr/local"},
         expect={".zprofile": None})
    case("Intel's /usr/local, taken out of /etc/paths: the line is added", env={"PREFIX": "/usr/local"},
         paths="/usr/bin\n/bin\n", expect={".zprofile": '\neval "$(/usr/local/bin/brew shellenv)"\n'}, updated=1)
    case("a prefix in /etc/paths.d (Homebrew's installer, or .pkg): nothing written",
         etc_d={"homebrew": "/opt/homebrew/bin\n"}, expect={".zprofile": None})
    case("brew --prefix fails: nothing written", env={"PREFIX": ""}, expect={".zprofile": None})
    # ZDOTDIR: zsh reads ~/.zshenv, then its files from $ZDOTDIR.
    case("ZDOTDIR set in ~/.zshenv: written there", env={"ZDOTDIR": "<home>/zdot"},
         files={"zdot/.keep": "", ".zshenv": ZENV},
         expect={"zdot/.zprofile": WRITTEN, ".zprofile": None}, updated=1,
         says="Adding Homebrew to PATH in ~/zdot/.zprofile")
    case("ZDOTDIR, with a leftover ~/.zshrc zsh doesn't read: written there",
         env={"ZDOTDIR": "<home>/zdot"}, files={"zdot/.keep": "", ".zshenv": ZENV, ".zshrc": f"{LINE}\n"},
         expect={"zdot/.zprofile": WRITTEN}, updated=1)
    # With ZDOTDIR set, zsh reads one of the two .zshenv files and which can't be told: neither counts.
    for rel in (".zshenv", "zdot/.zshenv"):
        case(f"ZDOTDIR set, Homebrew only in {rel}: the line is added", env={"ZDOTDIR": "<home>/zdot"},
             files={"zdot/.keep": "", ".zshenv": ZENV, rel: ZENV * (rel == ".zshenv") + f"{LINE}\n"},
             expect={"zdot/.zprofile": WRITTEN}, updated=1)
    case("ZDOTDIR exported from ~/.zprofile, only read in ~/.zshenv: told the line",
         env={"ZDOTDIR": "<home>/zdot"},
         files={"zdot/.keep": "", ".zprofile": ZENV, ".zshenv": 'HISTFILE="${ZDOTDIR:-$HOME}/.zsh_history"\n'},
         expect={"zdot/.zprofile": None}, says=LINE, not_says="Adding Homebrew")
    case("ZDOTDIR set after a test in ~/.zshenv, not exported: told the line",
         files={".zshenv": "[[ -d ~/zdot ]] && ZDOTDIR=$HOME/zdot\n", "zdot/.keep": ""},
         expect={".zprofile": None, "zdot/.zprofile": None}, says=LINE, not_says="Adding Homebrew")
    case("ZDOTDIR typeset -x in ~/.zshenv: written there", env={"ZDOTDIR": "<home>/zdot"},
         files={"zdot/.keep": "", ".zshenv": "typeset -x ZDOTDIR=$HOME/zdot\n"},
         expect={"zdot/.zprofile": WRITTEN}, updated=1)
    case("ZDOTDIR exported from ~/.zprofile, which a new terminal reads first: told the line",
         env={"ZDOTDIR": "<home>/zdot"}, files={"zdot/.keep": "", ".zprofile": ZENV},
         expect={".zprofile": ZENV, "zdot/.zprofile": None}, says=LINE, not_says="Adding Homebrew")
    case("ZDOTDIR set in ~/.zshenv, not exported, with an old ~/.zprofile it skips: told the line",
         files={".zshenv": "export ZDOTDIR=$HOME/zdot\n", ".zprofile": f"{LINE}\n", "zdot/.keep": ""},
         expect={".zprofile": f"{LINE}\n", "zdot/.zprofile": None}, says=LINE, not_says="Adding Homebrew")
    case("ZDOTDIR set in ~/.zshenv, not exported: told the line, nothing written",
         files={".zshenv": "ZDOTDIR=$HOME/zdot\n", "zdot/.keep": ""},
         expect={".zprofile": None, "zdot/.zprofile": None}, says=LINE, not_says="Adding Homebrew")
    # Other login shells: told the line in their form, unless their own files set Homebrew up.
    case("bash: told the line, nothing written", env={"SHELL": "/bin/bash"},
         expect={".zprofile": None, ".bash_profile": None}, says=LINE)
    case("bash, set up in ~/.bash_profile: nothing said", env={"SHELL": "/bin/bash"},
         files={".bash_profile": f"{LINE}\n"}, not_says="isn't on PATH")
    case("bash, with a leftover ~/.zprofile it doesn't read: told the line", env={"SHELL": "/bin/bash"},
         files={".zprofile": f"{LINE}\n"}, says=LINE)
    case("bash, set up in ~/.profile, its only login file: nothing said", env={"SHELL": "/bin/bash"},
         files={".profile": f"{LINE}\n"}, not_says="isn't on PATH")
    case("bash, set up in a ~/.bashrc ~/.bash_profile sources: nothing said", env={"SHELL": "/bin/bash"},
         files={".bash_profile": "[ -f ~/.bashrc ] && . ~/.bashrc\n", ".bashrc": f"{LINE}\n"},
         not_says="isn't on PATH")
    case("bash, set up in a ~/.bashrc nothing sources: told the line", env={"SHELL": "/bin/bash"},
         files={".bash_profile": "", ".bashrc": f"{LINE}\n"}, says=LINE)
    case("bash, set up in ~/.profile behind an empty ~/.bash_profile: told the line", env={"SHELL": "/bin/bash"},
         files={".bash_profile": "", ".profile": f"{LINE}\n"}, says=LINE)
    case("Homebrew on demand with brew quoted: left alone",
         files={".zshrc": "alias brewon='eval \"$(\"/opt/homebrew/bin/brew\" shellenv)\"'\n"},
         expect={".zprofile": None}, not_says="Adding Homebrew")
    case("Homebrew on demand with backticks: left alone",
         files={".zshrc": "brewon() { eval `/opt/homebrew/bin/brew shellenv`; }\n"},
         expect={".zprofile": None}, not_says="Adding Homebrew")
    case("Nushell, with Homebrew in /etc/paths.d it never reads: told what to add",
         env={"SHELL": "/opt/homebrew/bin/nu"}, etc_d={"homebrew": "/opt/homebrew/bin\n"},
         says="Add /opt/homebrew/bin to PATH")
    case("pwsh, with an old ~/.profile it doesn't read: told what to add",
         env={"SHELL": "/opt/homebrew/bin/pwsh"}, files={".profile": f"{LINE}\n"},
         says="Add /opt/homebrew/bin to PATH")
    case("sh, set up in ~/.profile: nothing said", env={"SHELL": "/bin/sh"},
         files={".profile": f"{LINE}\n"}, not_says="isn't on PATH")
    case("tcsh: told what to add, not a line it can't run", env={"SHELL": "/bin/tcsh"},
         says="Add /opt/homebrew/bin to PATH", not_says="eval")
    case("tcsh, set up in ~/.tcshrc: nothing said", env={"SHELL": "/bin/tcsh"},
         files={".tcshrc": "setenv PATH /opt/homebrew/bin:$PATH\n"}, not_says="isn't on PATH")
    case("tcsh, set up in a ~/.cshrc it skips for ~/.tcshrc: told what to add", env={"SHELL": "/bin/tcsh"},
         files={".tcshrc": "", ".cshrc": "setenv PATH /opt/homebrew/bin:$PATH\n"},
         says="Add /opt/homebrew/bin to PATH")
    case("tcsh, set up in ~/.cshrc, with no ~/.tcshrc: nothing said", env={"SHELL": "/bin/tcsh"},
         files={".cshrc": "setenv PATH /opt/homebrew/bin:$PATH\n"}, not_says="isn't on PATH")
    case("tcsh, with a ~/.profile it doesn't read: told what to add", env={"SHELL": "/bin/tcsh"},
         files={".profile": f"{LINE}\n"}, says="Add /opt/homebrew/bin to PATH")
    case("fish: told fish's form", env={"SHELL": "/opt/homebrew/bin/fish"},
         says="/opt/homebrew/bin/brew shellenv | source", not_says="eval")
    case("fish, set up in conf.d: nothing said", env={"SHELL": "/opt/homebrew/bin/fish"},
         files={".config/fish/conf.d/brew.fish": "/opt/homebrew/bin/brew shellenv | source\n"},
         not_says="isn't on PATH")
    case("fish, set up under XDG_CONFIG_HOME: nothing said",
         env={"SHELL": "/opt/homebrew/bin/fish", "XDG_CONFIG_HOME": "<home>/xdg"},
         files={"xdg/fish/config.fish": "/opt/homebrew/bin/brew shellenv | source\n"}, not_says="isn't on PATH")
    case("fish, with a leftover ~/.config it doesn't read: told fish's form",
         env={"SHELL": "/opt/homebrew/bin/fish", "XDG_CONFIG_HOME": "<home>/xdg"},
         files={".config/fish/config.fish": "/opt/homebrew/bin/brew shellenv | source\n"},
         says="/opt/homebrew/bin/brew shellenv | source")
    # Where the line goes.
    case("~/.zprofile links to a regular file: written through it",
         files={"dotfiles/zprofile": "# mine\n"}, links={".zprofile": "<home>/dotfiles/zprofile"},
         expect={"dotfiles/zprofile": "# mine\n" + WRITTEN}, updated=1)
    case("~/.zprofile links to /dev/null: left alone, told the line", links={".zprofile": "/dev/null"},
         says=LINE, not_says="Adding Homebrew")
    case("~/.zprofile is a directory: left alone, told the line", files={".zprofile/x": ""},
         says=LINE, not_says="Adding Homebrew")
    if os.name == "nt" or os.geteuid() != 0:  # root writes a read-only file anyway
        case("~/.zprofile is read-only: left alone, told the line", files={".zprofile": "# mine\n"},
             read_only=(".zprofile",), expect={".zprofile": "# mine\n"}, says=LINE, not_says="Adding Homebrew")
    case("~/.zprofile is a dangling link: nothing created, told the line", links={".zprofile": "<home>/gone"},
         expect={"gone": None}, says=LINE, not_says="Adding Homebrew")
    # A write that fails (here, into a directory that doesn't exist; chmod would not stop root).
    case("ZDOTDIR's directory missing: told the line, nothing promised", env={"ZDOTDIR": "<home>/missing"},
         files={".zshenv": "export ZDOTDIR=$HOME/missing\n"}, says=LINE, not_says="Adding Homebrew")
    case("the append fails: told the line, not counted", env={"FAIL_APPEND": "1"},
         says="Could not write ~/.zprofile; its last line may be incomplete")
    case("a prefix with a space: told what to add, nothing written", env={"PREFIX": "/opt/home brew"},
         expect={".zprofile": None}, says="Add /opt/home brew/bin to PATH")

    # The plan says what the run will do, from the same functions, in the preflight's own row,
    # which runs on every plan.
    if not _row_at_top_level(text, name):
        found.append(f"{name}: the plan's Homebrew-on-PATH row is inside a condition in preflight")
    add, tell = "add to ~/.zprofile, for new terminals", "tell you what to add, for new terminals"
    maybe = "add to ~/.zprofile, if Homebrew's installer doesn't add it to the system PATH"
    for label, env, no_paths_d, want in (
            ("brew found", {}, False, add),
            ("no brew, Apple silicon: its installer may add /etc/paths.d/homebrew",
             {"HAS_BREW": "", "ARCH": "arm64"}, False, maybe),
            ("no brew, Apple silicon, no /etc/paths.d", {"HAS_BREW": "", "ARCH": "arm64"}, True, add),
            ("no brew, Intel", {"HAS_BREW": "", "ARCH": "x86_64"}, False, ""),
            ("another shell", {"SHELL": "/bin/bash"}, False, tell),
            ("ZDOTDIR's directory missing", {"ZDOTDIR": "<home>/missing"}, False, tell)):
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
    out = case("the banner after a run that wrote nothing", call="install_homebrew; banner",
               files={".zprofile": WRITTEN})
    if BANNER in out:
        found.append(f"{name}: the banner is shown after a run that wrote nothing")
    for env, files, note in (({"ZDOTDIR": "<home>/zdot"}, {"zdot/.keep": "", ".zshenv": ZENV}, True),
                             ({}, {}, False)):
        out = case(f"the banner's note, ZDOTDIR {'set' if note else 'unset'}", call="install_homebrew; banner",
                   env=env, files=files, updated=1)
        if (NOTE in out) != note:
            found.append(f"{name}: the banner {'omits' if note else 'shows'} the note with ZDOTDIR "
                         f"{'set' if note else 'unset'}")
        # The work tools write nothing else, so their note can't say "too".
        if name == "macos-work-tools.sh" and note and "source that file instead" not in out:
            found.append(f"{name}: the banner's note doesn't say to source that file instead")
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
        ("run before a fresh Homebrew is on PATH", "  ensure_brew_in_path\n  csa_persist_brew_shellenv\n}\n",
         "  csa_persist_brew_shellenv\n  ensure_brew_in_path\n}\n"),
        ("the user's setup not looked for",
         '    if csa_file_names_dir "$f" "$prefix/bin"; then return 0; fi\n', "    :\n"),
        ("comments counted as a setup", 'sub(/^#.*/, ""); sub(/[[:space:]]#.*/, ""); ', ""),
        ("trailing comments counted as a setup", ' sub(/[[:space:]]#.*/, "");', ""),
        ("a bare `brew shellenv` counted as a setup", "s = $0; off = 0\n",
         "s = $0; off = 0; if (/brew shellenv/) { found = 1; exit }\n"),
        ("any mention of the prefix's bin counted",
         '(c == "" || index(":;=)` \\t\\"", c) || c == q || sh)', "(1)"),
        ("a quoted brew not counted as Homebrew's line",
         '(substr(rest, 1, 5) == "/brew" && (b == "\\"" || b == q || b == "`") && substr(rest, 7, 9) == " shellenv")', "0"),
        ("a path matched from anywhere", '(substr(d, 1, 1) != "/" || p == "" ||', "(1 ||"),
        ("a path after a backtick not matched", 'index(":;=(` \\t\\"", p)', 'index(":;=( \\t\\"", p)'),
        ("ZDOTDIR counted as set wherever it's named", "'(^|[^[:alnum:]_$])ZDOTDIR='", "ZDOTDIR"),
        ("a ZDOTDIR assigned after a test missed", "'(^|[^[:alnum:]_$])ZDOTDIR='",
         "'^[[:space:]]*((export|typeset[[:space:]]+-x)[[:space:]]+)?ZDOTDIR='"),
        ("~/.profile read for any shell", "    */sh|*/ksh|*/dash) printf", "    *) printf"),
        ("the run starts with path_updated=1", "\npath_updated=0 ", "\npath_updated=1 "),
        ("a path after an opening bracket not matched", 'index(":;=(` \\t\\"", p)', 'index(":;=` \\t\\"", p)'),
        ("Homebrew's own line not counted", "c == q || sh))", "c == q))"),
        ("/etc/paths.d not read", 'grep -qsxF "$1" /etc/paths /etc/paths.d/* 2>/dev/null',
         'grep -qsxF "$1" /etc/paths 2>/dev/null'),
        ("Intel's prefix assumed on PATH", 'csa_brew_on_default_path() {\n  grep',
         'csa_brew_on_default_path() {\n  [[ "$1" == /usr/local/bin ]] && return 0\n  grep'),
        ("the default PATH not consulted",
         '      if csa_brew_on_default_path "$prefix/bin"; then return 0; fi ;;\n', "      : ;;\n"),
        ("the default PATH trusted for any shell", "    */zsh|*/bash|*/sh|*/ksh|*/dash|*/fish|*/tcsh|*/csh)\n",
         "    *)\n"),
        ("path_updated not set", "    path_updated=1\n    CSA_BREW_RC_WRITTEN", "    CSA_BREW_RC_WRITTEN"),
        ("the file written not recorded", '    CSA_BREW_RC_WRITTEN="$target"\n', ""),
        ("written to ~/.zshrc", 'target="${ZDOTDIR:-$HOME}/.zprofile"', 'target="${ZDOTDIR:-$HOME}/.zshrc"'),
        ("ZDOTDIR's files not read", 'local dir="${ZDOTDIR:-$HOME}" conf', 'local dir="$HOME" conf'),
        ("both .zshenv files counted with ZDOTDIR set",
         '      if [[ "$dir" == "$HOME" ]]; then printf \'%s\\n\' "$HOME/.zshenv"; fi\n',
         '      printf \'%s\\n\' "$HOME/.zshenv" "$dir/.zshenv"\n'),
        ("~/.zshenv never counted", 'if [[ "$dir" == "$HOME" ]]; then', "if false; then"),
        ("aliases skipped", "    { sub(/^#.*/", "    /^[[:space:]]*alias[[:space:]]/ { next }\n    { sub(/^#.*/"),
        ("a trailing slash not accepted", '        if (c == "/" && !sh) c = substr(rest, 2, 1)\n', ""),
        ("tcsh's ~/.cshrc read beside ~/.tcshrc",
         '      if [[ -e "$HOME/.tcshrc" ]]; then printf \'%s\\n\' "$HOME/.tcshrc"; else printf \'%s\\n\' "$HOME/.cshrc"; fi\n',
         '      printf \'%s\\n\' "$HOME/.tcshrc" "$HOME/.cshrc"\n'),
        ("a directory that can't be written promised", ' || [[ ! -e "$target" && ! -w "${target%/*}" ]]', ""),
        ("ZDOTDIR's origin not checked", '    if [[ "$zdot_set" != "$zdot_named" ]]; then', "    if false; then"),
        ("ZDOTDIR trusted wherever it was set",
         '    if csa_zshenv_sets_zdotdir; then zdot_named=yes; fi\n', "    zdot_named=$zdot_set\n"),
        ("bash's other login files read", '"$HOME/.bashrc"; fi\n          break\n', '"$HOME/.bashrc"; fi\n'),
        ("bash's first login file assumed", '        if [[ -e "$f" ]]; then\n', "        if true; then\n"),
        ("bash's sourced ~/.bashrc not read",
         '          if csa_file_names_dir "$f" .bashrc; then printf \'%s\\n\' "$HOME/.bashrc"; fi\n', ""),
        ("bash's ~/.bashrc read when nothing sources it", 'if csa_file_names_dir "$f" .bashrc; then', "if true; then"),
        ("tcsh read as another shell", "    */tcsh|*/csh)\n", "    */nothing)\n"),
        ("bash read as another shell", "    */bash)\n      # A login bash", "    */nothing)\n      # A login bash"),
        ("XDG_CONFIG_HOME ignored", 'conf="${XDG_CONFIG_HOME:-$HOME/.config}"', 'conf="$HOME/.config"'),
        ("written for any shell", 'if [[ "${SHELL:-/bin/zsh}" != */zsh || -z', "if [[ -z"),
        ("fish told the eval form", "    */fish) printf '%s/bin/brew shellenv | source\\n' \"$1\" ;;\n", ""),
        ("every shell told the eval form", "    */zsh|*/bash|*/sh|*/ksh|*/dash) printf", "    *) printf"),
        ("any prefix written", "  case \"$1\" in *[!A-Za-z0-9/._+-]*) return 0 ;; esac\n", ""),
        ("written into anything", '[[ -e "$target" && ! -f "$target" ]]', "false"),
        ("a dangling link followed", '[[ -L "$target" && ! -e "$target" ]]', "false"),
    ] + ([] if sys.platform != "darwin" else [
        # Only macOS awk stops at a byte that isn't UTF-8; mawk and gawk read on.
        ("the scan read as characters", "LC_ALL=C awk -v d=", "awk -v d="),
    ]) + ([] if not hasattr(os, "mkfifo") else [
        # Only where the FIFO case runs: Windows has no mkfifo, so there nothing could catch it (#163).
        ("FIFOs read", '  [[ -f "$1" ]] || return 1\n', ""),
    ]) + ([] if os.name != "nt" and os.geteuid() == 0 else [
        ("a read-only file written", ' ||\n     [[ -e "$target" && ! -w "$target" ]]', ""),
    ]) + [
        ("counted even when the write failed",
         '  if printf \'\\n%s\\n\' "$line" >> "$target"; then\n    path_updated=1\n',
         '  path_updated=1\n  if printf \'\\n%s\\n\' "$line" >> "$target"; then\n'),
        ("the plan guesses Intel on Apple silicon", '  elif [[ "$(uname -m)" == arm64 ]]; then',
         '  elif [[ "$(uname -m)" == never ]]; then'),
        ("the plan certain of a write Homebrew's installer may make unneeded",
         '    if [[ -d /etc/paths.d ]]; then maybe="?"; fi\n', ""),
        ("the plan's row not from the shared function", 'brew_rc="$(csa_brew_shellenv_plan_target)"', 'brew_rc=""'),
        ("the banner's note left out", "      echo \"  Homebrew's line is in", "      : \"  Homebrew's line is in"),
    ]
    one = [
        ("the plan's row dropped", "macos-ai-tools.sh",
         '    echo "  Homebrew on PATH .. add to $(csa_tilde "$brew_rc")$brew_when"\n', "    :\n"),
        ("the plan's row dropped", "macos-work-tools.sh",
         '    plan_line "Homebrew on PATH" "add to $(csa_tilde "$brew_rc")$brew_when"\n', "    :\n"),
        ("the banner shown on every run", "macos-work-tools.sh",
         '  if [[ "${path_updated}" == "1" ]]; then\n    echo ""\n    printf', '  if true; then\n    echo ""\n    printf'),
        ("the banner never shown", "macos-work-tools.sh",
         '  if [[ "${path_updated}" == "1" ]]; then\n    echo ""\n    printf', '  if false; then\n    echo ""\n    printf'),
        ("the summary leaves the banner out", "macos-work-tools.sh",
         "  # PATH reload banner: only when", "  return 0\n  # PATH reload banner: only when"),
    ]
    runs = [(label, name, old, new) for label, old, new in both for name in NAMES] + one
    for name in NAMES:  # the whole row wrapped in a condition, so the script still parses
        row = re.search(r"^  local brew_rc.*\n(?:.*\n)*?^  elif \[\[ -n \"\$brew_rc\" \]\]; then\n.*\n^  fi\n",
                        texts[name], re.M)
        if row:
            runs.append(("the plan's row only when Homebrew is found", name, row.group(0),
                         "  if has_command brew; then\n" + row.group(0) + "  fi\n"))
            runs.append(("the plan's row in a group only when Homebrew is found", name, row.group(0),
                         "  has_command brew && {\n" + row.group(0) + "  }\n"))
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


def fixture_still_bites() -> list[str]:
    """On macOS, the case for a byte that isn't UTF-8 proves LC_ALL=C only while Apple's awk still
    stops at such a byte. The self-test shows it, but runs only on Ubuntu in CI, so check it here."""
    if sys.platform != "darwin":
        return []
    done = subprocess.run(["/usr/bin/awk", '{ sub(/^#.*/, "") }'], input=b"# Andr\xe9\n",
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                          env={"PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"}, timeout=20)
    if done.returncode == 0:
        return ["macOS awk no longer stops at a byte that isn't UTF-8: the Latin-1 case proves nothing now"]
    return []


def main() -> int:
    if "--self-test" in sys.argv[1:]:
        return 0 if self_test() else 1
    found = check({n: (SCRIPTS / n).read_text(encoding="utf-8") for n in NAMES}) + fixture_still_bites()
    for line in found:
        print(f"  FAIL  {line}")
    if found:
        return 1
    print("Homebrew on PATH: added once, only when nothing the login shell reads sets it up, by both "
          "macOS installers; the plan says so first; the banners only when a run changed a shell config")
    return 0


if __name__ == "__main__":
    sys.exit(main())
