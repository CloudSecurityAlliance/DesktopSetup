# Cloud Security Alliance — Windows Update Script
#
# Windows counterpart of macos-update.sh. Updates everything the two installers put on the
# machine:
#   1. winget packages (Git, Node.js, desktop apps, …) — everything winget manages
#   2. Global npm packages (Codex, Gemini, Wrangler)
#   3. pip itself and every outdated pip package
#   4. Claude Code — via `claude update`
#   5. Antigravity CLI — via `agy update`, then Google's signature is checked
#   6. CSA plugin marketplaces, default plugins, and the CSA MCP server
#   7. CSA-internal MCP servers, for accounts with CSA-Internal access
#
# Before updating, saves a snapshot of installed versions to:
#   %LOCALAPPDATA%\CSA-DesktopSetup\pre-update-<timestamp>.txt
#
# Usage:
#   irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-update.ps1 -Headers @{'Cache-Control'='no-cache'} | iex

$ErrorActionPreference = 'Stop'

$ScriptVersion = "2026-12-27T08:34Z"

# ── Snapshot location ───────────────────────────────────────

$LogDir        = Join-Path $env:LOCALAPPDATA 'CSA-DesktopSetup'
$SnapshotStamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$SnapshotFile  = Join-Path $LogDir "pre-update-$SnapshotStamp.txt"
$PipFreezeFile = Join-Path $LogDir "pre-update-$SnapshotStamp-pip-freeze.txt"

# ── CSA plugin marketplaces ─────────────────────────────────────────
# Registered in Setup-PluginMarketplaces regardless of whether
# Install-Plugins pulls anything from them. Keeps zero-plugin
# marketplaces browsable after this script runs.
#
# KEEP IN SYNC: This array is duplicated in
#   scripts/macos-ai-tools.sh      (installer, macOS)
#   scripts/macos-update.sh        (full updater, macOS)
#   scripts/macos-plugins.sh       (standalone plugins, macOS)
#   scripts/windows-ai-tools.ps1   (installer, Windows)
#   scripts/windows-plugins.ps1    (standalone plugins, Windows)
# All six files hard-code the same list. When adding or removing a
# marketplace, update every file and bump each file's SCRIPT_VERSION /
# $ScriptVersion — otherwise the scripts will drift.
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

# The interpreter the internal setup scripts install their servers on. Declared in all six
# entry scripts, and pinned equal by tests/test_python_pins.py; before that only the two
# *-ai-tools scripts declared it and -update / -plugins sent an empty value.
$CsaPythonPreferred = '3.14'

$CSA_MARKETPLACES = @(
    "CloudSecurityAlliance-Internal/Accounting-Plugins"
    "CloudSecurityAlliance-Internal/CINO-Plugins"
    "CloudSecurityAlliance-Internal/CSA-Plugins"
    "CloudSecurityAlliance-Internal/Research-Plugins"
    "CloudSecurityAlliance-Internal/Training-Plugins"
    "CloudSecurityAlliance/csa-plugins-official"
)

# Marketplace name -> GitHub repo. See macos-ai-tools.sh for full
# rationale.
#
# KEEP IN SYNC: duplicated as plugin_marketplace_repo in
#   scripts/macos-ai-tools.sh
#   scripts/macos-update.sh
#   scripts/macos-plugins.sh
# and as $PluginMarketplaceRepos in
#   scripts/windows-ai-tools.ps1
#   scripts/windows-plugins.ps1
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
# See scripts/macos-ai-tools.sh for full rationale. Keep these constants
# and the Register-CSAMcpServer function in sync across all six scripts.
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

$SCRIPT_LABEL = 'windows-update.ps1'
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

# Run a native command, swallow stdout+stderr, return its exit code.
# Shields against NativeCommandError promotion under
# $ErrorActionPreference='Stop'.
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

# Run a native command, shield against NativeCommandError, and return
# both the merged stdout+stderr output (as a trimmed string) and the
# exit code.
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

# ── Preconditions ───────────────────────────────────────────────────


# ── Plugin install ──────────────────────────────────────────────────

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

# ── CSA marketplace registration ────────────────────────────────────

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
# See scripts/windows-ai-tools.ps1 Register-CSAMcpServer for full rationale --
# silent unless we actually register, gh-probed CSA-Internal access gate,
# does not clobber existing OAuth sessions.
function Register-CSAMcpServer {
    if (-not (Has-Command claude)) { return }
    if (-not (Has-Command gh))     { return }
    if ((Invoke-NativeQuiet { gh auth status }) -ne 0) { return }

    $listing = Invoke-NativeOutput { claude mcp list }
    foreach ($line in $listing) {
        if ($line -match "^${CSA_MCP_NAME}[: ]") { return }
    }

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

# ── Preconditions ───────────────────────────────────────────────────

# Deliberately lighter than the installers'. An update run has work to do even when half the
# toolchain is absent - each Update-* below returns early when its tool is missing - so a
# missing winget or claude is not a reason to refuse to update npm. PER_SCRIPT sanctions the
# difference from the installer versions.
function Test-Preconditions {
    $osVersion = [System.Environment]::OSVersion.Version
    if ($osVersion.Major -lt 10) {
        Abort "This script requires Windows 10 or later."
    }

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Abort "Don't run this as Administrator. Run from a normal PowerShell prompt."
    }

    $policy = Get-ExecutionPolicy -Scope CurrentUser
    if ($policy -eq 'Restricted' -or $policy -eq 'AllSigned') {
        Abort "Execution policy is '$policy'. Fix with: Set-ExecutionPolicy RemoteSigned -Scope CurrentUser"
    }
}

# ── Snapshot ────────────────────────────────────────────────────────

# Written BEFORE anything is upgraded, because the whole value of it is answering "what did
# I have an hour ago" after an upgrade broke something. %LOCALAPPDATA% rather than $HOME:
# it is the Windows counterpart of ~/Library/Logs, and it is excluded from roaming profiles,
# so a 200-line version dump does not follow the user onto every machine they sign in to.
# Invoke-NativeOutput hands back a string ARRAY for multi-line output, and
# List[string].Add() coerces an array into one space-joined line. Measured: that turned a
# 50 KB `winget list` into a single line, and made the pip-freeze file unusable by the
# `pip install -r` command written at the top of it. Append element by element instead.
function Add-SnapshotLines {
    param($Target, $Value, [string]$Empty = '(none)')
    if (-not $Value) { $Target.Add($Empty); return }
    foreach ($line in @($Value)) { $Target.Add([string]$line) }
}

function Save-Snapshot {
    if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }

    Write-Info "Saving pre-update snapshot"

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("=== CSA DesktopSetup Pre-Update Snapshot ===")
    $lines.Add("Date: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
    $lines.Add("Windows: $([System.Environment]::OSVersion.Version)")
    $lines.Add("")

    $lines.Add("---- winget Packages ----")
    if (Has-Command winget) {
        Add-SnapshotLines $lines (Invoke-NativeOutput { winget list --accept-source-agreements })
    } else {
        $lines.Add("(winget not installed)")
    }
    $lines.Add("")

    $lines.Add("---- npm Global Packages ----")
    if (Has-Command npm) {
        Add-SnapshotLines $lines (Invoke-NativeOutput { npm list -g --depth=0 })
    } else {
        $lines.Add("(npm not installed)")
    }
    $lines.Add("")

    $lines.Add("---- pip Packages ----")
    if (Has-Command python) {
        $lines.Add("Python: $(Invoke-NativeOutput { python --version })")
        $lines.Add("")
        Add-SnapshotLines $lines (Invoke-NativeOutput { python -m pip list })
    } else {
        $lines.Add("(Python not available)")
    }
    $lines.Add("")

    # UTF8 without a BOM. Set-Content -Encoding utf8 writes a BOM under Windows PowerShell
    # 5.1 and none under 7 - the same divergence the Invoke-Native* wrappers exist for, and
    # the one that broke csa-google-workspace's OAuth login when a BOM reached a JSON file.
    [System.IO.File]::WriteAllLines($SnapshotFile, $lines, (New-Object System.Text.UTF8Encoding $false))

    # pip freeze separately, because it is the only one of these that can be fed straight
    # back in to restore a working set.
    if (Has-Command python) {
        $freeze = New-Object System.Collections.Generic.List[string]
        $freeze.Add("# CSA DesktopSetup pip snapshot - $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
        $freeze.Add("# Python: $(Invoke-NativeOutput { python --version })")
        $freeze.Add("# Restore with: python -m pip install -r $(Split-Path -Leaf $PipFreezeFile)")
        $freeze.Add("")
        Add-SnapshotLines $freeze (Invoke-NativeOutput { python -m pip freeze }) ''

        [System.IO.File]::WriteAllLines($PipFreezeFile, $freeze, (New-Object System.Text.UTF8Encoding $false))
    }

    Write-Success "Snapshot saved: $SnapshotFile"
}

# ── Updaters ────────────────────────────────────────────────────────

# ── Desktop apps that must be quit before winget replaces them ──────
#
# `winget upgrade --all` reaches the four desktop AI apps windows-ai-tools.ps1 installs, and
# replacing one while it runs fails or leaves it half-old: an MSIX update of a running Claude
# Desktop fails with 0x80073D02 (anthropics/claude-code#63397). All four update themselves, so
# winget usually has nothing newer and this never fires; it matters when an app's own updater
# has stalled, which is exactly when winget is the thing that fixes it.
#
# `brew upgrade` has no equivalent problem: without --greedy it skips casks that update
# themselves, which all four macOS casks do (see update_brew in macos-update.sh).
#
# Identified by image PATH, for the reason Get-RunningAiClients in windows-ai-tools.ps1 gives, and
# only in this user's session: Claude's Cowork service and Copilot's proxy run in session 0 as
# services, never exit when the app is quit, and would make a wait endless. Measured 2026-10-25
# (#161): ChatGPT ran from WindowsApps\OpenAI.Codex_*\app\ChatGPT.exe, Gemini 1.16.0 from
# <InstallLocation>\app-1.16.0\Gemini.exe, Copilot from Application\copilotapp.exe and
# Application\undocked_copilot\. Claude's MSIX path is still unmeasured. Only Claude's current
# build (the MSIX) is supported, so the old Squirrel build's folder is not looked for.
#
# Gemini installs per user wherever its installer chose, so its folder is read from its
# uninstall entry (Get-DesktopAppPatterns). Its `Paths` here are only the FALLBACK when that
# entry names no folder: a match on the file name alone. That is the one name match in this
# table, kept deliberately, because a false match costs a needless prompt while no match at all
# would let winget replace a Gemini that is open.
#
# `Ids` is every package winget may correlate the installed app with, because winget upgrades it
# through whichever one it picked, not the one it was installed from. Measured 2026-10-25,
# winget 1.29.380: the Store ChatGPT was listed and upgraded as the community `OpenAI.ChatGPT`,
# and a pin on `9PLM9XGG6VKS --source msstore` did not stop that upgrade, while a pin on
# `OpenAI.ChatGPT` did. Copilot from Edge Update was listed as `Microsoft.365Copilot`, never as
# `Microsoft.Copilot`. Asking about only one id would let `upgrade --all` replace an open app.
#
# `WindowOnly`: Copilot pre-launches at sign-in with --no-startup-window and stays resident, with
# no tray icon to quit it from. Measured 2026-10-25: ten copilotapp processes with no window
# before it was opened, a window once opened, and all ten still resident with no window after its
# X. So "open" is "has a window" - otherwise the wait asks for a quit nobody can do. Its update
# is Chromium-style (one folder per version beside the running one), built to land while it runs.
$DesktopApps = @(
    @{ Name = 'Claude Desktop';
       Ids = @(@{ Id = 'Anthropic.Claude'; Source = '' });
       Paths = @('*\WindowsApps\Claude_*') },
    @{ Name = 'ChatGPT Desktop';
       Ids = @(@{ Id = 'OpenAI.ChatGPT'; Source = '' }, @{ Id = '9PLM9XGG6VKS'; Source = 'msstore' });
       Paths = @('*\WindowsApps\OpenAI.Codex_*') },
    @{ Name = 'Gemini Desktop';
       Ids = @(@{ Id = 'Google.GeminiDesktop'; Source = '' });
       Paths = @('*\Gemini.exe') },
    @{ Name = 'Copilot Desktop'; WindowOnly = $true;
       Ids = @(@{ Id = 'Microsoft.Copilot'; Source = '' }, @{ Id = 'Microsoft.365Copilot'; Source = '' });
       Paths = @('*\Microsoft\Copilot\Application\*') }
)
$script:desktopAppsToClose = @()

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

# The path patterns that identify one app's processes. Fixed for every app but Gemini, whose
# folder comes from its uninstall entry: InstallLocation, else the folder of its DisplayIcon
# (an "exe,index" string). Escaped, because a folder name can hold wildcard characters.
function Get-DesktopAppPatterns {
    param($App)
    if ($App.Name -ne 'Gemini Desktop') { return @($App.Paths) }
    $entry = Get-GeminiDesktopEntry
    $dir = $null
    if ($entry -and $entry.InstallLocation) {
        $dir = [string]$entry.InstallLocation
    } elseif ($entry -and $entry.DisplayIcon) {
        # Cut at the last backslash rather than Split-Path, which rewrites `\` as `/` off
        # Windows and so could not be tested anywhere but the target.
        $exe = ((([string]$entry.DisplayIcon) -split ',')[0]).Trim().Trim('"')
        $cut = $exe.LastIndexOf('\')
        if ($cut -gt 0) { $dir = $exe.Substring(0, $cut) }
    }
    if ($dir) {
        return @(([System.Management.Automation.WildcardPattern]::Escape($dir.TrimEnd('\'))) + '\*')
    }
    return @($App.Paths)
}

function Get-RunningDesktopApps {
    $session = (Get-Process -Id $PID).SessionId
    $patterns = @{}
    foreach ($app in $DesktopApps) { $patterns[$app.Name] = @(Get-DesktopAppPatterns $app) }
    $running = @{}
    foreach ($proc in (Get-Process -ErrorAction SilentlyContinue)) {
        if ($proc.SessionId -ne $session) { continue }
        $path = ''
        try { $path = $proc.Path } catch { }
        if (-not $path) { continue }
        foreach ($app in $DesktopApps) {
            # [long], because the handle is an IntPtr: a struct, so even IntPtr.Zero is truthy
            # and `-not $proc.MainWindowHandle` would never skip anything.
            if ($app.WindowOnly -and [long]$proc.MainWindowHandle -eq 0) { continue }
            foreach ($pattern in $patterns[$app.Name]) {
                if ($path -like $pattern) { $running[$app.Name] = $true }
            }
        }
    }
    return @($DesktopApps | Where-Object { $running.ContainsKey($_.Name) })
}

# A winget pin keeps one package out of `winget upgrade --all`. Used to leave a running app
# alone when the person declines to quit it - or nobody is there to - rather than let winget
# replace it anyway. Returns 'added' (ours, to remove afterwards), 'existing' (the person's own
# pin, never touched) or 'failed'.
#
# Measured 2026-10-25, winget 1.29.380, non-elevated 5.1: `pin add` and `pin remove` exit 0, and
# a pinned package drops out of `winget upgrade`. `pin list --id X --exact` IGNORES its filter and
# prints every pin, which is why its output is searched for the id rather than trusted as is.
function Add-WingetHold {
    param($App)
    if ($App.Source) {
        $existing = Invoke-NativeOutput { winget pin list --id $App.Id --exact --source $App.Source --accept-source-agreements }
    } else {
        $existing = Invoke-NativeOutput { winget pin list --id $App.Id --exact --accept-source-agreements }
    }
    if ($existing -and ($existing | Select-String -SimpleMatch $App.Id)) { return 'existing' }
    if ($App.Source) {
        $code = Invoke-NativeQuiet { winget pin add --id $App.Id --exact --source $App.Source --accept-source-agreements }
    } else {
        $code = Invoke-NativeQuiet { winget pin add --id $App.Id --exact --accept-source-agreements }
    }
    if ($code -eq 0) { return 'added' }
    return 'failed'
}

function Remove-WingetHold {
    param($App)
    if ($App.Source) {
        $code = Invoke-NativeQuiet { winget pin remove --id $App.Id --exact --source $App.Source --accept-source-agreements }
    } else {
        $code = Invoke-NativeQuiet { winget pin remove --id $App.Id --exact --accept-source-agreements }
    }
    if ($code -ne 0) {
        Write-Warn "Could not remove the temporary winget pin on $($App.Name); remove it with: winget pin remove --id $($App.Id)"
    }
}

function Test-DesktopAppRunning {
    param([string]$Name)
    return [bool](@(Get-RunningDesktopApps) | Where-Object { $_.Name -eq $Name })
}

function Test-WingetUpgradePending {
    param([string]$Id, [string]$Source)
    if ($Source) {
        $out = Invoke-NativeOutput { winget list --exact --id $Id --source $Source --upgrade-available --accept-source-agreements }
    } else {
        $out = Invoke-NativeOutput { winget list --exact --id $Id --upgrade-available --accept-source-agreements }
    }
    return [bool]($out -and ($out | Select-String -SimpleMatch $Id))
}

# Running AND about to be replaced. Asked of winget only for the apps that are running, so a run
# with every app closed costs no extra winget calls. Each result names the ONE package winget will
# upgrade it through (Name, Id, Source), because that is the id a hold has to pin. winget
# correlates an app with one package, so the first pending id is the one.
function Get-DesktopAppsAwaitingClose {
    $due = @()
    foreach ($app in @(Get-RunningDesktopApps)) {
        foreach ($pkg in $app.Ids) {
            if (Test-WingetUpgradePending $pkg.Id $pkg.Source) {
                $due += @{ Name = $app.Name; Id = $pkg.Id; Source = $pkg.Source }
                break
            }
        }
    }
    return $due
}

# Wait for the person to quit an app fully. $true once it has exited (or was never running),
# $false when it is still running - and then Update-Winget holds it back from `upgrade --all`,
# so "leaving it as it is" is true rather than a hope.
#
# Never closes the app for them: it may hold unsaved work, and only they know. With nobody at
# the keyboard (NONINTERACTIVE) it does not wait at all, or a headless run would hang forever.
# Interactively it polls, and every minute asks whether to keep waiting, so an app that will
# not exit cannot trap the run either.
function Wait-ForAppExit {
    param([string]$Name)
    if (-not (Test-DesktopAppRunning $Name)) { return $true }

    if ($env:NONINTERACTIVE -eq '1') {
        Write-Warn "$Name is running, and nobody is here to quit it - leaving it as it is."
        return $false
    }

    # Copilot (WindowOnly) has no tray icon, and closing its window is all "open" means for it.
    $app = @($DesktopApps | Where-Object { $_.Name -eq $Name }) | Select-Object -First 1
    if ($app -and $app.WindowOnly) {
        Write-Warn "$Name is open. Close its window so it can be updated -"
        Write-Host "   it keeps running in the background without one, which is fine."
    } else {
        Write-Warn "$Name is running. Quit it fully so it can be updated:"
        Write-Host "   right-click its icon in the system tray (by the clock) and choose Quit -"
        Write-Host "   closing its window is not enough, it keeps running there."
    }
    Write-Host "   Waiting for it to exit..."
    # Logged, because this blocks on a person: "waiting for you" and "hung" must not look the
    # same in a debug log (#96).
    Write-CsaLog "waiting for $Name to exit" 'prompt'
    $waited = 0
    while (Test-DesktopAppRunning $Name) {
        if ($waited -ge 60) {
            if (-not (Confirm-Step "$Name is still running. Keep waiting?")) {
                # Asked again, not assumed: they may have quit it while the question was on screen.
                if (Test-DesktopAppRunning $Name) { return $false }
                break
            }
            $waited = 0
        }
        Start-Sleep -Seconds 2
        $waited += 2
    }
    Write-Success "$Name has exited"
    return $true
}

# `winget upgrade --all` is the counterpart of `brew upgrade`: everything the package manager
# manages, not just what CSA installed. Same scope, same reasoning - a user running "update
# everything" means everything, and a curated list would silently leave the rest to rot.
function Update-Winget {
    if (-not (Has-Command winget)) { return }

    Write-Info "Refreshing winget sources"
    $null = Invoke-NativeShow { winget source update }

    # Asked again now that the sources are fresh: Show-Preflight named what it could see before
    # the refresh, and the refresh can reveal an update it could not.
    $held = @()
    foreach ($app in @(Get-DesktopAppsAwaitingClose)) {
        if (Wait-ForAppExit $app.Name) { continue }
        # Still running, by the person's choice or because nobody is here. Leave it as it is - the
        # promise Wait-ForAppExit just printed - by keeping it out of `upgrade --all` for this run.
        switch (Add-WingetHold $app) {
            'added'    { $held += $app; Write-Warn "  $($app.Name) is held back for this run; it updates itself, so nothing is lost." }
            'existing' { Write-Warn "  $($app.Name) is already pinned in winget, so this run leaves it alone." }
            default    { Write-Warn "  Could not hold $($app.Name) back; winget may try to replace it while it runs." }
        }
    }

    try {
        Write-Info "Upgrading winget packages"
        $null = Invoke-NativeShow { winget upgrade --all --accept-package-agreements --accept-source-agreements }
        # winget exits non-zero when there was simply nothing to upgrade, so a non-zero here is
        # not news. Real failures are visible in the output above, and in the log under CSA_DEBUG.
    } finally {
        # Only the pins this run added. A pin the person set themselves is theirs.
        foreach ($app in $held) { Remove-WingetHold $app }
    }
}

# npm and corepack are left alone only when they are the Node.js installer's own copies (#153),
# the ownership rule macos-update.sh follows for Homebrew's node@24. Those live beside node.exe
# (Program Files\nodejs), and winget upgrades them with Node. Measured on Windows (#184,
# 2026-12-24, npm 10.9.3): `npm outdated -g` lists only what is under `npm prefix -g`
# (%APPDATA%\npm), and npm.cmd runs %APPDATA%\npm\node_modules\npm when that exists. So an npm
# listed there, after someone ran `npm install -g npm`, is the copy that runs, and skipping it
# would freeze it. With no location, or no node.exe to compare with, it is left alone, as before.
function Test-NpmNodeOwned {
    param([string]$Name, [string]$Location, [string]$NodeDir)
    if ($Name -ne 'npm' -and $Name -ne 'corepack') { return $false }
    if (-not $Location -or -not $NodeDir) { return $true }
    $root = $NodeDir.TrimEnd('\', '/') + '\'
    return $Location.Replace('/', '\').StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)
}

# The folder holding the node.exe on PATH, or '' when there is none.
function Get-NodeDir {
    $node = Get-Command node -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $node) { return '' }
    return (Split-Path -Parent $node.Source)
}

# True when npm's global folder does not exist yet: a person who never installed a global
# package. Measured on Windows (#184, npm 10.9.3): `npm outdated -g` then prints an ENOENT error
# object and exits -4058, while an empty folder gives {} and exit 0. That is nothing to update,
# not a failure, and must not warn on every run.
function Test-NpmNoGlobalDir {
    $prefix = Invoke-NativeOutput { npm prefix -g }
    $prefix = "$(@($prefix) | Select-Object -First 1)".Trim()
    return [bool]($prefix -and -not (Test-Path -LiteralPath $prefix))
}

# `npm outdated -g --json`, read: Ok, and Packages (Name, Current, Latest). JSON rather than the
# --parseable that macOS reads, because --parseable's first field is a path and a Windows path
# has a colon in it. npm exits 1 both when something IS outdated and when it failed, so the exit
# code decides nothing. Measured on npm 11.20: a failure prints {"error": {"code": ...}} on
# stdout, and "all current" prints {}. So Ok is false for an error object or for output that is
# not JSON at all - never read as "all current". The JSON is cut out between the first { and the
# last } because Invoke-NativeCapture merges stderr into the same text.
function ConvertFrom-NpmOutdatedJson {
    param([string]$Text)
    $failed = [pscustomobject]@{ Ok = $false; Packages = @() }
    if (-not $Text) { return $failed }
    $start = $Text.IndexOf('{')
    $end = $Text.LastIndexOf('}')
    if ($start -lt 0 -or $end -lt $start) { return $failed }
    try { $parsed = ConvertFrom-Json -InputObject $Text.Substring($start, $end - $start + 1) }
    catch { return $failed }
    if ($null -eq $parsed) { return $failed }
    $packages = @()
    foreach ($prop in $parsed.PSObject.Properties) {
        $entry = $prop.Value
        if ($null -eq $entry) { continue }
        $latest = "$($entry.latest)"
        if ($prop.Name -eq 'error' -and $null -ne $entry.code -and -not $latest) { return $failed }
        if (-not $latest) { continue }
        $packages += [pscustomobject]@{ Name = $prop.Name; Current = "$($entry.current)"; Latest = $latest
                                        Location = "$($entry.location)" }
    }
    return [pscustomobject]@{ Ok = $true; Packages = $packages }
}

function Get-NpmGlobalOutdated {
    $result = Invoke-NativeCapture { npm outdated -g --json }
    return (ConvertFrom-NpmOutdatedJson $result.Output)
}

# A package `npm link` (or `npm install -g <folder>`) put in the global tree: a link to someone's
# working copy, which `npm outdated -g` lists and `npm install -g <pkg>@latest` would replace with
# the registry copy (both measured on npm 11.20, macOS; `npm update -g` left the link alone). On
# Windows npm makes that link a junction; either kind is a reparse point.
function Test-NpmLinked {
    param([string]$Path)
    if (-not $Path) { return $false }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $false }
    return [bool]($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

function Update-Npm {
    if (-not (Has-Command npm)) { return }

    $outdated = Get-NpmGlobalOutdated
    if (-not $outdated.Ok) {
        if (Test-NpmNoGlobalDir) {
            Write-Info "No global npm packages to update"
            return
        }
        Write-Warn "Could not list outdated global npm packages (npm outdated failed); skipping"
        return
    }
    $nodeDir = Get-NodeDir
    $npmTargets = @()
    foreach ($pkg in $outdated.Packages) {
        if (Test-NpmNodeOwned -Name $pkg.Name -Location $pkg.Location -NodeDir $nodeDir) { continue }
        if (Test-NpmLinked $pkg.Location) {
            Write-Info "  Not updating $($pkg.Name): it is linked from a local folder (npm link)"
            continue
        }
        $npmTargets += "$($pkg.Name)@latest"
    }
    if ($npmTargets.Count -eq 0) {
        Write-Info "Global npm packages already current"
        return
    }

    Write-Info "Updating global npm packages: $($npmTargets -join ' ')"
    # $LASTEXITCODE, not the return value: Invoke-NativeNpm returns npm's output lines AND the
    # code, so `$code -ne 0` on that array was true whenever npm printed anything, and the old
    # `npm update -g` here warned that it failed after every run that worked.
    $null = Invoke-NativeNpm { npm install -g $npmTargets }
    if ($LASTEXITCODE -ne 0) { Write-Warn "npm install -g failed; continuing" }
}

# No venv here, unlike macOS. macos-ai-tools.sh puts the document-pipeline deps in
# ~/.default_venv because brew's python3 is PEP 668 externally-managed; the winget Python is
# not, so windows-ai-tools.ps1 installs them straight into it and there is no second
# environment to refresh.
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

function Update-Python {
    if (-not (Has-Command python)) { return }

    Write-Info "Updating pip itself"
    $null = Invoke-NativeShow { python -m pip install --upgrade pip }
    if ($LASTEXITCODE -ne 0) { Write-Warn "pip upgrade failed; continuing" }

    Write-Info "Updating pip packages"
    $outdated = Invoke-NativeOutput { python -m pip list --outdated --format=json }

    # No early return when nothing is outdated: a pymupdf 2.x that is the latest release is not
    # outdated, and still has to be replaced below.
    $names = @()
    if ($outdated) {
        try {
            $parsed = $outdated | ConvertFrom-Json
            if ($parsed) { $names = @($parsed | ForEach-Object { $_.name }) }
        } catch {
            Write-Warn "could not read the outdated-package list; skipping pip package upgrades"
        }
    }

    # pymupdf is held below 2 (see $CsaDocPyDeps): `pip list --outdated` reports 1.x against 2.x
    # on every run, and upgrading it brought 2.x, with onnxruntime, into the Python
    # windows-ai-tools.ps1 had just pinned. It is upgraded within the pin instead, and a 2.x
    # already there is replaced. Every other upgrade runs under the same pin as a pip constraint,
    # so something that depends on pymupdf can't bring 2.x back either.
    $have = Get-CsaPipPackages 'python'
    $pymupdfOutdated = @($names | Where-Object { (("$_" -replace '[-_.]+', '-').ToLowerInvariant()) -eq 'pymupdf' }).Count -gt 0
    $names = @($names | Where-Object { (("$_" -replace '[-_.]+', '-').ToLowerInvariant()) -ne 'pymupdf' })
    $pymupdfTwo = $have.ContainsKey('pymupdf') -and (Get-CsaMajorVersion $have['pymupdf']) -ge 2
    if ($pymupdfTwo -or $pymupdfOutdated) {
        if ($pymupdfTwo) {
            Write-Info "  Replacing pymupdf $($have['pymupdf']) with 1.x: pymupdf 2 requires onnxruntime, which sends Microsoft telemetry by default"
        } else {
            Write-Info "  Upgrading pymupdf within 1.x: 2.x requires onnxruntime"
        }
        $null = Invoke-NativeQuiet { python -m pip install --upgrade 'pymupdf>=1.24.3,<2' }
        if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to upgrade pymupdf within 1.x; continuing" }
    }

    if ($names.Count -eq 0 -and -not ($pymupdfTwo -or $pymupdfOutdated)) {
        Write-Host "  All pip packages are up to date"
    }
    if ($names.Count -gt 0) {
        # Passed as -c, never through PIP_CONSTRAINT: setting that replaced any constraints the
        # person had set there themselves, and pip splits it on spaces, so a temp folder under
        # "C:\Users\Jane Doe" broke it. pip applies -c on top of PIP_CONSTRAINT (measured, pip
        # 25.3: a -c and a PIP_CONSTRAINT that contradict each other conflict).
        $constraint = $null
        try {
            $constraint = [System.IO.Path]::GetTempFileName()
            [System.IO.File]::WriteAllLines($constraint, [string[]]@($CsaDocPyDeps | Where-Object { $_ -match '[<>=!~]' }))
        } catch {
            Write-Warn "Could not create a pip constraints file; upgrading without one"
            $constraint = $null
        }
        try {
            foreach ($pkg in $names) {
                Write-Info "  Upgrading $pkg"
                if ($constraint) {
                    $null = Invoke-NativeQuiet { python -m pip install --upgrade -c $constraint $pkg }
                } else {
                    $null = Invoke-NativeQuiet { python -m pip install --upgrade $pkg }
                }
                if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to upgrade $pkg; continuing" }
            }
        } finally {
            if ($constraint) { Remove-Item -LiteralPath $constraint -ErrorAction SilentlyContinue }
        }
    }

    Show-CsaPymupdfLeftovers 'python' (Get-CsaPipPackages 'python')
}

function Update-ClaudeCode {
    if (-not (Has-Command claude)) { return }

    Write-Info "Updating Claude Code"
    $null = Invoke-NativeShow { claude update }
    if ($LASTEXITCODE -ne 0) { Write-Warn "claude update failed; continuing" }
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

function Update-Antigravity {
    $agy = "$env:LOCALAPPDATA\agy\bin\agy.exe"
    if (-not (Test-Path -LiteralPath $agy)) { return }

    Write-Info "Updating Antigravity CLI"
    if (-not (Test-AgyOrSetAside $agy)) { return }
    $null = Invoke-NativeShow { & $agy update }
    if ($LASTEXITCODE -ne 0) { Write-Warn "agy update failed; continuing" }
    $null = Test-AgyOrSetAside $agy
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
    Write-Host ""
    Write-Info "Update plan:"
    Write-Host ""

    if (Has-Command winget) {
        Write-Host "  winget packages    : upgrade all"
        # The queries this plan makes pass --accept-source-agreements: without it winget stops to ask, unseen (#241).
        Write-Host "                       reading what is installed accepts the terms of winget's sources, if this PC hasn't yet"
        # Named here, before the person agrees: the run will stop and ask them to quit these.
        $script:desktopAppsToClose = @(Get-DesktopAppsAwaitingClose)
        foreach ($app in $script:desktopAppsToClose) {
            Write-Host "                       $($app.Name) is running and has an update - you will be asked to quit it first"
        }
    } else {
        Write-Host "  winget packages    : skipped (winget not installed)"
    }
    if (Has-Command npm)    { Write-Host "  npm globals        : npm install -g <package>@latest for each outdated package, except the Node installer's own npm and corepack (winget upgrades them with Node) and npm-linked folders" }
    else                    { Write-Host "  npm globals        : skipped (npm not installed)" }
    if (Has-Command python) { Write-Host "  pip packages       : upgrade pip, then every outdated package (pymupdf held below 2)" }
    else                    { Write-Host "  pip packages       : skipped (Python not installed)" }
    if (Has-Command claude) { Write-Host "  Claude Code        : claude update" }
    else                    { Write-Host "  Claude Code        : skipped (claude not installed)" }
    # Only the copy Google's install script makes; winget keeps its own.
    if (Test-Path -LiteralPath "$env:LOCALAPPDATA\agy\bin\agy.exe") { Write-Host "  Antigravity CLI    : agy update, then check Google's signature" }
    else                    { Write-Host "  Antigravity CLI    : skipped (not installed)" }

    Write-Host "  Conversation history: kept for at least 90 days: set where nothing is set; a shorter period of your own is only raised if you say yes"
    Show-CsaHistoryPreview
    # Only with Claude Code, as macos-update.sh shows them (#229 item 2): Install-Plugins and
    # Register-CSAMcpServer return at once without it, so a plan that named them promised a step
    # the run never takes.
    if (Has-Command claude) {
        Write-Host "  Plugin marketplaces: refresh registered, add accessible CSA repos"
        Show-PluginsPreview
        Write-Host "  CSA MCP server     : register $CSA_MCP_NAME if your GitHub account has CSA-Internal access"
        Write-Host "                       sign in with a free CSA account - https://cloudsecurityalliance.org/ (click 'Sign in or Sign Up')"
    }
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
    Write-Host "  Snapshot           : $SnapshotFile"
    Write-Host ""
}

# ── Summary ─────────────────────────────────────────────────────────

function Show-Summary {
    Write-Host ""
    Write-Success "Update complete!"
    Write-Host ""

    Write-Info "Current versions:"
    Write-Host ""

    $probes = @(
        @{ Label = "Node.js ..........."; Cmd = 'node';   Call = { node --version } },
        @{ Label = "npm ..............."; Cmd = 'npm';    Call = { npm --version } },
        @{ Label = "Git ..............."; Cmd = 'git';    Call = { git --version } },
        @{ Label = "Python ............"; Cmd = 'python'; Call = { python --version } },
        @{ Label = "pip ..............."; Cmd = 'python'; Call = { python -m pip --version } },
        @{ Label = "Claude Code ......."; Cmd = 'claude'; Call = { claude --version } },
        @{ Label = "Codex CLI ........."; Cmd = 'codex';  Call = { codex --version } },
        @{ Label = "Antigravity CLI ..."; Cmd = 'agy';    Call = { agy --version } },
        @{ Label = "Gemini CLI ........"; Cmd = 'gemini'; Call = { gemini --version } }
    )
    foreach ($p in $probes) {
        if (-not (Has-Command $p.Cmd) -or ($p.Cmd -eq 'agy' -and $script:AgyBlocked)) { continue }
        $v = Invoke-NativeOutput $p.Call
        if ($v) { Write-Host "  $($p.Label) $(($v -split "`n")[0].Trim())" }
    }

    Write-Host ""
    Write-Info "Snapshot files (for rollback):"
    Write-Host "  $SnapshotFile"
    if (Test-Path $PipFreezeFile) { Write-Host "  $PipFreezeFile" }
    Write-Host ""
    Write-Host "  Rollback examples:"
    Write-Host "    winget install --id <package> --version <version>"
    Write-Host "    npm install -g <package>@<version>"
    if (Test-Path $PipFreezeFile) { Write-Host "    python -m pip install -r $PipFreezeFile" }
    Write-Host ""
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
    Write-Info "Cloud Security Alliance - Windows Update $ScriptVersion"

    Detect-NonInteractive
    Test-Preconditions
    Save-Snapshot
    Show-Preflight

    if (-not (Confirm-Step "Proceed with updates?")) {
        Abort "Aborted."
    }

    Write-Host ""
    Update-Winget
    Update-Npm
    Update-Python
    Update-ClaudeCode
    Update-Antigravity
    Setup-HistoryRetention
    Setup-PluginMarketplaces
    Install-Plugins
    Register-CSAMcpServer

    # Guarded, unlike the plugin-only script: that one aborts in Test-Preconditions when
    # claude is missing, this one does not, so the command has to check for itself.
    if (Has-Command claude) {
        Write-Info "Refreshing plugin marketplaces"
        $result = Invoke-NativeCapture { claude plugin marketplace update }
        if ($result.ExitCode -ne 0) {
            Write-Warn "marketplace update failed; continuing"
            if ($result.Output) { Write-Host "      $($result.Output)" }
        }
    }

    Show-Summary
    # Runs LAST, after the summary, so the internal setup's own output - including the
    # "you still need to log in" banner - is the final thing on screen instead of being
    # buried under a wall of install output the user has stopped reading.
    Invoke-CSAInternalSetup
}

try {
    # This script shows no to-do list. A path here is what windows-ai-tools.ps1 left in this
    # window, and an item added to it would never be seen; without it, each one is a warning.
    Remove-Item env:CSA_TODO_FILE -ErrorAction SilentlyContinue
    Main
    $script:CsaCompleted = $true
} finally {
    Write-CsaLogTail
    Show-CsaDebugHint
}
