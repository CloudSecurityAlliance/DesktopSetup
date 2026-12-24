#!/usr/bin/env python3
"""A run that fails says so, in its exit status and in the last thing on screen.

Three defects, one theme: something went wrong and the installer's ending looked normal.

  #200  On macOS's /bin/bash 3.2 a `set -u` abort reaches an EXIT trap with $? already 0, and the
        script exits 0. An installer that crashed on an unbound variable reported success.
  #154  An internal setup that died partway was warned about once, mid-run. The closing to-do
        list left it out and still showed the "sign in" step that setup had already added.
  #156  Internal setups register with Claude Desktop only if its support folder exists, and
        Desktop creates that on first launch. On a fresh machine all of them skipped it silently.

Everything under test is extracted from the shipping scripts, never copied. `--self-test`
(ADR-005) runs the same cases against the exit status logic of 19972f7, and against scripts
broken on purpose. Each must be caught by the case named for it.

bash 5 gives a `set -u` abort status 1, so on Linux the unbound-variable case passes with the old
trap too. `ended_early_with_status_0` puts the trap in the same position on every bash: status 0,
last line not reached.

    python3 tests/test_failures_are_reported.py [--self-test]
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
SCRIPTS = pathlib.Path(__file__).resolve().parent.parent / "scripts"
HOOKED = ("macos-ai-tools.sh", "macos-plugins.sh", "macos-update.sh", "macos-work-tools.sh",
          "clone-and-claude.sh")
WITH_SETUPS = ("macos-ai-tools.sh", "macos-plugins.sh", "macos-update.sh")
LAST_LINE = "CSA_COMPLETED=1"

HELPERS = """set -euo pipefail
BLUE='' GREEN='' RESET=''
info() { printf 'INFO %s\\n' "$*"; }
success() { printf 'OK %s\\n' "$*"; }
warn() { printf 'WARN %s\\n' "$*"; }
csa_debug_hint() { echo HINT; }
"""

# The control: how the trap at 19972f7, the commit before the fix, decided the exit status. Reduced
# to that; its directory cleanup and second warning are left out.
OLD_TRAP = """csa_on_exit() {
  local status=$?
  if [[ $status -ne 0 ]]; then
    printf '\\n'
    warn "stopped early (exit $status). The last line above is where it got to."
  fi
  csa_debug_hint
  return $status
}
trap csa_on_exit EXIT
"""


class Failed(Exception):
    pass


def expect(ok: bool, message: str) -> None:
    if not ok:
        raise Failed(message)


def function(text: str, name: str) -> str:
    match = re.search(rf"^{re.escape(name)}\(\) \{{\n.*?^\}}\n", text, re.S | re.M)
    if not match:
        raise Failed(f"no {name}() found")
    return match.group(0)


def run(script: str, env: dict | None = None, home: str | None = None) -> tuple[int, str]:
    full = dict(os.environ)
    for key in ("CSA_COMPLETED", "CSA_TODO_FILE", "CSA_LOG", "CSA_REG_DIR"):
        full.pop(key, None)
    full.update(env or {})
    if home:
        full["HOME"] = home
    # From a file, not `bash -c SCRIPT`: on Windows an argument goes through the command line's
    # quoting, which mangled a long script's quotes and backslashes into "unexpected EOF while
    # looking for matching `\"'" (#163). newline="\n" so bash reads no CR.
    with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=False, encoding="utf-8", newline="\n") as fh:
        fh.write(script)
    try:
        r = subprocess.run([BASH, fh.name], env=full, stdin=subprocess.DEVNULL, timeout=60,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    finally:
        os.unlink(fh.name)
    return r.returncode, r.stdout.decode("utf-8", "replace")


# ── #200: the exit trap ─────────────────────────────────────────────

def trap_of(text: str) -> str:
    """From csa_on_exit to the trap line, so whatever the script resets before it comes too."""
    match = re.search(r"^csa_on_exit\(\) \{\n.*?^trap csa_on_exit EXIT\n", text, re.S | re.M)
    if not match:
        raise Failed("no csa_on_exit and trap found")
    return match.group(0)


def each_trap(texts: dict, body: str, env: dict | None = None):
    for name in HOOKED:
        rc, out = run(HELPERS + trap_of(texts[name]) + body, env)
        yield name, rc, out


def unbound_variable_is_a_failure(texts: dict) -> None:
    for name, rc, out in each_trap(texts, f'echo START\necho "$CSA_NOT_SET"\n{LAST_LINE}\n'):
        expect("START" in out and rc != 0, f"{name}: a crash exited {rc}")
        expect("stopped early" in out, f"{name}: a crash did not say it stopped early")


def ended_early_with_status_0(texts: dict) -> None:
    # With `set -e` off too: only then does returning from the trap, not exiting, leave the 0.
    for errexit in ("", "set +e\n"):
        for name, rc, out in each_trap(texts, f"{errexit}exit 0\n{LAST_LINE}\n"):
            expect(rc != 0, f"{name}: a run that never reached its last line exited 0")
            expect("stopped early" in out, f"{name}: it did not say it stopped early")


def a_failure_keeps_its_own_status(texts: dict) -> None:
    for name, rc, out in each_trap(texts, f"exit 7\n{LAST_LINE}\n"):
        expect(rc == 7 and "stopped early (exit 7)" in out, f"{name}: exit 7 became {rc}: {out}")


def a_finished_run_is_a_success(texts: dict) -> None:
    for name, rc, out in each_trap(texts, f"echo WORK\n{LAST_LINE}\n"):
        expect(rc == 0 and "stopped early" not in out, f"{name}: a finished run gave {rc}: {out}")
        expect(out.rstrip().endswith("HINT"), f"{name}: the debug hint is not last: {out}")


def the_environment_cannot_claim_success(texts: dict) -> None:
    for name, rc, _ in each_trap(texts, "exit 0\n", {"CSA_COMPLETED": "1"}):
        expect(rc != 0, f"{name}: an inherited CSA_COMPLETED made an unfinished run a success")


def an_unknown_cause_gets_no_number(texts: dict) -> None:
    for name, _, out in each_trap(texts, "exit 0\n"):
        expect("stopped early (before the end)" in out, f"{name}: invented a cause: {out}")


def each_script_ends_by_saying_it_finished(texts: dict) -> None:
    for name in HOOKED:
        lines = [ln for ln in texts[name].splitlines() if ln.strip()]
        expect(lines[-1] == LAST_LINE, f"{name}: the last line is {lines[-1]!r}")
        count = len(re.findall(r"^\s*CSA_COMPLETED=", texts[name], re.M))
        expect(count == 1, f"{name}: CSA_COMPLETED is set {count} times, not only at the end")


# ── #154 and #156: the closing list ─────────────────────────────────

SETUPS = ("csa-one-setup.sh", "csa-two-setup.sh", "csa-three-setup.sh")
SIGN_IN = "printf '20\\tSign in to {0}\\t-\\t-\\n' >> \"${{CSA_TODO_FILE:-/dev/null}}\"\necho RAN {0}\n"


def closing(texts: dict, name: str, dies: tuple = (), desktop: bool = False,
            opened: bool = False) -> str:
    """Run the real setup loop, and in macos-ai-tools.sh the real to-do list, against a stub gh.
    A setup that dies has added its own sign-in to-do first, as the real one had."""
    text = texts[name]
    keeps_list = name == "macos-ai-tools.sh"
    with tempfile.TemporaryDirectory(prefix="csa-reported-") as t:
        root = pathlib.Path(t).resolve()
        home = root / "home"
        apps = root / "Applications"
        home.mkdir()
        apps.mkdir()
        if desktop:
            (apps / "Claude.app").mkdir()
        if opened:
            (home / "Library/Application Support/Claude").mkdir(parents=True)
        for s in SETUPS:
            short = s[len("csa-"):-len("-setup.sh")]
            (root / s).write_text(SIGN_IN.format(short) + ("exit 1\n" if s in dies else ""),
                                  encoding="utf-8")
        loop = function(text, "setup_csa_internal_tools")
        parts = [HELPERS, f"""
CSA_MCP_GATE_REPO=example/gate
CSA_INTERNAL_SETUPS=({" ".join(SETUPS)})
has_command() {{ return 0; }}
repair_csa_registrations() {{ echo REPAIRED; }}
gh() {{
  case "$2" in
    status|repos/example/gate) return 0 ;;
    repos/example/gate/contents/internal-setup) printf '%s\\n' {" ".join(SETUPS)} ;;
    repos/example/gate/contents/internal-setup/*) base64 < "{root.as_posix()}/${{2##*/}}" ;;
    *) return 1 ;;
  esac
}}
""", loop]
        for helper in ("csa_internal_todo", "note_claude_desktop_first_run"):
            if helper in loop:
                body = function(text, helper)
                if helper == "note_claude_desktop_first_run":
                    expect(body.count('"/Applications/Claude.app"') == 1,
                           f"{name}: the app path is not there once")
                    body = body.replace('"/Applications/Claude.app"',
                                        f'"{apps.as_posix()}/Claude.app"')
                parts.append(body)
        end = "setup_csa_internal_tools\n"
        env = {}
        if keeps_list:
            parts += [function(text, "csa_todo_add"), function(text, "csa_show_todo_list")]
            end += "csa_show_todo_list\n"
            env["CSA_TODO_FILE"] = (root / "todo.tsv").as_posix()
        rc, out = run("\n".join(parts) + end, env, home.as_posix())
    expect(rc == 0, f"{name}: the setup loop ended the run with {rc}: {out[-400:]}")
    expect(all(f"RAN {n}" in out for n in ("one", "two", "three")),
           f"{name}: a failed setup stopped the ones after it: {out[-400:]}")
    return out


def after_repair(out: str) -> str:
    return out.split("REPAIRED", 1)[1]


def a_setup_that_dies_is_in_the_closing_list(texts: dict) -> None:
    out = closing(texts, "macos-ai-tools.sh", dies=("csa-two-setup.sh",))
    expect("4 things" in out and "1. Finish setting up csa-two: setup stopped partway" in out,
           f"the failed setup is not first in the list: {after_repair(out)}")
    for name in WITH_SETUPS[1:]:
        out = closing(texts, name, dies=("csa-two-setup.sh",))
        end = after_repair(out).strip().split("\n")
        expect(len(end) == 1 and end[0].startswith("WARN Finish setting up csa-two:"),
               f"{name}: keeps no list, and that was not the last thing it said: {end}")


def a_list_that_cannot_be_written_still_warns(texts: dict) -> None:
    text = texts["macos-ai-tools.sh"]
    parts = [HELPERS, function(text, "csa_todo_add"), function(text, "csa_internal_todo")]
    rc, out = run("\n".join(parts) + 'csa_internal_todo 5 "DO THIS"\necho AFTER\n',
                  {"CSA_TODO_FILE": "/dev/null/missing"})
    expect(rc == 0 and out.split("\n")[:2] == ["WARN DO THIS", "AFTER"], f"exit {rc}: {out}")


def the_summary_prints_what_it_cannot_list(texts: dict) -> None:
    """The real summary, on a machine where all three of its own to-dos apply."""
    text = texts["macos-ai-tools.sh"]
    parts = [HELPERS, """
CSA_PYTHON_PREFERRED=3.14
path_updated=false
has_command() { [[ "$1" == gh ]]; }
get_version() { echo 1; }
gh() { return 1; }
git() { return 1; }
brew() { return 1; }
find_csa_python() { return 1; }
gemini_desktop_state() { echo none; }
copilot_app_path() { :; }
needs_1password_integration() { return 0; }
""", function(text, "csa_todo_add"), function(text, "summary")]
    rc, out = run("\n".join(parts) + "summary\necho AFTER\n", {"CSA_TODO_FILE": "/dev/null/missing"})
    warned = [ln for ln in out.split("\n") if ln.startswith("WARN ")]
    expect(rc == 0 and "AFTER" in out, f"the summary ended the run with {rc}: {out[-300:]}")
    wanted = ("gh auth login", "git config --global user.name", "Integrate with 1Password CLI")
    expect(len(warned) == 3 and all(w in ln for w, ln in zip(wanted, warned)),
           f"not each instruction once, with its command: {warned}")


def an_empty_list_claims_nothing(texts: dict) -> None:
    """The file exists only once something tried to write to it: empty means that failed."""
    text = texts["macos-ai-tools.sh"]
    with tempfile.TemporaryDirectory(prefix="csa-reported-") as t:
        ledger = pathlib.Path(t).resolve() / "todo.tsv"
        ledger.touch()
        rc, out = run(HELPERS + function(text, "csa_show_todo_list") + "csa_show_todo_list\n",
                      {"CSA_TODO_FILE": ledger.as_posix()})
    expect(rc == 0 and out == "", f"exit {rc}: {out}")


def each_script_names_itself(_: dict) -> None:
    """The closing hint builds its re-run command from SCRIPT_LABEL: a wrong one runs another script."""
    seen = 0
    for path in sorted(SCRIPTS.glob("*.sh")) + sorted(SCRIPTS.glob("*.ps1")):
        for label in re.findall(r"""^\$?SCRIPT_LABEL\s*=\s*["']([^"']+)["']""",
                                path.read_text(encoding="utf-8"), re.M):
            seen += 1
            expect(label == path.name, f"{path.name} calls itself {label}")
    expect(seen == 10, f"found {seen} labels, not 10")


def no_home_does_not_end_the_run(texts: dict) -> None:
    for name in WITH_SETUPS:
        for line in ("unset HOME", "HOME="):
            rc, out = run(HELPERS + function(texts[name], "note_claude_desktop_first_run")
                          + f"{line}\nnote_claude_desktop_first_run\necho AFTER\n")
            expect(rc == 0 and out == "AFTER\n", f"{name}: {line}: exit {rc}: {out}")


def every_setup_that_dies_is_named(texts: dict) -> None:
    for name in WITH_SETUPS:
        out = closing(texts, name, dies=("csa-one-setup.sh", "csa-three-setup.sh"))
        expect("Finish setting up csa-one, csa-three:" in after_repair(out),
               f"{name}: not both named: {after_repair(out)}")


def nothing_is_said_when_nothing_failed(texts: dict) -> None:
    for name in WITH_SETUPS:
        for state in ({}, {"desktop": True, "opened": True}, {"opened": True}):
            out = closing(texts, name, **state)
            expect("Finish setting up" not in out and "Open Claude Desktop" not in out,
                   f"{name} {state}: a to-do for nothing: {after_repair(out)}")


def a_desktop_never_opened_is_mentioned(texts: dict) -> None:
    for name in WITH_SETUPS:
        out = after_repair(closing(texts, name, desktop=True))
        expect(out.count("Open Claude Desktop once") == 1, f"{name}: not said once: {out}")
    out = closing(texts, "macos-ai-tools.sh", desktop=True)
    expect("1. Open Claude Desktop once" in out, f"not ahead of the sign-ins: {out}")


CASES = (unbound_variable_is_a_failure, ended_early_with_status_0, a_failure_keeps_its_own_status,
         a_finished_run_is_a_success, the_environment_cannot_claim_success,
         an_unknown_cause_gets_no_number, a_list_that_cannot_be_written_still_warns,
         the_summary_prints_what_it_cannot_list, an_empty_list_claims_nothing,
         no_home_does_not_end_the_run, each_script_names_itself,
         each_script_ends_by_saying_it_finished, a_setup_that_dies_is_in_the_closing_list,
         every_setup_that_dies_is_named, nothing_is_said_when_nothing_failed,
         a_desktop_never_opened_is_mentioned)


def load() -> dict:
    return {n: (SCRIPTS / n).read_text(encoding="utf-8") for n in HOOKED}


# (the case that must catch it, what is broken, old text, new text)
MUTATIONS = (
    (ended_early_with_status_0, "trust a status of 0",
     '-z "${CSA_COMPLETED:-}"', '-n "${CSA_NEVER_SET:-}"'),
    (ended_early_with_status_0, "return from the trap instead of exiting",
     '  exit "$status"\n}\n', "  return $status\n}\n"),
    (the_environment_cannot_claim_success, "take CSA_COMPLETED from the environment",
     "unset CSA_COMPLETED\n", ""),
    (a_list_that_cannot_be_written_still_warns, "ignore a failed write to the list",
     '2>/dev/null >> "$CSA_TODO_FILE" || return 1\n', '2>/dev/null >> "$CSA_TODO_FILE" || true\n'),
    (the_summary_prints_what_it_cannot_list, "drop the GitHub sign-in when the list can't be written",
     '|| warn "Sign in to GitHub: gh auth login"', "|| true"),
    (the_summary_prints_what_it_cannot_list, "drop the 1Password step altogether",
     "  if needs_1password_integration; then\n", "  if false; then\n"),
    (an_empty_list_claims_nothing, "call an empty list nothing left to do",
     "printed the item instead.\n    return 0\n", 'printed the item instead.\n    success "Nothing left"\n    return 0\n'),
    (no_home_does_not_end_the_run, "assume HOME is set",
     '  if [[ -z "${HOME:-}" ]]; then\n    return 0\n  fi\n', ""),
    (each_script_ends_by_saying_it_finished, "do something after the last line",
     "\nCSA_COMPLETED=1\n", "\nCSA_COMPLETED=1\necho more\n"),
    (a_setup_that_dies_is_in_the_closing_list, "forget which setup failed",
     '      stopped_setups="${stopped_setups:+$stopped_setups, }${name%-setup.sh}"\n', "      :\n"),
    (every_setup_that_dies_is_named, "keep only the last failure",
     '"${stopped_setups:+$stopped_setups, }${name%-setup.sh}"', '"${name%-setup.sh}"'),
    (a_setup_that_dies_is_in_the_closing_list, "drop the item where no list is kept",
     '  warn "$2${3:+: $3}"\n}\n', "  :\n}\n"),
    (nothing_is_said_when_nothing_failed, "ask for Desktop to be opened every time",
     '  if [[ -d "$HOME/Library/Application Support/Claude" ]]; then\n    return 0\n  fi\n', ""),
    (a_desktop_never_opened_is_mentioned, "never look at Desktop",
     "  fi\n  note_claude_desktop_first_run\n", "  fi\n"),
)


def self_test() -> int:
    ok = True

    def must_fail(case, what: str, texts: dict) -> None:
        nonlocal ok
        try:
            case(texts)
        except Failed as e:
            print(f"  ok    {what}: caught by {case.__name__}\n          {str(e)[:140]!r}")
            return
        print(f"  FAIL  {what}: {case.__name__} still passes")
        ok = False

    old = {n: re.sub(r"^csa_on_exit\(\) \{\n.*?^trap csa_on_exit EXIT\n", lambda _: OLD_TRAP, t,
                     flags=re.S | re.M) for n, t in load().items()}
    must_fail(ended_early_with_status_0, "the exit status logic of 19972f7", old)
    version = subprocess.run([BASH, "-c", 'echo "${BASH_VERSINFO[0]}"'], capture_output=True,
                             text=True).stdout.strip()
    if version == "3":
        must_fail(unbound_variable_is_a_failure, "the same, crashing for real on bash 3.2", old)
    else:
        print(f"  note  bash {version} gives a crash status 1, so #200 itself is not reproduced here")
    for case, what, before, after in MUTATIONS:
        texts, hits = load(), 0
        for name in texts:
            count = texts[name].count(before)
            hits += count
            texts[name] = texts[name].replace(before, after)
        if not hits:
            print(f"  FAIL  {what}: the text to break is in no script")
            ok = False
            continue
        must_fail(case, what, texts)
    print("\nself-test " + ("passed" if ok else "FAILED"))
    return 0 if ok else 1


def main() -> int:
    if "--self-test" in sys.argv:
        return self_test()
    texts, failed = load(), 0
    for case in CASES:
        try:
            case(texts)
            print(f"  ok    {case.__name__}")
        except Failed as e:
            failed += 1
            print(f"  FAIL  {case.__name__}: {e}")
    print(f"\n{'FAILED: ' + str(failed) if failed else 'all ' + str(len(CASES))} case(s)"
          + ("" if failed else " passed"))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
