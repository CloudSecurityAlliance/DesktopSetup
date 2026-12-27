#!/usr/bin/env python3
"""A git rule left over from an SSH setup does not stop the plugin marketplaces (#152).

`url."git@github.com:".insteadOf "https://github.com/"` turns Claude Code's HTTPS fallback back into
SSH. The real git runs here, on a config made for the test, so what is proved is git's own answer to
"where does this address go", not a copy of its rules. claude is a stand-in.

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


# Works when git would use HTTPS, or a mirror, or SSH if SSH works: as Claude Code does.
CLAUDE = """#!/bin/sh
to="$(git ls-remote --get-url "https://github.com/$4.git")"
echo "$* -> $to as $(git config user.name)" >> "$CALLS"
case "$to" in
  https://github.com/*) exit 0 ;;
  https://mirror*) [ "$MIRROR_WORKS" = 1 ] ;;
  *) [ "$SSH_WORKS" = 1 ] ;;
esac || { echo "$to: could not be cloned" >&2; exit 1; }
"""


def rule(base: str, instead_of: str) -> str:
    return f'[url "{base}"]\n\tinsteadOf = {instead_of}\n'


ORG = "https://github.com/CloudSecurityAlliance-Internal/"
SSH_RULES = {
    "git@": rule("git@github.com:", "https://github.com/"),
    "git@ssh.": rule("git@ssh.github.com:", "https://github.com/"),
    "ssh://": rule("ssh://git@github.com/", "https://github.com/"),
    "port 443": rule("ssh://git@ssh.github.com:443/", "https://github.com/"),
    "one organisation": rule("git@github.com:CloudSecurityAlliance-Internal/", ORG),
    "a mirror, but SSH for one organisation":
        rule("https://mirror.example/", "https://github.com/")
        + rule("git@github.com:CloudSecurityAlliance-Internal/", ORG),
}
MIRROR = rule("https://mirror.example/", "https://github.com/")
OTHERS = [MIRROR] + [rule(to, "https://github.com/") for to in (
    "/srv/mirror/", "ssh://git@mirror.example/", "git@mirror.example:", "work-github:", "ssh://git@github.com.example/")]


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


def run(text: str, config: str, call: str = f'csa_marketplace_add {REPO} || echo "GAVE UP: $CSA_ADD_ERR"',
        env: dict | None = None):
    """(exit status, output, the claude stand-in's calls). The person's git config must not change."""
    with tempfile.TemporaryDirectory(prefix="csa-https-") as t:
        root = pathlib.Path(t).resolve()
        (root / "bin").mkdir()
        (root / "bin/claude").write_text(CLAUDE, encoding="utf-8")
        (root / "bin/claude").chmod(0o755)
        (root / "gitconfig").write_text(config, encoding="utf-8")
        (root / "calls").touch()
        script = "\n".join([
            "set -euo pipefail", "warn() { printf 'WARN %s\\n' \"$*\"; }",
            function(text, "csa_marketplace_add"), function(text, "csa_internal_todo"), call, "echo AFTER"])
        full = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "CSA_"))}
        full.update({"PATH": f"{root}/bin{os.pathsep}{os.environ['PATH']}", "HOME": str(root),
                     "GIT_CONFIG_GLOBAL": str(root / "gitconfig"), "GIT_CONFIG_NOSYSTEM": "1",
                     "CALLS": str(root / "calls")})
        full.update(env or {})
        r = subprocess.run([BASH, "-c", script], env=full, cwd=root, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        expect((root / "gitconfig").read_text(encoding="utf-8") == config, "the person's git config was changed")
        return r.returncode, r.stdout.decode(), (root / "calls").read_text().splitlines()


def an_ssh_rule_does_not_stop_the_marketplace(texts: dict) -> None:
    for name, text in texts.items():
        for what, config in SSH_RULES.items():
            rc, out, calls = run(text, config)
            expect(rc == 0 and "GAVE UP" not in out and len(calls) == 2
                   and f"-> https://github.com/{REPO}.git" in calls[1], f"{name}: {what}: {rc} {out} {calls}")
            expect(out.count("WARN") == 1 and "git config --show-origin --get-regexp insteadof" in out,
                   f"{name}: {what}: not explained once: {out}")


def it_is_said_once_a_run(texts: dict) -> None:
    for name, text in texts.items():
        call = "\n".join(f"csa_marketplace_add CloudSecurityAlliance/{r}" for r in ("one", "two", "three"))
        rc, out, calls = run(text, SSH_RULES["git@"], call)
        expect(rc == 0 and out.count("WARN") == 1 and len(calls) == 6, f"{name}: {rc} {out} {calls}")


def what_works_is_left_alone(texts: dict) -> None:
    for name, text in texts.items():
        for what, config, env in (("no rule", "", {}), ("a mirror", MIRROR, {"MIRROR_WORKS": "1"}),
                                  ("SSH that works", SSH_RULES["git@"], {"SSH_WORKS": "1"})):
            rc, out, calls = run(text, config, env=env)
            expect(rc == 0 and out == "AFTER\n" and len(calls) == 1, f"{name}: {what}: {rc} {out} {calls}")


def a_broken_mirror_is_not_bypassed(texts: dict) -> None:
    for name, text in texts.items():
        for config in OTHERS:
            rc, out, calls = run(text, config)
            expect(rc == 0 and "GAVE UP: " in out and "could not be cloned" in out and len(calls) == 1
                   and "WARN" not in out, f"{name}: {rc} {out} {calls}")


def settings_already_in_the_environment_are_kept(texts: dict) -> None:
    for name, text in texts.items():
        for count in ("1", "01", "08"):
            env = {"GIT_CONFIG_COUNT": count}
            for k in range(int(count)):
                env.update({f"GIT_CONFIG_KEY_{k}": "user.name", f"GIT_CONFIG_VALUE_{k}": "Kept"})
            rc, out, calls = run(text, SSH_RULES["git@"], env=env)
            expect(rc == 0 and "GAVE UP" not in out and out.endswith("AFTER\n") and len(calls) == 2
                   and calls[1].endswith(f"-> https://github.com/{REPO}.git as Kept"),
                   f"{name}: count {count}: {rc} {out} {calls}")


def a_password_in_an_address_is_not_logged(texts: dict) -> None:
    lines = {
        "fatal: unable to access 'https://user:hunter2@mirror.example/a.git/': ssh://git@github.com:22/a at 10:30":
            "fatal: unable to access 'https://user:<redacted>@mirror.example/a.git/': ssh://git@github.com:22/a at 10:30",
        "https://user:hunter2-access_token=1@mirror.example/a": "https://user:<redacted>@mirror.example/a",
        "https://mirror.example:8443?owner=dev@example.org": "https://mirror.example:8443?owner=dev@example.org",
        "fatal: unable to access 'https://demo-token@mirror.example/r.git/': 403":
            "fatal: unable to access 'https://<redacted>@mirror.example/r.git/': 403",
        "http://demo-token:@mirror.example/r and https://demo-token:x-oauth-basic@github.com/o/r":
            "http://<redacted>:@mirror.example/r and https://<redacted>:<redacted>@github.com/o/r",
        "https://git@github.com/o/r https://github.com/o/r/@v1 ssh://deploy@mirror.example/r":
            "https://git@github.com/o/r https://github.com/o/r/@v1 ssh://deploy@mirror.example/r",
        "https://registry.npmjs.org/@openai/codex for dev@example.org":
            "https://registry.npmjs.org/@openai/codex for dev@example.org",
        "HTTPS://demo-token@mirror.example/r HTTP://demo-token:X-OAUTH-BASIC@mirror.example/r":
            "HTTPS://<redacted>@mirror.example/r HTTP://<redacted>:<redacted>@mirror.example/r",
        "https://git/@scope/pkg https://example.com,dev@example.org":
            "https://git/@scope/pkg https://example.com,dev@example.org",
        "['https://example.com','dev@example.org']":
            "['https://example.com','dev@example.org']",
        '["https://example.com","dev@example.org"]': '["https://example.com","dev@example.org"]',
    }
    for path in sorted((pathlib.Path(__file__).resolve().parent.parent / "scripts").glob("*.sh")):
        text = texts.get(path.name) or path.read_text(encoding="utf-8")
        script = "CSA_SED_UNBUF=\n" + function(text, "csa_redact") + "csa_redact"
        out = subprocess.run([BASH, "-c", script], input="\n".join(lines) + "\n", capture_output=True, text=True, timeout=30).stdout
        expect(out.splitlines() == list(lines.values()), f"{path.name}: {out!r}")


def the_installers_use_it(texts: dict) -> None:
    for name, text in texts.items():
        code = "\n".join(ln for ln in text.split("\n") if not ln.lstrip().startswith("#"))
        expect(code.count("claude plugin marketplace add") == 2, f"{name}: adds one some other way")
        expect(len(re.findall(r'^ +if csa_marketplace_add "\$repo"; then$', code, re.M)) == 2,
               f"{name}: not used at both places, or used where its reason is lost")


CASES = (an_ssh_rule_does_not_stop_the_marketplace, it_is_said_once_a_run, what_works_is_left_alone,
         a_broken_mirror_is_not_bypassed, settings_already_in_the_environment_are_kept,
         a_password_in_an_address_is_not_logged, the_installers_use_it)
MUTATIONS = (
    (an_ssh_rule_does_not_stop_the_marketplace, "the plain add of 710fcf9",
     re.compile(r'\$\(env "GIT_CONFIG_COUNT.*?\\\n    claude'), "$(claude"),
    (an_ssh_rule_does_not_stop_the_marketplace, "do not know ssh:// addresses", "|ssh://git@github.com[:/]*", ""),
    (it_is_said_once_a_run, "say it for every marketplace", "    CSA_SSH_RULE_SAID=1\n", ""),
    (what_works_is_left_alone, "do not try the plain way first",
     re.compile(r'  if CSA_ADD_ERR="\$\(claude.*?\n  fi\n', re.S), ""),
    (a_broken_mirror_is_not_bypassed, "go around an SSH mirror", "    git@github.com:*|", "    git@*|ssh://*|"),
    (settings_already_in_the_environment_are_kept, "forget settings already in the environment",
     'n="${GIT_CONFIG_COUNT:-0}"', "n=0"),
    (settings_already_in_the_environment_are_kept, "read 08 as octal", "n=$((10#$n))", "n=$((n))"),
    (a_password_in_an_address_is_not_logged, "the redactor of 710fcf9",
     re.compile(r"    -e 's\|\(://.*\n"), ""),
    (a_password_in_an_address_is_not_logged, "keep a token that is the whole user part (#244)",
     re.compile(r"    -e 's\|\(https\?://\)\[.*\n"), ""),
    (a_password_in_an_address_is_not_logged, "redact the user name git too",
     re.compile(r"    -e 's\|\(https\?://\)git.*\n"), ""),
    (the_installers_use_it, "add one the plain way",
     'csa_marketplace_add "$repo"', 'claude plugin marketplace add "$repo"'),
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
