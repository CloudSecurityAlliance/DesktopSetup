#!/usr/bin/env python3
"""A step that both platforms run says the same thing on both (#111).

check-parity.py proves that a step exists on macOS and on Windows. It can't see that the two copies
tell people different things, and twice they did, with CI green: macOS took nine lines out of the
ai-tools summary and Windows kept printing them, and Windows never said that Git has no name and email
set. This compares the words.

For every pair of steps in check-parity.py's EQUIV, each phrase one platform prints must be somewhere
in the other platform's copy of that step. A phrase is what is left of a printed string between its
variables, split at `: `, `; `, `. `, `, ` and ` (`, from the strings a print call is given. Case and
punctuation don't count, so a dash between words may be `—` in bash and `--` in PowerShell, but a dash
inside a word does, so `--global` is not `global`. The other side is searched whole, so it may build the
same sentence from other pieces, or keep it in a variable: a message moved into a variable it never
prints still counts as said.

A real difference is declared, with its reason:
  * ONE_SIDED: this phrase, in this step, belongs to one platform.
  * DIFFERENT: the whole step says different things, because it does different things.
A declaration that no longer matches a difference is reported, so neither list can go stale. A new step
is compared from the start.

What it can't see: a phrase that a step gets from another function it calls (the to-do list's own
wording, for one), whether a phrase is printed under the same condition on both sides, and a phrase of
three letters or fewer. What it can't read, it reports rather than skips: a shared step whose body it
can't find, and printed text in a heredoc or a here-string. A command continued on the next line is read as one line.

    python3 tools/check-same-words.py [--self-test] [--rev <git-rev>]

`--self-test` (ADR-005) breaks the rule on purpose. Validated with `--rev e12559a~1`, the commit before
Windows got macOS's shorter summary: it names the lines #111 found by hand.
"""
from __future__ import annotations

import importlib.util
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAC, WIN = "macOS", "Windows"

PACKAGES = "Homebrew and winget install, detect and explain things differently"
DIFFERENT = {
    "check_running_tools": "Windows says it will stop and ask if a server has to be reinstalled, since a running client holds its files open; macOS asks for a restart afterwards",
    "preflight": "the plan names each platform's own package managers; check-plan-covers-steps.py checks the rows of all eight scripts' plans",
    "install_node": PACKAGES,
    "install_uv": PACKAGES,
    "install_python": "Windows also has to reject Microsoft Store stubs and fall back to winget",
    "install_doc_toolchain": PACKAGES,
    "install_doc_python_deps": "Windows has no ~/.default_venv (#183)",
    "install_git": PACKAGES,
    "install_gh": PACKAGES,
    "install_1password": PACKAGES,
    "install_1password_cli": PACKAGES,
    "install_claude_desktop": "Windows downloads Anthropic's installer; macOS uses a cask",
    "install_chatgpt": "Windows installs from the Microsoft Store; macOS uses a cask",
    "install_gemini_desktop": "macOS needs Apple silicon, and has another app called Gemini to avoid",
    "install_copilot_desktop": "macOS moves the Homebrew copy to Microsoft's own; Windows installs Microsoft's machine-wide MSI with winget",
    "install_claude": "each platform puts ~/.local/bin on PATH its own way (~/.zprofile and ~/.zshrc; the user PATH)",
    "update_brew": PACKAGES,
    "update_npm": "macOS judges each outdated global package and updates those npm owns; Windows runs npm update -g",
    "update_pip": "macOS leaves the pinned packages to the Default venv step",
}

# Reasons used more than once below.
RELOAD = "macOS says how to reload the shell, since an install can change its PATH; Windows refreshes PATH in place"
VERSIONS = "macOS builds this from CSA_DEV_TOOLS; Windows writes it out (#73)"
RESTORE = "how to put a version back, with each platform's own commands"
BREW = "Homebrew is macOS's own package manager"
COMMAND = "each platform's own command"
BANNER = ("important", "to use the newly installed tools", "either", "open a new terminal window or tab",
          "reload your current session")
# (the macOS script, or * for every one; the step; the platform that says it) -> {phrase: reason}
ONE_SIDED: dict[tuple[str, str, str], dict[str, str]] = {
    ("*", "install_plugins", MAC): {
        "update plugin marketplace repo": "names the script's function plugin_marketplace_repo; Windows names its variable $PluginMarketplaceRepos"},
    ("*", "install_plugins", WIN): {
        "update pluginmarketplacerepos": "names the script's variable $PluginMarketplaceRepos; macOS names its function plugin_marketplace_repo"},
    ("*", "setup_csa_internal_tools", MAC): {
        "see above": "Windows prints the error on the same line instead"},
    ("*", "summary", MAC): {"homebrew": BREW},
    ("macos-ai-tools.sh", "summary", MAC): {
        "standard build": "Windows doesn't look for a free-threaded Python",
        "macos-update sh": COMMAND,
        "see the warnings above": "Windows leaves the row out when it finds no Python",
        "your shell configuration has been updated": RELOAD, "source / zprofile": RELOAD,
        "homebrew s line is in": RELOAD, "source that file too": RELOAD, "or open a new terminal": RELOAD,
        **dict.fromkeys(BANNER, RELOAD)},
    ("macos-ai-tools.sh", "summary", WIN): {
        "windows-update ps1": COMMAND,
        "open a new terminal window for claude code no flicker to take effect in future sessions":
            "on macOS the banner about reloading the shell covers it"},
    ("macos-work-tools.sh", "select_profile", WIN): {"wrangler": VERSIONS},
    ("macos-work-tools.sh", "summary", MAC): {
        "your shell configuration has been updated": RELOAD, "source / zprofile": RELOAD,
        "homebrew s line is in": RELOAD, "not / zprofile": RELOAD, "source that file instead": RELOAD,
        "or open a new terminal": RELOAD,
        # The command's quotes split it in two: before and after the header's.
        "s curl -fssl -h cache-control": COMMAND,
        "no-cache https //raw githubusercontent com/cloudsecurityalliance/desktopsetup/head/scripts/"
        "macos-ai-tools sh bash -c s": COMMAND,
        **dict.fromkeys(BANNER, RELOAD)},
    ("macos-work-tools.sh", "summary", WIN): {
        "vs code": VERSIONS, "aws cli": VERSIONS, "wrangler": VERSIONS,
        "irm https //raw githubusercontent com/cloudsecurityalliance/desktopsetup/head/scripts/"
        "windows-ai-tools ps1 -headers cache-control no-cache iex": COMMAND},
    ("macos-update.sh", "sync_plugin_marketplaces", MAC): dict.fromkeys(
        ("refreshing plugin marketplaces", "marketplace update failed", "continuing"),
        "windows-update.ps1 does the refresh, in the same words, in Main"),
    ("macos-update.sh", "summary", MAC): {
        "brew install formula version": RESTORE, "python3 -m pip install -r": RESTORE},
    ("macos-update.sh", "summary", WIN): {
        "winget install --id package --version version": RESTORE, "python -m pip install -r": RESTORE},
}


def load_parity():
    spec = importlib.util.spec_from_file_location("check_parity", ROOT / "tools" / "check-parity.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


PARITY = load_parity()
PRINTS = {
    MAC: re.compile(r"(?:^|[;&|{]|\b(?:then|else|do|if|elif)\b|\))\s*!?\s*"
                    r"(?:echo|info|success|warn|error|abort|printf|summary_line|csa_todo_add|csa_internal_todo|confirm|read)\b"),
    WIN: re.compile(r"\b(?:Write-(?:Host|Info|Success|Warn|Err)|Add-CsaTodo|Add-CsaInternalTodo|Confirm-Step|Read-Host|Abort)\b"),
}
STRING = re.compile(r'"((?:[^"\\`]|\\.|`.)*)"|\'([^\']*)\'')
VARIABLE = re.compile(r"\{\d+(?::[^}]*)?\}|\$\{[^}]*\}|\$\w+(?::\w+)?(?:\.\w+)*|%-?[0-9]*[sd]|\\n|`n|\\033\[[0-9;]*m|\s--?\s|[—║╔╗╚╝═]")
BREAK = re.compile(r"[:;.,]\s|\s\(|[:;.,)]*$")


def words(text: str) -> str:
    return " ".join(w for w in re.sub(r"[^a-z0-9/-]+", " ", text.lower()).split() if w.strip("-"))


def without_calls(line: str) -> str:
    """The line with every `$( ... )` blanked, nested ones too: quotes in there end no string."""
    out, i = [], 0
    while i < len(line):
        if line.startswith("$(", i) and (i == 0 or line[i - 1] not in "\\`"):
            depth, i = 1, i + 2
            while i < len(line) and depth:
                depth += {"(": 1, ")": -1}.get(line[i], 0)
                i += 1
            out.append("$_ ")
        else:
            out.append(line[i])
            i += 1
    return "".join(out)


class Unreadable(Exception):
    """A step this check can't read, so it can't say the two agree."""


def head(text: str, step: str, side: str) -> re.Match[str] | None:
    pattern = (rf"^{re.escape(step)}\(\)\s*\{{(.*)$" if side == MAC else rf"^function {re.escape(step)}\s*(?:\(\s*\))?\s*\{{(.*)$")
    return re.search(pattern, text, re.M | (0 if side == MAC else re.I))


def body(text: str, step: str, side: str) -> list[str] | None:
    """The step's lines, comments left out: [] when it isn't defined or holds nothing, None when it
    can't be read."""
    m = head(text, step, side)
    if not m:
        return []
    if m.group(1).strip():                              # all on one line: name() { ...; }
        line = m.group(1).rstrip()
        return [line[:-1]] if line.endswith("}") else None
    end = re.compile(r"^\}", re.M).search(text, m.end())
    if not end:
        return None
    return [l for l in text[m.end() + 1:end.start()].splitlines() if not l.lstrip().startswith("#")]


# Text a print call takes from the lines below it: a heredoc in bash, a here-string in PowerShell.
HIDDEN = {
    MAC: re.compile(r"(?<!<)<<(?!<)-?\s*['\"]?[A-Za-z_]\w*"),
    WIN: re.compile(r"@[\"']\s*$"),
}
CONTINUED = {MAC: "\\", WIN: "`"}


def joined(lines: list[str], side: str) -> list[str]:
    """A command continued on the next line, read as the one line the shell reads."""
    out, held = [], ""
    for line in lines:
        if line.rstrip().endswith(CONTINUED[side]):
            held += line.rstrip()[:-1] + " "
        else:
            out.append(held + line)
            held = ""
    return out + [held] if held else out


# A comment after the code, found outside quoted strings.
COMMENT = re.compile(r'("(?:[^"\\`]|\\.|`.)*"|\'[^\']*\')|(?:^|\s)#.*$')
# Output sent to a file: > or >> to anything but another stream or the terminal; PowerShell's own cmdlets.
TO_FILE = {
    MAC: re.compile(r"(?<![\d&>])>{1,2}\s*(?!&)(?!/dev/(?:stderr|stdout|tty)\b)\S"),
    WIN: re.compile(r"(?<![\d&>])>{1,2}\s*(?!&)\S|\|\s*(?:Out-File|Add-Content|Set-Content)\b", re.I),
}


def to_files(lines: list[str], side: str) -> set[int]:
    """The lines of a { ... } group whose output goes to a file, by index."""
    hidden, opened = set(), []
    for i, line in enumerate(lines):
        code = COMMENT.sub(lambda m: m.group(1) or "", line).strip()
        if code.endswith("{"):
            opened.append(i)
        elif code.startswith("}") and opened:
            start = opened.pop()
            if TO_FILE[side].search(STRING.sub('""', code[1:])):
                hidden.update(range(start, i + 1))
    return hidden


def shown(lines: list[str], side: str) -> list[tuple[str, re.Match[str] | None]]:
    """Each line as the shell reads it, without comments or what is written to a file, with its print
    call if it has one. A heredoc written to a file is skipped; one that is printed can't be read."""
    lines = joined(lines, side)
    to_file = to_files(lines, side)
    out, ends = [], None
    for i, line in enumerate(lines):
        if ends is not None:                    # inside a heredoc written to a file
            ends = None if line.strip() == ends else ends
            continue
        line = COMMENT.sub(lambda m: m.group(1) or "", line)
        if i in to_file:
            continue
        code = STRING.sub('""', line)
        if HIDDEN[side].search(line):
            word = re.search(r"<<-?\s*['\"]?([A-Za-z_]\w*)", line) if side == MAC else None
            if not (word and TO_FILE[side].search(code)):
                raise Unreadable(line.strip())
            ends = word.group(1)
            continue
        line = without_calls(line)              # a print inside $( ... ) is not this step's
        for command in commands(line):
            said = PRINTS[side].search(command)
            if said and TO_FILE[side].search(STRING.sub('""', command[said.start():])):
                continue                        # the print itself goes to a file, not to the user
            out.append((command, said))
    return out


def commands(line: str) -> list[str]:
    """The commands on a line, split at ;, && and || outside quoted strings."""
    masked = STRING.sub(lambda m: "x" * len(m.group(0)), line)
    out, start = [], 0
    for m in re.finditer(r";|&&|\|\|", masked):
        out.append(line[start:m.start()])
        start = m.end()
    return out + [line[start:]]


def phrases(lines: list[str], side: str) -> list[str]:
    out: dict[str, None] = {}
    for line, said in shown(lines, side):
        if not said:
            continue
        printed = line[said.start():]
        if side == WIN:                         # -ForegroundColor "Cyan" sets how it looks, not what it says
            printed = re.sub(r"""("(?:[^"`]|`.)*"|'[^']*')|\s-(?:ForegroundColor|BackgroundColor|Separator)\s+(?:"[^"]*"|'[^']*'|\S+)""",
                             lambda m: m.group(1) or " ", printed)
        if side == MAC:
            printed = re.sub(r"\$\{\w+:?[-=+]([^{}]*)\}", r" \1 ", printed)   # ${x:-text}, ${x:+text}
        for double, single in STRING.findall(printed):
            text = (double or single).replace('\\"', '"').replace('`"', '"')
            text = text.replace("`$" if side == WIN else "\\$", "")   # an escaped $Name prints the name itself
            for part in VARIABLE.split(text):
                for piece in BREAK.split(part):
                    phrase = words(piece)
                    if len(phrase) > 3:
                        out[phrase] = None
    return list(out)


def compare(mac: list[str], win: list[str]) -> list[tuple[str, str]]:
    """(the platform that says it, the phrase) for everything the other one doesn't say."""
    found = []
    for side, ours, theirs, other in ((MAC, mac, win, WIN), (WIN, win, mac, MAC)):
        said = f" {words(' '.join(line for line, _ in shown(theirs, other)))} "  # not its comments or files
        found += [(side, p) for p in phrases(ours, side) if f" {p} " not in said]
    return found


def check(files: dict[str, str], one_sided, different) -> list[str]:
    found: list[str] = []
    used, still_differ, seen = set(), set(), set()
    for mac_name, win_name in PARITY.PAIRS.items():
        mac, win = files[mac_name], files[win_name]
        for step in PARITY.steps(mac, bash=True) or []:
            other = PARITY.EQUIV.get(step)
            if other is None or not head(win, other, WIN):
                continue                                    # check-parity.py's to report
            seen.add(step)
            try:
                mac_body, win_body = body(mac, step, MAC), body(win, other, WIN)
                if mac_body is None or win_body is None:
                    raise Unreadable("its body")
                differences = compare(mac_body, win_body)
            except Unreadable as e:
                found.append(f"{mac_name}: can't read what {step} / {other} prints, so can't compare it: {e}")
                continue
            if step in different:
                if differences:
                    still_differ.add(step)
                continue
            for side, phrase in differences:
                keys = [k for k in ((mac_name, step, side), ("*", step, side)) if phrase in one_sided.get(k, {})]
                if keys:
                    used.update((*k, phrase) for k in keys)
                    continue
                says, silent = (mac_name, win_name) if side == MAC else (win_name, mac_name)
                name = step if side == MAC else other
                found.append(f'{says}: {name} says "{phrase}", and {silent} doesn\'t')
    for step in sorted(set(different) - still_differ):
        why = "says the same on both platforms now" if step in seen else "is no shared step"
        found.append(f"DIFFERENT `{step}` {why} - remove it")
    for (mac_name, step, side), entries in one_sided.items():
        found += [f'ONE_SIDED {mac_name} {step} ({side}) "{p}" matches no difference - remove it'
                  for p in entries if (mac_name, step, side, p) not in used]
    return found


def read_all(rev: str | None) -> dict[str, str]:
    out = {}
    for name in [n for pair in PARITY.PAIRS.items() for n in pair]:
        if rev is None:
            out[name] = (ROOT / "scripts" / name).read_text(encoding="utf-8")
        else:
            got = subprocess.run(["git", "show", f"{rev}:scripts/{name}"], cwd=ROOT, capture_output=True,
                                 text=True, encoding="utf-8")
            if got.returncode:
                raise SystemExit(f"cannot read {name} at {rev}: {got.stderr.strip()}")
            out[name] = got.stdout.replace("\r\n", "\n")
    return out


def self_test() -> int:
    real = read_all(None)
    missed = 0

    def case(what: str, expect: str | None, edits=(), one_sided=ONE_SIDED, different=DIFFERENT, equiv=None) -> None:
        nonlocal missed
        files = dict(real)
        for name, old, new in edits:
            if old not in files[name]:
                raise SystemExit(f"self-test fixture is stale: {name} no longer holds {old!r}")
            files[name] = files[name].replace(old, new, 1)
        before = dict(PARITY.EQUIV)
        PARITY.EQUIV.update(equiv or {})
        try:
            got = check(files, one_sided, different)
        finally:
            PARITY.EQUIV.clear()
            PARITY.EQUIV.update(before)
        good = not got if expect is None else any(expect in line for line in got)
        missed += not good
        print(f"  {'ok  ' if good else 'FAIL'}  {what}" + ("" if good else f": {got}"))

    ai, win_ai, work = "macos-ai-tools.sh", "windows-ai-tools.ps1", "windows-work-tools.ps1"
    learn = '    Write-Info "Learn Claude Code in your terminal:"\n'
    identity = "        Write-Host '  - Set your Git name: git config --global user.name \"Your Name\"'\n"
    case("the real scripts pass", None)
    case("a line Windows kept after macOS dropped it (#111)", 'says "npm update -g update the clis"',
         [(win_ai, learn, '    Write-Host "  npm update -g        update the CLIs"\n' + learn)])
    case("a line only macOS has (Windows and the Git identity)", 'says "set your git name"',
         [(work, identity, "")])
    case("a phrase that is there in a comment only", 'says "set your git name"',
         [(work, identity, "        # Set your Git name: git config --global user.name\n")])
    case("a command that lost its dashes", 'Show-Summary says "git config global user name your name"',
         [(work, "Set your Git name: git config --global user.name", "Set your Git name: git config global user.name")])
    case("a string before the print call is not printed", None,
         [(ai, '    info "Updating Gemini CLI"\n', '    [[ "$state" == "pending" ]] && info "Updating Gemini CLI"\n')])
    case("a string in an if around the print call is not printed", None,
         [(win_ai, '        Write-Info "Updating Gemini CLI"\n', '        if ($state -eq "pending") { Write-Info "Updating Gemini CLI" }\n')])
    case("a step made one line on one side is still read", 'says "install failed"',
         [(win_ai, "\nfunction Install-Gemini {\n", '\nfunction Install-Gemini { Write-Warn "Install failed" }\nfunction Install-Gemini-Old {\n')])
    case("a one-line step whose end can't be found is reported", "can't read what install_gemini",
         [(win_ai, "\nfunction Install-Gemini {\n", '\nfunction Install-Gemini { Write-Warn "Install failed"\nfunction Install-Gemini-Old {\n')])
    gemini = real[win_ai].index("\nfunction Install-Gemini {\n")
    gemini_body = real[win_ai][gemini:real[win_ai].index("\n}\n", gemini) + 3]
    case("a step whose end can't be found is reported", "can't read what install_gemini",
         [(win_ai, real[win_ai][gemini:], '\nfunction Install-Gemini {\n    Write-Warn "Install failed"\n')])
    case("an internal setup's to-do says the same on both", "discard the debug log",
         [(ai, "if it stops again, send the debug log", "if it stops again, discard the debug log")])
    case("an internal setup's to-do says the same on both (Windows)", "discard the debug log",
         [(win_ai, "if it stops again, send the debug log", "if it stops again, discard the debug log")])
    case("text printed when a value is set is said", 'says "try again later"',
         [(ai, "Not raised${text:+: $text}", "Not raised${text:+. Try again later: $text}")])
    case("a summary row is said", 'says "ready to use"',
         [("macos-work-tools.sh", 'summary_line "$label" "installed"', 'summary_line "$label" "ready to use"')])
    case("an escaped PowerShell variable name is said", "pluginrepositories",
         [(win_ai, "`$PluginMarketplaceRepos", "`$PluginRepositories")])
    case("a default printed when a value is empty is said", 'says "no account needed"',
         [(ai, "${add_err:-<no output>}", "${add_err:-<no account needed>}")])
    case("the error helper prints", 'says "restart the terminal"',
         [(ai, '    info "Updating Gemini CLI"\n', '    info "Updating Gemini CLI"\n    error "Restart the terminal"\n')])
    case("a message given by -Object is said", 'says "run the installer again"',
         [(win_ai, '        Write-Info "Updating Gemini CLI"\n', '        Write-Info "Updating Gemini CLI"\n        Write-Host -Object "Run the installer again"\n')])
    case("a PowerShell function written Name() is compared", 'Install-Gemini says "removing gemini cli"',
         [(win_ai, "\nfunction Install-Gemini {\n", "\nfunction Install-Gemini() {\n"),
          (win_ai, '        Write-Info "Updating Gemini CLI"\n', '        Write-Info "Removing Gemini CLI"\n')])
    case("a later command's redirect doesn't hide an earlier print", 'says "restart the terminal"',
         [(ai, '    info "Updating Gemini CLI"\n',
           '    info "Updating Gemini CLI"\n    warn "Restart the terminal"; printf \'%s\' "$status" > "$log"\n')])
    case("a step that prints nothing on one side is compared", "install_gemini says",
         [(win_ai, gemini_body, "\nfunction Install-Gemini {\n}\n")])
    case("a comment after a print call is not printed", None,
         [(ai, '    info "Updating Gemini CLI"\n', '    info "Updating Gemini CLI" # "probe pending"\n')])
    case("a print redirected to a file is not said", None,
         [(ai, '    info "Updating Gemini CLI"\n', '    info "Updating Gemini CLI"\n    echo "probe pending" >> "$HOME/.zshrc"\n')])
    case("a print to stderr is said", 'says "probe pending"',
         [(ai, '    info "Updating Gemini CLI"\n', '    info "Updating Gemini CLI"\n    echo "probe pending" >&2\n')])
    case("a line the other side writes to a file only is not said there", 'Show-Summary says "set your git name',
         [("macos-work-tools.sh", 'Set your Git name: git config --global user.name \\"Your Name\\""\n',
           'Set your Git name: git config --global user.name \\"Your Name\\"" >> "$debug_log"\n')])
    case("a line the other side has only in a comment is not said there", 'Show-Summary says "set your git name',
         [("macos-work-tools.sh", '    echo "  - Set your Git name: git config --global user.name \\"Your Name\\""\n',
           '    : # Set your Git name: git config --global user.name\n')])
    case("a print after a probe redirected to /dev/null is said", 'says "gemini executable disappeared"',
         [(ai, '    info "Updating Gemini CLI"\n',
           '    info "Updating Gemini CLI"\n    command -v gemini >/dev/null || warn "Gemini executable disappeared"\n')])
    case("a colour given to a print is not said", None,
         [(win_ai, '        Write-Info "Updating Gemini CLI"\n', '        Write-Host "Updating Gemini CLI" -ForegroundColor "Cyan"\n')])
    case("a heredoc written to a file is not said", None,
         [(ai, '    info "Updating Gemini CLI"\n',
           '    info "Updating Gemini CLI"\n    cat >> "$HOME/.zshrc" <<\'EOF\'\nexport GEMINI_PROBE=1\necho "Gemini shell ready"\nEOF\n')])
    case("a heredoc named in a comment is not one", None,
         [(ai, '    info "Updating Gemini CLI"\n', '    info "Updating Gemini CLI" # originally cat <<EOF\n')])
    case("a Windows print continued on the next line is read whole", 'says "requires a restart"',
         [(win_ai, '        Write-Info "Updating Gemini CLI"\n',
           '        Write-Info "Updating Gemini CLI"\n        Write-Host "Installation" `\n            "requires a restart"\n')])
    case("a Windows print continued on the next line keeps its first line", 'says "installation"',
         [(win_ai, '        Write-Info "Updating Gemini CLI"\n',
           '        Write-Info "Updating Gemini CLI"\n        Write-Host "Installation" `\n            "requires a restart"\n')])
    case("a print to /dev/stderr is said", 'says "probe pending"',
         [(ai, '    info "Updating Gemini CLI"\n', '    info "Updating Gemini CLI"\n    echo "probe pending" > /dev/stderr\n')])
    case("a group written to a file is not said", None,
         [(ai, '    info "Updating Gemini CLI"\n', '    info "Updating Gemini CLI"\n    {\n      echo "probe pending"\n    } > "$f"\n')])
    case("a group written to the terminal is said", 'says "probe pending"',
         [(ai, '    info "Updating Gemini CLI"\n', '    info "Updating Gemini CLI"\n    {\n      echo "probe pending"\n    } >&2\n')])
    case("a heredoc in a shared step is reported", "can't read what install_gemini",
         [(ai, "\ninstall_gemini() {\n", "\ninstall_gemini() {\n  cat <<EOF\nInstallation requires a restart\nEOF\n")])
    case("a here-string in a shared step is reported", "can't read what install_gemini",
         [(win_ai, "\nfunction Install-Gemini {\n", "\nfunction Install-Gemini {\n    Write-Host @\"\nInstallation requires a restart\n\"@\n")])
    case("a print call continued on the next line is read whole", 'says "requires a restart"',
         [(ai, "\ninstall_gemini() {\n", '\ninstall_gemini() {\n  warn "Installation" \\\n    "requires a restart"\n')])
    case("a print call continued on the next line keeps its first line", 'says "installation"',
         [(ai, "\ninstall_gemini() {\n", '\ninstall_gemini() {\n  warn "Installation" \\\n    "requires a restart"\n')])
    case("a step added to both scripts is compared at once", 'Install-Fax says "installing a fax"',
         [(ai, "\nmain() {\n", '\ninstall_fax() {\n  info "Installing the fax"\n}\n\nmain() {\n  install_fax\n'),
          (win_ai, "\nfunction Install-Gemini {\n", '\nfunction Install-Fax {\n    Write-Info "Installing a fax"\n}\n\nfunction Install-Gemini {\n'),
          (win_ai, "    Check-RunningTools\n    Show-Preflight\n", "    Install-Fax\n    Check-RunningTools\n    Show-Preflight\n")],
         equiv={"install_fax": "Install-Fax"})
    case("one word changed", "one feature at a clock", [(win_ai, "one feature at a time", "one feature at a clock")])
    case("a warning in a step that said the same", "gemini went missing",
         [(ai, "\ninstall_gemini() {\n", '\ninstall_gemini() {\n  warn "Gemini went missing"\n')])
    case("a printed line after a test on the same line", "gemini went missing",
         [(ai, "\ninstall_gemini() {\n", '\ninstall_gemini() {\n  [[ -n "$x" ]] || warn "Gemini went missing"\n')])
    case("case, dashes, quotes and a comment don't count", None,
         [(win_ai, learn, '    # npm update -g\n    Write-Info "LEARN Claude Code -- in your terminal:"\n'),
          (ai, "Learn Claude Code in your terminal:", "Learn Claude Code — in your terminal:")])
    case("a new shared step is compared without being listed", "Install-GH says",
         different={k: v for k, v in DIFFERENT.items() if k != "install_gh"})
    case("a DIFFERENT step that says the same", "DIFFERENT `install_codex` says the same",
         different={**DIFFERENT, "install_codex": "x"})
    case("a DIFFERENT step that is gone", "DIFFERENT `install_fax` is no shared step",
         different={**DIFFERENT, "install_fax": "x"})
    case("a ONE_SIDED phrase that is gone", '"fax" matches no difference',
         one_sided={**ONE_SIDED, (ai, "install_gemini", MAC): {"fax": "x"}})
    summary = (ai, "summary", MAC)
    case("a stale phrase beside live ones is reported", '"retired instruction" matches no difference',
         one_sided={**ONE_SIDED, summary: {**ONE_SIDED[summary], "retired instruction": "x"}})
    print(f"self-test {'FAILED' if missed else 'passed'}")
    return 1 if missed else 0


def main(argv: list[str]) -> int:
    if "--self-test" in argv:
        return self_test()
    files = read_all(argv[argv.index("--rev") + 1] if "--rev" in argv else None)
    found = check(files, ONE_SIDED, DIFFERENT)
    if "--rev" in argv:
        found = [line for line in found if not line.startswith(("DIFFERENT", "ONE_SIDED"))]
    for line in found:
        print(line)
    if found:
        print(f"\n{len(found)} difference(s) in what the platforms say. Make them say the same, or declare the "
              "difference in tools/check-same-words.py with its reason.")
        return 1
    print(f"shared steps say the same on both platforms; {len(DIFFERENT)} steps and "
          f"{sum(map(len, ONE_SIDED.values()))} phrases differ, each with a reason.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
