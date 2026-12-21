# scripts/

What the install one-liners fetch. **`main` is the release:** every one-liner fetches `HEAD`, so
a change here reaches people as soon as it merges ([ADR-001](../DECISIONS-ADR.md)). Which one to
run, and when, is in the [top-level README](../README.md#other-scripts); how they work is in
[`ENGINEERING.md`](../ENGINEERING.md).

Ten scripts, five macOS/Windows pairs, each self-contained and idempotent:

- **`macos-ai-tools.sh`** / **`windows-ai-tools.ps1`** — the AI layer: desktop apps, coding CLIs,
  plugins, and every CSA MCP server
- **`macos-work-tools.sh`** / **`windows-work-tools.ps1`** — core work apps plus an optional dev
  profile
- **`macos-update.sh`** / **`windows-update.ps1`** — update everything, with a version snapshot
  first
- **`macos-plugins.sh`** / **`windows-plugins.ps1`** — CSA plugins **and MCP servers** only; the
  fast path
- **`clone-and-claude.sh`** / **`clone-and-claude.ps1`** — clone a CSA repo and start Claude Code

Three Python tools and two lists:

- **`csa-claude-connectors.py`** — disable chosen claude.ai connectors so the CSA Google MCP
  servers are used instead. No script runs it; you do. Report-only unless `--apply`. Each file it
  changes is copied to `.bak-<stamp>` first, and **those copies hold your Claude credentials** —
  the three most recent of each are kept, so delete them once you are happy
  ([#143](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/143))
- **`csa-mcp-registrations.py`** — finds every registration of the four CSA MCP servers in
  Claude Code, Claude Desktop, Codex and Gemini, and re-points a dead one at the standard install,
  keeping every setting. The macOS scripts fetch and run it; Windows does not yet
  ([#184](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/184)). Before each change
  it copies the config to `.bak-<stamp>`, under the same name and three-copy limit as
  `csa-claude-connectors.py`, and **those copies hold the config's secrets**
- **`csa-history-retention.py`** — keeps AI conversation history for at least 90 days
  ([#203](https://github.com/CloudSecurityAlliance/DesktopSetup/issues/203)). The `ai-tools` and
  `update` scripts on both platforms fetch and run it. `plan` changes nothing, `apply` fills in a
  missing value, and only `apply --raise claude` (or `gemini`) changes a shorter one
- **`csa-plugins.txt`** / **`csa-plugins-internal.txt`** — the plugin lists, fetched at runtime
