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
GEMINI_RULES = (0, 68, 0)     # the Gemini CLI whose rules gemini() follows; older ones had other defaults
HOURS = {"h": 1, "d": 24, "w": 24 * 7, "m": 24 * 30}     # Gemini CLI's own units; m is a month


ALSO = ". It also keeps only"


class Unusable(Exception):
    """The settings file is not one to edit."""


class Damaged(Unusable):
    """Writing failed, and so did putting back what the file held."""


BINARY = getattr(os, "O_BINARY", 0)


def open_regular(path: str, flags: int, mode: int = 0o600) -> int:
    """Open without waiting, then make sure it is an ordinary file: a FIFO put in its place, even after
    a first look, would otherwise hold the whole run."""
    fd = os.open(path, flags | BINARY | getattr(os, "O_NONBLOCK", 0), mode)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise Unusable(f"{tilde(path)} is not an ordinary file")
        if os.name != "nt":
            os.set_blocking(fd, True)
    except BaseException:
        os.close(fd)
        raise
    return fd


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


class Settings:
    """One settings.json. `raw` is None when there is no file."""

    def __init__(self, path: str):
        self.shown = tilde(path)
        self.path = path        # written in place, so a link into a dotfiles folder stays a link
        self.raw, self.data = None, {}
        try:
            with os.fdopen(open_regular(self.path, os.O_RDONLY), "rb") as f:
                self.raw = f.read()
        except FileNotFoundError:
            if os.path.islink(path):
                raise Unusable(f"{self.shown} is a link to a file that is not there")
            return
        except OSError as e:
            raise Unusable(f"{self.shown} can't be read ({e.strerror})")
        if self.raw.startswith(b"\xef\xbb\xbf"):
            raise Unusable(f"{self.shown} starts with a byte-order mark, which not every client can read")
        try:
            text = self.raw.decode("utf-8")
            self.data = parse(text) if text.strip() else {}
        except (ValueError, ArithmeticError, RecursionError):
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
        old = (self.raw or b"").decode("utf-8")
        indent = re.search(r"^[ \t]+(?=\")", old, re.M)
        text = json.dumps(self.data, indent=indent.group(0) if indent else 2, ensure_ascii=False)
        if not old.strip() or old.endswith("\n"):
            text += "\n"
        if parse(text) != self.data:
            raise Unusable(f"{self.shown} would not come through unchanged")
        if "\r\n" in old:
            text = text.replace("\n", "\r\n")
        self.write(text.encode("utf-8"))

    def write(self, new: bytes) -> None:
        """Into the file that is there, so that it stays the same file: its owner, permissions and links
        are nobody's to change here. A copy of what it held goes to this user's own temporary folder
        first. If writing fails partway, that is put back, and if putting it back fails too, the
        copy is kept and named."""
        if self.raw is None:
            self.make(new)
            return
        try:
            f = os.fdopen(open_regular(self.path, os.O_RDWR), "r+b", buffering=0)
        except OSError as e:
            raise Unusable(f"{self.shown} can't be written ({e.strerror})")
        copy = None
        try:
            if f.read() != self.raw:
                raise Unusable(f"{self.shown} changed while this ran, so run it again")
            copy = self.keep()
            try:
                fill(f, new)
            except OSError as e:
                try:
                    fill(f, self.raw)
                except OSError:
                    kept, copy = copy, None
                    raise Damaged(f"{self.shown} could not be written ({e.strerror}), nor put back, and may be "
                                  f"damaged. What it held is in {kept}: copy it back before restarting") from e
                raise Unusable(f"{self.shown} can't be written ({e.strerror})")
        except OSError as e:
            raise Unusable(f"{self.shown} can't be read again ({e.strerror})")
        finally:
            try:
                f.close()
            except OSError:  # what was written is on the disk already: fill() ends in fsync
                pass
            if copy:
                gone(copy)

    def keep(self) -> str:
        """A copy of what the file holds, in this user's own temporary folder, mode 600."""
        try:
            handle, copy = tempfile.mkstemp(prefix="csa-history-before-", suffix=".json")
        except OSError as e:
            raise Unusable(f"a copy of {self.shown} can't be kept first ({e.strerror})")
        try:
            with os.fdopen(handle, "wb") as kept:
                kept.write(self.raw)
                kept.flush()
                os.fsync(kept.fileno())
        except OSError as e:
            gone(copy)
            raise Unusable(f"a copy of {self.shown} can't be kept first ({e.strerror})")
        return copy

    def make(self, new: bytes) -> None:
        """Written whole under another name, then linked into place, which never replaces a file that
        appeared meanwhile. Until the link, the settings file is not touched."""
        temp = None
        try:
            os.makedirs(os.path.dirname(self.path), mode=0o700, exist_ok=True)
            handle, temp = tempfile.mkstemp(prefix=".csa-history-new-", dir=os.path.dirname(self.path))
            with os.fdopen(handle, "wb") as f:
                f.write(new)
                f.flush()
                os.fsync(f.fileno())
            os.link(temp, self.path)
        except FileExistsError:
            raise Unusable(f"{self.shown} was made by something else while this ran, so run it again")
        except OSError as e:
            raise Unusable(f"{self.shown} can't be made ({e.strerror})")
        finally:
            if temp:
                gone(temp)


def gone(path: str) -> None:
    try:
        os.unlink(path)
    except OSError:
        pass


def fill(f, content: bytes) -> None:
    """Make `content` all that the open file holds."""
    f.seek(0)
    rest = memoryview(content)
    while rest:
        rest = rest[f.write(rest):]
    f.truncate(len(content))
    os.fsync(f.fileno())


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
        return "short", f"set to delete conversations after {int(days)} days, in {s.shown}", (s, names, DAYS)
    return "ok", f"keeps conversations for {int(days)} days", None


def hours(period):
    """A period such as 90d in hours, read as Gemini CLI reads it (parseInt, so a float, and infinite
    past about 309 digits), or None when Gemini CLI can't read it. Never 0."""
    m = re.fullmatch(r"([0-9]+)([hdwm])", period) if isinstance(period, str) else None
    value = float(m[1]) if m else 0
    return value * HOURS[m[2]] if value else None


MISSING = object()


def truthy(value) -> bool:
    """As JavaScript sees it, for the values JSON can hold."""
    return value is not MISSING and value not in (None, False, 0, "")


def gemini_system_files():
    """What an organization can set for everybody. The user's own file outranks the second one."""
    folder = {"darwin": "/Library/Application Support/GeminiCli",
              "win32": r"C:\ProgramData\gemini-cli"}.get(sys.platform, "/etc/gemini-cli")
    settings = os.environ.get("GEMINI_CLI_SYSTEM_SETTINGS_PATH") or os.path.join(folder, "settings.json")
    return settings, (os.environ.get("GEMINI_CLI_SYSTEM_DEFAULTS_PATH")
                      or os.path.join(os.path.dirname(settings), "system-defaults.json"))


def gemini_version():
    """The installed Gemini CLI's version, from its own package.json, or None when it can't be found."""
    found = shutil.which("gemini")
    if not found:
        return None
    real, near = os.path.realpath(found), os.path.dirname(found)
    package = os.path.join("node_modules", "@google", "gemini-cli", "package.json")
    places = [os.path.join(near, package), os.path.join(near, "..", "lib", package),       # npm: Windows, then POSIX
              os.path.join(os.path.dirname(os.path.dirname(real)), "libexec", "lib", package)]  # Homebrew
    up = os.path.dirname(real)
    for _ in range(3):                                                       # the script inside the package
        places.append(os.path.join(up, "package.json"))
        up = os.path.dirname(up)
    for place in places:
        try:
            with open(place, encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(data, dict) and data.get("name") == "@google/gemini-cli":
            m = re.match(r"([0-9]+)\.([0-9]+)\.([0-9]+)", str(data.get("version", "")))
            return tuple(int(n) for n in m.groups()) if m else None
    return None


def gemini():
    path = os.path.join(os.environ.get("GEMINI_CLI_HOME") or os.path.expanduser("~"), ".gemini", "settings.json")
    if not (shutil.which("gemini") or os.path.exists(path)):
        return None
    rules = ".".join(map(str, GEMINI_RULES))
    version = gemini_version()
    if version is None:
        return "note", f"its version can't be found, so how it deletes conversations can't be judged here. Left alone", None
    if version < GEMINI_RULES:
        # Older versions had other defaults: deletion off, or no period, where writing one turns it on.
        return "note", (f"is version {'.'.join(map(str, version))}, older than {rules}, whose rules this follows. "
                        "Left alone: update it, then run this again"), None
    names = ("general", "sessionRetention", "maxAge")
    system, defaults = (Settings(p) for p in gemini_system_files())
    s = Settings(path)
    own = s.section(*names[:-1])
    if system.section(*names[:-1]):
        return "note", (f"how long conversations are kept is set in {system.shown}, which outranks yours when "
                        "Gemini CLI reads it. Left alone"), None
    # Gemini CLI skips system-defaults.json unless its owner and permissions pass a check of its own,
    # so the person's settings are judged both ways, and changed only when both agree (#203).
    found = judge(s, own, names)
    if defaults.section(*names[:-1]) and judge(s, {**defaults.section(*names[:-1]), **own}, names) != found:
        return "note", f"how long conversations are kept depends on {defaults.shown}, which Gemini CLI may or may not read. Left alone", None
    return found


def judge(s, rule, names):
    """What Gemini CLI 0.68.0 does with this rule (validateRetentionConfig), and what to do about it."""
    if any(isinstance(v, str) and "$" in v for v in rule.values()):
        return "note", f"general.sessionRetention in {s.shown} uses a variable, so it can't be judged here. Left alone", None
    enabled, age, count = rule.get("enabled", True), rule.get("maxAge", "30d"), rule.get("maxCount", MISSING)
    if type(enabled) is not bool or not (count in (MISSING, None) or type(count) in (int, float)):
        return "note", f"general.sessionRetention in {s.shown} holds a value this can't judge. Left alone", None
    # Gemini CLI deletes nothing at all when deletion is off, it can't read the period, the period is
    # shorter than minRetention (a day, if that is missing or unreadable), the count is below 1 (null
    # included), or there is neither a period nor a count.
    off = "keeps every conversation"
    if not enabled:
        return "ok", f"{off} (automatic deletion is off)", None
    if truthy(age):
        if not hours(age):
            return "ok", f"{off}: Gemini CLI can't read its period, {age!r}, which turns deletion off", None
        least = rule.get("minRetention")
        if hours(age) < (hours(least) or 24):
            return "ok", f"{off}: its {age} period is shorter than the {least or '1d'} minimum, which turns deletion off", None
    if count is not MISSING and (count is None or count < 1):
        return "ok", f"{off} (a maxCount below 1 turns deletion off)", None
    if not truthy(age):
        if count is MISSING:
            return "ok", f"{off} (with neither a period nor a count, deletion is off)", None
        # A period would add a second way to delete, where only the count deletes now.
        return "note", f"deletes by count only, keeping the newest {count}. Left alone", None
    also = f"{ALSO} the newest {count}, which can delete sooner" if count is not MISSING else ""
    if "maxAge" not in rule:
        # maxAge alone: Gemini CLI merges it with its own defaults. `enabled` is never written, because
        # in older versions deletion was off by default, and writing it would turn it on (#203).
        return "set", f"deletes conversations after 30 days unless told otherwise; {s.shown} gets {DAYS} days{also}", (s, names, f"{DAYS}d")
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
        except Damaged as e:
            kind, text = "problem", f"{e}"
        except Unusable as e:
            kind, text = "problem", f"{e}. Nothing was changed"
        except Exception as e:                     # one client's surprise is not the next one's
            kind, text = "problem", f"couldn't be checked ({type(e).__name__})"
        failed = failed or kind == "problem"
        print(f"{kind}\t{title}\t{text}")
    return 1 if failed else 0


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.exit(main(sys.argv[1:]))
