#!/usr/bin/env python3
"""A Homebrew that belongs to another account is named in the plan and handed over, not failed on (#82).

/usr, which root owns and this account can't write to, stands in for the other account's Homebrew, so
the permission test is a real one. brew and sudo are stand-ins: nothing is ever chowned.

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

SCRIPTS = pathlib.Path(__file__).resolve().parent.parent / "scripts"
STEP = {"macos-ai-tools.sh": "install_homebrew", "macos-work-tools.sh": "install_homebrew",
        "macos-update.sh": "update_brew"}
BASH = "/bin/bash"
# Its folders are $PREFIX and $REPO, or $MINE once a chown has "worked".
BREW = """#!/bin/sh
case "$1" in
  --prefix) if [ -e "$MINE/done" ]; then echo "$MINE"; else echo "$PREFIX"; fi ;;
  --repository) if [ -e "$MINE/done" ]; then echo "$MINE"; else echo "$REPO"; fi ;;
  *) echo "brew $*" >> "$CALLS" ;;
esac
"""
SUDO = """#!/bin/sh
echo "sudo $*" >> "$CALLS"
[ "$SUDO_WORKS" = 1 ] || exit 1
touch "$MINE/done"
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


def run(name: str, text: str, call: str, prefix: str = "/usr", repo: str = "/usr", **env: str):
    """(output, what brew and sudo were asked to do). A stop, or a non-zero exit, is a failure."""
    with tempfile.TemporaryDirectory(prefix="csa-brew-") as t:
        root = pathlib.Path(t).resolve()
        (root / "bin").mkdir()
        for tool, body in (("brew", BREW), ("sudo", SUDO)):
            (root / "bin" / tool).write_text(body, encoding="utf-8")
            (root / "bin" / tool).chmod(0o755)
        (root / "mine/Cellar").mkdir(parents=True)
        (root / "calls").touch()
        script = "\n".join([
            "set -euo pipefail", 'has_command() { command -v "$1" >/dev/null 2>&1; }',
            *(f"{f}() {{ printf '{f.upper()} %s\\n' \"$*\"; }}" for f in ("info", "warn", "success", "abort")),
            *(function(text, f) for f in ("brew_unwritable", "brew_access_command", "brew_access_plan",
                                          "repair_brew_access", STEP[name])),
            call, "echo AFTER"])
        full = {k: v for k, v in os.environ.items() if k != "NONINTERACTIVE"}
        full.update({"PATH": f"{root}/bin:/usr/bin:/bin", "PREFIX": prefix.replace("MINE", f"{root}/mine"),
                     "REPO": repo.replace("MINE", f"{root}/mine"), "MINE": str(root / "mine"),
                     "CALLS": str(root / "calls"), "SUDO_WORKS": "1", **env})
        r = subprocess.run([BASH, "-c", script], env=full, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, text=True, timeout=60)
        expect(r.returncode == 0 and r.stdout.endswith("AFTER\n"), f"{name}: stopped: {r.returncode} {r.stdout}")
        return r.stdout[:-len("AFTER\n")], (root / "calls").read_text().splitlines()


USER = subprocess.run(["id", "-un"], capture_output=True, text=True).stdout.strip()


def the_plan_names_the_command_and_the_owner(texts: dict) -> None:
    for name, text in texts.items():
        out, calls = run(name, text, "brew_access_plan")
        expect("belongs to root" in out and f"sudo chown -R {USER} /usr\n" in out and not calls,
               f"{name}: {out!r} {calls}")


def it_is_handed_over_before_brew_is_used(texts: dict) -> None:
    for name, text in texts.items():
        out, calls = run(name, text, STEP[name])
        expect(calls[:2] == [f"sudo chown -R {USER} /usr", "brew update"] and "SUCCESS" in out and "WARN" not in out,
               f"{name}: {out!r} {calls}")


def on_intel_only_homebrews_own_folders_are_touched(texts: dict) -> None:
    for name, text in texts.items():
        _, calls = run(name, text, STEP[name], repo="MINE")
        chown = calls[0].split()
        expect(chown[:4] == ["sudo", "chown", "-R", USER] and "/usr" not in chown and "/usr/bin" in chown,
               f"{name}: {calls}")


def a_homebrew_of_ones_own_is_left_alone(texts: dict) -> None:
    for name, text in texts.items():
        out, _ = run(name, text, "brew_access_plan", prefix="MINE", repo="MINE")
        _, calls = run(name, text, STEP[name], prefix="MINE", repo="MINE")
        expect(out == "" and calls[0] == "brew update", f"{name}: {out!r} {calls}")


def a_refusal_is_said_and_the_run_goes_on(texts: dict) -> None:
    for name, text in texts.items():
        out, calls = run(name, text, STEP[name], SUDO_WORKS="0")
        expect(f"WARN This account still can't write to Homebrew" in out and out.count("sudo chown -R") >= 2
               and "SUCCESS" not in out and "brew update" in calls, f"{name}: {out!r} {calls}")


def nobody_is_asked_in_a_run_without_a_person(texts: dict) -> None:
    for name, text in texts.items():
        _, calls = run(name, text, STEP[name], NONINTERACTIVE="1")
        expect(calls[0] == f"sudo -n chown -R {USER} /usr", f"{name}: {calls}")


def every_plan_shows_it(texts: dict) -> None:
    for name, text in texts.items():
        code = "\n".join(ln for ln in function(text, "preflight").splitlines() if not ln.lstrip().startswith("#"))
        expect(code.count("brew_access_plan") == 1, f"{name}: the plan does not show it")


CASES = (the_plan_names_the_command_and_the_owner, it_is_handed_over_before_brew_is_used,
         on_intel_only_homebrews_own_folders_are_touched, a_homebrew_of_ones_own_is_left_alone,
         a_refusal_is_said_and_the_run_goes_on, nobody_is_asked_in_a_run_without_a_person, every_plan_shows_it)
MUTATIONS = (
    (it_is_handed_over_before_brew_is_used, "the step of 710fcf9", re.compile(r"^ +repair_brew_access\n", re.M), ""),
    (on_intel_only_homebrews_own_folders_are_touched, "take all of the prefix",
     'if [[ "$repo" == "$prefix" && ', "if [[ "),
    (a_homebrew_of_ones_own_is_left_alone, "do not ask whether it is writable",
     re.compile(r"! -w \"\$(prefix|dir)\" && ! -O \"\$(prefix|dir)\""), "1 == 1"),
    (a_refusal_is_said_and_the_run_goes_on, "stop when sudo is refused",
     re.compile(r'(  warn "This account still.*?\n)  return 0'), r"\1  return 1"),
    (nobody_is_asked_in_a_run_without_a_person, "ask anyway", "ask=(-n)", ":"),
    (every_plan_shows_it, "leave it out of the plan", re.compile(r"^ +brew_access_plan\n", re.M), ""),
)


def main() -> int:
    if os.geteuid() == 0:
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
