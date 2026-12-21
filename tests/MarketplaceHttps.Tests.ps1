# Pester tests for #152 on Windows: a git rule left over from an SSH setup does not stop the plugin
# marketplaces. The macOS half is tests/test_marketplace_https.py. The real git runs, on a config
# made for the test; claude is a stand-in that fails, as Claude Code does, unless git would really
# use HTTPS, and ssh is a program that is not there.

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

    $script:SavedClaude = ${function:claude}
    function global:claude {
        $to = "$(git ls-remote --get-url "https://github.com/$($args[3]).git")"
        "$args -> $to as $(git config user.name)"
        $global:LASTEXITCODE = if ($to -like 'https://*') { 0 } else { 1 }
    }
    $script:Names = 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'GIT_CONFIG_COUNT', 'GIT_CONFIG_KEY_0', 'GIT_CONFIG_VALUE_0', 'GIT_CONFIG_KEY_1', 'GIT_CONFIG_VALUE_1', 'GIT_SSH_COMMAND'
    $script:SavedEnv = @{}
    foreach ($n in $script:Names) { $script:SavedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }
    $script:Rule = "[url `"git@github.com:`"]`n`tinsteadOf = https://github.com/`n"
    $script:Other = "[url `"git@example.com:`"]`n`tinsteadOf = https://example.com/`n"
    $script:Repo = 'CloudSecurityAlliance-Internal/CSA-Plugins'
}

AfterAll {
    Remove-Item function:claude -ErrorAction SilentlyContinue
    if ($script:SavedClaude) { Set-Item function:global:claude $script:SavedClaude }
    foreach ($n in $script:Names) { [Environment]::SetEnvironmentVariable($n, $script:SavedEnv[$n]) }
}

Describe '<_>: a leftover SSH rule' -ForEach @('windows-ai-tools.ps1', 'windows-plugins.ps1', 'windows-update.ps1') {
    BeforeAll {
        $script:Path = (Resolve-Path "$PSScriptRoot/../scripts/$_").Path
        foreach ($text in (Get-FunctionClosure -Path $script:Path -Roots @('Add-CsaMarketplace', 'Show-GitHubOverSsh'))) {
            . ([scriptblock]::Create($text))
        }
        $CsaLog = $null
    }

    BeforeEach {
        foreach ($n in $script:Names) { [Environment]::SetEnvironmentVariable($n, $null) }
        $env:GIT_CONFIG_GLOBAL = Join-Path $TestDrive 'gitconfig'
        $env:GIT_CONFIG_NOSYSTEM = '1'
        Set-Content -LiteralPath $env:GIT_CONFIG_GLOBAL -Value ($script:Other + $script:Rule) -NoNewline
        $script:Said = @()
        Mock Add-CsaInternalTodo { $script:Said += "${Title}: $Terminal" }
    }

    It 'does not reach the marketplace, and leaves nothing behind' {
        $result = Add-CsaMarketplace $script:Repo
        $result.ExitCode | Should -Be 0
        $result.Output | Should -BeLike "plugin marketplace add $($script:Repo) -> https://github.com/$($script:Repo).git as*"
        foreach ($n in 'GIT_CONFIG_COUNT', 'GIT_CONFIG_KEY_0', 'GIT_CONFIG_VALUE_0') {
            [Environment]::GetEnvironmentVariable($n) | Should -BeNullOrEmpty
        }
        Get-Content -Raw $env:GIT_CONFIG_GLOBAL | Should -Be ($script:Other + $script:Rule)
    }

    It 'keeps git settings already in the environment' {
        $env:GIT_CONFIG_COUNT = '1'; $env:GIT_CONFIG_KEY_0 = 'user.name'; $env:GIT_CONFIG_VALUE_0 = 'Kept'
        (Add-CsaMarketplace $script:Repo).Output | Should -BeLike '*-> https://*as Kept'
        $env:GIT_CONFIG_COUNT | Should -Be '1'
        $env:GIT_CONFIG_VALUE_0 | Should -Be 'Kept'
        [Environment]::GetEnvironmentVariable('GIT_CONFIG_KEY_1') | Should -BeNullOrEmpty
    }

    It 'is explained when SSH does not work, with a command that removes only that rule' {
        $env:GIT_SSH_COMMAND = 'no-such-ssh-program'
        Show-GitHubOverSsh
        $script:Said.Count | Should -Be 1
        $script:Said[0] | Should -Match ': (git config --global --unset-all .*)$'
        $env:GIT_SSH_COMMAND | Should -Be 'no-such-ssh-program'
        & ([scriptblock]::Create(($script:Said[0] -replace '^.*: (?=git config)', '')))
        $after = Get-Content -Raw $env:GIT_CONFIG_GLOBAL
        $after | Should -Not -Match 'github\.com'
        $after | Should -Match 'insteadOf = https://example\.com/'
    }

    It 'is not mentioned when there is none for GitHub' {
        Set-Content -LiteralPath $env:GIT_CONFIG_GLOBAL -Value $script:Other -NoNewline
        $env:GIT_SSH_COMMAND = 'no-such-ssh-program'
        Show-GitHubOverSsh
        $script:Said.Count | Should -Be 0
    }

    It 'is not mentioned when SSH works' {
        Mock Invoke-NativeQuiet { 0 }
        Show-GitHubOverSsh
        Should -Invoke Invoke-NativeQuiet -Times 1 -Exactly
        $script:Said.Count | Should -Be 0
    }

    It 'is handled at every place that adds a marketplace' {
        $code = @(Get-Content $script:Path | Where-Object { $_ -notmatch '^\s*#' })
        @($code -match 'claude plugin marketplace add').Count | Should -Be 1
        @($code -match '= Add-CsaMarketplace \$repo$').Count | Should -Be 2
        @($code -match '^    Show-GitHubOverSsh$').Count | Should -Be 1
    }
}
