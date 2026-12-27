# Decision Log — ADR

Technical decisions local to this repository. Cross-project decisions live in
[CINO-PE `DECISIONS.md`](https://github.com/CloudSecurityAlliance-Internal/CINO-Platform-Engineering/blob/main/DECISIONS.md)
and are referenced here rather than restated.

Status: Proposed | Active | Implemented | Superseded by ADR-NNN | Deprecated

```
ADR-001: main IS the release; there is no staging branch — Active — 2026-10-02
ADR-002: Target Windows PowerShell 5.1, not 7 — Active — 2026-10-02
ADR-003: The *-plugins filenames stay, despite being misleading — Active — 2026-10-02
ADR-004: One source of repo facts; CLAUDE.md and AGENTS.md are pointers — Active — 2026-10-02
ADR-005: A guard encodes the mistake it was written for, and self-tests — Active — 2026-10-02
ADR-006: Exit 77 means "could not run here", counted apart from passes — Active — 2026-10-02
ADR-007: Install PowerShell 7, then make it the standard for new Windows tools — Superseded by ADR-008 — 2026-12-02
ADR-008: Never install PowerShell; support 5.1 and 7, whichever the person runs — Active — 2026-12-24
```

Entries are inline rather than one file per decision. csa-skilljar uses a `DECISIONS-ADR/`
directory, which is right at seventeen entries and premature at six — the
[core principle](https://github.com/CloudSecurityAlliance-Internal/CINO-Platform-Engineering/blob/main/CORE-PRINCIPLE.md)
is that structure follows the experience that fills it. Split this when it becomes hard to read,
not before.

**ADR-001 to ADR-006 are dated 2026-10-02 because that is when they were written down, not when
they were made.** Each was a working decision taken earlier and visible in the record; this file
is the first place they are stated. Where the original change is identifiable it is linked.

---

## ADR-001: `main` IS the release; there is no staging branch

**Status:** Active · **Date:** 2026-10-02 (practice since the first documented one-liner)

**Context.** Every documented install path is `curl`/`irm` against
`raw.githubusercontent.com/.../HEAD/scripts/...`, and the internal-setup fetch
(`gh api repos/.../contents/internal-setup/$name`) pins no ref either. A merge is live to the
next person who runs it.

**Decision.** Accept that and make it explicit everywhere, rather than introducing a release
branch or tags.

**Rationale.** A second branch needs a second set of documented URLs, and the record shows people
already struggle to choose between the scripts that exist —
[#89](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/89) is an entire issue about
somebody taking the slow path because the fast one was misnamed. Adding "and which branch" to
that choice makes it worse. The honest alternative is to make `main` trustworthy.

**Rejected alternatives.**
- *A `release` branch the one-liners point at.* Not wrong in general — it is how most software
  ships — but unwarranted here: it doubles the URL surface for a consumer who is pasting one
  line into a terminal, and the thing being protected is a shell script, not a deployed service.
- *Git tags with versioned URLs.* Same objection, plus it puts the burden of knowing the current
  version on the person least able to look it up.

**Consequences, paid.** `main` carried a red test suite for six commits
([#132](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/132)). The mitigations that
follow from this ADR: CI gates every PR, and
[#113](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/113) exists so a person can
say which version they ran. See [FRICTION-006](FRICTION.md).

## ADR-002: Target Windows PowerShell 5.1, not 7

**Status:** Active · **Date:** 2026-10-02

**ADR-007 amended this on 2026-12-02 and was superseded on 2026-12-24 by
[ADR-008](#adr-008-never-install-powershell-support-51-and-7-whichever-the-person-runs).** This entry
governs again in full: every script runs under 5.1, and also under 7 for the person who has it.

**Context.** Windows 11 ships Windows PowerShell 5.1. PowerShell 7 is an optional install and
this installer does not perform it.

**Decision.** Every `.ps1` here must parse and run under 5.1. CI runs the PowerShell jobs under
both `powershell` (5.1) and `pwsh` (7), as separately named steps.

**Rationale.** The scripts' job is to bootstrap a machine that has nothing yet. Requiring a
shell in order to run the installer that installs things is circular. And the failure mode is
not graceful: 7-only syntax — a ternary, `??`, `?.`, `&&` — fails at **parse** time, so the
whole file is dead rather than one branch of it.

**Rejected alternatives.**
- *Install PowerShell 7 first.* Circular, as above, and adds a reboot-shaped step to a flow
  whose selling point is one command.
- *Write for 7 and document the requirement.* Tried implicitly and it failed silently: a
  behaviour suite in the sibling CSA-Plugins repo ran under `pwsh` while its scripts run under
  5.1, contained a ternary, and therefore **all 41 of its checks had never once executed on the
  runtime they protect** — with CI green throughout.

**Consequences.** `tools/check-powershell-native.py` enforces it, including the four 7-only
syntax forms, with a self-test that breaks each rule on purpose. Non-obvious 5.1 facts are
documented in `ENGINEERING.md`: `Sort-Object` is not stable (`-Stable` is 7-only),
`Set-Content -Encoding utf8` writes a BOM.

## ADR-003: The `*-plugins` filenames stay, despite being misleading

**Status:** Active · **Date:** 2026-10-02 ·
**Change:** [#139](https://github.com/CloudSecurityAlliance/DesktopSetup/pull/139)

**Context.** `macos-plugins.sh` and `windows-plugins.ps1` install plugins **and** every CSA MCP
server. Every string that named them said "plugins", which is why
[#89](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/89) was filed.

**Decision.** Rename the user-facing strings — header, banner, README, prompts — to say "CSA
plugins **and MCP servers**". Leave the filenames alone, and say in each header why the name
disagrees with the content.

**Rationale.** Per ADR-001, the filenames are in documented one-liners that fetch `HEAD`. A
rename breaks every copy of those URLs in a chat log, a bookmark or somebody's notes, and the
forwarder that would keep them working is a seventh and eighth script for
`check-duplication.py` to police. The issue itself called a rename a judgement call that fixing
the strings might make unnecessary.

**Rejected alternatives.**
- *Rename to `*-csa-sync` with a thin forwarder at the old path.* The honest option, and
  reconsider it if the naming still confuses someone after #139. Deferred, not refused.
- *A separate "MCP servers only" script.* Refused outright in #89: the plugin work is fast, both
  halves come from the same gate-repo access check, and the saving is measured in seconds.

## ADR-004: One source of repo facts; `CLAUDE.md` and `AGENTS.md` are pointers

**Status:** Active · **Date:** 2026-10-02 ·
**Context:** [#115](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/115)

**Context.** An `AGENTS.md` was briefly published that was a mechanical `Claude` → `Codex`
substitution of `CLAUDE.md`. It renamed things that were never Claude — *"AI coding CLIs (Codex,
Codex, Gemini)"*, *"`Codex update`"*, *"Codex Desktop"* — and was actively misleading about what
these scripts install, in a public repository. Measured afterwards: `CLAUDE.md` was 368 lines, of
which **36** named Claude at all.

**Decision.** `ENGINEERING.md` holds the repo's facts, agent-neutral, naming each tool by its
real name. `CLAUDE.md` and `AGENTS.md` are short pointers carrying only what is specific to
their reader. `README.md` addresses humans arriving at the repository.

**Amended 2026-11-10 by CINO-Engineering
[DEC-033](https://github.com/CloudSecurityAlliance-Internal/CINO-Engineering/blob/main/DECISIONS.md#dec-033-agentsmd-is-the-instruction-file-claudemd-and-geminimd-are-one-line-pointers-never-full-files).**
`AGENTS.md` is now the one instruction file every agent loads, and `CLAUDE.md` and `GEMINI.md`
are one-line pointers to it (`@AGENTS.md`, `@./AGENTS.md`). The rest stands: `ENGINEERING.md`
holds the facts, and `AGENTS.md` carries only the rules and traps. The second rejected
alternative below is now the layout. Its objection no longer applies: `CLAUDE.md` is still the
small file Claude Code loads automatically, and it now imports `AGENTS.md`.

**Rationale.** Roughly 90% of the content belongs to whoever is editing, not to one assistant.
This repository has `tools/check-duplication.py` precisely because duplicated content drifts
silently, and that argument applies to its own documentation at least as strongly — a drifting
instruction file is worse than drifting code, because nothing runs it.

**Rejected alternatives.**
- *Two complete standalone documents.* Reads better for whoever lands first, and that is a real
  benefit. Rejected because it puts two copies of "`main` is the release", the 5.1 hazards and
  the parity contract in one repository, which is the failure
  [#111](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/111) is about.
- *`AGENTS.md` canonical, `CLAUDE.md` the pointer.* Identical content; rejected only because
  `CLAUDE.md` is what Claude Code loads automatically, which argues for it being the cheap file
  rather than the expensive one.

## ADR-005: A guard encodes the mistake it was written for, and self-tests

**Status:** Active · **Date:** 2026-10-02

**Context.** Eleven checkers in `tools/` and ten test files in `tests/`. The temptation with a
growing guard layer is to write general-purpose linting.

**Decision.** A new guard is added only for a mistake that actually shipped, it names the issue
in the file, and it carries a self-test that breaks its own rule on purpose. Where possible it is
validated against the commit where the real defect lived, not only against a synthetic fixture.

**Rationale.** This is [`ZERO-DEFECT.md`](https://github.com/CloudSecurityAlliance-Internal/CINO-Platform-Engineering/blob/main/ZERO-DEFECT.md)
applied locally, and it is also the bus-factor mitigation in [`RACI.md`](RACI.md): the rules are
inherited with the code rather than held by the author. The self-test requirement is not
ceremony — [#71](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/71) and
[#72](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/72) are both guards that ran,
passed, and could not have failed.

**All eleven comply as of 2026-10-02.** `check-duplication.py` and `check-paste-safety.py`
were the two oldest and predated the rule; closed in
[#148](https://github.com/CloudSecurityAlliance/DesktopSetup/pull/148), which also made
`check-duplication.py` report a stale `PER_SCRIPT` entry — until then it was the only allowlist
in `tools/` that could rot in silence.

**Rejected alternatives.**
- *An off-the-shelf linter instead.* `shellcheck` and `PSScriptAnalyzer` both run, and neither
  knows that `Sort-Object` is unstable on 5.1 or that a plan must cover what `main()` does. The
  specific rules are the point; the general ones are already covered.
- *Guards without self-tests.* Cheaper per guard and the thing that produced #71 and #72.

**Consequences.** Validating against history has repeatedly found *more* than predicted:
`check-plan-covers-steps.py`, run against the commit before #76, reported the two steps the
issue predicted plus the missing "Internal MCP servers" row in six scripts — the defect found by
hand three weeks later in #99 and #101.

## ADR-006: Exit 77 means "could not run here", counted apart from passes

**Status:** Active · **Date:** 2026-10-02

**Context.** Several checks cannot run on every platform: a PowerShell-only hazard scan on a
Mac, a BOM-byte test under PowerShell 7, a diff-scoped check with no base ref.

**Decision.** Such a check exits **77**. `tools/check-all.sh` counts those separately from
passes, and **names them** in its summary.

**Rationale.** A check that could not run has not passed, and conflating the two makes a gate
look stronger than it is. The naming half was added after a bare `1 check(s) SKIPPED` proved to
be a number people read past.

**Rejected alternatives.**
- *Exit 0 with a printed note.* What most suites do, and it makes "passed" mean two different
  things.
- *Exit non-zero.* Correct in spirit and unusable in practice — it fails the suite for everyone
  on the other platform, and a check that fails during normal work gets commented out
  ([#72](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/72) records that
  reasoning).

**See also.**
[`a-green-check-is-only-evidence-about-what-it-ran-on`](https://github.com/CloudSecurityAlliance-Internal/CINO-Platform-Engineering/blob/main/insights/a-green-check-is-only-evidence-about-what-it-ran-on.md),
practice 2.

## ADR-007: Install PowerShell 7, then make it the standard for new Windows tools

**Status:** Superseded by [ADR-008](#adr-008-never-install-powershell-support-51-and-7-whichever-the-person-runs), never built ([#217](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/217)) · **Date:** 2026-12-02

**Context.** [ADR-002](#adr-002-target-windows-powershell-51-not-7) kept PowerShell 7 out because
needing a shell to run the installer looked circular. It isn't: the 5.1 that ships with Windows 11
can run `winget install --id Microsoft.PowerShell --source winget`. Claude Code on Windows also
uses PowerShell 7 when it is installed and falls back to 5.1, and direnv's PowerShell hook needs
7.2 or later ([#215](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/215)).

**Decision (maintainer).** Two stages:

1. The Windows installer adds PowerShell 7 and the updater keeps it current. Every existing script
   still parses and runs under 5.1.
2. Once stage 1 works on real computers, new Windows tools may require 7, started by a small script
   that runs on 5.1 and makes sure 7 is there. Existing scripts move only when they are being
   reworked anyway.

**Rationale.** Stage 1 gives users the benefit without changing the runtime of any script that
already works. The 5.1 facts in `ENGINEERING.md` were expensive to learn, and they still apply to
every script that runs there.

**Rejected alternatives.**
- *Require 7 for everything now.* It means retesting every Windows script for little that users
  would notice, and the first script to run has to work on 5.1 regardless.
- *Stay on 5.1 only.* It keeps Claude Code on the older shell and rules out direnv on Windows.

**Consequences.** Two PowerShells sit side by side, each with its own profile file, so anything
added to a profile has to go in both. The failure recorded in ADR-002 (41 checks that never ran on
the runtime they protected) can now happen in either direction, so before stage 2 the checks must
know which version each script targets.

## ADR-008: Never install PowerShell; support 5.1 and 7, whichever the person runs

**Status:** Active · **Date:** 2026-12-24 · supersedes [ADR-007](#adr-007-install-powershell-7-then-make-it-the-standard-for-new-windows-tools)
([#217](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/217))

**Context.** ADR-007 decided the installer would add PowerShell 7. Before any of it was built, a
real Windows 11 PC showed what a machine can already hold: an MSI 7.6.11 and an MSIX 7.7.1 side by
side, with `pwsh` on PATH, and so Claude Code, resolving to the older MSI that winget no longer
tracks ([measured on #217](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/217#issuecomment-8018035903)).

**Decision (maintainer).** DesktopSetup never installs PowerShell, and never removes it.
Installing a shell is too low-level and too risky for a setup script: it changes what every
terminal, profile and tool on the machine starts. Whether to have 7, and which copy, is the
person's choice. Upgrading a copy the person already has is safe, so `windows-update.ps1`'s
`winget upgrade --all` may update it like any other package.

**Rationale.** The scripts must run under 5.1 anyway, because the one-line install starts there
(ADR-002), so installing 7 bought users little and put the machine's shell at risk.

**Rejected alternatives.**
- *ADR-007: install 7, then make it the standard.* Withdrawn for the reason above.
- *Hold PowerShell back from `upgrade --all`.* Upgrading an existing copy is not the risk.

**Consequences.** Every `.ps1` parses and runs under both 5.1 and 7, and both are tested: CI's
Windows job and `tools/check-all.sh` run Pester under each. No Windows tool may require 7. direnv
on Windows ([#215](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/215)), whose hook
needs 7.2, can only be offered to someone who already runs 7.

## ADR-009: Antigravity CLI comes from Google's install script, checked by its signature

**Status:** Active · **Date:** 2026-12-27
([#167](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/167); decisions on
[#171](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/171))

**Context.** Since 2026-06-18 the Gemini CLI refuses personal Google accounts, and Google moved those
users to Antigravity CLI (`agy`). A CSA Google Workspace account signs in to `agy`. The desktop apps
come from Homebrew and winget, and `agy` is in both.

**Decision (maintainer).** Install `agy` with Google's own script on both platforms, and update it with
`agy update`. After each, require Google's signature: Apple team `EQHXZ8M8AV` on macOS, a valid
Authenticode signature by `O=Google LLC` on Windows. A Gemini CLI that is already there is kept up to
date and never added. The to-do list says to sign in with the CSA account, never a personal one for
CSA data.

**Rationale.** It is the vendor's build where the vendor's updater expects it, as with Claude Code.
Google's script checks the download only against a checksum from the same server, so the signature is
the one independent proof of who made it.

**Rejected alternatives.**
- *Homebrew cask or winget.* `agy` updates itself, so two updaters would own one file, and both entries
  are community-maintained.
- *npm.* Google publishes nothing there; the likely names belong to third parties.
- *The `agy` inside Gemini.app.* It lags, is macOS only, and sits in a signed bundle.

**Consequences.** Google's script runs `agy install` before our check can, so a bad file would run once
before it is set aside. Our own scripts run `agy` only after the check. `agy install` adds its folder to every shell profile, and macOS offers no way to
turn that off. The CSA MCP servers are not registered with `agy` by this change: that is CSA-Plugins'
setup scripts.
