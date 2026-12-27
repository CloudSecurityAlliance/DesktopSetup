#!/usr/bin/env python3
"""Every install step `main()` runs must appear in the plan the user agreed to.

These scripts are "show the plan -> confirm -> act". A plan that omits a step means the user
consented to something other than what happens, which is a correctness property and not
formatting. #76 fixed four such cases by hand:

| Plan said | main() did | Shape |
|---|---|---|
| Python: `install via Homebrew` / `install via winget` | uv installs it since #60 | wrong provider named |
| macOS Node: `installed (v26.8.1)` | since #74 that formula is *removed* and replaced | destructive step undisclosed |
| *(nothing)* | `Install-Uv` runs | **step absent from the plan** |
| *(nothing)* | `Install-DocPythonDeps` runs | **step absent from the plan** |

This catches the last two shapes - absence - and deliberately not the first two.

WHAT THIS DOES NOT CHECK, stated plainly so nobody trusts it further than it deserves: whether
a plan row's *wording* matches what the step does. Neither #76 case would have been caught here,
because both rows existed and read plausibly. `install via Homebrew` was simply stale. That
needs a human, and the CLAUDE.md rule added in #76 is the mitigation. A check believed beyond
its reach is worse than no check - `check-powershell-native.py`'s self-test exists for that
reason, and so does this paragraph.

HOW A ROW IS RECOGNISED. Not by parsing labels out of the plan: rows come in two styles, dotted
(`"  Git ............ installed"`) and column-padded (`"  Internal MCP servers install/upgrade"`),
and the padded ones can have a single space before their text when the label already fills the
column - which is how a first draft of this tool silently missed three real rows. Instead each
step is mapped to its label explicitly, in the spirit of `check-parity.py`'s `EQUIV`, and the
plan must contain that label at the start of a row. Explicit beats inferred here, because the
inference failed on the real file.

ONE ENTRY PER CONCEPT, NOT PER PLATFORM. The labels are identical on both sides, so the map is
keyed by a canonical name and `EQUIV` is imported from `check-parity.py` to translate. Two
consequences worth having: there is no second list of counterparts to drift from the first, and
cross-platform label parity falls out for free - both platforms look up the same label, so a
plan missing it on one side is reported for that side.

    python3 tools/check-plan-covers-steps.py [--rev <git-rev>]

WHAT COUNTS AS A STEP, and the limit that follows. On Windows a bare `Verb-Noun` on its own line
inside `Main` is a step; anything with arguments, a pipe or an assignment is not. On macOS a
bare line is a step only if the file also DEFINES a function by that name - which is what keeps
`echo`, `info` and `warn` out of the list, and means a step delegated to an external command or
a sourced file would not be seen. Both extractors are therefore bounded by the file, and that is
the scope being claimed: *every step this script defines and calls from main()*.


`--rev` reads the scripts from a git revision instead of disk, which is how the validation in
#80 is reproducible rather than asserted: at `0846924` (the commit before #76) this reports nine
findings, as ENGINEERING.md says. `Install-Uv` and `Install-DocPythonDeps` are the two #76 found
by hand; the internal MCP servers and the updater's snapshot had no rows then either.
"""

import importlib.util
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def _load_equiv() -> dict[str, str]:
    """macOS name -> Windows name, from check-parity.py rather than restated here."""
    spec = importlib.util.spec_from_file_location("_cp", ROOT / "tools" / "check-parity.py")
    if spec is None or spec.loader is None:
        raise SystemExit("cannot load tools/check-parity.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return dict(mod.EQUIV)


EQUIV = _load_equiv()

# A PREIMAGE SET, not a reversed dict. EQUIV is many-to-one - `setup_plugin_marketplaces` and
# `sync_plugin_marketplaces` both map to `Setup-PluginMarketplaces` - so `{w: m for m, w in ...}`
# keeps whichever came last, arbitrarily and without complaint. That is how the first run of this
# tool reported `Setup-PluginMarketplaces` as unmapped: canon() had resolved it to
# `sync_plugin_marketplaces`, a name the label map has no reason to know.
WIN_TO_MAC: dict[str, list[str]] = {}
for _m, _w in EQUIV.items():
    WIN_TO_MAC.setdefault(_w, []).append(_m)

# Canonical step -> the label its plan row must start with. Canonical is the macOS name where a
# counterpart exists (so EQUIV can translate), and the platform's own name where it does not.
# A value is a label, or a dict of {file-suffix: label} when the two platforms name the
# same job differently for a real reason.
PLAN_LABEL: dict[str, str | dict[str, str]] = {
    # both platforms
    "install_git": "Git",
    "install_gh": "GitHub CLI",
    "install_uv": "uv",
    "install_python": "Python",
    "install_node": "Node.js",
    "install_doc_python_deps": "Preflight deps",
    "install_1password": "1Password",
    "install_1password_cli": "1Password CLI",
    "install_claude_desktop": "Claude Desktop",
    "install_chatgpt": "ChatGPT Desktop",
    "install_gemini_desktop": "Gemini Desktop",
    "install_copilot_desktop": "Copilot Desktop",
    "install_claude": "Claude Code",
    "install_codex": "Codex CLI",
    "install_antigravity": "Antigravity CLI",
    "install_gemini": "Gemini CLI",
    "setup_claude_env": "CLAUDE_CODE_NO_FLICKER",
    "setup_history_retention": "Conversation history",
    "setup_plugin_marketplaces": "Plugin marketplaces",
    "setup_csa_mcp_server": "CSA MCP server",
    "setup_csa_internal_tools": "Internal MCP servers",
    # macOS only
    "install_xcode_cli_tools": "Xcode CLI Tools",
    "install_homebrew": "Homebrew",
    # Windows only
    "Set-LongPathSupport": "Long paths",
    # The other macOS name for the same job; the plugins and update scripts call this one.
    "sync_plugin_marketplaces": "Plugin marketplaces",
    # The updaters. A value may be a dict keyed by file suffix, because the same canonical step
    # legitimately previews under different names: the package managers are different programs,
    # and calling the winget row "Homebrew" would be worse than having two entries.
    "update_brew": {".sh": "Homebrew", ".ps1": "winget packages"},
    "update_npm": {".sh": "npm", ".ps1": "npm globals"},
    "update_pip": {".sh": "pip packages", ".ps1": "pip packages"},
    "update_claude_code": "Claude Code",
    "update_antigravity": "Antigravity CLI",
    "snapshot": "Snapshot",
    # macOS only: ~/.default_venv is repaired by its own -update step (#179). Windows has no such
    # venv (check-parity.py's PER_PAIR says why).
    "update_default_venv": "Default venv",
}

# A step whose label is one of two rows. `pandoc` and `typst` are installed by one step and
# previewed as two, which is right for the reader and needs saying here.
PLAN_LABEL_EXTRA: dict[str, list[str]] = {
    "install_doc_toolchain": ["pandoc", "typst"],
}

# Steps with no plan row, each with the reason - the shape check-parity.py uses for
# PLATFORM_ONLY. An entry that matches no step is reported, so this list cannot quietly rot.
PLAN_EXEMPT: dict[str, str] = {
    # Control flow and display. These are not installs; previewing them would be previewing
    # the preview.
    "check_running_tools": "runs before the plan and prints its own finding",
    "preflight": "is the plan",
    "summary": "reports what happened, after the fact",
    "csa_show_todo_list": "renders what the run collected; nothing to preview",
    "Detect-NonInteractive": "decides how to prompt; takes no action to preview",
    "Test-Preconditions": "aborts before the plan is shown if the machine is unsuitable",
    # Interactive flows that report their own state as they go. A plan row would have to
    # describe a browser handshake, and the step already prints whether it is needed.
    "setup_gh_auth": "interactive sign-in; prints whether a token is already present",
    "setup_git_identity": "interactive; prints the identity it finds before offering to set one",
    # Installed, but previewed by a nested function rather than a row of its own, because the
    # list is derived from what the account can see. Asserted below rather than exempted
    # blindly: the plan must still CALL that preview.
    "install_plugins": "previewed by install_plugins_preview / Show-PluginsPreview, asserted separately",
    # Called from inside preflight() itself, before any row is printed. It makes `brew` findable
    # and accepts the Xcode licence; there is no action to preview, and previewing it would mean
    # previewing the thing that lets the preview run.
    "ensure_brew_in_path": "runs inside preflight to make brew findable; takes no action to preview",
    # The work tools ask which profile first: the answer decides which rows the plan shows.
    "select_profile": "asks which profile to install; decides which rows the plan shows, before it is shown",
}

# Steps that install a LIST: the work tools' app sets (#229 item 7). Their rows can't be named
# here, because the plan prints one per list entry. So the step and the plan must both read the
# same list (check-app-lists.py checks, entry by entry, that each rendering is built from it),
# and every install the step makes by a literal label, outside the list, needs a row of its own.
# Keyed by canonical step, then by file suffix: the list's name on that platform.
LIST_STEPS: dict[str, dict[str, list[str]]] = {
    "install_core": {".sh": ["CSA_CORE_APPS"], ".ps1": ["$CoreApps"]},
    "install_dev": {".sh": ["CSA_DEV_TOOLS"], ".ps1": ["$DevWingetApps"]},
}

# An install by a literal label: its first argument has no variable in it, in double quotes,
# single quotes or none. PowerShell's command names match in any letter case.
_LITERAL_ARG = r"""\s+(?:"([^"$]+)"|'([^']+)'|([^\s"'$;|&)\-][^\s"'$;|&)]*))"""
LITERAL_INSTALL = {
    ".sh": r"(?:^|[;&|{(]|\bthen|\bdo|\belse)\s*(?:install_formula|install_cask|install_npm_package)"
           + _LITERAL_ARG,
    ".ps1": r"(?i)(?:^|[;&|{(])\s*(?:Install-WingetPackage|Install-NpmPackage)(?:\s+-Label(?::|\b))?"
            + _LITERAL_ARG,
}

# PowerShell's named label in any position: `Install-NpmPackage -Package x -Label "Wrangler"`.
NAMED_LABEL_PS1 = (r"""(?i)(?:^|[;&|{(])\s*(?:Install-WingetPackage|Install-NpmPackage)\b[^\n;|]*?"""
                   r"""\s-Label(?::|\s+)(?:"([^"$]+)"|'([^']+)'|([^\s"'$;|&)\-][^\s"'$;|&)]*))""")

# The row a list step's plan prints inside its loop over the list: a label from a variable.
LIST_ROW = {
    ".sh": r'plan_line\s+"\$\{?[A-Za-z_]',
    ".ps1": r'(?i)Write-Host\s+"\s{2}\$\(\$[A-Za-z_]\w*\.Label\)',
}


def list_loop(body: str, name: str, suffix: str) -> str | None:
    """The body of the plan's first loop over the list `name`, by indentation: from its header to
    the `done` (bash) or `}` (PowerShell) at the header's own indentation. None if there's none."""
    lines = body.splitlines()
    if suffix == ".sh":
        head = re.compile(r"^(\s*)for\s+\w+\s+in\s+\"\$\{" + re.escape(name) + r"\[@\]\}\"")
        close = "done"
    else:
        head = re.compile(r"(?i)^(\s*)foreach\s*\(\s*\$\w+\s+in\s+" + re.escape(name) + r"\s*\)")
        close = "}"
    for i, line in enumerate(lines):
        m = head.match(line)
        if not m:
            continue
        if (suffix == ".sh" and re.search(r"\bdone\b", line)) or (
            suffix == ".ps1" and "{" in line and line.count("{") == line.count("}")
        ):
            return line   # the whole loop is on its header's line
        indent = m.group(1)
        for j in range(i + 1, len(lines)):
            if lines[j].startswith(indent + close):
                return "\n".join(lines[i : j + 1])
        return None       # never closed at its own indentation: not a loop this can read
    return None


def strip_comments(text: str, suffix: str) -> str:
    """The text without its comments: from a `#` that starts a word outside quotes to the end of
    its line. A commented-out row or call is not a row or a call. Line by line, so a PowerShell
    here-string or block comment is read as code."""
    esc = "`" if suffix == ".ps1" else "\\"
    out = []
    for line in text.splitlines():
        quote, i, cut = "", 0, len(line)
        while i < len(line):
            c = line[i]
            if quote == '"' and c == esc:
                i += 2
                continue
            if quote:
                if c == quote:
                    quote = ""
            elif c in "'\"":
                quote = c
            elif c == "#" and (i == 0 or line[i - 1].isspace()):
                cut = i
                break
            i += 1
        out.append(line[:cut])
    return "\n".join(out)


def list_kinds(text: str, name: str) -> list[str]:
    """The kinds in a bash list declared `NAME=(` ... `)` with "label:kind:..." entries, in order."""
    m = re.search(r"(?ms)^" + re.escape(name) + r"=\(\n(.*?)^\)", text)
    if not m:
        return []
    fields = [e.split(":") for e in re.findall(r'^\s*"([^"]*)"', m.group(1), re.M)]
    return list(dict.fromkeys(f[1] for f in fields if len(f) > 1))


def case_arms(loop: str) -> dict[str, str]:
    """A bash loop's `case` arms: each pattern (`cask`, `npm`, ...) and its text up to `;;`."""
    arms: dict[str, str] = {}
    lines = loop.splitlines()
    for i, line in enumerate(lines):
        m = re.match(r"^\s*([A-Za-z0-9_|*-]+)\)", line)
        if not m:
            continue
        j = i
        while j < len(lines) and ";;" not in lines[j]:
            j += 1
        for pattern in m.group(1).split("|"):
            arms[pattern] = "\n".join(lines[i : j + 1])
    return arms

# For the one exemption that is really "previewed differently", say what must be present.
PREVIEW_CALL = {
    "scripts/macos-ai-tools.sh": "install_plugins_preview",
    "scripts/windows-ai-tools.ps1": "Show-PluginsPreview",
}

# ALL EIGHT entry points, not just the two installers. The first version of this tool covered
# the installers only - 2 of 6 - which is this repo's own recurring lesson applied to itself:
# a green check is only evidence about what it ran on. The other four run the same steps,
# including every internal MCP server, and three of the four are the paths people are told to
# prefer for a quick update.
SCRIPTS = {
    "scripts/macos-ai-tools.sh": ("main() {", "preflight() {"),
    "scripts/windows-ai-tools.ps1": ("function Main {", "function Show-Preflight"),
    "scripts/macos-plugins.sh": ("main() {", "preflight() {"),
    "scripts/windows-plugins.ps1": ("function Main {", "function Show-Preflight"),
    "scripts/macos-update.sh": ("main() {", "preflight() {"),
    "scripts/windows-update.ps1": ("function Main {", "function Show-Preflight"),
    # The work tools, added for #229 item 7: until then nothing checked their plans' rows.
    "scripts/macos-work-tools.sh": ("main() {", "preflight() {"),
    "scripts/windows-work-tools.ps1": ("function Main {", "function Show-Preflight"),
}


def unlisted(files: dict[str, str]) -> list[str]:
    """The entry points among `files` (path -> text) that have a main and a plan but no SCRIPTS
    entry: nothing else checks that their plans name their steps."""
    problems = []
    for rel, text in files.items():
        lines = text.splitlines()
        if rel not in SCRIPTS and all(any(l.startswith(o) for l in lines) for o in openers(rel)):
            problems.append(f"{rel} has a main and a plan, and SCRIPTS doesn't list it - "
                            f"nothing checks that its plan names its steps")
    return problems


def openers(path: str) -> tuple[str, str]:
    """Where a script's main and plan start: SCRIPTS's entry, or the usual ones for its language."""
    return SCRIPTS.get(path) or (("main() {", "preflight() {") if path.endswith(".sh")
                                 else ("function Main {", "function Show-Preflight"))


def _read(path: str, rev: str | None) -> str:
    if rev is None:
        return (ROOT / path).read_text(encoding="utf-8")
    # encoding explicitly, not text=True: these scripts hold UTF-8 punctuation and the locale
    # on a Windows box is cp1252. check-script-versions.py was bitten by exactly this.
    r = subprocess.run(["git", "show", f"{rev}:{path}"], cwd=ROOT, capture_output=True,
                       encoding="utf-8", errors="replace")
    if r.returncode != 0:
        raise SystemExit(f"cannot read {path} at {rev}: {r.stderr.strip()}")
    return r.stdout


def _span(lines: list[str], opener: str) -> tuple[int, int]:
    """A top-level function body: its opening line to the first `}` in column zero."""
    start = next((i for i, l in enumerate(lines) if l.startswith(opener)), -1)
    if start < 0:
        raise SystemExit(f"cannot find {opener!r}")
    end = next((i for i in range(start + 1, len(lines)) if lines[i] == "}"), -1)
    if end < 0:
        raise SystemExit(f"{opener!r} has no closing brace in column zero")
    return start, end


def steps_in_main(text: str, path: str) -> list[str]:
    lines = text.splitlines()
    start, end = _span(lines, openers(path)[0])
    # `Install-Dev  # developer profile` is still the call.
    body = strip_comments("\n".join(lines[start + 1 : end]), ".sh" if path.endswith(".sh") else ".ps1").splitlines()
    if path.endswith(".ps1"):
        # A bare `Verb-Noun` on its own line is a call. Anything with arguments, a pipe or an
        # assignment is not a step in this sense. PowerShell names match in any letter case, so
        # `install-dev` is Install-Dev: each is reported as the maps spell it.
        known = {n.lower(): n for n in [*EQUIV.values(), *PLAN_LABEL, *PLAN_EXEMPT, *LIST_STEPS,
                                         *PLAN_LABEL_EXTRA]}
        return [known.get(l.strip().lower(), l.strip()) for l in body
                if re.fullmatch(r"(?i)\s*[a-z][a-z]+-[a-z0-9]+\s*", l)]
    defined = set(re.findall(r"^([a-z_][a-z0-9_]*)\(\)", text, re.M))
    return [l.strip() for l in body if l.strip() in defined]


def plan_body(text: str, path: str) -> str:
    lines = text.splitlines()
    start, end = _span(lines, openers(path)[1])
    return "\n".join(lines[start : end + 1])


def plan_has(body: str, label: str) -> bool:
    """A row starting with this label: a quote, two spaces, the label, then a space or a dot.
    The macOS work tools print their rows with `plan_line "Label" "..."`, which counts too.

    The trailing-character requirement is what stops `Git` from being satisfied by
    `GitHub CLI ........`, which is a real pair in these files.
    """
    if re.search(r"""plan_line\s+(["'])""" + re.escape(label) + r"\1", body):
        return True
    for m in re.finditer(r'"\s{2}' + re.escape(label) + r"(?=[ .:\"])", body):
        # A dotted row ("  Homebrew on PATH .. add") is labelled by everything before its dots, so
        # "Homebrew" is not "Homebrew on PATH". A padded row has no dots and is read as before.
        rest = body[m.end() :].split('"', 1)[0]
        dots = re.search(r"\s\.{2,}", rest)
        if dots is None or rest[: dots.start()].strip() == "":
            return True
    return False


def function_body(text: str, name: str, path: str) -> str:
    """The body of the script's own function `name`, or "" when the file doesn't define it."""
    opener = f"function {name} " if path.endswith(".ps1") else f"{name}() {{"
    lines = text.splitlines()
    if path.endswith(".ps1"):   # defined in any letter case
        found = next((l for l in lines if l.lower().startswith(opener.lower())), None)
        opener = found[: len(opener)] if found else opener
    if not any(l.startswith(opener) for l in lines):
        return ""
    start, end = _span(lines, opener)
    return "\n".join(lines[start : end + 1])


def list_step_problems(text: str, path: str, step: str, key: str, body: str) -> list[str]:
    """What's wrong with a list step's preview: a list the step or the plan doesn't read, or a
    literal install with no row."""
    suffix = ".sh" if path.endswith(".sh") else ".ps1"
    names = LIST_STEPS[key].get(suffix)
    if names is None:
        return [f"{path}: {step} installs a list, and LIST_STEPS doesn't name it for {suffix}"]
    own = strip_comments(function_body(text, step, path), suffix)
    if not own.strip():
        return [f"{path}: {step} runs in main() but this file doesn't define it"]
    body = strip_comments(body, suffix)
    problems = []
    for name in names:
        installs = list_loop(own, name, suffix)
        if installs is None:
            problems.append(f"{path}: {step} doesn't loop over {name}, so LIST_STEPS is out of date")
            continue
        loop = list_loop(body, name, suffix)
        row = LIST_ROW[suffix]
        if loop is not None and suffix == ".ps1":
            # `foreach ($devApp in $DevWingetApps)` printing `$($app.Label)` repeats another app.
            var = re.match(r"(?i)\s*foreach\s*\(\s*\$(\w+)", loop).group(1)
            row = r'(?i)Write-Host\s+"\s{2}\$\(\$' + re.escape(var) + r'\.Label\)'
        elif loop is not None:
            # `IFS=: read -r dev_label kind ...` and a row printing "$label" repeats another app.
            read = re.search(r"\bread\s+(?:-r\s+)?([A-Za-z_]\w*)[^\n]*", loop)
            var = re.match(r"\s*for\s+(\w+)", loop).group(1)
            if read and "<<<" in read.group(0) and not re.search(
                r'<<<\s*"?\$\{?' + re.escape(var) + r'\b', read.group(0)
            ):
                row = r"(?!)"   # `read` parses another variable than this loop's entry: no row is this loop's
            elif read:
                row = r'plan_line\s+"\$\{?' + re.escape(read.group(1)) + r'\b'
        if loop is None or not re.search(row, loop):
            problems.append(
                f"{path}: {step} installs {name}, and the plan doesn't print a row for each of its "
                f"entries - the user agreed to a list that does not mention those apps"
            )
            continue
        # A list of several kinds (macOS's CSA_DEV_TOOLS: cask, formula, npm) is installed by a
        # `case`; the plan must print a row in an arm for every kind the step installs.
        outside = re.sub(r"(?ms)^\s*case\b.*?^\s*esac\b", "", loop)
        if re.search(row, outside):
            continue   # the row is printed once per entry, after the case, whatever its kind
        plan_arms = case_arms(loop)
        # The kinds are the list's own (its second field), so an installer's `*)` arm can't hide
        # one; the installer's arms stand in only when the list can't be read.
        kinds = list_kinds(text, name) or [k for k in case_arms(installs) if k != "*"]
        for kind in kinds if plan_arms else []:
            if not re.search(row, plan_arms.get(kind, plan_arms.get("*", ""))):
                problems.append(
                    f"{path}: {step} installs {name}'s {kind} entries, and the plan prints no row "
                    f"for them - the user agreed to a list that does not mention those apps"
                )
    found = re.findall(LITERAL_INSTALL[suffix], own, re.M)
    if suffix == ".ps1":
        found += re.findall(NAMED_LABEL_PS1, own, re.M)
    for label in dict.fromkeys(next(g for g in groups if g) for groups in found):
        if label.startswith("-"):
            continue   # a parameter's name read in the positional slot; the named form reads it
        if not plan_has(body, label):
            problems.append(
                f"{path}: {step} installs \"{label}\" but the plan has no \"{label}\" row - "
                f"the user agreed to a list that does not mention it"
            )
    return problems


def canon(step: str) -> str:
    """The canonical (macOS-side) name, or the step itself when it has no counterpart.

    Where several macOS names share one Windows name, the one the maps actually use wins; the
    first is the fallback so the result is deterministic either way.
    """
    for cand in candidates(step):
        if cand in PLAN_LABEL or cand in PLAN_LABEL_EXTRA or cand in PLAN_EXEMPT or cand in LIST_STEPS:
            return cand
    return candidates(step)[0]


def candidates(step: str) -> list[str]:
    """Every name this step could be known by: itself, then its EQUIV preimages."""
    return [step, *WIN_TO_MAC.get(step, [])] if step not in EQUIV else [step]


def audit(path: str, rev: str | None) -> tuple[list[str], set[str]]:
    return audit_text(_read(path, rev), path, rev)


def audit_text(text: str, path: str, rev: str | None) -> tuple[list[str], set[str]]:
    steps = steps_in_main(text, path)
    body = strip_comments(plan_body(text, path), ".sh" if path.endswith(".sh") else ".ps1")
    problems: list[str] = []
    seen: set[str] = set()

    for step in steps:
        key = canon(step)
        seen.add(key)
        seen.add(step)
        if step in PLAN_EXEMPT or key in PLAN_EXEMPT:
            continue
        if key in LIST_STEPS:
            found = list_step_problems(text, path, step, key, body)
            if rev and any("LIST_STEPS is out of date" in f for f in found):  # no loop over it then
                # Under --rev, LIST_STEPS is today's: at that commit the step installed apps one by
                # one (before #198 made each set one list), so its rows can't be checked this way.
                print(f"  note (--rev, so this is about today's list, not that commit): {path}: "
                      f"{step} didn't install from {', '.join(LIST_STEPS[key].get('.sh' if path.endswith('.sh') else '.ps1', []))} "
                      f"at {rev}, so its rows aren't checked")
            else:
                problems.extend(found)
            continue
        labels = PLAN_LABEL_EXTRA.get(key) or PLAN_LABEL_EXTRA.get(step)
        if labels is None:
            label = PLAN_LABEL.get(key, PLAN_LABEL.get(step))
            if isinstance(label, dict):
                # Per-platform label: the package managers differ, so the rows do.
                label = label.get(".sh" if path.endswith(".sh") else ".ps1")
            if label is None:
                problems.append(
                    f"{path}: {step} runs in main() but is in neither PLAN_LABEL nor "
                    f"PLAN_EXEMPT - decide which, and if it is exempt say why"
                )
                continue
            labels = [label]
        for label in labels:
            if not plan_has(body, label):
                problems.append(
                    f"{path}: {step} runs in main() but the plan has no \"{label}\" row - "
                    f"the user agreed to a list that does not mention it"
                )

    # The one exemption that is really "previewed elsewhere" must still be previewed.
    call = PREVIEW_CALL.get(path)
    if call and any(canon(s) == "install_plugins" for s in steps) and call not in body:
        problems.append(
            f"{path}: install_plugins is exempt because {call} previews it, and the plan does "
            f"not call {call} - so nothing previews it at all"
        )

    return problems, seen


def self_test() -> None:
    """Each rule broken on purpose. A check that has not been seen to fail proves nothing."""
    # plan_has must anchor on a row start, and must not let a longer label satisfy a shorter one
    assert plan_has('Write-Host "  Git ............ installed"', "Git")
    assert plan_has('echo "  uv ................ install via Homebrew"', "uv")
    assert plan_has('Write-Host "  Internal MCP servers install/upgrade 4 servers"',
                    "Internal MCP servers"), "column-padded row with ONE space missed"
    assert not plan_has('Write-Host "  GitHub CLI ........ installed"', "Git"), \
        "'Git' was satisfied by the 'GitHub CLI' row - both exist in these files"
    assert not plan_has('Write-Host "installed Git here"', "Git"), "matched mid-sentence"
    assert plan_has('Write-Host "  CLAUDE_CODE_NO_FLICKER  already set"',
                    "CLAUDE_CODE_NO_FLICKER")

    # step extraction: a bare Verb-Noun is a step; a call with arguments or a pipe is not
    ps = (
        "function Main {\n"
        "    Install-Git\n"
        "    Write-Host \"x\"\n"
        "    $v = Get-Thing\n"
        "    Install-Uv\n"
        "}\n"
    )
    got = steps_in_main(ps, "scripts/windows-ai-tools.ps1")
    assert got == ["Install-Git", "Install-Uv"], got

    sh = (
        "install_git() {\n  :\n}\n"
        "install_uv() {\n  :\n}\n"
        "main() {\n"
        "  install_git\n"
        "  echo hi\n"
        "  install_uv\n"
        "}\n"
    )
    got = steps_in_main(sh, "scripts/macos-ai-tools.sh")
    assert got == ["install_git", "install_uv"], got

    # canon() must translate a Windows name through EQUIV, or this map would need two entries
    assert canon("Install-Uv") == "install_uv"
    assert canon("Set-LongPathSupport") == "Set-LongPathSupport", "platform-only name mangled"
    # The many-to-one case that the first draft got wrong, asserted so it cannot come back.
    assert len(WIN_TO_MAC["Setup-PluginMarketplaces"]) == 2,         "EQUIV no longer has two macOS names for Setup-PluginMarketplaces; the preimage "         "handling may be untested now, but leave it - inverting a many-to-one map is the bug"
    assert canon("Setup-PluginMarketplaces") == "setup_plugin_marketplaces",         "the preimage that the maps actually use must win"

    # The macOS work tools' rows are plan_line calls (#229 item 7).
    assert plan_has('  plan_line "Git" "installed"', "Git")
    assert not plan_has('  plan_line "GitHub CLI" "installed"', "Git")
    assert canon("Install-Core") == "install_core" and canon("Install-Dev") == "install_dev"

    # A list step: the plan must read its list, and every literal install needs a row.
    sh_steps = (
        "install_core() {\n"
        "  install_formula \"Git\" \"git\"\n"
        "  for entry in \"${CSA_CORE_APPS[@]}\"; do install_cask \"$label\" \"$cask\"; done\n"
        "}\n"
    )
    good_plan = ('preflight() {\n  plan_line "Git" "install"\n  for e in "${CSA_CORE_APPS[@]}"; do\n'
                 '    plan_line "$label" "install"\n  done\n}\n')
    sh = sh_steps + good_plan
    assert list_step_problems(sh, "scripts/macos-work-tools.sh", "install_core", "install_core",
                              good_plan) == []
    no_list = 'preflight() {\n  plan_line "Git" "install"\n}\n'
    got = list_step_problems(sh_steps + no_list, "scripts/macos-work-tools.sh", "install_core",
                             "install_core", no_list)
    assert len(got) == 1 and "doesn't print a row" in got[0], got
    no_row = good_plan.replace('  plan_line "Git" "install"\n', "")
    got = list_step_problems(sh_steps + no_row, "scripts/macos-work-tools.sh", "install_core",
                             "install_core", no_row)
    assert len(got) == 1 and 'no "Git" row' in got[0], got
    renamed = sh.replace("${CSA_CORE_APPS[@]}\"; do install_cask", "${CSA_APPS[@]}\"; do install_cask")
    got = list_step_problems(renamed, "scripts/macos-work-tools.sh", "install_core",
                             "install_core", good_plan)
    assert len(got) == 1 and "LIST_STEPS is out of date" in got[0], got
    # A prefix of the list's name is not the list: $CoreApps must not be found in $CoreAppsOld.
    ps_steps = "function Install-Dev {\n    foreach ($app in $DevWingetApps) { }\n    Install-NpmPackage \"Wrangler\" \"wrangler\" \"wrangler\"\n}\n"
    ps_plan = ('function Show-Preflight {\n    foreach ($app in $DevWingetAppsOld) {\n'
               '        Write-Host "  $($app.Label) .... installed"\n    }\n'
               '    Write-Host "  Wrangler .......... install via npm"\n}\n')
    got = list_step_problems(ps_steps + ps_plan, "scripts/windows-work-tools.ps1", "Install-Dev",
                             "install_dev", ps_plan)
    assert len(got) == 1 and "$DevWingetApps" in got[0] and "doesn't print a row" in got[0], got
    no_wrangler = ps_plan.replace("Wrangler", "Wrangle")
    got = list_step_problems(ps_steps + no_wrangler, "scripts/windows-work-tools.ps1", "Install-Dev",
                             "install_dev", no_wrangler.replace("$DevWingetAppsOld", "$DevWingetApps"))
    assert len(got) == 1 and 'no "Wrangler" row' in got[0], got

    # A plan loop over the list that prints nothing is no row (Codex round 1 on #229 item 7).
    silent = good_plan.replace('    plan_line "$label" "install"\n', "    :\n")
    got = list_step_problems(sh_steps + silent, "scripts/macos-work-tools.sh", "install_core",
                             "install_core", silent)
    assert len(got) == 1 and "doesn't print a row" in got[0], got
    # A longer dotted row is not the step's row: "Homebrew on PATH" is not "Homebrew".
    assert not plan_has('echo "  Homebrew on PATH .. add to ~/.zprofile"', "Homebrew")
    assert plan_has('echo "  Homebrew .......... installed"', "Homebrew")
    assert not plan_has('  plan_line "Homebrew on PATH" "add"', "Homebrew")
    # A literal label in single quotes, or none, is still literal; PowerShell in any case.
    for call in ("  install_formula 'jq' 'jq'\n", "  install_formula jq jq\n"):
        got = list_step_problems(sh_steps.replace("}\n", call + "}\n", 1) + good_plan,
                                 "scripts/macos-work-tools.sh", "install_core", "install_core", good_plan)
        assert len(got) == 1 and 'no "jq" row' in got[0], (call, got)
    lower = ps_steps.replace("Install-NpmPackage", "install-npmpackage").replace("$DevWingetApps", "$devwingetapps")
    good_ps = ps_plan.replace("$DevWingetAppsOld", "$DevWingetApps")
    assert list_step_problems(lower + good_ps, "scripts/windows-work-tools.ps1", "Install-Dev",
                              "install_dev", good_ps) == []
    got = list_step_problems(lower + no_wrangler.replace("$DevWingetAppsOld", "$DevWingetApps"),
                             "scripts/windows-work-tools.ps1", "Install-Dev", "install_dev",
                             no_wrangler.replace("$DevWingetAppsOld", "$DevWingetApps"))
    assert len(got) == 1 and 'no "Wrangler" row' in got[0], got

    # Round 2 on #229 item 7. A one-line loop doesn't run on into the next loop.
    one_line = ('function Show-Preflight {\n    foreach ($app in $CoreApps) { }\n'
                '    foreach ($app in $DevWingetApps) {\n        Write-Host "  $($app.Label) .... x"\n    }\n}\n')
    core = "function Install-Core {\n    foreach ($app in $CoreApps) { Install-WingetPackage $app.Label $app.Id }\n}\n"
    got = list_step_problems(core + one_line, "scripts/windows-work-tools.ps1", "Install-Core",
                             "install_core", one_line)
    assert len(got) == 1 and "doesn't print a row" in got[0], got
    # A comment naming the list is not a loop over it.
    moved = ("function Install-Core {\n    # migrated from $CoreApps\n"
             "    foreach ($app in $DevWingetApps) { Install-WingetPackage $app.Label $app.Id }\n}\n")
    got = list_step_problems(moved + one_line, "scripts/windows-work-tools.ps1", "Install-Core",
                             "install_core", one_line)
    assert len(got) == 1 and "LIST_STEPS is out of date" in got[0], got
    # A commented-out row is no row; plan_line in single quotes is a row.
    assert not plan_has(strip_comments('  : # plan_line "Homebrew" "install"', ".sh"), "Homebrew")
    assert plan_has("  plan_line 'Git' 'install'", "Git")
    assert strip_comments('echo "a # b" # c', ".sh") == 'echo "a # b" ', strip_comments('echo "a # b" # c', ".sh")
    assert strip_comments('echo "${#x[@]}"', ".sh") == 'echo "${#x[@]}"'
    # An install after `;` is an install.
    chained = sh_steps.replace('  install_formula \"Git\" \"git\"\n', '  install_formula \"Git\" \"git\"; install_formula jq jq\n')
    got = list_step_problems(chained + good_plan, "scripts/macos-work-tools.sh", "install_core",
                             "install_core", good_plan)
    assert len(got) == 1 and 'no "jq" row' in got[0], got
    # Every kind the step installs needs a row in the plan: no npm arm, no Wrangler row.
    dev = ('install_dev() {\n  for entry in "${CSA_DEV_TOOLS[@]}"; do\n    case "$kind" in\n'
           '      cask)    install_cask "$label" "$package" "$probe" ;;\n'
           '      npm)     install_npm_package "$label" "$package" "$probe" ;;\n    esac\n  done\n}\n')
    dev_plan = ('preflight() {\n  for entry in "${CSA_DEV_TOOLS[@]}"; do\n    case "$kind" in\n'
                '      cask)\n        plan_line "$label" "install via Homebrew" ;;\n'
                '      npm)\n        plan_line "$label" "install via npm" ;;\n    esac\n  done\n}\n')
    assert list_step_problems(dev + dev_plan, "scripts/macos-work-tools.sh", "install_dev",
                              "install_dev", dev_plan) == []
    no_npm = dev_plan.replace('      npm)\n        plan_line "$label" "install via npm" ;;\n', "")
    got = list_step_problems(dev + no_npm, "scripts/macos-work-tools.sh", "install_dev",
                             "install_dev", no_npm)
    assert len(got) == 1 and "npm entries" in got[0], got
    # Round 3: a row printed once after `esac` covers every kind.
    after = ('preflight() {\n  for entry in "${CSA_DEV_TOOLS[@]}"; do\n    case "$kind" in\n'
             '      cask) status="install via Homebrew" ;;\n      npm) status="install via npm" ;;\n'
             '    esac\n    plan_line "$label" "$status"\n  done\n}\n')
    assert list_step_problems(dev + after, "scripts/macos-work-tools.sh", "install_dev",
                              "install_dev", after) == []
    # PowerShell's named form names the label.
    named = ps_steps.replace('Install-NpmPackage \"Wrangler\"', 'Install-NpmPackage -Label \"Wrangler\"')
    assert list_step_problems(named + good_ps, "scripts/windows-work-tools.ps1", "Install-Dev",
                              "install_dev", good_ps) == []
    got = list_step_problems(named + no_wrangler.replace("$DevWingetAppsOld", "$DevWingetApps"),
                             "scripts/windows-work-tools.ps1", "Install-Dev", "install_dev",
                             no_wrangler.replace("$DevWingetAppsOld", "$DevWingetApps"))
    assert len(got) == 1 and 'no "Wrangler" row' in got[0], ("the named form hid an install", got)
    # Round 4: `-Label $app.Label` is no literal label; a `*)` arm covers the remaining kinds;
    # a row must print the loop's own variable.
    var_named = ps_steps.replace("foreach ($app in $DevWingetApps) { }",
                                 "foreach ($app in $DevWingetApps) { Install-WingetPackage -Label $app.Label -Id $app.Id }")
    assert list_step_problems(var_named + good_ps, "scripts/windows-work-tools.ps1", "Install-Dev",
                              "install_dev", good_ps) == []
    star = dev_plan.replace("      npm)\n", "      *)\n")
    assert list_step_problems(dev + star, "scripts/macos-work-tools.sh", "install_dev",
                              "install_dev", star) == []
    other_var = good_ps.replace("foreach ($app in $DevWingetApps)", "foreach ($devApp in $DevWingetApps)")
    got = list_step_problems(ps_steps + other_var, "scripts/windows-work-tools.ps1", "Install-Dev",
                             "install_dev", other_var)
    assert len(got) == 1 and "doesn't print a row" in got[0], got
    # Round 5: a named -Label in any position; a row printing another loop's label; a kind the
    # list holds that only the installer's `*)` handles; an entry point SCRIPTS leaves out.
    late = ps_steps.replace('Install-NpmPackage \"Wrangler\" \"wrangler\" \"wrangler\"',
                            'Install-NpmPackage -Package \"wrangler\" -Bin \"wrangler\" -Label \"Wrangler\"')
    assert late != ps_steps
    no_w = no_wrangler.replace("$DevWingetAppsOld", "$DevWingetApps")
    got = list_step_problems(late + no_w, "scripts/windows-work-tools.ps1", "Install-Dev", "install_dev", no_w)
    assert len(got) == 1 and 'no "Wrangler" row' in got[0], got
    assert list_step_problems(late + good_ps, "scripts/windows-work-tools.ps1", "Install-Dev",
                              "install_dev", good_ps) == []
    reads = ('preflight() {\n  for entry in "${CSA_CORE_APPS[@]}"; do\n'
             '    IFS=: read -r core_label cask app <<< "$entry"\n    plan_line "$label" "x"\n  done\n}\n')
    got = list_step_problems(sh_steps + reads, "scripts/macos-work-tools.sh", "install_core",
                             "install_core", reads.replace("x", "x") + '  plan_line "Git" "y"\n')
    assert any("doesn't print a row" in g for g in got), got
    decl = 'CSA_DEV_TOOLS=(\n  "A:cask:a:A"\n  "B:formula:b:b"\n  "C:npm:c:c"\n)\n'
    star_dev = dev.replace('      npm)     install_npm_package', '      *)       install_npm_package')
    no_formula = dev_plan   # arms for cask and npm only; the list also holds a formula
    got = list_step_problems(decl + star_dev + no_formula, "scripts/macos-work-tools.sh", "install_dev",
                             "install_dev", no_formula)
    assert len(got) == 1 and "formula entries" in got[0], got
    assert list_kinds(decl, "CSA_DEV_TOOLS") == ["cask", "formula", "npm"]
    main_plan = "main() {\n  install_x\n}\npreflight() {\n  :\n}\n"
    assert unlisted({"scripts/macos-new.sh": main_plan}) and not unlisted({"scripts/macos-work-tools.sh": main_plan})
    assert not unlisted({"scripts/macos-lib.sh": "helper() {\n  :\n}\n"})
    # Round 6: a loop whose `read` parses another loop's entry prints no row of its own.
    stale_src = ('preflight() {\n  for dev_entry in "${CSA_CORE_APPS[@]}"; do\n'
                 '    IFS=: read -r label cask app <<< "$entry"\n    plan_line "$label" "x"\n  done\n}\n')
    got = list_step_problems(sh_steps + stale_src, "scripts/macos-work-tools.sh", "install_core",
                             "install_core", stale_src + '  plan_line "Git" "y"\n')
    assert any("doesn't print a row" in g for g in got), got
    fresh_src = stale_src.replace('<<< "$entry"', '<<< "$dev_entry"')
    assert list_step_problems(sh_steps + fresh_src, "scripts/macos-work-tools.sh", "install_core",
                              "install_core", fresh_src + '  plan_line "Git" "y"\n') == []
    # A step with a trailing comment is a step.
    assert steps_in_main("function Main {\n    Install-Dev  # developer profile\n}\n",
                         "scripts/windows-work-tools.ps1") == ["Install-Dev"]
    # A PowerShell step in another letter case is the same step.
    assert steps_in_main("function Main {\n    install-dev\n}\n", "scripts/windows-work-tools.ps1") == ["Install-Dev"]

    # Through the audit itself, as main() runs it: a list step's finding must reach the report.
    whole = ("install_core() {\n  for e in \"${CSA_CORE_APPS[@]}\"; do install_cask \"$l\"; done\n}\n"
             "main() {\n  install_core\n}\n"
             "preflight() {\n  for e in \"${CSA_CORE_APPS[@]}\"; do\n    plan_line \"$label\" \"x\"\n  done\n}\n")
    assert audit_text(whole, "scripts/macos-work-tools.sh", None)[0] == []
    broken = whole.replace('    plan_line \"$label\" \"x\"\n', "    :\n")
    got = audit_text(broken, "scripts/macos-work-tools.sh", None)[0]
    assert len(got) == 1 and "doesn't print a row" in got[0], got
    commented = whole.replace('    plan_line \"$label\" \"x\"\n', '    : # plan_line \"$label\" \"x\"\n')
    got = audit_text(commented, "scripts/macos-work-tools.sh", None)[0]
    assert len(got) == 1 and "doesn't print a row" in got[0], ("a commented-out row counted", got)
    row = ("install_node() {\n  :\n}\nmain() {\n  install_node\n}\n"
           "preflight() {\n  : # plan_line \"Node.js\" \"install\"\n}\n")
    got = audit_text(row, "scripts/macos-work-tools.sh", None)[0]
    assert len(got) == 1 and 'no "Node.js" row' in got[0], ("a commented-out row counted", got)


def main(argv: list[str]) -> int:
    self_test()
    rev = None
    if "--rev" in argv:
        rev = argv[argv.index("--rev") + 1]

    all_problems: list[str] = []
    if rev is None:
        # An entry point left out of SCRIPTS is checked by nothing, and this would still pass.
        files = sorted((ROOT / "scripts").glob("*.sh")) + sorted((ROOT / "scripts").glob("*.ps1"))
        all_problems += unlisted({f.relative_to(ROOT).as_posix(): f.read_text(encoding="utf-8", errors="replace")
                                  for f in files})
    all_seen: set[str] = set()
    for path in SCRIPTS:
        problems, seen = audit(path, rev)
        all_problems.extend(problems)
        all_seen |= seen
        where = f"{path} at {rev}" if rev else path
        print(f"{where}: {len(problems)} step(s) missing from the plan")

    # Stale entries. An allowlist that outlives what it allowed is how a guard stops meaning
    # anything - check-parity.py reports its own for the same reason.
    stale_exempt = sorted(k for k in PLAN_EXEMPT if k not in all_seen)
    stale_label = sorted(
        k for k in list(PLAN_LABEL) + list(PLAN_LABEL_EXTRA) + list(LIST_STEPS) if k not in all_seen
    )
    # Under --rev the allowlists belong to the CURRENT tree and the code is historical, so a
    # "stale" entry usually means the step had not been written yet. Reporting it as a problem
    # would make every historical validation fail for a reason that is not a defect, so it is
    # a note there and a problem here.
    stale = [f"PLAN_EXEMPT has {k!r}, which no main() calls any more - remove it"
             for k in stale_exempt]
    stale += [f"PLAN_LABEL has {k!r}, which no main() calls any more - remove it"
              for k in stale_label]
    if rev and stale:
        print()
        for line in stale:
            print(f"  note (--rev, so this is about today's list, not that commit): {line}")
    else:
        all_problems.extend(stale)

    if all_problems:
        print()
        for p in all_problems:
            print(f"  {p}")
        print(
            f"\n{len(all_problems)} problem(s). The plan is what the user agreed to; a step "
            f"it does not mention is a step nobody consented to.\n"
            f"Note this checks PRESENCE only - it cannot tell you a row's wording is still true."
        )
        return 1
    print(f"\nevery step in all {len(SCRIPTS)} main() functions is named in its plan, or exempt with a reason.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
