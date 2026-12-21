#!/usr/bin/env python3
"""A git rule left over from an SSH setup does not stop the plugin marketplaces (#152).

`url."git@github.com:".insteadOf "https://github.com/"` turns Claude Code's HTTPS fallback back into
SSH. The real git runs here, on a config made for the test, so what is proved is git's own answer to
"where does this address go", not a copy of its rules. claude and ssh are stand-ins.

`--self-test` (ADR-005) runs the same cases against scripts broken on purpose, the plain
`claude plugin marketplace add` of 710fcf9 among them.

    python3 tests/test_marketplace_https.py [--self-test]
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
NAMES = ("macos-ai-tools.sh", "macos-plugins.sh", "macos-update.sh")
REPO = "CloudSecurityAlliance-Internal/CSA-Plugins"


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


# Fails, as Claude Code does, unless git would really use HTTPS.
CLAUDE = """#!/bin/sh
to="$(git ls-remote --get-url "https://github.com/$4.git")"
echo "$* -> $to as $(git config user.name)"
case "$to" in https://*) exit 0 ;; *) exit 1 ;; esac
"""
SSH = """#!/bin/sh
echo "$*" >> "$SSH_LOG"
[ "$SSH_WORKS" = 1 ] || exit 255
printf '003f%s HEAD\\n0000' 0123456789012345678901234567890123456789 | sed 's/^003f/0032/'
"""
SSH_RULE = '[url "git@github.com:"]\n\tinsteadOf = https://github.com/\n'
ORG_RULE = ('[url "git@github.com:CloudSecurityAlliance-Internal/"]\n'
            "\tinsteadOf = https://github.com/CloudSecurityAlliance-Internal/\n")
OTHER_RULE = '[url "git@example.com:"]\n\tinsteadOf = https://example.com/\n'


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


def run(text: str, call: str, config: str, ssh_works: bool = False, env: dict | None = None):
    """(exit status, output, the ssh stand-in's calls, the git config afterwards)"""
    with tempfile.TemporaryDirectory(prefix="csa-https-") as t:
        root = pathlib.Path(t).resolve()
        (root / "bin").mkdir()
        for name, body in (("claude", CLAUDE), ("ssh", SSH)):
            (root / "bin" / name).write_text(body, encoding="utf-8")
            (root / "bin" / name).chmod(0o755)
        (root / "gitconfig").write_text(config, encoding="utf-8")
        script = "\n".join([
            "set -euo pipefail", "warn() { printf 'WARN %s\\n' \"$*\"; }",
            'has_command() { command -v "$1" >/dev/null 2>&1; }',
            function(text, "csa_marketplace_add"), function(text, "note_github_over_ssh"),
            function(text, "csa_internal_todo"), call, "echo AFTER"])
        full = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "CSA_"))}
        full.update({"PATH": f"{root}/bin{os.pathsep}{os.environ['PATH']}", "HOME": str(root),
                     "GIT_CONFIG_GLOBAL": str(root / "gitconfig"), "GIT_CONFIG_NOSYSTEM": "1",
                     "SSH_LOG": str(root / "ssh.log"), "SSH_WORKS": "1" if ssh_works else "0"})
        full.update(env or {})
        r = subprocess.run([BASH, "-c", script], env=full, cwd=root, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        log = root / "ssh.log"
        return (r.returncode, r.stdout.decode(), log.read_text() if log.exists() else "",
                (root / "gitconfig").read_text(encoding="utf-8"))


def the_rule_does_not_reach_the_marketplace(texts: dict) -> None:
    for name, text in texts.items():
        for config in (SSH_RULE, ORG_RULE, SSH_RULE + ORG_RULE, ""):
            rc, out, _, after = run(text, f"csa_marketplace_add {REPO}", config)
            expect(rc == 0 and f"plugin marketplace add {REPO} -> https://github.com/{REPO}.git" in out,
                   f"{name}: exit {rc}: {out}")
            expect(after == config, f"{name}: the person's git config was changed")


def settings_already_in_the_environment_are_kept(texts: dict) -> None:
    env = {"GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "user.name", "GIT_CONFIG_VALUE_0": "Kept"}
    for name, text in texts.items():
        rc, out, _, _ = run(text, f"csa_marketplace_add {REPO}", SSH_RULE, env=env)
        expect(rc == 0 and f"-> https://github.com/{REPO}.git as Kept" in out, f"{name}: exit {rc}: {out}")


def the_installers_use_it(texts: dict) -> None:
    for name, text in texts.items():
        code = "\n".join(ln for ln in text.split("\n") if not ln.lstrip().startswith("#"))
        expect(code.count("claude plugin marketplace add") == 1, f"{name}: adds one some other way")
        expect(code.count('csa_marketplace_add "$repo"') == 2, f"{name}: not used at both places")
        expect(len(re.findall(r"^  note_github_over_ssh$", code, re.M)) == 1, f"{name}: never says so")


def a_rule_that_breaks_is_explained(texts: dict) -> None:
    for name, text in texts.items():
        rc, out, ssh, after = run(text, "note_github_over_ssh", OTHER_RULE + SSH_RULE)
        expect(rc == 0 and "AFTER" in out and out.count("WARN") == 1, f"{name}: exit {rc}: {out}")
        expect("BatchMode=yes" in ssh, f"{name}: ssh could stop to ask something: {ssh}")
        expect(after == OTHER_RULE + SSH_RULE, f"{name}: the person's git config was changed")
        command = re.search(r": (git config --global --unset-all .*)$", out, re.M)
        expect(command is not None, f"{name}: gives no command: {out}")
        # The command it prints is run, and must remove that rule and leave the other.
        rc, out, _, after = run(text, command.group(1), OTHER_RULE + SSH_RULE)
        expect(rc == 0 and "github.com" not in after and "insteadOf = https://example.com/" in after,
               f"{name}: the command it prints: exit {rc}: {out} {after}")


def a_rule_that_works_is_left_alone(texts: dict) -> None:
    for name, text in texts.items():
        for config, works in ((SSH_RULE, True), ("", False), (OTHER_RULE, False)):
            rc, out, _, _ = run(text, "note_github_over_ssh", config, ssh_works=works)
            expect(rc == 0 and out == "AFTER\n", f"{name}: {config!r}: exit {rc}: {out}")


CASES = (the_rule_does_not_reach_the_marketplace, settings_already_in_the_environment_are_kept,
         the_installers_use_it, a_rule_that_breaks_is_explained, a_rule_that_works_is_left_alone)
MUTATIONS = (
    (the_rule_does_not_reach_the_marketplace, "the plain add of 710fcf9",
     re.compile(r'  env "GIT_CONFIG_COUNT.*?\\\n    claude'), "  claude"),
    (settings_already_in_the_environment_are_kept, "forget settings already in the environment",
     'n="${GIT_CONFIG_COUNT:-0}"', "n=0"),
    (the_installers_use_it, "add one the plain way",
     'csa_marketplace_add "$repo"', 'claude plugin marketplace add "$repo"'),
    (a_rule_that_breaks_is_explained, "let ssh ask questions", " -o BatchMode=yes", ""),
    (a_rule_that_breaks_is_explained, "remove the first rule found, whichever it is",
     "index(url, $2) == 1", "1"),
    (a_rule_that_works_is_left_alone, "say it even when SSH works",
     'git ls-remote "$url" HEAD >/dev/null 2>&1 </dev/null; then', "false; then"),
)


def main() -> int:
    texts = {n: (SCRIPTS / n).read_text(encoding="utf-8") for n in NAMES}
    failed = 0
    if "--self-test" in sys.argv:
        for case, what, before, after in MUTATIONS:
            broken = {n: before.sub(lambda _: after, t) if isinstance(before, re.Pattern)
                      else t.replace(before, after) for n, t in texts.items()}
            try:
                expect(all(broken[n] != texts[n] for n in NAMES), "")
                case(broken)
                print(f"  FAIL  {what}: {case.__name__} still passes")
                failed += 1
            except Failed as e:
                found = str(e)
                failed += not found
                print(f"  {'ok  ' if found else 'FAIL'}  {what}: "
                      + (f"caught by {case.__name__}" if found else "the text to break is not in every script"))
        print("self-test " + ("FAILED" if failed else "passed"))
        return 1 if failed else 0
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
