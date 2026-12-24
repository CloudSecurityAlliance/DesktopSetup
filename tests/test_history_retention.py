#!/usr/bin/env python3
"""AI agents keep their conversation history for at least 90 days, and nobody's choice is overridden (#203).

Runs csa-history-retention.py against throwaway home folders, and the step in the two macOS scripts
with a stand-in for curl that hands it the same file. Nothing is downloaded and no real settings are read.

`--self-test` (ADR-005) runs the same cases against copies broken on purpose; each must fail.

    python3 tests/test_history_retention.py [--self-test]
"""
from __future__ import annotations

import concurrent.futures
import json
import os
import pathlib
import re
import stat
import subprocess
import sys
import tempfile

SCRIPTS = pathlib.Path(__file__).resolve().parent.parent / "scripts"
TOOL = "csa-history-retention.py"
STEPS = ("macos-ai-tools.sh", "macos-update.sh")
# What a Windows host cannot check, so it is not run there and the run exits 77, not 0 (#163):
# POSIX mode bits, which mean nothing on Windows (who may read a file there is its ACL, still to
# be measured: #184, G2W), and the macOS step, which needs /bin/bash. Pester checks the Windows
# step (tests/HistoryRetention.Tests.ps1); CI's Linux and macOS jobs run all of this.
MODES = os.name != "nt"
BASH_STEPS = os.name != "nt"
CLAUDE, GEMINI = ".claude/settings.json", ".gemini/settings.json"


class Failed(Exception):
    pass


def expect(ok: bool, what: str) -> None:
    if not ok:
        raise Failed(what)


class Home:
    """A home folder with `claude` and `gemini` on PATH unless told otherwise."""

    def __init__(self, tools: dict, commands=("claude", "gemini")):
        self.tools, self.temp = tools, tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name).resolve()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for name in commands:
            # On Windows a command is found only with a PATHEXT extension, so a bare `claude`
            # stub was invisible there and the tool saw no client installed (#163).
            (self.bin / (name + (".cmd" if os.name == "nt" else ""))).write_text("#!/bin/sh\n")
            (self.bin / (name + (".cmd" if os.name == "nt" else ""))).chmod(0o755)
        (self.root / TOOL).write_text(tools[TOOL], encoding="utf-8")

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.temp.cleanup()

    def write(self, name: str, raw) -> pathlib.Path:
        path = self.root / name
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(raw if isinstance(raw, bytes) else json.dumps(raw).encode())
        return path

    def json(self, name: str):
        return json.loads((self.root / name).read_text(encoding="utf-8-sig"))

    def env(self, **more: str) -> dict:
        # os.pathsep: Windows splits PATH on ";". SystemRoot and PATHEXT: a Windows process needs
        # them to start, and to find a command by its extension (#163).
        # TEMP and TMP: without them Windows' tempfile falls back to the working directory, and
        # the tool's backup copies landed in the checkout. With them they go to the system temp
        # folder, as they go to /tmp on POSIX.
        keep = {k: os.environ[k] for k in ("SystemRoot", "PATHEXT", "TEMP", "TMP")
                if os.name == "nt" and k in os.environ}
        return {**keep, "HOME": str(self.root), "USERPROFILE": str(self.root),
                "PATH": os.pathsep.join((str(self.bin), "/usr/bin", "/bin")),
                "GEMINI_CLI_SYSTEM_SETTINGS_PATH": str(self.root / "system/settings.json"), **more}

    def tool(self, *args: str, **more: str):
        done = subprocess.run([sys.executable, "-I", str(self.root / TOOL), *args], env=self.env(**more),
                              capture_output=True, text=True, encoding="utf-8", timeout=20)
        rows = [line.split("\t", 2) for line in done.stdout.splitlines()]
        expect("Traceback" not in done.stderr, f"it crashed: {done.stderr[-300:]}")
        return done.returncode, {client: (kind, text) for kind, client, text in rows}

    def step(self, script: str, call: str, answer: str = "", **more: str):
        text = self.tools[script]
        start = text.index("# Runs the tool with the given arguments and prints its lines.")
        block = text[start:text.index("# ── Main ─", start)]
        code = (f"set -euo pipefail\nCSA_RAW_BASE=https://example.invalid/scripts\n"
                "info() { echo \"INFO $*\"; }\nsuccess() { echo \"DONE $*\"; }\nwarn() { echo \"WARN $*\"; }\n"
                "has_command() { command -v \"$1\" >/dev/null 2>&1; }\n"
                f"csa_registrations_python() {{ printf '%s\\n' \"${{TEST_PYTHON-}}\"; }}\n"
                "curl() { if [[ -n \"${CURL_FAILS-}\" ]]; then return 22; fi; cat \"$HOME/" + TOOL + "\"; }\n"
                f"{block}\n{call}\necho FINISHED\n")
        env = self.env(TEST_PYTHON=sys.executable)
        env.update(more)
        done = subprocess.run(["/bin/bash", "-c", code], env=env, input=answer, capture_output=True, text=True,
                              encoding="utf-8", timeout=60)
        expect(done.stdout.endswith("FINISHED\n"), f"the step ended the run: {done.stdout[-200:]}{done.stderr[-300:]}")
        return done.stdout


def missing_values_are_set(tools):
    with Home(tools) as h:
        code, plan = h.tool("plan")
        expect(code == 0 and plan["Claude Code"][0] == plan["Gemini CLI"][0] == "set", f"the plan says {plan}")
        expect(not (h.root / ".claude").exists() and not (h.root / ".gemini").exists(), "plan wrote something")
        code, out = h.tool("apply")
        expect(code == 0 and out["Claude Code"][0] == out["Gemini CLI"][0] == "done", f"apply says {out}")
        expect(h.json(CLAUDE) == {"cleanupPeriodDays": 90}, "Claude Code's setting")
        expect(h.json(GEMINI) == {"general": {"sessionRetention": {"maxAge": "90d"}}}, "Gemini CLI's setting")
        expect(not MODES or stat.S_IMODE((h.root / CLAUDE).stat().st_mode) == 0o600, "a new file others can read")
        before = (h.root / CLAUDE).read_bytes(), (h.root / GEMINI).read_bytes()
        code, out = h.tool("apply")
        expect(code == 0 and out["Claude Code"][0] == out["Gemini CLI"][0] == "ok", "a second run found work to do")
        expect(before == ((h.root / CLAUDE).read_bytes(), (h.root / GEMINI).read_bytes()), "a second run changed a file")


def everything_else_is_kept(tools):
    with Home(tools) as h:
        old = '{\r\n    "theme": "caf\u00e9",\r\n    "hooks": {"z": [1, 2.50, null], "a": true}\r\n}\r\n'
        path = h.write(CLAUDE, old.encode("utf-8"))
        path.chmod(0o640)
        h.write(GEMINI, {"general": {"vimMode": True}, "mcpServers": {"x": {"command": "y"}}})
        h.tool("apply")
        raw = path.read_bytes()
        expect(raw.startswith(b"{\r\n    \"theme\"") and raw.endswith(b"}\r\n"), "the file's own format is lost")
        expect(b"\n" not in raw.replace(b"\r\n", b""), "mixed line endings")
        expect("caf\u00e9".encode() in raw, "text was turned into escapes")
        expect(list(h.json(CLAUDE)) == ["theme", "hooks", "cleanupPeriodDays"], "keys moved or went")
        expect(h.json(CLAUDE)["hooks"] == {"z": [1, 2.5, None], "a": True}, "another setting changed")
        expect(not MODES or stat.S_IMODE(path.stat().st_mode) == 0o640, "the file's permissions changed")
        expect(h.json(GEMINI) == {"general": {"vimMode": True, "sessionRetention": {"maxAge": "90d"}},
                                  "mcpServers": {"x": {"command": "y"}}}, "Gemini CLI's other settings")
        expect(sorted(p.name for p in path.parent.iterdir()) == ["settings.json"], "a temporary file was left behind")


def a_link_stays_a_link(tools):
    with Home(tools) as h:
        real = h.write("dotfiles/claude.json", {"theme": "dark"})
        (h.root / ".claude").mkdir()
        (h.root / CLAUDE).symlink_to(real)
        h.tool("apply")
        expect((h.root / CLAUDE).is_symlink(), "the link was replaced by a file")
        expect(json.loads(real.read_text()) == {"theme": "dark", "cleanupPeriodDays": 90}, "the linked file")


def a_choice_is_never_overridden(tools):
    for days, age in ((365, "120d"), (90, "3m"), (99999, "13w"), (90, "2160h")):
        with Home(tools) as h:
            files = h.write(CLAUDE, {"cleanupPeriodDays": days}), h.write(GEMINI, {"general": {"sessionRetention": {"maxAge": age}}})
            before = [p.read_bytes() for p in files]
            _, out = h.tool("apply")
            h.tool("apply", "--raise", "claude"), h.tool("apply", "--raise", "gemini")
            expect(out["Claude Code"][0] == out["Gemini CLI"][0] == "ok", f"{days} and {age}: {out}")
            expect(before == [p.read_bytes() for p in files], f"{days} or {age} was changed")
    with Home(tools) as h:
        path = h.write(GEMINI, {"general": {"sessionRetention": {"enabled": False}}})
        before = path.read_bytes()
        _, out = h.tool("apply")
        expect(out["Gemini CLI"][0] == "ok" and path.read_bytes() == before, "automatic deletion was turned off, and that was touched")


def a_shorter_choice_is_raised_only_when_asked(tools):
    with Home(tools) as h:
        rule = {"enabled": True, "maxAge": "2w", "minRetention": "1d"}
        files = h.write(CLAUDE, {"cleanupPeriodDays": 7}), h.write(GEMINI, {"general": {"sessionRetention": rule}})
        before = [p.read_bytes() for p in files]
        _, out = h.tool("apply")
        expect(out["Claude Code"][0] == out["Gemini CLI"][0] == "short", f"apply says {out}")
        expect("7 days" in out["Claude Code"][1] and "2w" in out["Gemini CLI"][1], "the present value isn't shown")
        expect(before == [p.read_bytes() for p in files], "a shorter choice was changed without asking")
        h.tool("apply", "--raise", "claude")
        expect(h.json(CLAUDE) == {"cleanupPeriodDays": 90}, "claude was not raised")
        expect(files[1].read_bytes() == before[1], "raising claude changed gemini")
        h.tool("apply", "--raise", "gemini")
        expect(h.json(GEMINI) == {"general": {"sessionRetention": {**rule, "maxAge": "90d"}}}, "gemini was not raised")


def what_it_cannot_read_it_leaves(tools):
    bad = [b"{ // a comment\n}", b'{"a": 1, "a": 2}', b"[]", b"{", b"\xff\xfe{}", b'{"x": NaN}',
           b'{"x": 1e400}', b'{"x": 9007199254740993.0}', b'{"x": "\\ud800"}', b"\xef\xbb\xbf{}", b'{"x": 1e' + b"9" * 35 + b"}"]
    values = [{"cleanupPeriodDays": v} for v in ("90", True, 0, -1, None, [], 90.5)]
    for raw in bad + [json.dumps(v).encode() for v in values]:
        with Home(tools, ("claude",)) as h:
            path = h.write(CLAUDE, raw)
            code, out = h.tool("apply")
            h.tool("apply", "--raise", "claude")
            # Known, and said so: not caught as a surprise by the last-resort handler.
            expect(code == 1 and out["Claude Code"][0] == "problem" and "couldn't be checked" not in out["Claude Code"][1],
                   f"{raw!r}: {out}")
            expect(path.read_bytes() == raw, f"{raw!r} was changed")
    # Not a group of settings: a problem. A value of a kind Gemini CLI reads its own way: left alone.
    for rule, kind in ((1, "problem"), ([], "problem"), ({"enabled": "no"}, "note"), ({"maxCount": "9"}, "note"),
                       ({"enabled": "no", "maxAge": "7d"}, "note"), ({"maxCount": "9", "maxAge": "7d"}, "note"),
                       ({"maxAge": "", "maxCount": 5}, "note"), ({"maxAge": 0, "maxCount": 1}, "note")):
        with Home(tools, ("gemini",)) as h:
            path = h.write(GEMINI, {"general": {"sessionRetention": rule} if rule != 1 else 1})
            before = path.read_bytes()
            code, out = h.tool("apply")
            h.tool("apply", "--raise", "gemini")
            expect(out["Gemini CLI"][0] == kind and code == (kind == "problem") and path.read_bytes() == before,
                   f"{rule}: {out}")


def an_empty_gemini_file_is_left(tools):
    """Gemini CLI stops at an empty settings file, so it deletes nothing until that is fixed (#203).
    Claude Code's still gets 90 days: whatever it makes of an empty file, that keeps more than its
    default of 30."""
    for raw in (b"", b"\n", b"  \r\n"):
        with Home(tools) as h:
            gem, claude = h.write(GEMINI, raw), h.write(CLAUDE, raw)
            _, out = h.tool("apply")
            expect(out["Gemini CLI"][0] == "note" and "is empty" in out["Gemini CLI"][1] and gem.read_bytes() == raw,
                   f"{raw!r}: {out}")
            expect(out["Claude Code"][0] == "done" and h.json(CLAUDE) == {"cleanupPeriodDays": 90}, f"{raw!r}: {out}")


def rules_without_a_period_are_left(tools):
    """A rule that sets `enabled` or `maxCount` but no period means 30 days to Gemini CLI 0.33.0 and
    later, and no deletion by age to older ones, so adding a period is left to the user. Rules that
    set neither are safe to give one: older versions have deletion off by default."""
    for rule, kind in (({"enabled": True}, "note"), ({"maxCount": 200}, "note"),
                       ({"enabled": True, "maxCount": 5, "minRetention": "60d"}, "note"),
                       ({"enabled": True, "maxCount": 200}, "note"), ({"minRetention": "2d"}, "done"), ({}, "done")):
        with Home(tools, ("gemini",)) as h:
            path = h.write(GEMINI, {"general": {"sessionRetention": rule}})
            before = path.read_bytes()
            _, out = h.tool("apply")
            got = out["Gemini CLI"]
            if kind == "note":
                expect(got[0] == "note" and "0.33.0" in got[1] and path.read_bytes() == before, f"{rule}: {got}")
            else:
                # "At least": an older Gemini CLI with deletion off keeps more (#203).
                expect(got[0] == "done" and "at least 90 days" in got[1]
                       and h.json(GEMINI)["general"]["sessionRetention"] == {**rule, "maxAge": "90d"},
                       f"{rule}: {got}, {h.json(GEMINI)}")


def one_bad_file_does_not_stop_the_other(tools):
    with Home(tools) as h:
        h.write(CLAUDE, b'{"x": "\\ud800"}')
        _, out = h.tool("apply")
        expect(out["Claude Code"][0] == "problem" and out["Gemini CLI"][0] == "done", f"{out}")
    surprise = """
import runpy, sys
tool = runpy.run_path(sys.argv[1])
def boom():
    raise RuntimeError("a surprise")
tool["main"].__globals__["CLIENTS"] = (("claude", "Claude Code", boom),) + tool["CLIENTS"][1:]
sys.exit(tool["main"](["apply"]))
"""
    with Home(tools) as h:
        done = subprocess.run([sys.executable, "-I", "-c", surprise, str(h.root / TOOL)], env=h.env(), capture_output=True,
                              text=True, timeout=60)
        expect("problem\tClaude Code\tcouldn't be checked (RuntimeError)" in done.stdout
               and "done\tGemini CLI" in done.stdout, f"a surprise stopped the run: {done.stdout}{done.stderr[-300:]}")


def the_file_stays_the_same_file(tools):
    with Home(tools, ("claude",)) as h:
        path = h.write(CLAUDE, {"theme": "dark"})
        os.link(path, h.root / "managed.json")
        before = path.stat().st_ino
        _, out = h.tool("apply")
        expect(out["Claude Code"][0] == "done" and path.stat().st_ino == before, f"another file took its place: {out}")
        expect(h.json("managed.json") == h.json(CLAUDE) == {"theme": "dark", "cleanupPeriodDays": 90}, "its two names parted")
        if sys.platform == "darwin":
            subprocess.run(["/bin/chmod", "+a", "nobody deny read", str(path)], check=True, timeout=10)
            path.write_text("{}")
            h.tool("apply")
            acl = subprocess.run(["/bin/ls", "-le", str(path)], capture_output=True, text=True, timeout=10).stdout
            expect("deny read" in acl and h.json(CLAUDE) == {"cleanupPeriodDays": 90}, f"its access list went: {acl}")


def a_failed_write_puts_it_back(tools):
    """The disk fills up partway: the first write stores half, the next fails, and the rest work."""
    fails = """
import runpy, sys
tool = runpy.run_path(sys.argv[1])
real, calls = tool["fill"], []
class Full:
    def __init__(self, f): self.f = f
    def __getattr__(self, name): return getattr(self.f, name)
    def write(self, b):
        calls.append(1)
        if len(calls) == 2: raise OSError(28, "No space left on device")
        return self.f.write(b[:5] if len(calls) == 1 else b)
tool["main"].__globals__["fill"] = lambda f, content: real(Full(f), content)
sys.exit(tool["main"](["apply"]))
"""
    with Home(tools, ("claude",)) as h:
        path = h.write(CLAUDE, b'{"theme":   "dark"}')
        done = subprocess.run([sys.executable, "-I", "-c", fails, str(h.root / TOOL)], env=h.env(), capture_output=True,
                              text=True, timeout=60)
        expect("No space left" in done.stdout and "Nothing was changed" in done.stdout and done.returncode == 1,
               f"{done.stdout}{done.stderr[-300:]}")
        expect(path.read_bytes() == b'{"theme":   "dark"}', f"the settings were damaged: {path.read_bytes()}")
    # Now putting it back fails too: the file is damaged, and the run says so and where the copy is.
    with Home(tools, ("claude",)) as h:
        path = h.write(CLAUDE, b'{"theme":   "dark"}')
        (h.root / "tmp").mkdir()
        done = subprocess.run([sys.executable, "-I", "-c", fails.replace("len(calls) == 2", "len(calls) >= 2"),
                               str(h.root / TOOL)], env=h.env(TMPDIR=str(h.root / "tmp")), capture_output=True, text=True,
                              timeout=60)
        copy = re.search(r"What it held is in (\S+):", done.stdout)
        expect(copy and "Nothing was changed" not in done.stdout and done.returncode == 1, f"{done.stdout}{done.stderr[-300:]}")
        expect(copy and pathlib.Path(copy[1]).parent == h.root / "tmp", f"the copy is not in the private folder: {done.stdout}")
        expect(copy and pathlib.Path(copy[1]).read_bytes() == b'{"theme":   "dark"}'
               and (not MODES or pathlib.Path(copy[1]).stat().st_mode & 0o077 == 0),
               "the copy of what it held is wrong, or others can read it")
    with Home(tools, ("claude",)) as h:
        h.write(CLAUDE, {"a": 1})
        (h.root / "tmp").mkdir()
        h.tool("apply", TMPDIR=str(h.root / "tmp"))
        expect(not list((h.root / "tmp").iterdir()), "the copy was left behind after a good write")


def a_new_file_never_replaces_one_made_meanwhile(tools):
    """A client saves its own settings while this is making the file: the client's stays."""
    taken = """
import os, runpy, sys
tool = runpy.run_path(sys.argv[1])
real = os.link
def link(src, dst):
    with open(dst, "w") as other:
        other.write("the client's own")
    return real(src, dst)
os.link = link
sys.exit(tool["main"](["apply"]))
"""
    with Home(tools, ("claude",)) as h:
        (h.root / ".claude").mkdir()
        done = subprocess.run([sys.executable, "-I", "-c", taken, str(h.root / TOOL)], env=h.env(), capture_output=True,
                              text=True, timeout=60)
        expect("made by something else" in done.stdout and (h.root / CLAUDE).read_text() == "the client's own",
               f"the client's file was replaced: {done.stdout}{done.stderr[-300:]}")
        expect(os.listdir(h.root / ".claude") == ["settings.json"], f"left behind: {os.listdir(h.root / '.claude')}")


def what_is_not_a_file_or_not_writable_is_left(tools):
    with Home(tools) as h:
        (h.root / ".claude").mkdir()
        # A FIFO where POSIX has them. Windows has no mkfifo, and the case crashed the run there;
        # a directory at the same path is not a file either, and this tool runs on Windows (#163).
        if hasattr(os, "mkfifo"):
            os.mkfifo(h.root / CLAUDE)
        else:
            (h.root / CLAUDE).mkdir()
        path = h.write(GEMINI, {"a": 1})
        path.chmod(0o400)
        _, out = h.tool("apply")
        expect(out["Claude Code"][0] == out["Gemini CLI"][0] == "problem", f"{out}")
        expect(path.read_bytes() == b'{"a": 1}', "a read-only file was changed")


def what_an_organization_set_is_left(tools):
    longer, off = {"maxAge": "365d"}, {"enabled": False}
    for name in ("system/settings.json", "system/system-defaults.json"):
        for rule in (longer, off, {"maxAge": "30d"}):
            with Home(tools, ("gemini",)) as h:
                h.write(name, {"general": {"sessionRetention": rule}})
                _, out = h.tool("apply")
                h.tool("apply", "--raise", "gemini")
                expect(out["Gemini CLI"][0] == "note" and not (h.root / GEMINI).exists(), f"{name} {rule}: {out}")
        with Home(tools, ("gemini",)) as h:
            h.write(name, b"{ // can't tell\n}")
            _, out = h.tool("apply")
            expect(out["Gemini CLI"][0] == "problem" and not (h.root / GEMINI).exists(), f"{name}: {out}")
        with Home(tools, ("gemini",)) as h:
            h.write(name, {"general": {"vimMode": True}})
            _, out = h.tool("apply")
            expect(out["Gemini CLI"][0] == "done", f"{name} without the setting: {out}")
    # The person's own period outranks the defaults, so it is what counts, and not the settings.
    for name, kind in (("system/system-defaults.json", "short"), ("system/settings.json", "note")):
        with Home(tools, ("gemini",)) as h:
            h.write(name, {"general": {"sessionRetention": longer}})
            h.write(GEMINI, {"general": {"sessionRetention": {"maxAge": "7d"}}})
            _, out = h.tool("plan")
            expect(out["Gemini CLI"][0] == kind, f"{name} and the person's own: {out}")


def a_minimum_that_turns_deletion_off_is_left(tools):
    # Each turns deletion off in Gemini CLI, so 90 days would turn it on: a period it can't read, 0, one
    # shorter than the minimum (a padded one too, and a day when that is missing or unreadable).
    for rule in ({"minRetention": "180d"}, {"minRetention": "8w", "maxAge": "2w"}, {"maxAge": "12h"}, {"maxCount": 0},
                 {"minRetention": "0000000060d"}, {"maxAge": "0d"}, {"maxAge": 90}, {"maxAge": "90 days"},
                 {"maxAge": "12h", "minRetention": "soon"}, {"maxAge": ""}, {"maxCount": None},
                 {"maxAge": "1000000000000000h", "minRetention": "2000000000000000h", "maxCount": 5}):
        with Home(tools, ("gemini",)) as h:
            path = h.write(GEMINI, {"general": {"sessionRetention": rule}})
            before = path.read_bytes()
            _, out = h.tool("apply")
            h.tool("apply", "--raise", "gemini")
            expect(out["Gemini CLI"][0] == "ok" and "every" in out["Gemini CLI"][1], f"{rule}: {out}")
            expect(path.read_bytes() == before, f"{rule} was changed")
    with Home(tools, ("gemini",)) as h:
        # Gemini CLI may or may not read the defaults, so where they decide it, nothing is changed.
        for defaults, own in (({"minRetention": "60d"}, {"maxAge": "7d"}), ({"minRetention": "1h"}, {"maxAge": "12h"})):
            h.write("system/system-defaults.json", {"general": {"sessionRetention": defaults}})
            path = h.write(GEMINI, {"general": {"sessionRetention": own}})
            before = path.read_bytes()
            _, out = h.tool("apply", "--raise", "gemini")
            expect(out["Gemini CLI"][0] == "note" and path.read_bytes() == before, f"{defaults} and {own}: {out}")
        (h.root / "system/system-defaults.json").unlink()
        h.write(GEMINI, {"general": {"sessionRetention": {"maxAge": "9" * 5000 + "d"}}})
        _, out = h.tool("plan")
        expect(out["Gemini CLI"][0] == "ok" and "keeps conversations for 999" in out["Gemini CLI"][1],
               f"a very long period: {out}")
    with Home(tools, ("gemini",)) as h:
        path = h.write(GEMINI, {"general": {"sessionRetention": {"minRetention": "$KEEP"}}})
        before = path.read_bytes()
        _, out = h.tool("apply")
        expect(out["Gemini CLI"][0] == "note" and path.read_bytes() == before, f"a variable: {out}")


def a_count_is_reported(tools):
    with Home(tools, ("gemini",)) as h:
        h.write(GEMINI, {"general": {"sessionRetention": {"maxCount": 2}}})
        _, out = h.tool("apply")
        expect(out["Gemini CLI"][0] == "note" and "newest 2" in out["Gemini CLI"][1], f"the note hides the count: {out}")
    with Home(tools, ("gemini",)) as h:
        h.write(GEMINI, {"general": {"sessionRetention": {"maxAge": "120d", "maxCount": 50}}})
        _, out = h.tool("apply")
        expect(out["Gemini CLI"][0] == "note" and "newest 50" in out["Gemini CLI"][1], f"{out}")
    with Home(tools, ("gemini",)) as h:
        h.write(GEMINI, {"general": {"sessionRetention": {"maxAge": "7d", "maxCount": 50}}})
        _, out = h.tool("apply", "--raise", "gemini")
        expect(out["Gemini CLI"][0] == "done" and "newest 50" in out["Gemini CLI"][1], f"raising it hides the count: {out}")


def only_what_is_installed(tools):
    with Home(tools, ()) as h:
        code, out = h.tool("apply")
        expect(code == 0 and out == {}, f"nothing is installed, and it says {out}")
        expect(sorted(p.name for p in h.root.iterdir()) == ["bin", TOOL], "it made a settings file for a client nobody has")
    with Home(tools, ("codex", "agy")) as h:
        _, out = h.tool("plan")
        expect(out["Codex"][0] == "ok" and out["Antigravity CLI"][0] == "note", f"{out}")
        expect("can't be promised" in out["Antigravity CLI"][1], "it promises 90 days for Antigravity")


def a_profile_folder_is_followed(tools):
    with Home(tools, ("claude",)) as h:
        h.tool("apply", CLAUDE_CONFIG_DIR=str(h.root / "work"))
        expect(h.json("work/settings.json") == {"cleanupPeriodDays": 90}, "CLAUDE_CONFIG_DIR was ignored")
        expect(not (h.root / ".claude").exists(), "the other profile was changed")
    with Home(tools, ("gemini",)) as h:
        h.tool("apply", GEMINI_CLI_HOME=str(h.root / "work"))
        expect((h.root / "work" / GEMINI).exists() and not (h.root / ".gemini").exists(), "GEMINI_CLI_HOME was ignored")


def the_step_sets_and_shows(tools):
    for script in STEPS:
        with Home(tools) as h:
            out = h.step(script, "csa_history_preview")
            expect("Claude Code: deletes conversations after 30 days" in out, f"{script}: the plan doesn't say it: {out}")
            expect(not (h.root / ".claude").exists(), f"{script}: the plan wrote a file")
            out = h.step(script, "setup_history_retention")
            expect("DONE Claude Code now keeps" in out and "DONE Gemini CLI now keeps" in out, f"{script}: {out}")
            expect(h.json(CLAUDE) == {"cleanupPeriodDays": 90}, f"{script}: not set")


def the_step_asks_before_raising(tools):
    for script in STEPS:
        for answer, more, claude, gemini in (("n\ny\n", {}, 7, "90d"), ("y\nn\n", {}, 90, "7d"), ("", {}, 7, "7d"),
                                             ("\n\n", {}, 7, "7d"), ("y\ny\n", {"NONINTERACTIVE": "true"}, 7, "7d"),
                                             ("", {"NONINTERACTIVE": "1"}, 7, "7d"), ("", {"NONINTERACTIVE": "true"}, 7, "7d")):
            with Home(tools) as h:
                h.write(CLAUDE, {"cleanupPeriodDays": 7})
                h.write(GEMINI, {"general": {"sessionRetention": {"maxAge": "7d"}}})
                out = h.step(script, "setup_history_retention", answer, **more)
                got = h.json(CLAUDE)["cleanupPeriodDays"], h.json(GEMINI)["general"]["sessionRetention"]["maxAge"]
                expect(got == (claude, gemini), f"{script}, answering {answer!r} {more}: {got}\n{out}")


def the_step_never_ends_the_run(tools):
    for script in STEPS:
        for more in ({"CURL_FAILS": "1"}, {"TEST_PYTHON": ""}, {"TEST_PYTHON": "/usr/bin/false"}):
            with Home(tools) as h:
                expect("couldn't be checked" in h.step(script, "csa_history_preview", **more), f"{script} {more}: the plan says nothing")
                out = h.step(script, "setup_history_retention", **more)
                expect("WARN Couldn't check" in out, f"{script} {more}: says nothing: {out}")
        with Home(tools) as h:
            h.write(CLAUDE, b"{")
            out = h.step(script, "setup_history_retention")
            expect("WARN Claude Code:" in out and "DONE Gemini CLI" in out, f"{script}: one bad file stopped the other: {out}")


CASES = [missing_values_are_set, everything_else_is_kept, a_link_stays_a_link, a_choice_is_never_overridden,
         a_shorter_choice_is_raised_only_when_asked, what_it_cannot_read_it_leaves, a_count_is_reported,
         one_bad_file_does_not_stop_the_other, the_file_stays_the_same_file, a_failed_write_puts_it_back,
         what_is_not_a_file_or_not_writable_is_left, a_new_file_never_replaces_one_made_meanwhile, rules_without_a_period_are_left, an_empty_gemini_file_is_left, what_an_organization_set_is_left,
         a_minimum_that_turns_deletion_off_is_left,
         only_what_is_installed, a_profile_folder_is_followed]
if BASH_STEPS:
    CASES += [the_step_sets_and_shows, the_step_asks_before_raising, the_step_never_ends_the_run]

# (file, what is there, what a mistake would put there)
BREAKS = [
    (TOOL, 'and (kind == "set" or raised)', "and True"),
    (TOOL, "if days < DAYS:", "if days != DAYS:"),
    (TOOL, "if hours(age) < DAYS * 24:", "if hours(age) < DAYS:"),
    (TOOL, 'os.environ.get("GEMINI_CLI_HOME") or ', ""),
    (TOOL, 'isinstance(v, str) and "$" in v', "False"),
    (TOOL, 'type(enabled) is not bool or ', ''),
    (TOOL, '        except Damaged as e:\n            kind, text = "problem", f"{e}"\n', ''),
    (TOOL, 'getattr(os, "O_NONBLOCK", 0)', '0'),
    (TOOL, 'if not stat.S_ISREG(os.fstat(fd).st_mode):', 'if False:'),
    (TOOL, 'mkstemp(prefix="csa-history-before-", suffix=".json")', 'mkstemp(prefix="csa-history-before-", suffix=".json", dir=os.path.dirname(self.path))'),
    (TOOL, "except (ValueError, ArithmeticError, RecursionError):", "except (ValueError, RecursionError):"),
    (TOOL, " + text[text.find(ALSO):] * (ALSO in text)", ""),
    (TOOL, "if Decimal(repr(value)) != Decimal(text):", "if False:"),
    (TOOL, '    json.dumps(data, ensure_ascii=False).encode("utf-8")', "    pass"),
    (TOOL, " or days != int(days)", ""),
    (TOOL, "object_pairs_hook=unique, ", ""),
    (TOOL, "else 2, ensure_ascii=False", "else 2, ensure_ascii=True"),
    (TOOL, 'if "\\r\\n" in old:', "if False:"),
    (TOOL, 'os.environ.get("CLAUDE_CONFIG_DIR") or ', ""),
    (TOOL, "isinstance(days, bool) or ", ""),
    (TOOL, 'if not (shutil.which("claude") or os.path.isdir(folder)):', "if False:"),
    ("macos-ai-tools.sh", 'if [[ -n "${NONINTERACTIVE-}" ]]; then\n      echo "  Left', 'if false; then\n      echo "  Left'),
    ("macos-update.sh", 'if [[ "$reply" == [Yy]* ]]; then', 'if [[ "${reply:-y}" == [Yy]* ]]; then'),
    ("macos-update.sh", 'read -r -p "Raise $client to 90 days? [y/N] " reply || reply=""', 'read -r -p "Raise $client to 90 days? [y/N] " reply'),
    ("macos-update.sh", 'out="$(csa_history_tool apply)" || rc=$?', 'out="$(csa_history_tool apply)"'),
    ("macos-ai-tools.sh", 'out="$(csa_history_tool plan)" || true', 'out="$(csa_history_tool apply)" || true'),
    (TOOL, 'if system.section(*names[:-1]):', 'if False:'),
    (TOOL, 'judge(s, {**defaults.section(*names[:-1]), **own}, names) != found', 'False'),
    (TOOL, 'if count is not MISSING and (count is None or count < 1):', 'if count is not MISSING and count < 1:'),
    (TOOL, '(hours(least) or 24)', '(hours(least) or 0)'),
    (TOOL, 'value = float(m[1]) if m else 0', 'value = float(m[1]) if m and len(m[1]) < 10 else 0'),
    (TOOL, 'value not in (None, False, 0, "")', 'value not in (None, False)'),
    (TOOL, '        if not hours(age):\n            return "ok"', '        if False:\n            return "ok"'),
    (TOOL, '                    fill(f, self.raw)\n', '                    pass\n'),
    (TOOL, 'kept, copy = copy, None', 'kept = copy'),
    (TOOL, '            if copy:\n                gone(copy)', '            if False:\n                gone(copy)'),
    (TOOL, 'os.link(temp, self.path)', 'os.replace(temp, self.path)'),
    (TOOL, '            if temp:\n                gone(temp)', '            if False:\n                gone(temp)'),
    (TOOL, '        if count is MISSING:\n', '        if True:\n'),
    (TOOL, '    if "maxAge" not in rule and ("enabled" in rule or count is not MISSING):', '    if False:'),
    (TOOL, '    if "maxAge" not in rule and ("enabled" in rule or count is not MISSING):', '    if "maxAge" not in rule and "enabled" in rule:'),
    (TOOL, '    if "maxAge" not in rule and ("enabled" in rule or count is not MISSING):', '    if "maxAge" not in rule and count is not MISSING:'),
    (TOOL, '    for empty in (f for f in (s, system, defaults) if f.raw is not None and not f.raw.strip()):', '    for empty in ():'),
]


def problems(tools) -> list:
    found = []
    for case in CASES:
        try:
            case(tools)
        except (Failed, OSError, KeyError, ValueError, subprocess.TimeoutExpired) as e:      # a file or line that isn't there
            found.append(f"{case.__name__}: {e}")
    return found


def main() -> int:
    tools = {name: (SCRIPTS / name).read_text(encoding="utf-8") for name in (TOOL, *STEPS)}
    windows = not (MODES and BASH_STEPS)
    if sys.argv[1:] != ["--self-test"]:
        found = problems(tools)
        for line in found:
            print(f"FAIL {line}")
        print(f"{len(CASES) - len(found)} of {len(CASES)} cases passed")
        if windows:
            print("not run on this host: the file-mode checks and the macOS step's 3 cases; "
                  "exiting 77 so they are not counted as a pass")
        return 1 if found else 77 if windows else 0
    # Some breaks are caught only by the checks a Windows host doesn't run, so a self-test there
    # would report a gap that is not one.
    if windows:
        print("self-test skipped on this host: some mistakes are caught only by checks it cannot run")
        return 77
    def caught(brk) -> str | None:
        name, old, new = brk
        if tools[name].count(old) != 1:
            return f"FAIL {name}: {tools[name].count(old)} places hold {old!r}"
        if name.endswith(".py"):
            try:
                compile(tools[name].replace(old, new), name, "exec")
            except SyntaxError:  # every case would fail for that alone, and prove nothing
                return f"FAIL {name}: {old!r} becoming {new!r} is not Python"
        if not problems({**tools, name: tools[name].replace(old, new)}):
            return f"FAIL {name}: no case notices {old!r} becoming {new!r}"
        return None

    # Four at a time: each break runs every case in folders of its own.
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        misses = [line for line in pool.map(caught, BREAKS) if line]
    for line in misses:
        print(line)
    missed = len(misses)
    print(f"self-test: {len(BREAKS) - missed} of {len(BREAKS)} mistakes caught")
    return 1 if missed else 0


if __name__ == "__main__":
    sys.exit(main())
