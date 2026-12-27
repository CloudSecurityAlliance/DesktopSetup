#!/usr/bin/env bash

# Cloud Security Alliance — macOS Work Tools Setup
#
# Core profile (everyone):
#   1. Xcode Command Line Tools
#   2. Homebrew (macOS package manager)
#   3. Node.js (via Homebrew, provides npm)
#   4. Git (via Homebrew, latest version)
#   5. GitHub CLI (gh)
#   6. 1Password
#   7. Slack
#   8. Zoom
#   9. Google Chrome
#  10. Microsoft Office (Word, Excel, PowerPoint, Outlook, Teams + AutoUpdate)
#
# Dev profile (core + these):
#  11. Visual Studio Code
#  12. AWS CLI
#  13. Wrangler (Cloudflare CLI, via npm)
#
# The lists themselves are CSA_CORE_APPS and CSA_DEV_TOOLS below; this comment is a summary.
#
# Usage:
#   (s="$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/macos-work-tools.sh)" && bash -c "$s")

set -euo pipefail

SCRIPT_VERSION="2026-12-27T07:03Z"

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
SCRIPT_LABEL="macos-work-tools.sh"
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


# ── Preconditions ───────────────────────────────────────────────────

[[ -n "${BASH_VERSION:-}" ]] || abort "Bash is required."
[[ "$(uname -s)" == "Darwin" ]] || abort "This script supports macOS only."

if [[ "${EUID:-${UID}}" == "0" ]]; then
  if [[ ! -f /.dockerenv ]] && [[ ! -f /run/.containerenv ]]; then
    abort "Don't run this as root."
  fi
fi

# Detect interactive vs non-interactive
if [[ -z "${NONINTERACTIVE-}" ]]; then
  if [[ -n "${CI-}" ]]; then
    warn "Non-interactive mode: \$CI is set."
    NONINTERACTIVE=1
  elif [[ ! -t 0 ]]; then
    warn "Non-interactive mode: stdin is not a TTY."
    NONINTERACTIVE=1
  fi
fi

# ── Helpers ─────────────────────────────────────────────────────────

has_command() { command -v "$1" >/dev/null 2>&1; }

# npm 11.19+ ends a global install with an `npm warn install-scripts` block: native dependencies
# (node-pty and @github/keytar, under the Gemini CLI) declare install scripts that a future npm
# will run only from an allowlist. Measured on npm 11.19.0 / node 26.8.1 (Homebrew's unversioned
# node, which is what a clean machine got before #74 pinned node@24) — the scripts still RUN: `node-pty/build/` holds the node-gyp
# Makefiles afterwards and both modules load. It is a pre-announcement, not a failure.
#
# It does not read like one (issue #51). This installer is run by people who do not use npm, on
# a machine they were handed an hour ago, and five lines of `npm warn` under "Updating Gemini
# CLI" is indistinguishable from something breaking. The funding footer goes for the same
# reason. Both are kept verbatim under CSA_DEBUG=1, where anyone debugging npm needs them.
#
# sed, not `grep -v`: `set -o pipefail` is on and a grep matching nothing exits 1, so on the day
# npm stops printing this block a clean run would start reporting failure — an `npm install -g
# X@latest` that worked reported as "Failed to update X", and macos-update.sh warning about an
# update that worked. sed exits 0 whatever it matches, so npm's own status propagates.
# tests/test_npm_output_filter.py holds that case, and the `grep -v` control proving it is real.
csa_npm() {
  if csa_debug_requested; then
    npm "$@"
  else
    # Deliberately NOT $CSA_SED_UNBUF. BSD sed spells line-buffering -l as a bare flag; GNU
    # sed spells -l N and takes an argument, so on GNU it swallows the first -e and treats
    # '/^npm warn install-scripts/d' as an input FILENAME: stdin is never read, npm's summary
    # vanishes, and the "no such file" error quotes the pattern back. csa_redact gets away
    # with the same variable only because -E follows it and absorbs the argument. Buffering
    # buys nothing here anyway - npm prints its summary once, at the end.
    npm "$@" 2>&1 | sed \
      -e '/^npm warn install-scripts/d' \
      -e '/looking for funding$/d' \
      -e '/run `npm fund` for details$/d'
  fi
}

has_cask() { brew list --cask "$1" >/dev/null 2>&1; }

has_app() {
  [[ -d "/Applications/$1.app" ]] || [[ -d "$HOME/Applications/$1.app" ]]
}

get_version() {
  local cmd="$1"; shift
  if has_command "$cmd"; then
    "$cmd" "$@" 2>/dev/null | head -n1
  fi
}

confirm() {
  if [[ -n "${NONINTERACTIVE-}" ]]; then return 0; fi
  local reply
  # End of input (Ctrl-D, or closed stdin) is not consent: without `|| return 1` the empty
  # reply fell through to the default, yes, and a run went on to write configs (review of
  # f18337c, M2). Confirm-Step in the .ps1 scripts answers no the same way.
  read -r -p "$1 [Y/n] " reply || return 1
  case "${reply:-Y}" in
    [Yy]*) return 0 ;;
    *)     return 1 ;;
  esac
}

# An unaccepted Xcode license makes EVERY Homebrew command fail with the same error, and
# `xcode-select -p` cannot see it: "the tools are installed" and "the license is accepted" are
# independent states, and a machine fresh from `xcode-select --install` has the first without
# the second.
#
# Without this gate one root cause became five symptoms (#87): `brew update`, pandoc, typst and
# the document preflight deps each warned and continued, and only the fifth - Git - aborted. So
# the one actionable line, which Homebrew itself printed, scrolled past four CSA messages that
# each described a consequence ("document rendering stays broken") instead of the cause.
#
# Keyed on the literal refusal text, not on a predictive probe of the license state: a state
# probe has to special-case CLT-only machines against ones with full Xcode (`xcodebuild -version`
# answers differently on each) and goes stale as Xcode changes, whereas a string this specific
# cannot stop a run that would otherwise have worked.
#
# `/usr/bin/git` is the probe because it is a Command Line Tools shim present on every Mac, so it
# refuses in exactly the way every `brew` subprocess is about to - no extra dependency, and no
# assumption that Homebrew is installed yet.
csa_xcode_license_checked=0
csa_require_xcode_license() {
  if [[ "$csa_xcode_license_checked" == 1 ]]; then return 0; fi
  csa_xcode_license_checked=1
  local probe
  probe="$(/usr/bin/git --version 2>&1 || true)"
  case "$probe" in
    *"agreed to the Xcode"*|*"Xcode/iOS license"*) ;;
    *) return 0 ;;
  esac
  error "The Xcode license has not been accepted, so Homebrew cannot install anything."
  printf '  Run this, then re-run this script:\n    sudo xcodebuild -license accept\n' >&2
  exit 1
}

ensure_brew_in_path() {
  csa_require_xcode_license
  if has_command brew; then return 0; fi
  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
}

# Upgrade a Homebrew package and say what actually happened.
#
# `info "Upgrading Git"` printed on EVERY run whether or not anything was upgraded, then
# `brew upgrade` was silenced - so the script announced work it usually did not do, and never
# said what version resulted. The plan above already lists the version you HAVE; this is the
# missing half. Quiet when there is nothing to do, like the rest of this script.
#
# $1 formula|cask   $2 package   $3 human label
csa_brew_upgrade() {
  local kind="$1" pkg="$2" label="$3" before after
  before="$(brew list --"$kind" --versions "$pkg" 2>/dev/null || true)"
  brew upgrade --"$kind" "$pkg" >/dev/null 2>&1 || true
  after="$(brew list --"$kind" --versions "$pkg" 2>/dev/null || true)"
  if [[ "$before" != "$after" ]]; then
    success "$label upgraded: ${before#* } -> ${after#* }"
  fi
}

# ── The app sets ────────────────────────────────────────────────────
#
# ONE list per profile, read by select_profile, preflight, install_core / install_dev, summary
# and the next steps (#78). The core set used to be written out six times in three shapes, one
# of them with the fields reversed (`zoom.us:Zoom`), and the dev set four times. Windows had the
# same copies, and adding Office there in #69 updated three and missed the rest - the menu left
# Office out, and the next steps told people to install it from their Microsoft 365 portal right
# after the script had installed it. #73 made Windows read one $CoreApps; this is the macOS half.
# tools/check-app-lists.py fails if a value from either list is written out anywhere else in
# this script, if a consumer stops reading it, or if anything changes it after this point.
#
# Colon-separated strings because bash 3.2, which macOS ships, has no associative arrays. The
# label is always the first field. Never empty: under `set -u`, bash 3.2 treats "${list[@]}" of
# an empty array as unbound and exits.
#
# Core - label:cask:app-bundle. Three fields because they are three different values - Zoom /
# zoom / zoom.us, and for Office the bundle checked for presence is Microsoft Word.
CSA_CORE_APPS=(
  "1Password:1password:1Password"
  "Slack:slack:Slack"
  "Zoom:zoom:zoom.us"
  "Google Chrome:google-chrome:Google Chrome"
  "Microsoft Office:microsoft-office:Microsoft Word"
)
# Dev - label:kind:package:probe. The three tools install three ways, so `kind` says which:
#   cask     package is the cask; probe is the app bundle checked for presence
#   formula  package is the formula; probe is the command on PATH (its version is reported)
#   npm      package is the npm package; probe is the command on PATH (its version is reported)
CSA_DEV_TOOLS=(
  "VS Code:cask:visual-studio-code:Visual Studio Code"
  "AWS CLI:formula:awscli:aws"
  "Wrangler:npm:wrangler:wrangler"
)

# The labels (first fields) of the entries after $1, comma-separated, for prose. $1 is the
# separator before the last label: ", " for the menu, ", and " for the next steps.
csa_labels() {
  local last_sep="$1" out="" entry i=0 n
  shift
  n=$#
  for entry in "$@"; do
    i=$((i + 1))
    if [[ $i -eq 1 ]]; then
      out="${entry%%:*}"
    elif [[ $i -eq $n ]]; then
      out="${out}${last_sep}${entry%%:*}"
    else
      out="${out}, ${entry%%:*}"
    fi
  done
  printf '%s' "$out"
}

# ── Profile selection ───────────────────────────────────────────────

INSTALL_DEV=false
path_updated=0   # set to 1 when this run added a line to a shell config
CSA_BREW_RC_WRITTEN=""  # the file csa_persist_brew_shellenv added Homebrew's line to

select_profile() {
  if [[ -n "${NONINTERACTIVE-}" ]]; then
    # Default to core only in non-interactive mode
    return 0
  fi

  echo ""
  info "Select a profile:"
  echo ""
  echo "  1) Core — $(csa_labels ', ' "${CSA_CORE_APPS[@]}"), Git, GitHub CLI"
  echo "  2) Core + Developer — adds $(csa_labels ', ' "${CSA_DEV_TOOLS[@]}")"
  echo ""

  local reply
  read -r -p "Profile [1/2]: " reply
  case "${reply:-1}" in
    2) INSTALL_DEV=true ;;
    *) INSTALL_DEV=false ;;
  esac
}

# ── Preflight ───────────────────────────────────────────────────────

plan_line() {
  # Usage: plan_line "Label" "status"
  printf "  %-22s %s\n" "$1" "$2"
}

preflight() {
  ensure_brew_in_path

  echo ""
  info "Installation plan:"
  echo ""

  # Base layer
  if xcode-select -p >/dev/null 2>&1; then
    plan_line "Xcode CLI Tools" "installed"
  else
    plan_line "Xcode CLI Tools" "install"
  fi

  if has_command brew; then
    plan_line "Homebrew" "installed (update)"
    brew_access_plan
  else
    plan_line "Homebrew" "install"
  fi
  local brew_rc brew_when=", for new terminals"
  brew_rc="$(csa_brew_shellenv_plan_target)"
  if [[ "${brew_rc:0:1}" == "?" ]]; then
    brew_rc="${brew_rc:1}"
    brew_when=", if Homebrew's installer doesn't add it to the system PATH"
  fi
  if [[ "$brew_rc" == - ]]; then
    plan_line "Homebrew on PATH" "tell you what to add$brew_when"
  elif [[ -n "$brew_rc" ]]; then
    plan_line "Homebrew on PATH" "add to $(csa_tilde "$brew_rc")$brew_when"
  fi

  plan_line "Node.js" "$(node_plan_text)"     # what install_node will do (#228)

  # Core tools
  echo ""
  echo "  ── Core ──"

  if has_command git && brew list --formula git >/dev/null 2>&1; then
    plan_line "Git" "installed ($(get_version git --version))"
  elif has_command git; then
    plan_line "Git" "upgrade to Homebrew version"
  else
    plan_line "Git" "install via Homebrew"
  fi

  if has_command gh; then
    plan_line "GitHub CLI" "installed ($(get_version gh --version))"
  else
    plan_line "GitHub CLI" "install via Homebrew"
  fi

  # Cask apps — check both brew cask and /Applications
  local entry label cask app_name
  for entry in "${CSA_CORE_APPS[@]}"; do
    IFS=: read -r label cask app_name <<< "$entry"
    if has_command brew && has_cask "$cask"; then
      plan_line "$label" "installed (Homebrew)"
    elif has_app "$app_name"; then
      plan_line "$label" "installed"
    else
      plan_line "$label" "install via Homebrew"
    fi
  done

  # Dev tools
  if [[ "$INSTALL_DEV" == true ]]; then
    echo ""
    echo "  ── Developer ──"

    # Asked once for every npm tool: it can call Homebrew when npm is missing.
    local kind package probe
    local forecast
    forecast="$(npm_forecast)"
    for entry in "${CSA_DEV_TOOLS[@]}"; do
      IFS=: read -r label kind package probe <<< "$entry"
      case "$kind" in
        cask)
          if has_app "$probe"; then
            plan_line "$label" "installed"
          else
            plan_line "$label" "install via Homebrew"
          fi ;;
        formula)
          if has_command "$probe"; then
            plan_line "$label" "installed ($(get_version "$probe" --version))"
          else
            plan_line "$label" "install via Homebrew"
          fi ;;
        npm)
          if [[ "$forecast" == missing ]]; then
            plan_line "$label" "skip: npm not found (install Node.js with npm, then run this script again)"
          elif [[ "$forecast" == unsure ]]; then
            plan_line "$label" "npm not found: install via npm if updating Node.js restores it, otherwise skip"
          elif has_command "$probe"; then
            plan_line "$label" "installed ($(get_version "$probe" --version)); update to latest via npm"
          else
            plan_line "$label" "install via npm"
          fi ;;
      esac
    done
  fi

  echo ""
}

# ── Install steps ───────────────────────────────────────────────────

install_xcode_cli_tools() {
  if xcode-select -p >/dev/null 2>&1; then
    info "Xcode Command Line Tools already installed"
    return 0
  fi

  info "Installing Xcode Command Line Tools"
  xcode-select --install 2>/dev/null || true

  # Wait for installation to complete (it opens a GUI prompt)
  echo "  Waiting for Xcode Command Line Tools installation..."
  echo "  Please follow the prompts in the dialog that appeared."
  until xcode-select -p >/dev/null 2>&1; do
    sleep 5
  done
  success "Xcode Command Line Tools installed"
}

# A Homebrew set up from another account on this Mac belongs to that account, and every install from
# this one fails (#82). Prints the plan's rows for that, and sets CSA_BREW_TAKEOVER, without which
# repair_brew_access does nothing: so call it directly, not inside $(...). Only /opt/homebrew is ever
# taken over, because nothing but Homebrew lives there. /usr/local, on an Intel Mac, also holds other
# vendors' files. Set here too, so that one from the environment is never taken for the plan's.
CSA_BREW_TAKEOVER=""
brew_access_plan() {
  local dir=/opt/homebrew repo owner part blocked=""
  CSA_BREW_TAKEOVER=""
  if ! has_command brew; then return 0; fi
  repo="$(brew --repository 2>/dev/null)" || return 0
  # The two folders `brew update` itself refuses to start without.
  for part in "$repo" "$(brew --cellar 2>/dev/null)"; do
    if [[ -z "$blocked" && -d "$part" && ! -w "$part" && ! -O "$part" ]]; then blocked="$part"; fi
  done
  if [[ -z "$blocked" ]]; then return 0; fi
  # shellcheck disable=SC2012  # one folder, and `stat` differs between macOS and Linux
  owner="$(ls -ld "$blocked/" 2>/dev/null | awk '{print $3}')" || owner=""
  owner="${owner:-another account}"
  if [[ "$repo" != "$dir" || -L "$dir" ]]; then
    echo "                      $blocked belongs to $owner and this account can't write to it, so installing will fail."
    echo "                      This script leaves that alone: \`brew doctor\` says what to do"
    return 0
  fi
  CSA_BREW_TAKEOVER="$owner"
  echo "                      $blocked belongs to $owner and this account can't write to it, so this runs first:"
  echo "                        sudo chown -Rx $(id -un) $dir"
  echo "                      It asks for your Mac password. Anyone else who uses this Homebrew can then no longer install or update with it"
}

# Make Homebrew this account's, if the plan said so. Not a reason to stop when it can't be done: each
# Homebrew step says for itself that it failed.
repair_brew_access() {
  local dir=/opt/homebrew ask=()
  if [[ -z "$CSA_BREW_TAKEOVER" ]]; then return 0; fi
  info "Making Homebrew writable for this account: sudo chown -Rx $(id -un) $dir"
  if [[ -n "${NONINTERACTIVE-}" ]]; then ask=(-n); fi   # a prompt nobody answers would hang
  # -x: not into another disk mounted in there. ${ask[@]+...}: bash 3.2 calls an empty array unbound under set -u.
  if sudo ${ask[@]+"${ask[@]}"} chown -Rx "$(id -un)" "$dir" \
      && [[ -w "$dir" && ( ! -d "$dir/Cellar" || -w "$dir/Cellar" ) ]]; then
    success "Homebrew is writable now"
    return 0
  fi
  warn "This account still can't write to Homebrew, so installing or updating with it will fail. An administrator of this Mac can run: sudo chown -Rx $(id -un) $dir"
  return 0
}

install_homebrew() {
  if has_command brew; then
    repair_brew_access
    info "Updating Homebrew"
    brew update || warn "brew update failed; continuing"
    csa_persist_brew_shellenv
    return 0
  fi

  # Downloaded first: bash -c "$(curl ...)" runs an empty program, and succeeds, when curl fails.
  local installer
  info "Installing Homebrew"
  installer="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" \
    || abort "Homebrew's installer could not be downloaded."
  if [[ -n "${NONINTERACTIVE-}" ]]; then
    NONINTERACTIVE=1 /bin/bash -c "$installer" \
      || abort "Homebrew installation failed."
  else
    /bin/bash -c "$installer" \
      || abort "Homebrew installation failed."
  fi
  ensure_brew_in_path
  csa_persist_brew_shellenv
}

# On Apple silicon Homebrew lives in /opt/homebrew, which isn't on macOS's default PATH.
# Homebrew's installer adds /etc/paths.d/homebrew when it can (since mid-2025, when it has sudo);
# a Homebrew installed before that, or without sudo, is on PATH in a new terminal only if the
# user added the `brew shellenv` line the installer printed. ensure_brew_in_path's eval lasts
# only for this run (#247). These add Homebrew's line to the file it names for zsh, only when
# nothing the login shell reads already puts Homebrew's bin on PATH, so a rerun changes nothing.
# Where they can't tell which file that is, they say what to add instead of guessing.
# Identical in macos-ai-tools.sh and macos-work-tools.sh.

# Whether a directory is on every new shell's PATH without help, from /etc/paths and
# /etc/paths.d, which path_helper reads for every login shell.
csa_brew_on_default_path() {
  grep -qsxF "$1" /etc/paths /etc/paths.d/* 2>/dev/null
}

# The startup files the user's login shell reads, where a Homebrew setup would be.
csa_shell_startup_files() {
  local dir="${ZDOTDIR:-$HOME}" conf="${XDG_CONFIG_HOME:-$HOME/.config}" f
  case "${SHELL:-/bin/zsh}" in
    */zsh)
      # zsh reads one .zshenv: ~/.zshenv, or $ZDOTDIR/.zshenv when ZDOTDIR was set before it started.
      # With ZDOTDIR set, which one can't be told from here, so neither counts.
      if [[ "$dir" == "$HOME" ]]; then printf '%s\n' "$HOME/.zshenv"; fi
      printf '%s\n' "$dir/.zprofile" "$dir/.zshrc" "$dir/.zlogin" ;;
    */bash)
      # A login bash reads the first of these that exists, and .bashrc only when that one sources it.
      for f in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
        if [[ -e "$f" ]]; then
          printf '%s\n' "$f"
          if csa_file_names_dir "$f" .bashrc; then printf '%s\n' "$HOME/.bashrc"; fi
          break
        fi
      done ;;
    */fish) printf '%s\n' "$conf/fish/config.fish" "$conf"/fish/conf.d/*.fish ;;
    */tcsh|*/csh)
      # tcsh reads ~/.tcshrc, or ~/.cshrc when there's no ~/.tcshrc; then ~/.login.
      if [[ -e "$HOME/.tcshrc" ]]; then printf '%s\n' "$HOME/.tcshrc"; else printf '%s\n' "$HOME/.cshrc"; fi
      printf '%s\n' "$HOME/.login" ;;
    */sh|*/ksh|*/dash) printf '%s\n' "$HOME/.profile" ;;
    # Any other shell (pwsh, nu, ...): no file known, so the user is told what to add.
  esac
}

# Whether regular file $1 names $2 outside a comment (a # at the start of a line or after a space):
# $2 whole: an absolute path starting the line or after a separator, a bracket, a backtick or a quote
# (so not /Volumes/x/opt/homebrew/bin), and ending, with or without a trailing slash, at the end of
# the line, a separator or a quote (so /opt/homebrew/bin and not /opt/homebrew/bin/python3); or followed by
# /brew shellenv, Homebrew's own line, its brew quoted or not. In an alias or a function too: Homebrew on demand is the
# user's own setup, and an always-on line would override it. Regular files
# only: reading a FIFO would wait for a writer. Bytes, not characters (LC_ALL=C): macOS awk stops at
# a byte that isn't UTF-8, and a scan that stopped would add the line again on every run. One awk,
# not a pipe: under pipefail a grep -q that stops early can fail the pipe it matched in.
csa_file_names_dir() {
  [[ -f "$1" ]] || return 1
  LC_ALL=C awk -v d="$2" -v q="'" '
    { sub(/^#.*/, ""); sub(/[[:space:]]#.*/, ""); s = $0; off = 0
      while ((i = index(s, d)) > 0) {
        p = (off + i == 1) ? "" : substr($0, off + i - 1, 1)
        rest = substr(s, i + length(d)); c = substr(rest, 1, 1); b = substr(rest, 6, 1)
        sh = (substr(rest, 1, 14) == "/brew shellenv") ||
             (substr(rest, 1, 5) == "/brew" && (b == "\"" || b == q || b == "`") && substr(rest, 7, 9) == " shellenv")
        if (c == "/" && !sh) c = substr(rest, 2, 1)
        if ((substr(d, 1, 1) != "/" || p == "" || index(":;=(` \t\"", p) || p == q) &&
            (c == "" || index(":;=)` \t\"", c) || c == q || sh)) { found = 1; exit }
        off += i; s = substr(s, i + 1)
      }
    }
    END { exit !found }' "$1" 2>/dev/null
}

# Whether ~/.zshenv assigns ZDOTDIR anywhere on a line (plain, exported, typeset, or after a test),
# not only reads it: a template's HISTFILE="${ZDOTDIR:-$HOME}/.zsh_history" doesn't move zsh's files.
# A regular file only, as bytes.
csa_zshenv_sets_zdotdir() {
  [[ -f "$HOME/.zshenv" ]] || return 1
  LC_ALL=C grep -Eqs '(^|[^[:alnum:]_$])ZDOTDIR=' "$HOME/.zshenv"
}

# Homebrew's line for the login shell, or nothing where there's no line to give: a shell with
# another syntax, or a prefix with characters a shell would read (only plain path characters are
# written, unquoted, so the line names the prefix exactly as the files are searched for it). The
# plain `brew shellenv`, which every Homebrew accepts, not the installer's newer `shellenv zsh`,
# which one too old for it would turn into an error in every new terminal. fish's form works
# before fish 3.4's $( ).
# shellcheck disable=SC2016  # a literal $( ), for the user's shell to run
csa_brew_shellenv_line() {
  case "$1" in *[!A-Za-z0-9/._+-]*) return 0 ;; esac
  case "${SHELL:-/bin/zsh}" in
    */zsh|*/bash|*/sh|*/ksh|*/dash) printf 'eval "$(%s/bin/brew shellenv)"\n' "$1" ;;
    */fish) printf '%s/bin/brew shellenv | source\n' "$1" ;;
  esac
}

# Where Homebrew's line goes for prefix $1: a zsh startup file; "-" to say what to add instead
# (another login shell, a prefix it won't write, a ZDOTDIR this run and ~/.zshenv disagree on, a
# target that isn't a regular file it can write, a dangling link, or in a directory it
# can't write); or nothing when no line is needed.
csa_brew_shellenv_target() {
  local prefix="$1" f target
  case "${SHELL:-/bin/zsh}" in
    # Shells whose login reads /etc/paths and /etc/paths.d (through path_helper, or fish itself).
    # Any other (Nushell, pwsh) starts from launchd's PATH, which has neither.
    */zsh|*/bash|*/sh|*/ksh|*/dash|*/fish|*/tcsh|*/csh)
      if csa_brew_on_default_path "$prefix/bin"; then return 0; fi ;;
  esac
  # zsh reads ~/.zshenv first, then the rest from $ZDOTDIR when ~/.zshenv sets it. Which files a new
  # terminal reads is certain here only when this run's ZDOTDIR and ~/.zshenv agree: both unset, or
  # set by ~/.zshenv and exported. A ZDOTDIR ~/.zshenv sets without exporting it isn't in this run's
  # environment; one set in ~/.zprofile is, though a new terminal reads ~/.zprofile before it.
  if [[ "${SHELL:-/bin/zsh}" == */zsh ]]; then
    local zdot_set=no zdot_named=no
    if [[ -n "${ZDOTDIR-}" && "$ZDOTDIR" != "$HOME" ]]; then zdot_set=yes; fi
    if csa_zshenv_sets_zdotdir; then zdot_named=yes; fi
    if [[ "$zdot_set" != "$zdot_named" ]]; then
      printf '%s\n' "-"
      return 0
    fi
  fi
  while IFS= read -r f; do
    if csa_file_names_dir "$f" "$prefix/bin"; then return 0; fi
  done < <(csa_shell_startup_files)
  target="${ZDOTDIR:-$HOME}/.zprofile"
  if [[ "${SHELL:-/bin/zsh}" != */zsh || -z "$(csa_brew_shellenv_line "$prefix")" ]] ||
     [[ -L "$target" && ! -e "$target" ]] || [[ -e "$target" && ! -f "$target" ]] ||
     [[ -e "$target" && ! -w "$target" ]] || [[ ! -e "$target" && ! -w "${target%/*}" ]]; then
    printf '%s\n' "-"
  else
    printf '%s\n' "$target"
  fi
}

# For the plan: what csa_persist_brew_shellenv will do, a "?" first when it depends on Homebrew's
# installer. Before Homebrew is installed its prefix is guessed as that installer picks it, from
# `uname -m` in this same shell (so under Rosetta, Intel's). On Apple silicon the installer adds
# /etc/paths.d/homebrew itself when it has sudo, which can't be known before it runs; the run
# checks again after installing.
csa_brew_shellenv_plan_target() {
  local prefix="" maybe="" target
  if has_command brew; then
    prefix="$(brew --prefix 2>/dev/null)" || prefix=""
  elif [[ "$(uname -m)" == arm64 ]]; then
    prefix=/opt/homebrew
    if [[ -d /etc/paths.d ]]; then maybe="?"; fi
  else
    prefix=/usr/local
  fi
  if [[ -z "$prefix" ]]; then return 0; fi
  target="$(csa_brew_shellenv_target "$prefix")"
  if [[ -n "$target" ]]; then printf '%s%s\n' "$maybe" "$target"; fi
}

# The target with $HOME shown as ~, for messages.
csa_tilde() {
  # shellcheck disable=SC2088  # a literal ~, for display
  if [[ "$1" == "$HOME"/* ]]; then printf '~/%s\n' "${1#"$HOME"/}"; else printf '%s\n' "$1"; fi
}

csa_persist_brew_shellenv() {
  local prefix target line
  prefix="$(brew --prefix 2>/dev/null)" || prefix=""
  if [[ -z "$prefix" ]]; then return 0; fi
  target="$(csa_brew_shellenv_target "$prefix")"
  if [[ -z "$target" ]]; then return 0; fi
  line="$(csa_brew_shellenv_line "$prefix")"
  if [[ "$target" == - ]]; then
    if [[ -n "$line" ]]; then
      warn "Homebrew isn't on PATH in new terminals. Add this line to your shell's startup file: $line"
    else
      warn "Homebrew isn't on PATH in new terminals. Add $prefix/bin to PATH in your shell's startup file."
    fi
    return 0
  fi
  info "Adding Homebrew to PATH in $(csa_tilde "$target"), for new terminals"
  if printf '\n%s\n' "$line" >> "$target"; then
    path_updated=1
    CSA_BREW_RC_WRITTEN="$target"
  else
    # A write that failed part-way (a full disk) can leave part of the line: say so.
    warn "Could not write $(csa_tilde "$target"); its last line may be incomplete, so check it. Add this line to it yourself: $line"
  fi
}

# Same class of bug as install_python, narrower blast radius: a stock Mac has no node at
# all, so the `else` branch below installs one and it is fine. This only bites a machine that
# already had an old node - an abandoned nvm install, say - which `has_command node` would
# otherwise accept.
#
# The floor comes from the consumer that asks for most, not from a number we picked - the same
# rule as CSA_PYTHON_MIN. Measured 2026-09-06: wrangler >= 22.0.0, gemini-cli >= 20, typescript
# >= 16.20, codex >= 16. Wrangler binds, because Node here is not just an AI-CLI dependency:
# it is the runtime for building Cloudflare Workers and TypeScript.
CSA_NODE_MIN=22

node_meets_floor() {
  local min="$CSA_NODE_MIN" major
  # `|| major=""` is not decoration: under pipefail a missing or broken `node` makes this
  # pipeline non-zero, the assignment inherits it, and set -e kills the caller. That is the
  # #51 class, and tools/check-pipeline-assignments.py now fails on it.
  major="$(node --version 2>/dev/null | sed 's/^v//; s/\..*//')" || major=""
  if [[ ! "$major" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  (( major >= min ))
}

# What install_node will do (#228), so the plan and the run can't disagree. The Node that matters
# is the one first on PATH: the next npm runs it.
#   keep     - it meets the floor and has npm beside it, whatever installed it
#   foreign  - it isn't Homebrew's (nvm, a .pkg): changing Homebrew's wouldn't change what runs.
#              Homebrew's is a link into its Cellar, or a keg's own bin; on Intel Macs a .pkg
#              Node sits in /usr/local/bin too, Homebrew's prefix, as a plain file.
#   brew     - Homebrew's unversioned node is installed: upgrade and link it, never remove it
#   node24   - install or upgrade node@24 (LTS) and link it
node_action() {
  local first prefix="" target="" homebrews=""
  if node_meets_floor && has_command npm; then
    echo keep
    return 0
  fi
  first="$(command -v node 2>/dev/null)" || first=""
  if has_command brew; then
    prefix="$(brew --prefix 2>/dev/null)" || prefix=""
  fi
  if [[ -n "$first" && -n "$prefix" ]]; then
    case "$first" in
      "$prefix"/Cellar/*|"$prefix"/opt/*) homebrews=1 ;;
      "$prefix"/*)
        if [[ -L "$first" ]]; then
          target="$(readlink "$first" 2>/dev/null)" || target=""
          if [[ "$target" == *Cellar/* ]]; then homebrews=1; fi
        fi
        ;;
    esac
  fi
  if [[ -n "$first" && -z "$homebrews" ]]; then
    echo foreign
  elif has_command brew && brew list --formula node >/dev/null 2>&1; then
    echo brew
  else
    echo node24
  fi
  return 0
}

# The plan's words for node_action's answer.
node_plan_text() {
  local action
  action="$(node_action)" || action=""
  case "$action" in
    keep)
      if has_command brew && brew list --formula node@24 >/dev/null 2>&1; then
        echo "installed ($(get_version node --version)), kept; Homebrew's node@24 upgraded if outdated"
      else
        echo "installed ($(get_version node --version)), kept"
      fi
      ;;
    foreign) echo "$(get_version node --version) at $(command -v node), not Homebrew's: left alone; it needs v${CSA_NODE_MIN} or later with npm" ;;
    brew) echo "upgrade and link Homebrew's node" ;;
    *)
      if has_command brew && brew list --formula node@24 >/dev/null 2>&1; then
        echo "upgrade and link node@24 (LTS)"
      else
        echo "install node@24 (LTS) via Homebrew and link it"
      fi
      ;;
  esac
}

# The plan's answer to "will npm be there when the npm tools install?" (#235): there, missing or
# unsure. install_node leaves a Node that isn't Homebrew's as it is, npm or not, and the npm tools
# then skip (#232): missing. Only a fresh install of node@24 is sure to bring npm: there. Anything
# else relies on a keg that is already installed and has lost its npm, and an upgrade restores it
# only when one is available, while `brew link` leaves a keg Homebrew records as linked as it is,
# whatever links are missing: the plan can't know, so unsure. npm is looked for first, so the
# Homebrew calls are made only when it is missing.
npm_forecast() {
  local action
  if has_command npm; then
    echo there
    return 0
  fi
  action="$(node_action)"
  if [[ "$action" == foreign ]]; then
    echo missing
  elif [[ "$action" == node24 ]] && ! brew list --formula node@24 >/dev/null 2>&1; then
    echo there
  else
    echo unsure
  fi
}

install_node() {
  ensure_brew_in_path

  # Removing Homebrew's node with --ignore-dependencies broke the formulae that need it, and the
  # next `brew upgrade` put it back as their dependency anyway; force-linking node@24 took a
  # working Node's place (#228). Windows keeps a Node that meets the floor the same way.
  local action outdated linked was_linked
  action="$(node_action)" || action=""
  case "$action" in
    keep)
      if brew list --formula node@24 >/dev/null 2>&1; then
        # `brew outdated NAME` exits 1 when NAME is outdated, so read what it prints, not its status.
        outdated="$(brew outdated node@24 2>/dev/null)" || true
        if [[ "$outdated" == *node@24* ]]; then
          # Whether Homebrew's bin/node is node@24's own link, asked before the upgrade can drop it.
          linked="$(brew --prefix 2>/dev/null)/bin/node" || linked=""
          was_linked=""
          if [[ -n "$linked" && "$(readlink "$linked" 2>/dev/null)" == *Cellar/node@24/* ]]; then
            was_linked=1
          fi
          info "Upgrading Node.js (node@24)"
          # An out-of-date Node is not a reason to stop the whole installer.
          brew upgrade node@24 || warn "Could not upgrade Node.js; continuing with the installed version"
          # The upgrade may have moved node and npm: forget the paths bash cached for them (preflight
          # ran npm), or `command -v` reports one that is gone.
          hash -r
          # An upgrade that drops node@24's link leaves no node there (#81), and the npm tools lose
          # its npm with it (#235). Put back that link and only that one: never in place of another
          # Node or a newer Homebrew one (#228). First without --overwrite, so a file in Homebrew's
          # bin that isn't node@24's, such as an npm updated with `npm install -g npm`, stops the
          # link (Homebrew then links nothing) and is kept while another Node can run it and an npm
          # is left. Otherwise the npm tools would fail half-way or be skipped (#241), so the link
          # replaces it, as it did before.
          if [[ -n "$was_linked" && ! -e "$linked" ]]; then
            if brew link --force node@24 >/dev/null 2>&1; then
              :
            elif node_meets_floor && has_command npm; then
              warn "Could not link node@24 without replacing files that aren't its own; they are kept. To replace them, run: brew link --overwrite --force node@24"
            else
              brew link --overwrite --force node@24 >/dev/null 2>&1 \
                || warn "Could not link node@24 - run: brew link --overwrite --force node@24"
            fi
          fi
        fi
      fi
      info "Node.js already installed: $(get_version node --version); kept"
      ;;
    foreign)
      warn "The Node.js first on PATH, $(get_version node --version) at $(command -v node), is not Homebrew's and is below v${CSA_NODE_MIN} or has no npm beside it. It is left alone: put a Node v${CSA_NODE_MIN} or later, with npm, first on PATH, then run this script again."
      return 0
      ;;
    brew)
      info "Upgrading and linking Homebrew's Node.js"
      brew upgrade node >/dev/null 2>&1 || true      # one already current is not an error
      brew link node >/dev/null 2>&1 || true
      ;;
    *)
      # Pin the LTS line for a Node this installs, so both platforms install the same major;
      # Windows installs OpenJS.NodeJS.LTS (#56). node@24 is a versioned, keg-only formula, so
      # rather than reason about what that means, three things were measured on a macos-latest
      # runner (2026-09-16):
      #   - `brew install node@24` exits 1 even when it succeeds, so its status cannot be trusted;
      #   - keg-only is literal: immediately after a successful install there is NO `node` on PATH
      #     at all, so the force-link below is required rather than defensive;
      #   - npm's global prefix is the Homebrew prefix in every one of those states, so wrangler,
      #     codex and gemini installed with `npm -g` keep working across the switch.
      if brew list --formula node@24 >/dev/null 2>&1; then
        info "Upgrading and linking Node.js (node@24)"
        brew upgrade node@24 >/dev/null 2>&1 || true
      else
        info "Installing Node.js LTS (node@24)"
        brew install node@24 || true
        brew list --formula node@24 >/dev/null 2>&1 || abort "Failed to install Node.js"
      fi
      brew link --overwrite --force node@24 >/dev/null 2>&1 \
        || warn "Could not link node@24 - run: brew link --overwrite --force node@24"
      ;;
  esac

  if ! node_meets_floor; then
    warn "The Node.js first on PATH is $(get_version node --version) ($(command -v node || echo none)), below the v${CSA_NODE_MIN} Wrangler needs. Put a newer one first on PATH, then run this script again."
  fi
  return 0
}

install_formula() {
  # Usage: install_formula <label> <formula>
  local label="$1" formula="$2"
  if brew list --formula "$formula" >/dev/null 2>&1; then
    csa_brew_upgrade formula "$formula" "$label"
  else
    info "Installing $label"
    brew install "$formula" || warn "Failed to install $label"
  fi
}

install_cask() {
  # Usage: install_cask <label> <cask> <app_name>
  local label="$1" cask="$2" app_name="$3"

  if has_cask "$cask"; then
    csa_brew_upgrade cask "$cask" "$label"
  elif has_app "$app_name"; then
    info "$label already installed (non-Homebrew); skipping"
  else
    info "Installing $label"
    brew install --cask "$cask" || warn "Failed to install $label"
  fi
}

install_npm_package() {
  # Usage: install_npm_package <label> <package> <bin>
  local label="$1" package="$2" bin="$3"

  # Skip, and carry on: a `return 1` here ended the whole run under `set -e` (#232).
  if ! has_command npm; then
    warn "npm not found; skipping $label. Install Node.js with npm, then run this script again"
    return 0
  fi

  # `install -g <pkg>@latest`, never `update -g <pkg>`: under Homebrew's node@24 the update
  # failed with EACCES writing npm's own npmrc into the read-only keg, on every re-run (#153).
  if has_command "$bin"; then
    info "Updating $label"
    csa_npm install -g "${package}@latest" || warn "Failed to update $label"
  else
    info "Installing $label"
    csa_npm install -g "${package}@latest" || warn "Failed to install $label"
  fi
}

install_core() {
  info "Installing core apps"
  echo ""

  install_formula "Git" "git"
  install_formula "GitHub CLI" "gh"

  local entry label cask app_name
  for entry in "${CSA_CORE_APPS[@]}"; do
    IFS=: read -r label cask app_name <<< "$entry"
    install_cask "$label" "$cask" "$app_name"
  done
}

install_dev() {
  echo ""
  info "Installing developer tools"
  echo ""

  local entry label kind package probe
  for entry in "${CSA_DEV_TOOLS[@]}"; do
    IFS=: read -r label kind package probe <<< "$entry"
    case "$kind" in
      cask)    install_cask "$label" "$package" "$probe" ;;
      formula) install_formula "$label" "$package" ;;
      npm)     install_npm_package "$label" "$package" "$probe" ;;
    esac
  done
}

# ── Post-install setup ─────────────────────────────────────────────

setup_gh_auth() {
  if ! has_command gh; then return 0; fi
  if gh auth status >/dev/null 2>&1; then
    info "GitHub CLI already authenticated"
    return 0
  fi
  if [[ -n "${NONINTERACTIVE-}" ]]; then
    warn "Skipping gh auth login (non-interactive mode)"
    return 0
  fi

  echo ""
  info "GitHub CLI is installed but not authenticated."
  if confirm "Run 'gh auth login' now?"; then
    # --scopes user:email: lets setup_git_identity read the user's primary
    # email via `gh api user/emails` when it's not public on the user
    # profile. Without it that endpoint returns HTTP 404.
    gh auth login --git-protocol https --scopes user:email || warn "gh auth login failed; you can run it manually later"
  fi
}

setup_git_identity() {
  local current_name current_email
  current_name="$(git config --global user.name 2>/dev/null || true)"
  current_email="$(git config --global user.email 2>/dev/null || true)"

  if [[ -n "$current_name" && -n "$current_email" ]]; then
    info "Git identity already configured: $current_name <$current_email>"
    return 0
  fi

  # Need gh authenticated to pull profile info
  if ! has_command gh || ! gh auth status >/dev/null 2>&1; then
    if [[ -z "$current_name" || -z "$current_email" ]]; then
      warn "Git identity not configured. Run these after authenticating with GitHub:"
      [[ -z "$current_name" ]]  && echo "  git config --global user.name \"Your Name\""
      [[ -z "$current_email" ]] && echo "  git config --global user.email \"you@example.com\"" || true
    fi
    return 0
  fi

  # Fetch name and email from GitHub profile
  local gh_name gh_email
  gh_name="$(gh api user --jq '.name // empty' 2>/dev/null || true)"
  gh_email="$(gh api user --jq '.email // empty' 2>/dev/null || true)"

  # If email is private/null, try the emails endpoint
  if [[ -z "$gh_email" ]]; then
    gh_email="$(gh api user/emails --jq '[.[] | select(.primary==true)][0].email // empty' 2>/dev/null || true)"
  fi

  # Use GitHub values only for fields not already set
  local set_name="${current_name:-$gh_name}"
  local set_email="${current_email:-$gh_email}"

  if [[ -z "$set_name" && -z "$set_email" ]]; then
    warn "Could not determine Git identity from GitHub profile."
    warn "Run: git config --global user.name \"Your Name\""
    warn "Run: git config --global user.email \"you@example.com\""
    return 0
  fi

  if [[ -n "${NONINTERACTIVE-}" ]]; then
    # In non-interactive mode, set what we can silently
    [[ -z "$current_name" && -n "$set_name" ]]   && git config --global user.name "$set_name"
    [[ -z "$current_email" && -n "$set_email" ]] && git config --global user.email "$set_email"
    if [[ -n "$set_name" && -n "$set_email" ]]; then
      info "Git identity configured from GitHub profile"
    else
      warn "Git identity partially configured from GitHub profile. Still missing:"
      [[ -z "$set_name" ]]  && echo "  user.name  (run: git config --global user.name \"Your Name\")"
      [[ -z "$set_email" ]] && echo "  user.email (run: git config --global user.email \"you@example.com\")" || true
    fi
    return 0
  fi

  echo ""
  info "Git identity (user.name / user.email) is used in every commit."
  if [[ -z "$current_name" && -n "$set_name" ]]; then
    echo "  Name:  $set_name (from GitHub)"
  fi
  if [[ -z "$current_email" && -n "$set_email" ]]; then
    echo "  Email: $set_email (from GitHub)"
  fi

  if confirm "Set Git identity from your GitHub profile?"; then
    [[ -z "$current_name" && -n "$set_name" ]]   && git config --global user.name "$set_name"   && success "Set user.name to: $set_name"
    [[ -z "$current_email" && -n "$set_email" ]] && git config --global user.email "$set_email" && success "Set user.email to: $set_email"

    # Catch partial success: GitHub didn't expose everything we needed
    # (common cause: existing gh token lacks the user:email scope, so the
    # email fallback returns 404 and we have no email to set).
    if [[ -z "$set_name" || -z "$set_email" ]]; then
      warn "GitHub didn't expose everything. Set manually:"
      [[ -z "$set_name" ]] && echo "  git config --global user.name \"Your Name\""
      if [[ -z "$set_email" ]]; then
        echo "  git config --global user.email \"you@example.com\""
        echo "  (or run 'gh auth refresh --scopes user:email' and re-run this script to pull it from GitHub)"
      fi
    fi
  else
    warn "Skipped. Set manually with:"
    [[ -z "$current_name" ]]  && echo "  git config --global user.name \"Your Name\""
    [[ -z "$current_email" ]] && echo "  git config --global user.email \"you@example.com\"" || true
  fi
}

# ── Summary ─────────────────────────────────────────────────────────

# "  <label> <dots> <value>", the dots padding the label to the column of the lines above it.
summary_line() {
  local dots="..................." width=$((18 - ${#1}))
  if (( width < 3 )); then width=3; fi
  printf '  %s %s %s\n' "$1" "${dots:0:width}" "$2"
}

summary() {
  echo ""
  success "Setup complete! Installed versions:"
  echo ""

  if has_command brew; then
    echo "  Homebrew .......... $(brew --version | head -n1)"
  fi
  if has_command node; then
    echo "  Node.js ........... $(get_version node --version)"
    echo "  npm ............... $(get_version npm --version || true)$(has_command npm || echo "not found")"
  fi
  if has_command git; then
    echo "  Git ............... $(get_version git --version)"
  fi
  if has_command gh; then
    echo "  GitHub CLI ........ $(get_version gh --version)"
  fi

  # Check apps
  local entry label kind probe app_name
  for entry in "${CSA_CORE_APPS[@]}"; do
    IFS=: read -r label _ app_name <<< "$entry"
    if has_app "$app_name"; then
      echo "  $label ............ installed"
    fi
  done

  # Dev tools: an app is reported present, a command by its version.
  if [[ "$INSTALL_DEV" == true ]]; then
    for entry in "${CSA_DEV_TOOLS[@]}"; do
      IFS=: read -r label kind _ probe <<< "$entry"
      if [[ "$kind" == cask ]]; then
        if has_app "$probe"; then
          summary_line "$label" "installed"
        fi
      elif has_command "$probe"; then
        summary_line "$label" "$(get_version "$probe" --version)"
      fi
    done
  fi

  echo ""
  info "Next steps:"
  echo "  - Sign in to $(csa_labels ', and ' "${CSA_CORE_APPS[@]}")"
  if has_command gh && ! gh auth status >/dev/null 2>&1; then
    echo "  - Run 'gh auth login' to authenticate with GitHub"
  fi
  if [[ -z "$(git config --global user.name 2>/dev/null)" ]]; then
    echo "  - Set your Git name: git config --global user.name \"Your Name\""
  fi
  if [[ -z "$(git config --global user.email 2>/dev/null)" ]]; then
    echo "  - Set your Git email: git config --global user.email \"you@example.com\""
  fi
  # Only with the AWS CLI on PATH, as Windows does: a failed install must not be followed by an
  # instruction to run it (#229).
  if [[ "$INSTALL_DEV" == true ]] && has_command aws; then
    echo "  - Run 'aws configure' to set up AWS credentials"
  fi
  echo ""
  echo "  To install AI tools (Claude Code, Codex, Gemini):"
  echo "    (s=\"\$(curl -fsSL -H 'Cache-Control: no-cache' https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/macos-ai-tools.sh)\" && bash -c \"\$s\")"
  echo ""

  # PATH reload banner: only when this run added a line to a shell config (#229, #247). It used to
  # be printed on every run, telling people to reload a ~/.zshrc nothing had written to.
  if [[ "${path_updated}" == "1" ]]; then
    echo ""
    printf "${YELLOW}╔══════════════════════════════════════════════════════════════╗${RESET}\n"
    printf "${YELLOW}║${RESET}${BOLD}  IMPORTANT: Your shell configuration has been updated.       ${RESET}${YELLOW}║${RESET}\n"
    printf "${YELLOW}║${RESET}                                                              ${YELLOW}║${RESET}\n"
    printf "${YELLOW}║${RESET}  To use the newly installed tools, either:                   ${YELLOW}║${RESET}\n"
    printf "${YELLOW}║${RESET}                                                              ${YELLOW}║${RESET}\n"
    printf "${YELLOW}║${RESET}    ${BOLD}1.${RESET} Open a new terminal window or tab                      ${YELLOW}║${RESET}\n"
    printf "${YELLOW}║${RESET}                                                              ${YELLOW}║${RESET}\n"
    printf "${YELLOW}║${RESET}    ${BOLD}2.${RESET} Reload your current session:                           ${YELLOW}║${RESET}\n"
    printf "${YELLOW}║${RESET}                                                              ${YELLOW}║${RESET}\n"
    printf "${YELLOW}║${RESET}       ${GREEN}source ~/.zprofile${RESET}                                     ${YELLOW}║${RESET}\n"
    printf "${YELLOW}║${RESET}                                                              ${YELLOW}║${RESET}\n"
    printf "${YELLOW}╚══════════════════════════════════════════════════════════════╝${RESET}\n"
    echo ""
    if [[ -n "${CSA_BREW_RC_WRITTEN-}" && "$CSA_BREW_RC_WRITTEN" != "$HOME/.zprofile" ]]; then
      echo "  Homebrew's line is in $(csa_tilde "$CSA_BREW_RC_WRITTEN"), not ~/.zprofile: source that file instead, or open a new terminal."
      echo ""
    fi
  fi
}

# ── Main ────────────────────────────────────────────────────────────

main() {
  info "Cloud Security Alliance — macOS Work Tools Setup ${SCRIPT_VERSION}"

  select_profile
  preflight

  if ! confirm "Proceed with installation?"; then
    abort "Aborted."
  fi

  echo ""
  install_xcode_cli_tools
  install_homebrew
  install_node
  install_core

  if [[ "$INSTALL_DEV" == true ]]; then
    install_dev
  fi

  setup_gh_auth
  setup_git_identity
  summary
}

main "$@"
# Must stay the last line: csa_on_exit calls any exit without it a failure (#200).
CSA_COMPLETED=1
