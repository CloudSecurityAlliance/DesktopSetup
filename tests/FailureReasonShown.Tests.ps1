# Pester tests for #229 on Windows: a plugin marketplace that can't be added is reported with its
# reason, as a plugin that can't be installed already was, not only counted in "N failure(s)
# (details above)". The macOS half is tests/test_failure_reason_shown.py. Install-Plugins and what it
# calls are taken from the shipping scripts; claude is a stand-in and the plugin list is mocked.

BeforeAll {
    # The text of every function reachable from $Roots: see FailuresAreReported.Tests.ps1.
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
            foreach ($call in $byName[$name].Body.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                $called = $call.GetCommandName()
                if ($called -and $byName.ContainsKey($called) -and -not $needed.Contains($called)) { $queue.Enqueue($called) }
            }
        }
        foreach ($definition in $definitions) { if ($needed.Contains($definition.Name)) { $definition.Extent.Text } }
    }

    # Lists succeed and are empty; adding a marketplace fails, with a reason when the test asks for one.
    # An alias outranks a function, so one named claude would send these calls to the real CLI.
    $script:SavedAlias = Get-Alias claude -ErrorAction SilentlyContinue
    if ($script:SavedAlias) { Remove-Item alias:claude -Force }
    $script:SavedClaude = ${function:claude}
    function global:claude {
        if ("$args" -like 'plugin marketplace list*' -or "$args" -like 'plugin list*') {
            $global:LASTEXITCODE = 0
            return
        }
        if ($global:CsaTestReason) { "reason: $($args[0]) $($args[1]) refused" }
        $global:LASTEXITCODE = 1
    }
    $script:Names = 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'GIT_CONFIG_COUNT'
    $script:SavedEnv = @{}
    foreach ($n in $script:Names) { $script:SavedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }
}

AfterAll {
    Remove-Variable CsaTestReason -Scope Global -ErrorAction SilentlyContinue
    Remove-Item function:claude -ErrorAction SilentlyContinue
    if ($script:SavedClaude) { Set-Item function:global:claude $script:SavedClaude }
    if ($script:SavedAlias) { Set-Alias claude $script:SavedAlias.Definition -Scope Global }
    foreach ($n in $script:Names) { [Environment]::SetEnvironmentVariable($n, $script:SavedEnv[$n]) }
}

Describe '<_>: a plugin marketplace that cannot be added' -ForEach @('windows-ai-tools.ps1', 'windows-plugins.ps1', 'windows-update.ps1') {
    BeforeAll {
        $script:Path = (Resolve-Path "$PSScriptRoot/../scripts/$_").Path
        foreach ($text in (Get-FunctionClosure -Path $script:Path -Roots @('Install-Plugins'))) {
            . ([scriptblock]::Create($text))
        }
        $CsaLog = $null
        $text = Get-Content -Raw $script:Path
        . ([scriptblock]::Create([regex]::Match($text, '(?ms)^\$CsaSecretPatterns = @\(.*?^\)').Value))
        $repos = [regex]::Match($text, '(?ms)^\$PluginMarketplaceRepos = @\{.*?^\}').Value
        if (-not $repos) { throw "$($script:Path) does not define `$PluginMarketplaceRepos" }
        . ([scriptblock]::Create($repos))
        $PluginListUrlPublic = 'https://lists.example/public'
        $PluginListUrlInternal = 'https://lists.example/internal'
    }

    BeforeEach {
        foreach ($n in $script:Names) { [Environment]::SetEnvironmentVariable($n, $null) }
        $env:GIT_CONFIG_GLOBAL = Join-Path $TestDrive 'gitconfig'
        $env:GIT_CONFIG_NOSYSTEM = '1'
        Set-Content -LiteralPath $env:GIT_CONFIG_GLOBAL -Value '' -NoNewline
        Mock Invoke-RestMethod { 'demo@claude-plugins-official' }
        Mock Has-Command { $Name -eq 'claude' }
        Mock Add-CsaInternalTodo { }
    }

    It 'is reported with its reason' {
        $global:CsaTestReason = $true
        $out = (Install-Plugins 6>&1 | Out-String) -replace "`r", ''
        $out | Should -Match '(?m)^  ! marketplace anthropics/claude-plugins-official\n      reason: plugin marketplace refused$'
        $out | Should -Match 'Plugin install finished with 1 failure\(s\)'
    }

    It 'says there was no output when it gave no reason' {
        $global:CsaTestReason = $false
        $out = (Install-Plugins 6>&1 | Out-String) -replace "`r", ''
        $out | Should -Match '(?m)^  ! marketplace anthropics/claude-plugins-official\n      <no output>$'
    }
}
