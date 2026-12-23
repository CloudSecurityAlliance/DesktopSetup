#!/usr/bin/env python3
"""Every command that fetches this repository's files from raw.githubusercontent.com sends
`Cache-Control: no-cache` (#246).

`main` is the release, and raw.githubusercontent.com's edge cache serves the previous copy of a
file for a few minutes after a push. A one-liner without the header can run the script a fix
just replaced. ENGINEERING.md asked for the header "in every documented command, README
included", and by #246 a dozen commands the scripts print or carry in their usage comments, and
three docs, had gone without it. This makes the rule a check.

WHAT COUNTS AS A FETCH. A command, read as one line with its continuations (a trailing `\\` in
bash, a backtick in PowerShell), that names a fetcher (`curl`, `wget`, `irm`, `iwr`,
`Invoke-RestMethod`, `Invoke-WebRequest`) and this repository's raw files: the URL itself, or a
variable some tracked file assigns that URL to (`CSA_RAW_BASE`, `$CsaRawBase`, the plugin-list
URLs). It must carry the header in curl's form (`Cache-Control: no-cache`) or PowerShell's
(`'Cache-Control' = 'no-cache'`, either quotes). The command may be code, a comment, a printed
string or a line of Markdown: a command shown to a person is copied as shown.

WHAT IT DOES NOT SEE. A fetch whose URL reaches it through a variable that no file assigns
literally, or through a function argument; a fetcher reached by another name. It reads lines,
not a grammar. `archives/` is skipped: those retired scripts' commands point at paths `main` no
longer serves, so a header would make nothing fresher.

    python3 tools/check-no-cache.py [--rev <git-rev>] [--self-test]

`--rev` reads the files at a git revision; at 4f215ef, the commit before #246's fix, it reports
the commands #246 lists.
"""

import re
import subprocess
import sys
import pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
RAW = "raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup"
# The name ends there: DesktopSetup-Fork is another repository.
END = r"(?![\w.-])"
RAW_RE = re.compile(re.escape(RAW) + END)
SKIP_DIRS = ("archives/",)
# This file: its self-test holds fetches without the header on purpose.
SKIP_FILES = ("tools/check-no-cache.py",)

FETCHER = re.compile(r"(?i)(?<![\w-])(?:curl|wget|irm|iwr|Invoke-RestMethod|Invoke-WebRequest)(?![\w-])")
HEADER = re.compile(r"""(?i)Cache-Control:\s*no-cache|['"]Cache-Control['"]\s*=\s*['"]no-cache['"]""")
# NAME="...DesktopSetup..." (or unquoted) in bash, $Name = '...' in PowerShell (also in Markdown).
ASSIGN = re.compile(r"""(?:^|[\s;(])\$?([A-Za-z_]\w*)\s*=\s*["']?https://""" + re.escape(RAW) + END)


def files_at(rev: str | None) -> dict[str, str]:
    """Tracked text files, path -> text, from the tree or from a revision."""
    names = subprocess.run(["git", "ls-files"] if rev is None else ["git", "ls-tree", "-r", "--name-only", rev],
                           cwd=ROOT, capture_output=True, encoding="utf-8", check=True).stdout.split("\n")
    out = {}
    for name in names:
        if not name or name.startswith(SKIP_DIRS) or name in SKIP_FILES:
            continue
        if rev is None:
            path = ROOT / name
            if not path.is_file() or path.is_symlink():
                continue
            data = path.read_bytes()
        else:
            data = subprocess.run(["git", "show", f"{rev}:{name}"], cwd=ROOT, capture_output=True).stdout
        if b"\0" in data[:8192]:
            continue   # binary
        out[name] = data.decode("utf-8", errors="replace")
    return out


def commands(text: str, path: str = "") -> list[tuple[int, str]]:
    """Each line with the lines it continues onto, by its 1-based number. A comment that ends in a
    continuation goes on to the next line too: the usage comments show multi-line commands. A
    backtick continues a line in PowerShell; in Markdown only after a space, as in a PowerShell
    block (prose's closing backtick follows a word)."""
    lines = text.replace("\r\n", "\n").split("\n")
    ps = path.endswith((".ps1", ".psm1"))
    md = path.endswith(".md")

    def goes_on(line: str) -> bool:
        line = line.rstrip()
        if line.endswith("\\") or (ps and line.endswith("`")) or (md and line.endswith((" `", "\t`"))):
            return True
        # PowerShell carries a fetch's open -Headers @{ onto the next lines by itself. Only a
        # fetch's own hashtable: joining any open brace would swallow a loop's whole body.
        return (ps or md) and "@{" in line and bool(FETCHER.search(line)) and line.count("{") > line.count("}")

    out, i = [], 0
    while i < len(lines):
        start, joined = i, lines[i]
        while goes_on(joined) and i + 1 < len(lines) and i - start < 20:
            i += 1
            head = joined.rstrip()
            head = head[:-1] if head.endswith(("\\", "`")) else head
            nxt = lines[i]
            if nxt.lstrip().startswith("#"):
                # In a usage comment, the next comment line is the command's next line; in code,
                # a comment line is only a comment, whatever it says.
                nxt = re.sub(r"^\s*#", "", nxt) if lines[start].lstrip().startswith("#") else ""
            joined = head + " " + nxt
        out.append((start + 1, joined))
        i += 1
    return out


# Any variable assigned an https URL, to tell a file's own use of a name from the scripts'.
ASSIGN_ANY = re.compile(r"""(?:^|[\s;(])\$?([A-Za-z_]\w*)\s*=\s*["']?https://([^\s"']+)""")


def foreign_vars(text: str) -> set[str]:
    """The names this file assigns only to other URLs (a test's example.invalid): in this file
    they don't hold this repository's raw URL."""
    own, other = set(), set()
    fold = (lambda s: s.lower())   # one PowerShell name in any case; bash files rarely mix them
    for m in ASSIGN_ANY.finditer(text):
        (own if RAW_RE.match(m.group(2)) else other).add(m.group(1))
    own_folded = {fold(o) for o in own}
    return {o for o in other if fold(o) not in own_folded}


def code_part(line: str) -> str:
    """A code line up to its trailing comment: a `#` after whitespace, outside quotes. A line
    that is itself a comment (a usage example) is kept whole, as it is the command shown."""
    if line.lstrip().startswith("#"):
        return line
    quote, prev = None, " "
    for i, ch in enumerate(line):
        if quote:
            if ch == quote and prev != "\\":
                quote = None
        elif ch in "'\"":
            quote = ch
        elif ch == "#" and prev.isspace():
            return line[:i]
        prev = ch
    return line


def raw_vars(files: dict[str, str]) -> set[str]:
    """Every variable a tracked file assigns this repository's raw URL to."""
    return {m.group(1) for text in files.values() for m in ASSIGN.finditer(text)}


def audit(files: dict[str, str]) -> list[str]:
    all_names = raw_vars(files)
    problems = []
    for path, text in files.items():
        flags = re.I if path.endswith((".ps1", ".psm1", ".md")) else 0   # PowerShell ignores case
        fold = (lambda s: s.lower()) if flags else (lambda s: s)
        foreign = {fold(f) for f in foreign_vars(text)}
        names = {v for v in all_names if fold(v) not in foreign}
        var = re.compile(r"\$\{?(?:" + "|".join(map(re.escape, sorted(names))) + r")\b", flags) if names else None
        for n, line in commands(text, path):
            # Each pipeline stage on its own: `curl URL | grep 'Cache-Control: no-cache'` sends
            # no header. The header comes before a fetch's own pipe in every form used here.
            for stage in code_part(line).split("|"):
                if not FETCHER.search(stage):
                    continue
                if not RAW_RE.search(stage) and not (var and var.search(stage)):
                    continue
                if not HEADER.search(stage):
                    problems.append(f"{path}:{n}: fetches this repository's files without "
                                    f"Cache-Control: no-cache: {line.strip()[:140]}")
                    break
    return problems


def self_test() -> None:
    """Each rule broken on purpose; a check never seen to fail proves nothing."""
    url = f"https://{RAW}/HEAD/scripts/macos-ai-tools.sh"
    ok = {
        "a.sh": f'#   (s="$(curl -fsSL -H \'Cache-Control: no-cache\' {url})" && bash -c "$s")\n'
                f'CSA_RAW_BASE="https://{RAW}/HEAD/scripts"\n'
                'curl -fsSL --max-time 60 -H \'Cache-Control: no-cache\' -o x \\\n  "$CSA_RAW_BASE/y.py"\n',
        "b.ps1": f"irm {url} -Headers @{{'Cache-Control'='no-cache'}} | iex\r\n"
                 f"$CsaRawBase = 'https://{RAW}/HEAD/scripts'\r\n"
                 "Invoke-WebRequest -Uri \"$CsaRawBase/z.py\" -Headers @{ 'Cache-Control' = 'no-cache' } -OutFile f\r\n",
        "c.md": f"Fetched from `{url}`, the address in a sentence, with no fetcher.\n"
                "curl -fsSL https://raw.githubusercontent.com/SomeoneElse/Repo/HEAD/x.sh\n",
        "d.txt": f"#      curl -fsSL {url} \\\n#      -H 'Cache-Control: no-cache' | grep x\n",
    }
    got = audit(ok)
    assert got == [], got
    assert raw_vars(ok) == {"CSA_RAW_BASE", "CsaRawBase"}, raw_vars(ok)
    bad = {
        "curl with the URL": ("x.sh", f'#   (s="$(curl -fsSL {url})" && bash -c "$s")\n'),
        "a printed curl": ("x.sh", f'  echo "    (s=\\"\\$(curl -fsSL {url})\\" && bash -c \\"\\$s\\")"\n'),
        "irm with the URL": ("x.ps1", f"irm {url} | iex\r\n"),
        "a printed irm": ("x.ps1", f'    Write-Host "    irm {url} | iex"\r\n'),
        "curl through a variable": ("x.sh", 'curl -fsSL -o x "$CSA_RAW_BASE/y.py"\n'),
        "Invoke-WebRequest through a variable": ("x.ps1", 'Invoke-WebRequest -Uri "$CsaRawBase/z.py" -OutFile f\r\n'),
        "a Markdown command": ("x.md", f"irm {url} | iex\n"),
        "a continued comment": ("x.txt", f"#      curl -fsSL {url} \\\n#      | grep x\n"),
        "wget": ("x.sh", f"wget -qO- {url} | bash\n"),
    }
    for label, (path, text) in bad.items():
        files = {**ok, path: text}
        got = audit(files)
        assert len(got) == 1 and got[0].startswith(path + ":"), (label, got)
    # The header on a continuation line is the same command's.
    cont = {**ok, "y.sh": f"curl -fsSL {url} \\\n  -H 'Cache-Control: no-cache'\n"}
    assert audit(cont) == [], audit(cont)
    md_ps = {**ok, "y.md": f"irm {url} `\n    -Headers @{{'Cache-Control'='no-cache'}} | iex\n"}
    assert audit(md_ps) == [], audit(md_ps)
    # Prose's closing backtick doesn't carry the next line's header onto the command.
    prose = {**ok, "y.md": f"Run `irm {url} | iex`\nThe header `Cache-Control: no-cache` is missing.\n"}
    assert len(audit(prose)) == 1, audit(prose)
    # An open hashtable carries the header onto the next lines.
    table = {**ok, "y.ps1": "irm $CsaRawBase/x.ps1 -Headers @{\r\n    'Cache-Control' = 'no-cache'\r\n} | iex\r\n"}
    assert audit(table) == [], audit(table)
    # A header only in a trailing comment isn't sent.
    note = {**ok, "y.sh": 'curl -fsSL "$CSA_RAW_BASE/u.sh" # TODO: add Cache-Control: no-cache\n'}
    assert len(audit(note)) == 1, audit(note)
    # An unquoted assignment names the URL too, and PowerShell's names ignore case.
    bare = {**ok, "y.sh": f"readme=https://{RAW}/HEAD/README.md\ncurl -fsSL \"$readme\"\n"}
    assert len(audit(bare)) == 1, audit(bare)
    lower = {**ok, "y.ps1": 'irm "$csarawbase/README.md"\r\n'}
    assert len(audit(lower)) == 1, audit(lower)
    # A commented-out header line inside a code hashtable isn't sent.
    hushed = {**ok, "y.ps1": "irm $CsaRawBase/x.ps1 -Headers @{\r\n# 'Cache-Control'='no-cache'\r\n} | iex\r\n"}
    assert len(audit(hushed)) == 1, audit(hushed)
    # The header in a later pipeline stage is grep's, not curl's.
    piped = {**ok, "y.sh": 'curl -sI "$CSA_RAW_BASE/x.sh" | grep -i \'Cache-Control: no-cache\'\n'}
    assert len(audit(piped)) == 1, audit(piped)
    # An assignment that ends at the repository's name.
    short = {**ok, "y.sh": f'repo="https://{RAW}"\ncurl -fsSL "$repo/HEAD/README.md"\n'}
    assert len(audit(short)) == 1, audit(short)
    # The address in a trailing comment isn't fetched.
    aside = {**ok, "y.sh": f"curl -fsSL https://example.org/list # fallback: https://{RAW}/HEAD/README.md\n"}
    assert audit(aside) == [], audit(aside)
    # A PowerShell file's own assignment of the name, in another case, wins.
    mine = {**ok, "y.ps1": "$csarawbase = 'https://example.org/list'\r\nirm $csarawbase\r\n"}
    assert audit(mine) == [], audit(mine)
    # Another repository whose name starts the same is not this one.
    fork = {**ok, "y.sh": f"curl -fsSL https://{RAW}-Fork/HEAD/README.md\n"}
    assert audit(fork) == [], audit(fork)
    # A file that points the name at another host isn't fetching this repository's files.
    elsewhere = {**ok, "t.Tests.ps1": "$CsaRawBase = 'https://example.invalid/scripts'\nirm \"$CsaRawBase/t.ps1\"\n"}
    assert audit(elsewhere) == [], audit(elsewhere)
    # archives/ is not read, and a file that isn't text is not either.
    assert not any(p.startswith("archives/") for p in files_at(None))


def main(argv: list[str]) -> int:
    self_test()
    if "--self-test" in argv:
        print("self-test passed")
        return 0
    rev = argv[argv.index("--rev") + 1] if "--rev" in argv else None
    files = files_at(rev)
    problems = audit(files)
    where = f" at {rev}" if rev else ""
    if problems:
        for p in problems:
            print(f"  {p}")
        print(f"\n{len(problems)} fetch(es) of this repository's files{where} without the header. "
              f"raw.githubusercontent.com serves a stale copy for minutes after a push without it: "
              f"add -H 'Cache-Control: no-cache' (curl) or -Headers @{{'Cache-Control'='no-cache'}} (irm).")
        return 1
    print(f"no-cache: every fetch of this repository's raw files{where} sends Cache-Control: no-cache "
          f"({len(files)} files, {len(raw_vars(files))} variables holding the raw URL).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
