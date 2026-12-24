#!/usr/bin/env python3
"""A headless run must never block on a prompt. This is tier 2's primary path.

[DEC-013](CINO-Engineering) commits CSA to Linux as a supported tier — "the machine AI
works on", where **non-interactive is the primary path, not a fallback**. Nothing enforced that:
before this file, `grep -rn NONINTERACTIVE tests/ tools/` returned nothing at all. A commitment
in a decision record with no check behind it is a convention, and this repo's own doctrine is
that conventions drift.

The failure being prevented is specific and nasty: an agent-driven VM has no TTY and no person.
If any prompt reads stdin there, the run does not fail — it **hangs**, holding a CI job or an
agent session open until something times out. That is strictly worse than an error, because
there is nothing to report. It is also the exact shape of the bug behind
`test_prompt_visibility.py` (a prompt nobody could see, looking like a hang), approached from
the other side: that file proves a prompt is *visible* when there is a terminal; this one proves
no prompt is *reached* when there is not.

Two properties, checked against the real code in every script:

  1. With stdin not a TTY, NONINTERACTIVE is set by the script itself — nobody has to pass it.
  2. `confirm` then returns success WITHOUT reading stdin. Reading is what hangs; returning is
     what does not. The test proves stdin was untouched by leaving a sentinel on it and
     asserting it is still there afterwards.

And one property of the interactive side, because it decides consent: when `confirm` does read,
end of input (Ctrl-D at `Proceed? [Y/n]`, or a stdin that closes) answers NO. It used to fall
through to the empty reply's default, yes, and a run went on to re-point a config (the review of
f18337c, M2). A control proves the check would catch that: the shipping `confirm` with its
`|| return 1` removed must be seen to answer yes.

    python3 tests/test_headless.py
"""
from __future__ import annotations

import pathlib
import re
import os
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
SCRIPTS = sorted((ROOT / "scripts").glob("macos-*.sh"))

AUTODETECT = re.compile(r'^if \[\[ -z "\$\{NONINTERACTIVE-\}" \]\]; then.*?^fi$', re.S | re.M)


def extract_fn(text: str, name: str) -> str:
    m = (re.search(rf"^{re.escape(name)}\(\) \{{.*?^\}}", text, re.S | re.M)
         or re.search(rf"^{re.escape(name)}\(\) \{{.*\}}$", text, re.M))
    if not m:
        raise SystemExit(f"could not find {name}")
    return m.group(0)


def run(body: str, *, stdin: str, tty: bool = False, env_extra: dict | None = None):
    script = "#!/usr/bin/env bash\nset -euo pipefail\n" + body
    # newline="\n", and stdin sent as bytes: in text mode Python on Windows writes "\n" as
    # "\r\n", so bash read Enter alone as $'\r', a reply that is not empty, and the "Enter is
    # the default, yes" case failed on a Windows host while passing in CI (#163).
    with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=False, newline="\n") as fh:
        fh.write(script)
        path = fh.name
    env = {**base_env(), "PATH": "/usr/bin:/bin", "HOME": "/tmp"}
    if env_extra:
        env.update(env_extra)
    # A pipe for stdin: not a TTY, which is exactly the tier-2 condition.
    p = subprocess.run([BASH, path], input=stdin.encode(), capture_output=True, env=env)
    out = p.stdout.decode(errors="replace") + p.stderr.decode(errors="replace")
    return out, p.returncode


def eof_body(confirm: str) -> str:
    """confirm, asked with NONINTERACTIVE unset and no auto-detect, as for a person at a
    terminal; prints which way it answered."""
    return ('warn() { echo "WARN: $*"; }\n' + confirm +
            '\nif confirm "Proceed?"; then echo "CONFIRMED"; else echo "DECLINED"; fi\n')


def main() -> int:
    failures: list[str] = []

    def check(cond: bool, label: str) -> None:
        print(f"    {'ok  ' if cond else 'FAIL'}  {label}")
        if not cond:
            failures.append(label)

    for source in SCRIPTS:
        text = source.read_text(encoding="utf-8")
        print(f"\n{source.name}")

        block = AUTODETECT.search(text)
        if not block:
            check(False, "has the NONINTERACTIVE auto-detect block")
            continue
        auto = block.group(0)
        confirm = extract_fn(text, "confirm")
        warn = 'warn() { echo "WARN: $*"; }'

        # 1. the script decides for itself that it is headless
        out, rc = run(f'{warn}\n{auto}\necho "NONINTERACTIVE=${{NONINTERACTIVE-unset}}"',
                      stdin="")
        check("NONINTERACTIVE=1" in out, "stdin not a TTY -> the script sets NONINTERACTIVE itself")
        check("stdin is not a TTY" in out, "and says why, so a hung-looking run is explicable")

        # 2. confirm must return success without consuming stdin. The sentinel proves it: if
        #    `read` ran, it would swallow the line and `cat` would come back empty.
        body = (f'{warn}\n{auto}\n{confirm}\n'
                'if confirm "Proceed?"; then echo "CONFIRMED"; else echo "DECLINED"; fi\n'
                'echo "STDIN_LEFT=[$(cat)]"')
        out, rc = run(body, stdin="SENTINEL\n")
        check("CONFIRMED" in out, "confirm returns success when headless (does not decline)")
        check("STDIN_LEFT=[SENTINEL]" in out,
              f"confirm did NOT read stdin — the thing that would hang (got {out.strip()[-40:]!r})")
        check(rc == 0, "the run exits 0")

        # 3. an explicit NONINTERACTIVE=1 needs no TTY reasoning at all
        out, rc = run(f'{warn}\n{auto}\necho "NONINTERACTIVE=${{NONINTERACTIVE-unset}}"',
                      stdin="", env_extra={"NONINTERACTIVE": "1"})
        check("NONINTERACTIVE=1" in out and "stdin is not a TTY" not in out,
              "an explicit NONINTERACTIVE=1 is respected without re-deciding")

        # 4. $CI alone is enough, even with a TTY-shaped invocation
        out, rc = run(f'{warn}\n{auto}\necho "NONINTERACTIVE=${{NONINTERACTIVE-unset}}"',
                      stdin="", env_extra={"CI": "true"})
        check("$CI is set" in out, "$CI is honoured, and named as the reason")

        # 5. When confirm does read (no auto-detect here, as with a person at a terminal), end of
        #    input answers no; Enter alone is still the default, yes; n is no.
        for stdin, want, label in (("", "DECLINED", "end of input answers no, not the default yes"),
                                   ("\n", "CONFIRMED", "Enter alone is still the default, yes"),
                                   ("n\n", "DECLINED", "n answers no")):
            out, rc = run(eof_body(confirm), stdin=stdin)
            check(want in out and rc == 0, f"{label} (got {out.strip()[-40:]!r})")

    print("\ncontrol: a confirm that reads stdin unconditionally must be caught")
    naive = ('confirm() { local r; read -r -p "$1 [Y/n] " r; case "${r:-Y}" in [Yy]*) return 0;; '
             '*) return 1;; esac; }')
    out, rc = run('warn() { :; }\n' + naive +
                  '\nif confirm "Proceed?"; then echo CONFIRMED; fi\necho "STDIN_LEFT=[$(cat)]"',
                  stdin="SENTINEL\n")
    check("STDIN_LEFT=[SENTINEL]" not in out,
          f"a prompting confirm eats stdin (regression detectable) — got {out.strip()[-40:]!r}")

    print("\ncontrol: a confirm that takes end of input for the default yes must be caught")
    guard = ' reply || return 1\n'
    for source in SCRIPTS:
        shipped = extract_fn(source.read_text(encoding="utf-8"), "confirm")
        check(shipped.count(guard) == 1, f"{source.name}: confirm reads with `|| return 1`, once")
        out, rc = run(eof_body(shipped.replace(guard, ' reply\n')), stdin="")
        check("CONFIRMED" in out,
              f"{source.name}: without the guard, end of input answers yes, so check 5 can fail "
              f"(got {out.strip()[-40:]!r})")

    print()
    if failures:
        print(f"FAILED: {len(failures)} check(s)")
        return 1
    print("all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
