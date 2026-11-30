## Task State Summary — 2026-11-30 (CSA server sign-in commands, README cleanup)

**Objective:** every CSA MCP server's sign-in command is correct wherever it is printed, and the
README stops indexing the repository.

Kurt's asks, verbatim:
1. "does the readme list all the commands needed to run the auth login for the various mcp servers?"
2. "lets update the readme... PR/merge. we can safely say our zendesk domain is cloudecurityalliance.zendesk.com it has public dns records and all our email comes from it, so it;s not a secret."
   (AI's note: the subdomain is `cloudsecurityalliance`. The spelling above serves a closed
   Zendesk help centre; the real one redirects to `support.cloudsecurityalliance.org`.)
3. "also do we have the commands for mac os AND windows?"
4. "also what about "Retired: MCP token setup (macOS)" and Repository contents? shouldn't that just be other readmes, no need for an index? lets clean up the readme a bit"
5. "yes please fix ... asap - I had a user complain" (the macOS fallback below)
6. "lets file an issue for that so we capture this properly. then also check the other csa mcp servers for similar problems"

**Current status: done.** Three follow-ups are filed and not started.

**What changed:**
- **#205 (closes #204).** The README's *Sign in to the CSA servers* gives the Google pair, the
  Zendesk command for macOS and for Windows (one PowerShell line, per `check-paste-safety.py`),
  and says Skilljar has no sign-in. A bare `csa-zendesk auth login` fails with
  `CSA_ZENDESK_SUBDOMAIN is not set`: the values reach the server through its registration,
  never a shell.
- **#207 (closes #206).** *Retired* and *Repository contents* are gone from the README. The
  scripts list is in `scripts/README.md`; the retired note is in `archives/README.md`, which now
  also covers `macos-mcp-claude-desktop.sh` (it wrote a Tableau token into Claude Desktop's
  config and was never mentioned). The registration repair's `.bak` warning stays in the README.
- **CloudSecurityAlliance-Internal/CSA-Plugins #219 (closes #218).** On macOS with no to-do
  ledger (`macos-plugins.sh`, `macos-update.sh`), `csa-zendesk-setup.sh` printed the bare,
  failing command. It now prints `$zd_login`, as the `.ps1` always did. Live on `main`, so the
  next run picks it up; nobody needs to rerun setup to sign in.

**Open, filed, not started:**
- CloudSecurityAlliance/csa-zendesk#111: the server's own messages print the bare command in
  ten places. Fix is one helper filling in the server's own values; needs a PyPI release.
- CloudSecurityAlliance-Internal/CSA-Plugins#220: `rule_login_command_carries_its_env` checks
  how `zd_login` is built, not that every printed login command uses it. That is how #218
  passed all 33 invariants.
- CloudSecurityAlliance/csa-google-gmail-calendar#54: the refresh-failure message names a
  Python function (`auth.load_credentials`) instead of a runnable command.

**Audit of the other servers (ask 6):** `csa-google-workspace` is clean (its messages print the
running launcher's own path, and sign-in reads nothing the registration sets).
`csa-google-gmail-calendar` is clean apart from #54. `csa-skilljar` has no sign-in, and its
remedies point at the client configuration, which is right. The hosted `csa-mcp` has no command.

**Decisions:**
- 2026-11-30, Kurt: the Zendesk subdomain is not a secret (recorded on #204). The OAuth
  identifier `csa-zendesk` was already public in the `csa-zendesk` README.
- The AI's rulings: two DesktopSetup PRs, not one, because the reasons differ; public issues
  carry no reference to private repos or users (safety and privacy first); the Skilljar remark
  ("create an API client", which staff cannot do) was not filed, since the server is
  general-purpose and that default suits it.

**How it was verified:** `./tools/check-all.sh` exit 0 before each push. All CI green before each
merge. The bare Zendesk command was reproduced failing. The printed command was run with
`--paste` and stdin closed: it passed both configuration checks and built the authorization URL,
and no sign-in completed.

**Snag:** the first `check-all.sh` run failed only because a commit landed while it ran; its
working-tree guard compares `git status` before and after. Don't touch the tree mid-run.

**Not on GitHub:** the reply to the user who complained (Kurt sends it), and the session
transcript, by rule.

**Needs Kurt:** nothing. #111, #220 and #54 wait only on priority.
