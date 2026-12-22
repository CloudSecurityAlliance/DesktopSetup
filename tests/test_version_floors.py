#!/usr/bin/env python3
"""Presence is not usability: the runtime floor must reject what the OS ships.

Issue #53. `install_python()` gated on `has_command python3`, and **macOS always has one** —
`/usr/bin/python3`, which is 3.9.6. So on every stock Mac the installer printed a green
"Python ............ installed (Python 3.9.6)" and never installed Homebrew Python. The
failure surfaced much later and somewhere else, in a pip resolver, long after the point where
the real problem was reported as fine.

The bug is not "we forgot to install Python". It is "the presence check was satisfied by
something unusable that the OS pre-loads". That shape is why it survived: it works on every
machine that already had Homebrew Python, and fails only on the clean ones this repo exists
to serve.

**The Python half moved to `tests/test_csa_python.py`** (#179), along with the #53 case: Python
is no longer chosen by a floor at all, but named by one resolver that accepts only the 3.14
standard build, and that file tests it.

This file keeps Node. `install_node` had the same shape in its `elif has_command node` branch,
with a narrower blast radius — a stock Mac has no node at all, so the install branch runs and
is fine. It only bites a machine carrying an old node, e.g. an abandoned nvm install.

The functions are extracted from the shipping scripts rather than copied, so this cannot
drift from what actually runs.

    python3 tests/test_version_floors.py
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
    for candidate in (r"C:\Program Files\Git\bin\bash.exe",
                      r"C:\Program Files\Git\usr\bin\bash.exe"):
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
AI = ROOT / "scripts" / "macos-ai-tools.sh"
WORK = ROOT / "scripts" / "macos-work-tools.sh"


def extract(source: pathlib.Path, name: str) -> str:
    text = source.read_text(encoding="utf-8")
    # Multi-line form first; then the one-liner form (`has_command() { ...; }`), which the
    # multi-line pattern cannot match because there is no `}` in column 0.
    m = (re.search(rf"^{re.escape(name)}\(\) \{{.*?^\}}", text, re.S | re.M)
         or re.search(rf"^{re.escape(name)}\(\) \{{.*\}}$", text, re.M))
    if not m:
        raise SystemExit(f"could not find {name} in {source.name}")
    return m.group(0)


def extract_assignment(source: pathlib.Path, name: str) -> str:
    """The literal `NAME=value` line from a script, so no test hardcodes a floor."""
    text = source.read_text(encoding="utf-8")
    match = re.search(rf"^{re.escape(name)}=\S+", text, re.M)
    if not match:
        raise SystemExit(f"could not find {name} in {source.name}")
    return match.group(0)


def bash(body: str, *, path: str | None = None) -> tuple[str, int]:
    script = "#!/usr/bin/env bash\nset -euo pipefail\n" + body
    with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=False) as fh:
        fh.write(script)
        name = fh.name
    env = {**base_env(), "PATH": path or os.environ.get("PATH", "/usr/bin:/bin"), "HOME": os.environ.get("HOME", "/tmp")}
    # bash by absolute path, so a stub-only PATH controls what the SCRIPT resolves without
    # also hiding the interpreter running it.
    p = subprocess.run([BASH, name], capture_output=True, text=True, env=env)
    return (p.stdout + p.stderr).strip(), p.returncode


def main() -> int:
    failures: list[str] = []

    def check(cond: bool, label: str) -> None:
        print(f"    {'ok  ' if cond else 'FAIL'}  {label}")
        if not cond:
            failures.append(label)

    # ---- node_meets_floor ----
    print("\nnode_meets_floor")
    nf = extract(AI, "node_meets_floor")
    check(nf == extract(WORK, "node_meets_floor"),
          "node_meets_floor is identical in both scripts")
    # The floor moved out of the function body into CSA_NODE_MIN, so it has to be extracted
    # too -- without it `min` is empty and the comparison rejects every version, which is how
    # this test caught the change. Extracted rather than hardcoded, for the usual reason: a
    # copy of the number here could disagree with the script and still pass.
    node_min = extract_assignment(AI, "CSA_NODE_MIN")
    check(extract_assignment(WORK, "CSA_NODE_MIN") == node_min,
          f"CSA_NODE_MIN is the same in both scripts ({node_min})")
    check(int(node_min.split("=")[1]) >= 22,
          "node floor is at least 22 (what wrangler's engines.node asks for)")
    with tempfile.TemporaryDirectory() as td:
        # v20 and v21 now FAIL: wrangler needs >= 22, and Node is the Workers/TypeScript
        # runtime here, not only an AI-CLI dependency. v26 is Current, v24 is LTS; both pass.
        for version, expected in [("v18.20.4", False), ("v20.0.0", False), ("v21.7.3", False),
                                  ("v22.0.0", True), ("v24.1.0", True), ("v26.8.1", True),
                                  ("v16.20.0", False), ("", False), ("garbage", False)]:
            d = pathlib.Path(td) / f"n{version or 'empty'}".replace(".", "_")
            d.mkdir(parents=True, exist_ok=True)
            f = d / "node"
            f.write_text(f"#!/bin/sh\necho '{version}'\n", encoding="utf-8")
            f.chmod(0o755)
            _, rc = bash(f"{node_min}\n{nf}\nif node_meets_floor; then exit 0; else exit 1; fi",
                         path=f"{d}:/usr/bin:/bin")
            check((rc == 0) == expected,
                  f"node {version or '(no output)'!r} -> {'accepted' if expected else 'rejected'}")

    # ---- install_node judges the Node first on PATH (#228) ----
    print("\ninstall_node")
    inst = extract(AI, "install_node")
    check(inst == extract(WORK, "install_node"), "install_node is identical in both scripts")
    code = "\n".join(l for l in inst.splitlines() if not l.lstrip().startswith("#"))
    check(not re.search(r"\bbrew\s+(?:uninstall|remove|rm)\b", code), "install_node never uninstalls a formula")
    for script in (AI, WORK):
        rows = [l for l in script.read_text(encoding="utf-8").splitlines() if "Node.js" in l and ("echo" in l or "plan_line" in l)]
        check(rows and not any(re.search(r"\b(?:remove|replace)\b", l, re.I) for l in rows),
              f"{script.name}'s plan never says Node is removed or replaced")
    stubs = ("ensure_brew_in_path() { :; }\ninfo() { echo \"INFO $*\"; }\nwarn() { echo \"WARN $*\"; }\n"
             "abort() { echo \"ABORT $*\"; exit 1; }\nget_version() { \"$1\" \"$2\" 2>/dev/null || echo unknown; }\n"
             "has_command() { command -v \"$1\" >/dev/null 2>&1; }\n")
    # A brew that records every call and changes what `node` on PATH is, the way the real one would:
    # $HAS lists installed formulae, $OUTDATED what `brew outdated` names. Linking or upgrading the
    # unversioned node makes $LINKED/node report $BREW_NODE_AFTER; linking node@24 makes it v24.
    brew = """#!/bin/sh
echo "brew $*" >> "$LOG"
put() { printf '#!/bin/sh\\necho %s\\n' "$1" > "$LINKED/node"; chmod 755 "$LINKED/node"; }
case "$*" in
  "list --formula "*) case " $(tr '\\n' ' ' < "$HAS") " in *" $3 "*) exit 0;; *) exit 1;; esac;;
  "outdated "*) case " $OUTDATED " in *" $2 "*) echo "$2";; esac; exit 0;;
  "install node@24") echo node@24 >> "$HAS"; exit 1;;   # exits 1 even when it succeeds, as measured
  "upgrade node"|"link node") put "$BREW_NODE_AFTER";;
  "link --overwrite --force node@24") put v24.9.0;;
  "upgrade node@24") [ -n "$UPGRADE_DROPS_LINK" ] && rm -f "$LINKED/node";;
esac
exit 0
"""
    cases = [
        # (what, installed, outdated, first on PATH, linked node, unversioned after, drops link,
        #  exact calls that must run, words that must not be in any call, said)
        ("Homebrew's node 26 linked, mongosh depends on it", "node mongosh", "", None, "v26.15.0", "", "",
         [], ["uninstall", "link", "upgrade", "install"], "kept"),
        ("node 26 linked, node@24 installed too", "node node@24", "", None, "v26.15.0", "", "",
         [], ["link", "upgrade", "install"], "kept"),
        ("node@22 linked, node@24 installed as a dependency", "node@22 node@24", "", None, "v22.3.0", "", "",
         [], ["link", "upgrade", "install"], "kept"),
        ("node@24 linked and outdated", "node node@24", "node@24", None, "v24.1.0", "", "",
         ["brew upgrade node@24"], ["link", "uninstall"], "kept"),
        ("node@24 outdated, and its upgrade drops the link (#81)", "node@24", "node@24", None, "v24.1.0", "", "1",
         ["brew upgrade node@24", "brew link --overwrite --force node@24"], ["uninstall"], "kept"),
        ("Homebrew's node 20 linked", "node", "node", None, "v20.1.0", "v26.15.0", "",
         ["brew upgrade node", "brew link node"], ["uninstall", "node@24"], "Upgrading and linking Homebrew's"),
        ("Homebrew's node installed but not linked", "node", "", None, None, "v26.15.0", "",
         ["brew link node"], ["uninstall", "node@24"], "Upgrading and linking Homebrew's"),
        ("an nvm v20 first on PATH, Homebrew's node 26 behind it", "node mongosh", "", "v20.1.0", "v26.15.0", "v26.15.0", "",
         [], ["uninstall", "node@24"], "WARN The Node.js first on PATH is v20.1.0"),
        ("no Node at all", "", "", None, None, "", "",
         ["brew install node@24", "brew link --overwrite --force node@24"], ["uninstall"], "Installing Node.js LTS"),
        ("a non-Homebrew Node that meets the floor", "", "", "v24.1.0", None, "", "",
         [], ["link", "upgrade", "install"], "kept"),
    ]
    tools = ("sed", "awk", "cat", "tr", "grep", "rm", "chmod", "printf", "sh")
    for what, has, outdated, first, linked, after, drops, must, must_not, says in cases:
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            first_dir, linked_dir, bin_dir = root / "first", root / "linked", root / "bin"
            for d in (first_dir, linked_dir, bin_dir):
                d.mkdir()
            # Only the tools these functions use, so a node on the host can't answer for the stub.
            for tool in tools:
                found = shutil.which(tool, path="/usr/bin:/bin")
                if found:
                    os.symlink(found, bin_dir / tool)
            (bin_dir / "brew").write_text(brew, encoding="utf-8")
            (bin_dir / "brew").chmod(0o755)
            for d, version in ((first_dir, first), (linked_dir, linked)):
                if version:
                    (d / "node").write_text(f"#!/bin/sh\necho {version}\n", encoding="utf-8")
                    (d / "node").chmod(0o755)
            log, state = root / "log", root / "has"
            log.write_text("", encoding="utf-8")
            state.write_text(has + "\n", encoding="utf-8")
            env = (f"export LOG='{log}' HAS='{state}' OUTDATED='{outdated}' LINKED='{linked_dir}' "
                   f"BREW_NODE_AFTER='{after}' UPGRADE_DROPS_LINK='{drops}'\n")
            out, rc = bash(f"{env}{node_min}\n{nf}\n{stubs}{inst}\ninstall_node",
                           path=f"{first_dir}:{linked_dir}:{bin_dir}")
            calls = log.read_text(encoding="utf-8").splitlines()
            ran = [c for c in calls if not c.startswith(("brew list", "brew outdated"))]
            good = (rc == 0 and says in out and all(c in calls for c in must)
                    and not any(w in c for c in ran for w in must_not))
            check(good, f"{what}: {says!r}" + ("" if good else f" - rc {rc}, said {out!r}, ran {ran!r}"))

    print()
    if failures:
        print(f"FAILED: {len(failures)} check(s)")
        return 1
    print("all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
