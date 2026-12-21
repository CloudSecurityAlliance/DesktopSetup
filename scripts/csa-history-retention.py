#!/usr/bin/env python3
"""Keep AI agents' conversation history for at least 90 days (#203).

The installers on macOS and Windows fetch and run this file, so both do the same thing.

    csa-history-retention.py plan                  say what each installed client keeps; change nothing
    csa-history-retention.py apply                 set 90 days where nothing is set
    csa-history-retention.py apply --raise NAME    raise a shorter period too, for claude or gemini

A value somebody chose is never changed without --raise, and never made shorter. That includes one an
organization set for everybody on the computer. A settings file that can't be read as plain JSON
(Gemini CLI allows comments), or can't be written back exactly, is left alone, and said.

Each output line is KIND, a tab, the client, a tab, and a sentence. KIND is `set` (nothing is set, so
apply sets it), `short` (somebody chose less than 90 days), `done`, `ok`, `note`, or `problem`.
Exit 0, or 1 when there was a problem.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import stat
import sys
import tempfile
from decimal import Decimal

DAYS = 90
HOURS = {"h": 1, "d": 24, "w": 24 * 7, "m": 24 * 30}     # Gemini CLI's own units; m is a month


ALSO = ". It also keeps only"


class Unusable(Exception):
    """The settings file is not one to edit."""


def tilde(path: str) -> str:
    home = os.path.expanduser("~")
    return "~" + path[len(home):] if path.startswith(home + os.sep) else path


def unique(pairs):
    keys = [k for k, _ in pairs]
    if len(keys) != len(set(keys)):
        raise ValueError("a key is there twice")
    return dict(pairs)


def constant(name):
    raise ValueError(f"{name} is not JSON")


def number(text):
    value = float(text)
    if Decimal(repr(value)) != Decimal(text):         # 1e400, or more digits than a float holds
        raise ValueError(f"{text} can't be written back exactly")
    return value


def parse(text: str):
    data = json.loads(text, object_pairs_hook=unique, parse_constant=constant, parse_float=number)
    json.dumps(data, ensure_ascii=False).encode("utf-8")      # half a character can't be written
    if not isinstance(data, dict):
        raise ValueError("it is not a JSON object")
    return data


def replace(new: str, old: str) -> None:
    """Put `new` in the place of `old`. On Windows os.replace would leave the folder's permissions on
    the file and lose the file's own; ReplaceFileW keeps them."""
    if os.name != "nt" or not os.path.exists(old):
        os.replace(new, old)
        return
    import ctypes
    swap = ctypes.WinDLL("kernel32", use_last_error=True).ReplaceFileW
    swap.argtypes = [ctypes.c_wchar_p] * 3 + [ctypes.c_uint32, ctypes.c_void_p, ctypes.c_void_p]
    swap.restype = ctypes.c_int
    if not swap(old, new, None, 0, None, None):
        raise ctypes.WinError(ctypes.get_last_error())


class Settings:
    """One settings.json. `raw` is None when there is no file."""

    def __init__(self, path: str):
        self.shown = tilde(path)
        self.path = os.path.realpath(path)        # a link into a dotfiles folder stays a link
        self.raw, self.data = None, {}
        try:
            with open(self.path, "rb") as f:
                self.raw = f.read()
        except FileNotFoundError:
            if os.path.islink(path):
                raise Unusable(f"{self.shown} is a link to a file that is not there")
            return
        except OSError as e:
            raise Unusable(f"{self.shown} can't be read ({e.strerror})")
        try:
            text = self.raw.decode("utf-8-sig")
            self.data = parse(text) if text.strip() else {}
        except (ValueError, RecursionError):
            raise Unusable(f"{self.shown} is not plain JSON, or holds something that can't be written back exactly")

    def section(self, *names: str) -> dict:
        here = self.data
        for name in names:
            here = here.get(name, {})
            if not isinstance(here, dict):
                raise Unusable(f"{'.'.join(names)} in {self.shown} is not a group of settings")
        return here

    def put(self, names: tuple, value) -> None:
        """Set one value and write the file, or change nothing. Everything else keeps its place."""
        here = self.data
        for name in names[:-1]:
            here = here.setdefault(name, {})
        here[names[-1]] = value
        old = (self.raw or b"").decode("utf-8-sig")
        indent = re.search(r"^[ \t]+(?=\")", old, re.M)
        text = json.dumps(self.data, indent=indent.group(0) if indent else 2, ensure_ascii=False)
        if not old.strip() or old.endswith("\n"):
            text += "\n"
        if parse(text) != self.data:
            raise Unusable(f"{self.shown} would not come through unchanged")
        if "\r\n" in old:
            text = text.replace("\n", "\r\n")
        new = text.encode("utf-8")
        if (self.raw or b"").startswith(b"\xef\xbb\xbf"):
            new = b"\xef\xbb\xbf" + new
        folder, temp = os.path.dirname(self.path), None
        try:
            os.makedirs(folder, mode=0o700, exist_ok=True)
            handle, temp = tempfile.mkstemp(prefix=".csa-history-", dir=folder)      # mode 600
            with os.fdopen(handle, "wb") as f:
                f.write(new)
                f.flush()
                os.fsync(f.fileno())
            if self.raw is not None:
                old_file = os.stat(self.path)
                if old_file.st_nlink > 1:
                    raise Unusable(f"{self.shown} is hard-linked to another file, and changing it here would part them")
                os.chmod(temp, stat.S_IMODE(old_file.st_mode))
            if self.now() != self.raw:
                raise Unusable(f"{self.shown} changed while this ran, so run it again")
            replace(temp, self.path)
            temp = None
        except OSError as e:
            raise Unusable(f"{self.shown} can't be written ({e.strerror})")
        finally:
            if temp:
                os.unlink(temp)

    def now(self):
        try:
            with open(self.path, "rb") as f:
                return f.read()
        except FileNotFoundError:
            return None


# Each client below: (kind, sentence, what to write or None).

def claude():
    folder = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    if not (shutil.which("claude") or os.path.isdir(folder)):
        return None
    s = Settings(os.path.join(folder, "settings.json"))
    names = ("cleanupPeriodDays",)
    if names[0] not in s.data:
        return "set", f"deletes conversations after 30 days unless told otherwise; {s.shown} gets {DAYS} days", (s, names, DAYS)
    days = s.data[names[0]]
    if isinstance(days, bool) or not isinstance(days, (int, float)) or days < 1 or days != int(days):
        return "problem", f"cleanupPeriodDays in {s.shown} is not a whole number of days, 1 or more", None
    if days < DAYS:
        return "short", f"set to delete conversations after {days:g} days, in {s.shown}", (s, names, DAYS)
    return "ok", f"keeps conversations for {days:g} days", None


def hours(period):
    """A Gemini CLI period such as 90d in hours, or None when it isn't one."""
    m = re.fullmatch(r"([0-9]+)([hdwm])", period) if isinstance(period, str) else None
    return int(m[1]) * HOURS[m[2]] if m and int(m[1]) else None


def gemini_system_files():
    """What an organization can set for everybody. The user's own file outranks the second one."""
    folder = {"darwin": "/Library/Application Support/GeminiCli",
              "win32": r"C:\ProgramData\gemini-cli"}.get(sys.platform, "/etc/gemini-cli")
    settings = os.environ.get("GEMINI_CLI_SYSTEM_SETTINGS_PATH") or os.path.join(folder, "settings.json")
    return settings, (os.environ.get("GEMINI_CLI_SYSTEM_DEFAULTS_PATH")
                      or os.path.join(os.path.dirname(settings), "system-defaults.json"))


def gemini():
    path = os.path.join(os.environ.get("GEMINI_CLI_HOME") or os.path.expanduser("~"), ".gemini", "settings.json")
    if not (shutil.which("gemini") or os.path.exists(path)):
        return None
    names = ("general", "sessionRetention", "maxAge")
    for system in gemini_system_files():
        if Settings(system).section(*names[:-1]):
            return "note", f"how long conversations are kept is set for this whole computer, in {system}. Left alone", None
    s = Settings(path)
    rule = s.section(*names[:-1])
    if rule.get("enabled") is False:
        return "ok", "keeps every conversation (automatic deletion is off)", None
    count = rule.get("maxCount")
    also = f"{ALSO} the newest {count}, which can delete sooner" if count is not None else ""
    age = rule.get("maxAge", "30d")
    if hours(rule.get("minRetention")) and hours(age) and hours(rule["minRetention"]) > hours(age):
        # Gemini CLI finds the two at odds, and then deletes nothing at all.
        return "ok", f"keeps every conversation: its minRetention is longer than its {age} period, which turns deletion off", None
    if "maxAge" not in rule:
        # The whole rule, when there is none: Gemini CLI reads `enabled` from the same place.
        what = (s, names, f"{DAYS}d") if rule else (s, names[:-1], {"enabled": True, "maxAge": f"{DAYS}d"})
        return "set", f"deletes conversations after 30 days unless told otherwise; {s.shown} gets {DAYS} days{also}", what
    if not hours(age):
        return "problem", f"general.sessionRetention.maxAge in {s.shown} is not a period such as {DAYS}d", None
    if hours(age) < DAYS * 24:
        return "short", f"set to delete conversations after {age}, in {s.shown}{also}", (s, names, f"{DAYS}d")
    return "note" if also else "ok", f"keeps conversations for {age}{also}", None


def codex():
    if not shutil.which("codex"):
        return None
    return "ok", "has no setting for this, and is not known to delete sessions by age", None


def antigravity():
    if not shutil.which("agy"):
        return None
    return "note", f"has no setting for this. It is reported to keep only the 500 newest conversations, so {DAYS} days can't be promised", None


CLIENTS = (("claude", "Claude Code", claude), ("gemini", "Gemini CLI", gemini),
           ("codex", "Codex", codex), ("agy", "Antigravity CLI", antigravity))


def main(argv: list) -> int:
    raised = argv[2] if len(argv) == 3 and argv[:2] == ["apply", "--raise"] else None
    if argv not in (["plan"], ["apply"]) and raised not in ("claude", "gemini"):
        print(__doc__, file=sys.stderr)
        return 2
    failed = False
    for name, title, look in CLIENTS:
        if raised and name != raised:
            continue
        try:
            found = look()
            if found is None:
                continue
            kind, text, change = found
            if change and argv[0] == "apply" and (kind == "set" or raised):
                settings, names, value = change
                settings.put(names, value)
                kind, text = "done", f"now keeps conversations for {DAYS} days ({settings.shown})" + text[text.find(ALSO):] * (ALSO in text)
        except Unusable as e:
            kind, text = "problem", f"{e}. Nothing was changed"
        failed = failed or kind == "problem"
        print(f"{kind}\t{title}\t{text}")
    return 1 if failed else 0


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.exit(main(sys.argv[1:]))
