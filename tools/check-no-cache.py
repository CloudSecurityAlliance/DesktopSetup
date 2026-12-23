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
literally, or through a function argument; a fetcher reached by another name; a command YAML
folds together from several lines (`run: >-`), or a PowerShell backtick continuation inside a
workflow's `run:` block. It reads lines,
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


def is_text(data: bytes) -> bool:
    """A file with a NUL byte near its start is binary (an image, an archive)."""
    return b"\0" not in data[:8192]


def select(name: str, data: bytes) -> str | None:
    """A tracked file's text if the guard reads it: not archives/, not this file, not binary."""
    if not name or name.startswith(SKIP_DIRS) or name in SKIP_FILES or not is_text(data):
        return None
    return data.decode("utf-8", errors="replace")


def files_at(rev: str | None) -> dict[str, str]:
    """Tracked text files, path -> text, from the tree or from a revision."""
    names = subprocess.run(["git", "ls-files"] if rev is None else ["git", "ls-tree", "-r", "--name-only", rev],
                           cwd=ROOT, capture_output=True, encoding="utf-8", check=True).stdout.split("\n")
    out = {}
    for name in names:
        if not name or name.startswith(SKIP_DIRS) or name in SKIP_FILES:
            continue   # before reading it
        if rev is None:
            path = ROOT / name
            if not path.is_file() or path.is_symlink():
                continue
            data = path.read_bytes()
        else:
            data = subprocess.run(["git", "show", f"{rev}:{name}"], cwd=ROOT, capture_output=True).stdout
        text = select(name, data)
        if text is not None:
            out[name] = text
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

    def clean(line: str, usage: bool) -> str:
        """The command a line holds: a usage comment's text after its `#`, then either kind up
        to its own trailing comment."""
        return code_part(re.sub(r"^\s*#", "", line) if usage else line)

    out, i = [], 0
    while i < len(lines):
        start = i
        usage = lines[i].lstrip().startswith("#")
        joined = clean(lines[i], usage)
        while goes_on(joined) and i + 1 < len(lines) and i - start < 20:
            i += 1
            head = joined.rstrip()
            head = head[:-1] if head.endswith(("\\", "`")) else head
            nxt = lines[i]
            if nxt.lstrip().startswith("#"):
                # In a usage comment, the next comment line is the command's next line; in code,
                # a comment line is only a comment, whatever it says.
                nxt = clean(nxt, True) if usage else ""
            else:
                nxt = clean(nxt, False)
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
    """A line up to its trailing comment: a `#` after whitespace, outside quotes."""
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


def stages(line: str) -> list[str]:
    """A command line cut at `|`, `||`, `&&` and `;`, except inside a PowerShell `@{ }` (a
    hashtable's own `;`). A bash `{ a; b; }` group is cut: each fetch in it is its own."""
    out, cur, opened, i = [], "", [], 0
    while i < len(line):
        ch = line[i]
        if ch == "{":
            opened.append(line[i - 1:i] == "@")
        elif ch == "}" and opened:
            opened.pop()
        depth = sum(opened)
        if depth == 0 and line.startswith(("&&", "||"), i):
            out.append(cur)
            cur, i = "", i + 2
            continue
        if depth == 0 and ch in "|;":
            out.append(cur)
            cur, i = "", i + 1
            continue
        cur += ch
        i += 1
    out.append(cur)
    return out


# The header held in a variable: $headers = @{ 'Cache-Control' = 'no-cache' } passed as
# -Headers $headers in PowerShell, h='Cache-Control: no-cache' passed as -H "$h" in bash.
HEADER_VAR = re.compile(r"""(?i)\$(\w+)\s*=\s*@\{[^}]*?['"]Cache-Control['"]\s*=\s*['"]no-cache['"]""")
HEADER_STR = re.compile(r"""(?i)(?:^|[\s;(])([A-Za-z_]\w*)=["']Cache-Control:\s*no-cache""")
PASSED_VAR = re.compile(r"""(?i)(?:-Headers|-H|--header)(?:\s+|=)["']?\$\{?(\w+)""")
# Every assignment of a name, to tell one that always holds the header from one reassigned.
ANY_HASH = re.compile(r"(?i)\$(\w+)\s*=\s*@\{")
ANY_STR = re.compile(r"""(?:^|[\s;(])([A-Za-z_]\w*)=["']""")
PRINTF_FETCH = re.compile(FETCHER.pattern + r".*%s")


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
        # Comments stripped first: a commented-out entry isn't in the hashtable.
        bare = "\n".join(code_part(x) for x in text.replace("\r\n", "\n").split("\n"))
        # Held only if every assignment of the name holds the header: a later one without it
        # replaces it (the guard doesn't follow the order).
        holding = HEADER_VAR.findall(bare) + HEADER_STR.findall(bare)
        assigned = ANY_HASH.findall(bare) + [n for n in ANY_STR.findall(bare) if n in holding]
        held = {h.lower() for h in holding if assigned.count(h) == holding.count(h)}
        for n, line in commands(text, path):
            # Each stage on its own: in `curl URL | grep 'Cache-Control: no-cache'` the header is
            # grep's, and in `curl -H ... A && curl B` the first header isn't B's.
            mentions = RAW_RE.search(line) or (var and var.search(line))
            for stage in stages(line):
                if not FETCHER.search(stage):
                    continue
                here = RAW_RE.search(stage) or (var and var.search(stage))
                # Without an address of its own, only printf's format counts: its fetch takes
                # the address from a `%s` the arguments fill. `has_command curl` fetches nothing.
                if not here and ("://" in stage or not mentions or not PRINTF_FETCH.search(stage)):
                    continue
                passed = {v.lower() for v in PASSED_VAR.findall(stage)}
                if not HEADER.search(stage) and not (passed & held):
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
    prose = {**ok, "y.md": f"Run `irm {url}`\nThe header `Cache-Control: no-cache` is missing.\n"}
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
    # One fetch's header doesn't cover the next one in a chain.
    chain = {**ok, "y.sh": 'curl -fsSL -H \'Cache-Control: no-cache\' "$CSA_RAW_BASE/a.sh" && curl -fsSL "$CSA_RAW_BASE/b.sh"\n'}
    assert len(audit(chain)) == 1, audit(chain)
    # A usage example's trailing comment isn't part of the command it shows.
    todo = {**ok, "y.sh": '# curl -fsSL "$CSA_RAW_BASE/a.sh"  # TODO: add Cache-Control: no-cache\n'}
    assert len(audit(todo)) == 1, audit(todo)
    # A comment on a hashtable's opening line doesn't hide the header on the next.
    remark = {**ok, "y.ps1": "irm \"$CsaRawBase/a.ps1\" -Headers @{ # refresh after release\r\n"
                             "    'Cache-Control' = 'no-cache'\r\n}\r\n"}
    assert audit(remark) == [], audit(remark)
    # The header held in a variable, and a hashtable with a second entry.
    held = {**ok, "y.ps1": "$headers = @{'Cache-Control'='no-cache'}\r\nirm \"$CsaRawBase/a.ps1\" -Headers $headers\r\n"
                           "irm \"$CsaRawBase/b.ps1\" -Headers @{'Accept'='text/plain'; 'Cache-Control'='no-cache'}\r\n"}
    assert audit(held) == [], audit(held)
    unheld = {**ok, "y.ps1": "$headers = @{'Accept'='text/plain'}\r\nirm \"$CsaRawBase/a.ps1\" -Headers $headers\r\n"}
    assert len(audit(unheld)) == 1, audit(unheld)
    # Reassigned without the header: the header no longer goes.
    unheld = {**ok, "y.ps1": "$headers = @{'Cache-Control'='no-cache'}\r\n$headers = @{'Accept'='text/plain'}\r\n"
                             "irm \"$CsaRawBase/a.ps1\" -Headers $headers\r\n"}
    assert len(audit(unheld)) == 1, audit(unheld)
    # wget's --header=VALUE form.
    eq = {**ok, "y.sh": "h='Cache-Control: no-cache'\nwget --header=\"$h\" -qO- \"$CSA_RAW_BASE/x.sh\"\n"}
    assert audit(eq) == [], audit(eq)
    assert len(audit(unheld)) == 1, audit(unheld)
    # A file with a NUL byte is binary; archives/ and this file are skipped.
    assert is_text(b"curl x\n") and not is_text(b"curl x\0\n")
    assert select("logo.png", b"\x89PNG\0\0") is None and select("archives/x.sh", b"curl") is None
    assert select("tools/check-no-cache.py", b"x") is None and select("docs/x.md", b"curl") == "curl"
    # printf's format holds the curl and header; its argument, after the `&&` in the format, the base.
    fmt = ("  printf '    (s=\"$(curl -fsSL -H '\"'\"'Cache-Control: no-cache'\"'\"' %s/%s)\" && bash -c \"$s\")\\n' \\\n"
           '      "$CSA_RAW_BASE" "$SCRIPT_LABEL"\n')
    assert audit({**ok, "y.sh": fmt}) == [], audit({**ok, "y.sh": fmt})
    bare_fmt = fmt.replace("-H '\"'\"'Cache-Control: no-cache'\"'\"' ", "")
    assert len(audit({**ok, "y.sh": bare_fmt})) == 1, audit({**ok, "y.sh": bare_fmt})
    # A commented-out entry isn't in the hashtable; bash's header in a variable counts.
    hushvar = {**ok, "y.ps1": "$headers = @{\r\n    'Accept' = 'text/plain'\r\n    # 'Cache-Control' = 'no-cache'\r\n}\r\n"
                              "irm \"$CsaRawBase/x.ps1\" -Headers $headers\r\n"}
    assert len(audit(hushvar)) == 1, audit(hushvar)
    shvar = {**ok, "y.sh": "cache_header='Cache-Control: no-cache'\ncurl -H \"$cache_header\" \"$CSA_RAW_BASE/x.sh\"\n"
                           "curl --header \"$cache_header\" \"$CSA_RAW_BASE/y.sh\"\n"}
    assert audit(shvar) == [], audit(shvar)
    # Each fetch in a bash group is its own; a command that only names curl fetches nothing.
    group = {**ok, "y.sh": '{ curl -fsSL -H \'Cache-Control: no-cache\' "$CSA_RAW_BASE/a.txt"; curl -fsSL "$CSA_RAW_BASE/b.txt"; } | sort -u\n'}
    assert len(audit(group)) == 1, audit(group)
    probe = {**ok, "y.sh": 'has_command curl && curl -fsSL -H \'Cache-Control: no-cache\' "$CSA_RAW_BASE/a.txt"\n'}
    assert audit(probe) == [], audit(probe)
    # Another repository whose name starts the same is not this one.
    fork = {**ok, "y.sh": f"curl -fsSL https://{RAW}-Fork/HEAD/README.md\n"}
    assert audit(fork) == [], audit(fork)
    # A file that points the name at another host isn't fetching this repository's files.
    elsewhere = {**ok, "t.Tests.ps1": "$CsaRawBase = 'https://example.invalid/scripts'\nirm \"$CsaRawBase/t.ps1\"\n"}
    assert audit(elsewhere) == [], audit(elsewhere)
    # The real tree: archives/ is not read; Markdown, scripts and extensionless files are.
    real = files_at(None)
    assert not any(p.startswith("archives/") for p in real)
    assert {"README.md", "ENGINEERING.md", "scripts/macos-ai-tools.sh", ".gitattributes"} <= set(real), sorted(real)[:5]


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
