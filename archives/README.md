# archives/

Scripts and notes this repository no longer uses, kept for reference. Nothing here is
maintained, and none of the current scripts fetches anything from it.

| File | What it was |
|---|---|
| [`macos-mcp-setup.sh`](macos-mcp-setup.sh) | Wrote Airtable and GitHub personal access tokens into the Claude Code, Codex and Gemini configs. [Retired](#retired-mcp-token-setup-macos) |
| [`macos-mcp-claude-desktop.sh`](macos-mcp-claude-desktop.sh) | Wrote a Tableau personal access token into Claude Desktop's config. [Retired](#retired-mcp-token-setup-macos) |
| [`macos-install.sh`](macos-install.sh) | The first, Homebrew-only macOS installer. [Described below](#the-original-installer) |
| [`ai-agent-skills.md`](ai-agent-skills.md) | An early note on per-project context for AI coding agents |
| [`old-CLAUDE.md`](old-CLAUDE.md) | An earlier `CLAUDE.md` for this repository |

## Retired: MCP token setup (macOS)

`macos-mcp-setup.sh` discovered Airtable and GitHub personal access tokens and wrote them into
the Claude Code, Codex and Gemini configs. `macos-mcp-claude-desktop.sh` did the same for a
Tableau token in Claude Desktop. Both are **retired**: those services are now reachable as hosted
connectors over OAuth, with no long-lived token stored on disk.

**If you ran either, you may still have tokens on disk.** Nothing removes them for you.

- `macos-mcp-setup.sh`: look for `airtable` or `github` MCP entries carrying a bearer token in
  `~/.claude.json`, `~/.codex/config.toml` and `~/.gemini/settings.json`.
- `macos-mcp-claude-desktop.sh`: look for a `tableau` entry with a `PAT_VALUE` in
  `~/Library/Application Support/Claude/claude_desktop_config.json`, and in the
  `claude_desktop_config.json.backup.<date>` copies it left beside it.

Remove any you no longer use, then revoke the token at the service.

## The original installer

This was the repository's first README, describing `macos-install.sh`. The one-liners in it point
at the script's old location and no longer work.

Setup of desktop tools and AI support for macOS.

### Opinionated list

* homebrew
* node, Python
* AI Desktop apps: Claude Desktop, Ollama, OpenAI Desktop, LM Studio
* AI CLI's: Claude code, Google gemini, Ollama, OpenAI codex, LM Studio lms
* AI Web: LibreChat

Please note that Ollama and LM Studio are in separate scripts due to size of download (the models they use)

### macOS Install Script

The `macos-install.sh` script installs and updates a standard developer + AI toolchain on macOS:

- Homebrew (installs if missing, otherwise updates)
- pyenv and the latest Python 3.12.x (installs if missing; sets as global if not already on 3.12)
- Node.js (via Homebrew)
- AI CLIs: Claude Code (`claude-code` cask), Google Gemini (`gemini-cli`), and ChatGPT Codex (`codex`)
  - Installed strictly via Homebrew (formula or cask). If a package is not available in Homebrew, the script aborts so it can be fixed rather than silently falling back.
- 1Password application (via Homebrew cask)

The script is idempotent: re-running it upgrades outdated items and leaves up‑to‑date tools unchanged.

#### Run

Run directly with Bash and curl:

```
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/macos-install.sh)"
```

To run without prompts in CI or automation, prefix with `NONINTERACTIVE=1`:

```
NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/macos-install.sh)"
```

On interactive runs, the script prints a summary of actions and prompts for confirmation `[Y/n]` before making changes. In non-interactive mode, it proceeds without prompting.
The summary is a preflight plan that shows, per tool, whether it will be installed, upgraded (Homebrew‑managed), or skipped if already present (non‑Homebrew).

#### Notes

- macOS only; the script aborts on non-macOS systems and when run as root (outside containers).
- If the AI CLIs use different names in your environment, you can override via env vars before running (Homebrew-only):
  - `CSA_CLAUDE_FORMULA`, `CSA_CLAUDE_BIN` (default formula: `claude-code`, bin: `claude`)
  - `CSA_GEMINI_FORMULA`, `CSA_GEMINI_BIN` (default formula: `gemini-cli`, bin: `gemini`)
  - `CSA_CODEX_FORMULA`, `CSA_CODEX_BIN` (default formula: `codex`, bin: `codex`)
  - Note: There is no npm fallback; ensure the Homebrew formula/cask names are valid or add a tap.
- When Homebrew is installed for the first time, PATH is set for the current session in the script. Follow Homebrew’s post‑install guidance if you need to persist PATH changes in your shell profile.
