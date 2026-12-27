# Cloud Security Alliance — Windows Work Tools Setup
#
# Core profile (everyone):
#   1. Git (via winget, includes Git Bash)
#   2. GitHub CLI (gh) + authentication
#   3. Node.js LTS (via winget)
#   4. 1Password
#   5. Slack
#   6. Zoom
#   7. Google Chrome
#   8. Microsoft Office (Microsoft 365 Apps for enterprise)
#
# Dev profile (core + these):
#   9. Visual Studio Code
#  10. AWS CLI
#  11. Wrangler (Cloudflare CLI, via npm)
#
# The app lists themselves are $CoreApps and $DevWingetApps below; this comment is a summary.
#
# Usage:
#   irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-work-tools.ps1 -Headers @{'Cache-Control'='no-cache'} | iex

$ErrorActionPreference = 'Stop'

$ScriptVersion = "2026-12-27T07:03Z"

# ── App sets ────────────────────────────────────────────────────────
# ONE list per profile, read by Select-Profile, Show-Preflight, Install-Core/Install-Dev,
# Show-Summary and the next-steps text. The core list used to be written out six times.
# Adding Office in #69 updated three of them and missed the rest - leaving the next steps
# telling people to install Office "from your Microsoft 365 portal" right after this script
# had installed it. A list every consumer reads cannot disagree with itself.
$CoreApps = @(
    @{ Label = "1Password";        Id = "AgileBits.1Password" },
    @{ Label = "Slack";            Id = "SlackTechnologies.Slack" },
    @{ Label = "Zoom";             Id = "Zoom.Zoom" },
    @{ Label = "Google Chrome";    Id = "Google.Chrome" },
    @{ Label = "Microsoft Office"; Id = "Microsoft.Office" }
)
# Wrangler is not here: it is an npm package, not a winget one, and is handled separately.
$DevWingetApps = @(
    @{ Label = "VS Code"; Id = "Microsoft.VisualStudioCode" },
    @{ Label = "AWS CLI"; Id = "Amazon.AWSCLI" }
)

# The labels of $Apps, comma-separated, for prose. $LastSep is the separator before the last
# label: ", " for the menu, ", and " for the next steps. macOS: csa_labels.
function Join-Labels {
    param([object[]]$Apps, [string]$LastSep = ', ')
    $labels = @($Apps | Where-Object { $_ } | ForEach-Object { $_.Label })
    if ($labels.Count -le 1) { return ($labels -join '') }
    return (($labels[0..($labels.Count - 2)] -join ', ') + $LastSep + $labels[-1])
}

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

$SCRIPT_LABEL = 'windows-work-tools.ps1'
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

function Test-WingetInstalled {
    param([string]$Id)
    $result = Invoke-NativeOutput { winget list --id $Id --accept-source-agreements }
    return ($result -and ($result | Select-String $Id))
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

# ── Profile selection ───────────────────────────────────────────────

$script:InstallDev = $false

function Select-Profile {
    if ($env:NONINTERACTIVE -eq '1') { return }

    Write-Host ""
    Write-Info "Select a profile:"
    Write-Host ""
    Write-Host "  1) Core - $(($CoreApps | ForEach-Object { $_.Label }) -join ', '), Git, GitHub CLI"
    Write-Host "  2) Core + Developer - adds $(($DevWingetApps | ForEach-Object { $_.Label }) -join ', '), Wrangler"
    Write-Host ""

    Write-CsaLog 'Profile [1/2]' 'prompt'
    $reply = Read-Host "Profile [1/2]"
    Write-CsaLog "answered: '$reply'" 'prompt'
    if ($reply -eq '2') {
        $script:InstallDev = $true
    }
}

# ── Preflight ───────────────────────────────────────────────────────

function Show-Preflight {
    Refresh-Path  # so the plan reads the PATH the run will (#238)
    Write-Host ""
    Write-Info "Installation plan:"
    Write-Host ""

    # The queries this plan makes pass --accept-source-agreements: without it winget stops to ask, unseen (#241).
    Write-Host "  winget ............ reading what is installed accepts the terms of winget's sources, if this PC hasn't yet"

    # Base layer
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
    if (Has-Command git) { $lpGit = git config --global --get core.longpaths 2>$null }
    if ($lpReg -eq 1 -and $lpGit -eq 'true') {
        Write-Host "  Long paths ........ enabled (git + registry)"
    } else {
        Write-Host "  Long paths ........ enable (git config + UAC prompt for registry)"
    }

    if (Has-Command gh) {
        $ghVer = Get-ToolVersion gh '--version'
        Write-Host "  GitHub CLI ........ installed ($ghVer)"
    } else {
        Write-Host "  GitHub CLI ........ install via winget"
    }

    if (Has-Command node) {
        $nodeVer = Get-ToolVersion node '--version'
        Write-Host "  Node.js ........... installed ($nodeVer)"
    } else {
        Write-Host "  Node.js ........... install via winget"
    }

    # Core apps
    Write-Host ""
    Write-Host "  -- Core --"

    foreach ($app in $CoreApps) {
        if (Test-WingetInstalled $app.Id) {
            Write-Host "  $($app.Label) .... installed"
        } else {
            Write-Host "  $($app.Label) .... install via winget"
        }
    }

    # Dev tools
    if ($script:InstallDev) {
        Write-Host ""
        Write-Host "  -- Developer --"

        # The command an app's version comes from, where it has one: the plan shows it, as
        # macOS's plan does for a formula (#229 item 8). The list holds a label and an Id only.
        $devCli = @{ "Amazon.AWSCLI" = "aws" }
        foreach ($app in $DevWingetApps) {
            if (Test-WingetInstalled $app.Id) {
                $cli = $devCli[$app.Id]
                $cliVer = $null
                if ($cli -and (Has-Command $cli)) { $cliVer = Get-ToolVersion $cli '--version' }
                if ($cliVer) {
                    Write-Host "  $($app.Label) .... installed ($cliVer)"
                } else {   # no command, or it printed no version: no empty "()"
                    Write-Host "  $($app.Label) .... installed"
                }
            } else {
                Write-Host "  $($app.Label) .... install via winget"
            }
        }

        $npmForecast = Get-NpmForecast
        if ($npmForecast -eq 'missing') {
            Write-Host "  Wrangler .......... skip: npm not found (install Node.js with npm, then run this script again)"
        } elseif ($npmForecast -eq 'unsure') {
            Write-Host "  Wrangler .......... npm not found: install via npm if updating Node.js restores it, otherwise skip"
        } elseif (Has-Command wrangler) {
            $wranglerVer = Get-ToolVersion wrangler '--version'
            Write-Host "  Wrangler .......... installed ($wranglerVer); update to latest via npm"
        } else {
            Write-Host "  Wrangler .......... install via npm"
        }
    }

    Write-Host ""
}

# ── Install helpers ────────────────────────────────────────────────

function Install-WingetPackage {
    param([string]$Label, [string]$Id)

    if (Test-WingetInstalled $Id) {
        Write-Info "Upgrading $Label"
        $null = Invoke-NativeShow { winget upgrade --id $Id --accept-package-agreements --accept-source-agreements }
        # winget upgrade returns non-zero if already up to date — that's fine
    } else {
        Write-Info "Installing $Label"
        $null = Invoke-NativeShow { winget install --id $Id --accept-package-agreements --accept-source-agreements }
        if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to install $Label" }
    }
    Refresh-Path
}

function Install-NpmPackage {
    param([string]$Label, [string]$Package, [string]$Bin)

    if (-not (Has-Command npm)) {
        Write-Warn "npm not found; skipping $Label. Install Node.js with npm, then run this script again"
        return
    }

    # `install -g <pkg>@latest`, never `update -g <pkg>` (#153): npm updates only what npm
    # installed, and on macOS the update failed with EACCES under Homebrew's node@24 on every
    # re-run. The install was already this function's fallback; now it is the only command.
    $npmTarget = "${Package}@latest"
    if (Has-Command $Bin) {
        Write-Info "Updating $Label"
        $null = Invoke-NativeNpm { npm install -g $npmTarget }
        if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to update $Label" }
    } else {
        Write-Info "Installing $Label"
        $null = Invoke-NativeNpm { npm install -g $npmTarget }
        if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to install $Label" }
    }
}

# ── Install steps ──────────────────────────────────────────────────

function Install-Git {
    if (Has-Command git) {
        $wingetGit = Invoke-NativeOutput { winget list --id Git.Git --accept-source-agreements }
        if ($wingetGit -and ($wingetGit | Select-String 'Git.Git')) {
            Write-Info "Upgrading Git via winget"
            $null = Invoke-NativeShow { winget upgrade --id Git.Git --accept-package-agreements --accept-source-agreements }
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

    # Verify the change landed (elevated child runs in its own process, so we
    # re-read the registry from the non-admin parent to confirm).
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

function Install-Core {
    Write-Info "Installing core apps"
    Write-Host ""

    foreach ($app in $CoreApps) { Install-WingetPackage $app.Label $app.Id }
}

function Install-Dev {
    Write-Host ""
    Write-Info "Installing developer tools"
    Write-Host ""

    foreach ($app in $DevWingetApps) { Install-WingetPackage $app.Label $app.Id }
    Install-NpmPackage "Wrangler" "wrangler" "wrangler"
}

# ── Post-install setup ─────────────────────────────────────────────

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

# ── Summary ─────────────────────────────────────────────────────────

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
    if (Has-Command node) {
        $nodeVer = Get-ToolVersion node '--version'
        $npmVer  = Get-ToolVersion npm '--version'
        if (-not (Has-Command npm)) { $npmVer = 'not found' }
        Write-Host "  Node.js ........... $nodeVer"
        Write-Host "  npm ............... $npmVer"
    }

    # Core apps
    foreach ($app in $CoreApps) {
        if (Test-WingetInstalled $app.Id) {
            Write-Host "  $($app.Label) .... installed"
        }
    }

    # Dev tools. Deliberately NOT driven by $DevWingetApps: this block reports the installed
    # VERSIONS of the CLIs (aws, wrangler), which the list cannot express, mirroring the macOS
    # summary. A dev app added to the list is still installed and previewed; it just will not
    # appear here until a version line is written for it.
    if ($script:InstallDev) {
        if (Test-WingetInstalled "Microsoft.VisualStudioCode") {
            Write-Host "  VS Code ........... installed"
        }
        if (Has-Command aws) {
            $awsVer = Get-ToolVersion aws '--version'
            Write-Host "  AWS CLI ........... $awsVer"
        }
        if (Has-Command wrangler) {
            $wranglerVer = Get-ToolVersion wrangler '--version'
            Write-Host "  Wrangler .......... $wranglerVer"
        }
    }

    Write-Host ""
    Write-Info "Next steps:"
    Write-Host "  - Sign in to $(Join-Labels $CoreApps ', and ')"
    if (Has-Command gh) {
        $authCheck = (Invoke-NativeCapture { gh auth status }).Output
        if ($LASTEXITCODE -ne 0) {
            Write-Host "  - Run 'gh auth login' to authenticate with GitHub"
        }
    }
    if (-not (Invoke-NativeOutput { git config --global user.name })) {
        Write-Host '  - Set your Git name: git config --global user.name "Your Name"'
    }
    if (-not (Invoke-NativeOutput { git config --global user.email })) {
        Write-Host '  - Set your Git email: git config --global user.email "you@example.com"'
    }
    if ($script:InstallDev) {
        if (Has-Command aws) {
            Write-Host "  - Run 'aws configure' to set up AWS credentials"
        }
    }
    Write-Host ""
    Write-Host "  To install AI tools (Claude Code, Codex, Gemini):"
    Write-Host "    irm https://raw.githubusercontent.com/CloudSecurityAlliance/DesktopSetup/HEAD/scripts/windows-ai-tools.ps1 -Headers @{'Cache-Control'='no-cache'} | iex"
    Write-Host ""
}

# ── Main ────────────────────────────────────────────────────────────

function Main {
    Write-Info "Cloud Security Alliance - Windows Work Tools Setup $ScriptVersion"

    Detect-NonInteractive
    Test-Preconditions
    Select-Profile
    Show-Preflight

    if (-not (Confirm-Step "Proceed with installation?")) {
        Abort "Aborted."
    }

    Write-Host ""
    Install-Git
    Set-LongPathSupport
    Install-GH
    Install-Node
    Install-Core

    if ($script:InstallDev) {
        Install-Dev
    }

    Setup-GHAuth
    Setup-GitIdentity
    Show-Summary
}

try {
    Main
    $script:CsaCompleted = $true
} finally {
    Write-CsaLogTail
    Show-CsaDebugHint
}
