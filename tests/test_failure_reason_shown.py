#!/usr/bin/env python3
"""When a claude command fails on macOS, its reason is shown whichever stream it was printed on (#229).

The four places the macOS scripts keep a failed command's reason used `2>&1 >/dev/null`, which keeps
stderr and throws stdout away. A command that gave its reason on stdout failed with
`<no stderr output>`, the reason lost. Windows's Invoke-NativeCapture already keeps both streams.

The functions run here are extracted from the three shipping macOS scripts. claude, gh and curl are
stand-ins; git is the real one, on a config made for the test.

`--self-test` (ADR-005) runs the cases against the scripts broken on purpose: each place put back to
stderr only, one to stdout only, and the old placeholder.

    python3 tests/test_failure_reason_shown.py [--self-test]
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
STREAMS = ("stdout", "stderr")


def said(n: int, what: str, stream: str) -> str:
    """What the stand-in printed on its nth call: on "both", a progress line on stdout, then the reason."""
    return (f"progress {n}\n" if stream == "both" else "") + f"reason {n}: {what} refused"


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

# Lists succeed; every other command fails, giving its reason on $STREAM, numbered by call.
CLAUDE = """#!/bin/sh
echo "$*" >> "$CALLS"
case "$*" in
  "mcp list"*|"plugin list"*) exit 0 ;;
  "plugin marketplace list"*)
    [ "$MARKETS" = none ] || echo "  claude-plugins-official  Source: GitHub (anthropics/claude-plugins-official)"
    exit 0 ;;
esac
n=$(wc -l < "$CALLS" | tr -d ' ')
case "$STREAM" in
  stdout) echo "reason $n: $1 $2 refused" ;;
  stderr) echo "reason $n: $1 $2 refused" >&2 ;;
  both) echo "progress $n"; echo "reason $n: $1 $2 refused" >&2 ;;
esac
exit 1
"""
GH = "#!/bin/sh\nexit 0\n"
CURL = "#!/bin/sh\necho demo@claude-plugins-official\n"
SSH_RULE = '[url "git@github.com:"]\n\tinsteadOf = https://github.com/\n'
HELPERS = ("plugin_list_entries", "plugin_marketplace_repo", "plugin_marketplace_kind",
           "csa_internal_todo", "csa_marketplace_add", "install_plugins", "setup_csa_mcp_server")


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


def run(text: str, call: str, stream: str, gitconfig: str = "", markets: str = "") -> str:
    """Everything the call printed, both streams, after the extracted functions are defined."""
    with tempfile.TemporaryDirectory(prefix="csa-reason-") as t:
        root = pathlib.Path(t).resolve()
        (root / "bin").mkdir()
        for name, body in (("claude", CLAUDE), ("gh", GH), ("curl", CURL)):
            (root / "bin" / name).write_bytes(body.encode("utf-8"))
            (root / "bin" / name).chmod(0o755)
        (root / "gitconfig").write_text(gitconfig, encoding="utf-8")
        (root / "calls").touch()
        script = "\n".join(
            ["set -euo pipefail",
             "info() { printf 'INFO %s\\n' \"$*\"; }", "success() { printf 'OK %s\\n' \"$*\"; }",
             "warn() { printf 'WARN %s\\n' \"$*\" >&2; }",
             "has_command() { command -v \"$1\" >/dev/null 2>&1; }",
             'CSA_MCP_NAME=csa-mcp CSA_MCP_URL=https://mcp.example CSA_MCP_GATE_REPO=o/r',
             "PLUGIN_LIST_URL_PUBLIC=https://lists.example/public PLUGIN_LIST_URL_INTERNAL=https://lists.example/internal"]
            + [function(text, h) for h in HELPERS] + [call, "echo AFTER"])
        env = {k: v for k, v in os.environ.items()
               if not k.startswith(("GIT_", "CSA_", "BASH_FUNC_"))
               and k not in ("BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS")}
        env.update({"PATH": f"{root}/bin{os.pathsep}{os.environ['PATH']}", "HOME": str(root),
                    "GIT_CONFIG_GLOBAL": str(root / "gitconfig"), "GIT_CONFIG_NOSYSTEM": "1",
                    # A checkout above the temporary folder must not lend git its rules.
                    "GIT_CEILING_DIRECTORIES": str(root.parent),
                    "CALLS": str(root / "calls"), "STREAM": stream, "MARKETS": markets})
        r = subprocess.run([BASH, "-c", script], env=env, cwd=root, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        out = r.stdout.decode()
        expect(r.returncode == 0 and out.endswith("AFTER\n"), f"the run stopped ({r.returncode}): {out}")
        return out


def the_mcp_registration_shows_its_reason(texts: dict) -> None:
    for name, text in texts.items():
        for stream in STREAMS:
            out = run(text, "setup_csa_mcp_server", stream)
            expect("Failed to register Claude Code MCP server 'csa-mcp':\n      reason 2: mcp add refused\n" in out,
                   f"{name}: reason on {stream}: {out}")
        out = run(text, "setup_csa_mcp_server", "both")
        expect("\n      progress 2\nreason 2: mcp add refused\n" in out, f"{name}: a reason on both streams: {out}")
        out = run(text, "setup_csa_mcp_server", "none")
        expect("      <no output>\n" in out, f"{name}: no reason: {out}")


def a_marketplace_add_keeps_its_reason(texts: dict) -> None:
    call = 'csa_marketplace_add anthropics/skills || echo "GAVE UP: $CSA_ADD_ERR"'
    for name, text in texts.items():
        for stream in STREAMS + ("both",):
            out = run(text, call, stream)
            expect(f"GAVE UP: {said(1, 'plugin marketplace', stream)}\n" in out, f"{name}: on {stream}: {out}")
            # The second try, made when a git rule from an SSH setup sent the first to SSH (#152).
            out = run(text, call, stream, SSH_RULE)
            expect(f"GAVE UP: {said(2, 'plugin marketplace', stream)}\n" in out, f"{name}: retry on {stream}: {out}")


def a_plugin_install_shows_its_reason(texts: dict) -> None:
    for name, text in texts.items():
        for stream in STREAMS:
            out = run(text, "install_plugins", stream)
            expect("  ! demo@claude-plugins-official\n      reason 3: plugin install refused\n" in out,
                   f"{name}: on {stream}: {out}")
        out = run(text, "install_plugins", "both")
        expect("  ! demo@claude-plugins-official\n      progress 3\nreason 3: plugin install refused\n" in out,
               f"{name}: a reason on both streams: {out}")
        out = run(text, "install_plugins", "none")
        expect("  ! demo@claude-plugins-official\n      <no output>\n" in out, f"{name}: no reason: {out}")
        # A marketplace that can't be added is reported with its reason too, not only counted.
        for stream in STREAMS + ("both",):
            out = run(text, "install_plugins", stream, markets="none")
            expect("  ! marketplace anthropics/claude-plugins-official\n"
                   f"      {said(3, 'plugin marketplace', stream)}\n" in out, f"{name}: marketplace on {stream}: {out}")
        out = run(text, "install_plugins", "none", markets="none")
        expect("  ! marketplace anthropics/claude-plugins-official\n      <no output>\n" in out,
               f"{name}: a marketplace failing with no reason: {out}")


CASES = (the_mcp_registration_shows_its_reason, a_marketplace_add_keeps_its_reason,
         a_plugin_install_shows_its_reason)
MUTATIONS = (
    (the_mcp_registration_shows_its_reason, "the MCP registration keeps stderr only",
     '"$CSA_MCP_URL" 2>&1)"', '"$CSA_MCP_URL" 2>&1 >/dev/null)"'),
    (the_mcp_registration_shows_its_reason, "the MCP registration lets stderr through",
     '"$CSA_MCP_URL" 2>&1)"', '"$CSA_MCP_URL")"'),
    (a_marketplace_add_keeps_its_reason, "the first marketplace add keeps stderr only",
     'CSA_ADD_ERR="$(claude plugin marketplace add "$1" 2>&1)"',
     'CSA_ADD_ERR="$(claude plugin marketplace add "$1" 2>&1 >/dev/null)"'),
    (a_marketplace_add_keeps_its_reason, "the retried marketplace add keeps stderr only",
     '    claude plugin marketplace add "$1" 2>&1)" || return 1',
     '    claude plugin marketplace add "$1" 2>&1 >/dev/null)" || return 1'),
    (a_plugin_install_shows_its_reason, "a plugin install keeps stderr only",
     'inst_err="$(claude plugin install "$plugin" 2>&1)"',
     'inst_err="$(claude plugin install "$plugin" 2>&1 >/dev/null)"'),
    (a_plugin_install_shows_its_reason, "a plugin install keeps stdout only",
     'inst_err="$(claude plugin install "$plugin" 2>&1)"',
     'inst_err="$(claude plugin install "$plugin" 2>/dev/null)"'),
    (a_plugin_install_shows_its_reason, "a plugin install keeps the first line only",
     'inst_err="$(claude plugin install "$plugin" 2>&1)"',
     'inst_err="$(claude plugin install "$plugin" 2>&1 | head -n 1)"'),
    (a_marketplace_add_keeps_its_reason, "a marketplace add keeps the first line only",
     'CSA_ADD_ERR="$(claude plugin marketplace add "$1" 2>&1)"',
     'CSA_ADD_ERR="$(claude plugin marketplace add "$1" 2>&1 | head -n 1)"'),
    (a_plugin_install_shows_its_reason, "a failed marketplace is shown by its first line only",
     """      printf '  ! %s\\n      %s\\n' "marketplace $repo" "${CSA_ADD_ERR:-<no output>}"\n""",
     """      CSA_ADD_ERR="${CSA_ADD_ERR%%$'\\n'*}"\n"""
     """      printf '  ! %s\\n      %s\\n' "marketplace $repo" "${CSA_ADD_ERR:-<no output>}"\n"""),
    (a_plugin_install_shows_its_reason, "a failed marketplace is shown only when it gave a reason",
     """      printf '  ! %s\\n      %s\\n' "marketplace $repo" "${CSA_ADD_ERR:-<no output>}"\n""",
     """      [[ -z "$CSA_ADD_ERR" ]] || printf '  ! %s\\n      %s\\n' "marketplace $repo" "${CSA_ADD_ERR:-<no output>}"\n"""),
    (a_plugin_install_shows_its_reason, "a failed marketplace is only counted",
     """      printf '  ! %s\\n      %s\\n' "marketplace $repo" "${CSA_ADD_ERR:-<no output>}"\n""", ""),
    (a_plugin_install_shows_its_reason, "the old placeholder",
     '"${inst_err:-<no output>}"', '"${inst_err:-<no stderr output>}"'),
)


def main() -> int:
    texts = {n: (SCRIPTS / n).read_text(encoding="utf-8") for n in NAMES}
    failed = 0
    if "--self-test" in sys.argv:
        for case in CASES:  # a mutant counts only if the real scripts pass
            try:
                case(texts)
            except Failed as e:
                print(f"  FAIL  the scripts as they are: {case.__name__}: {e}")
                print("self-test FAILED")
                return 1
        for case, what, before, after in MUTATIONS:
            broken = {n: t.replace(before, after) for n, t in texts.items()}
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
