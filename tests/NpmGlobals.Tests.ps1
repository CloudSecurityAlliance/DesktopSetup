# Pester tests for #153 on Windows: npm updates only what npm installed. The installers run
# `npm install -g <pkg>@latest` and never `npm update -g <pkg>`; windows-update.ps1's Update-Npm
# lists the outdated globals, drops the Node installer's own npm and corepack and npm-linked
# junctions, and installs the rest @latest. The macOS half, and the measured cause, are in
# tests/test_homebrew_owns_npm.py.
#
# What this proves, and what it does not. It locks down the DECISIONS: what is installed, what
# is never touched, that `npm outdated -g --json` is read as measured (packages, `{}`, and the
# `{"error": ...}` object a failure prints on stdout), that a failure is never reported as
# "already current", and that a missing global folder is not a failure. The shapes were measured
# on npm 11.20 (macOS) and npm 10.9.3 (Windows, #184, 2026-12-24). A green run here is still not
# a Windows run of the updater.
#
# npm is a PowerShell function defined for the duration, which takes precedence over npm.cmd, so
# a runner's real npm is never called. Functions are loaded out of the shipping scripts through
# PowerShell's own parser, never copied, as in DesktopApps.Tests.ps1.

BeforeAll {
    # The text of every function reachable from $Roots - the closure DesktopApps.Tests.ps1 uses.
    function script:Get-FunctionClosure {
        param([string]$Path, [string[]]$Roots)
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors)
        if ($errors) { throw "cannot parse ${Path}: $($errors.Count) error(s)" }
        $definitions = $ast.FindAll(
            { $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
        $byName = @{}
        foreach ($definition in $definitions) { $byName[$definition.Name] = $definition }
        $needed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $queue = New-Object System.Collections.Queue
        foreach ($r in $Roots) {
            if (-not $byName.ContainsKey($r)) { throw "$Path does not define $r" }
            $queue.Enqueue($r)
        }
        while ($queue.Count -gt 0) {
            $name = [string]$queue.Dequeue()
            if (-not $needed.Add($name)) { continue }
            $calls = $byName[$name].Body.FindAll(
                { $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)
            foreach ($call in $calls) {
                $called = $call.GetCommandName()
                if ($called -and $byName.ContainsKey($called) -and -not $needed.Contains($called)) {
                    $queue.Enqueue($called)
                }
            }
        }
        $texts = @()
        foreach ($definition in $definitions) {
            if ($needed.Contains($definition.Name)) { $texts += $definition.Extent.Text }
        }
        return $texts
    }

    # The stand-in for npm. Records each call as one line of flattened arguments (an array
    # variable reaches a native command as separate arguments, but a function sees it as one),
    # answers `outdated` from $global:NpmOutdatedText, and sets $LASTEXITCODE as npm would.
    $script:SavedNpm = ${function:npm}   # a wrapper the session already had, put back at the end
    function global:npm {
        $flat = @()
        foreach ($a in $args) { foreach ($x in @($a)) { $flat += "$x" } }
        $global:NpmCalls += ($flat -join ' ')
        if ($flat[0] -eq 'outdated') {
            if ($global:NpmOutdatedText) { Write-Output $global:NpmOutdatedText }
            $global:LASTEXITCODE = $global:NpmOutdatedExit
            return
        }
        if ($flat[0] -eq 'prefix') { Write-Output $global:NpmPrefix; $global:LASTEXITCODE = 0; return }
        # What a real install or update prints. It matters: a caller that treats
        # Invoke-NativeNpm's return value as the exit code sees these lines too.
        if ($flat[0] -eq 'install' -or $flat[0] -eq 'update') { Write-Output 'changed 2 packages in 3s' }
        if ($flat[0] -eq 'install') { $global:LASTEXITCODE = $global:NpmInstallExit; return }
        $global:LASTEXITCODE = 0
    }

    function script:Reset-FakeNpm {
        # -Prefix is what `npm prefix -g` answers: by default a folder that exists.
        param([string]$Outdated = '{}', [int]$OutdatedExit = 0, [int]$InstallExit = 0,
              [string]$Prefix = $PSScriptRoot)
        $global:NpmCalls = @()
        $global:NpmOutdatedText = $Outdated
        $global:NpmOutdatedExit = $OutdatedExit
        $global:NpmInstallExit = $InstallExit
        $global:NpmPrefix = $Prefix
    }

    # Where the Node.js installer puts node.exe, npm and corepack.
    $script:NodeDir = 'C:\Program Files\nodejs'

    # `npm outdated -g --json`, in the shape npm 11.20 printed it (measured 2026-11-11 against a
    # throwaway prefix on macOS; the versions and paths here are illustrative): npm and corepack
    # outdated beside two real globals, one scoped.
    $script:Mixed = @'
{
  "npm": { "current": "11.6.2", "wanted": "11.6.4", "latest": "11.6.4", "dependent": "global", "location": "C:\\Users\\someone\\AppData\\Roaming\\npm\\node_modules\\npm" },
  "corepack": { "current": "0.34.0", "wanted": "0.35.0", "latest": "0.35.0", "dependent": "global", "location": "C:\\Users\\someone\\AppData\\Roaming\\npm\\node_modules\\corepack" },
  "wrangler": { "current": "4.62.0", "wanted": "4.149.0", "latest": "4.149.0", "dependent": "global", "location": "C:\\Users\\someone\\AppData\\Roaming\\npm\\node_modules\\wrangler" },
  "@openai/codex": { "current": "0.50.0", "wanted": "0.60.0", "latest": "0.60.0", "dependent": "global", "location": "C:\\Users\\someone\\AppData\\Roaming\\npm\\node_modules\\@openai\\codex" }
}
'@
    # npm and corepack as the Node.js installer's own copies, beside node.exe.
    $script:OnlyNode = @'
{
  "npm": { "current": "11.6.2", "wanted": "11.6.4", "latest": "11.6.4", "dependent": "global", "location": "C:\\Program Files\\nodejs\\node_modules\\npm" },
  "corepack": { "current": "0.34.0", "wanted": "0.35.0", "latest": "0.35.0", "dependent": "global", "location": "C:\\Program Files\\nodejs\\node_modules\\corepack" }
}
'@
    # Measured on Windows (#184, npm 10.9.3): with no global folder at all, `npm outdated -g
    # --json` prints this (its path shortened here) and exits -4058.
    $script:NoGlobalDir = @'
{
  "error": {
    "code": "ENOENT",
    "summary": "ENOENT: no such file or directory, lstat 'C:\\Users\\someone\\AppData\\Roaming\\npm'",
    "detail": "This is related to npm not being able to find a file."
  }
}
'@
    # Measured: an unreachable registry prints this on stdout and exits 1 - the same exit code
    # as "something is outdated".
    $script:Failed = @'
{
  "error": {
    "code": "ECONNREFUSED",
    "summary": "FetchError: request to http://127.0.0.1:9/is-number failed, reason: connect ECONNREFUSED 127.0.0.1:9",
    "detail": "If you are behind a proxy, please make sure that the 'proxy' config is set properly."
  }
}
'@
}

AfterAll {
    Remove-Item function:npm -ErrorAction SilentlyContinue
    if ($script:SavedNpm) { Set-Item function:global:npm $script:SavedNpm }
    Remove-Variable NpmCalls, NpmOutdatedText, NpmOutdatedExit, NpmInstallExit -Scope Global -ErrorAction SilentlyContinue
}

Describe 'windows-update.ps1: reading npm outdated -g --json' {
    BeforeAll {
        $source = "$PSScriptRoot/../scripts/windows-update.ps1"
        foreach ($text in (Get-FunctionClosure -Path $source -Roots @('ConvertFrom-NpmOutdatedJson'))) {
            . ([scriptblock]::Create($text))
        }
    }

    It 'reads every outdated package, a scoped name whole' {
        $r = ConvertFrom-NpmOutdatedJson $script:Mixed
        $r.Ok | Should -BeTrue
        @($r.Packages | ForEach-Object { $_.Name }) | Should -Be @('npm', 'corepack', 'wrangler', '@openai/codex')
        ($r.Packages | Where-Object Name -eq 'wrangler').Latest | Should -Be '4.149.0'
        ($r.Packages | Where-Object Name -eq '@openai/codex').Current | Should -Be '0.50.0'
        ($r.Packages | Where-Object Name -eq 'wrangler').Location |
            Should -Be 'C:\Users\someone\AppData\Roaming\npm\node_modules\wrangler'
    }

    It 'reads {} as nothing outdated' {
        $r = ConvertFrom-NpmOutdatedJson '{}'
        $r.Ok | Should -BeTrue
        @($r.Packages).Count | Should -Be 0
    }

    It "never reads npm's error object as 'nothing outdated'" {
        (ConvertFrom-NpmOutdatedJson $script:Failed).Ok | Should -BeFalse
    }

    It 'never reads empty or non-JSON output as nothing outdated' {
        (ConvertFrom-NpmOutdatedJson '').Ok | Should -BeFalse
        (ConvertFrom-NpmOutdatedJson 'npm error code ENOENT').Ok | Should -BeFalse
        (ConvertFrom-NpmOutdatedJson '{ "truncated": ').Ok | Should -BeFalse
    }

    It 'still reads the JSON when stderr lines are merged around it (Invoke-NativeCapture)' {
        $merged = "npm warn config production Use ``--omit=dev`` instead.`n" + $script:Mixed + "`nnpm notice done"
        $r = ConvertFrom-NpmOutdatedJson $merged
        $r.Ok | Should -BeTrue
        @($r.Packages).Count | Should -Be 4
    }

    It 'treats a package that is really named "error" as a package' {
        $r = ConvertFrom-NpmOutdatedJson '{ "error": { "current": "1.0.0", "wanted": "2.0.0", "latest": "2.0.0" } }'
        $r.Ok | Should -BeTrue
        $r.Packages[0].Name | Should -Be 'error'
    }
}

Describe 'windows-update.ps1: Update-Npm' {
    BeforeAll {
        $source = "$PSScriptRoot/../scripts/windows-update.ps1"
        foreach ($text in (Get-FunctionClosure -Path $source -Roots @('Update-Npm', 'Test-NpmNodeOwned', 'Get-NodeDir'))) {
            . ([scriptblock]::Create($text))
        }
    }

    BeforeEach {
        Mock Write-Info {}
        Mock Write-Warn {}
        Mock Get-NodeDir { 'C:\Program Files\nodejs' }
    }

    It 'installs every outdated global @latest in one call, never with npm update' {
        Reset-FakeNpm -Outdated $script:Mixed -OutdatedExit 1
        Update-Npm
        $installs = @($global:NpmCalls | Where-Object { $_ -like 'install *' })
        $installs | Should -HaveCount 1
        $installs[0] | Should -Match ' wrangler@latest @openai/codex@latest$'
        $global:NpmCalls | Where-Object { $_ -like 'update*' } | Should -BeNullOrEmpty
        Should -Invoke Write-Warn -Times 0 -Exactly
    }

    It "updates an npm and corepack in npm's global folder: they are the copies npm.cmd runs" {
        # $script:Mixed's npm and corepack are under %APPDATA%\npm, where `npm install -g npm`
        # puts them. Skipping them there would freeze the npm that runs.
        Reset-FakeNpm -Outdated $script:Mixed -OutdatedExit 1
        Update-Npm
        @($global:NpmCalls | Where-Object { $_ -like 'install *' }) |
            Should -Be @('install -g npm@latest corepack@latest wrangler@latest @openai/codex@latest')
    }

    It 'asks npm in the JSON form it reads' {
        Reset-FakeNpm
        Update-Npm
        $global:NpmCalls[0] | Should -Be 'outdated -g --json'
    }

    It "changes nothing, and says so, when only the Node installer's npm and corepack are outdated" {
        Reset-FakeNpm -Outdated $script:OnlyNode -OutdatedExit 1
        Update-Npm
        @($global:NpmCalls) | Should -Be @('outdated -g --json')
        Should -Invoke Write-Info -Times 1 -Exactly -ParameterFilter { $Message -match 'already current' }
    }

    It 'leaves npm and corepack alone when there is no node.exe to compare their location with' {
        Mock Get-NodeDir { '' }
        Reset-FakeNpm -Outdated $script:Mixed -OutdatedExit 1
        Update-Npm
        @($global:NpmCalls | Where-Object { $_ -like 'install *' }) |
            Should -Be @('install -g wrangler@latest @openai/codex@latest')
    }

    It "says there is nothing to update, and never warns, when npm's global folder does not exist" {
        $missing = Join-Path $PSScriptRoot ('no-such-prefix-' + [guid]::NewGuid())
        Reset-FakeNpm -Outdated $script:NoGlobalDir -OutdatedExit -4058 -Prefix $missing
        Update-Npm
        Should -Invoke Write-Warn -Times 0 -Exactly
        Should -Invoke Write-Info -Times 1 -Exactly -ParameterFilter { $Message -match 'No global npm packages' }
        $global:NpmCalls | Where-Object { $_ -like 'install *' } | Should -BeNullOrEmpty
    }

    It 'changes nothing when nothing is outdated' {
        Reset-FakeNpm -Outdated '{}' -OutdatedExit 0
        Update-Npm
        @($global:NpmCalls) | Should -Be @('outdated -g --json')
        Should -Invoke Write-Info -Times 1 -Exactly -ParameterFilter { $Message -match 'already current' }
    }

    It "warns, and never claims 'already current', when npm outdated failed" {
        Reset-FakeNpm -Outdated $script:Failed -OutdatedExit 1
        Update-Npm
        $global:NpmCalls | Where-Object { $_ -like 'install *' } | Should -BeNullOrEmpty
        Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -match 'Could not list' }
        Should -Invoke Write-Info -Times 0 -Exactly -ParameterFilter { $Message -match 'already current' }
    }

    It 'warns when the install fails, and does not throw' {
        Reset-FakeNpm -Outdated $script:Mixed -OutdatedExit 1 -InstallExit 1
        { Update-Npm } | Should -Not -Throw
        Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -match 'npm install -g failed' }
    }

    It 'does not warn after an install that worked, whatever npm printed' {
        # The old `$code = Invoke-NativeNpm {...}; if ($code -ne 0)` compared npm's output lines
        # with 0 as well as its exit code, so every successful run that printed anything warned.
        Reset-FakeNpm -Outdated $script:Mixed -OutdatedExit 1 -InstallExit 0
        Update-Npm
        Should -Invoke Write-Warn -Times 0 -Exactly
    }

    It 'does nothing at all without npm' {
        Reset-FakeNpm
        Mock Has-Command { $false } -ParameterFilter { $Name -eq 'npm' }
        Update-Npm
        @($global:NpmCalls).Count | Should -Be 0
    }

    It 'leaves a package linked from a local folder alone, and says so' {
        Mock Test-NpmLinked { $true } -ParameterFilter { $Path -like '*\wrangler' }
        Reset-FakeNpm -Outdated $script:Mixed -OutdatedExit 1
        Update-Npm
        @($global:NpmCalls | Where-Object { $_ -like 'install *' }) |
            Should -Be @('install -g npm@latest corepack@latest @openai/codex@latest')
        Should -Invoke Write-Info -Times 1 -Exactly -ParameterFilter { $Message -match 'Not updating wrangler' }
    }

    It 'control (ADR-005): the pre-#153 Update-Npm is caught by the checks above' {
        # The function as it was at 7b6d743. If the fake npm could not see an `update -g`, or a
        # successful run could not produce the false warning, the assertions above would pass
        # about nothing.
        . ([scriptblock]::Create(@'
function Update-Npm {
    if (-not (Has-Command npm)) { return }
    Write-Info "Updating global npm packages"
    $code = Invoke-NativeNpm { npm update -g }
    if ($code -ne 0) { Write-Warn "npm update -g failed; continuing" }
}
'@))
        Reset-FakeNpm -Outdated $script:Mixed -OutdatedExit 1
        Update-Npm
        $global:NpmCalls | Should -Contain 'update -g'
        Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -match 'failed' }
    }
}

Describe 'windows-update.ps1: Test-NpmNodeOwned' {
    BeforeAll {
        $source = "$PSScriptRoot/../scripts/windows-update.ps1"
        foreach ($text in (Get-FunctionClosure -Path $source -Roots @('Test-NpmNodeOwned'))) {
            . ([scriptblock]::Create($text))
        }
    }

    It 'is true for npm and corepack beside node.exe, whatever the case or the slashes' {
        Test-NpmNodeOwned -Name npm -Location 'C:\Program Files\nodejs\node_modules\npm' -NodeDir 'C:\Program Files\nodejs' | Should -BeTrue
        Test-NpmNodeOwned -Name corepack -Location 'c:/program files/NODEJS/node_modules/corepack' -NodeDir 'C:\Program Files\nodejs\' | Should -BeTrue
    }

    It "is false for an npm in npm's global folder, and for a folder that only starts with Node's name" {
        Test-NpmNodeOwned -Name npm -Location 'C:\Users\someone\AppData\Roaming\npm\node_modules\npm' -NodeDir 'C:\Program Files\nodejs' | Should -BeFalse
        Test-NpmNodeOwned -Name npm -Location 'C:\Program Files\nodejs2\node_modules\npm' -NodeDir 'C:\Program Files\nodejs' | Should -BeFalse
    }

    It 'is false for any other package, even beside node.exe' {
        Test-NpmNodeOwned -Name wrangler -Location 'C:\Program Files\nodejs\node_modules\wrangler' -NodeDir 'C:\Program Files\nodejs' | Should -BeFalse
    }

    It 'is true for npm and corepack when either side is unknown: they are left alone, as before' {
        Test-NpmNodeOwned -Name npm -Location '' -NodeDir 'C:\Program Files\nodejs' | Should -BeTrue
        Test-NpmNodeOwned -Name corepack -Location 'C:\x' -NodeDir '' | Should -BeTrue
    }
}

Describe 'windows-update.ps1: Test-NpmLinked' {
    BeforeAll {
        $source = "$PSScriptRoot/../scripts/windows-update.ps1"
        foreach ($text in (Get-FunctionClosure -Path $source -Roots @('Test-NpmLinked'))) {
            . ([scriptblock]::Create($text))
        }
    }

    It 'is true for a link to a folder, as npm link makes one' {
        $target = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'working-copy')
        $link = Join-Path $TestDrive 'linked'
        # npm makes a junction on Windows; elsewhere a junction does not exist, so a symlink.
        $onWindows = ($null -eq $IsWindows) -or $IsWindows
        if ($onWindows) { $null = New-Item -ItemType Junction -Path $link -Target $target.FullName }
        else            { $null = New-Item -ItemType SymbolicLink -Path $link -Target $target.FullName }
        Test-NpmLinked $link | Should -BeTrue
    }

    It 'is false for an installed package, a missing path and no path' {
        $dir = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'installed')
        Test-NpmLinked $dir.FullName | Should -BeFalse
        Test-NpmLinked (Join-Path $TestDrive 'not-there') | Should -BeFalse
        Test-NpmLinked '' | Should -BeFalse
    }
}

Describe 'windows-ai-tools.ps1: the Codex and Gemini installers' {
    BeforeAll {
        $source = "$PSScriptRoot/../scripts/windows-ai-tools.ps1"
        # Add-CsaTodo by name: before #232 neither installer called it, and a Mock of a function
        # that isn't loaded fails before the old code could fail the assertions itself.
        foreach ($text in (Get-FunctionClosure -Path $source -Roots @('Install-Codex', 'Install-Gemini', 'Add-CsaTodo'))) {
            . ([scriptblock]::Create($text))
        }
    }

    BeforeEach {
        Mock Write-Info {}
        Mock Write-Warn {}
    }

    It 'runs only npm install -g PACKAGE@latest when the CLI is installed' {
        Mock Has-Command { $true } -ParameterFilter { $Name -eq 'codex' -or $Name -eq 'gemini' }
        Reset-FakeNpm
        Install-Codex
        Install-Gemini
        @($global:NpmCalls) | Should -Be @('install -g @openai/codex@latest', 'install -g @google/gemini-cli@latest')
        Should -Invoke Write-Warn -Times 0 -Exactly
    }

    It 'installs Codex when it is not there, and not the Gemini CLI: Antigravity CLI replaces it (#167)' {
        Mock Has-Command { $false } -ParameterFilter { $Name -eq 'codex' -or $Name -eq 'gemini' }
        Reset-FakeNpm
        Install-Codex
        Install-Gemini
        @($global:NpmCalls) | Should -Be @('install -g @openai/codex@latest')
    }

    It 'warns when the install fails' {
        Mock Has-Command { $true } -ParameterFilter { $Name -eq 'codex' }
        Reset-FakeNpm -InstallExit 1
        Install-Codex
        Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -match 'Failed to update Codex CLI' }
    }

    It 'with no npm, leaves a winget Codex CLI it would have migrated (#232)' {
        Mock Has-Command { $false } -ParameterFilter { $Name -eq 'npm' }
        Mock Add-CsaTodo { $true }
        Mock Migrate-Codex {}
        $script:codexMigration = 'winget'
        try {
            Reset-FakeNpm
            Install-Codex
            Should -Invoke Migrate-Codex -Times 0 -Exactly
            @($global:NpmCalls).Count | Should -Be 0
        } finally { $script:codexMigration = '' }
    }

    It 'removes the winget Codex only after npm installed its own (#240)' {
        Mock Migrate-Codex { $script:npmCallsAtRemoval = @($global:NpmCalls).Count }
        $script:codexMigration = 'winget'
        try {
            Reset-FakeNpm
            Install-Codex
            Should -Invoke Migrate-Codex -Times 1 -Exactly
            $script:npmCallsAtRemoval | Should -Be 1
        } finally { $script:codexMigration = '' }
    }

    It 'keeps the winget Codex when the npm install fails (#240)' {
        Mock Migrate-Codex {}
        $script:codexMigration = 'winget'
        try {
            Reset-FakeNpm -InstallExit 1
            Install-Codex
            Should -Invoke Migrate-Codex -Times 0 -Exactly
            Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -match 'Failed to install Codex CLI' }
        } finally { $script:codexMigration = '' }
    }

    It 'with no npm, says what to do and puts each skipped CLI on the to-do list (#232)' {
        Mock Has-Command { $false } -ParameterFilter { $Name -eq 'npm' }
        Mock Has-Command { $true } -ParameterFilter { $Name -eq 'gemini' }   # only an installed one is updated
        Mock Add-CsaTodo { $true }
        Reset-FakeNpm
        Install-Codex
        Install-Gemini
        @($global:NpmCalls).Count | Should -Be 0
        foreach ($tool in 'Codex CLI', 'Gemini CLI') {
            Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter {
                $Message -eq "npm not found; skipping $tool. Install Node.js with npm, then run this script again" }
            Should -Invoke Add-CsaTodo -Times 1 -Exactly -ParameterFilter {
                $Order -eq 43 -and $Title -eq "Install Node.js with npm, then run this script again: $tool was skipped" }
        }
    }
}

Describe "the installers' summary: the npm row with node but no npm (#232)" {
    It '<Script> says npm is not found instead of a blank row' -ForEach @(
        @{ Script = 'windows-ai-tools.ps1' }, @{ Script = 'windows-work-tools.ps1' }
    ) {
        # The summary's own `if (Has-Command node) { ... }`, taken from the script through the parser.
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            "$PSScriptRoot/../scripts/$Script", [ref]$null, [ref]$errors)
        $blocks = @($ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.IfStatementAst] -and
            $args[0].Clauses[0].Item1.Extent.Text -eq 'Has-Command node' -and
            $args[0].Extent.Text -match 'npm \.{3}' }, $true))
        $blocks.Count | Should -Be 1
        function Has-Command { param([string]$Name) $Name -eq 'node' }
        function Get-ToolVersion { param([string]$Command, [string[]]$Arguments)
            if ($Command -eq 'node') { 'v26.0.0' } }
        $out = (& ([scriptblock]::Create($blocks[0].Extent.Text)) 6>&1 | Out-String)
        $out | Should -Match 'npm \.+ not found'
    }
}

Describe "Get-NpmForecast: the plan's forecast of npm (#235)" {
    BeforeAll {
        $ai   = "$PSScriptRoot/../scripts/windows-ai-tools.ps1"
        $work = "$PSScriptRoot/../scripts/windows-work-tools.ps1"
        $script:fromAi = Get-FunctionClosure -Path $ai -Roots @('Get-NpmForecast')
        $script:fromWork = Get-FunctionClosure -Path $work -Roots @('Get-NpmForecast')
        # Test-NodeFloor by name too, so a version that stops calling it fails the assertions, not
        # the Mock that can't find it.
        foreach ($text in (Get-FunctionClosure -Path $ai -Roots @('Get-NpmForecast', 'Test-NodeFloor'))) {
            . ([scriptblock]::Create($text))
        }
    }

    It 'is the same in both installers' {
        ($script:fromAi -join "`n") | Should -Be ($script:fromWork -join "`n")
    }

    BeforeEach {
        # Every case says what node and npm are, so the host's own never answer. winget answers only
        # a query for its Node package; any other query is a defect, and gets nothing useful.
        Mock Has-Command { $false } -ParameterFilter { $Name -eq 'npm' }
        Mock Has-Command { $true } -ParameterFilter { $Name -eq 'node' }
        Mock Invoke-NativeOutput { 'not the query the forecast should make' }
        $script:WingetHasNode = $false
        Mock Invoke-NativeOutput {
            if ($script:WingetHasNode) { 'Node.js LTS  OpenJS.NodeJS.LTS  20.1.0  winget' }
            else { 'No installed package found matching input criteria.' }
        } -ParameterFilter { "$Call" -match 'winget list --id OpenJS\.NodeJS\.LTS(?=\s)' }
    }

    It "is 'there' when npm is there, without asking winget" {
        Mock Has-Command { $true } -ParameterFilter { $Name -eq 'npm' }
        Get-NpmForecast | Should -Be 'there'
        Should -Invoke Invoke-NativeOutput -Times 0 -Exactly
    }

    It "is 'unsure' while winget has its Node, whatever its version or PATH: only an available upgrade restores npm" -ForEach @(
        @{ Floor = $true; OnPath = $true }, @{ Floor = $false; OnPath = $true }, @{ Floor = $false; OnPath = $false }
    ) {
        $script:WingetHasNode = $true
        Mock Has-Command { $OnPath } -ParameterFilter { $Name -eq 'node' }
        Mock Test-NodeFloor { $Floor }
        Get-NpmForecast | Should -Be 'unsure'
    }

    It "is 'there' when there is no Node and winget has none: a fresh LTS install brings npm" {
        Mock Has-Command { $false } -ParameterFilter { $Name -eq 'node' }
        Get-NpmForecast | Should -Be 'there'
    }

    It "is 'missing' when a Node that meets the floor isn't winget's and has no npm: it is kept as it is" {
        Mock Test-NodeFloor { $true }
        Get-NpmForecast | Should -Be 'missing'
    }

    It "is 'there' when a Node below the floor isn't winget's: a fresh LTS install brings npm" {
        Mock Test-NodeFloor { $false }
        Get-NpmForecast | Should -Be 'there'
    }

    It '<Script>: asks it once, opens each npm tool row with its missing and unsure, and says what unsure does' -ForEach @(
        @{ Script = 'windows-ai-tools.ps1'; Rows = 2; Migrations = 1; Tools = @('Codex CLI', 'Gemini CLI') }
        @{ Script = 'windows-work-tools.ps1'; Rows = 1; Migrations = 0; Tools = @('Wrangler') }
    ) {
        $text = Get-Content -Raw "$PSScriptRoot/../scripts/$Script"
        [regex]::Matches($text, '(?m)^\s*\$npmForecast = Get-NpmForecast\r?$').Count | Should -Be 1
        $text.IndexOf('$npmForecast = Get-NpmForecast') | Should -BeLessThan $text.IndexOf('$npmForecast -eq') -Because 'no row may read it before it is set (#241)'
        $chain = '(?m)^\s*(?:\} else)?if \(\$npmForecast -eq ''missing''\) \{\r?\n\s*Write-Host "[^"\r\n]*skip: npm not found[^\r\n]*\r?\n' +
                 '\s*\} elseif \(\$npmForecast -eq ''unsure''\) \{'
        [regex]::Matches($text, $chain).Count | Should -Be $Rows
        # Each npm-not-found row names its own tool, once.
        foreach ($words in @('skip: npm not found', 'npm not found: install via npm if updating Node.js restores it')) {
            $named = @([regex]::Matches($text, 'Write-Host "  ([A-Z][\w ]*?) \.+ ' + [regex]::Escape($words)) |
                ForEach-Object { $_.Groups[1].Value } | Sort-Object)
            ($named -join ', ') | Should -Be ($Tools -join ', ') -Because "each row saying '$words' names its own tool"
        }
        [regex]::Matches($text, [regex]::Escape('npm not found: install via npm if updating Node.js restores it')).Count |
            Should -Be $Rows
        # ... and the migration's words only under the flag the Codex migrate row reads.
        $words = [regex]::Escape('npm not found: migrate from winget -> npm if updating Node.js restores it')
        [regex]::Matches($text, $words).Count | Should -Be $Migrations
        [regex]::Matches($text, '(?m)^\s*if \(\$script:codexMigration\) \{\r?\n\s*Write-Host "  Codex CLI \.+ ' + $words).Count |
            Should -Be $Migrations
    }
}

Describe 'windows-work-tools.ps1: Install-NpmPackage' {
    BeforeAll {
        $source = "$PSScriptRoot/../scripts/windows-work-tools.ps1"
        foreach ($text in (Get-FunctionClosure -Path $source -Roots @('Install-NpmPackage'))) {
            . ([scriptblock]::Create($text))
        }
    }

    BeforeEach {
        Mock Write-Info {}
        Mock Write-Warn {}
    }

    It 'runs only npm install -g wrangler@latest when Wrangler is installed' {
        Mock Has-Command { $true } -ParameterFilter { $Name -eq 'wrangler' }
        Reset-FakeNpm
        Install-NpmPackage 'Wrangler' 'wrangler' 'wrangler'
        @($global:NpmCalls) | Should -Be @('install -g wrangler@latest')
    }

    It 'runs the same command when it is not' {
        Mock Has-Command { $false } -ParameterFilter { $Name -eq 'wrangler' }
        Reset-FakeNpm
        Install-NpmPackage 'Wrangler' 'wrangler' 'wrangler'
        @($global:NpmCalls) | Should -Be @('install -g wrangler@latest')
    }

    It 'with no npm, says what to do (#232)' {
        Mock Has-Command { $false } -ParameterFilter { $Name -eq 'npm' }
        Reset-FakeNpm
        Install-NpmPackage 'Wrangler' 'wrangler' 'wrangler'
        @($global:NpmCalls).Count | Should -Be 0
        Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter {
            $Message -eq 'npm not found; skipping Wrangler. Install Node.js with npm, then run this script again' }
    }

    It 'control (ADR-005): the pre-#153 Install-NpmPackage is caught by the checks above' {
        # The function as it behaved at 7b6d743. If the fake npm could not see its `update -g`, the
        # "runs only install" assertions would pass about nothing.
        . ([scriptblock]::Create(@'
function Install-NpmPackage {
    param([string]$Label, [string]$Package, [string]$Bin)
    if (-not (Has-Command npm)) { Write-Warn "npm not found; skipping $Label"; return }
    if (Has-Command $Bin) {
        Write-Info "Updating $Label"
        $null = Invoke-NativeNpm { npm update -g $Package }
        if ($LASTEXITCODE -ne 0) {
            $null = Invoke-NativeNpm { npm install -g $Package }
            if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to update $Label" }
        }
    } else {
        Write-Info "Installing $Label"
        $null = Invoke-NativeNpm { npm install -g $Package }
        if ($LASTEXITCODE -ne 0) { Write-Warn "Failed to install $Label" }
    }
}
'@))
        Mock Has-Command { $true } -ParameterFilter { $Name -eq 'wrangler' }
        Reset-FakeNpm
        Install-NpmPackage 'Wrangler' 'wrangler' 'wrangler'
        @($global:NpmCalls) | Should -Not -Be @('install -g wrangler@latest')
        $global:NpmCalls | Should -Contain 'update -g wrangler'
    }
}
