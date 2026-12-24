#!/usr/bin/env python3
"""A Homebrew that belongs to another account is named in the plan and handed over, not failed on (#82).

/usr, which root owns and this account can't write to, stands in for the other account's Homebrew, so
the permission test is a real one. It is reached through a link in a temporary folder, and the
stand-in for sudo re-points that link to a folder of our own: nothing is ever chowned.

`--self-test` (ADR-005) runs the same cases against scripts broken on purpose, the update step of
710fcf9, which went straight to `brew update`, among them.

    python3 tests/test_brew_access.py [--self-test]
"""
from __future__ import annotations

import os
import pathlib
import re
import subprocess
import sys
import tempfile

# Before anything at module level runs: this test needs /bin/bash, `id`, sudo and chown, and on
# a Windows host it crashed at import instead of saying it cannot run there. CI's Linux and macOS
# jobs run it (#163).
if os.name == "nt" and __name__ == "__main__":
    print("skipped: needs /bin/bash, id, sudo and chown; CI's Linux and macOS jobs run it")
    sys.exit(77)

SCRIPTS = pathlib.Path(__file__).resolve().parent.parent / "scripts"
STEP = {"macos-ai-tools.sh": "install_homebrew", "macos-work-tools.sh": "install_homebrew",
        "macos-update.sh": "update_brew"}
BASH = "/bin/bash"
BREW = """#!/bin/sh
case "$1" in
  --repository) echo "$REPO" ;;
  --cellar) echo "$CELLAR" ;;
  *) echo "brew $*" >> "$CALLS" ;;
esac
"""
SUDO = """#!/bin/sh
echo "sudo $*" >> "$CALLS"
case "$SUDO_DOES" in
  works) rm "$LINK"; ln -s "$MINE" "$LINK" ;;
  half) rm "$LINK"; ln -s "$SEALED" "$LINK" ;;       # ours now, and still read-only inside
  nothing) ;;
  *) exit 1 ;;
esac
"""


class Failed(Exception):
    pass


def expect(ok: bool, what: str) -> None:
    if not ok:
        raise Failed(what)


def function(text: str, name: str) -> str:
    m = re.search(rf"^{name}\(\) \{{.*?^\}}\n", text, re.S | re.M)
    expect(m is not None, f"no {name}()")
    return m.group(0)


def run(name: str, text: str, call: str, home: str = "LINK/usr", repo: str = "LINK/usr",
        cellar: str = "MINE/Cellar", **env: str):
    """(output, what brew and sudo were asked to do), with temporary paths as T. `home` stands for
    /opt/homebrew. A stop, or a non-zero exit, is a failure."""
    with tempfile.TemporaryDirectory(prefix="csa-brew-") as t:
        root = pathlib.Path(t).resolve()
        (root / "bin").mkdir()
        for tool, body in (("brew", BREW), ("sudo", SUDO)):
            (root / "bin" / tool).write_text(body, encoding="utf-8")
            (root / "bin" / tool).chmod(0o755)
        (root / "mine/usr/Cellar").mkdir(parents=True)
        (root / "mine/Cellar").mkdir()
        (root / "sealed/usr/Cellar").mkdir(parents=True)
        (root / "sealed/usr/Cellar").chmod(0o555)
        (root / "link").symlink_to("/")
        (root / "linked").symlink_to("/usr")
        (root / "calls").touch()

        def path(p: str) -> str:
            return p.replace("LINKED", f"{root}/linked").replace("LINK", f"{root}/link").replace("MINE", f"{root}/mine")

        script = "\n".join([
            "set -euo pipefail", 'has_command() { command -v "$1" >/dev/null 2>&1; }',
            *(f"{f}() {{ printf '{f.upper()} %s\\n' \"$*\"; }}" for f in ("info", "warn", "success", "abort")),
            # Writes a shell config under the real HOME; tests/test_brew_shellenv.py runs it (#247).
            "csa_persist_brew_shellenv() { :; }",
            *re.findall(r'^CSA_BREW_TAKEOVER=""$', text, re.M),
            *(function(text, f) for f in ("brew_access_plan", "repair_brew_access", STEP[name])), call, "echo AFTER"])
        expect(script.count("dir=/opt/homebrew") == 2, f"{name}: takes over something other than /opt/homebrew")
        script = script.replace("dir=/opt/homebrew", f"dir='{path(home)}'")
        full = {k: v for k, v in os.environ.items() if k not in ("NONINTERACTIVE", "CSA_BREW_TAKEOVER")}
        full.update({"PATH": f"{root}/bin:/usr/bin:/bin", "REPO": path(repo), "CELLAR": path(cellar),
                     "SEALED": f"{root}/sealed", "MINE": f"{root}/mine",
                     "LINK": f"{root}/link", "CALLS": str(root / "calls"), "SUDO_DOES": "works", **env})
        r = subprocess.run([BASH, "-c", script], env=full, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, text=True, timeout=60)
        expect(r.returncode == 0 and r.stdout.endswith("AFTER\n"), f"{name}: stopped: {r.returncode} {r.stdout}")
        return (r.stdout[:-len("AFTER\n")].replace(str(root), "T"),
                (root / "calls").read_text().replace(str(root), "T").splitlines())


USER = subprocess.run(["id", "-un"], capture_output=True, text=True).stdout.strip()


CHOWN = f"chown -Rx {USER} T/link/usr"      # -x: never into another disk mounted in there


def the_plan_names_the_command_and_the_owner(texts: dict) -> None:
    for name, text in texts.items():
        out, calls = run(name, text, "brew_access_plan")
        expect("belongs to root" in out and f"sudo {CHOWN}\n" in out and not calls, f"{name}: {out!r} {calls}")


def it_is_handed_over_before_brew_is_used(texts: dict) -> None:
    for name, text in texts.items():
        out, calls = run(name, text, f"brew_access_plan\n{STEP[name]}")
        expect(calls[:2] == [f"sudo {CHOWN}", "brew update"] and "SUCCESS" in out and "WARN" not in out,
               f"{name}: {out!r} {calls}")


def nothing_is_done_that_the_plan_did_not_say(texts: dict) -> None:
    for name, text in texts.items():
        for env in ({}, {"CSA_BREW_TAKEOVER": "root"}):         # and the environment is not the plan
            _, calls = run(name, text, STEP[name], **env)
            expect(calls[0] == "brew update", f"{name}: {env}: {calls}")


def anywhere_else_is_explained_and_left_alone(texts: dict) -> None:
    """An Intel Mac's /usr/local, a Homebrew cloned into some shared folder, /opt/homebrew as a link."""
    for name, text in texts.items():
        for home, repo, cellar in (("MINE/none", "/usr", "MINE/Cellar"), ("LINKED", "LINKED", "MINE/Cellar"),
                                   ("MINE/none", "MINE/usr", "/usr")):       # only the Cellar is someone else's
            out, calls = run(name, text, f"brew_access_plan\n{STEP[name]}", home=home, repo=repo, cellar=cellar)
            expect("brew doctor" in out and "chown" not in out and calls[0] == "brew update",
                   f"{name}: {home}: {out!r} {calls}")


def a_homebrew_of_ones_own_is_left_alone(texts: dict) -> None:
    for name, text in texts.items():
        out, calls = run(name, text, f"brew_access_plan\necho PLANNED\n{STEP[name]}", home="MINE/usr", repo="MINE/usr")
        expect(out.startswith("PLANNED") and calls[0] == "brew update", f"{name}: {out!r} {calls}")


def a_refusal_is_said_and_the_run_goes_on(texts: dict) -> None:
    for name, text in texts.items():
        for does in ("fail", "nothing", "half"):
            out, calls = run(name, text, f"brew_access_plan\n{STEP[name]}", SUDO_DOES=does)
            expect("WARN This account still can't write to Homebrew" in out and f"can run: sudo {CHOWN}" in out
                   and "SUCCESS" not in out and "brew update" in calls, f"{name}: {does}: {out!r} {calls}")


def nobody_is_asked_in_a_run_without_a_person(texts: dict) -> None:
    for name, text in texts.items():
        _, calls = run(name, text, f"brew_access_plan\n{STEP[name]}", NONINTERACTIVE="1")
        expect(calls[0] == f"sudo -n {CHOWN}", f"{name}: {calls}")


def every_plan_shows_it(texts: dict) -> None:
    for name, text in texts.items():
        code = "\n".join(ln for ln in function(text, "preflight").splitlines() if not ln.lstrip().startswith("#"))
        expect(len(re.findall(r"^ +brew_access_plan$", code, re.M)) == 1, f"{name}: the plan does not show it")


CASES = (the_plan_names_the_command_and_the_owner, it_is_handed_over_before_brew_is_used,
         nothing_is_done_that_the_plan_did_not_say, anywhere_else_is_explained_and_left_alone, a_homebrew_of_ones_own_is_left_alone,
         a_refusal_is_said_and_the_run_goes_on, nobody_is_asked_in_a_run_without_a_person, every_plan_shows_it)
MUTATIONS = (
    (it_is_handed_over_before_brew_is_used, "the step of 710fcf9", re.compile(r"^ +repair_brew_access\n", re.M), ""),
    (nothing_is_done_that_the_plan_did_not_say, "act without the plan",
     'if [[ -z "$CSA_BREW_TAKEOVER" ]]', "if false"),
    (nothing_is_done_that_the_plan_did_not_say, "believe the environment",
     re.compile(r'^CSA_BREW_TAKEOVER=""$', re.M), ": # gone"),
    (anywhere_else_is_explained_and_left_alone, "take it wherever it is",
     re.compile(r'if \[\[ "\$repo" != "\$dir" \|\| -L "\$dir" \]\]; then'), "if false; then"),
    (anywhere_else_is_explained_and_left_alone, "follow a link", ' || -L "$dir" ]]', " ]]"),
    (a_homebrew_of_ones_own_is_left_alone, "do not ask whether it is writable",
     ' && ! -w "$part" && ! -O "$part" ]]', " ]]"),
    (anywhere_else_is_explained_and_left_alone, "look at the repository only",
     'for part in "$repo" "$(brew --cellar 2>/dev/null)"; do', 'for part in "$repo"; do'),
    (a_refusal_is_said_and_the_run_goes_on, "trust sudo's word", re.compile(r'"\$dir" \\\n      && \[\[ -w.*?\]\]; then'), '"$dir"; then'),
    (a_refusal_is_said_and_the_run_goes_on, "look at the top folder only",
     ' && ( ! -d "$dir/Cellar" || -w "$dir/Cellar" ) ]]', " ]]"),
    (the_plan_names_the_command_and_the_owner, "cross into other disks", "chown -Rx", "chown -R"),
    (a_refusal_is_said_and_the_run_goes_on, "stop when sudo is refused",
     re.compile(r'(  warn "This account still.*?\n)  return 0'), r"\1  return 1"),
    (nobody_is_asked_in_a_run_without_a_person, "ask anyway", "ask=(-n)", ":"),
    (every_plan_shows_it, "leave it out of the plan", re.compile(r"^ +brew_access_plan\n", re.M), ""),
)


def main() -> int:
    # hasattr: Windows has no geteuid, and these cases only read the scripts' text (#163).
    if hasattr(os, "geteuid") and os.geteuid() == 0:
        print("FAIL: run this as an ordinary user; root can write to every folder")
        return 1
    texts = {n: (SCRIPTS / n).read_text(encoding="utf-8") for n in STEP}
    failed = 0
    if "--self-test" in sys.argv:
        for case, what, old, new in MUTATIONS:
            broken = {}
            for name, text in texts.items():
                broken[name] = old.sub(new, text) if isinstance(old, re.Pattern) else text.replace(old, new)
                if broken[name] == text:
                    print(f"  FAIL  {what}: {name} has nothing to break")
                    failed += 1
            try:
                case(broken)
            except Failed:
                print(f"  ok    {what}: caught by {case.__name__}")
            else:
                print(f"  FAIL  {what}: {case.__name__} still passes")
                failed += 1
        print("self-test " + ("FAILED" if failed else "passed"))
        return 1 if failed else 0
    for case in CASES:
        try:
            case(texts)
            print(f"  ok    {case.__name__}")
        except Failed as e:
            print(f"  FAIL  {case.__name__}: {e}")
            failed += 1
    print(f"\n{failed} of {len(CASES)} case(s) FAILED" if failed else f"\nall {len(CASES)} case(s) passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
