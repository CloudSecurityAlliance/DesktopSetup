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
    parts = {name: extract(AI, name) for name in ("node_action", "node_plan_text", "npm_forecast",
                                                  "install_node")}
    for name, text in parts.items():
        check(text == extract(WORK, name), f"{name} is identical in both scripts")
    code = "\n".join(l for l in parts["install_node"].splitlines() if not l.lstrip().startswith("#"))
    check(not re.search(r"\bbrew\s+(?:uninstall|remove|rm)\b", code), "install_node never uninstalls a formula")
    for script, plan_fn in ((AI, "preflight"), (WORK, "preflight")):
        # The row is the one whose label is Node.js: other rows may name it ("install Node.js with npm").
        rows = [l for l in extract(script, plan_fn).splitlines()
                if re.search(r'"(?:  )?Node\.js[ ."]', l) and not l.lstrip().startswith("#")]
        check(len(rows) == 1 and re.search(r"(?<!\\)\$\(node_plan_text\)", rows[0]) is not None,
              f"{script.name}'s plan prints node_plan_text")
    # #235: the plan asks npm_forecast once, and each npm tool's row answers "missing" and "unsure"
    # first, before migrate, update or install.
    for script, plan_fn, rows in ((AI, "preflight", 2), (WORK, "preflight", 1)):
        text = extract(script, plan_fn)
        asked = re.findall(r'^\s*forecast="\$\(npm_forecast\)"$', text, re.M)
        check(len(asked) == 1, f"{script.name}'s plan asks npm_forecast once (found {len(asked)})")
        check(0 <= text.find('forecast="$(npm_forecast)"') < text.find('"$forecast" =='),
              f"{script.name}'s plan asks it before the first row that reads the answer (#241)")
        # The forecast's two answers open each row's chain, missing then unsure, before any other branch.
        first = re.findall(r'^\s*(?:el)?if \[\[ "\$forecast" == missing \]\]; then\n\s*(?:echo|plan_line) [^\n]*'
                           r'skip: npm not found[^\n]*\n\s*elif \[\[ "\$forecast" == unsure \]\]; then\n', text, re.M)
        check(len(first) == rows, f"{script.name}'s plan opens each of its {rows} npm tool row(s) with the "
                                  f"forecast's missing and unsure (found {len(first)})")
        # Each npm-not-found row names its own tool, once.
        tools_named = ["Codex CLI", "Gemini CLI"] if script is AI else ['"$label"']
        for words in ("skip: npm not found", "npm not found: install via npm if updating Node.js restores it"):
            named = sorted(re.findall(r'(?:echo "  ([A-Z][\w ]*?) \.+ |plan_line ("\$label") ")' + re.escape(words), text))
            named = sorted(a or b for a, b in named)
            check(named == tools_named, f"{script.name}'s rows saying {words[:28]!r}... name {tools_named} (found {named})")
        # "unsure" says what it will do for each tool, and discloses a migration's uninstall.
        n = text.count("npm not found: install via npm if updating Node.js restores it")
        check(n == rows, f"{script.name}'s plan says 'install via npm if updating Node.js restores it' "
                         f"{rows} time(s) (found {n})")
        # ... and only under the same migration flag the tool's own migrate row reads.
        migrations = 2 if script is AI else 0
        pairs = re.findall(r'^\s*if \[\[ -n "\$(codex|gemini)_needs_migration" \]\]; then\n\s*echo "  (\w+) CLI [^\n]*'
                           r'npm not found: migrate from Homebrew → npm if updating Node\.js restores it', text, re.M)
        guarded = [flag for flag, label in pairs if flag == label.lower()]
        n = text.count("npm not found: migrate from Homebrew → npm if")
        check(len(guarded) == n == migrations,
              f"{script.name}'s plan says 'migrate ... if updating Node.js restores it' {migrations} time(s), each "
              f"under its tool's migration flag (found {n}, {len(guarded)} guarded: {guarded})")
    # The runs below need a POSIX filesystem: a fake Homebrew that links with `ln -s`, Cellar
    # symlinks read back with readlink, and `brew --prefix` compared with `command -v node` as
    # strings. Git Bash copies on `ln -s`, can't follow a forward-slash Windows symlink, and
    # spells a temp folder two ways, so on a Windows host they failed for reasons that are not
    # the scripts'. The static checks above ran; CI's Linux and macOS jobs run these (#163).
    if os.name == "nt":
        print("    not run  the install_node runs: they need POSIX symlinks and paths; CI runs them")
        print()
        if failures:
            print(f"FAILED: {len(failures)} check(s)")
            return 1
        print("static checks passed; exiting 77 so the runs that did not happen are not counted as a pass")
        return 77
    stubs = ("ensure_brew_in_path() { :; }\ninfo() { echo \"INFO $*\"; }\nwarn() { echo \"WARN $*\"; }\n"
             "abort() { echo \"ABORT $*\"; exit 1; }\nget_version() { \"$1\" \"$2\" 2>/dev/null || echo unknown; }\n"
             "has_command() { command -v \"$1\" >/dev/null 2>&1; }\n")
    # A brew that records every call and changes the node and npm in $PREFIX/bin the way the real
    # one would: a link is a symlink into $PREFIX/Cellar. `upgrade node` does nothing unless node is
    # outdated, and `link node` leaves an already-linked keg as it is, missing npm link and all;
    # node@24 likewise (Homebrew answers "Already linked" before it reads --overwrite). $HAS lists installed formulae; `brew outdated NAME` prints NAME and exits 1 when
    # NAME is in $OUTDATED, as Homebrew does. Linking or upgrading the unversioned node gives
    # $BREW_NODE_AFTER; linking or upgrading node@24 gives v24.9.0, and its upgrade drops the link
    # when $UPGRADE_DROPS_LINK is set; set to "nolink", relinking fails too, and set to "keg", the
    # upgrade instead removes the old keg's directory, $LATER, which was on PATH.
    brew = """#!/bin/sh
echo "brew $*" >> "$LOG"
put() { k=node; case "$1" in v24.*) k=node@24;; esac; mkdir -p "$PREFIX/Cellar/$k/$1/bin"; for t in node npm; do printf '#!/bin/sh\\necho %s\\n' "$1" > "$PREFIX/Cellar/$k/$1/bin/$t"; chmod 755 "$PREFIX/Cellar/$k/$1/bin/$t"; ln -sf "../Cellar/$k/$1/bin/$t" "$PREFIX/bin/$t"; done; }
has() { case " $(tr '\\n' ' ' < "$HAS") " in *" $1 "*) return 0;; *) return 1;; esac; }
case "$*" in
  "--prefix") echo "$PREFIX";;
  "list --formula "*) case " $(tr '\\n' ' ' < "$HAS") " in *" $3 "*) exit 0;; *) exit 1;; esac;;
  "outdated "*) case " $OUTDATED " in *" $2 "*) echo "$2"; exit 1;; esac;;
  "install node@24") echo node@24 >> "$HAS"; exit 1;;   # exits 1 even when it succeeds, as measured
  "link node") [ -L "$PREFIX/bin/node" ] || has node:recorded || put "$BREW_NODE_AFTER";;   # a keg linked, or recorded as linked, is left as it is
  "upgrade node") case " $OUTDATED " in *" node "*) [ -e "$PREFIX/bin/node" ] && put "$BREW_NODE_AFTER";; esac;;   # only when outdated; refreshes a link, never makes one
  "link --overwrite --force node@24") [ "$UPGRADE_DROPS_LINK" = nolink ] && exit 1; case "$(readlink "$PREFIX/bin/node" 2>/dev/null)" in *Cellar/node@24/*) ;; *) has node@24 && put v24.9.0;; esac;;   # a link needs the keg; node@24's own is left as it is
  "link --force node@24") [ "$UPGRADE_DROPS_LINK" = nolink ] && exit 1; for t in node npm npx; do if [ -e "$PREFIX/bin/$t" ]; then case "$(readlink "$PREFIX/bin/$t" 2>/dev/null)" in *Cellar/node@24/*) ;; *) echo "Error: Could not symlink bin/$t" >&2; exit 1;; esac; fi; done; has node@24 && put v24.9.0;;   # a file it doesn't own stops it, and nothing is linked
  "upgrade node@24") case " $OUTDATED " in *" node@24 "*) if [ "$UPGRADE_DROPS_LINK" = keg ]; then rm -f "$LATER/node" "$LATER/npm"; elif [ -n "$UPGRADE_DROPS_LINK" ]; then for t in node npm; do case "$(readlink "$PREFIX/bin/$t" 2>/dev/null)" in *Cellar/node@24/*) rm -f "$PREFIX/bin/$t";; esac; done; elif [ -e "$PREFIX/bin/node" ]; then put v24.9.0; fi;; esac;;   # only when outdated
esac
exit 0
"""
    cases = [
        # (what, installed, outdated, first on PATH (not Homebrew's), Homebrew's linked node,
        #  unversioned node after an upgrade, upgrade drops link, npm beside the first one,
        #  plan says, exact calls that must run, words no changing call may hold, run says, node after)
        ("Homebrew's node 26 linked, mongosh depends on it", "node mongosh", "", None, "v26.15.0", "", "", True,
         "kept", [], ["uninstall", "link", "upgrade", "install"], "kept", "v26.15.0"),
        ("node 26 linked, node@24 installed too", "node node@24", "", None, "v26.15.0", "", "", True,
         "kept", [], ["link", "upgrade", "install"], "kept", "v26.15.0"),
        ("node@22 linked, node@24 installed as a dependency", "node@22 node@24", "", None, "v22.3.0", "", "", True,
         "kept", [], ["link", "upgrade", "install"], "kept", "v22.3.0"),
        ("node@24 linked and outdated", "node@24", "node@24", None, "v24.1.0", "", "", True,
         "kept; Homebrew's node@24 upgraded if outdated", ["brew upgrade node@24"], ["link", "uninstall"], "kept", "v24.9.0"),
        ("node@24 outdated, and its upgrade drops the link (#81)", "node@24", "node@24", None, "v24.1.0", "", "1", True,
         "kept", ["brew upgrade node@24", "brew link --force node@24"], ["uninstall"], "kept", "v24.9.0"),
        ("node@24's upgrade drops the link and relinking fails", "node@24", "node@24", None, "v24.1.0", "", "nolink", True,
         "kept", ["brew upgrade node@24", "brew link --force node@24", "brew link --overwrite --force node@24"], ["uninstall"],
         "WARN The Node.js first on PATH is", "none"),
        ("Homebrew's node 20 linked", "node", "node", None, "v20.1.0", "v26.15.0", "", True,
         "upgrade and link Homebrew's node", ["brew upgrade node", "brew link node"], ["uninstall", "node@24"],
         "Upgrading and linking Homebrew's", "v26.15.0"),
        ("Homebrew's node installed but not linked", "node", "", None, None, "v26.15.0", "", True,
         "upgrade and link Homebrew's node", ["brew link node"], ["uninstall", "node@24"],
         "Upgrading and linking Homebrew's", "v26.15.0"),
        ("Homebrew's node 20 whose upgrade leaves it below the floor", "node", "", None, "v20.1.0", "v20.1.0", "", True,
         "upgrade and link Homebrew's node", ["brew upgrade node"], ["uninstall", "node@24"],
         "WARN The Node.js first on PATH is v20.1.0", "v20.1.0"),
        ("only node@24 installed, not linked", "node@24", "", None, None, "", "", True,
         "upgrade and link node@24", ["brew upgrade node@24", "brew link --overwrite --force node@24"], ["uninstall", "install"],
         "Upgrading and linking Node.js (node@24)", "v24.9.0"),
        ("an nvm v20 first on PATH, Homebrew's node 26 behind it", "node mongosh", "node", "v20.1.0", "v26.15.0", "v27.0.0", "", True,
         "not Homebrew's: left alone", [], ["upgrade", "link", "install", "uninstall"], "WARN The Node.js first on PATH, v20.1.0", "v20.1.0"),
        ("an nvm v20 first on PATH, node@22 linked behind it", "node@22 node@24", "", "v20.1.0", "v22.3.0", "", "", True,
         "not Homebrew's: left alone", [], ["upgrade", "link", "install", "uninstall"], "WARN The Node.js first on PATH, v20.1.0", "v20.1.0"),
        ("a non-Homebrew Node 22 with no npm", "node@24", "", "v22.3.0", None, "", "", False,
         "not Homebrew's: left alone", [], ["upgrade", "link", "install", "uninstall"], "has no npm", "v22.3.0"),
        ("an Intel Mac's .pkg Node 20 in /usr/local/bin, Homebrew's prefix", "", "", None, "pkg:v20.1.0", "", "", True,
         "not Homebrew's: left alone", [], ["upgrade", "link", "install", "uninstall"], "WARN The Node.js first on PATH, v20.1.0", "v20.1.0"),
        ("no Node at all", "", "", None, None, "", "", True,
         "install node@24 (LTS) via Homebrew and link it", ["brew install node@24", "brew link --overwrite --force node@24"], ["uninstall"],
         "Installing Node.js LTS", "v24.9.0"),
        ("a non-Homebrew Node that meets the floor", "", "", "v24.1.0", None, "", "", True,
         "kept", [], ["link", "upgrade", "install"], "kept", "v24.1.0"),
        # #235: Homebrew's node, linked and first on PATH, with its npm link gone. Whether npm comes
        # back depends on whether an upgrade is available, which the plan can't know.
        ("Homebrew's node 26 linked without its npm, and current", "node", "", None, "nonpm:v26.15.0", "v26.15.0", "", True,
         "upgrade and link Homebrew's node", ["brew upgrade node", "brew link node"], ["uninstall", "node@24"],
         "Upgrading and linking Homebrew's", "v26.15.0"),
        ("Homebrew's node 26 linked without its npm, and outdated", "node", "node", None, "nonpm:v26.15.0", "v26.16.0", "", True,
         "upgrade and link Homebrew's node", ["brew upgrade node", "brew link node"], ["uninstall", "node@24"],
         "Upgrading and linking Homebrew's", "v26.16.0"),
        ("node@24 linked without its npm, and current", "node@24", "", None, "nonpm:v24.1.0", "", "", True,
         "upgrade and link node@24 (LTS)", ["brew upgrade node@24", "brew link --overwrite --force node@24"],
         ["uninstall", "brew install"], "Upgrading and linking Node.js (node@24)", "v24.1.0"),
        ("node@24 linked without its npm, and outdated", "node@24", "node@24", None, "nonpm:v24.1.0", "", "", True,
         "upgrade and link node@24 (LTS)", ["brew upgrade node@24", "brew link --overwrite --force node@24"],
         ["uninstall", "brew install"], "Upgrading and linking Node.js (node@24)", "v24.9.0"),
        ("node@24 outdated and supplying npm, its upgrade drops the link, a Node 22 without npm behind it",
         "node@24", "node@24", "later:v22.3.0", "v24.1.0", "", "1", False,
         "kept", ["brew upgrade node@24", "brew link --force node@24"], ["uninstall", "brew install"],
         "kept", "v24.9.0"),
        ("node@24 linked with an npm updated by `npm install -g npm`, its upgrade drops the node link, a Node 22 behind it",
         "node@24", "node@24", "later:v22.3.0", "ownnpm:v24.1.0", "", "1", False,
         "kept", ["brew upgrade node@24", "brew link --force node@24"], ["--overwrite", "uninstall", "brew install"],
         "WARN Could not link node@24 without replacing files that aren't its own", "v22.3.0"),
        # The Node behind it meets the floor but has no npm, so the npx is replaced, or no npm is left (#241).
        ("node@24 supplying the only npm, a separate npx in Homebrew's bin, its upgrade drops the links, a Node 22 without npm behind it",
         "node@24", "node@24", "later:v22.3.0", "ownnpx:v24.1.0", "", "1", False,
         "kept", ["brew upgrade node@24", "brew link --force node@24", "brew link --overwrite --force node@24"],
         ["uninstall", "brew install"], "kept", "v24.9.0"),
        # The same with no other Node: that npm can't run, so the link replaces it rather than leave
        # the npm tools a launcher with nothing to run it (the Codex migration would uninstall first).
        ("node@24 linked with an npm updated by `npm install -g npm`, its upgrade drops the node link, no other Node",
         "node@24", "node@24", None, "ownnpm:v24.1.0", "", "1", True,
         "kept", ["brew upgrade node@24", "brew link --force node@24", "brew link --overwrite --force node@24"],
         ["uninstall", "brew install"], "kept", "v24.9.0"),
        # An Intel Mac's .pkg Node sits in Homebrew's own bin; npm came from the old keg on PATH.
        ("an Intel Mac's .pkg Node 22 in Homebrew's bin, npm only from an outdated node@24 keg the upgrade removes",
         "node@24", "node@24", "later:v24.1.0", "nonpm:pkg:v22.3.0", "", "keg", True,
         "kept", ["brew upgrade node@24"], ["brew link", "uninstall", "brew install"],
         "kept", "v22.3.0"),
        # Homebrew's bin/node is the unversioned node 26's link, without npm; npm came from the old keg.
        ("Homebrew's node 26 linked without npm, npm only from an outdated node@24 keg the upgrade removes",
         "node@24", "node@24", "later:v24.1.0", "nonpm:v26.15.0", "", "keg", True,
         "kept", ["brew upgrade node@24"], ["brew link", "uninstall", "brew install"],
         "kept", "v26.15.0"),
        # Homebrew still records the keg as linked, so `brew link` does nothing for it (node:recorded).
        ("Homebrew's node recorded as linked, its node and npm links gone", "node node:recorded", "", None, None, "v26.15.0", "", True,
         "upgrade and link Homebrew's node", ["brew upgrade node", "brew link node"], ["uninstall", "node@24"],
         "Upgrading and linking Homebrew's", "none"),
    ]
    tools = ("sed", "awk", "cat", "tr", "grep", "rm", "chmod", "printf", "sh", "mkdir", "ln", "readlink")
    body = f"{node_min}\n{nf}\n{stubs}" + "\n".join(parts.values())
    forecasts: list[str] = []
    # A fresh install brings npm, a foreign Node is kept without it, and a state Homebrew misreports
    # can't be known: each has one right answer, which "unsure" doesn't stand in for.
    exact = {"no Node at all": "there", "a non-Homebrew Node 22 with no npm": "missing",
             "Homebrew's node recorded as linked, its node and npm links gone": "unsure",
             "node@24 outdated and supplying npm, its upgrade drops the link, a Node 22 without npm behind it": "there"}
    seen: list[str] = []
    fast = 0
    for what, has, outdated, first, linked, after, drops, npm, plan, must, must_not, says, final in cases:
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            first_dir, prefix, bin_dir = root / "first", root / "prefix", root / "bin"
            later_dir = root / "later"          # a Node behind Homebrew's on PATH ("later:")
            for d in (first_dir, prefix / "bin", bin_dir, later_dir):
                d.mkdir(parents=True)
            # Only the tools these functions use, so a node on the host can't answer for the stub.
            for tool in tools:
                found = shutil.which(tool, path="/usr/bin:/bin")
                if found:
                    os.symlink(found, bin_dir / tool)
            (bin_dir / "brew").write_text(brew, encoding="utf-8")
            (bin_dir / "brew").chmod(0o755)
            linked_npm = not (linked or "").startswith("nonpm:")
            first_at = later_dir if (first or "").startswith("later:") else first_dir
            for d, version, with_npm in ((first_at, (first or "").removeprefix("later:") or None, npm),
                                         (prefix / "bin", (linked or "").removeprefix("nonpm:").removeprefix("ownnpm:").removeprefix("ownnpx:") or None, linked_npm)):
                if not version:
                    continue
                plain = d in (first_dir, later_dir) or version.startswith("pkg:")
                version = version.removeprefix("pkg:")
                # Homebrew links into its Cellar; anything else is a plain file.
                keg = "node@24" if version.startswith("v24.") else "node"   # Homebrew's Cellar/<formula>/<version>
                where = d if plain else prefix / "Cellar" / keg / version / "bin"
                where.mkdir(parents=True, exist_ok=True)
                for tool in ("node", "npm") if with_npm else ("node",):
                    (where / tool).write_text(f"#!/bin/sh\necho {version}\n", encoding="utf-8")
                    (where / tool).chmod(0o755)
                    if not plain:
                        os.symlink(f"../Cellar/{keg}/{version}/bin/{tool}", d / tool)
            if (linked or "").startswith("ownnpm:"):   # npm replaced by `npm install -g npm`: not Homebrew's
                (prefix / "bin" / "npm").unlink()
                (prefix / "bin" / "npm").write_text("#!/bin/sh\necho own-npm\n", encoding="utf-8")
                (prefix / "bin" / "npm").chmod(0o755)
            if (linked or "").startswith("ownnpx:"):   # an npx that is not node@24's
                (prefix / "bin" / "npx").write_text("#!/bin/sh\necho own-npx\n", encoding="utf-8")
                (prefix / "bin" / "npx").chmod(0o755)
            log, state = root / "log", root / "has"
            log.write_text("", encoding="utf-8")
            state.write_text(has + "\n", encoding="utf-8")
            env = (f"export LOG='{log}' HAS='{state}' OUTDATED='{outdated}' PREFIX='{prefix}' "
                   f"BREW_NODE_AFTER='{after}' UPGRADE_DROPS_LINK='{drops}' LATER='{later_dir}'\n")
            # The plan, then a mark in the log and the output, then the run: the plan must change nothing.
            # NPMPLAN is the plan's forecast (#235), NPMAFTER what install_node left.
            out, rc = bash(f"{env}{body}\necho \"PLAN $(node_plan_text)\"\n"
                           "echo \"NPMBEFORE $(command -v npm >/dev/null 2>&1 && echo there || echo missing)\"\n"
                           "echo \"brew FORECAST\" >> \"$LOG\"\n"
                           "echo \"NPMPLAN $(npm_forecast)\"\n"
                           # Preflight runs `npm list -g` in this shell, so bash has cached npm's path
                           # (its node calls run in subshells, which cache nothing here).
                           "npm --version >/dev/null 2>&1 || true\n"
                           "echo RUN; echo \"brew RUN\" >> \"$LOG\"\ninstall_node\n"
                           # What the npm tools' own check sees next, then what is really there.
                           "echo \"NPMSEEN $(command -v npm >/dev/null 2>&1 && echo there || echo missing)\"\n"
                           "hash -r\n"
                           "echo \"AFTER $(node --version 2>/dev/null || echo none)\"\n"
                           "echo \"NPMAFTER $(command -v npm >/dev/null 2>&1 && echo there || echo missing)\"",
                           path=f"{first_dir}:{prefix / 'bin'}:{later_dir}:{bin_dir}")
            logged = log.read_text(encoding="utf-8").splitlines()
            mark = logged.index("brew RUN") if "brew RUN" in logged else len(logged)
            reads = ("brew list", "brew outdated", "brew --prefix")
            plan_changed = [c for c in logged[:mark] if not c.startswith(reads) and c != "brew FORECAST"]
            fmark = logged.index("brew FORECAST") if "brew FORECAST" in logged else mark
            if "NPMBEFORE there" in out:
                check(logged[fmark + 1:mark] == [], f"{what}: with npm on PATH, the forecast asks Homebrew nothing "
                                                     f"(asked {logged[fmark + 1:mark]})")
                fast += 1
            calls = logged[mark + 1:]
            ran = [c for c in calls if not c.startswith(reads)]
            planned = next((l for l in out.splitlines() if l.startswith("PLAN ")), "")
            run_said = out.split("\nRUN\n", 1)[1] if "\nRUN\n" in out else ""
            at = 0                              # the calls that must run, in this order
            for c in calls:
                if at < len(must) and c == must[at]:
                    at += 1
            good = (rc == 0 and not plan_changed and plan in planned and says in run_said and f"AFTER {final}" in out
                    and at == len(must)
                    and not any(w in c for c in ran for w in must_not))
            check(good, f"{what}: plans {plan!r}, says {says!r}, leaves {final}"
                  + ("" if good else f" - rc {rc}, said {out!r}, ran {ran!r}"))
            # The plan's npm forecast matches what the run leaves; "unsure" may meet either. Not when a
            # link fails, or an upgrade takes npm away: no plan can foresee those, and the run warns.
            forecast = next((l[8:] for l in out.splitlines() if l.startswith("NPMPLAN ")), "?")
            result = next((l[9:] for l in out.splitlines() if l.startswith("NPMAFTER ")), "?")
            if drops not in ("nolink", "keg"):
                check(forecast == result or (forecast == "unsure" and result in ("there", "missing")),
                      f"{what}: the plan forecasts npm {forecast}, and the run leaves it {result}")
                forecasts.append(forecast)
            seen_npm = next((l[8:] for l in out.splitlines() if l.startswith("NPMSEEN ")), "?")
            check(seen_npm == result, f"{what}: after install_node the run sees npm {seen_npm}, and it is {result}")
            if what in exact:
                check(forecast == exact[what], f"{what}: the forecast is exactly {exact[what]!r} (got {forecast!r})")
                seen.append(what)

    check(fast >= 5, f"the no-Homebrew-call forecast is checked in {fast} states with npm on PATH")
    check(sorted(seen) == sorted(exact), f"every state with one right forecast ran ({len(seen)} of {len(exact)})")
    # Not vacuous: every answer is forecast by some state.
    check(all(a in forecasts for a in ("there", "missing", "unsure")),
          "the forecasts cover all three answers ("
          + ", ".join(f"{forecasts.count(a)} {a}" for a in ("there", "missing", "unsure")) + ")")

    print()
    if failures:
        print(f"FAILED: {len(failures)} check(s)")
        return 1
    print("all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
