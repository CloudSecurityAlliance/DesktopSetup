# Cloud Security Alliance — Windows AI Tools Setup
#
# Installs:
#   1. Git (via winget, includes Git Bash)
#   2. GitHub CLI (gh, via winget) + authentication
#   3. Python (via winget)
#   4. Node.js LTS (via winget)
#   5. Document toolchain: pandoc + typst (via winget), plus pyyaml +
#      pymupdf (via pip) — required by the document-pipeline plugin
#   6. 1Password (via winget, GUI app — needed for biometric CLI unlock)
#   7. 1Password CLI (via winget)
#   8. Claude Desktop (Anthropic's ClaudeSetup.exe, which asks for admin; auto-updates)
#   9. ChatGPT Desktop (via the Microsoft Store, auto-updates)
#  10. Gemini Desktop (via winget Google.GeminiDesktop, auto-updates)
#  11. Copilot Desktop (via winget Microsoft.Copilot - Microsoft's own package,
#      machine-wide; Edge Update keeps it current) - see docs/desktop-ai-apps.md
#  12. Claude Code (native installer, auto-updates)
#  13. OpenAI Codex CLI (via npm)
#  14. Google Antigravity CLI, `agy` (Google's install script, auto-updates)
#  15. Google Gemini CLI (via npm): updated where it is installed, no longer added
#
# Usage:
#   irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-ai-tools.ps1 -Headers @{'Cache-Control'='no-cache'} | iex

$ErrorActionPreference = 'Stop'

$ScriptVersion = "2026-12-27T08:34Z"

# ── CSA plugin marketplaces ─────────────────────────────────────────
# Plugin marketplaces to register with Claude Code. Each entry is an
# ORG/REPO on GitHub. At install time, each is probed via `gh` for
# accessibility; inaccessible ones (private org repos the user isn't a
# member of) are silently skipped.
#
# KEEP IN SYNC: This array is duplicated in
#   scripts/macos-ai-tools.sh      (installer, macOS)
#   scripts/macos-update.sh        (full updater, macOS)
#   scripts/macos-plugins.sh       (standalone plugins, macOS)
#   scripts/windows-plugins.ps1    (standalone plugins, Windows)
#   scripts/windows-update.ps1     (full updater, Windows)
# All six files hard-code the same list. When adding or removing a
# marketplace, update every file and bump each file's SCRIPT_VERSION /
# $ScriptVersion -- otherwise the scripts will drift.
# One entry per internal MCP server. Top-level, beside $CSA_MARKETPLACES, because the
# installation plan has to enumerate it and a list local to the function that runs it cannot be
# reached from the plan. The macOS side named two of these four by hand and installed all four;
# this side named NONE of them and installed all four, which is the same defect one degree
# worse. Appending here is the whole change needed to add a server.
$CSA_INTERNAL_SETUPS = @(
    'csa-google-workspace-setup.ps1',
    'csa-google-gmail-calendar-setup.ps1',
    'csa-skilljar-setup.ps1',
    'csa-zendesk-setup.ps1'
)

$CSA_MARKETPLACES = @(
    "CloudSecurityAlliance-Internal/Accounting-Plugins"
    "CloudSecurityAlliance-Internal/CINO-Plugins"
    "CloudSecurityAlliance-Internal/CSA-Plugins"
    "CloudSecurityAlliance-Internal/Research-Plugins"
    "CloudSecurityAlliance-Internal/Training-Plugins"
    "CloudSecurityAlliance/csa-plugins-official"
)

# Marketplace name -> GitHub repo. See the matching block in
# scripts/macos-ai-tools.sh for the full rationale.
#
# KEEP IN SYNC: duplicated as plugin_marketplace_repo in
#   scripts/macos-ai-tools.sh
#   scripts/macos-update.sh
#   scripts/macos-plugins.sh
# and as $PluginMarketplaceRepos in
#   scripts/windows-plugins.ps1
#   scripts/windows-update.ps1
$PluginMarketplaceRepos = @{
    'claude-plugins-official'  = 'anthropics/claude-plugins-official'
    'anthropic-agent-skills'   = 'anthropics/skills'
    'accounting-plugins'       = 'CloudSecurityAlliance-Internal/Accounting-Plugins'
    'csa-cino-plugins'         = 'CloudSecurityAlliance-Internal/CINO-Plugins'
    'csa-plugins'              = 'CloudSecurityAlliance-Internal/CSA-Plugins'
    'csa-research-plugins'     = 'CloudSecurityAlliance-Internal/Research-Plugins'
    'csa-training-plugins'     = 'CloudSecurityAlliance-Internal/Training-Plugins'
    'csa-plugins-official'     = 'CloudSecurityAlliance/csa-plugins-official'
}

# ── CSA MCP server ──────────────────────────────────────────────────
# Registers the CSA MCP server with Claude Code (HTTP transport,
# OAuth 2.1 + PKCE). Gated on `gh` access to a canonical CSA-Internal
# repo so this public bootstrap only auto-wires CSA tooling for CSA-
# eligible accounts — not because the server is restricted (it answers
# unauthenticated callers). See scripts/macos-ai-tools.sh for full rationale.
#
# KEEP IN SYNC: same constants and logic in
#   scripts/macos-ai-tools.sh
#   scripts/macos-update.sh
#   scripts/macos-plugins.sh
#   scripts/windows-plugins.ps1
#   scripts/windows-update.ps1
$CSA_MCP_NAME      = 'csa-mcp'
$CSA_MCP_URL       = 'https://cloudsecurityalliance.org/mcp'
$CSA_MCP_GATE_REPO = 'CloudSecurityAlliance-Internal/CSA-Plugins'

# ── Output helpers ──────────────────────────────────────────────────

# Every one of these records what it printed, so "shown to the user" and "in the debug log"
# stop being two decisions. They were two, and a real run cost two wrong diagnoses: a log
# ending mid-run read as a crash when the script had carried on for several more steps, and
# Claude Desktop was judged absent because its registration line never reached the file (#96).
#
# macOS has never had this problem - its logger is a process-wide `tee`, so everything printed
# is captured by construction. Windows has no equivalent, and Start-Transcript is not one:
# it would bypass Write-CsaLog's redaction, and this file is deliberately redacted.
#
# One kind, 'screen', for all four: the prefix already distinguishes them, and a single kind
# means `grep '[screen]'` reconstructs what the terminal showed.
#
# ORDERING: these call Write-CsaLog, which is defined further down. PowerShell resolves at
# call time, so this is safe only while no Write-* call executes before that definition.
# Measured 2026-10-01: the earliest real call in each of the five scripts is after it. That is
# a property of today's code, not a guarantee - so check-log-coverage.py enforces it, because
# the same CommandNotFoundException-to-$null-to-wrong-branch failure has already cost this
# fleet a release (CSA-Plugins, Test-CsaInteractive).
function Write-Info    { param([string]$Message) $l = "==> $Message";      Write-Host $l -ForegroundColor Cyan;   Write-CsaLog $l 'screen' }
function Write-Success { param([string]$Message) $l = "==> $Message";      Write-Host $l -ForegroundColor Green;  Write-CsaLog $l 'screen' }
function Write-Warn    { param([string]$Message) $l = "Warning: $Message"; Write-Host $l -ForegroundColor Yellow; Write-CsaLog $l 'screen' }
function Write-Err     { param([string]$Message) $l = "Error: $Message";   Write-Host $l -ForegroundColor Red;    Write-CsaLog $l 'screen' }
function Abort         { param([string]$Message) Write-Err $Message; exit 1 }

# ── Debug logging ───────────────────────────────────────────────────
#
# CSA_DEBUG=1 records every native command, its output and its exit code to a timestamped
# file, and prints the path. Off by default.
#
#   $env:CSA_DEBUG = '1'
#
# An environment variable rather than a -Debug switch because the documented invocation is
# `irm ... | iex`, which gives the script no argument vector at all (NONINTERACTIVE already
# works this way). CSA_LOG is exported so anything this script invokes - notably the
# CSA-internal setup, fetched and run as a scriptblock - appends to the SAME file. One file
# per run: the person debugging is being asked to send a log, and "send both of them, and
# mind the timestamps" is how half a report goes missing.
#
# Nothing needs to be added at the call sites. Every native command in these scripts already
# goes through Invoke-Native* (check-powershell-native.py enforces it), so the wrappers are
# the one place that has to know about this.
# Accepts either spelling, because both are things people actually type:
#
#   $env:CSA_DEBUG = '1'      # the documented one
#   $CSA_DEBUG = '1'          # the one you type when you forget `$env:`
#
# The second works because `iex` and `& ([ScriptBlock]::Create(...))` both run this text in a
# scope that can see the caller's variables (measured, both shapes). Accepting only the first
# would mean a forgotten `$env:` silently produces no log at all - and the person then reports
# "I ran it with debug on and there was nothing", which is the worst possible outcome for a
# switch whose entire job is producing evidence.
#
# NOT a -Debug parameter: there is no parameter to pass. `irm ... | iex` fetches text and
# executes it, so the script never sees an argument vector. Worth knowing what the plausible
# guesses actually do, since neither is inert in the way you would hope:
#   irm ... --Debug   fails outright - "a positional parameter cannot be found"
#   irm ... -Debug    is a real parameter ON IRM: it sets the debug stream for the DOWNLOAD
#                     and has nothing to do with the script iex then runs. Silent no-op.
function Test-CsaDebugRequested {
    $plain = Get-Variable -Name CSA_DEBUG -ValueOnly -ErrorAction SilentlyContinue
    foreach ($value in @($env:CSA_DEBUG, $plain)) {
        if ($null -eq $value) { continue }
        if ($value -is [bool]) { if ($value) { return $true } else { continue } }
        if ("$value".Trim() -match '^(1|true|yes|on)$') { return $true }
    }
    return $false
}

$SCRIPT_LABEL = 'windows-ai-tools.ps1'
$CsaRerunSet = ''   # what the re-run command must set first
$CsaRawBase = 'https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts'
$CsaDebug = Test-CsaDebugRequested
# Normalise it into the environment, so a child process inherits the setting whichever way it
# was given. The CSA-internal setup is a separate process and reads $env:CSA_DEBUG only.
if ($CsaDebug) { $env:CSA_DEBUG = '1' }
$CsaLog = $null
# Set by the last line of the run. Read by Write-CsaLogTail from a finally, which cannot
# otherwise tell a completed run from an aborted one.
$script:CsaCompleted = $false
$script:CsaSshRuleSaid = $false   # Add-CsaMarketplace says it once a run

if ($CsaDebug) {
    if ($env:CSA_LOG) {
        $CsaLog = $env:CSA_LOG
    } else {
        $CsaLog = Join-Path $env:USERPROFILE ("desktopsetup-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
        $env:CSA_LOG = $CsaLog
    }
}

# Redacted by shape, keeping the key so the line stays diagnostic: `client_secret: <redacted>`
# still tells you which line failed, `<redacted>` does not. EVERY pattern must define the
# 'keep' group even when it captures nothing - .NET leaves an unknown group reference in the
# replacement as LITERAL TEXT, so a pattern without one writes '${keep}' into the log.
#
# The key/value pattern tolerates the JSON shape ("client_secret": "..."), because the quote
# between key and colon otherwise breaks the match - and that is exactly how a credentials
# file is written.
#
# The first is for a token that is the address's whole user part, https://TOKEN@host, also with an
# empty password or GitHub's x-oauth-basic (#244). `git` is a name, not a secret, and is kept.
$CsaSecretPatterns = @(
    '(?<keep>https?://)(?!git@)[^/:@?#\s,''<>]+(?=(:(x-oauth-basic)?)?@)',
    '(?<keep>://[^/:@?#\s]*:)[^/@?#\s]+(?=@)',
    '(?<keep>(oauth_token|client_secret|refresh_token|access_token|private_key)"?\s*[:=]\s*"?)[^\s,}"]+',
    '(?<keep>)(gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{20,})',
    '(?<keep>"?temp_clone_token"?\s*[:=]\s*"?)[A-Za-z0-9]{16,}',
    '(?<keep>Bearer\s+)\S{16,}',
    '(?<keep>)ya29\.[A-Za-z0-9._-]{20,}'
)

function Write-CsaLog {
    param([string]$Line, [string]$Kind = 'log')
    if (-not $CsaLog) { return }
    $redacted = $Line
    foreach ($pattern in $CsaSecretPatterns) {
        $redacted = [regex]::Replace($redacted, $pattern, '${keep}<redacted>',
                                     [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
    # One line onto the end of the log. Retried for up to half a second while another process
    # holds the file (#258): measured on Windows 11 with Defender on, a file written moments
    # earlier is now and then held open for a moment, and under Windows PowerShell 5.1 a plain
    # Add-Content then fails and the catch below silently drops the line. UTF-8 without a BOM,
    # as Add-Content -Encoding UTF8 appends.
    $append = {
        param([string]$Text)
        $file = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CsaLog)
        $until = [DateTime]::UtcNow.AddMilliseconds(500)
        while ($true) {
            try { [System.IO.File]::AppendAllText($file, $Text + "`r`n", (New-Object System.Text.UTF8Encoding $false)); return }
            catch [System.IO.IOException] {
                if ([DateTime]::UtcNow -gt $until) { throw }
                Start-Sleep -Milliseconds 20
            }
        }
    }
    try {
        if (-not (Test-Path -LiteralPath $CsaLog)) {
            "=== DesktopSetup $(Get-Date -Format o) ===" | Set-Content -LiteralPath $CsaLog -Encoding UTF8
            & $append "This log is REDACTED for known credential shapes, but review it before sharing."
            & $append "PowerShell $($PSVersionTable.PSVersion) $($PSVersionTable.PSEdition) on $env:COMPUTERNAME"
            # The console codepage, because it has caused two failures in this work that looked
            # like nothing of the kind. A checker crashed with UnicodeDecodeError reading UTF-8
            # script text on a cp1252 box - and passed in CI, where the runner is UTF-8. A probe
            # died printing U+FEFF for the same reason. Neither was guessable from a log that
            # did not say what the codepage was.
            #
            # And whether a prompt was even possible: "the script hung" and "the script asked a
            # question nobody could answer" are the same lines in a log otherwise.
            ("codepage {0} / console {1}; stdin-redirected={2}; NONINTERACTIVE={3}; CI={4}" -f `
                (Get-Culture).Name,
                [Console]::OutputEncoding.WebName,
                [Console]::IsInputRedirected,
                $(if ($env:NONINTERACTIVE) { $env:NONINTERACTIVE } else { '<unset>' }),
                $(if ($env:CI) { $env:CI } else { '<unset>' })) | ForEach-Object { & $append $_ }
            # A bare native call piped to Out-Null. Not through a wrapper: the wrappers call
            # THIS, and the recursion would be unbounded.
            icacls $CsaLog /inheritance:r /grant:r "$($env:USERNAME):(R,W)" | Out-Null
        }
        & $append ("{0:HH:mm:ss} [{1}] {2}" -f (Get-Date), $Kind, $redacted)
    } catch { }   # a log that cannot be written must never stop the install
}

# What a wrapper records. Kept in one place so all four agree: the command as written, its
# exit code, and its output - the last being the part that matters, since a discarded stderr
# is a discarded diagnosis.
# Printed at the end of every run, either way. The moment somebody needs the logging
# incantation is the moment the run went wrong - not later, in a README they are not reading.
# What this machine IS, written to the debug log at the end of every CSA_DEBUG run.
#
# The log recorded 100 commands and no answer to "what is this machine". Every diagnosis in
# the 2026-09/10 Windows work needed the second: which interpreter a server ended up on,
# whether a credential had ever arrived, whether the fix had reached the box at all. Those
# were each reconstructed by hand, from absences.
#
# This is also the audit that cannot currently be taken on macOS at all (DesktopSetup#119 §4):
# where each server keeps its token there is unmeasured, and one `CSA_DEBUG=1` run would
# answer it on either platform. That is why it is one function with a stated format rather
# than a few extra log lines - its value is being comparable across machines and across time.
#
# THE PRIVACY BOUNDARY IS NOT OPTIONAL. Existence, sizes, timestamps, versions and KEY NAMES
# only - never a file's contents and never an environment VALUE. claude_desktop_config.json
# holds inlined secrets today (CSA-Plugins#132), so this lists its server names and nothing
# else. The log is designed to be emailed.
function Write-CsaStateSnapshot {
    if (-not $CsaLog) { return }
    Write-CsaLog '=== state snapshot: what this machine is ===' 'info'

    # -- the toolchain, versions only -------------------------------------------------------
    foreach ($t in @(
        @('git', @('--version')), @('gh', @('--version')), @('python', @('--version')),
        @('node', @('--version')), @('npm', @('--version')), @('uv', @('--version')),
        @('claude', @('--version')), @('codex', @('--version')), @('gemini', @('--version'))
    )) {
        $v = Get-ToolVersion $t[0] $t[1]
        Write-CsaLog ("  tool {0,-8} {1}" -f $t[0], $(if ($v) { $v } else { '<absent>' })) 'state'
    }
    $pyCmd = Get-Command python -ErrorAction SilentlyContinue
    Write-CsaLog ("  python path       {0}" -f $(if ($pyCmd) { $pyCmd.Source } else { '<absent>' })) 'state'
    Write-CsaLog ("  python Store stub {0}" -f (Test-PythonStoreStub)) 'state'

    # -- the MCP fleet: version AND interpreter, which is the pair that has gone wrong -------
    # A server can be at the right version on the wrong interpreter - that was CSA-Plugins#133,
    # four servers silently on Python 3.10 while the installer had provisioned 3.14. Neither
    # number alone would have shown it.
    $uvRoot = $null
    if (Has-Command uv) { $uvRoot = (Invoke-NativeOutput { uv tool dir } | Select-Object -First 1) }
    foreach ($setup in $CSA_INTERNAL_SETUPS) {
        $name = $setup -replace '-setup\.ps1$', ''
        $ver = '<not installed>'
        $py = '-'
        $locked = '-'
        if ($uvRoot) {
            $dir = Join-Path $uvRoot.Trim() $name
            if (Test-Path (Join-Path $dir 'pyvenv.cfg')) {
                $m = Select-String -Path (Join-Path $dir 'pyvenv.cfg') -Pattern '^version_info\s*=\s*(.+)$'
                if ($m) { $py = $m.Matches[0].Groups[1].Value.Trim() }
                $sp = Join-Path $dir 'Lib\site-packages'
                $distinfo = Get-ChildItem $sp -Filter "$($name -replace '-','_')-*.dist-info" -Directory -ErrorAction SilentlyContinue |
                            Select-Object -First 1
                if ($distinfo) { $ver = ($distinfo.Name -replace '^.*?-', '') -replace '\.dist-info$', '' }
                elseif (Test-Path $sp) { $ver = '<site-packages present, no dist-info>' }
                else { $ver = '<HUSK: pyvenv.cfg but no site-packages>' }
            }
            # Entry-point lock state, read from uv's own receipt. Cheap, and it is the fact a
            # failed rebuild turns on.
            $receipt = Join-Path $dir 'uv-receipt.toml'
            if (Test-Path $receipt) {
                $held = @()
                foreach ($mm in [regex]::Matches((Get-Content $receipt -Raw), 'install-path\s*=\s*"([^"]+)"')) {
                    $ep = $mm.Groups[1].Value
                    if (-not (Test-Path $ep)) { $held += ((Split-Path $ep -Leaf) + ':missing'); continue }
                    try {
                        $fs = [System.IO.File]::Open($ep, 'Open', 'ReadWrite', 'None'); $fs.Close(); $fs.Dispose()
                    } catch { $held += ((Split-Path $ep -Leaf) + ':HELD') }
                }
                $locked = $(if ($held) { $held -join ',' } else { 'all free' })
            }
        }
        Write-CsaLog ("  server {0,-28} {1,-22} python {2,-8} entrypoints {3}" -f $name, $ver, $py, $locked) 'state'
    }

    # -- credentials: EXISTENCE and mtime only, never contents ------------------------------
    # The four servers use four different conventions, which is itself worth recording: three
    # ~/.csa_* dot-directories and one XDG path, on Windows.
    $home_ = $env:USERPROFILE
    foreach ($c in @(
        @('gmail client',     (Join-Path $home_ '.csa_google_gmail_calendar\client_secret.json')),
        @('gmail token',      (Join-Path $home_ '.csa_google_gmail_calendar\token.json')),
        @('workspace client', (Join-Path $home_ '.csa_google_workspace\client_secret.json')),
        @('workspace token',  (Join-Path $home_ '.csa_google_workspace\token.json')),
        @('skilljar env',     (Join-Path $home_ '.csa_skilljar\skilljar.env')),
        @('zendesk tokens',   (Join-Path $home_ '.config\csa-zendesk\tokens.json'))
    )) {
        $p = $c[1]
        if (Test-Path $p) {
            $i = Get-Item $p
            Write-CsaLog ("  cred   {0,-18} present  {1,6} bytes  {2}" -f $c[0], $i.Length,
                          $i.LastWriteTime.ToString('yyyy-MM-dd')) 'state'
        } else {
            Write-CsaLog ("  cred   {0,-18} ABSENT" -f $c[0]) 'state'
        }
    }

    # -- client registration: names only ----------------------------------------------------
    if (Has-Command claude) {
        # Only the csa-* rows are read out. `claude mcp list` health-checks EVERY registered
        # server, so on a real machine it returned 22 entries including a staff member's
        # unrelated connectors - slow, noisy, and none of it this fleet's business. The total
        # is still recorded, because "22 registered, 4 of them ours" is the useful shape.
        $listing = @(Invoke-NativeOutput { claude mcp list } | Where-Object { $_ -match '^\S' })
        $ours = @($listing | Where-Object { $_ -match '^csa-' })
        Write-CsaLog ("  claude mcp list   {0} entries registered, {1} of them csa-*" -f `
                      $listing.Count, $ours.Count) 'state'
        foreach ($l in $ours) { Write-CsaLog ("    " + $l) 'state' }
    }
    # The Desktop config holds inlined secrets today, so only the SERVER NAMES are read out.
    $deskCfg = Join-Path $env:APPDATA 'Claude\claude_desktop_config.json'
    if (Test-Path $deskCfg) {
        $names = Invoke-NativeOutput {
            python -c "import json,sys; print(' '.join(sorted(json.load(open(sys.argv[1])).get('mcpServers',{}))))" $deskCfg
        }
        Write-CsaLog ("  desktop config    servers: {0}" -f $(if ($names) { ($names -join ' ') } else { '<unreadable>' })) 'state'
    } else {
        Write-CsaLog '  desktop config    ABSENT' 'state'
    }
}

# When and how the run ended. Its ABSENCE was the defect: #96 diagnosed a crash from a log
# whose last line was an ordinary successful command, because nothing marked the end. A log
# that stops is indistinguishable from a log that was cut off.
#
# Called from a finally, so it also appears after an Abort or an unhandled exception - the two
# cases where a missing terminator is most misleading. Measured on 5.1: `finally` runs on
# `exit` and the exit code survives.
function Write-CsaLogTail {
    if (-not $CsaLog) { return }
    $how = if ($script:CsaCompleted) { 'completed' } else { 'ENDED EARLY (aborted, or threw)' }
    Write-CsaLog ("=== end of {0} {1}: {2} ===" -f $SCRIPT_LABEL, $ScriptVersion, $how) 'info'
}

function Show-CsaDebugHint {
    if ($CsaLog) {
        Write-Info "debug log: $CsaLog  (redacted, but review before sharing)"
    } else {
        # The exact command, on ONE line joined with ';'. Not "the same command": somebody
        # reading this has just watched something go wrong, and asking them to reconstruct
        # what they typed is asking them to give up. One line because pasting two at once
        # has been observed to close the console - see the README.
        Write-Host "  if anything above went wrong, re-run with logging on and send the log:" -ForegroundColor DarkGray
        Write-Host "    `$env:CSA_DEBUG = '1'; ${CsaRerunSet}irm $CsaRawBase/$SCRIPT_LABEL -Headers @{'Cache-Control'='no-cache'} | iex" -ForegroundColor DarkGray
    }
}

# A scriptblock's source text, plus the values of any variables in it.
#
# $Call.ToString() is the SOURCE, so a real log said `winget list --exact --id $pkg.Id` and
# `gh api "repos/$CSA_MCP_GATE_REPO"` - true, and useless for answering "which package?" or
# "which repo?". The values are reachable, because PowerShell resolves variables dynamically:
# a wrapper called from a loop can see that loop's $pkg.
#
# It ANNOTATES rather than substitutes, and that is the whole design. Rewriting the command
# with values filled in was tried first, via ExpandString, and every version of it produced
# log lines that misrepresented what ran:
#
#   $pkg.Id                 ->  --id @{Id=Git.Git}.Id   (object stringified, `.Id` left as text)
#   $pkg.Id.ToUpper()       ->  echo r()                (the regex ate a prefix of the chain)
#   $doesNotExist.Thing     ->  echo                    (reads as "ran with no argument")
#
# A log that says the wrong thing is worse than one that says a vague thing, and each guard
# added revealed another hole. Appending cannot have that failure mode: the command is
# reproduced verbatim, and a value that cannot be resolved is simply not mentioned. Nothing is
# ever executed to produce it either - properties are walked through psobject, so a method
# call in the source is data, not something to run.
function Expand-CsaCommandText {
    param([scriptblock]$Call)
    $text = $Call.ToString().Trim() -replace '\s+', ' '
    $seen = @{}
    $parts = @()
    foreach ($match in [regex]::Matches($text, '\$(\w+(?:\.\w+)*)')) {
        $path = $match.Groups[1].Value
        if ($seen.ContainsKey($path)) { continue }
        $seen[$path] = $true
        $names = $path -split '\.'
        $value = Get-Variable -Name $names[0] -ValueOnly -ErrorAction SilentlyContinue
        # `1..($names.Count - 1)` is NOT empty for a single-element path: 1..0 counts DOWN in
        # PowerShell, giving {1, 0}. So a plain `$py` walked to $names[1] (null) and then back
        # to $names[0], resolved to nothing, and was silently dropped - which is why the plain
        # variables, the most useful ones, were the only ones not annotated.
        $rest = @()
        if ($names.Count -gt 1) { $rest = $names[1..($names.Count - 1)] }
        foreach ($name in $rest) {
            if ($null -eq $value) { break }
            $property = $value.psobject.Properties[$name]
            if (-not $property) { $value = $null; break }
            $value = $property.Value
        }
        # Scalars only, and short ones. A hashtable or an object renders as @{...} or a type
        # name, which is noise, and a long value belongs in the output lines rather than in
        # the command line.
        if ($null -eq $value -or $value -is [System.Collections.IEnumerable] -and $value -isnot [string]) { continue }
        $rendered = "$value"
        if (-not $rendered -or $rendered.Length -gt 120) { continue }
        $parts += "$path=$rendered"
    }
    if ($parts.Count) { return "$text  [" + ($parts -join '; ') + "]" }
    return $text
}

# Is this output a base64 blob? Measured on a real 6,567-line debug log: 5,390 of its lines -
# 82% of the entire file - were the base64 of the four fetched setup scripts, because
# `gh api --jq '.content'` returns base64 and this function logged every line of it.
#
# That is not merely noise. The setup scripts already explain why it is the wrong thing to log,
# in the comment covering the credential fetch they deliberately exclude: "a redaction rule
# cannot recognise a base64 blob". No secret is leaking here - the credential fetch is a
# separate call and is correctly unlogged - but a person asked to review a log before sharing
# it cannot review 5,390 lines of base64, and the redactor cannot inspect them either.
#
# A length and a hash are BETTER evidence than the blob: they prove what was fetched and can be
# compared against the gate repo, in one line somebody can actually read.
function Test-CsaLooksBase64 {
    param([string[]]$Lines)
    $real = @($Lines | Where-Object { $_.Trim() })
    if ($real.Count -lt 8) { return $false }
    $long = @($real | Where-Object { $_.Length -ge 60 -and $_ -match '^[A-Za-z0-9+/=]+$' })
    return ($long.Count / $real.Count) -ge 0.9
}

function Write-CsaNativeLog {
    param([scriptblock]$Call, [int]$Code, [string]$Output)
    if (-not $CsaLog) { return }
    Write-CsaLog ("{0} -> exit {1}" -f (Expand-CsaCommandText $Call), $Code) 'run'
    if (-not $Output) { return }
    $lines = $Output -split "`r?`n"

    if (Test-CsaLooksBase64 $lines) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $h = [BitConverter]::ToString($sha.ComputeHash(
                [System.Text.Encoding]::UTF8.GetBytes($Output))).Replace('-', '').Substring(0, 16)
        } finally { $sha.Dispose() }
        Write-CsaLog ("<base64 omitted: {0} lines, {1} bytes, sha256 {2}>" -f `
            $lines.Count, $Output.Length, $h.ToLower()) 'out'
        return
    }

    # A long SUCCESSFUL command gets its middle elided; a FAILING one never does. The log
    # exists for failures, so evidence is only ever dropped where there is nothing to diagnose.
    # The marker states the count, because output that is quietly incomplete is worse than
    # output that is long.
    if ($Code -eq 0 -and $lines.Count -gt 60) {
        foreach ($line in $lines[0..29]) { Write-CsaLog $line 'out' }
        # The format string is parenthesised BEFORE -f. Without the inner parens, -f binds
        # tighter than + and formats only the SECOND fragment - which has no {0} - so the log
        # read "<{0} lines elided". Identical precedence trap to `-What 'pkg ' + $why` binding
        # only the literal and silently dropping the reason (CSA-Plugins, measured with an
        # argument probe). PowerShell accepts a malformed argument list without complaint.
        Write-CsaLog (("<{0} lines elided; the command succeeded, so they are not diagnostic. " +
                       "A non-zero exit is never elided.>") -f ($lines.Count - 40)) 'out'
        foreach ($line in $lines[($lines.Count - 10)..($lines.Count - 1)]) { Write-CsaLog $line 'out' }
        return
    }

    foreach ($line in $lines) { Write-CsaLog $line 'out' }
}

# AFTER the definitions above, not up where $CsaLog is decided. PowerShell does not hoist
# functions: a call placed earlier in the file than its `function` statement fails at runtime
# with "the term 'Write-CsaLog' is not recognized" - which is exactly what the first version
# of this did, and nothing local caught it. The parse check only parses, and the Pester tests
# load each function on its own. It took a run on a real Windows machine.
if ($CsaDebug -and $CsaLog) {
    Write-Info "debug logging to $CsaLog"
    # Decode native output as UTF-8 while logging. [Console]::OutputEncoding was measured at
    # cp437 (IBM437) on a real machine, and PowerShell decodes a native command's stdout with
    # it - so gh's UTF-8 checkmark arrived as three cp437 characters and reached the log as the
    # bytes 47 A3 F4. The corruption happens at DECODE, so writing the file as UTF-8 alone
    # would faithfully record the wrong characters.
    #
    # Only under CSA_DEBUG, and deliberately not restored: a normal run is untouched, so this
    # cannot affect anybody who did not ask for a log, and the process is about to end anyway.
    try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }
    # Create the file NOW rather than on the first command that gets logged. A script can
    # abort before running anything - the Administrator guard and the preconditions both do -
    # and then the path announced above names a file that does not exist. "Send me the log"
    # then sends nothing, and the one fact worth having (which check refused to proceed) is
    # lost with it.
    Write-CsaLog ("{0} {1} starting; CSA_DEBUG=1, no argument vector (irm|iex)" -f $SCRIPT_LABEL, $ScriptVersion) 'info'
}


# ── Utility functions ───────────────────────────────────────────────

function Has-Command {
    param([string]$Name)
    return [bool](Get-Command $Name -ErrorAction SilentlyContinue)
}

function Get-ToolVersion {
    param([string]$Command, [string[]]$Arguments)
    if (Has-Command $Command) {
        try {
            $output = & $Command @Arguments 2>$null
            if ($output) { return ($output | Select-Object -First 1) }
        } catch {}
    }
    return $null
}

# Query winget for an exact-id package, return its Version field or $null
# if not installed / parse failed. Winget's columnar output varies in
# width, so we look for a line that contains the ID followed by at least
# one non-whitespace token (the version). Graceful degradation: callers
# should treat $null as "installed but version unknown" only if a
# separate presence check has already passed.
function Get-WingetVersion {
    param([string]$Id)
    $output = Invoke-NativeOutput { winget list --exact --id $Id --accept-source-agreements }
    if (-not $output) { return $null }
    # winget may print a version as "> 8.12.50.20", which is not a version called ">" (#268).
    $pattern = [regex]::Escape($Id) + '\s+(?:[<>]\s+)?(\S+)'
    foreach ($line in $output) {
        if ($line -match $pattern) {
            return $matches[1]
        }
    }
    return $null
}

function Confirm-Step {
    param([string]$Message)
    # Logged BEFORE Read-Host blocks, which is the point: "waiting on a human" and "hung" are
    # indistinguishable in a log that only records what happened afterwards, and a prompt that
    # had lost its value was the actual bug the last investigation was looking for (#96).
    $question = "$Message [Y/n]"
    if ($env:NONINTERACTIVE -eq '1') {
        Write-CsaLog "$question -> auto-yes (NONINTERACTIVE)" 'prompt'
        return $true
    }
    Write-CsaLog $question 'prompt'
    $reply = Read-Host $question
    # End of input is not consent: Read-Host returns $null there (measured on pwsh 7.6; 5.1 not
    # measured), and it is answered no here, and logged as such, rather than left to the test
    # below. confirm() in the .sh scripts answers no the same way (review of f18337c, M2).
    if ($null -eq $reply) {
        Write-CsaLog "no answer: input closed -> no" 'prompt'
        return $false
    }
    Write-CsaLog "answered: '$reply'" 'prompt'
    return ($reply -eq '' -or $reply -match '^[Yy]')
}

# Take in what an install added to the registry's PATH, and keep what this window already had. It used to
# replace the window's PATH, so a Node that only this window had (fnm's, a portable one) was in the plan
# and gone from the run, which then installed a second one (#238). New Machine folders go first, so the
# copy just installed is the one that runs. New User folders go last: anyone can write to those, and they
# must not come before Windows' own.
function Refresh-Path {
    param([string]$Machine = [System.Environment]::GetEnvironmentVariable("PATH", "Machine"),
          [string]$User = [System.Environment]::GetEnvironmentVariable("PATH", "User"))
    $session = @($env:PATH -split ';' | Where-Object { $_ })
    $seen = @{}
    foreach ($dir in $session) { $seen[$dir.TrimEnd('\')] = $true }
    $added = foreach ($scope in $Machine, $User) {
        , @(foreach ($dir in @($scope -split ';' | Where-Object { $_ })) {
            if (-not $seen[$dir.TrimEnd('\')]) { $seen[$dir.TrimEnd('\')] = $true; $dir }
        })
    }
    $env:PATH = (@($added[0]) + $session + @($added[1])) -join ';'
}

# Is the program there after `winget install`? For one that is installed and current, winget says "no
# newer version" (0x8A15002B) or "already installed" (0x8A150061), not 0. Measured with winget 1.30.
function Test-WingetInstallWorked {
    return $LASTEXITCODE -in @(0, -1978335189, -1978335135)
}

# The script asks winget to install a program when its command isn't on PATH. When winget already had it,
# only the folder was missing from PATH (#238): use it from its folder, and say so.
function Use-ProgramFolder {
    param([string]$Command, [string]$Folder)
    Refresh-Path
    if (-not (Has-Command $Command) -and (Test-Path -LiteralPath $Folder)) {
        $env:PATH = "$Folder;$env:PATH"
        Write-Warn "$Command is installed, but its folder is not on your PATH. Add it, or new windows won't find it: $Folder"
    }
}

# Run a native command, swallow stdout+stderr, return its exit code.
# Why: under $ErrorActionPreference='Stop', a native command that exits
# non-zero AND writes to stderr (e.g. `gh auth status` when logged out)
# is promoted to a terminating NativeCommandError before $LASTEXITCODE
# can be checked. This wrapper absorbs the promotion so callers can
# branch on the exit code as intended.
function Invoke-NativeQuiet {
    param([scriptblock]$Call)
    # $ErrorActionPreference='Continue' for the duration, not just a try/catch. Under
    # Windows PowerShell 5.1 the catch alone still turns a SUCCESSFUL command that wrote
    # to stderr into a failure — measured: this returned $null on 5.1 and the real value
    # on pwsh 7 for the same input. Callers use these as probes (`if ($x -and ...)`), so
    # that silently reported 'not installed' for anything winget or npm was chatty about.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        # `*> $null` throws the output away, which is right for a probe and wrong for a
        # debug log - the discarded text is the diagnosis. With logging on it is captured
        # and written down instead; the caller still gets only the exit code either way.
        if ($CsaLog) {
            $captured = (& $Call 2>&1 | ForEach-Object {
                if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { $_ }
            } | Out-String).Trim()
            $code = $LASTEXITCODE
            Write-CsaNativeLog $Call $code $captured
            return $code
        }
        & $Call *> $null
        return $LASTEXITCODE
    }
    catch { Write-CsaNativeLog $Call 1 $_.Exception.Message; return 1 }
    finally { $ErrorActionPreference = $prev }
}

# Run a native command with its output VISIBLE, shielded against NativeCommandError,
# returning the exit code. The fourth member of this family, for the case the other
# three cannot serve: an installer or download whose progress the user should see.
#
# Why it is needed at all: a bare native call is unsafe under
# $ErrorActionPreference='Stop'. npm prints deprecation warnings to stderr as a matter
# of routine and winget occasionally does too, and either terminates the script BEFORE
# the caller's `if ($LASTEXITCODE -ne 0)` can run — so the script's own error handling
# becomes unreachable exactly when it is needed. Setting 'Continue' for the duration
# suppresses the promotion without hiding anything.
#
# Callers keep using `if ($LASTEXITCODE -ne 0)` after this: $LASTEXITCODE is global and
# is still the native command's, because nothing between it and the caller runs another
# native command. Assign the result to $null rather than letting it fall out, or the
# exit code prints into the transcript.
function Invoke-NativeShow {
    param([scriptblock]$Call)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        # Output goes to the console, so with logging off there is nothing to intercept and
        # this stays a plain pass-through. With logging on it is teed, not captured, because
        # this wrapper's whole purpose is that the user sees the command work.
        if ($CsaLog) {
            $captured = & $Call 2>&1 | ForEach-Object {
                if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { $_ }
            } | Tee-Object -Variable teed | Out-String
            $code = $LASTEXITCODE
            Write-CsaNativeLog $Call $code $captured
            return $code
        }
        & $Call
        return $LASTEXITCODE
    }
    catch { Write-CsaNativeLog $Call 1 $_.Exception.Message; return 1 }
    finally { $ErrorActionPreference = $prev }
}

# Run npm with its output visible but its install-scripts noise removed — the PowerShell half
# of the bash `csa_npm`, and the same reasoning (see macos-ai-tools.sh). npm 11.19+ ends every
# global install with five lines of `npm warn install-scripts`, announcing that a FUTURE npm
# will run native packages' install scripts only from an allowlist. They still run today; the
# block is a pre-announcement. The people running this installer do not use npm and cannot tell
# that from a failure, which is what issue #51 was.
#
# The $CsaLog branch deliberately does NOT filter: the moment anyone is actually debugging an
# npm problem, those are the lines that diagnose it.
#
# Where the bash side has to choose `sed` over `grep -v` to keep npm's exit status, the hazard
# on this side is the one this whole family exists for. Filtering means piping, and a pipe is
# no safer than a bare call under $ErrorActionPreference='Stop' — a SUCCESSFUL npm that wrote
# to stderr still terminates the caller on 5.1. 'Continue' goes on first, as in the siblings.
# $LASTEXITCODE survives the pipeline because ForEach-Object and Where-Object are cmdlets, not
# native commands, so nothing between npm and the caller resets it.
function Invoke-NativeNpm {
    param([scriptblock]$Call)
    $noise = '^npm warn install-scripts|looking for funding$|run `npm fund` for details$'
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($CsaLog) {
            $captured = & $Call 2>&1 | ForEach-Object {
                if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { $_ }
            } | Tee-Object -Variable teed | Out-String
            $code = $LASTEXITCODE
            Write-CsaNativeLog $Call $code $captured
            return $code
        }
        & $Call 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { $_ }
        } | Where-Object { $_ -notmatch $noise }
        return $LASTEXITCODE
    }
    catch { Write-CsaNativeLog $Call 1 $_.Exception.Message; return 1 }
    finally { $ErrorActionPreference = $prev }
}

# Run a native command, shield against NativeCommandError, and return both
# the merged stdout+stderr output (as a trimmed string) and the exit code.
# Used when a caller needs to surface the command's error text on failure
# (e.g. `claude plugin marketplace add` schema-validation errors).
function Invoke-NativeCapture {
    param([scriptblock]$Call)
    # $ErrorActionPreference='Continue' for the duration, not just a try/catch. Under
    # Windows PowerShell 5.1 the catch alone still turns a SUCCESSFUL command that wrote
    # to stderr into a failure — measured: this returned $null on 5.1 and the real value
    # on pwsh 7 for the same input. Callers use these as probes (`if ($x -and ...)`), so
    # that silently reported 'not installed' for anything winget or npm was chatty about.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        # Unwrap the ErrorRecords `2>&1` makes of stderr. Without this the capture carries
        # PowerShell's decoration - "At line:N char:M", the source line, CategoryInfo -
        # ahead of the message. NOT .TargetObject, which is null for these records and
        # produced an entirely EMPTY capture when tried (measured on 5.1.26100).
        $output = (& $Call 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { $_ }
        } | Out-String).Trim()
        $code = $LASTEXITCODE
        Write-CsaNativeLog $Call $code $output
        return [pscustomobject]@{ ExitCode = $code; Output = $output }
    } catch {
        Write-CsaNativeLog $Call 1 $_.Exception.Message
        return [pscustomobject]@{ ExitCode = 1; Output = $_.Exception.Message }
    } finally {
        $ErrorActionPreference = $prev
    }
}

# Run a native command, swallow stderr, return stdout on success or $null
# on failure. Same NativeCommandError shield as Invoke-NativeQuiet, but
# preserves stdout so callers can capture values (e.g. `gh api user --jq`).
# Note: `2>$null` alone does NOT prevent NativeCommandError promotion in
# Windows PowerShell 5.1 — the try/catch is required.
function Invoke-NativeOutput {
    param([scriptblock]$Call)
    # $ErrorActionPreference='Continue' for the duration, not just a try/catch. Under
    # Windows PowerShell 5.1 the catch alone still turns a SUCCESSFUL command that wrote
    # to stderr into a failure — measured: this returned $null on 5.1 and the real value
    # on pwsh 7 for the same input. Callers use these as probes (`if ($x -and ...)`), so
    # that silently reported 'not installed' for anything winget or npm was chatty about.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        # 0x8A150001 is winget's internal error, not its "not installed" (0x8A150014). While
        # another winget runs, a query now and then fails with it: measured, 3 of 120 (#268). Read
        # as an empty answer, it offered to install a Claude Desktop that was already there. Every
        # caller only asks a question, so asking again is safe.
        for ($try = 1; $true; $try++) {
            $result = & $Call 2>$null
            $code = $LASTEXITCODE
            Write-CsaNativeLog $Call $code ($result | Out-String)
            if ($code -ne -1978335231 -or $try -ge 4) { break }
            Start-Sleep -Milliseconds (250 * $try)
        }
        if ($code -ne 0) { return $null }
        return $result
    } catch {
        Write-CsaNativeLog $Call 1 $_.Exception.Message
        return $null
    } finally {
        $ErrorActionPreference = $prev
    }
}

# ── Preconditions ───────────────────────────────────────────────────

function Test-Preconditions {
    # Windows 10 or 11
    $osVersion = [System.Environment]::OSVersion.Version
    if ($osVersion.Major -lt 10) {
        Abort "This script requires Windows 10 or later."
    }

    # Not running as Administrator
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Abort "Don't run this as Administrator. Run from a normal PowerShell prompt."
    }

    # Execution policy
    $policy = Get-ExecutionPolicy -Scope CurrentUser
    if ($policy -eq 'Restricted' -or $policy -eq 'AllSigned') {
        Abort "Execution policy is '$policy'. Fix with: Set-ExecutionPolicy RemoteSigned -Scope CurrentUser"
    }

    # winget
    if (-not (Has-Command winget)) {
        Abort "winget is required but not found. Install App Installer from the Microsoft Store."
    }

    # Git is installed by this script (Install-Git step)
}

# ── Non-interactive detection ───────────────────────────────────────

function Detect-NonInteractive {
    if ($env:NONINTERACTIVE -eq '1') { return }

    if ($env:CI) {
        Write-Warn "Non-interactive mode: `$CI is set."
        $env:NONINTERACTIVE = "1"
    } elseif (-not [Environment]::UserInteractive) {
        Write-Warn "Non-interactive mode: session is not interactive."
        $env:NONINTERACTIVE = "1"
    }
}

# ── Running process check ──────────────────────────────────────────

# This installer's own process and everything that launched it, bounded.
#
# Needed because the one-liner is routinely run FROM one of the clients below, via
# `irm ... | iex`. Telling somebody to close the thing executing the installer is advice that
# cannot be followed, and it was given twice during the investigation behind #109. Excluding
# the ancestor chain makes that structurally impossible rather than a thing to remember.
#
# Bounded at 12 hops and stopping on a self-parent: a cycle in the reported tree must not hang
# an install.
function Get-CsaAncestorPids {
    $pids = @()
    $current = $PID
    for ($i = 0; $i -lt 12 -and $current; $i++) {
        $pids += $current
        $ci = Get-CimInstance Win32_Process -Filter "ProcessId=$current" -ErrorAction SilentlyContinue
        if (-not $ci -or -not $ci.ParentProcessId -or $ci.ParentProcessId -eq $current) { break }
        $current = $ci.ParentProcessId
    }
    return @($pids)
}

# Which AI clients are running, identified by their IMAGE PATH rather than their process name.
#
# The name is not the identity. The previous version asked `Get-Process -Name claude` and
# labelled any hit "Claude Code", while Claude Desktop - whose image lives under
# WindowsApps\Claude_* - was never looked for at all. Measured 2026-09-30: all eight CSA MCP
# server processes were children of Claude Desktop, and the Claude Code session running this
# installer was the parent of nothing. So the check enumerated the three tools that were NOT
# holding anything and omitted the one that was.
#
# It is the same identifier collision as winget's `OpenAI.Codex`, which names both the Codex
# CLI manifest and ChatGPT Desktop's installed MSIX identity, and once aimed an uninstall at
# the wrong product (#105). A path answers "which program is this"; a name answers "what did
# somebody call a file".
#
# And the name is not even stable. Measured 2026-10-01 against a live Claude Code process,
# PID 45752:
#
#   Get-Process -Id 45752    -> ProcessName = claude.exe.old.1790878548618.45752
#   Get-Process -Name claude -> ProcessName = claude                 (the same PID)
#   either query             -> Path        = C:\Users\kurt\.local\bin\claude.exe
#
# Claude Code's own self-updater had RENAMED its running image - Windows refuses to delete a
# loaded executable but permits renaming it - so the live image name was a timestamped .old.
# Worse, querying BY NAME reports back the name that was asked for, so a name-based check
# cannot even reveal that it matched something else. The path was correct throughout.
#
# $proc.Path throws for processes owned by another user or protected by the system, so each read
# is guarded and an unreadable process is simply not claimed.
function Get-RunningAiClients {
    $mine = Get-CsaAncestorPids
    $found = @{}
    foreach ($proc in (Get-Process -ErrorAction SilentlyContinue)) {
        if ($mine -contains $proc.Id) { continue }
        $path = ''
        try { $path = $proc.Path } catch { }
        if (-not $path) { continue }
        if ($path -like '*\WindowsApps\Claude_*')      { $found['Claude Desktop']  = $true }
        elseif ($path -like '*\.local\bin\claude.exe') { $found['Claude Code']     = $true }
        elseif ($path -like '*\WindowsApps\*ChatGPT*') { $found['ChatGPT Desktop'] = $true }
        elseif ($path -like '*\codex.exe')             { $found['Codex CLI']       = $true }
        # No rule for the Gemini CLI: it is an npm package and runs as node.exe, so no image path
        # names it. The `*\gemini.exe` rule that stood here matched only Gemini DESKTOP - measured
        # 2026-10-25, <InstallLocation>\app-1.16.0\Gemini.exe, reported as "Gemini CLI" (#161) -
        # which holds no CSA server open, so naming it here would be a false lead.
    }
    return @($found.Keys | Sort-Object)
}

# States what is running and asks nothing.
#
# There is deliberately NO prompt. The old one fired on every run that found a familiar process
# name, over a risk that is rare and that this installer now handles precisely at the moment it
# matters: a server needing a REBUILD refuses before uv touches anything, names the holding
# process from the process tree, and offers to wait. A gate that fires on safe runs is a gate
# nobody reads on the run that is not safe - the same reasoning as defect 8 in CSA-Plugins'
# check-setup-scripts.py, which exists because a run with nothing to do opened with two
# warnings telling the reader to close clients they had already closed.
#
# The old wording was also about the wrong risk. "Running sessions will stay on the old
# version" is true and harmless; the risk worth naming is that a held .exe cannot be replaced,
# which is measured in CSA-Plugins#152.
function Check-RunningTools {
    $running = Get-RunningAiClients
    if ($running.Count -eq 0) { return }
    # "FOUND x running", not "Running: x". The previous wording read as though the INSTALLER
    # were running Claude Code - reported that way from a real run. The subject of the sentence
    # has to be the thing that was found, because the reader's question is "what is this telling
    # me about my machine", not "what is the installer doing".
    #
    # "has to be reinstalled", not "to update MCP servers": a close is needed only when a
    # REBUILD is implied - $wouldRebuild is a sticky receipt, a husk, or an interpreter move.
    # Measured 2026-10-01, a dependency-only upgrade exits 0 with every client running, and
    # even a version change lands. Saying that updates need clients closed would send people to
    # close things on runs that do not need it, which is how a warning stops being read.
    #
    # ONE line. An earlier version said "Nothing is asked of you" and then spent three more
    # lines explaining why - which reads as a warning precisely because it is long. If no action
    # is required, the length of the message should say so too.
    Write-Info ("Found " + ($running -join ', ') +
                " running - no need to close anything. If a server has to be reinstalled, " +
                "this will stop and ask.")
}

# ── Migration detection ────────────────────────────────────────────
# Detect tools installed via the wrong method so we can migrate them.
# Config files (~/.claude, ~/.codex, ~/.gemini) are always preserved.

$script:claudeMigration = @()  # collect ALL wrong methods (could be both npm and winget)
$script:codexMigration  = ""   # "winget" if installed wrong
$script:envUpdated      = $false  # set to $true if CLAUDE_CODE_NO_FLICKER was written

function Detect-Migrations {
    # Claude: should be native installer, not npm or winget
    # Check both the original scoped package name and the bare "claude" package.
    if (Has-Command npm) {
        $npmList = Invoke-NativeOutput { npm list -g @anthropic-ai/claude-code }
        if ($npmList -and ($npmList | Select-String '@anthropic-ai/claude-code')) {
            $script:claudeMigration += "npm"
        } else {
            $npmListBare = Invoke-NativeOutput { npm list -g claude }
            if ($npmListBare -and ($npmListBare | Select-String 'claude@')) {
                $script:claudeMigration += "npm"
            }
        }
    }
    $wingetCheck = Invoke-NativeOutput { winget list --id Anthropic.ClaudeCode --accept-source-agreements }
    if ($wingetCheck -and ($wingetCheck | Select-String 'Anthropic.ClaudeCode')) {
        $script:claudeMigration += "winget"
    }

    # Codex: should be npm, not winget. Test-CodexInstalledViaWinget rather than a substring
    # match, because ChatGPT Desktop's MSIX identity is also `OpenAI.Codex` and the old match
    # aimed Migrate-Codex's uninstall at it. See that function for the measurement.
    if (Test-CodexInstalledViaWinget) {
        $script:codexMigration = "winget"
    }

    # Gemini: npm only, no wrong-method detection needed (not in winget)
}

# ── Python Store stub detection ────────────────────────────────────

function Test-PythonStoreStub {
    # Judges the candidate it is GIVEN, not always `python`. It used to ask
    # `Get-Command python` whatever it was called about, while Find-UsablePython loops over
    # seven names - so the guard refused `python` for living under WindowsApps and then
    # accepted `python3` from the same directory (#136). Measured: the resolver returned
    # `...\WindowsApps\python3.exe`, the very shape the guard exists to reject.
    #
    # Default 'python' so the state snapshot and the preflight row keep their existing
    # meaning: "is the bare `python` a Store entry".
    #
    # STILL A PATH TEST, and that half of #136 is open. The honest discriminator is executing
    # the candidate - `Test-PythonMeets` already does, and a dead stub cannot print a version -
    # but `Invoke-NativeQuiet` has NO TIMEOUT, so a stub that blocks on the Store UI instead of
    # exiting would hang the installer rather than be rejected. Deleting this needs either a
    # real stub measured on a clean machine or a bounded probe; the second is actionable
    # without one.
    param([string]$Candidate = 'python')
    $pythonCmd = Get-Command $Candidate -ErrorAction SilentlyContinue
    if (-not $pythonCmd) { return $false }
    return $pythonCmd.Source -like '*WindowsApps*'
}

# ── Preflight ───────────────────────────────────────────────────────

# The CSA servers whose setups will rebuild them, "<tool>: <reason>" each, for the plan (#199). It is
# the setups' own test on Windows, read from the tool's folder: no importable package, a source other
# than PyPI, a Python other than the CSA one, or one that is no longer there. Read-only.
function Get-CsaToolRepairs {
    if (-not (Has-Command uv)) { return }
    $root = Invoke-NativeOutput { uv tool dir } | Select-Object -First 1
    if (-not $root -or -not (Test-Path -LiteralPath $root -ErrorAction SilentlyContinue)) { return }
    foreach ($setupName in $CSA_INTERNAL_SETUPS) {
        $tool = $setupName -replace '-setup\.ps1$', ''
        $dir = Join-Path $root $tool
        $cfg = Join-Path $dir 'pyvenv.cfg'
        # uv writes UTF-8, which Windows PowerShell does not assume.
        # Not looked for first: a file that is missing or can't be read is an empty one, and is no
        # reason to stop the plan or to skip what the other one says.
        $config = "$(Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 -ErrorAction SilentlyContinue)"
        $receipt = "$(Get-Content -LiteralPath (Join-Path $dir 'uv-receipt.toml') -Raw -Encoding UTF8 -ErrorAction SilentlyContinue)"
        $found = [regex]::Match($config, '(?m)^version_info\s*=\s*(\d+\.\d+)')
        $home_ = [regex]::Match($config, '(?m)^home\s*=\s*(.+?)\s*$')
        $packages = Get-ChildItem -LiteralPath (Join-Path $dir 'Lib\site-packages') -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found.Success -and -not $packages) {
            "${tool}: its package is missing"
        } elseif ($receipt -match '(?m)^requirements = .*(directory|url|git|specifier|path)\s*=') {
            "${tool}: it is pinned, or not from PyPI, and is replaced by the current PyPI release"
        } elseif ($found.Success -and $found.Groups[1].Value -ne $CsaPythonPreferred) {
            "${tool}: it is Python $($found.Groups[1].Value)"
        # The path is a string: Join-Path throws when its drive is not there, and would end the run.
        } elseif ($home_.Success -and -not (Test-Path -LiteralPath "$($home_.Groups[1].Value)\python.exe" -ErrorAction SilentlyContinue)) {
            "${tool}: the Python it runs on is gone"
        }
    }
}

function Show-Preflight {
    Refresh-Path  # so the plan reads the PATH the run will (#238)
    Detect-Migrations

    Write-Host ""
    Write-Info "Installation plan:"
    Write-Host ""

    # The queries this plan makes pass --accept-source-agreements: without it winget stops to ask, unseen (#241).
    Write-Host "  winget ............ reading what is installed accepts the terms of winget's sources, if this PC hasn't yet"

    # Git
    if (Has-Command git) {
        $gitVer = Get-ToolVersion git '--version'
        Write-Host "  Git ............... installed ($gitVer)"
    } else {
        Write-Host "  Git ............... install via winget"
    }

    # Long path support status
    $lpReg = Get-ItemPropertyValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' `
                                   -Name 'LongPathsEnabled' -ErrorAction SilentlyContinue
    $lpGit = $null
    if (Has-Command git) { $lpGit = Invoke-NativeOutput { git config --global --get core.longpaths } }
    if ($lpReg -eq 1 -and $lpGit -eq 'true') {
        Write-Host "  Long paths ........ enabled (git + registry)"
    } else {
        Write-Host "  Long paths ........ enable (git config + UAC prompt for registry)"
    }

    # GitHub CLI
    if (Has-Command gh) {
        $ghVer = Get-ToolVersion gh '--version'
        Write-Host "  GitHub CLI ........ installed ($ghVer)"
    } else {
        Write-Host "  GitHub CLI ........ install via winget"
    }

    # Python
    if ((Has-Command python) -and -not (Test-PythonStoreStub)) {
        $pyVer = Get-ToolVersion python '--version'
        Write-Host "  Python ............ installed ($pyVer)"
    } elseif (Has-Command python3) {
        $pyVer = Get-ToolVersion python3 '--version'
        Write-Host "  Python ............ installed ($pyVer)"
    } else {
        Write-Host "  Python ............ install $CsaPythonPreferred via uv (winget as fallback)"
    }

    # uv - provides Python on both platforms since #60. It ran without ever appearing in the
    # plan, the same defect as the Python line above: the plan named the fallback rather than
    # the thing that actually happens.
    if (Has-Command uv) {
        Write-Host "  uv ................ installed ($(Get-ToolVersion uv '--version'))"
    } else {
        Write-Host "  uv ................ install via winget"
    }

    # Node.js
    if (Has-Command node) {
        $nodeVer = Get-ToolVersion node '--version'
        Write-Host "  Node.js ........... installed ($nodeVer)"
    } else {
        Write-Host "  Node.js ........... install the LTS line (OpenJS.NodeJS.LTS) via winget"
    }

    # Document toolchain (document-pipeline plugin: Markdown -> tagged PDF)
    if (Has-Command pandoc) {
        Write-Host "  pandoc ............ installed ($(Get-ToolVersion pandoc '--version'))"
    } else {
        Write-Host "  pandoc ............ install via winget"
    }
    if (Has-Command typst) {
        Write-Host "  typst ............. installed ($(Get-ToolVersion typst '--version'))"
    } else {
        Write-Host "  typst ............. install via winget"
    }

    # The document-pipeline preflight deps. Install-DocPythonDeps runs them in Main, but the
    # plan never said so - macOS has shown this line all along. Straight into the winget
    # Python, not a venv: that Python is not PEP 668 externally-managed, so unlike macOS there
    # is no second environment to name here.
    $pyForDeps = if (Has-Command python) { 'python' } elseif (Has-Command python3) { 'python3' } else { $null }
    $pymupdfForDeps = if ($pyForDeps) { (Get-CsaPipPackages $pyForDeps)['pymupdf'] } else { $null }
    if ((Get-CsaMajorVersion $pymupdfForDeps) -ge 2) {
        Write-Host "  Preflight deps .... replace pymupdf $pymupdfForDeps with 1.x (2.x requires onnxruntime)"
    } elseif ($pyForDeps -and (Invoke-NativeQuiet { & $pyForDeps -c 'import yaml, pymupdf' }) -eq 0) {
        Write-Host "  Preflight deps .... installed (pyyaml, pymupdf)"
    } else {
        Write-Host "  Preflight deps .... install pyyaml + pymupdf"
    }

    # 1Password (GUI app — needed for biometric CLI unlock)
    # --exact: avoid matching AgileBits.1Password.CLI
    $onePwGui = Invoke-NativeOutput { winget list --exact --id AgileBits.1Password --accept-source-agreements }
    if ($onePwGui -and ($onePwGui | Select-String 'AgileBits.1Password')) {
        $v = Get-WingetVersion 'AgileBits.1Password'
        $suffix = if ($v) { ", v$v" } else { '' }
        Write-Host "  1Password ......... installed (winget$suffix)"
    } else {
        Write-Host "  1Password ......... install via winget"
    }

    # 1Password CLI
    if (Has-Command op) {
        $opVer = Get-ToolVersion op '--version'
        Write-Host "  1Password CLI ..... installed ($opVer)"
    } else {
        Write-Host "  1Password CLI ..... install via winget"
    }

    if (Test-ClaudeDesktop) {
        $v = Get-WingetVersion 'Anthropic.Claude'
        $suffix = if ($v) { ", v$v" } else { '' }
        Write-Host "  Claude Desktop .... installed (winget$suffix)"
    } else {
        Write-Host "  Claude Desktop .... install with Anthropic's installer (Windows asks for permission)"
    }

    # ChatGPT Desktop. Version comes from the MSIX, not Get-WingetVersion: winget has no
    # manifest for this app, so it could only ever have returned nothing.
    if (Test-ChatGptDesktop) {
        $cgv = (Get-AppxPackage -Name $ChatGptMsixName -ErrorAction SilentlyContinue).Version
        $suffix = if ($cgv) { ", v$cgv" } else { '' }
        Write-Host "  ChatGPT Desktop ... installed (Microsoft Store$suffix)"
    } else {
        Write-Host "  ChatGPT Desktop ... install via the Microsoft Store"
    }

    # Gemini Desktop and Copilot Desktop, from the same Test-* functions the installs act on.
    if (Test-GeminiDesktop) {
        $gemEntry = Get-GeminiDesktopEntry
        $gv = if ($gemEntry -and $gemEntry.DisplayVersion) { $gemEntry.DisplayVersion } else { Get-WingetVersion 'Google.GeminiDesktop' }
        $suffix = if ($gv) { " (v$gv)" } else { '' }
        Write-Host "  Gemini Desktop .... installed$suffix"
    } else {
        Write-Host "  Gemini Desktop .... install via winget (Google.GeminiDesktop)"
    }

    if (Test-CopilotDesktop) {
        $cv = Get-CopilotDesktopVersion
        $suffix = if ($cv) { " (v$cv)" } else { '' }
        Write-Host "  Copilot Desktop ... installed$suffix"
    } else {
        Write-Host "  Copilot Desktop ... install via winget (Microsoft.Copilot, for every user - Windows asks for permission)"
    }

    # Claude Code
    if ($script:claudeMigration.Count -gt 0) {
        $methods = $script:claudeMigration -join ' + '
        Write-Host "  Claude Code ....... migrate from $methods -> native installer (settings preserved)"
    } elseif (Has-Command claude) {
        $claudeVer = Get-ToolVersion claude '--version'
        Write-Host "  Claude Code ....... installed ($claudeVer)"
    } else {
        Write-Host "  Claude Code ....... install (native installer, auto-updates)"
    }

    # Asked once for both rows: it can call winget when npm is missing.
    $npmForecast = Get-NpmForecast

    # Codex
    if ($npmForecast -eq 'missing') {
        Write-Host "  Codex CLI ......... skip: npm not found (install Node.js with npm, then run this script again)"
    } elseif ($npmForecast -eq 'unsure') {
        # The migration uninstalls the winget copy before the npm install, so the plan says so.
        if ($script:codexMigration) {
            Write-Host "  Codex CLI ......... npm not found: migrate from winget -> npm if updating Node.js restores it, otherwise skip"
        } else {
            Write-Host "  Codex CLI ......... npm not found: install via npm if updating Node.js restores it, otherwise skip"
        }
    } elseif ($script:codexMigration) {
        Write-Host "  Codex CLI ......... migrate from winget -> npm (settings preserved)"
    } elseif (Has-Command codex) {
        $codexVer = Get-ToolVersion codex '--version'
        Write-Host "  Codex CLI ......... installed ($codexVer); update to latest via npm"
    } else {
        Write-Host "  Codex CLI ......... install via npm"
    }

    # Antigravity CLI, which replaces the Gemini CLI on new machines (#167)
    if (Has-Command agy) {
        Write-Host "  Antigravity CLI ... installed; updates itself"
    } else {
        Write-Host "  Antigravity CLI ... install with Google's install script, then check Google's signature"
    }

    # Gemini
    if (-not (Has-Command gemini)) {
        Write-Host "  Gemini CLI ........ not installed, and no longer added: Antigravity CLI replaces it"
    } elseif ($npmForecast -eq 'missing') {
        Write-Host "  Gemini CLI ........ skip: npm not found (install Node.js with npm, then run this script again)"
    } elseif ($npmForecast -eq 'unsure') {
        Write-Host "  Gemini CLI ........ npm not found: install via npm if updating Node.js restores it, otherwise skip"
    } else {
        $geminiVer = Get-ToolVersion gemini '--version'
        Write-Host "  Gemini CLI ........ installed ($geminiVer); update to latest via npm"
    }

    # Claude Code flicker fix
    $flickerVar = [Environment]::GetEnvironmentVariable("CLAUDE_CODE_NO_FLICKER", "User")
    if ($flickerVar -eq "1") {
        Write-Host "  CLAUDE_CODE_NO_FLICKER  already set"
    } else {
        Write-Host "  CLAUDE_CODE_NO_FLICKER  set (enables flicker-free terminal renderer)"
    }

    Write-Host "  Conversation history  kept for at least 90 days: set where nothing is set; a shorter period of your own is only raised if you say yes"
    Show-CsaHistoryPreview

    # Plugin marketplaces
    Write-Host "  Plugin marketplaces  probe $($CSA_MARKETPLACES.Count) CSA repos, add any your GitHub account can access"
    Show-PluginsPreview
    Write-Host "  CSA MCP server       register $CSA_MCP_NAME if your GitHub account has CSA-Internal access"
    Write-Host "                       sign in with a free CSA account - https://cloudsecurityalliance.org/ (click 'Sign in or Sign Up')"
    # DERIVED, for the reason the marketplace line is. This plan named none of the four internal
    # servers while installing all four, so a person agreed to a list that omitted every one of
    # them. Enumerated from $CSA_INTERNAL_SETUPS so the plan and the run cannot disagree.
    Write-Host "  Internal MCP servers install/upgrade $($CSA_INTERNAL_SETUPS.Count) servers if your GitHub account has CSA-Internal access"
    foreach ($setupName in $CSA_INTERNAL_SETUPS) {
        Write-Host "                       $($setupName -replace '-setup\.ps1$', '')"
    }
    # Each CSA tool the setups above will rebuild, and why (#199). Read-only, like the rest of the plan.
    foreach ($repair in @(Get-CsaToolRepairs)) {
        $tool, $why = $repair -split ': ', 2
        Write-Host "                       rebuild $tool on Python ${CsaPythonPreferred}: $why"
    }
    Write-Host "                       each prints what it may do before it is used"

    Write-Host ""
}

# ── Migration steps ─────────────────────────────────────────────────
# Remove tools installed via the wrong method before reinstalling.
# Config files in $HOME are never touched.

function Migrate-Claude {
    foreach ($method in $script:claudeMigration) {
        if ($method -eq "npm") {
            Write-Info "Removing Claude Code from npm (migrating to native installer)"
            $null = Invoke-NativeNpm { npm uninstall -g @anthropic-ai/claude-code }
            $null = Invoke-NativeNpm { npm uninstall -g claude }
        } elseif ($method -eq "winget") {
            Write-Info "Removing Claude Code from winget (migrating to native installer)"
            $null = Invoke-NativeShow { winget uninstall --exact --id Anthropic.ClaudeCode --accept-source-agreements }
            if ($LASTEXITCODE -ne 0) { Write-Warn "winget uninstall claude-code failed; continuing" }
        }
    }
}

# ChatGPT Desktop comes from the MICROSOFT STORE, the route OpenAI documents. On 2026-09-29
# `OpenAI.ChatGPT` existed in no winget source - `winget show --exact --id OpenAI.ChatGPT`
# answered "No package found matching input criteria" - and asking for it made three runs in one
# log report "Failed to install ChatGPT Desktop" for an app that was already installed.
#
# That changed on 2026-10-23: a COMMUNITY manifest named `OpenAI.ChatGPT` now installs the same
# Store-signed MSIX straight from OpenAI's CDN. It is not used to install, and there is no
# no-Store fallback: these scripts assume the Microsoft Store is present. winget DOES correlate
# the Store copy with `OpenAI.ChatGPT` (measured 2026-10-25), so `winget upgrade --all` in
# windows-update.ps1 may upgrade it through that package - which is intended, since that run
# upgrades everything it can.
#
# The Store package installs an MSIX whose package identity is `OpenAI.Codex`, which is ALSO the
# winget id of the entirely unrelated Codex CLI. Test-CodexInstalledViaWinget below exists
# because of that collision.
$ChatGptStoreId  = '9PLM9XGG6VKS'
$ChatGptMsixName = 'OpenAI.Codex'

function Test-ChatGptDesktop {
    # Asked of Windows' own package store rather than of winget, because the app is an MSIX and
    # the Store id is not what `winget list` reports for it. Get-AppxPackage names the identity;
    # the DisplayName inside its manifest is "ChatGPT", and its executable is app/ChatGPT.exe.
    return [bool](Get-AppxPackage -Name $ChatGptMsixName -ErrorAction SilentlyContinue)
}

function Test-CodexInstalledViaWinget {
    # Is the CODEX CLI installed through winget? Asked carefully, because `OpenAI.Codex` names
    # two unrelated products:
    #
    #   winget SOURCE manifest  OpenAI.Codex  ->  Codex CLI 0.159.2       (what this means)
    #   installed MSIX identity OpenAI.Codex  ->  ChatGPT Desktop 26.x    (what this must not)
    #
    # Measured 2026-09-29 on a machine with ChatGPT Desktop, `winget list --id OpenAI.Codex`
    # prints:
    #
    #   Name    Id                                                 Version
    #   ChatGPT MSIX\OpenAI.Codex_26.924.2738.0_x64__2p2nqsd0c76g0 26.924.2738.0
    #
    # The old test was `Select-String 'OpenAI.Codex'`, which matches that row. It therefore
    # decided the Codex CLI had come from winget, and Migrate-Codex ran
    # `winget uninstall --id OpenAI.Codex` - pointed at ChatGPT Desktop. The CLI was on npm all
    # along. The app survived because the uninstall did not succeed, which is luck, not a design.
    #
    # A winget-installed package reports its id EXACTLY; an MSIX reports it behind an `MSIX\`
    # prefix. Requiring the exact form is the whole difference, and it is a property of the row
    # rather than an inference from a substring appearing somewhere in the output.
    $out = Invoke-NativeOutput { winget list --exact --id OpenAI.Codex --accept-source-agreements }
    if (-not $out) { return $false }
    foreach ($line in ($out -split "`r?`n")) {
        if ($line -match '(^|\s)OpenAI\.Codex(\s|$)' -and $line -notlike '*MSIX\*') {
            return $true
        }
    }
    return $false
}

function Migrate-Codex {
    if ($script:codexMigration -eq "winget") {
        Write-Info "Removing Codex CLI from winget (migrating to npm)"
        # --exact, or the id could also match ChatGPT Desktop's (see above).
        $null = Invoke-NativeShow { winget uninstall --exact --id OpenAI.Codex --accept-source-agreements }
        if ($LASTEXITCODE -ne 0) { Write-Warn "winget uninstall codex failed; continuing" }
    }
}

# ── Install steps ──────────────────────────────────────────────────

function Install-Git {
    if (Has-Command git) {
        # Check if managed by winget and try to upgrade
        $wingetGit = Invoke-NativeOutput { winget list --id Git.Git --accept-source-agreements }
        if ($wingetGit -and ($wingetGit | Select-String 'Git.Git')) {
            Write-Info "Upgrading Git via winget"
            $null = Invoke-NativeShow { winget upgrade --id Git.Git --accept-package-agreements --accept-source-agreements }
            # winget upgrade returns non-zero if already up to date — that's fine
        } else {
            $gitVer = Get-ToolVersion git '--version'
            Write-Info "Git already installed (non-winget): $gitVer"
        }
    } else {
        Write-Info "Installing Git via winget"
        $null = Invoke-NativeShow { winget install Git.Git --accept-package-agreements --accept-source-agreements }
        if (-not (Test-WingetInstallWorked)) { Abort "Failed to install Git." }
        Use-ProgramFolder git "$env:ProgramFiles\Git\cmd"
    }
    Refresh-Path
}

function Set-LongPathSupport {
    # Two-part: user-scope Git config (no admin), then the HKLM registry flag
    # (requires admin — elevated via a single Start-Process -Verb RunAs so the
    # rest of the script stays in the user context where winget/npm/gh expect
    # to run). If elevation is denied or blocked by policy, we warn and print
    # the manual command rather than aborting.

    # 1. Git core.longpaths (user scope)
    if (Has-Command git) {
        $currentGit = Invoke-NativeOutput { git config --global --get core.longpaths }
        if ($currentGit -eq 'true') {
            Write-Info "Git core.longpaths already enabled"
        } else {
            Write-Info "Enabling Git long-path support (core.longpaths=true)"
            $null = Invoke-NativeShow { git config --global core.longpaths true }
        }
    }

    # 2. Windows LongPathsEnabled (machine scope)
    $regPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'
    $regName = 'LongPathsEnabled'
    $manualCmd = 'Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" -Name LongPathsEnabled -Value 1 -Type DWord'

    $current = Get-ItemPropertyValue -Path $regPath -Name $regName -ErrorAction SilentlyContinue
    if ($current -eq 1) {
        Write-Info "Windows LongPathsEnabled already set"
        return
    }

    if ($env:NONINTERACTIVE -eq '1') {
        Write-Warn "Windows LongPathsEnabled is not set (skipping UAC prompt in non-interactive mode)"
        Write-Host "   To enable later, run in an elevated PowerShell:"
        Write-Host "     $manualCmd"
        return
    }

    Write-Info "Enabling Windows LongPathsEnabled (UAC prompt will appear)"
    $elevatedCmd = $manualCmd
    try {
        Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Verb RunAs `
            -ArgumentList '-NoProfile', '-Command', $elevatedCmd `
            -Wait -ErrorAction Stop | Out-Null
    } catch {
        Write-Warn "Could not elevate to set LongPathsEnabled ($($_.Exception.Message))"
        Write-Host "   To enable later, run in an elevated PowerShell:"
        Write-Host "     $manualCmd"
        return
    }

    $after = Get-ItemPropertyValue -Path $regPath -Name $regName -ErrorAction SilentlyContinue
    if ($after -eq 1) {
        Write-Success "Windows LongPathsEnabled set to 1"
    } else {
        Write-Warn "LongPathsEnabled was not applied"
        Write-Host "   To enable later, run in an elevated PowerShell:"
        Write-Host "     $manualCmd"
    }
}

function Install-GH {
    if (Has-Command gh) {
        # Check if managed by winget and try to upgrade
        $wingetGH = Invoke-NativeOutput { winget list --id GitHub.cli --accept-source-agreements }
        if ($wingetGH -and ($wingetGH | Select-String 'GitHub.cli')) {
            Write-Info "Upgrading GitHub CLI via winget"
            $null = Invoke-NativeShow { winget upgrade --id GitHub.cli --accept-package-agreements --accept-source-agreements }
        } else {
            $ghVer = Get-ToolVersion gh '--version'
            Write-Info "GitHub CLI already installed (non-winget): $ghVer"
        }
    } else {
        Write-Info "Installing GitHub CLI via winget"
        $null = Invoke-NativeShow { winget install GitHub.cli --accept-package-agreements --accept-source-agreements }
        if (-not (Test-WingetInstallWorked)) { Abort "Failed to install GitHub CLI." }
        Use-ProgramFolder gh "$env:ProgramFiles\GitHub CLI"
    }
    Refresh-Path
}

function Setup-GHAuth {
    if (-not (Has-Command gh)) { return }

    if ((Invoke-NativeQuiet { gh auth status }) -eq 0) {
        Write-Info "GitHub CLI already authenticated"
        return
    }

    if ($env:NONINTERACTIVE -eq '1') {
        Write-Warn "Skipping gh auth login (non-interactive mode)"
        return
    }

    Write-Host ""
    Write-Info "GitHub CLI is installed but not authenticated."
    if (Confirm-Step "Run 'gh auth login' now?") {
        # --scopes user:email: lets Setup-GitIdentity read the user's
        # primary email via `gh api user/emails` when it's not public on
        # the user profile. Without it that endpoint returns HTTP 404.
        $null = Invoke-NativeShow { gh auth login --git-protocol https --scopes user:email }
        if ($LASTEXITCODE -ne 0) {
            Write-Warn "gh auth login failed; you can run it manually later"
        }
    }
}

function Setup-GitIdentity {
    $currentName  = Invoke-NativeOutput { git config --global user.name }
    $currentEmail = Invoke-NativeOutput { git config --global user.email }

    if ($currentName -and $currentEmail) {
        Write-Info "Git identity already configured: $currentName <$currentEmail>"
        return
    }

    # Need gh authenticated to pull profile info
    $ghAuthed = $false
    if (Has-Command gh) {
        if ((Invoke-NativeQuiet { gh auth status }) -eq 0) { $ghAuthed = $true }
    }

    if (-not $ghAuthed) {
        Write-Warn "Git identity not configured. Run these after authenticating with GitHub:"
        if (-not $currentName)  { Write-Host "  git config --global user.name `"Your Name`"" }
        if (-not $currentEmail) { Write-Host "  git config --global user.email `"you@example.com`"" }
        return
    }

    # Fetch name and email from GitHub profile
    $ghName  = Invoke-NativeOutput { gh api user --jq '.name // empty' }
    $ghEmail = Invoke-NativeOutput { gh api user --jq '.email // empty' }

    # If email is private/null, try the emails endpoint. Requires user:email
    # scope on the gh token -- returns 404 otherwise, which is fine; we just
    # fall through without an email and the user can set it manually.
    if (-not $ghEmail) {
        $ghEmail = Invoke-NativeOutput { gh api user/emails --jq '[.[] | select(.primary==true)][0].email // empty' }
    }

    # Use GitHub values only for fields not already set
    $setName  = if ($currentName)  { $currentName }  else { $ghName }
    $setEmail = if ($currentEmail) { $currentEmail } else { $ghEmail }

    if (-not $setName -and -not $setEmail) {
        Write-Warn "Could not determine Git identity from GitHub profile."
        Write-Warn "Run: git config --global user.name `"Your Name`""
        Write-Warn "Run: git config --global user.email `"you@example.com`""
        return
    }

    if ($env:NONINTERACTIVE -eq '1') {
        if (-not $currentName  -and $setName)  { git config --global user.name  $setName }
        if (-not $currentEmail -and $setEmail) { git config --global user.email $setEmail }
        if ($setName -and $setEmail) {
            Write-Info "Git identity configured from GitHub profile"
        } else {
            Write-Warn "Git identity partially configured from GitHub profile. Still missing:"
            if (-not $setName)  { Write-Host "  user.name  (run: git config --global user.name `"Your Name`")" }
            if (-not $setEmail) { Write-Host "  user.email (run: git config --global user.email `"you@example.com`")" }
        }
        return
    }

    Write-Host ""
    Write-Info "Git identity (user.name / user.email) is used in every commit."
    if (-not $currentName  -and $setName)  { Write-Host "  Name:  $setName (from GitHub)" }
    if (-not $currentEmail -and $setEmail) { Write-Host "  Email: $setEmail (from GitHub)" }

    if (Confirm-Step "Set Git identity from your GitHub profile?") {
        if (-not $currentName -and $setName) {
            $null = Invoke-NativeShow { git config --global user.name $setName }
            Write-Success "Set user.name to: $setName"
        }
        if (-not $currentEmail -and $setEmail) {
            $null = Invoke-NativeShow { git config --global user.email $setEmail }
            Write-Success "Set user.email to: $setEmail"
        }

        # Catch partial success: GitHub didn't expose everything we needed
        # (common cause: existing gh token lacks the user:email scope, so
        # the email fallback returns 404 and we have no email to set).
        if (-not $setName -or -not $setEmail) {
            Write-Warn "GitHub didn't expose everything. Set manually:"
            if (-not $setName)  { Write-Host "  git config --global user.name `"Your Name`"" }
            if (-not $setEmail) {
                Write-Host "  git config --global user.email `"you@example.com`""
                Write-Host "  (or run 'gh auth refresh --scopes user:email' and re-run this script to pull it from GitHub)"
            }
        }
    } else {
        Write-Warn "Skipped. Set manually with:"
        if (-not $currentName)  { Write-Host "  git config --global user.name `"Your Name`"" }
        if (-not $currentEmail) { Write-Host "  git config --global user.email `"you@example.com`"" }
    }
}

# The floor is not ours to choose: CSA-Document-Pipeline's pyproject.toml declares
# requires-python = ">=3.10", and csa-google-workspace refuses to install below it.
# $CsaPythonPreferred is what a fresh machine gets when nothing usable is present - pinned so
# Windows and macOS stop drifting apart the way winget's 3.13 and brew's 3.14 already had.
# Raised 3.10 -> 3.14 because the CONSUMERS raised theirs, which is the only reason this
# number ever moves (DEC-012: "version floors are read from what the consumer declares
# (requires-python), never invented by the installer"). All four CSA MCP servers now declare
# `requires-python = ">=3.14"`, and install_doc_python_deps puts csa_google_workspace into
# ~/.default_venv - so a venv built on 3.10 would be one this script cannot populate, failing
# at the `import yaml, pymupdf, csa_google_workspace` check further down rather than here.
#
# CSA-Document-Pipeline still declares >=3.10 and is satisfied by 3.14, so the maximum across
# consumers is 3.14. MIN and PREFERRED are now equal; the two-pass search below is therefore
# degenerate today, and deliberately kept - they separate again the moment either moves.
$CsaPythonMin = '3.14'
$CsaPythonPreferred = '3.14'

# Presence is not usability. This is the Windows half of DesktopSetup#53: the macOS script
# accepted Apple's 3.9.6 because `has_command python3` was satisfied, and this one had the same
# defect - `Has-Command python3` with no version check at all. Windows ships no python3 by
# default so the blast radius is smaller, but an older Python already on the machine was
# accepted exactly the same way.
function Invoke-BoundedPython {
    # Run one python snippet with a hard time limit. Returns its exit code, or $null if it did
    # not finish in time, could not be started, or threw.
    #
    # Needed because the alternative is a path test, and a path cannot tell a working App
    # Execution Alias from a dead Microsoft Store stub (#136). Executing the candidate can -
    # a stub cannot print a version - but a stub that opens the Store instead of exiting would
    # hang `Invoke-NativeQuiet`, which has no timeout, in the one place a person cannot
    # interrupt it. So the probe is bounded and the decision moves to behaviour.
    #
    # Measured on 5.1.26100: meets-floor 0 in 154ms, impossible-floor 1, a 60s sleep capped at
    # 3s returned $null in 3026ms, a non-existent exe returned $null with nothing thrown.
    #
    # Built from ProcessStartInfo rather than Start-Process: `Start-Process -PassThru` hands
    # back a Process whose WaitForExit(ms) works but whose ExitCode is NOT available, so every
    # probe came back null. And the code goes in a temp FILE because
    # ProcessStartInfo.ArgumentList is .NET Core 2.1+ - 5.1 runs .NET Framework, which has only
    # the single `Arguments` string, and a file path is trivially quotable while a python
    # snippet full of quotes and parens is not.
    param([string]$Exe, [string]$Code, [int]$TimeoutSeconds = 10)
    $script = [System.IO.Path]::GetTempFileName() + '.py'
    [System.IO.File]::WriteAllText($script, $Code, (New-Object System.Text.UTF8Encoding $false))
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = '"' + $script + '"'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        if (-not $proc.Start()) { return $null }
        # Drained asynchronously: a child that fills the pipe buffer blocks forever, and then
        # the timeout below never gets a chance to fire.
        $null = $proc.StandardOutput.ReadToEndAsync()
        $null = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
            try { $proc.Kill() } catch { }
            return $null
        }
        return $proc.ExitCode
    }
    catch { return $null }
    finally {
        $proc.Dispose()
        Remove-Item $script -Force -ErrorAction SilentlyContinue
    }
}

function Test-PythonMeets {
    # Behaviour, not a path. A candidate that executes and reports a version at or above the
    # floor is usable whatever directory it lives in - including a WindowsApps alias, which on
    # a real machine forwards to a genuine install. One that cannot is not usable, whatever it
    # is called. Bounded, so a stub that opens the Store instead of exiting is rejected on the
    # timeout rather than hanging the installer (#136).
    param([string]$Exe, [string]$Want)
    $code = "import sys; sys.exit(0 if sys.version_info >= tuple(map(int, '$Want'.split('.'))) else 1)"
    # $null for "did not finish", which is not 0, so it fails the floor like any other refusal.
    return ((Invoke-BoundedPython -Exe $Exe -Code $code) -eq 0)
}

# Kept as a name because asking about the floor specifically is still a real question.
function Test-PythonMeetsFloor {
    param([string]$Exe)
    return (Test-PythonMeets $Exe $CsaPythonMin)
}

# TWO PASSES, and the order is the whole point. The first asks for $CsaPythonPreferred;
# only the second settles for $CsaPythonMin.
#
# One pass against the floor is how every CSA MCP server ended up on 3.10 while this script
# had already provisioned something newer: 'python' is probed first, it cleared >=3.10, the
# search stopped there and reported success. $CsaPythonPreferred was then consulted only
# when NOTHING usable existed at all - so on any machine that already had an old Python, the
# preference was dead code. A floor says what is tolerable; it should never be the thing
# that decides what gets used.
#
# uv is asked inside each pass rather than after both. As on macOS it creates no PATH shims
# for the interpreters it manages, so a uv-provisioned 3.14 is invisible to the name probe
# above and would otherwise lose to a PATH 3.10 on the second pass - reintroducing the exact
# bug this structure exists to remove.
function Find-UsablePython {
    foreach ($want in @($CsaPythonPreferred, $CsaPythonMin)) {
        foreach ($cand in @('python', 'python3', 'python3.14', 'python3.13', 'python3.12', 'python3.11', 'python3.10')) {
            if (-not (Has-Command $cand)) { continue }
            # NO path test here any more (#136 item 2). It was wrong in both directions:
            # name-scoped, so six of seven candidates were never judged; and over-broad,
            # because a WindowsApps path on a real machine is a working Python 3.14.3
            # forwarding to a genuine install, and a substring cannot tell that from the dead
            # Store stub it meant to refuse.
            #
            # `Test-PythonMeets` below is the honest discriminator - it executes the candidate,
            # and a stub cannot report a version. That was only safe once the probe was
            # bounded: see Invoke-BoundedPython.
            #
            # Test-PythonStoreStub still exists, for the state snapshot and the preflight row,
            # where "is the bare `python` a Store entry" is useful to a reader. It just no
            # longer decides anything.
            if (Test-PythonMeets $cand $want) { return (Get-Command $cand).Source }
        }
        if (Has-Command uv) {
            $found = Invoke-NativeCapture { uv python find ">=$want" }
            if ($found.ExitCode -eq 0 -and $found.Output) {
                $exe = $found.Output.Trim()
                if ($exe -and (Test-Path $exe) -and (Test-PythonMeets $exe $want)) { return $exe }
            }
        }
    }
    return $null
}

# uv is the CSA Python toolchain standard (CINO-Engineering DEC-012). Installed for
# two jobs: provisioning interpreters, and later `uv tool install` for CSA's own Python CLIs.
function Install-Uv {
    if (Has-Command uv) {
        $uvVer = Get-ToolVersion uv '--version'
        Write-Info "uv already installed ($uvVer); skipping"
        return
    }
    Write-Info "Installing uv via winget"
    $null = Invoke-NativeShow { winget install --id astral-sh.uv --accept-package-agreements --accept-source-agreements }
    if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to install uv - falling back to winget Python" }
    Refresh-Path
}

function Install-Python {
    $found = Find-UsablePython
    if ($found) {
        $pyVer = Get-ToolVersion $found '--version'
        Write-Info "Python already installed ($pyVer at $found); skipping"
        return
    }

    # Prefer uv: one provider, one pinned version, identical on macOS, Windows and a tier-2
    # Linux VM. winget stays the fallback so a uv failure cannot leave the machine with none.
    if (Has-Command uv) {
        Write-Info "Installing Python $CsaPythonPreferred via uv"
        $null = Invoke-NativeShow { uv python install $CsaPythonPreferred }
        if ($LASTEXITCODE -eq 0) {
            Refresh-Path
            $found = Find-UsablePython
            if ($found) {
                Write-Info "Python ready: $(Get-ToolVersion $found '--version') ($found)"
                return
            }
        }
        Write-Warn "uv could not provide Python $CsaPythonPreferred - falling back to winget"
    }

    Write-Info "Installing Python via winget"
    $null = Invoke-NativeShow { winget install "Python.Python.$CsaPythonPreferred" --accept-package-agreements --accept-source-agreements }
    if (-not (Test-WingetInstallWorked)) { Abort "Failed to install Python." }
    Refresh-Path
}

# ── Document toolchain ──────────────────────────────────────────────
# pandoc and typst render Markdown into CSA-branded, PDF/UA-1 tagged
# PDFs; the document-pipeline plugin's build script hard-requires both
# on PATH. pyyaml + pymupdf back its preflight checks.
#
# Unlike macOS, the deps go straight into the winget Python rather than a
# venv: winget Python is not PEP 668 externally-managed, so pip works,
# and document-pipeline's bash launcher probes a PATH `python` — it looks
# for a venv only at the Unix path ~/.default_venv/bin/python3, which
# does not exist on Windows.
function Install-DocToolchain {
    foreach ($pkg in @(
        @{ Id = 'JohnMacFarlane.Pandoc'; Name = 'pandoc' },
        @{ Id = 'Typst.Typst';          Name = 'typst'  }
    )) {
        $installed = Invoke-NativeOutput { winget list --exact --id $pkg.Id --accept-source-agreements }
        if ($installed -and ($installed | Select-String $pkg.Id)) {
            Write-Info "$($pkg.Name) already installed; skipping"
            continue
        }
        Write-Info "Installing $($pkg.Name) via winget"
        $null = Invoke-NativeShow { winget install --exact --id $pkg.Id --accept-package-agreements --accept-source-agreements }
        if ($LASTEXITCODE -ne 0) {
            Write-Warn "Failed to install $($pkg.Name) - document rendering stays broken until it is installed"
        }
    }
    Refresh-Path
}

# The document-pipeline preflight deps, pinned as macOS pins CSA_DOC_PY_DEPS: pymupdf 2.x requires
# onnxruntime, pymupdf-layout and pymupdf4llm unconditionally, and onnxruntime's official Windows
# builds send Microsoft telemetry by default (only ORT_DISABLE_TELEMETRY=1 turns it off). 1.28.2
# has no dependencies. Unlike macOS they go into the Python on PATH: Windows has no
# ~/.default_venv. KEEP IN SYNC: $CsaDocPyDeps, Get-CsaPipPackages, Get-CsaMajorVersion and
# Show-CsaPymupdfLeftovers are in windows-ai-tools.ps1 and windows-update.ps1.
$CsaDocPyDeps = @('pyyaml', 'pymupdf>=1.24.3,<2')

# What pip has in $Py: name -> version, names compared the way pip compares them (case-insensitive,
# runs of -_. alike). Read from `pip list`, never by importing: importing pymupdf 2.x loads
# onnxruntime. Empty when pip can't say.
function Get-CsaPipPackages {
    param([string]$Py)
    $have = @{}
    $raw = Invoke-NativeOutput { & $Py -m pip list --format=json --disable-pip-version-check }
    if (-not $raw) { return $have }
    try { $parsed = ($raw -join "`n") | ConvertFrom-Json } catch { return $have }
    foreach ($p in @($parsed)) {
        if ($p.name) { $have[(("$($p.name)" -replace '[-_.]+', '-').ToLowerInvariant())] = "$($p.version)" }
    }
    return $have
}

# The leading number of a version string; 0 when there is none.
function Get-CsaMajorVersion {
    param([string]$Version)
    $m = [regex]::Match("$Version", '^\d+')
    if ($m.Success) { return [int]$m.Value }
    return 0
}

# What pymupdf 2.x brought in and pinning it below 2 leaves behind. Installing 1.x doesn't remove
# them, and this never uninstalls anything itself - they may be the person's own - so it warns,
# names them, and adds the exact command as a to-do. Only once pymupdf is below 2: while 2.x is
# still there, removing what it requires would break it.
function Show-CsaPymupdfLeftovers {
    param([string]$Py, [hashtable]$Have)
    if (-not $Have.ContainsKey('pymupdf') -or (Get-CsaMajorVersion $Have['pymupdf']) -ge 2) { return }
    # Names to look for, never to install: a string, as macOS keeps them, so tests/test_python_pins.py
    # still flags any install list that names onnxruntime.
    $found = 'onnxruntime pymupdf-layout pymupdf4llm' -split ' ' | Where-Object { $Have.ContainsKey($_) }
    $found = @($found)
    if ($found.Count -eq 0) { return }
    $names = $found -join ' '
    Write-Warn "$Py still has $names, which pymupdf 2 brought in. onnxruntime's official Windows builds send Microsoft telemetry by default; nothing was uninstalled"
    Add-CsaInternalTodo 44 "Remove what pymupdf 2 left in ${Py}: $names (onnxruntime sends Microsoft telemetry by default)" "$Py -m pip uninstall $names"
}

function Install-DocPythonDeps {
    $py = if (Has-Command python) { 'python' } elseif (Has-Command python3) { 'python3' } else { $null }
    if (-not $py) {
        Write-Warn "No Python on PATH - skipping document preflight deps"
        return
    }

    # This probe is SUPPOSED to fail when the deps are absent - that is how it detects
    # them. But a bare native call cannot use `2>$null` here: under
    # $ErrorActionPreference='Stop', Python's traceback on stderr is promoted to a
    # NativeCommandError and terminates the whole script (see the note above
    # Invoke-NativeOutput). Invoke-NativeQuiet is the shield this file already provides.
    # `pymupdf`, not `fitz`. Same package - `fitz` is the legacy import alias, and PyMuPDF now
    # prints "The `fitz` API is deprecated and will be removed in future" on every use. It showed
    # up in a real debug log. When it is finally removed this probe starts failing, and a failing
    # probe here means the script reinstalls the dependency on every single run, forever, while
    # reporting success. Probing the name we actually install avoids both.
    # The version first, from pip: a working import used to be enough, so a pymupdf 2.x that
    # windows-update.ps1 had upgraded to was kept, with onnxruntime, and importing it to check
    # would load onnxruntime.
    $have = Get-CsaPipPackages $py
    $pymupdf = $have['pymupdf']
    $two = (Get-CsaMajorVersion $pymupdf) -ge 2
    if (-not $two -and (Invoke-NativeQuiet { & $py -c 'import yaml, pymupdf' }) -eq 0) {
        Write-Info "Document preflight deps already installed; skipping"
        Show-CsaPymupdfLeftovers $py $have
        return
    }

    if ($two) {
        Write-Info "Replacing pymupdf $pymupdf with 1.x: pymupdf 2 requires onnxruntime, which sends Microsoft telemetry by default"
    } else {
        Write-Info "Installing document preflight deps ($($CsaDocPyDeps -join ', '))"
    }
    # Same shield: pip writes warnings to stderr, and a failed install must degrade to a
    # warning rather than abort setup.
    if ((Invoke-NativeQuiet { & $py -m pip install --quiet --upgrade pyyaml 'pymupdf>=1.24.3,<2' }) -ne 0) {
        Write-Warn "Failed to install pyyaml/pymupdf - csa-preflight will print its own install hint"
        return
    }
    Show-CsaPymupdfLeftovers $py (Get-CsaPipPackages $py)
}

# Wrangler's engines.node asks for the most of anything installed here (">=22.0.0"), so the
# floor is derived, not chosen - see the same constant and rationale in the bash scripts.
# Windows had NO floor check at all until this: an existing non-winget Node of any age was
# accepted with "already installed", and Wrangler then failed at use time on a machine the
# installer had just called ready. macOS has checked this since #53.
$CsaNodeMin = 22

function Test-NodeFloor {
    if (-not (Has-Command node)) { return $false }
    $raw = Invoke-NativeOutput { node --version }
    if (-not $raw) { return $false }
    $match = [regex]::Match(([string]$raw).Trim(), '^v(\d+)\.')
    if (-not $match.Success) { return $false }
    return ([int]$match.Groups[1].Value -ge $CsaNodeMin)
}

# The plan's answer to "will npm be there when the npm tools install?" (#235): there, missing or
# unsure, asked in Install-Node's own order. While winget has its Node installed, the run upgrades
# it, or its install finds it there, whatever the version or PATH: either restores a lost npm only
# when an upgrade is available, and the plan can't know that: unsure. Otherwise a Node that meets
# the floor is kept as it is, npm or not, and the npm tools then skip (#232): missing. No Node, or
# one below the floor, gets a fresh install of winget's LTS, which brings npm: there. npm is looked
# for first, so winget is asked only when it is missing.
function Get-NpmForecast {
    if (Has-Command npm) { return 'there' }
    $wingetNode = Invoke-NativeOutput { winget list --id OpenJS.NodeJS.LTS --accept-source-agreements }
    if ($wingetNode -and ($wingetNode | Select-String 'OpenJS.NodeJS.LTS')) { return 'unsure' }
    if (-not (Has-Command node)) { return 'there' }
    if (Test-NodeFloor) { return 'missing' }
    return 'there'
}

function Install-Node {
    if (Has-Command node) {
        $wingetNode = Invoke-NativeOutput { winget list --id OpenJS.NodeJS.LTS --accept-source-agreements }
        if ($wingetNode -and ($wingetNode | Select-String 'OpenJS.NodeJS.LTS')) {
            Write-Info "Upgrading Node.js via winget"
            $null = Invoke-NativeShow { winget upgrade --id OpenJS.NodeJS.LTS --accept-package-agreements --accept-source-agreements }
            Refresh-Path
            return
        }
        if (Test-NodeFloor) {
            Write-Info "Node.js already installed (non-winget): $(Get-ToolVersion node '--version')"
            Refresh-Path
            return
        }
        Write-Info "Node.js is $(Get-ToolVersion node '--version'), below the v$CsaNodeMin Wrangler needs - installing Node.js LTS via winget"
    } else {
        Write-Info "Installing Node.js LTS via winget"
    }
    $null = Invoke-NativeShow { winget install OpenJS.NodeJS.LTS --accept-package-agreements --accept-source-agreements }
    if (-not (Test-WingetInstallWorked)) { Abort "Failed to install Node.js." }
    Use-ProgramFolder node "$env:ProgramFiles\nodejs"
    Refresh-Path
}

function Install-1Password {
    # --exact: avoid matching AgileBits.1Password.CLI
    $wingetCheck = Invoke-NativeOutput { winget list --exact --id AgileBits.1Password --accept-source-agreements }
    if ($wingetCheck -and ($wingetCheck | Select-String 'AgileBits.1Password')) {
        Write-Info "1Password already installed; skipping"
        return
    }

    Write-Info "Installing 1Password via winget"
    $null = Invoke-NativeShow { winget install --exact --id AgileBits.1Password --accept-package-agreements --accept-source-agreements }
    if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to install 1Password" }
    Refresh-Path
}

function Install-1PasswordCLI {
    $wingetCheck = Invoke-NativeOutput { winget list --id AgileBits.1Password.CLI --accept-source-agreements }
    if ($wingetCheck -and ($wingetCheck | Select-String 'AgileBits.1Password.CLI')) {
        Write-Info "Upgrading 1Password CLI via winget"
        $null = Invoke-NativeShow { winget upgrade --id AgileBits.1Password.CLI --accept-package-agreements --accept-source-agreements }
    } else {
        Write-Info "Installing 1Password CLI via winget"
        $null = Invoke-NativeShow { winget install --id AgileBits.1Password.CLI --accept-package-agreements --accept-source-agreements }
        if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to install 1Password CLI" }
    }
    Refresh-Path
}

# Claude Desktop comes from ANTHROPIC'S OWN INSTALLER, ClaudeSetup.exe, not winget. Only the
# current build is supported - the MSIX, which has Cowork. Measured 2026-10-25 on Windows 11,
# Windows PowerShell 5.1, non-elevated (#161):
#
#   - winget cannot install it from here. Every current Anthropic.Claude manifest carries both the
#     MSIX and the old Squirrel .exe, and non-elevated winget SELECTS THE .EXE - the old build,
#     without Cowork. Forcing `--installer-type msix` is refused with 0x80073D28 ("administrator
#     privileges are required"), even as an upgrade, because the MSIX never installs without its
#     Cowork service. This script will not run as Administrator, so winget is a dead end.
#   - ClaudeSetup.exe raises its own UAC prompt, installs the MSIX (in place over an older one:
#     2.26454.2.0 -> 3.6556.2.0, exit 0, 26 s, Cowork service intact, no second copy), removes a
#     Squirrel build if it finds one, and opens Claude when it is done. It also handles a standard
#     user who approves with somebody else's admin account ("split-account" in its log), which a
#     `Start-Process winget -Verb RunAs` would get wrong by installing for the admin instead.
#   - It must be the CURRENT ClaudeSetup.exe. The fixed URL downloads.claude.ai/releases/win32/
#     ClaudeSetup.exe serves one from 2026-03-26 whose signing certificate expired 2026-10-20; it
#     pins that certificate, so every current MSIX fails its check ("MSIX signer does not match
#     bootstrapper", though both subjects read the same). The current one is reached through
#     api.anthropic.com, which answered both curl.exe and Invoke-WebRequest; the same path on
#     claude.ai is behind a bot check that answered 403.
#   - Windows' UAC prompt gives up after 2 minutes and counts as a refusal; the first measured
#     attempt timed out at exactly 2:00 because the prompt never got noticed. Hence the warning
#     printed before it appears.
#
# The old Squirrel .exe build is neither detected nor migrated here; ClaudeSetup.exe removes it.
$ClaudeSetupUrl = 'https://api.anthropic.com/api/desktop/win32/{0}/setup/latest/redirect'
$ClaudeDownloadPage = 'https://claude.com/download'

# The machine's own architecture, not this process's: an x64 PowerShell on an Arm PC reports
# AMD64 in $env:PROCESSOR_ARCHITECTURE. The system environment key does not depend on the
# process. Unmeasured on Arm.
function Get-NativeArch {
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
    $arch = (Get-ItemProperty -Path $key -Name PROCESSOR_ARCHITECTURE -ErrorAction SilentlyContinue).PROCESSOR_ARCHITECTURE
    if ($arch -eq 'ARM64') { return 'arm64' }
    return 'x64'
}

# Opens a file so that nothing can write or delete it while the handle is held, but it can still
# be read and run. Measured 2026-10-25 under 5.1: writing and Remove-Item were both refused, and
# Start-Process ran the held file (exit 0).
function Open-ReadOnlyLock {
    param([string]$Path)
    return [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
}

# $true only for a valid signature whose subject has an organisation of exactly "Anthropic, PBC".
# The subject is parsed into its parts and the O= part compared exactly: a substring test would
# accept an organisation that merely contains that text. Measured on 5.1 and 7 against the real
# subject (accepted) and two look-alikes (rejected).
function Test-AnthropicSigner {
    param($Signature)
    if (-not $Signature -or [string]$Signature.Status -ne 'Valid' -or -not $Signature.SignerCertificate) { return $false }
    try {
        $dn = New-Object System.Security.Cryptography.X509Certificates.X500DistinguishedName ([string]$Signature.SignerCertificate.Subject)
        $parts = $dn.Decode([System.Security.Cryptography.X509Certificates.X500DistinguishedNameFlags]::UseNewLines) -split "`r?`n"
    } catch {
        return $false
    }
    return [bool]($parts | Where-Object { $_ -ceq 'O="Anthropic, PBC"' })
}

function Install-ClaudeDesktop {
    if (Test-ClaudeDesktop) {
        Write-Info "Claude Desktop already installed; skipping"
        return
    }

    $manual = "Install Claude Desktop from $ClaudeDownloadPage and approve the administrator prompt " +
              "(without it, Claude installs without Cowork)"

    # Its installer raises a UAC prompt, which nobody answers in a headless run.
    if ($env:NONINTERACTIVE -eq '1') {
        Write-Warn "Installing Claude Desktop needs administrator permission, and nobody is here to give it; skipping"
        if (-not (Add-CsaTodo 43 $manual '-' '-')) { Write-Host "   $manual" }
        return
    }

    # A folder of its own, named afresh each run, rather than a fixed name in %TEMP% that anything
    # running as this user could have prepared in advance.
    $dir = Join-Path $env:TEMP ('csa-claude-setup-' + [guid]::NewGuid().ToString('N'))
    $setup = Join-Path $dir 'ClaudeSetup.exe'
    $lock = $null
    try {
        Write-Info "Downloading Claude Desktop's installer from Anthropic"
        $savedProgress = $ProgressPreference
        try {
            # A progress bar under 5.1 slows Invoke-WebRequest by an order of magnitude.
            $ProgressPreference = 'SilentlyContinue'
            $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
            Invoke-WebRequest -Uri ($ClaudeSetupUrl -f (Get-NativeArch)) -OutFile $setup -UseBasicParsing -ErrorAction Stop
            # Held from BEFORE the signature check until after the run, so the file that was
            # checked is the file that runs with the person's admin approval.
            $lock = Open-ReadOnlyLock $setup
        } catch {
            Write-Warn "Could not download Claude Desktop's installer ($($_.Exception.Message))"
            if (-not (Add-CsaTodo 43 $manual '-' '-')) { Write-Host "   $manual" }
            return
        } finally {
            $ProgressPreference = $savedProgress
        }

        # The subject, not a thumbprint: the certificate is rotated (it was on 2026-10-20), and
        # pinning one is exactly what broke the old ClaudeSetup.exe.
        if (-not (Test-AnthropicSigner (Get-AuthenticodeSignature -FilePath $setup))) {
            Write-Warn "The downloaded Claude installer is not signed by Anthropic; not running it"
            if (-not (Add-CsaTodo 43 $manual '-' '-')) { Write-Host "   $manual" }
            return
        }

        Write-Info "Installing Claude Desktop. Windows will ask for administrator permission:"
        Write-Host "   approve it within 2 minutes - if no prompt appears, look for a flashing shield"
        Write-Host "   in the taskbar. Claude opens by itself when it is done."
        Write-CsaLog "waiting for ClaudeSetup.exe and its UAC prompt" 'prompt'
        try {
            $proc = Start-Process -FilePath $setup -Wait -PassThru -ErrorAction Stop
        } catch {
            Write-Warn "Could not start Claude Desktop's installer ($($_.Exception.Message))"
            if (-not (Add-CsaTodo 43 $manual '-' '-')) { Write-Host "   $manual" }
            return
        }
        if ($proc.ExitCode -eq 0) {
            Write-Success "Claude Desktop installed; it updates itself"
        } else {
            # Exit 1 when the prompt was declined or timed out (measured); its own log says why.
            Write-Warn "Claude Desktop's installer did not finish (exit $($proc.ExitCode)); its log is $env:TEMP\ClaudeSetup.log"
            if (-not (Add-CsaTodo 43 $manual '-' '-')) { Write-Host "   $manual" }
        }
    } finally {
        if ($lock) { $lock.Dispose() }
        Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Install-ChatGPT {
    if (Test-ChatGptDesktop) {
        Write-Info "ChatGPT Desktop already installed; skipping"
        return
    }

    # --source msstore is required: 9PLM9XGG6VKS is a Store id, and without the source winget
    # resolves the name to third-party wrappers (j178.ChatGPT, lencx.ChatGPT, sonnylab.chatgpt
    # are all in the winget source) which are emphatically not OpenAI's app. The community
    # OpenAI.ChatGPT manifest is the one exception, and is not used to install - see $ChatGptStoreId.
    Write-Info "Installing ChatGPT Desktop from the Microsoft Store"
    $null = Invoke-NativeShow { winget install --exact --id $ChatGptStoreId --source msstore --accept-package-agreements --accept-source-agreements }
    if ($LASTEXITCODE -ne 0) {
        Write-Warn "Failed to install ChatGPT Desktop (exit $LASTEXITCODE)"
        Write-Warn "  Store installs can need an interactive session and a signed-in Store."
        Write-Warn "  If this keeps failing, install ChatGPT from the Microsoft Store app."
    }
    Refresh-Path
}

# ── Gemini Desktop and Copilot Desktop ─────────────────────────────
# Both update themselves - Gemini through the Google update client built into the app, Copilot
# through Edge Update - so these install once and then stay out of the way. Why each source was
# chosen, and the look-alikes that were rejected: docs/desktop-ai-apps.md. Gemini's install and
# detection were measured on Windows on 2026-10-25; #161 holds the results and what is open.

# Gemini Desktop's uninstall entry, or $null. Asked of the uninstall registry because both of
# Google's routes run the same per-user NSIS installer - winget's offline package and the
# GeminiSetup.exe bootstrapper on gemini.google/desktop - so either writes this entry, while
# `winget list` only recognises what it can correlate with its own manifest. Matched on name AND
# publisher, because "Gemini" alone is not an identity.
function Get-GeminiDesktopEntry {
    $roots = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
             'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
             'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    foreach ($root in $roots) {
        $entries = Get-ChildItem -Path $root -ErrorAction SilentlyContinue |
                   Get-ItemProperty -ErrorAction SilentlyContinue
        foreach ($entry in $entries) {
            if ($entry.DisplayName -eq 'Gemini' -and $entry.Publisher -like 'Google*') { return $entry }
        }
    }
    return $null
}

function Test-GeminiDesktop {
    if (Get-GeminiDesktopEntry) { return $true }
    return [bool](Get-WingetVersion 'Google.GeminiDesktop')
}

function Install-GeminiDesktop {
    if (Test-GeminiDesktop) {
        Write-Info "Gemini Desktop already installed; skipping"
        return
    }

    # --exact: winget's search would otherwise also offer community wrappers named "Gemini".
    # Google.GeminiDesktop is a community manifest too, but every installer it names is pinned by
    # SHA-256 to Google's own dl.google.com download.
    Write-Info "Installing Gemini Desktop via winget"
    $null = Invoke-NativeShow { winget install --exact --id Google.GeminiDesktop --accept-package-agreements --accept-source-agreements }
    if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to install Gemini Desktop (exit $LASTEXITCODE)" }
}

# Where the unified Copilot app lives once installed, by any route: Microsoft's MSI, the
# download page's installer, the Store, or Edge Update installing it unasked (which it did on
# many machines in April 2026). $null on 32-bit Windows, which has no Program Files (x86).
function Get-CopilotDesktopDir {
    if (-not ${env:ProgramFiles(x86)}) { return $null }
    return (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Copilot\Application')
}

function Test-CopilotDesktop {
    $dir = Get-CopilotDesktopDir
    if ($dir -and (Test-Path $dir)) { return $true }
    return [bool](Get-WingetVersion 'Microsoft.Copilot')
}

# Chromium-style layout: the Application folder holds one folder per installed version.
function Get-CopilotDesktopVersion {
    $dir = Get-CopilotDesktopDir
    if (-not $dir -or -not (Test-Path $dir)) { return $null }
    $versions = Get-ChildItem -Path $dir -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '^\d+(\.\d+){3}$' } |
                ForEach-Object { [version]$_.Name } |
                Sort-Object
    if (-not $versions) { return $null }
    return [string]@($versions)[-1]
}

function Install-CopilotDesktop {
    if (Test-CopilotDesktop) {
        Write-Info "Copilot Desktop already installed; it updates itself"
        return
    }

    # The MSI is machine-wide, so Windows raises a UAC prompt. With nobody at the keyboard that
    # prompt is never answered, so skip - as macos-ai-tools.sh does when `sudo -n` fails.
    if ($env:NONINTERACTIVE -eq '1') {
        Write-Warn "Installing Copilot Desktop needs administrator permission, and nobody is here to give it; skipping"
        return
    }

    # Microsoft.Copilot is published by Microsoft's own pipeline, and is the
    # CopilotStableEnterprise MSI Microsoft documents for offline deployment of the unified app.
    # NOT Microsoft.365Copilot: that is the former app (the old Office hub, renamed). The MSI is
    # machine-wide, so Windows asks for permission.
    Write-Info "Installing Copilot Desktop via winget (Windows asks for permission: it installs for every user)"
    $null = Invoke-NativeShow { winget install --exact --id Microsoft.Copilot --accept-package-agreements --accept-source-agreements }
    if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to install Copilot Desktop (exit $LASTEXITCODE)" }
}

# Anthropic's installer, judged by whether its Claude Code runs, not by its exit code. It also removes an
# npm copy, which on macOS and Linux can delete the command it just made (measured 2026-12-27, 2.1.358; see
# macos-ai-tools.sh). The npm copy is gone by then, so a second run works.
function Test-ClaudeRuns {
    param([string]$Path = "$env:USERPROFILE\.local\bin\claude.exe")
    if (-not (Get-Command $Path -ErrorAction SilentlyContinue)) { return $false }
    $global:LASTEXITCODE = 1  # a program Windows can't start leaves the last one's code behind
    $null = Invoke-NativeOutput { & $Path --version }
    return $LASTEXITCODE -eq 0
}
function Install-ClaudeNative {
    foreach ($attempt in 1, 2) {
        # In its own scope: the installer turns on strict mode, which would stay on for the caller.
        try { & { irm https://claude.ai/install.ps1 | iex } }
        catch { Write-Warn "Claude Code's installer said: $_"; return }
        if (Test-ClaudeRuns) { return }
        if ($attempt -eq 1) { Write-Info "Claude Code does not run yet; installing it once more" }
    }
}

function Install-Claude {
    if ($script:claudeMigration.Count -eq 0 -and (Has-Command claude)) {
        $claudeVer = Get-ToolVersion claude '--version'
        Write-Info "Claude Code already installed ($claudeVer); skipping"
        return
    }

    Write-Info "Installing Claude Code (native installer)"
    # The old copy goes only once the new one runs, or a failed download would leave no Claude Code (#271).
    Install-ClaudeNative
    if (-not (Test-ClaudeRuns)) {
        if ($script:claudeMigration.Count -gt 0 -and (Test-ClaudeRuns claude)) {
            Write-Warn "Claude Code's native installer failed; keeping the copy you have. Run this script again later"
            $null = Add-CsaTodo 43 "Run this script again: Claude Code's native installer failed, so the old copy was kept"
            return
        }
        Abort "Claude Code installation failed."
    }
    if ($script:claudeMigration.Count -gt 0) {
        Migrate-Claude
        if (-not (Test-ClaudeRuns)) { Install-ClaudeNative }
        if (-not (Test-ClaudeRuns)) { Abort "Claude Code installation failed." }
    }
    Refresh-Path

    # Workaround: native installer often fails to add .local\bin to PATH
    # https://github.com/anthropics/claude-code/issues/21365
    $localBin = "$env:USERPROFILE\.local\bin"
    $userPath = [Environment]::GetEnvironmentVariable("PATH", "User")
    if ($userPath -notlike "*$localBin*") {
        Write-Info "Adding $localBin to user PATH"
        [Environment]::SetEnvironmentVariable("PATH", "$userPath;$localBin", "User")
    }
    $env:PATH = "$env:PATH;$localBin"
}

function Install-Codex {
    # The to-do keeps the skip from scrolling past unseen (#232).
    if (-not (Has-Command npm)) {
        Write-Warn "npm not found; skipping Codex CLI. Install Node.js with npm, then run this script again"
        $null = Add-CsaTodo 43 "Install Node.js with npm, then run this script again: Codex CLI was skipped"
        return
    }

    # `install -g <pkg>@latest`, never `update -g <pkg>` (#153): npm updates only what npm
    # installed, and on macOS the update failed with EACCES under Homebrew's node@24 on every
    # re-run. The install was already this function's fallback; now it is the only command.
    if (-not $script:codexMigration -and (Has-Command codex)) {
        Write-Info "Updating Codex CLI"
        $null = Invoke-NativeNpm { npm install -g @openai/codex@latest }
        if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to update Codex CLI" }
    } else {
        Write-Info "Installing Codex CLI"
        $null = Invoke-NativeNpm { npm install -g @openai/codex@latest }
        if ($LASTEXITCODE -ne 0) {
            Write-Warn "Failed to install Codex CLI"
        } elseif ($script:codexMigration) {
            # Only now, or a failed install would leave no Codex at all (#240). The two copies can
            # stand side by side here: winget links commands in its own folder, not npm's.
            Migrate-Codex
        }
    }
}

# Google's install script and `agy update` check a download only against a checksum from the same server.
# The signature is what says Google made it (measured on agy 1.6.4, 2026-12-27: O=Google LLC; #167).
function Test-AgySignedByGoogle {
    param([string]$Path)
    $signature = Get-AuthenticodeSignature -FilePath $Path
    if ([string]$signature.Status -ne 'Valid' -or -not $signature.SignerCertificate) { return $false }
    $dn = New-Object System.Security.Cryptography.X509Certificates.X500DistinguishedName ([string]$signature.SignerCertificate.Subject)
    $parts = $dn.Decode([System.Security.Cryptography.X509Certificates.X500DistinguishedNameFlags]::UseNewLines) -split "`r?`n"
    return $parts -ccontains 'O=Google LLC'
}
# Anything else is given a name nothing runs. Asked before this script runs agy at all, --version included.
function Test-AgyOrSetAside {
    param([string]$Path)
    if (Test-AgySignedByGoogle $Path) { return $true }
    $script:AgyBlocked = $true  # the summary doesn't run it either
    try { Move-Item -LiteralPath $Path -Destination "$Path.not-signed-by-google" -Force -ErrorAction Stop }
    catch { Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $Path) {
        Write-Warn "Antigravity CLI is not signed by Google and could not be removed. Don't run it; tell CSA IT: $Path"
    } else {
        Write-Warn "Antigravity CLI is not signed by Google, so it was set aside. Don't run it; tell CSA IT: $Path.not-signed-by-google"
    }
    return $false
}

# Runs Google's install script and returns its exit code. As a file, not through `iex`: there, it leaves
# its 320 MB download behind in %LOCALAPPDATA%\antigravity\staging. Its exit code says nothing about PATH.
function Invoke-AgyInstaller {
    $setup = Join-Path $env:TEMP "csa-agy-install-$PID.ps1"
    try {
        Invoke-WebRequest -Uri https://antigravity.google/cli/install.ps1 -OutFile $setup -UseBasicParsing -ErrorAction Stop
        $null = Invoke-NativeShow { & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $setup }
        return $LASTEXITCODE
    } catch {
        Write-Warn "Google's install script could not be downloaded: $_"
        return 1
    } finally {
        Remove-Item -LiteralPath $setup -Force -ErrorAction SilentlyContinue
    }
}

function Install-Antigravity {
    $agy = "$env:LOCALAPPDATA\agy\bin\agy.exe"
    $todo = "Tell CSA IT: this computer had an Antigravity CLI that Google did not sign"
    if ((Test-Path -LiteralPath $agy) -and -not (Test-AgyOrSetAside $agy)) {
        $null = Add-CsaTodo 43 $todo
        return
    }
    if ((Has-Command agy) -or (Test-Path -LiteralPath $agy)) {
        Write-Info "Antigravity CLI already installed; skipping (it updates itself)"
        return
    }
    Write-Info "Installing Antigravity CLI (Google's install script)"
    $code = Invoke-AgyInstaller
    # Checked first, whatever the script said: a failure can still have left a file.
    if ((Test-Path -LiteralPath $agy) -and -not (Test-AgyOrSetAside $agy)) {
        $null = Add-CsaTodo 43 $todo
        return
    }
    if ($code -ne 0 -or -not (Test-Path -LiteralPath $agy)) {
        Write-Warn "Failed to install Antigravity CLI"
        $null = Add-CsaTodo 43 "Run this script again: Antigravity CLI could not be installed"
        return
    }
    Refresh-Path
    if (-not (Has-Command agy)) { Add-UserPathFolder (Split-Path $agy) }
    $null = Add-CsaTodo 20 "Sign in to Antigravity CLI with your CSA Google account, then check that /config shows Enable Telemetry off. Don't use a personal account with CSA data: its terms let Google staff review what is sent. If your CSA account is refused, ask CSA IT" '-' 'agy'
}

# For a program whose own installer should have added its folder to the user's PATH, and didn't.
function Add-UserPathFolder {
    param([string]$Folder)
    $userPath = [Environment]::GetEnvironmentVariable("PATH", "User")
    if (($userPath -split ';') -notcontains $Folder) {
        Write-Info "Adding $Folder to user PATH"
        [Environment]::SetEnvironmentVariable("PATH", "$userPath;$Folder", "User")
    }
    $env:PATH = "$env:PATH;$Folder"
}

# Only a Gemini CLI that is already there: Google moved personal accounts to Antigravity CLI, which new
# machines get instead (#167). It still serves paid API keys and Code Assist licences, so it stays.
function Install-Gemini {
    if (-not (Has-Command gemini)) { return }
    if (-not (Has-Command npm)) {
        # The to-do keeps the skip from scrolling past unseen (#232).
        Write-Warn "npm not found; skipping Gemini CLI. Install Node.js with npm, then run this script again"
        $null = Add-CsaTodo 43 "Install Node.js with npm, then run this script again: Gemini CLI was skipped"
        return
    }

    # @latest, never `update -g`, for the reason Install-Codex gives (#153).
    Write-Info "Updating Gemini CLI"
    $null = Invoke-NativeNpm { npm install -g @google/gemini-cli@latest }
    if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to update Gemini CLI" }
}

# ── Environment setup ──────────────────────────────────────────────

function Setup-ClaudeEnv {
    # Enable the flicker-free renderer — eliminates the terminal redraw flicker
    # that makes Claude Code unpleasant to use for long sessions.
    $env:CLAUDE_CODE_NO_FLICKER = "1"

    $current = [Environment]::GetEnvironmentVariable("CLAUDE_CODE_NO_FLICKER", "User")
    if ($current -eq "1") {
        Write-Info "Claude Code environment already configured"
        return
    }

    [Environment]::SetEnvironmentVariable("CLAUDE_CODE_NO_FLICKER", "1", "User")
    Write-Success "Set CLAUDE_CODE_NO_FLICKER=1 (flicker-free terminal renderer)"
    $script:envUpdated = $true
}

# ── Plugin marketplaces ─────────────────────────────────────────────
# Register CSA plugin marketplaces with Claude Code, but only the ones
# the authenticated GitHub account can actually see. Missing preconditions
# (no claude, no gh, not authenticated) and inaccessible repos are silent --
# a user who isn't in CSA-Internal just gets the public marketplace and
# doesn't see any chatter about the internal ones.

function Setup-PluginMarketplaces {
    if (-not (Has-Command claude)) { return }
    if (-not (Has-Command gh))     { return }

    if ((Invoke-NativeQuiet { gh auth status }) -ne 0) { return }

    # Snapshot already-registered marketplaces (single call).
    # list format: "    Source: GitHub (ORG/REPO)"
    $listing = Invoke-NativeOutput { claude plugin marketplace list }
    $alreadyAdded = @()
    foreach ($line in $listing) {
        if ($line -match 'GitHub \(([^)]+)\)') {
            $alreadyAdded += $matches[1]
        }
    }

    $added = @()
    $failed = @()

    foreach ($repo in $CSA_MARKETPLACES) {
        # Already registered, or not accessible to this account -- silently skip.
        if ($alreadyAdded -contains $repo) { continue }
        if ((Invoke-NativeQuiet { gh api "repos/$repo" }) -ne 0) { continue }

        # Capture stderr so a real failure (e.g. schema-invalid manifest)
        # surfaces its reason instead of a generic "Failed to register".
        $result = Add-CsaMarketplace $repo
        if ($result.ExitCode -eq 0) {
            $added += $repo
        } else {
            $failed += [pscustomobject]@{
                Repo   = $repo
                Output = if ($result.Output) { $result.Output } else { '<no output>' }
            }
        }
    }

    if ($added.Count -gt 0) {
        Write-Success "Registered Claude Code plugin marketplaces:"
        $added | ForEach-Object { Write-Host "  + $_" }
    }
    if ($failed.Count -gt 0) {
        Write-Warn "Failed to register $($failed.Count) marketplace(s):"
        foreach ($f in $failed) {
            Write-Host "  ! $($f.Repo)"
            Write-Host "      $($f.Output)"
        }
    }
}

# Register the CSA MCP server (csa-mcp) with Claude Code if missing.
# Silent unless we actually register. Does not clobber an existing
# entry -- removing and re-adding would invalidate the OAuth session.
# The user must run /mcp inside Claude Code to complete browser sign-in;
# we print that reminder only on a fresh registration.
function Register-CSAMcpServer {
    if (-not (Has-Command claude)) { return }
    if (-not (Has-Command gh))     { return }
    if ((Invoke-NativeQuiet { gh auth status }) -ne 0) { return }

    # Already registered? Silent skip.
    $listing = Invoke-NativeOutput { claude mcp list }
    foreach ($line in $listing) {
        if ($line -match "^${CSA_MCP_NAME}[: ]") { return }
    }

    # CSA-membership gate via gh probe of a canonical CSA-Internal repo.
    if ((Invoke-NativeQuiet { gh api "repos/$CSA_MCP_GATE_REPO" }) -ne 0) { return }

    $result = Invoke-NativeCapture { claude mcp add --transport http --scope user $CSA_MCP_NAME $CSA_MCP_URL }
    if ($result.ExitCode -eq 0) {
        Write-Success "Registered Claude Code MCP server: $CSA_MCP_NAME"
        Write-Info "Run /mcp inside Claude Code to authenticate with the CSA MCP server."
        Write-Info "  sign in with a free CSA account - https://cloudsecurityalliance.org/ (click 'Sign in or Sign Up')"

    } else {
        Write-Warn "Failed to register Claude Code MCP server '$CSA_MCP_NAME':"
        $msg = if ($result.Output) { $result.Output } else { '<no output>' }
        Write-Host "      $msg"
    }
}

# Run CSA-internal setup that cannot live in this public repo (it carries CSA's OAuth
# client). Gated exactly like Register-CSAMcpServer: probe CloudSecurityAlliance-Internal
# with gh and silently do nothing without access, so external users of this public repo
# see no chatter. The fetched script is idempotent and reports for itself.
function Invoke-CSAInternalSetup {
    if (-not (Has-Command 'gh')) { return }
    if ((Invoke-NativeQuiet { gh auth status }) -ne 0) { return }
    if ((Invoke-NativeQuiet { gh api "repos/$CSA_MCP_GATE_REPO" }) -ne 0) { return }

    # One entry per internal MCP server, mirroring setup_csa_internal_tools() in the bash
    # scripts. A list rather than a copied block, so a third server is one line.
    #
    # Both scripts exist in the gate repo. The list is still the right shape for a script
    # that is absent - `continue` below skips one the repo does not carry - which is how
    # csa-skilljar was carried between the day it was listed here and the day its .ps1
    # landed, with no change needed in this file.
    # What the gate repo ACTUALLY holds. The loop below does `continue` on a script it cannot
    # fetch - deliberately, so one absent server does not stop the ones after it - which makes
    # a stale list produce NO OUTPUT AT ALL. The list is copied into six scripts and has
    # drifted twice (#85, #92); both times somebody noticed a server missing days later,
    # because the installer had nothing to say at the time. See #95.
    #
    # tests/test_internal_setup_lists.py asserts the six copies agree with each other and says
    # it cannot check them against the gate repo, which is private. Here we can: access is
    # already proved above, so this closes the half that test named.
    $gateHas = @(Invoke-NativeOutput {
        gh api "repos/$CSA_MCP_GATE_REPO/contents/internal-setup" --jq '.[].name'
    } | Where-Object { $_ -like 'csa-*-setup.ps1' })
    if ($gateHas.Count -gt 0) {
        # In the gate repo and not in our list: a server exists and we do not install it.
        # Unambiguously a bug here, and exactly what #85 and #92 were.
        foreach ($e in @($gateHas | Where-Object { $CSA_INTERNAL_SETUPS -notcontains $_ })) {
            Write-Warn "$e is in the gate repo but not in this installer's list - a server nobody is installing (#95)"
        }
        # In our list and not in the gate repo: expected during a rollout. csa-skilljar was
        # carried this way between being listed and its script landing, deliberately. Said
        # once, quietly, rather than warned about.
        foreach ($m in @($CSA_INTERNAL_SETUPS | Where-Object { $gateHas -notcontains $_ })) {
            Write-Info "$m is listed here but not yet in the gate repo; skipping it"
        }
    }
    $failed = @()
    foreach ($name in $CSA_INTERNAL_SETUPS) {
        $encoded = Invoke-NativeOutput { gh api "repos/$CSA_MCP_GATE_REPO/contents/internal-setup/$name" --jq '.content' }
        # `continue`, not `return`: a setup script that is absent - not merged yet, or
        # renamed - must not stop the ones after it. The earlier single-script form
        # returned, so a rename would have silently disabled every server that followed.
        if ($LASTEXITCODE -ne 0 -or -not $encoded) { continue }

        try {
            $script = [System.Text.Encoding]::UTF8.GetString(
                [System.Convert]::FromBase64String(($encoded -replace '\s', '')))
        } catch { continue }

        # CSA_NESTED tells the fetched script that it is running inside another CSA installer, so
        # it should leave the closing summary to this one. Without it both printed "if anything
        # above went wrong, re-run with logging on", one after the other.
        # CSA_PYTHON_PREFERRED tells the fetched setup script which interpreter to install
        # the server on, so `uv tool install --python` lands it there. Measured 2026-09-29:
        # with no --python, uv picks its OWN managed default (3.12 on that box) and ignores
        # both PATH (3.14.3 there) and anything this installer provisioned - which is how
        # four CSA servers ended up on 3.10.20. All six entry scripts define
        # $CsaPythonPreferred (3.14; tests/test_python_pins.py pins them), so the variable
        # is never empty here and the setup script does not fall back to its own default.
        # Set identically in all three copies of this function so they stay byte-identical,
        # which tools/check-duplication.py enforces. See CSA-Plugins#133.
        $prevNested = $env:CSA_NESTED
        $prevPyPref = $env:CSA_PYTHON_PREFERRED
        $env:CSA_NESTED = '1'
        $env:CSA_PYTHON_PREFERRED = $CsaPythonPreferred
        try { & ([ScriptBlock]::Create($script)) }
        catch {
            Write-Warn "CSA internal setup ($name) reported a problem: $_"
            $failed += ($name -replace '-setup\.ps1$', '')
        }
        finally {
            $env:CSA_NESTED = $prevNested
            $env:CSA_PYTHON_PREFERRED = $prevPyPref
        }
    }
    # The warning above scrolls away, and a setup that died partway has usually added its own
    # "sign in" to-do already, so without this the server looks installed (#154). Order 5: before
    # restarts and sign-ins, which may not work until the setup has finished.
    # Known gap: this sees a setup that THROWS. One that warns and returns still looks finished
    # from here; that half belongs to the setup scripts in the gate repo (#184).
    if ($failed.Count -gt 0) {
        Add-CsaInternalTodo 5 ("Finish setting up {0}: setup stopped partway. Run this script again; if it stops again, send the debug log" -f ($failed -join ', '))
    }
    Show-ClaudeDesktopFirstRun
}

# Add a plugin marketplace, and retry when a git rule left over from an SSH setup got in the way
# (#152). Claude Code tries SSH and then HTTPS by itself. But url."git@github.com:".insteadOf
# "https://github.com/" turns the HTTPS try back into SSH, so with no SSH key both fail. git follows
# the longest matching rule, so this address mapped to itself wins, for the one command. Only after
# the plain way failed, and only when git really sends the address to GitHub over SSH: a rule for a
# mirror, or an ssh host alias that might be one, is respected. The person's git config is never changed.
function Add-CsaMarketplace {
    param([string]$Repo)
    $result = Invoke-NativeCapture { claude plugin marketplace add $Repo }
    if ($result.ExitCode -eq 0) { return $result }

    $url = "https://github.com/$Repo.git"
    # Only True or False leaves the block: the debug log records what does, and a git address can
    # hold a password.
    $overSsh = Invoke-NativeOutput { "$(git ls-remote --get-url $url)" -match '^(git@(ssh\.)?github\.com:|ssh://git@(ssh\.)?github\.com[:/])' }
    if ("$overSsh" -ne 'True') { return $result }

    $n = 0
    if ($env:GIT_CONFIG_COUNT -and -not [int]::TryParse($env:GIT_CONFIG_COUNT, [ref]$n)) { return $result }
    $names = 'GIT_CONFIG_COUNT', "GIT_CONFIG_KEY_$n", "GIT_CONFIG_VALUE_$n"
    $saved = @{}
    foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
    try {
        Set-Item "env:GIT_CONFIG_KEY_$n" "url.$url.insteadOf"
        Set-Item "env:GIT_CONFIG_VALUE_$n" $url
        $env:GIT_CONFIG_COUNT = "$($n + 1)"
        $result = Invoke-NativeCapture { claude plugin marketplace add $Repo }
    } finally {
        # Put back, because `irm ... | iex` runs this in the person's own window.
        foreach ($name in $names) {
            if ($null -ne $saved[$name]) { Set-Item "env:$name" $saved[$name] } else { Remove-Item "env:$name" -ErrorAction SilentlyContinue }
        }
    }
    # Updates outside this script get no second try, so say why they may fail.
    if ($result.ExitCode -eq 0 -and -not $script:CsaSshRuleSaid) {
        $script:CsaSshRuleSaid = $true
        Add-CsaInternalTodo 43 "git is set to use SSH for GitHub's HTTPS addresses. That failed here and HTTPS worked, so plugin updates may fail too. If you no longer use SSH for GitHub, remove that setting; this shows it and the file it is in" 'git config --show-origin --get-regexp insteadof'
    }
    return $result
}

# Add an item to the closing to-do list, or warn where the script keeps no list (*-plugins and
# *-update). It must reach the person either way.
function Add-CsaInternalTodo {
    param([int]$Order, [string]$Title, [string]$Terminal = '-')
    if (Has-Command 'Add-CsaTodo') {
        if (Add-CsaTodo $Order $Title '-' $Terminal) { return }
    }
    if ($Terminal -ne '-') { $Title = "${Title}: $Terminal" }
    Write-Warn $Title
}

# Every internal setup registers with Claude Desktop only if %APPDATA%\Claude exists, and Desktop
# creates its data folder the first time it opens. On a fresh machine Desktop was installed
# moments ago and has never run, so all of them skip it, and until now nothing said so (#156).
#
# Both places are checked. Measured on Windows (#184, 2026-12-24): the MSIX Desktop 19.39161.4
# keeps its data in %APPDATA%\Claude, and its Packages\Claude_*\LocalCache\Roaming\Claude does
# not exist; a package may still be redirected there, so that place is checked too. If either
# exists, Desktop has been opened, and telling the person to open it would be a to-do that never
# goes away. The paths are literal (#224): a profile folder may have square brackets in its
# name, which Test-Path would read as a wildcard. Claude_* is matched by -Filter, which takes only
# the name's pattern, so the brackets in the path above it never are.
function Show-ClaudeDesktopFirstRun {
    # Without these it can't be answered, and it is only a reminder: never end the run over it.
    # Plain strings, because Join-Path throws when the drive in the path isn't there.
    if (-not $env:APPDATA -or -not $env:LOCALAPPDATA) { return }
    if (-not (Test-Path -LiteralPath $env:APPDATA) -or -not (Test-Path -LiteralPath $env:LOCALAPPDATA)) { return }
    if (Test-Path -LiteralPath "$env:APPDATA\Claude") { return }
    $packages = Get-ChildItem -LiteralPath "$env:LOCALAPPDATA\Packages" -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue
    foreach ($package in @($packages)) {
        if (Test-Path -LiteralPath (Join-Path $package.FullName 'LocalCache\Roaming\Claude')) { return }
    }
    # Last, because it is the slow one. --exact, or Anthropic.ClaudeCode would match too.
    $installed = Invoke-NativeOutput { winget list --id Anthropic.Claude --exact --accept-source-agreements }
    if (-not $installed -or -not ($installed | Select-String -SimpleMatch 'Anthropic.Claude')) { return }
    Add-CsaInternalTodo 15 'Open Claude Desktop once and sign in, then run this script again to connect the CSA servers to it'
}

# ── Plugin install ──────────────────────────────────────────────────
# Fetch the public and internal plugin list files from HEAD, register
# any missing marketplaces (CSA ones are gh-probed first), then
# install plugins that aren't yet installed. Silent on skip, loud on
# actual install or error. Mirrors install_plugins() in the bash
# scripts.

$PluginListUrlPublic   = 'https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/csa-plugins.txt'
$PluginListUrlInternal = 'https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/csa-plugins-internal.txt'

function Get-PluginMarketplaceKind {
    param([string]$Name)
    if ($Name -eq 'claude-plugins-official' -or $Name -eq 'anthropic-agent-skills') {
        return 'public'
    }
    return 'csa'
}

function Get-PluginListEntries {
    param([string]$Text)
    if (-not $Text) { return @() }
    return $Text -split "`r?`n" | Where-Object {
        $_ -and ($_ -notmatch '^\s*(#|$)')
    }
}

# Preflight helper: print one line summarizing what Install-Plugins would
# do. Fetches the list files and diffs against `claude plugin list`.
# Intentionally cheap -- no gh-probes here, so the count is "up to N";
# CSA plugins the user can't access get filtered out at actual install
# time.
function Show-PluginsPreview {
    try {
        $publicList = Invoke-RestMethod -Uri $PluginListUrlPublic -Headers @{ 'Cache-Control' = 'no-cache' } -ErrorAction Stop
    } catch { $publicList = '' }
    try {
        $internalList = Invoke-RestMethod -Uri $PluginListUrlInternal -Headers @{ 'Cache-Control' = 'no-cache' } -ErrorAction Stop
    } catch { $internalList = '' }

    if (-not $publicList -and -not $internalList) {
        Write-Host "  Plugins              (skipped: couldn't fetch plugin lists)"
        return
    }

    $installedPlugins = @()
    if (Has-Command claude) {
        $pluginListing = (Invoke-NativeCapture { claude plugin list }).Output
        foreach ($m in [regex]::Matches([string]$pluginListing, '[A-Za-z0-9._-]+@[A-Za-z0-9._-]+')) {
            $installedPlugins += $m.Value
        }
    }

    $allEntries = @()
    $allEntries += Get-PluginListEntries $publicList
    $allEntries += Get-PluginListEntries $internalList

    $total = $allEntries.Count
    $already = 0
    foreach ($entry in $allEntries) {
        if ($installedPlugins -contains $entry) { $already += 1 }
    }
    $new = $total - $already

    if ($total -eq 0) {
        Write-Host "  Plugins              (list files empty)"
    } elseif ($new -eq 0) {
        Write-Host "  Plugins              all $already defaults already installed"
    } elseif ($already -eq 0) {
        Write-Host "  Plugins              install up to $total defaults from csa-plugins*.txt"
    } else {
        Write-Host "  Plugins              install up to $new new ($already already present)"
    }
}

function Install-Plugins {
    if (-not (Has-Command claude)) { return }

    try {
        $publicList = Invoke-RestMethod -Uri $PluginListUrlPublic -Headers @{ 'Cache-Control' = 'no-cache' } -ErrorAction Stop
    } catch { $publicList = '' }
    try {
        $internalList = Invoke-RestMethod -Uri $PluginListUrlInternal -Headers @{ 'Cache-Control' = 'no-cache' } -ErrorAction Stop
    } catch { $internalList = '' }

    if (-not $publicList -and -not $internalList) { return }

    # Already-registered marketplaces and already-installed plugins.
    $registeredRepos = @()
    $listing = Invoke-NativeOutput { claude plugin marketplace list }
    foreach ($line in $listing) {
        if ($line -match 'GitHub \(([^)]+)\)') { $registeredRepos += $matches[1] }
    }
    $installedPlugins = @()
            # Parse name@marketplace tokens rather than anchoring on the leading '❯'
            # glyph. Windows consoles routinely misdecode non-ASCII from `claude` (the
            # same mangling that shows '×' as '├ù' in transcripts), so a glyph-anchored
            # match silently finds nothing — every plugin then looks uninstalled and all
            # 43 are reinstalled on every run. Token matching is ASCII and survives
            # bullets, colour codes and format changes.
    # Capture regardless of exit code: a chatty-but-working `claude plugin list` must
    # not be read as "nothing is installed".
    $pluginListing = (Invoke-NativeCapture { claude plugin list }).Output
    foreach ($m in [regex]::Matches([string]$pluginListing, '[A-Za-z0-9._-]+@[A-Za-z0-9._-]+')) {
        $installedPlugins += $m.Value
    }

    $ghAuthed = (Has-Command gh) -and ((Invoke-NativeQuiet { gh auth status }) -eq 0)

    $added = @()
    $failed = @()

    $allEntries = @()
    $allEntries += Get-PluginListEntries $publicList
    $allEntries += Get-PluginListEntries $internalList

    $seenMarkets   = @{}
    $marketUsable  = @{}
    $seenPlugins   = @{}   # dedup guard across list files

    # Pass 1: ensure each referenced marketplace is registered.
    foreach ($entry in $allEntries) {
        $parts = $entry -split '@', 2
        if ($parts.Count -ne 2) { continue }
        $market = $parts[1]

        if ($seenMarkets.ContainsKey($market)) { continue }
        $seenMarkets[$market] = $true

        $repo = $PluginMarketplaceRepos[$market]
        if (-not $repo) {
            # Unknown marketplace in list file -- developer mistake.
            Write-Warn "Plugin list references unknown marketplace '$market' -- update `$PluginMarketplaceRepos"
            continue
        }

        if ($registeredRepos -contains $repo) {
            $marketUsable[$market] = $true
            continue
        }

        if ((Get-PluginMarketplaceKind $market) -eq 'csa') {
            if (-not $ghAuthed) { continue }
            if ((Invoke-NativeQuiet { gh api "repos/$repo" }) -ne 0) { continue }
        }

        $result = Add-CsaMarketplace $repo
        if ($result.ExitCode -eq 0) {
            $added += $repo
            $marketUsable[$market] = $true
        } else {
            $out = if ($result.Output) { $result.Output } else { '<no output>' }
            $failed += [pscustomobject]@{
                What   = "marketplace $repo"
                Output = $out
            }
            Write-Host "  ! marketplace $repo"
            Write-Host "      $out"
        }
    }

    if ($added.Count -gt 0) {
        Write-Success "Registered plugin marketplaces:"
        $added | ForEach-Object { Write-Host "  + $_" }
    }

    # Pass 2: collect plugins to install (in usable marketplace, not already
    # installed, deduped across list files).
    $pendingInstalls = @()
    foreach ($entry in $allEntries) {
        $parts = $entry -split '@', 2
        if ($parts.Count -ne 2) { continue }
        $name = $parts[0]
        $market = $parts[1]

        $key = "$name@$market"
        if ($seenPlugins.ContainsKey($key)) { continue }
        $seenPlugins[$key] = $true

        if (-not $marketUsable.ContainsKey($market)) { continue }
        if ($installedPlugins -contains $key) { continue }

        $pendingInstalls += $key
    }

    # Pass 3: announce, then install each pending plugin with per-item
    # progress so the user sees forward motion instead of a silent wait.
    if ($pendingInstalls.Count -gt 0) {
        Write-Info "Installing $($pendingInstalls.Count) plugin(s):"
        foreach ($plugin in $pendingInstalls) {
            $result = Invoke-NativeCapture { claude plugin install $plugin }
            if ($result.ExitCode -eq 0) {
                Write-Host "  + $plugin"
            } else {
                $out = if ($result.Output) { $result.Output } else { '<no output>' }
                $failed += [pscustomobject]@{
                    What   = "plugin $plugin"
                    Output = $out
                }
                Write-Host "  ! $plugin"
                Write-Host "      $out"
            }
        }
    }

    if ($failed.Count -gt 0) {
        Write-Warn "Plugin install finished with $($failed.Count) failure(s) (details above)."
    }
}

# ── The to-do ledger ────────────────────────────────────────────────
#
# What a person must do after an install, collected from every script that discovers one, and
# rendered ONCE at the very bottom.
#
# Measured before this existed, on a fresh Windows run: nine lines of "Next steps" that were
# not steps, ~140 lines of per-server output printed AFTER them, up to four separate "restart
# Claude Desktop" instructions, and three different formats for "now go sign in". The one thing
# a person needs - what do I do now - was the only thing not presented as a list, and it had
# scrolled off by the time the run ended.
#
# WHY A FILE. The nested setup scripts run as separate processes on POSIX (`bash -c "$script"`)
# and in a child scope on Windows, so a shared variable does not survive the trip. Both
# platforms have files. The path travels in CSA_TODO_FILE, so a script that finds the variable
# unset is running standalone and prints its own instruction exactly as it always did - nothing
# regresses for somebody running one setup script by hand.
#
# The format is one record per line, tab-separated, four fields:
#
#   <order>\t<title>\t<in-claude>\t<terminal>
#
# order     a small integer; the renderer sorts by it, so dependency order is a property of the
#           record rather than of who happened to write first. 10 restart, 20 sign-in, 30 needs
#           somebody else.
# title     the imperative line a person reads.
# in-claude what to say to Claude, or '-' if there is nothing to say.
# terminal  the command, or '-' if there is none.
#
# Tab-separated and single-line because the writers are bash and PowerShell and the reader is
# PowerShell; anything richer means a parser in three languages. Deduplicated on the whole
# record, which is what collapses four "restart Claude Desktop" into one - keyed on the item,
# not on who emitted it.
function Add-CsaTodo {
    param([int]$Order, [string]$Title, [string]$InClaude = '-', [string]$Terminal = '-')
    if (-not $env:CSA_TODO_FILE) { return $false }   # $false: caller prints its own line
    $line = ("{0}`t{1}`t{2}`t{3}" -f $Order, $Title, $InClaude, $Terminal)
    try {
        # UTF8 without a BOM, and appended: several processes write to this.
        $sw = New-Object System.IO.StreamWriter($env:CSA_TODO_FILE, $true,
                                                (New-Object System.Text.UTF8Encoding $false))
        try { $sw.WriteLine($line) } finally { $sw.Dispose() }
        return $true
    } catch {
        # Never fail the run over the to-do list. A person who cannot be told what to do next is
        # worse off than one whose installer died, but only slightly - and the install itself
        # succeeding matters more.
        Write-CsaLog ("could not append to the todo ledger: {0}" -f $_.Exception.Message) 'warn'
        return $false
    }
}

# The ledger lives for one run, and always the run's own: a path already in the environment is what
# an earlier run left in this window, because `irm ... | iex` leaves a script's functions and
# environment behind. Exported, so the nested setup scripts append to the same file.
function Open-CsaTodoLedger {
    # First, so that the finally can only ever remove this run's own file.
    Remove-Item env:CSA_TODO_FILE -ErrorAction SilentlyContinue
    # Combine, not Join-Path, which throws when the drive isn't there and would end the run.
    $env:CSA_TODO_FILE = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "csa-todo-$([guid]::NewGuid().ToString('N')).tsv")
}

# From the finally, so an aborted run leaves nothing for the next script in the window to add to.
function Close-CsaTodoLedger {
    if ($env:CSA_TODO_FILE) { Remove-Item -LiteralPath $env:CSA_TODO_FILE -Force -ErrorAction SilentlyContinue }
    Remove-Item env:CSA_TODO_FILE -ErrorAction SilentlyContinue
}

# Renders the ledger and removes it. Called last, after every nested script has had its say.
function Show-CsaTodoList {
    if (-not $env:CSA_TODO_FILE) { return }
    if (-not (Test-Path -LiteralPath $env:CSA_TODO_FILE)) { return }

    $records = @()
    foreach ($line in (Get-Content -LiteralPath $env:CSA_TODO_FILE -ErrorAction SilentlyContinue)) {
        if (-not $line.Trim()) { continue }
        $f = $line -split "`t"
        if ($f.Count -lt 4) { continue }
        # Seq makes the sort below deterministic without relying on stability - see there.
        $records += [pscustomobject]@{
            Order = [int]$f[0]; Title = $f[1]; InClaude = $f[2]; Terminal = $f[3]; Raw = $line
            Seq = $records.Count
        }
    }
    # Deduplicate WITHOUT sorting, then sort on (Order, Seq).
    #
    # Two wrong versions preceded this, both about sorting. `Sort-Object -Property Raw -Unique`
    # dedups in one step but sorts by the property it dedups on, so within a tier the list came
    # out alphabetically by record text. Replacing that with a hashtable and `Sort-Object
    # -Property Order` was still wrong, because **Sort-Object is NOT a stable sort on Windows
    # PowerShell 5.1** - `-Stable` is a 7-only switch. Measured: three sign-ins written
    # workspace, gmail, zendesk rendered in reverse, on the runtime that actually ships.
    #
    # So stability is constructed rather than assumed: Seq is the read position, and sorting on
    # (Order, Seq) is deterministic on both runtimes. Write order is worth keeping because it
    # is the order the person just watched the servers run in.
    $seen = @{}
    $records = @($records | Where-Object {
        if ($seen.ContainsKey($_.Raw)) { return $false }
        $seen[$_.Raw] = $true
        return $true
    } | Sort-Object -Property Order, Seq)
    Remove-Item -LiteralPath $env:CSA_TODO_FILE -Force -ErrorAction SilentlyContinue

    # Say nothing, above all not "nothing left to do": the file exists only once an item was being
    # written, so an empty one means that failed, and whoever wrote it printed the item instead.
    if ($records.Count -eq 0) { return }

    Write-Host ""
    Write-Host ("  What you need to do - {0} thing{1}" -f $records.Count,
                $(if ($records.Count -eq 1) { '' } else { 's' })) -ForegroundColor Cyan
    Write-Host "  ---------------------------------------------------------------"
    $n = 0
    foreach ($r in $records) {
        $n++
        Write-Host ("  {0}. {1}" -f $n, $r.Title)
        # "In Claude" leads. Three of the four servers ship an `authenticate` tool that delivers
        # the sign-in link in the conversation, and no setup script mentioned it - we printed the
        # CLI fallback as the only route, to an audience that is mostly not CLI people. The
        # command stays second because that path can be refused by the client, so it is a real
        # fallback rather than dead weight.
        if ($r.InClaude -ne '-') { Write-Host ("     In Claude, say:    {0}" -f $r.InClaude) -ForegroundColor Green }
        if ($r.Terminal -ne '-') { Write-Host ("     Or in a terminal:  {0}" -f $r.Terminal) }
        Write-Host ""
    }
    Write-Host "  Re-run this installer any time; it updates everything it installed."
    Write-Host ""
}

# ── Summary ─────────────────────────────────────────────────────────

# Is Claude Desktop here? winget first: it also sees the old Squirrel build. Then Windows itself,
# because the wrong "no" downloads an installer and raises a UAC prompt for an app that is already
# installed, and winget's query can fail (#268).
function Test-ClaudeDesktop {
    $out = Invoke-NativeOutput { winget list --id Anthropic.Claude --accept-source-agreements }
    if ($out -and ($out | Select-String 'Anthropic\.Claude(\s|$)')) { return $true }
    return [bool](Get-AppxPackage -Name 'Claude' -ErrorAction SilentlyContinue)
}

# True when the "Turn on the 1Password CLI integration" to-do should be shown. macOS's
# needs_1password_integration reads `system_auth_latest_signin` from ~/.config/op/config; on
# Windows that key never appears. Measured on op 2.40.0 with the MSIX 1Password 8.12.50.20
# (#229): after the integration was turned on and `op vault list` had signed in through it,
# ~\.config\op\config held only latest_signin (empty), device and accounts (null). What did
# change was the app's own setting, `developers.cliSharedLockState.enabled = true`, in
# %LOCALAPPDATA%\1Password\settings\settings.json - the real folder, not the MSIX package's.
#
# That file is 1Password's private format, so this reads it the way macOS reads op's config:
# without running `op` (a real command can raise a Windows Hello prompt) and saying something
# whenever it cannot tell. Only a literal JSON true hides the to-do; a missing file, unreadable
# JSON, a missing key or any other value shows it. If 1Password moves the setting, the to-do
# comes back, which is what this script did before it looked.
function Test-Needs1PasswordIntegration {
    if (-not (Has-Command op)) { return $false }
    if (-not $env:LOCALAPPDATA) { return $true }
    $settings = Join-Path $env:LOCALAPPDATA '1Password\settings\settings.json'
    try {
        $parsed = [System.IO.File]::ReadAllText($settings) | ConvertFrom-Json -ErrorAction Stop
    } catch {
        return $true
    }
    if ($null -eq $parsed) { return $true }
    $setting = $parsed.PSObject.Properties['developers.cliSharedLockState.enabled']
    if ($null -eq $setting) { return $true }
    return -not (($setting.Value -is [bool]) -and $setting.Value)
}

function Show-Summary {
    Write-Host ""
    Write-Success "Setup complete! Installed versions:"
    Write-Host ""

    if (Has-Command git) {
        $gitVer = Get-ToolVersion git '--version'
        Write-Host "  Git ............... $gitVer"
    }
    if (Has-Command gh) {
        $ghVer = Get-ToolVersion gh '--version'
        Write-Host "  GitHub CLI ........ $ghVer"
    }
    # Resolved, not probed - see the macOS side, where this was visible (#100). A bare `python`
    # here was wrong twice over: it is the one candidate Find-UsablePython refuses outright when
    # a Store alias is present, so the summary could name an interpreter the installer had
    # explicitly declined to use; and there was no pip row at all, leaving "is pip available for
    # the Python I am actually using" unanswerable on Windows while macOS answered it wrongly.
    #
    # Find-UsablePython is what Install-Python itself uses, so the summary reports the
    # interpreter the run acted on. Re-resolved rather than carried from Install-Python: the
    # summary describes the machine at the end, after any install and Refresh-Path.
    $summaryPy = Find-UsablePython
    if ($summaryPy) {
        Write-Host "  Python ............ $(Get-ToolVersion $summaryPy '--version') ($summaryPy)"
        $summaryPip = Get-ToolVersion $summaryPy @('-m', 'pip', '--version')
        if ($summaryPip) {
            Write-Host "  pip ............... $summaryPip"
        } else {
            # Deliberately NOT falling back to a bare `pip`. A pip belonging to another
            # interpreter is not a substitute, and an absent pip for the Python in use is
            # exactly what somebody debugging a package that "did not install" needs to see.
            Write-Host "  pip ............... not available for $summaryPy"
        }
    }
    if (Has-Command node) {
        $nodeVer = Get-ToolVersion node '--version'
        $npmVer  = Get-ToolVersion npm '--version'
        if (-not (Has-Command npm)) { $npmVer = 'not found' }
        Write-Host "  Node.js ........... $nodeVer"
        Write-Host "  npm ............... $npmVer"
    }
    if (Has-Command pandoc) {
        Write-Host "  pandoc ............ $(Get-ToolVersion pandoc '--version')"
    }
    if (Has-Command typst) {
        Write-Host "  typst ............. $(Get-ToolVersion typst '--version')"
    }
    $onePwGuiInstalled = Invoke-NativeOutput { winget list --exact --id AgileBits.1Password --accept-source-agreements }
    if ($onePwGuiInstalled -and ($onePwGuiInstalled | Select-String 'AgileBits.1Password')) {
        Write-Host "  1Password ......... installed"
    }
    if (Has-Command op) {
        $opVer = Get-ToolVersion op '--version'
        Write-Host "  1Password CLI ..... $opVer"
    }
    if (Test-ClaudeDesktop) {
        Write-Host "  Claude Desktop .... installed"
    }
    if (Test-ChatGptDesktop) {
        Write-Host "  ChatGPT Desktop ... installed"
    }
    if (Test-GeminiDesktop) {
        Write-Host "  Gemini Desktop .... installed"
    }
    if (Test-CopilotDesktop) {
        Write-Host "  Copilot Desktop ... installed"
    }
    if (Has-Command claude) {
        $claudeVer = Get-ToolVersion claude '--version'
        Write-Host "  Claude Code ....... $claudeVer"
    }
    if (Has-Command codex) {
        $codexVer = Get-ToolVersion codex '--version'
        Write-Host "  Codex CLI ......... $codexVer"
    }
    if (-not $script:AgyBlocked -and (Has-Command agy)) {
        $agyVer = Get-ToolVersion agy '--version'
        Write-Host "  Antigravity CLI ... $agyVer"
    }
    if (Has-Command gemini) {
        $geminiVer = Get-ToolVersion gemini '--version'
        Write-Host "  Gemini CLI ........ $geminiVer"
    }

    Write-Host ""
    # The real to-dos go into the ledger, which renders ONE ordered list at the very bottom -
    # after the nested setup scripts, which used to print ~140 lines between "Next steps" and
    # the end of the run. Order 40+ so the servers' own items (10 restart, 20 sign-in, 30 needs
    # somebody else) come first: those are what a person installed this for.
    if (Has-Command gh) {
        if ((Invoke-NativeQuiet { gh auth status }) -ne 0) {
            if (-not (Add-CsaTodo 40 'Sign in to GitHub' '-' 'gh auth login')) {
                Write-Warn 'Sign in to GitHub: gh auth login'
            }
        }
    }
    $summaryGitName  = Invoke-NativeOutput { git config --global user.name }
    $summaryGitEmail = Invoke-NativeOutput { git config --global user.email }
    if (-not $summaryGitName -or -not $summaryGitEmail) {
        $gitCommand = 'git config --global user.name "Your Name"   (then user.email)'
        if (-not (Add-CsaTodo 41 'Tell Git who you are' '-' $gitCommand)) {
            Write-Warn "Tell Git who you are: $gitCommand"
        }
    }
    if (Test-Needs1PasswordIntegration) {
        $opSteps = '1Password > Settings > Developer > "Integrate with 1Password CLI", then restart it'
        if (-not (Add-CsaTodo 42 'Turn on the 1Password CLI integration' '-' $opSteps)) {
            Write-Warn "Turn on the 1Password CLI integration: $opSteps"
        }
    }

    # Reference, not steps. macOS removed the equivalents and recorded why: three lines telling
    # people to run a command named after the tool are not next steps, and the npm-update
    # advice competed with the answer that actually matters - re-run this script. That line was
    # missing here entirely; the ledger prints it now.
    Write-Host ""
    Write-Info "Reference:"
    Write-Host "  claude plugin marketplace update   refresh the plugin marketplaces"
    Write-Host "  (auto-update per marketplace is opt-in -- toggle from /plugin in Claude Code)"
    Write-Host "  Claude Code updates itself; most other tools update with the update script: windows-update.ps1"
    Write-Host ""
    Write-Info "Learn Claude Code in your terminal:"
    Write-Host "  /powerup  -- interactive lessons with animated demos, one feature at a time"
    Write-Host "  /init     -- in a project directory, first ask Claude to read all the files,"
    Write-Host "               then type /init -- creates a CLAUDE.md tailored to your codebase"
    Write-Host ""

    if ($script:envUpdated) {
        Write-Warn "Open a new terminal window for CLAUDE_CODE_NO_FLICKER to take effect in future sessions."
        Write-Host ""
    }
}

# ── Main ────────────────────────────────────────────────────────────

# -- Conversation history (#203) --------------------------------------
# Claude Code and Gemini CLI delete old conversations after 30 days unless told otherwise.
# csa-history-retention.py, the same file on macOS and Windows, sets 90 days where nothing is set
# and reports what every client keeps. Someone's own shorter period is only raised if they say so.

# Runs the tool and returns one object per line it printed, or $null when it can't be run.
function Invoke-CsaHistoryTool {
    param([string[]]$ToolArgs)
    # uv and the tool both write UTF-8, and PowerShell would read it in the console's code page (cp437),
    # which garbles any letter outside ASCII in a path: Python's own, or the copy a failed write leaves.
    $encoding = [Console]::OutputEncoding
    try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }
    try {
        $python = $null
        if (Has-Command uv) {
            $found = Invoke-NativeCapture { uv python find ">=3.9" }
            if ($found.ExitCode -eq 0 -and $found.Output) { $python = ($found.Output -split "`r?`n")[-1].Trim() }
        }
        if (-not $python) {
            # A python.exe under WindowsApps may only open the Microsoft Store, so it is not tried.
            $python = Get-Command python -CommandType Application -All -ErrorAction SilentlyContinue |
                Where-Object { $_.Source -notlike '*\WindowsApps\*' } | Select-Object -First 1 -ExpandProperty Source
        }
        if (-not $python) { return $null }
        $file = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "csa-history-$([guid]::NewGuid().ToString('N')).py")
        try {
            Invoke-WebRequest -Uri "$CsaRawBase/csa-history-retention.py" -Headers @{ 'Cache-Control' = 'no-cache' } -OutFile $file -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
            $result = Invoke-NativeCapture { & $python -I $file @ToolArgs }
        } catch {
            return $null
        } finally {
            Remove-Item $file -Force -ErrorAction SilentlyContinue
        }
        $rows = @($result.Output -split "`r?`n" | ForEach-Object {
            $part = $_ -split "`t", 3
            if ($part.Count -eq 3) { [pscustomobject]@{ Kind = $part[0]; Client = $part[1]; Text = $part[2] } }
        })
        if ($rows.Count -eq 0 -and $result.ExitCode -ne 0) { return $null }
        return ,$rows
    } finally {
        try { [Console]::OutputEncoding = $encoding } catch { }
    }
}

function Show-CsaHistoryPreview {
    $rows = Invoke-CsaHistoryTool @('plan')      # not in @(...): the list would be nested in another
    if (-not $rows) { Write-Host "                       what each client does now couldn't be checked, or none is installed yet" }
    foreach ($row in $rows) {
        if ($row) { Write-Host "                       $($row.Client): $($row.Text)" }
    }
}

function Setup-HistoryRetention {
    Write-Info "Keeping AI conversation history for at least 90 days"
    $rows = Invoke-CsaHistoryTool @('apply')
    if ($null -eq $rows) {
        Write-Warn "Couldn't check how long conversations are kept (it needs Python and a download from GitHub)."
        return
    }
    foreach ($row in $rows) {
        switch ($row.Kind) {
            'done'    { Write-Success "$($row.Client) $($row.Text)" }
            'ok'      { Write-Host "  $($row.Client): $($row.Text)" }
            default   { Write-Warn "$($row.Client): $($row.Text)" }
        }
    }
    foreach ($row in @($rows | Where-Object { $_.Kind -eq 'short' })) {
        $name = if ($row.Client -eq 'Claude Code') { 'claude' } else { 'gemini' }
        # Not Confirm-Step: there Enter is a yes, and so is nobody being there. This was somebody's choice.
        if ($env:NONINTERACTIVE) {
            Write-Host "  Left as it is. Run this again in a terminal to be asked about raising it."
            continue
        }
        $question = "Raise $($row.Client) to 90 days? [y/N]"
        Write-CsaLog $question 'prompt'
        $reply = Read-Host $question
        Write-CsaLog "answered: '$reply'" 'prompt'
        if ($reply -match '^[Yy]') {
            $raised = Invoke-CsaHistoryTool @('apply', '--raise', $name)
            if ($null -ne $raised -and $raised.Count -gt 0 -and $raised[0].Kind -eq 'done') {
                Write-Success "$($raised[0].Client) $($raised[0].Text)"
            } else {
                Write-Warn "Not raised$(if ($null -ne $raised -and $raised.Count -gt 0) { ": $($raised[0].Text)" })"
            }
        } else {
            Write-Host "  Left as it is."
        }
    }
}

function Main {
    Write-Info "Cloud Security Alliance - Windows AI Tools Setup $ScriptVersion"

    Detect-NonInteractive
    Test-Preconditions
    Check-RunningTools
    Show-Preflight

    if (-not (Confirm-Step "Proceed with installation?")) {
        Abort "Aborted."
    }

    Write-Host ""
    Install-Git
    Set-LongPathSupport
    Install-GH
    Setup-GHAuth
    Setup-GitIdentity
    Install-Uv
    Install-Python
    Install-Node
    Install-DocToolchain
    Install-DocPythonDeps
    Install-1Password
    Install-1PasswordCLI
    Install-ClaudeDesktop
    Install-ChatGPT
    Install-GeminiDesktop
    Install-CopilotDesktop
    Install-Claude
    Install-Codex
    Install-Antigravity
    Install-Gemini
    Setup-ClaudeEnv
    Setup-HistoryRetention
    Setup-PluginMarketplaces
    Install-Plugins
    Register-CSAMcpServer
    Show-Summary
    # Runs before the to-do list, because this is where the servers discover theirs. Its own
    # banners still print here - gmail's two-directory explanation is a GRANT NOTICE, the
    # control that makes a broad default capability set a decision rather than a surprise, so
    # it stays where it is read. What moved out is the ACTION: the banner explains, the ledger
    # instructs.
    Invoke-CSAInternalSetup
    # Dead last. Nothing may print after this, or the list stops being the final thing on
    # screen - which was the original defect, with ~140 lines of server output between
    # "Next steps" and the end of the run.
    Show-CsaTodoList
}

try {
    Open-CsaTodoLedger
    Main
    $script:CsaCompleted = $true
} finally {
    Close-CsaTodoLedger
    Write-CsaStateSnapshot
    Write-CsaLogTail
    Show-CsaDebugHint
}
