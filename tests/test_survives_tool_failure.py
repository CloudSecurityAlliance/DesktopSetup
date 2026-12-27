#!/usr/bin/env python3
"""A tool that fails must not take the installer down with it. Regression test for #51.

The report: a clean Mac, installer runs, and then

    ==> Claude Code environment already configured

    Warning: stopped early (exit 1). The last line above is where it got to.

No error text. Nothing else. The reason it was invisible is worth stating, because it is the
whole shape of the bug:

    already_added="$(claude plugin marketplace list 2>/dev/null \\
      | sed -n 's/.*GitHub (\\([^)]*\\)).*/\\1/p')"

`claude` had just been installed and had never been run, so `plugin marketplace list` exited
non-zero. Under `set -o pipefail` that makes the *pipeline* non-zero; the assignment inherits
it; an assignment is a simple command rather than a condition, so `set -e` terminated the
script. `2>/dev/null` had already discarded the reason. A silent, total failure caused by a
step that was supposed to be **silent-by-default and optional** — `setup_plugin_marketplaces`
begins with three `|| return 0` guards precisely because a user outside CSA-Internal should
sail past it without noticing.

`tools/check-pipeline-assignments.py` prevents the *class*. This proves the *behaviour*: with a
`claude` that fails exactly the way a freshly-installed one does, the function must return, the
caller must survive, and the run must continue.

The functions under test are extracted from the shipping scripts, so this cannot drift. All
three scripts that carry this step are checked, because the bug was in all three.

    python3 tests/test_survives_tool_failure.py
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
    r"""Absolute path to a POSIX bash. Resolved once, absolutely, for two reasons.

    These tests replace PATH with a stub-only directory, so a bare "bash" could not be
    found there. And on Windows a bare "bash" is resolved by CreateProcess against the
    PARENT process's PATH, which finds C:\Windows\System32\bash.exe -- the WSL launcher,
    not a shell. It exits 1 with a UTF-16LE "no installed distributions" message, so the
    failure reads as this test failing rather than as bash being absent.

    Git Bash counts as POSIX for our purposes: measured on MINGW64_NT-10.0-26200, it
    resolves and runs a shebang'd stub off PATH even though Windows cannot set the exec
    bit (chmod(0o755) leaves mode 0o666) and `test -x` on that stub reports false.
    """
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


# Windows needs these to locate its own per-user directories. Handing subprocess a minimal
# env is reasonable on POSIX and actively dangerous here: without LOCALAPPDATA the Python
# Install Manager roots itself at "Python" RELATIVE TO THE WORKING DIRECTORY, decides no
# interpreter is installed, and installs a 167 MB one into the repo -- while the test passes.
# Keep these; control only PATH and HOME, which is what these tests are actually about.
_KEEP_NT = ("SystemRoot", "SystemDrive", "ComSpec", "PATHEXT",
            "LOCALAPPDATA", "APPDATA", "USERPROFILE", "TEMP", "TMP")


def base_env() -> dict[str, str]:
    """Platform floor an env= dict must start from. Empty on POSIX, by design."""
    if os.name != "nt":
        return {}
    return {k: os.environ[k] for k in _KEEP_NT if k in os.environ}



ROOT = pathlib.Path(__file__).resolve().parent.parent
# (script, function) — macos-update.sh and macos-plugins.sh name theirs differently on purpose;
# check-duplication.py's PER_SCRIPT map records why.
TARGETS = [
    ("macos-ai-tools.sh", "setup_plugin_marketplaces"),
    ("macos-plugins.sh", "sync_plugin_marketplaces"),
    ("macos-update.sh", "sync_plugin_marketplaces"),
]


def extract(source: pathlib.Path, name: str) -> str:
    text = source.read_text(encoding="utf-8")
    # The one-line form first: the multi-line pattern, tried on a one-liner, runs on to the next
    # line that starts with "}" and so takes the following function too (has_command took csa_npm).
    m = (re.search(rf"^{re.escape(name)}\(\) \{{[^\n]*\}}$", text, re.M)
         or re.search(rf"^{re.escape(name)}\(\) \{{.*?^\}}", text, re.S | re.M))
    if not m:
        raise SystemExit(f"could not find {name} in {source.name}")
    return m.group(0)


# How a freshly-installed, never-authenticated Claude Code behaves: the binary exists, and the
# subcommand fails. This is the state a clean machine is in at exactly this point in the run,
# because the installer has just put `claude` on disk and nobody has logged in yet.
CLAUDE_STUB = """#!/bin/sh
if [ "$1" = "plugin" ]; then
  echo "Error: not authenticated" >&2
  exit 1
fi
exit 0
"""
# ...and one that works, so the happy path is covered too.
CLAUDE_OK = """#!/bin/sh
if [ "$1" = "plugin" ] && [ "$2" = "marketplace" ] && [ "$3" = "list" ]; then exit 0; fi
exit 0
"""


def run(script: str, func: str, claude: str) -> tuple[str, int]:
    source = ROOT / "scripts" / script
    with tempfile.TemporaryDirectory() as td:
        tmp = pathlib.Path(td)
        binm = tmp / "bin"
        binm.mkdir()
        (binm / "claude").write_text(claude, encoding="utf-8")
        (binm / "gh").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        for f in binm.iterdir():
            f.chmod(0o755)

        harness = f"""#!/usr/bin/env bash
set -euo pipefail
{extract(source, "has_command")}
info() {{ echo "INFO: $*"; }}
warn() {{ echo "WARN: $*"; }}
success() {{ echo "OK: $*"; }}
CSA_MARKETPLACES=(CloudSecurityAlliance/csa-plugins)
plugin_marketplace_repo() {{ echo "CloudSecurityAlliance/csa-plugins"; }}
{extract(source, "csa_marketplace_add")}
csa_internal_todo() {{ :; }}
{extract(source, func)}
{func}
echo "SURVIVED"
"""
        h = tmp / "harness.sh"
        h.write_text(harness, encoding="utf-8")
        env = {**base_env(), "PATH": f"{binm}:/usr/bin:/bin", "HOME": str(tmp)}
        p = subprocess.run([BASH, str(h)], capture_output=True, text=True, env=env)
        return (p.stdout + p.stderr), p.returncode


def main() -> int:
    failures: list[str] = []

    def check(cond: bool, label: str) -> None:
        print(f"    {'ok  ' if cond else 'FAIL'}  {label}")
        if not cond:
            failures.append(label)

    for script, func in TARGETS:
        print(f"\n{script} :: {func}")

        out, rc = run(script, func, CLAUDE_STUB)
        check("SURVIVED" in out, "THE #51 CASE: a claude that cannot list marketplaces "
                                 "does not kill the caller")
        check(rc == 0, f"the run exits 0, not 1 (got {rc})")

        out, rc = run(script, func, CLAUDE_OK)
        check("SURVIVED" in out and rc == 0, "a working claude still completes the step")

    print("\ncontrol: the unguarded assignment, which this test must still catch")
    source = ROOT / "scripts" / "macos-ai-tools.sh"
    broken = extract(source, "setup_plugin_marketplaces").replace(
        '| sed -n \'s/.*GitHub (\\([^)]*\\)).*/\\1/p\')" || already_added=""',
        '| sed -n \'s/.*GitHub (\\([^)]*\\)).*/\\1/p\')"')
    assert broken != extract(source, "setup_plugin_marketplaces"), \
        "control did not actually remove the guard — this test would be vacuous"
    with tempfile.TemporaryDirectory() as td:
        tmp = pathlib.Path(td)
        binm = tmp / "bin"
        binm.mkdir()
        (binm / "claude").write_text(CLAUDE_STUB, encoding="utf-8")
        (binm / "gh").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        for f in binm.iterdir():
            f.chmod(0o755)
        harness = ("#!/usr/bin/env bash\nset -euo pipefail\n"
                   + extract(source, "has_command") + "\n"
                   + 'info() { echo "INFO: $*"; }\nwarn() { echo "WARN: $*"; }\n'
                     'success() { echo "OK: $*"; }\n'
                     'CSA_MARKETPLACES=(CloudSecurityAlliance/csa-plugins)\n'
                   + extract(source, "csa_marketplace_add") + "\ncsa_internal_todo() { :; }\n"
                   + broken + "\nsetup_plugin_marketplaces\necho SURVIVED\n")
        h = tmp / "h.sh"
        h.write_text(harness, encoding="utf-8")
        p = subprocess.run([BASH, str(h)], capture_output=True, text=True,
                           env={**base_env(), "PATH": f"{binm}:/usr/bin:/bin", "HOME": str(tmp)})
        check("SURVIVED" not in (p.stdout + p.stderr) and p.returncode == 1,
              f"unguarded version dies silently with exit 1 (got rc={p.returncode})")

    # ---- a missing npm skips one tool, never the rest of the run (#232) ----
    # Each path said "skipping" and then returned 1 from an unguarded call, so `set -e` ended
    # the run there. PATH holds nothing, so no npm on the host can answer.
    for script, call, tool in (("macos-ai-tools.sh", "install_codex", "Codex CLI"),
                               ("macos-ai-tools.sh", "install_gemini", "Gemini CLI"),
                               ("macos-work-tools.sh", 'install_npm_package "Wrangler" wrangler wrangler', "Wrangler")):
        func = call.split()[0]
        print(f"\n{script} :: {func} with no npm (#232)")
        source = ROOT / "scripts" / script
        with tempfile.TemporaryDirectory() as td:
            tmp = pathlib.Path(td)
            (tmp / "bin").mkdir()
            harness = ("#!/usr/bin/env bash\nset -euo pipefail\n"
                       + extract(source, "has_command") + "\n"
                       + 'info() { echo "INFO: $*"; }\nwarn() { echo "WARN: $*"; }\n'
                         'csa_todo_add() { echo "TODO: $2"; }\n'
                         'codex_needs_migration=""\ngemini_needs_migration=""\n'
                         'gemini() { :; }\n'   # installed: only then is it updated (#167)
                       + extract(source, func) + f"\n{call}\necho SURVIVED\n")
            h = tmp / "h.sh"
            h.write_text(harness, encoding="utf-8")
            p = subprocess.run([BASH, str(h)], capture_output=True, text=True,
                               env={**base_env(), "PATH": str(tmp / "bin"), "HOME": str(tmp)})
            out = p.stdout + p.stderr
        check("SURVIVED" in out and p.returncode == 0,
              f"the run carries on after skipping {tool} (rc {p.returncode})")
        check(f"WARN: npm not found; skipping {tool}. Install Node.js with npm" in out,
              f"it says it skipped {tool}, and what to do")
        if script == "macos-ai-tools.sh":
            check(f"TODO: Install Node.js with npm, then run this script again: {tool} was skipped" in out,
                  f"the skip of {tool} goes on the to-do list")

    # A pending Homebrew -> npm migration must not uninstall anything when npm is missing: the
    # Homebrew copy is the only one there is, and nothing could replace it. Each function runs
    # with its migration pending and a brew that records every call.
    for func, tool, var in (("install_codex", "Codex CLI", "codex_needs_migration"),
                            ("install_gemini", "Gemini CLI", "gemini_needs_migration")):
        print(f"\nmacos-ai-tools.sh :: {func} with a Homebrew migration pending and no npm (#232)")
        source = ROOT / "scripts" / "macos-ai-tools.sh"
        with tempfile.TemporaryDirectory() as td:
            tmp = pathlib.Path(td)
            (tmp / "bin").mkdir()
            log = tmp / "brew.log"
            brew = tmp / "bin" / "brew"
            brew.write_text(f'#!/bin/sh\necho "$*" >> "{log}"\nexit 0\n', encoding="utf-8")
            brew.chmod(0o755)
            mig = func.replace("install_", "migrate_")
            harness = ("#!/usr/bin/env bash\nset -euo pipefail\n"
                       + extract(source, "has_command") + "\n"
                       + 'info() { echo "INFO: $*"; }\nwarn() { echo "WARN: $*"; }\n'
                         'csa_todo_add() { echo "TODO: $2"; }\n'
                         'codex_needs_migration=""\ngemini_needs_migration=""\n'
                       + f'{var}=brew\ncodex_brew_kind=cask\n'
                       + extract(source, mig) + "\n"
                       + extract(source, func) + f"\n{func}\necho SURVIVED\n")
            h = tmp / "h.sh"
            h.write_text(harness, encoding="utf-8")
            # The stub directory only: /bin is /usr/bin on a merged-/usr host, which can hold a real
            # npm. The stub's #!/bin/sh is an absolute path, so it needs nothing on PATH.
            p = subprocess.run([BASH, str(h)], capture_output=True, text=True,
                               env={**base_env(), "PATH": str(tmp / "bin"), "HOME": str(tmp)})
            out = p.stdout + p.stderr
            calls = log.read_text(encoding="utf-8") if log.exists() else ""
        check("SURVIVED" in out and p.returncode == 0, f"the run carries on (rc {p.returncode})")
        check(calls == "", f"the Homebrew {tool} is left installed (brew was called with: {calls.strip() or 'nothing'})")
        check(f"WARN: npm not found; skipping {tool}." in out, f"it says it skipped {tool}")

    # An npm install that fails after the Homebrew copy went must bring that copy back (#240). `view`
    # succeeds and `install` fails, which is the case the check before the uninstall can't see.
    for func, tool, var, name in (("install_codex", "Codex CLI", "codex_needs_migration", "codex"),
                                  ("install_gemini", "Gemini CLI", "gemini_needs_migration", "gemini-cli")):
        for back in (True, False):
            print(f"\nmacos-ai-tools.sh :: {func}: npm fails after the uninstall, brew install {'works' if back else 'fails too'} (#240)")
            source = ROOT / "scripts" / "macos-ai-tools.sh"
            with tempfile.TemporaryDirectory() as td:
                tmp = pathlib.Path(td)
                harness = ("#!/usr/bin/env bash\nset -euo pipefail\n"
                           + extract(source, "has_command") + "\n"
                           + 'info() { echo "INFO: $*"; }\nwarn() { echo "WARN: $*"; }\n'
                             'csa_todo_add() { echo "TODO: $2 [$4]"; }\n'
                             'npm() { [[ "$1" == view ]]; }\ncsa_npm() { return 1; }\n'
                             'brew() { echo "BREW: $* autoremove=${HOMEBREW_NO_AUTOREMOVE:-on}"; '
                             + ("" if back else '[[ "$1" != install ]]; ') + '}\n'
                             'codex_needs_migration=""\ngemini_needs_migration=""\n'
                           + f'{var}=brew\ncodex_brew_kind=cask\n'
                           + "\n".join(extract(source, f) for f in ("npm_can_replace", "restore_brew_cli",
                                                                   func.replace("install_", "migrate_"), func))
                           + f"\n{func}\necho SURVIVED\n")
                h = tmp / "h.sh"
                h.write_text(harness, encoding="utf-8")
                p = subprocess.run([BASH, str(h)], capture_output=True, text=True,
                                   env={**base_env(), "PATH": "/usr/bin:/bin", "HOME": str(tmp)})
                out = p.stdout + p.stderr
            check("SURVIVED" in out and p.returncode == 0, f"the run carries on (rc {p.returncode})")
            check("BREW: uninstall" in out and "autoremove=on" not in out.split("BREW: install")[0],
                  "the uninstall leaves node alone")
            check(f"BREW: install {name} " in out, f"the Homebrew {tool} is put back")
            check(("TODO:" not in out) if back else (f"WARN: {tool} is not installed now" in out and "[npm install -g @" in out),
                  "nothing is left to do" if back else "with both gone, it says so and what to run")

    # ---- the summary's npm row says "not found" instead of being blank (#232) ----
    # The summary's own `if has_command node; then ... fi` block, taken from each script and run
    # with a stub node and, in the second run, a stub npm. get_version pipes through `head`, so a
    # stub stands in for it: no host directory goes on PATH, and none has to be found (a host
    # lookup by a POSIX path list fails under Windows' Python, whose separator is ";").
    row = re.compile(r'^  if has_command node; then\n    echo "  Node\.js \.+ [^\n]*\n'
                     r'    echo "  npm \.+ [^\n]*\n  fi\n', re.M)
    for script in ("macos-ai-tools.sh", "macos-work-tools.sh"):
        print(f"\n{script} :: the summary's npm row (#232)")
        source = ROOT / "scripts" / script
        blocks = row.findall(source.read_text(encoding="utf-8"))
        check(len(blocks) == 1, f"one Node.js/npm summary block (found {len(blocks)})")
        if len(blocks) != 1:
            continue
        for with_npm in (False, True):
            with tempfile.TemporaryDirectory() as td:
                tmp = pathlib.Path(td)
                b = tmp / "bin"
                b.mkdir()
                (b / "node").write_text("#!/bin/sh\necho v26.0.0\n", encoding="utf-8")
                (b / "head").write_text('#!/bin/sh\nIFS= read -r line && printf "%s\\n" "$line"\n',
                                        encoding="utf-8")
                if with_npm:
                    (b / "npm").write_text("#!/bin/sh\necho 11.0.0\n", encoding="utf-8")
                for f in b.iterdir():
                    f.chmod(0o755)
                harness = ("#!/usr/bin/env bash\nset -euo pipefail\n"
                           + extract(source, "has_command") + "\n"
                           + extract(source, "get_version") + "\n" + blocks[0] + "echo SURVIVED\n")
                h = tmp / "h.sh"
                h.write_text(harness, encoding="utf-8")
                p = subprocess.run([BASH, str(h)], capture_output=True, text=True,
                                   env={**base_env(), "PATH": str(b), "HOME": str(tmp)})
                out = p.stdout + p.stderr
            if with_npm:
                check("  npm ............... 11.0.0\n" in out, "with npm, the row shows its version")
            else:
                check("  npm ............... not found\n" in out and "SURVIVED" in out,
                      "with node but no npm, the row says not found")

    # ---- "Run 'aws configure'" only when the AWS CLI is there to run (#229) ----
    # The Developer profile's next step, taken from the script and run with INSTALL_DEV=true, once
    # without an aws on PATH (its install failed) and once with a stub. Windows already checks.
    step = re.compile(r'^  if \[\[ "\$INSTALL_DEV" == true \]\][^\n]*\n'
                      r"    echo \"  - Run 'aws configure'[^\n]*\n  fi\n", re.M)
    source = ROOT / "scripts" / "macos-work-tools.sh"
    print("\nmacos-work-tools.sh :: the 'aws configure' next step (#229)")
    blocks = step.findall(source.read_text(encoding="utf-8"))
    check(len(blocks) == 1, f"one 'aws configure' next step (found {len(blocks)})")
    for with_aws in (False, True) if len(blocks) == 1 else ():
        with tempfile.TemporaryDirectory() as td:
            tmp = pathlib.Path(td)
            b = tmp / "bin"
            b.mkdir()
            if with_aws:
                (b / "aws").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
                (b / "aws").chmod(0o755)
            harness = ("#!/usr/bin/env bash\nset -euo pipefail\nINSTALL_DEV=true\n"
                       + extract(source, "has_command") + "\n" + blocks[0] + "echo SURVIVED\n")
            h = tmp / "h.sh"
            h.write_text(harness, encoding="utf-8")
            p = subprocess.run([BASH, str(h)], capture_output=True, text=True,
                               env={**base_env(), "PATH": str(b), "HOME": str(tmp)})
            out = p.stdout + p.stderr
        said = "Run 'aws configure'" in out
        if with_aws:
            check(said and "SURVIVED" in out, "with the AWS CLI, it says to run aws configure")
        else:
            check(not said and "SURVIVED" in out and p.returncode == 0,
                  "without the AWS CLI, it doesn't, and the run carries on")

    print()
    if failures:
        print(f"FAILED: {len(failures)} check(s)")
        return 1
    print("all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
