# TODO — Code Audit Findings

> ## Start here: open handoffs (updated 2026-12-23)
>
> Picking up work cold, as a new AI session or a person? Each line below is a **handoff issue**:
> the resume point for one piece of work, with its status, a file map, the reasoning, tasks in
> order, known weak points, and what was decided against. Open the one for your work and read
> it before anything else. This file lists findings; the handoffs say what to do next.
>
> | Work | Handoff | First task |
> |---|---|---|
> | **The open backlog, in chunks:** macOS and shared work first, then one ordered Windows list. On 2026-12-23 the maintainer moved the work to the Windows session; what is left for a Mac is in chunk 5 and chunks 6 to 9 | [#220](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/220) | **On Windows:** item 1 of its "The Windows list", with [#184](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/184)'s latest comment. **On a Mac:** the "Left" list in its chunk 5 |
> | **Desktop AI apps:** Claude, ChatGPT, Gemini, Copilot desktop, and the wait before replacing a running app | [#168](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/168) | [#163](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/163): `check-all.sh` is red on a Windows host (the macOS half, #169, was fixed by #189 on 2026-11-11) |
> | **Gemini CLI → Antigravity CLI:** Gemini CLI no longer accepts personal Google sign-in | [#172](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/172) | [#167](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/167): the research is done, and its decisions are on [#171](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/171) (confirmed 2026-12-23): `agy` replaces Gemini CLI on new installs |
> | **Python 3.14 on Windows:** #179's Windows halves (the CSA Python resolver, the gate `.ps1` rebuild, document deps), and Plan 2's registration audit and repair: tasks 1W, 4W, G1W, G2W and 6W in [`plans/2026-11-12-registration-repair-windows.md`](plans/2026-11-12-registration-repair-windows.md). macOS ships first by the CINO's D3, *"Ship macOS first (Recommended)"* (2026-11-13), so Windows has no registration repair until then (P1 below) | [#184](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/184) | first the `pymupdf` pin from its 2026-11-11 comment (item 1 of #220's Windows list), then measure `Py_GIL_DISABLED` and uv's build preference on Windows before writing code (task 1 of #184) |
> | **Everything that needs a Mac** | [#119](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/119) | read its latest comment first |
>
> Before starting, run `git pull`, `gh issue list` and `gh pr list`: a handoff is a snapshot, and
> another session may have moved things since. When a handoff's work is finished, close its issue
> and remove its row here.

Audit performed 2026-02-24. Issues grouped by priority.

**Citations name a function, never a line number.** The original `file:line` citations rotted
within months — C2 pointed 243 lines away, at unrelated code about the same topic, which is worse
than no citation because it looks right. A function name survives edits; a line number does not.
`tools/check-todo-citations.py` enforces this and verifies every cited function still exists (#70).

> **On a Mac?** [#119](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/119) is the
> single index of everything that needs one — the macOS findings below (C2, H1, H2, H3, H4), the
> issues that have always needed a Mac (#56, #78, #81, #82, #93), the parity gaps the Windows
> work *created*, and a section naming what is **not** macOS work so nobody re-derives it.
>
> **Read its latest comment first (2026-10-02).** Windows is closed out — its handoff,
> [CSA-Plugins#130](https://github.com/CloudSecurityAlliance-Internal/CSA-Plugins/issues/130),
> is closed with all criteria met, and all four server suites now pass on Windows. What that
> leaves for a Mac is **412 lines of POSIX code changed in one day and never run there**: 282 in
> CSA-Plugins, where `register_other_clients` registers every server with Codex and Gemini and
> has only ever been `bash -n`'d, and 130 across three `macos-*.sh`, including the #100 summary
> fix — which was reported *on* macOS and is unverified there. Its 2026-10-25 comment adds the
> five macOS checks the desktop-app work (#162) brings.
>
> **On Windows?** The desktop-app work's Windows checks were done in
> [#161](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/161), closed 2026-10-26
> with its measurements in the comments. What is still unmeasured on Windows is task 4 of
> [#168](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/168).

---

## Critical

- [x] **C1 — Claude Code re-installs on every run** (`macos-ai-tools.sh`, `install_claude`)
  Added `has_command claude` guard to skip the installer when already installed and no migration is needed.

- [x] **C2 — Word-splitting in pip upgrade loop** (`macos-update.sh`, `update_pip`)
  Fixed incidentally by [#187](https://github.com/CloudSecurityAlliance/DesktopSetup/pull/187): `update_pip` now reads tab-separated `name version latest` lines with `while IFS=$'\t' read -r name ver latest; do … done <<< "$upgrades"`, skips blank names, and passes each name quoted, so there is no word-splitting.

---

## High

- [x] **H1 — `pgrep -x claude` may not detect running Claude Code** (`macos-ai-tools.sh`, `check_running_tools`)
  Needs verification on macOS: if the native installer puts a real binary at `~/.local/bin/claude`, `-x` works fine. If it runs as a Node.js process, the process name would be `node` and the check misses it. If broken, fix is `pgrep -f "\.local/bin/claude"`.

  **Update 2026-10-01 — the Windows twin is fixed (#109), and this is now a narrower, better-specified job.** Identifying by name was wrong for three reasons, all measured on Windows and all applying here:
  1. **The name is not the identity.** The Windows check looked for `claude`/`codex`/`gemini` and never looked for **Claude Desktop**, which was the parent of all eight CSA MCP server processes. It enumerated the tools that were not holding anything and omitted the one that was.
  2. **The name is not even stable.** `Get-Process -Id 45752` reported `ProcessName = claude.exe.old.1790878548618.45752` — Claude Code's own updater had renamed its running image — while `Path` stayed correct. A query *by name* also reports back the name asked for, so it cannot reveal that it matched something else.
  3. **The check must never name its own ancestors.** The one-liner is routinely run *from* one of these clients, so "close Claude Code" is advice that cannot be followed. On Windows this is now structural, via a bounded walk up `ParentProcessId`.

  So the macOS fix is not just `-x` → `-f`; it is: match on the **bundle/binary path** (`/Claude.app/`, `/ChatGPT.app/`, `/.local/bin/claude`), add the two desktop apps, and **exclude `$$` and its ancestors** — `pgrep -f` will otherwise match this very script, and `clone-and-claude.sh` contains "claude" in its own name. Windows also dropped the `Continue anyway?` prompt, because it fired on every run over a risk that is rare and now handled precisely mid-run; the macOS prompt has even less justification, since a running binary *can* be replaced there and the destructive case does not exist at all.

  **Deliberately not shipped blind.** `pgrep` and `ps -o ppid=` are both absent from Git Bash, so none of this is exercisable from the Windows box — and this repo's own position is that a platform you cannot run is a platform whose green result means nothing. Needs someone on a mac.

  **Update 2026-10-25 — half of the matching now exists** (`macos-ai-tools.sh`, `app_running`, from #162). It answers "is this app running?" by bundle path, for this user, counting only the main executable (`Contents/MacOS/`). Agents and helpers are excluded because launchd can keep them alive; that function's comment has the measurements. It is tested by `tests/test_desktop_apps.py`. So the H1 fix can call it once per bundle rather than invent a second matcher. The desktop apps to add are now **four**: Claude, ChatGPT, Gemini (`/Applications/Gemini.app`, checked by bundle id, since MacPaw's cleaner has the same name) and Copilot (`copilot_app_path`). Still H1's own job: the CLIs (`~/.local/bin/claude` and the npm-installed codex and gemini) and excluding `$$` and its ancestors. #119's 2026-10-25 comment lists the matching macOS check.
  To verify: start a `claude` session, then in another terminal run `ps aux | grep claude` and check the process name in column 11 (the COMMAND column). If it shows `node` rather than `claude`, apply the fix.

  **Fixed in [#197](https://github.com/CloudSecurityAlliance/DesktopSetup/pull/197) (2026-11-12, measured on a Mac).** The native Claude Code is a real binary, not `node`, so `pgrep -x claude` did find it; the defect was the name itself. `pgrep -x` matches argv[0], `pgrep -x codex` called ChatGPT.app's bundled codex and the CLI's daemon "Codex CLI", and a run from Claude Code named that session. `running_ai_clients` now reads each executable from `lsof -d txt` (bounded at 5 s, and saying so when lsof gives no answer), `csa_ancestor_pids` excludes `$$` and its ancestors, and `check_running_tools` asks nothing. Same clients as Windows: Gemini Desktop and Copilot are **not** added (they run no CSA server, the reason Windows dropped its Gemini rule in #161), nor the Gemini CLI (it runs as `node`). Tested by `tests/test_running_clients.py`, with the old check as a control.

- [x] **H2 — Missing `has_command brew` guard in Git plan display** (`macos-work-tools.sh`, `preflight`)
  On a fresh machine, `brew list --formula git` is called before Homebrew is installed, causing the plan to show "upgrade to Homebrew version" instead of "install via Homebrew". Add `has_command brew &&` to the condition.
  **Invalid, checked 2026-11-12 ([#197](https://github.com/CloudSecurityAlliance/DesktopSetup/pull/197), no code change).** The guard changes nothing: without brew, `brew list` already fails inside the condition, silently. The plan says "upgrade to Homebrew version" because `/usr/bin/git` is on every Mac, and that is true: `install_formula` brew-installs git over Apple's. Reproduced with only a `git` on PATH: the same line with and without the guard.

- [x] **H3 — Preflight shows outdated packages from stale Homebrew index** (`macos-update.sh`, `preflight`)
  `brew outdated` runs in `preflight()` before `brew update`, so the plan shown to the user may not match what actually gets upgraded. Run `brew update` before the preflight display, or add a note that the list is cache-based.
  **Half valid; the real cases fixed in [#197](https://github.com/CloudSecurityAlliance/DesktopSetup/pull/197) (2026-11-12).** `brew outdated` is a Homebrew auto-update command (since 4.0.7), but that is two refreshes (measured on 7.0.13): the API index for homebrew/core and homebrew/cask after 450 s, so those rows are current; the git repositories, third-party taps included, only after a day, so a tap's formulae can be a day behind `update_brew`'s `brew update`. With `HOMEBREW_NO_AUTO_UPDATE` set, neither happens. The plan (`brew_outdated_plan`) now names the third-party taps when there are any, or says the list is from the cache. Tested by `tests/test_brew_outdated_plan.py`.

- [x] **H4 — Codex cask migration detection is dead code** (`macos-ai-tools.sh`, `detect_migrations`, `migrate_codex`)
  No Homebrew cask named `codex` exists for the OpenAI Codex CLI. `brew list --cask codex` never matches, so migration never fires. Also missing: a `brew list --formula codex` check for a formula install.
  **Half valid; fixed in [#197](https://github.com/CloudSecurityAlliance/DesktopSetup/pull/197) (2026-11-12).** A `codex` cask does exist: homebrew-core's formula moved to homebrew-cask on 2025-10-17, so the cask check was live. The formula check was missing, and an installed formula's keg is not moved by that migration (measured: a Cellar keg is found by `--formula`, missed by `--cask`). `detect_migrations` now checks both and `migrate_codex` uninstalls the one found. Tested by `tests/test_codex_migration.py`.

- [x] **H5 — `.zshrc` PATH modification not idempotent** (`macos-ai-tools.sh`, `install_claude`)
  Exact-string grep `'export PATH="$HOME/.local/bin:$PATH"'` misses quoting variants, causing a duplicate `export PATH=` line to be appended on every re-run. Change to `grep -qF '.local/bin'`.
  **Already fixed, found while re-anchoring (2026-09-15):** both the `.zprofile` and `.zshrc` checks in `install_claude` now use `grep -q '\.local/bin'`, a substring match — the fix described above. The item had been left open after the code changed, which is the same rot as the line numbers.

---

## Medium

- [x] **M1 — Uses `python` instead of `python3`** (`macos-update.sh`, `update_pip`, `snapshot`)
  macOS 12.3+ removed the `python` shim. If the user only has `python3`/`pip3`, JSON parsing silently fails (`|| true`) and all pip upgrades are skipped with no warning. Try `python3` first, fall back to `python`.

- [x] **M2 — Wrong banner text in `macos-ai-tools.sh`** (`macos-ai-tools.sh`, `main`)
  Banner reads "macOS Development Setup" — should be "macOS AI Tools Setup" to match the script header comment. Copy-paste error.

- [x] **M3 — `brew upgrade node` runs unconditionally** (both install scripts, `install_node`)
  Prints "Upgrading Node.js" even when Node is already current. Minor UX issue; `brew upgrade` on a current package just warns and exits cleanly.

---

## Platform gaps

- [ ] **P1 — The CSA MCP registration audit and repair runs on macOS only** (`macos-ai-tools.sh`, `macos-update.sh`, `macos-plugins.sh`, `csa_registrations_preview`, `repair_csa_registrations`)
  The three macOS entry points list every registration of the four CSA MCP servers in the plan, re-point a dead one after consent, and hold the server check until D5 is answered ([ENGINEERING.md → Registration audit and repair](ENGINEERING.md#registration-audit-and-repair)). **No Windows script runs any of it.** On Windows, a dead registration stays dead and unreported, as before Plan 2, and the `.py` answers `not audited: Windows support is #184 (Task 1W)` for every client there. This is a deliberate one-sided ship, the CINO's D3 of 2026-11-13, verbatim *"Ship macOS first (Recommended)"*. It is **not** declared `PLATFORM_ONLY`, and `check-parity.py` cannot see it, because the calls sit inside `setup_csa_internal_tools` rather than `main()`. What keeps it visible: this item, [#184](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/184), and the per-case SKIP of `wiring_windows_twin_exists` in `tests/test_mcp_registrations.py`, which turns into a pass once all three `.ps1` define `Show-CsaRegistrationsPreview` and `Repair-CsaRegistrations`. The work is tasks 1W, 4W, G1W, G2W and 6W in [`plans/2026-11-12-registration-repair-windows.md`](plans/2026-11-12-registration-repair-windows.md), on a real Windows machine.

---

## Tier-2 (Ubuntu) — deferred, decide later

Both of these are credential-policy questions more than engineering ones, so they are parked
rather than half-built. Scope and package traps are settled (see #57); these are what remains.

- [ ] **T1 — Headless authentication for tier 2.** `gh auth login`, `claude` login and MCP
  `/mcp` OAuth all assume a browser and a person, so none of them work on a VM an agent is
  driving. This is the wall the weekly sweep routine is parked behind
  ([`docs/periodic-sweep.md`](docs/periodic-sweep.md)). Options not yet weighed: device-code
  flows where the tool supports one, injected long-lived tokens, or a credential-provisioning
  step outside the installer. **Deferred deliberately** — picking a mechanism commits CSA to a
  credential posture, and that is not a decision to make as a side effect of writing a script.

- [ ] **T2 — AWS credentials on a headless box.** Several viable routes and no comparison yet:
  the AWS CLI's own configuration, static API keys, AWS SSO (another browser flow), or — most
  promising — an **EC2 instance role**, since [DEC-006](https://github.com/CloudSecurityAlliance-Internal/CINO-Engineering/blob/main/DECISIONS.md)
  already mandates IAM-first with no stored credentials. If tier-2 VMs run inside AWS, the
  instance role solves this *by construction* and much of T1 with it — but that would make
  "runs in AWS" a tier-2 requirement, which is exactly the kind of constraint worth choosing on
  purpose rather than discovering. Blocks Terraform state access (S3 + locking) either way.

Related and also unspecified: `ansible-galaxy` collections (`amazon.aws` is not installed by
installing Ansible), 1Password service accounts (`OP_SERVICE_ACCOUNT_TOKEN`) for headless secret
access per DEC-011, git identity/signing on an ephemeral VM, and whether tier 2 wants an update
path at all or should only ever be provisioned from cold.

---

## Security Audit Findings

Audit performed 2026-02-24.

### Critical (Security)

- **SEC-C1 — `curl | bash` for Claude Code installer** (`macos-ai-tools.sh`, `install_claude`) — WONT FIX
  Following the official Claude Code install pattern. Same trust model as the Homebrew installer.

- **SEC-C2 — Homebrew installer fetched from `HEAD` with no integrity check** (`macos-work-tools.sh`, `macos-ai-tools.sh`, `install_homebrew`) — DOCUMENTED CONCERN
  Using the official command from https://brew.sh/. Risk acknowledged: a compromise of the Homebrew GitHub repo or GitHub's raw CDN would affect all machines running this script. Keep `main` branch reviewed and avoid merging untested code.

### High (Security)

- **SEC-H1 — `eval "$(brew shellenv)"` trusts output of an unverified binary** (all three scripts, `ensure_brew_in_path`) — WONT FIX
  If a local binary has been replaced, the machine is already fully compromised.

- **SEC-H2 — `~/.local/bin` prepended to PATH before directory integrity is verified** (`macos-ai-tools.sh`, `install_claude`) — WONT FIX
  If a malicious binary is already in the user's home directory, the machine is already compromised.

### Medium (Security)

- **SEC-M1 — Bootstrap commands fetch from `HEAD`** (all three script headers) — DOCUMENTED CONCERN
  Following the same pattern as the official Homebrew docs. Keep `HEAD` in sync with tested/reviewed commits; avoid merging untested code to `main`.

- **SEC-M2 — Root check bypassable via `/.dockerenv` file** (all three scripts, the top-level Preconditions section) — WONT FIX
  Creating `/.dockerenv` requires root — if an attacker has root, the machine is already compromised.

- **SEC-M3 — Snapshot log files are world-readable** (`macos-update.sh`, `snapshot`) — DOCUMENTED CONCERN
  macOS home directory permissions protect these files on a standard single-user machine. Only a concern on shared multi-user systems, which is not the target environment.

## Guard layer

- **G1 — Two checkers carry no self-test** (`tools/check-duplication.py`,
  `tools/check-paste-safety.py`) — **DONE 2026-10-02**,
  [#144](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/144)
  [ADR-005](DECISIONS-ADR.md) requires a guard to break its own rule on purpose, and nine of
  eleven comply. These two are the oldest and predate the rule rather than being excused from
  it. The reason it matters is on the record twice over: #71 and #72 were both guards that ran,
  passed, and could not have failed, and `check-powershell-native.py` has a self-test precisely
  because two separate bugs once made it print *"all native calls are guarded"* no matter what.
  `check-duplication.py` is the higher priority of the two — its first run found twelve
  already-drifted functions, so it is doing real work and nothing proves it still can.
  Found while correcting a claim in `GOALS.md` that said *each* checker self-tests.
  Closed: four mutations caught in `check-duplication.py` (comments treated as behaviour, the
  read gaining `errors=`, brace matching lost, a stale `PER_SCRIPT` entry) and three in
  `check-paste-safety.py` (comments counted as commands, a single command flagged, the fence
  language ignored). The `errors=` one is the hazard that mattered: it is asserted against the
  file's own source, because `behaviour()` takes a string and no string-level test can reach
  the decoding.
