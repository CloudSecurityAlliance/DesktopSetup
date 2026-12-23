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
SKIP_DIRS = ("archives/",)
# This file: its self-test holds fetches without the header on purpose.
SKIP_FILES = ("tools/check-no-cache.py",)
TEXT = (".sh", ".ps1", ".py", ".md", ".txt", ".yml", ".yaml", ".json", ".psm1", ".bash")

FETCHER = re.compile(r"(?i)(?<![\w-])(?:curl|wget|irm|iwr|Invoke-RestMethod|Invoke-WebRequest)(?![\w-])")
HEADER = re.compile(r"""(?i)Cache-Control:\s*no-cache|['"]Cache-Control['"]\s*=\s*['"]no-cache['"]""")
# NAME="...DesktopSetup..." in bash, $Name = '...' in PowerShell (also inside Markdown code).
ASSIGN = re.compile(r"""(?:^|[\s;(])\$?([A-Za-z_]\w*)\s*=\s*["']https://""" + re.escape(RAW))


def files_at(rev: str | None) -> dict[str, str]:
    """Tracked text files, path -> text, from the tree or from a revision."""
    names = subprocess.run(["git", "ls-files"] if rev is None else ["git", "ls-tree", "-r", "--name-only", rev],
                           cwd=ROOT, capture_output=True, encoding="utf-8", check=True).stdout.split("\n")
    out = {}
    for name in names:
        if not name or not name.endswith(TEXT) or name.startswith(SKIP_DIRS) or name in SKIP_FILES:
            continue
        if rev is None:
            path = ROOT / name
            if not path.is_file():
                continue
            text = path.read_text(encoding="utf-8", errors="replace")
        else:
            text = subprocess.run(["git", "show", f"{rev}:{name}"], cwd=ROOT, capture_output=True,
                                  encoding="utf-8", errors="replace").stdout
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
        return line.endswith("\\") or (ps and line.endswith("`")) or (md and line.endswith((" `", "\t`")))

    out, i = [], 0
    while i < len(lines):
        start, joined = i, lines[i]
        while goes_on(joined) and i + 1 < len(lines):
            i += 1
            joined = joined.rstrip()[:-1] + " " + re.sub(r"^\s*#", "", lines[i])
        out.append((start + 1, joined))
        i += 1
    return out


# Any variable assigned an https URL, to tell a file's own use of a name from the scripts'.
ASSIGN_ANY = re.compile(r"""(?:^|[\s;(])\$?([A-Za-z_]\w*)\s*=\s*["']?https://([^\s"']+)""")


def foreign_vars(text: str) -> set[str]:
    """The names this file assigns only to other URLs (a test's example.invalid): in this file
    they don't hold this repository's raw URL."""
    own, other = set(), set()
    for m in ASSIGN_ANY.finditer(text):
        (own if m.group(2).startswith(RAW) else other).add(m.group(1))
    return other - own


def raw_vars(files: dict[str, str]) -> set[str]:
    """Every variable a tracked file assigns this repository's raw URL to."""
    return {m.group(1) for text in files.values() for m in ASSIGN.finditer(text)}


def audit(files: dict[str, str]) -> list[str]:
    all_names = raw_vars(files)
    problems = []
    for path, text in files.items():
        names = all_names - foreign_vars(text)
        var = re.compile(r"\$\{?(?:" + "|".join(map(re.escape, sorted(names))) + r")\b") if names else None
        for n, line in commands(text, path):
            if not FETCHER.search(line):
                continue
            if RAW not in line and not (var and var.search(line)):
                continue
            if not HEADER.search(line):
                problems.append(f"{path}:{n}: fetches this repository's files without "
                                f"Cache-Control: no-cache: {line.strip()[:140]}")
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
        "d.txt": f"#      curl -fsSL -H 'Cache-Control: no-cache' {url} \\\n#      | grep x\n",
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
    prose = {**ok, "y.md": f"Run `irm {url} | iex`\nthen `curl` it.\n"}
    assert len(audit(prose)) == 1, audit(prose)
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
