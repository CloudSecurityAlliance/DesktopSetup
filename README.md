# CSA DesktopSetup

**One command takes a CSA laptop from bare to AI-capable** — on macOS and Windows.

Not just the apps. By the time a run finishes, the AI can reach CSA's actual work: your
Zendesk tickets, your Gmail and Calendar, comments on a Google Doc, courses and learners in
Skilljar. That is the point — so the question stops being *"can the AI do this?"* and becomes
*"should we?"* (see [`BUSINESS-CASE.md`](BUSINESS-CASE.md)).

---

## Run this

**macOS** — paste it into Terminal:

```bash
(s="$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/macos-ai-tools.sh)" && bash -c "$s")
```

**Windows** — PowerShell needs one setting changed first
([four short steps](#windows), five minutes, one-time). Then, in a **regular** PowerShell
window:

```powershell
irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-ai-tools.ps1 -Headers @{'Cache-Control'='no-cache'} | iex
```

That is the whole thing. **10–30 minutes**, and it is **safe to re-run any number of times** —
it shows you its plan and asks before it changes anything. Re-running is also how you pick up a
new MCP server later, so this one command stays the answer.

If you come back wanting something narrower — just the CSA layer, or the productivity apps —
see [Other scripts](#other-scripts) at the end. **You do not need it today.**

---

## What a run gives you

Claude Desktop, ChatGPT Desktop, Gemini Desktop and Microsoft Copilot, each kept current by its
own updater; the Claude Code, Codex and Antigravity CLIs (a Gemini CLI
you already have is kept up to date, but no longer added);
1Password (app + CLI); Git and GitHub CLI with your identity configured from your GitHub
profile; Node, Python (via uv), `pandoc` and `typst`; a curated set of Claude Code plugins; and
**four CSA MCP servers** if your GitHub account has CSA-Internal access:

| Server | What the AI can then do |
|---|---|
| `csa-zendesk` | read, triage, comment on and solve support tickets |
| `csa-google-gmail-calendar` | read and send mail, manage calendar events |
| `csa-google-workspace` | read and write Docs, Sheets and Slides, and their comment threads |
| `csa-skilljar` | manage courses, lessons, quizzes, learners and enrolment |

**On a Mac, a rerun also checks how they are registered** — in Claude Code, Claude Desktop, Codex
and Gemini. If a registration points at something that can no longer start (as when Homebrew
upgraded away the Python under a developer's copy of a server), the plan says so, and once you
agree the run points it at the standard install instead, keeping every setting. One that still
works is left as it is. So is a dead one that Claude Code keeps for a single project, or one in
Claude Desktop while it is open; the run says what to do about those. Windows does not do this yet
([#184](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/184)). Before each change the
run copies the config to `.bak-<stamp>` beside it, and **those copies hold the config's
secrets**: the three newest are kept, so delete them once you are happy.

### How long your AI conversations are kept

Claude Code and Gemini CLI delete old conversations after 30 days unless told otherwise. A run sets
that to **at least 90 days**, so you can go back to earlier work. The plan shows what each client
does now.

| Client | What a run does |
|---|---|
| Claude Code | sets `cleanupPeriodDays` to 90 in `~/.claude/settings.json` (or your `CLAUDE_CONFIG_DIR`) |
| Gemini CLI | sets `general.sessionRetention.maxAge` to `90d` in `~/.gemini/settings.json` (or under your `GEMINI_CLI_HOME`) |
| Codex | nothing: it has no such setting, and isn't known to delete sessions by age |
| Antigravity CLI | nothing: it has no such setting, and is reported to keep only its 500 newest conversations, so 90 days can't be promised |

A longer period, automatic deletion turned off, a period set for the whole computer, or Gemini CLI rules
you set without a period are left alone. If you chose a shorter one, you are asked before it is raised,
and pressing Enter leaves it. Settings your
organization manages, or a project's own, can still set a different period, and a run doesn't look there.
One case to know about: if a Gemini CLI project sets a `minRetention` longer than 30 days and up to 90, deletion
is off in that project until a run sets 90 days for you, and then it is on.

**The privacy side:** these are full transcripts, stored unencrypted on your computer, and they can hold
anything you pasted or the AI read. If you work with material that shouldn't stay that long, set a
shorter period in the same place. Every run will ask about it again; press Enter to keep it.

### Sign in to the CSA servers

Setup installs and registers them, but it deliberately does not sign you in. **Until you do, the
Google and Zendesk servers do not work.** The easy way is in Claude Code: say "sign me in to
Gmail" (or Google Workspace, or Zendesk) and follow the link. From a terminal instead, macOS or
Windows, run each of these on its own:

```bash
csa-google-workspace-mcp login      # Drive, Docs, Sheets, Slides
csa-google-gmail-calendar login     # Gmail, Calendar
```

Each opens a browser. Read the consent screen rather than clicking through it: the app name should
be **CSA Google Drive-Docs MCP** or **CSA Google Gmail-Calendar MCP**. If you signed in before
September 2026, run `csa-google-workspace-mcp login --force` once, because the sign-in moved to a
new Google Cloud project. Details in [`docs/mcp-servers.md`](docs/mcp-servers.md#signing-in).

**Zendesk** signs in with one command, the same on macOS and Windows. Typed on its own,
`csa-zendesk auth login` fails: the server gets its settings from its registration, which a
terminal never sees, so the command carries them. Neither is a secret: one is the
`cloudsecurityalliance.zendesk.com` subdomain, the other the OAuth client's public identifier.

```bash
csa-zendesk auth login --subdomain cloudsecurityalliance --mcp-server-identifier csa-zendesk
```

It is one line; paste all of it. If the terminal says `csa-zendesk` is not found, open a new
terminal window: one opened before setup ran does not have it on its path yet. If it says
`unrecognized arguments`, your copy is older than csa-zendesk 0.4.0, so run the update command
under [Updating](#updating) first.

**Skilljar** has no sign-in. It runs on a credential that has to be issued to you; ask Claude Code
to run Skilljar's `check_access` to see what it has and what is missing.

The installer also detects tools installed the wrong way — Claude Code via Homebrew or npm, for
instance — and migrates them to the correct installer, preserving settings.

### macOS — what else it sets up

The command is at the top under [Run this](#run-this). Beyond the list above it installs a base
layer first if it is missing — Xcode CLI Tools, Homebrew, Node/npm, uv (kept current) —
plus the document toolchain that the **document-pipeline** plugin needs to render CSA PDFs:
`pandoc` and `typst`, and three Python packages in `~/.default_venv`: `pyyaml`, `pymupdf`
(held below 2.0, because 2.x brings in onnxruntime, which sends Microsoft telemetry by default)
and `csa-google-workspace`.

**Homebrew on PATH.** On Apple silicon, Homebrew lives in `/opt/homebrew`, which isn't on macOS's
default PATH. Homebrew's installer adds it (`/etc/paths.d/homebrew`) when it can, since mid-2025; a
Homebrew installed before that, or without administrator rights, is on PATH in a new terminal only
if your shell's startup files put it there (the line its installer printed, for example). When nothing your login shell reads puts Homebrew on
PATH, the installer adds Homebrew's line, `eval "$(/opt/homebrew/bin/brew shellenv)"`, to
`~/.zprofile` (or `$ZDOTDIR/.zprofile`, when `~/.zshenv` sets it) and says so; a rerun adds nothing. With another login
shell, or when it can't tell which file zsh reads, it tells you what to add instead. The
work-tools installer does the same.

**`~/.default_venv`** is a link to `~/.default_venv-3.14`, a venv built on the Python below. If you
already had a `~/.default_venv` (a folder, or a link to an older or broken venv), the installer
builds `~/.default_venv-3.14`, points the link at it, and keeps the old one beside it: a folder is
renamed (to `~/.default_venv-3.13`, for instance), and a broken `~/.default_venv-3.14` becomes
`~/.default_venv-3.14.broken-<date>`. Nothing is deleted. It tells you about anything the old
one had that the new one does not, and about onnxruntime left there by an earlier run, with the
command to remove it; it never uninstalls anything itself. `macos-update.sh` repairs an existing
`~/.default_venv` the same way but never creates one.

**Python:** every run makes sure uv's Python 3.14, the standard build, is installed (Homebrew's
`python@3.14` if uv cannot provide it), even when you already have another Python. It adds that
interpreter, plus uv's `python3.14` command in `~/.local/bin`, and changes nothing else: your
`python3`, Homebrew's Pythons and any other uv Python stay as they are. Never the free-threaded
`3.14t`.

> **Why `-H 'Cache-Control: no-cache'`?** It forces a fresh download. Without it a stale copy
> can sit in GitHub's CDN edge cache for a few minutes after a fix ships. Keep the header.

### Windows

Windows needs a one-time PowerShell setup before any script in this repo will run.

> **Not your personal machine?** The execution policy is a security setting. If this is a work
> laptop managed by your IT department, ask them before changing it.

**Step 1 — Check your current policy.** Open PowerShell as Administrator (Windows key, type
`powershell`, right-click **Windows PowerShell**, **Run as administrator**):

```powershell
Get-ExecutionPolicy
```

Note what it says — usually `Restricted` on a fresh install. You will restore this in Step 4.

**Step 2 — Temporarily allow script execution:**

```powershell
Set-ExecutionPolicy RemoteSigned
```

Answer `Y` when it asks.

**Step 3 — Run it.** Close the Administrator window and open a **regular** PowerShell window:

```powershell
irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-ai-tools.ps1 -Headers @{'Cache-Control'='no-cache'} | iex
```

Installs Git, GitHub CLI, Python, Node.js, `pandoc` and `typst` via winget alongside the AI apps
and CLIs, plus `pyyaml` and `pymupdf` for **document-pipeline**. Needs Windows 10/11 and winget.

**Step 4 — Restore the original policy.** Re-open PowerShell as Administrator and set it back to
whatever Step 1 reported:

```powershell
Set-ExecutionPolicy Restricted
```

If you expect to run PowerShell scripts regularly, leaving it at `RemoteSigned` is reasonable.

---

## What happens at the end of a run

The last thing on screen is a short numbered list of what still needs *you*. It is the only part
you have to act on, and it is deliberately last — it used to be buried under ~140 lines of
install output.

Four kinds of item show up:

1. **Restart Claude Desktop** (or another client). A newly registered or repaired MCP server is
   invisible to it until then.
2. **Sign in.** Three of the four servers can do this *in the conversation* — just say
   "sign me in to Gmail" in Claude Code and follow the link. A terminal command is listed as the
   fallback, and the same commands are under
   [Sign in to the CSA servers](#sign-in-to-the-csa-servers).
3. **Something only another person can do** — for example, Skilljar needs a credential issued to
   you.
4. **A CSA server registration it left alone** (macOS) — for example a dead one Claude Code
   keeps for a single project, or one it could not change because Claude Desktop was open. The
   item says what to do, such as "Quit Claude Desktop and run again".

If a server does not appear in Claude Code afterwards, the usual cause is item 1.

---

## Clone a repo and start Claude

Replace `ORG/REPO` with the real org and repository.

```bash
# macOS
(s="$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/clone-and-claude.sh)" && bash -c "$s" -- ORG/REPO)
```

```powershell
# Windows
$env:CSA_REPO='ORG/REPO'; irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/clone-and-claude.ps1 -Headers @{'Cache-Control'='no-cache'} | iex
```

Checks prerequisites, clones to `~/GitHub/OrgName/RepoName`, and tells you how to launch Claude
Code. Safe to re-run: if the repo is already there it pulls instead of cloning.

---

## Updating

### Just the CSA layer — plugins and MCP servers

**This is the one to reach for** when there is a new or updated CSA MCP server. No Homebrew,
winget, npm or pip; it finishes in well under a minute.

```bash
# macOS
(s="$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/macos-plugins.sh)" && bash -c "$s")
```

```powershell
# Windows
irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-plugins.ps1 -Headers @{'Cache-Control'='no-cache'} | iex
```

### Everything

Homebrew/winget, npm globals, pip, Claude Code, and then the CSA layer. Takes a snapshot of every
installed version first, so you can see what changed if something breaks.

```bash
# macOS
(s="$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/macos-update.sh)" && bash -c "$s")
```

```powershell
# Windows
irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-update.ps1 -Headers @{'Cache-Control'='no-cache'} | iex
```

Snapshots land in `~/Library/Logs/CSA-DesktopSetup/` (macOS) or
`%LOCALAPPDATA%\CSA-DesktopSetup\` (Windows), timestamped.

### Or by hand

```bash
# macOS
brew update && brew upgrade     # Homebrew formulas and casks, and the npm inside node@24
npm outdated -g                 # then `npm install -g <package>@latest` for each; npm and corepack only if not Homebrew's
pip install --upgrade pip
claude update                   # Claude Code
```

```powershell
# Windows
winget upgrade --all; npm outdated -g; python -m pip install --upgrade pip; claude update
```

Then `npm install -g <package>@latest` for each package `npm outdated -g` lists. winget upgrades
Node.js, and the npm and corepack inside it.

Not `npm update -g`, on either platform: npm and corepack come with Node, and with Homebrew's
node@24 that command installs a second npm over Homebrew's, one that never runs
([#153](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/153)).

Note that doing it by hand skips the CSA layer entirely — no plugins, no MCP servers.

---

## Other scripts

You almost certainly want [Run this](#run-this) instead — re-running it picks up everything,
including new MCP servers. This section is for the cases where you want to be narrower, and it
spells out both platforms' filenames because there is no single name that covers them.

| I want to… | macOS | Windows | Takes |
|---|---|---|---|
| **Set up a machine** (what [Run this](#run-this) does) | `macos-ai-tools.sh` | `windows-ai-tools.ps1` | 10–30 min |
| Add the productivity apps | `macos-work-tools.sh` | `windows-work-tools.ps1` | +10 min |
| Just the CSA layer — plugins **and MCP servers** | `macos-plugins.sh` | `windows-plugins.ps1` | under a minute |
| Update everything — Homebrew/winget, npm, pip, Claude Code **and** the CSA layer | `macos-update.sh` | `windows-update.ps1` | 5–20 min |
| Clone a CSA repo and start working in it | `clone-and-claude.sh` | `clone-and-claude.ps1` | seconds |

Every one is **idempotent** — safe to re-run, any number of times — and every one shows its plan
and asks before changing anything.

> **The `plugins` scripts are named badly, and we know.** They install and upgrade **every CSA
> MCP server** as well as plugins, so the name undersells them by half. The filenames stay
> because they are in one-liners people have already saved — see
> [ADR-003](DECISIONS-ADR.md).

---

## Work tools (productivity apps)

Optional, and independent of the AI tools.

**macOS** — 1Password, Slack, Zoom, Chrome, Microsoft Office, Git, GitHub CLI. An optional dev
profile adds VS Code, AWS CLI and Wrangler.

```bash
(s="$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/macos-work-tools.sh)" && bash -c "$s")
```

**Windows** — Git, GitHub CLI, 1Password, Slack, Zoom, Chrome, Microsoft Office, with the same
optional dev profile. Needs the execution policy from Step 2 above.

```powershell
irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-work-tools.ps1 -Headers @{'Cache-Control'='no-cache'} | iex
```

The profile is chosen interactively. A non-interactive run always installs core only.

---

## Plugins installed

The AI tools installers and the updaters install a curated set of Claude Code plugins, so CSA
staff can use them immediately and see what is possible. Public plugins install for everyone;
CSA-marketplace plugins install only if your GitHub account can reach the private CSA
marketplaces.

### Process & planning
- **superpowers** — brainstorming, writing-plans, TDD, systematic-debugging, code review, verification, dispatching-parallel-agents, using-git-worktrees
- **feature-dev** — `/brainstorm`, `/write-plan`, `/execute-plan`, `/implement`, `/finish-branch`
- **claude-code-setup** — claude-automation-recommender (scan a repo, recommend hooks/agents/skills)
- **claude-md-management** — `/init` improvements, claude-md-improver
- **session-report** — HTML report of tokens, cache, skills, expensive prompts
- **explanatory-output-style** — toggle: add educational explanations to responses
- **learning-output-style** — toggle: interactive learning with contribution requests

### Software development
- **commit-commands** — `/commit`, `/commit-push-pr`, `/clean_gone`
- **code-review** — `/review`
- **pr-review-toolkit** — `/review-pr`, multi-agent PR review (silent-failure-hunter, type-design-analyzer, pr-test-analyzer, comment-analyzer, code-simplifier)
- **github** — GitHub MCP (issues, PRs, code search, releases, reviews)
- **frontend-design** — polished UI code that avoids generic AI aesthetics
- **playwright** — browser automation and UI testing via Playwright MCP
- **chrome-devtools-mcp** — Chrome DevTools MCP (debugging, performance, a11y, LCP)
- **playground** — single-file interactive HTML explorers
- **typescript-lsp** — TypeScript language server integration
- **security-guidance** — security review and guidance
- **cloudflare** — Workers, Pages, D1/R2/KV, Durable Objects, Agents SDK, Wrangler

### Building Claude apps
- **claude-api** — Claude API / Anthropic SDK (migrations, caching, tool use, batching)
- **agent-sdk-dev** — `/new-sdk-app`, Agent SDK verifiers
- **mcp-server-dev** — build-mcp-server, build-mcp-app, build-mcpb (local .mcpb bundles)
- **plugin-dev** — `/create-plugin`, plugin-structure, command/agent/skill/hook development
- **skill-creator** — create, edit, and benchmark skills
- **pydantic-ai** — Pydantic AI framework

### Business & productivity
- **slack** — `/standup`, `/find-discussions`, `/summarize-channel`, `/draft-announcement`, `/channel-digest`
- **document-skills** — docx, pptx, pdf, xlsx, canvas-design, brand-guidelines, internal-comms, theme-factory, webapp-testing
- **example-skills** — reference implementations of the document skills above

### CSA-specific (installed if you are on CSA-Internal teams)
- **cwe-analysis** — CWE assignment, chains, AI relevance
- **incident-analysis** — OSINT, timeline, impact, defensive recs for cloud/AI incidents
- **nist-ir-8477-mapping** — map between frameworks using NIST IR 8477
- **security-knowledge-ingestion** — convert standards/regs into structured data
- **document-pipeline** — Markdown to a branded, accessible CSA PDF (render, preflight, copy edit, design review). Needs `pandoc` and `typst` — see its README
- **vendor-research** — guided vendor evaluation and procurement decisions
- **csa-spreadsheets** — parse CCM/AICM spreadsheets into JSON, CSV, or Markdown
- **cino-project-tracker** — CINO Airtable project registry
- **audience-lens** — build audience profiles for writing tasks
- **writing-style-forge** — generate writing-style plugins from samples
- **research-initiative-tracker** — CSA research initiative tracking
- **csa-certification-development**, **csa-training-content-development**, **csa-training-design-system** — training & certification workflows

The lists live in [`scripts/csa-plugins.txt`](scripts/csa-plugins.txt) and
[`scripts/csa-plugins-internal.txt`](scripts/csa-plugins-internal.txt) — edit those to change
what installs by default. A list-only change reaches everyone on their next run, with no script
update needed. Disable any single plugin locally with `claude plugin disable <name>`.

---

## Debug mode — when something goes wrong

Re-run the same command with `CSA_DEBUG` set. Everything still prints to screen, and a full
transcript — every command, its output, its exit code, and what the machine looked like — is
written to a file in your home directory. Works on **every** script here.

### macOS

```bash
(s="$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/macos-ai-tools.sh)" && CSA_DEBUG=1 bash -c "$s")
```

`CSA_DEBUG=1` goes **before** `bash`, as a prefix on the same line. That is what makes it reach
the script.

### Windows

> **Paste these one at a time.** Copying both lines together into the console has been observed
> to close the window immediately, before either line runs. Two separate pastes — or the
> single-line form below — both avoid it.

Turn logging on:

```powershell
$env:CSA_DEBUG = '1'
```

Then run the script:

```powershell
irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-ai-tools.ps1 -Headers @{'Cache-Control'='no-cache'} | iex
```

The variable stays set for the rest of that window, so a second run also logs. To stop:

```powershell
Remove-Item Env:\CSA_DEBUG
```

**Or as a single line**, if you would rather paste once:

```powershell
$env:CSA_DEBUG = '1'; irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-ai-tools.ps1 -Headers @{'Cache-Control'='no-cache'} | iex
```

**There is no `-Debug` switch, and both obvious guesses go wrong:**

| what you might type | what actually happens |
|---|---|
| `irm ... --Debug ... \| iex` | fails immediately — *"a positional parameter cannot be found that accepts argument '--Debug'"* |
| `irm ... -Debug ... \| iex` | **runs, and logs nothing.** `-Debug` is a real parameter *on `irm`* — it applies to the download, not to the script `iex` then executes |

Why there is no switch: `irm … | iex` fetches text and executes it, so the script never receives
an argument vector for a flag to arrive in. An environment variable is the only thing that
crosses that boundary — which is also how `NONINTERACTIVE` works.

Either spelling is accepted, since `$env:` is easy to forget. These are **alternatives, not a
sequence** — use one:

```powershell
$env:CSA_DEBUG = '1'
```

```powershell
$CSA_DEBUG = '1'
```

So is any of `1`, `true`, `yes` or `on`, in any case.

### The log

The path is printed at the start and again at the end:

```
~/desktopsetup-YYYYMMDD-HHMMSS.log                 (macOS)
C:\Users\<you>\desktopsetup-YYYYMMDD-HHMMSS.log    (Windows)
```

Readable only by you (mode 0600, or an ACL granting just your account). **One file covers the
whole run**, including the CSA-internal setup that runs as a separate process — so there is only
ever one file to send.

It exists even if the run stops early. A script that refuses to proceed — wrong platform,
running as Administrator, a missing prerequisite — still leaves a log saying which check
refused, because that is exactly when you want one.

Known credential shapes (tokens, client secrets, bearer headers, refresh tokens) are replaced
with `<redacted>` before anything is written, the CSA OAuth client is never captured at all, and
the snapshot records *key names* rather than values. That is a safety net, not a guarantee:
**read the file before you send it to anyone.** The first line of every log says the same.

---

## Contributing

Found a problem? Have a suggestion?

[Open an issue](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/new/choose) — there
are templates for common requests. If you are sending a bug report, a
[debug-mode](#debug-mode--when-something-goes-wrong) log is the single most useful thing to
attach — read it first.

Changing the scripts? [`ENGINEERING.md`](ENGINEERING.md) first, and run `./tools/check-all.sh`.

## License

Apache License 2.0 — see [LICENSE](LICENSE).
