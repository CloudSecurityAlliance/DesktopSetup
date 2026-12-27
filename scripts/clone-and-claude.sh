#!/usr/bin/env bash

# Cloud Security Alliance — Clone Repo & Launch Claude
#
# Clones a CSA GitHub repo into ~/GitHub/OrgName/RepoName and prints
# instructions to launch Claude Code.  Safe to re-run — skips clone
# if the directory already exists.
#
# Prerequisites: git, gh (authenticated), claude
# Missing tools?  Run the AI tools installer first:
#   (s="$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/macos-ai-tools.sh)" && bash -c "$s")
#
# Usage:
#   (s="$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/clone-and-claude.sh)" && bash -c "$s" -- ORG/REPO)
#
# Example:
#   (s="$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/clone-and-claude.sh)" && bash -c "$s" -- CloudSecurityAlliance-Internal/Training-Documentation)

set -euo pipefail

SCRIPT_VERSION="2026-12-27T03:47Z"

# ── Output helpers ──────────────────────────────────────────────────

if [[ -t 1 ]]; then
  BOLD="\033[1m"
  BLUE="\033[1;34m"
  GREEN="\033[1;32m"
  YELLOW="\033[1;33m"
  RED="\033[1;31m"
  RESET="\033[0m"
else
  BOLD="" BLUE="" GREEN="" YELLOW="" RED="" RESET=""
fi

info()    { printf "${BLUE}==>${BOLD} %s${RESET}\n" "$*"; }
success() { printf "${GREEN}==>${BOLD} %s${RESET}\n" "$*"; }
warn()    { printf "${YELLOW}Warning:${RESET} %s\n" "$*" >&2; }
error()   { printf "${RED}Error:${RESET} %s\n" "$*" >&2; }
abort()   { error "$@"; exit 1; }
SCRIPT_LABEL="clone-and-claude.sh"
CSA_RAW_BASE="https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts"

# ── Debug logging ───────────────────────────────────────────────────
#
# CSA_DEBUG=1 records everything this script prints - its own output AND every command's,
# since the redirection below is process-wide - to a timestamped file, while still showing it
# on screen. Off by default.
#
#   (s="$(curl -fsSL .../macos-update.sh)" && CSA_DEBUG=1 bash -c "$s")
#
# An environment variable rather than a --debug flag because the documented invocation is
# `curl … | bash`, which gives the script no argument vector at all (NONINTERACTIVE already
# works this way).
#
# Process-wide, rather than a wrapper around each command: bash has no equivalent of the
# NativeCommandError problem that forces the Windows scripts to funnel every native call
# through Invoke-Native*, so there is no existing choke point here - and adding one to ~1000
# lines of direct calls would be a large change that could only capture the calls it was
# remembered at. `exec > >(…)` captures everything, including output from code written before
# anyone thought about logging.
#
# CSA_LOG is exported so anything this script invokes - notably the CSA-internal setup, which
# is fetched and run as a separate bash process - appends to the SAME file. One file per run:
# the person debugging is being asked to send a log, and "send both of them, and mind the
# timestamps" is how half a report goes missing.

# ANSI stripped (the console keeps its colour, the file does not need it), then credential
# shapes redacted with the key kept: `client_secret: <redacted>` still says which line
# failed, `<redacted>` does not. The first expression tolerates the JSON shape
# ("client_secret": "…"), because the quote between key and colon otherwise breaks the match
# - and that is exactly how a credentials file is written.
# Line-buffered if this sed can be. This feeds the FILE only (see the exec below), so it is
# not what decides whether a prompt appears - but without it the log lags, and a child
# process writing straight to the same file lands ahead of the parent's own lines. BSD sed
# spells it -l, GNU sed -u, and some have neither - so ask, once, rather than assume.
CSA_SED_UNBUF=""
if sed -l -E 's/a/a/' </dev/null >/dev/null 2>&1; then
  CSA_SED_UNBUF="-l"
elif sed -u -E 's/a/a/' </dev/null >/dev/null 2>&1; then
  CSA_SED_UNBUF="-u"
fi

# The three https expressions: a token can be the address's whole user part, https://TOKEN@host,
# also with an empty password or GitHub's x-oauth-basic (#244). `git` is a name, not a secret, so it
# is set aside with a slash the middle one cannot cross, and put back. The byte 001 marks that slash
# as ours, so a real https://git/@scope is left as it was.
csa_redact() {
  # Unquoted on purpose: empty must expand to NO argument, not to an empty one.
  # shellcheck disable=SC2086
  sed ${CSA_SED_UNBUF} -E \
    -e 's/'$'\033''\[[0-9;]*m//g' \
    -e 's|(https?://)git@|\1git/'$'\001''@|gI' \
    -e 's|(https?://)[^/:@?#[:space:],"<>'"'"']+((:(x-oauth-basic)?)?@)|\1<redacted>\2|gI' \
    -e 's|(https?://)git/'$'\001''@|\1git@|gI' \
    -e 's|(://[^/:@?#[:space:]]*:)[^/@?#[:space:]]+@|\1<redacted>@|g' \
    -e 's/(oauth_token|client_secret|refresh_token|access_token|private_key)("?[[:space:]]*[:=][[:space:]]*"?)[^[:space:],}"]+/\1\2<redacted>/gI' \
    -e 's/(gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{20,})/<redacted>/g' \
    -e 's/("?temp_clone_token"?[[:space:]]*[:=][[:space:]]*"?)[A-Za-z0-9]{16,}/\1<redacted>/g' \
    -e 's/(Bearer[[:space:]]+)[^[:space:]]{16,}/\1<redacted>/g' \
    -e 's/ya29\.[A-Za-z0-9._-]{20,}/<redacted>/g'
}

# Accepts 1, true, yes or on, in any case. Not a --debug flag: the documented invocation is
# `(s="$(curl ...)" && bash -c "$s")`, which passes no argument vector for a flag to arrive in.
csa_debug_requested() {
  case "$(printf '%s' "${CSA_DEBUG:-}" | tr '[:upper:]' '[:lower:]')" in
    1|true|yes|on) return 0 ;;
    *)             return 1 ;;
  esac
}

CSA_LOG_INHERITED=""
if csa_debug_requested; then
  if [[ -n "${CSA_LOG:-}" ]]; then
    CSA_LOG_INHERITED=1
    printf '\n--- %s %s ---\n' "${SCRIPT_LABEL:-desktopsetup}" "${SCRIPT_VERSION}" >> "$CSA_LOG"
  else
    CSA_LOG="${HOME}/desktopsetup-$(date +%Y%m%d-%H%M%S).log"
    ( umask 077; : > "$CSA_LOG" )      # 0600 from creation, not chmod-ed afterwards
    {
      echo "=== DesktopSetup $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
      echo "This log is REDACTED for known credential shapes, but review it before sharing."
      echo "$(uname -sr) · bash ${BASH_VERSION} · ${SCRIPT_LABEL:-desktopsetup} ${SCRIPT_VERSION}"
    } >> "$CSA_LOG"
  fi
  CSA_DEBUG=1                        # normalised, so a child sees 1 whatever was typed
  export CSA_DEBUG CSA_LOG
  # The terminal is fed by `tee` DIRECTLY, and the redactor sits on a branch that only writes
  # the file. That ordering is the whole point, and it is not cosmetic:
  #
  # With the redactor in front of the terminal - `csa_redact | tee -a "$CSA_LOG"` - sed holds
  # anything not yet terminated by a newline. Every prompt in these scripts is exactly that:
  # `read -r -p "Continue? [Y/n] "` writes no newline, so the question never appeared, the
  # script sat waiting on stdin, and it looked like a hang. Pressing Ctrl-C flushed the pipe
  # and revealed the prompt on the way out. There are eleven `read -p` sites and roughly
  # fifteen partial-line `printf`s (progress markers like "Testing... "), so fixing this at
  # the call sites would mean touching all of them and hoping the next one remembers.
  #
  # `tee` writes what it reads, when it reads it, so a partial line reaches the terminal
  # immediately. Line-buffering only has to be good enough for the FILE now, which it is.
  # Measured: with the redactor first, a partial line was still invisible three seconds later;
  # with tee first it appeared at once, and the log came out identical either way.
  #
  # A side benefit: the terminal keeps its colour, since ANSI is now stripped only on the
  # branch heading for the file.
  #
  # Verified on bash 3.2.57 (macOS): all 400 lines survive a clean exit, an `exit N`, and an
  # uncaught failure under `set -e`.
  exec > >(tee -a >(csa_redact >> "$CSA_LOG")) 2>&1
  [[ -z "$CSA_LOG_INHERITED" ]] && info "debug logging to $CSA_LOG" || true
fi

# Printed at the end of every run, either way: the moment somebody needs the logging
# incantation is the moment the run went wrong, not later in a README they are not reading.
csa_debug_hint() {
  if [[ -n "${CSA_LOG:-}" && -z "${CSA_LOG_INHERITED:-}" ]]; then
    info "debug log: $CSA_LOG  (redacted, but review before sharing)"
  elif [[ -z "${CSA_LOG:-}" ]]; then
    # The exact command, not "the same command". Somebody reading this has just watched
    # something go wrong; asking them to reconstruct what they typed is asking them to give up.
    printf '  if anything above went wrong, re-run with logging on and send the log:\n'
    printf '    (s="$(curl -fsSL -H '"'"'Cache-Control: no-cache'"'"' %s/%s)" && CSA_DEBUG=1 bash -c "$s"%s)\n' \
      "$CSA_RAW_BASE" "$SCRIPT_LABEL" "${CSA_RERUN_ARGS:-}"
  fi
}

# Runs on EVERY exit path, which is the point. Until now `csa_debug_hint` was called after
# `main "$@"`, so under `set -euo pipefail` a failure exited before reaching it — and the debug
# log exists precisely so somebody can report a failure. The one moment you need to know where
# the log is, the script did not tell you. It also said nothing at all about having stopped: a
# real run died mid-way and printed no error, no status, no pointer, and simply looked finished.
#
# A status of 0 is not enough to call a run finished. On macOS's /bin/bash 3.2, a `set -u` abort
# (an unbound variable) reaches an EXIT trap with $? already 0, and the script then exits 0: a
# crash that reports success (#200). So the last line of the script sets CSA_COMPLETED, and an
# exit without it is a failure whatever the status says. `exit`, not `return`: returning 1 from
# the trap changes the script's status only while `set -e` is on (measured on 3.2.57).
csa_on_exit() {
  local status=$? why
  why="exit $status"
  if [[ $status -eq 0 && -z "${CSA_COMPLETED:-}" ]]; then
    status=1
    # No number: the 0 was wrong, and what really stopped it (a crash, a Ctrl-C) isn't known here.
    why="before the end"
  fi
  if [[ $status -ne 0 ]]; then
    printf '\n'
    warn "stopped early ($why). The last line above is where it got to."
    if [[ -z "${CSA_LOG:-}" ]]; then
      warn "no debug log was written — re-run with CSA_DEBUG=1 to get one."
    fi
  fi
  # The registration audit's working directory (csa_registrations_dir) holds its plan file. It is
  # removed on every exit path: a declined plan and a run stopped early as well as a finished one.
  if [[ -n "${CSA_REG_DIR:-}" && -d "$CSA_REG_DIR" ]]; then
    rm -rf "$CSA_REG_DIR" || true
  fi
  csa_debug_hint
  exit "$status"
}
# csa_on_exit removes CSA_REG_DIR with rm -rf, so it is never taken from the environment: only
# csa_registrations_dir sets it, to a directory mktemp made for this run.
unset CSA_REG_DIR
# Nor is CSA_COMPLETED: only this script's own last line may say that it finished.
unset CSA_COMPLETED
trap csa_on_exit EXIT


has_command() { command -v "$1" >/dev/null 2>&1; }

# ── Preconditions ───────────────────────────────────────────────────

[[ -n "${BASH_VERSION:-}" ]] || abort "Bash is required."
[[ "$(uname -s)" == "Darwin" ]] || abort "This script supports macOS only. For Windows, use the PowerShell version."

# ── Parse argument ──────────────────────────────────────────────────

REPO_SLUG="${1:-}"
# So that the re-run command csa_debug_hint prints names the repository too.
if [[ -n "$REPO_SLUG" ]]; then
  CSA_RERUN_ARGS=" -- $(printf '%q' "$REPO_SLUG")"
fi

if [[ -z "$REPO_SLUG" ]]; then
  echo ""
  error "No repository specified."
  echo ""
  echo "  Usage:"
  echo "    (s=\"\$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/clone-and-claude.sh)\" && bash -c \"\$s\" -- ORG/REPO)"
  echo ""
  echo "  Example:"
  echo "    (s=\"\$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/clone-and-claude.sh)\" && bash -c \"\$s\" -- CloudSecurityAlliance-Internal/Training-Documentation)"
  echo ""
  exit 1
fi

# Validate format
if [[ "$REPO_SLUG" != */* ]]; then
  abort "Repository must be in ORG/REPO format (e.g., CloudSecurityAlliance-Internal/Training-Documentation)"
fi

ORG="${REPO_SLUG%%/*}"
REPO="${REPO_SLUG##*/}"

info "Cloud Security Alliance — Clone & Claude ${SCRIPT_VERSION}"
echo ""
echo "  Repository: $REPO_SLUG"
echo ""

# ── Check prerequisites ─────────────────────────────────────────────

MISSING=()

if ! has_command git; then
  MISSING+=("git")
fi

if ! has_command gh; then
  MISSING+=("gh (GitHub CLI)")
fi

if ! has_command claude; then
  MISSING+=("claude (Claude Code)")
fi

if [[ ${#MISSING[@]} -gt 0 ]]; then
  error "Missing required tools: ${MISSING[*]}"
  echo ""
  if ! has_command git || ! has_command gh; then
    echo "  First, install work tools (Git, GitHub CLI, and more):"
    echo ""
    echo "    (s=\"\$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/macos-work-tools.sh)\" && bash -c \"\$s\")"
    echo ""
  fi
  if ! has_command claude; then
    echo "  Install AI tools (Claude Code, Codex, Gemini):"
    echo ""
    echo "    (s=\"\$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/macos-ai-tools.sh)\" && bash -c \"\$s\")"
    echo ""
  fi
  echo "  Then re-run this script."
  exit 1
fi

# Check gh authentication
if ! gh auth status >/dev/null 2>&1; then
  error "GitHub CLI is not authenticated."
  echo ""
  echo "  Run this to log in:"
  echo ""
  echo "    gh auth login"
  echo ""
  echo "  Then re-run this script."
  exit 1
fi

info "All prerequisites OK"
echo ""

# ── Choose location ─────────────────────────────────────────────────

DEFAULT_BASE="$HOME/GitHub/$ORG"

echo "  The repo will be cloned into a folder named '$REPO' inside a base directory."
echo ""
echo "  Default: $DEFAULT_BASE/$REPO"
echo ""
if [[ -t 0 ]]; then
  while true; do
    read -r -p "  Clone to default location, or choose your own? [yes/No] " reply
    reply_lower="$(echo "$reply" | tr '[:upper:]' '[:lower:]')" || reply_lower=""
    case "$reply_lower" in
      y|yes)
        BASE_DIR="$DEFAULT_BASE"
        break
        ;;
      n|no|"")
        echo ""
        echo "  Enter the path where you want the repo."
        echo "  Example: ~/Projects or /Users/yourname/work"
        echo ""
        read -r -p "  Path: " custom_path
        if [[ -z "$custom_path" ]]; then
          abort "No path entered."
        fi
        # Expand ~ if user typed it
        custom_path="${custom_path/#\~/$HOME}"
        # Strip trailing slashes
        custom_path="${custom_path%/}"
        # If the path already ends with the repo name, use it as-is
        if [[ "$(basename "$custom_path")" == "$REPO" ]]; then
          BASE_DIR="$(dirname "$custom_path")"
        else
          BASE_DIR="$custom_path"
        fi
        break
        ;;
      *)
        echo "  Please enter yes or no."
        ;;
    esac
  done
else
  BASE_DIR="$DEFAULT_BASE"
fi

TARGET_DIR="$BASE_DIR/$REPO"

# ── Safety check ────────────────────────────────────────────────────
# The final target must be a new directory. Refuse to clone into an
# existing non-git directory (e.g., /usr, /tmp, /Applications).

if [[ -d "$TARGET_DIR" && ! -d "$TARGET_DIR/.git" ]]; then
  abort "Directory already exists and is not a git repo: $TARGET_DIR\n  Refusing to clone into an existing directory. Choose a different location."
fi

if [[ -t 0 ]]; then
  echo ""
  echo "  Will clone to: $TARGET_DIR"
  echo ""
  while true; do
    read -r -p "  Proceed? [y/N] " confirm_reply
    confirm_lower="$(echo "$confirm_reply" | tr '[:upper:]' '[:lower:]')" || confirm_lower=""
    case "$confirm_lower" in
      y|yes) break ;;
      n|no|"") abort "Aborted." ;;
      *) echo "  Please enter yes or no." ;;
    esac
  done
fi

echo ""

# ── Clone ───────────────────────────────────────────────────────────

if [[ -d "$TARGET_DIR/.git" ]]; then
  success "Already cloned: $TARGET_DIR"
  echo "  Pulling latest changes..."
  git -C "$TARGET_DIR" pull --ff-only 2>/dev/null || warn "Pull failed (you may have local changes); continuing"
else
  info "Cloning $REPO_SLUG"
  mkdir -p "$(dirname "$TARGET_DIR")"
  gh repo clone "$REPO_SLUG" "$TARGET_DIR" || abort "Clone failed. Check that you have access to $REPO_SLUG."
  success "Cloned to $TARGET_DIR"
fi

# ── Done ────────────────────────────────────────────────────────────

echo ""
success "Ready! Run these commands to start working:"
echo ""
echo "    cd $TARGET_DIR && claude"
echo ""
# Must stay the last line: csa_on_exit calls any exit without it a failure (#200).
CSA_COMPLETED=1
