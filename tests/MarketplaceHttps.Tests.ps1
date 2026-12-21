# Pester tests for #152 on Windows: a git rule left over from an SSH setup does not stop the plugin
# marketplaces. The macOS half is tests/test_marketplace_https.py. The real git runs, on a config
# made for the test; claude is a stand-in that works only when git would really use HTTPS, or when
# the test says the mirror or SSH works.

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
        $global:CsaTestCalls += "$args -> $to as $(git config user.name)"
        $works = ($to -like 'https://github.com/*') -or ($global:CsaTestWorks -and $to -like $global:CsaTestWorks)
        if (-not $works) { "could not be cloned" }
        $global:LASTEXITCODE = if ($works) { 0 } else { 1 }
    }
    $script:Names = 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'GIT_CONFIG_COUNT', 'GIT_CONFIG_KEY_0', 'GIT_CONFIG_VALUE_0', 'GIT_CONFIG_KEY_1', 'GIT_CONFIG_VALUE_1'
    $script:SavedEnv = @{}
    foreach ($n in $script:Names) { $script:SavedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }
    function script:New-Rule {
        param([string]$Base, [string]$InsteadOf)
        "[url `"$Base`"]`n`tinsteadOf = $InsteadOf`n"
    }
    $script:Rule = New-Rule 'git@github.com:' 'https://github.com/'
    $script:Mirror = New-Rule 'https://mirror.example/' 'https://github.com/'
    $script:Repo = 'CloudSecurityAlliance-Internal/CSA-Plugins'
}

AfterAll {
    Remove-Variable CsaTestCalls, CsaTestWorks -Scope Global -ErrorAction SilentlyContinue
    Remove-Item function:claude -ErrorAction SilentlyContinue
    if ($script:SavedClaude) { Set-Item function:global:claude $script:SavedClaude }
    foreach ($n in $script:Names) { [Environment]::SetEnvironmentVariable($n, $script:SavedEnv[$n]) }
}

Describe '<_>: a leftover SSH rule' -ForEach @('windows-ai-tools.ps1', 'windows-plugins.ps1', 'windows-update.ps1') {
    BeforeAll {
        $script:Path = (Resolve-Path "$PSScriptRoot/../scripts/$_").Path
        foreach ($text in (Get-FunctionClosure -Path $script:Path -Roots @('Add-CsaMarketplace'))) {
            . ([scriptblock]::Create($text))
        }
        $CsaLog = $null
    }

    BeforeEach {
        foreach ($n in $script:Names) { [Environment]::SetEnvironmentVariable($n, $null) }
        $env:GIT_CONFIG_GLOBAL = Join-Path $TestDrive 'gitconfig'
        $env:GIT_CONFIG_NOSYSTEM = '1'
        Set-Content -LiteralPath $env:GIT_CONFIG_GLOBAL -Value $script:Rule -NoNewline
        $global:CsaTestCalls = @(); $global:CsaTestWorks = ''
        $script:CsaSshRuleSaid = $false
        $script:Said = @()
        Mock Add-CsaInternalTodo { $script:Said += "${Title}: $Terminal" }
    }

    It 'does not stop the marketplace: <What>' -ForEach @(
        @{ What = 'git@';         Base = 'git@github.com:';       Of = 'https://github.com/' }
        @{ What = 'ssh://';       Base = 'ssh://git@github.com/'; Of = 'https://github.com/' }
        @{ What = 'a host alias'; Base = 'work-github:';          Of = 'https://github.com/' }
        @{ What = 'one organisation'; Base = 'git@github.com:CloudSecurityAlliance-Internal/'; Of = 'https://github.com/CloudSecurityAlliance-Internal/' }
    ) {
        $config = New-Rule $Base $Of
        Set-Content -LiteralPath $env:GIT_CONFIG_GLOBAL -Value $config -NoNewline
        (Add-CsaMarketplace $script:Repo).ExitCode | Should -Be 0
        $global:CsaTestCalls.Count | Should -Be 2
        $global:CsaTestCalls[1] | Should -BeLike "plugin marketplace add $($script:Repo) -> https://github.com/$($script:Repo).git as*"
        $script:Said.Count | Should -Be 1
        $script:Said[0] | Should -BeLike '*: git config --show-origin --get-regexp insteadof'
        Get-Content -Raw $env:GIT_CONFIG_GLOBAL | Should -Be $config
        foreach ($n in 'GIT_CONFIG_COUNT', 'GIT_CONFIG_KEY_0', 'GIT_CONFIG_VALUE_0') {
            [Environment]::GetEnvironmentVariable($n) | Should -BeNullOrEmpty
        }
    }

    It 'is explained once a run' {
        foreach ($r in 'one', 'two', 'three') { $null = Add-CsaMarketplace "CloudSecurityAlliance/$r" }
        $global:CsaTestCalls.Count | Should -Be 6
        $script:Said.Count | Should -Be 1
    }

    It 'is left alone when it works, and so is a mirror' {
        foreach ($case in @(@('', ''), @($script:Rule, 'git@*'), @($script:Mirror, 'https://mirror*'))) {
            Set-Content -LiteralPath $env:GIT_CONFIG_GLOBAL -Value $case[0] -NoNewline
            $global:CsaTestWorks = $case[1]; $global:CsaTestCalls = @()
            (Add-CsaMarketplace $script:Repo).ExitCode | Should -Be 0
            $global:CsaTestCalls.Count | Should -Be 1
        }
        $script:Said.Count | Should -Be 0
    }

    It 'does not go around a mirror that is broken' {
        foreach ($base in 'https://mirror.example/', '/srv/mirror/', 'C:/mirror/') {
            Set-Content -LiteralPath $env:GIT_CONFIG_GLOBAL -Value (New-Rule $base 'https://github.com/') -NoNewline
            $global:CsaTestCalls = @()
            $result = Add-CsaMarketplace $script:Repo
            $result.ExitCode | Should -Be 1
            "$($result.Output)" | Should -BeLike '*could not be cloned*'
            $global:CsaTestCalls.Count | Should -Be 1
        }
        $script:Said.Count | Should -Be 0
    }

    It 'keeps git settings already in the environment, and puts every one back' {
        $env:GIT_CONFIG_COUNT = '1'; $env:GIT_CONFIG_KEY_0 = 'user.name'; $env:GIT_CONFIG_VALUE_0 = 'Kept'
        $env:GIT_CONFIG_KEY_1 = 'not.counted'; $env:GIT_CONFIG_VALUE_1 = 'but theirs'
        (Add-CsaMarketplace $script:Repo).ExitCode | Should -Be 0
        $global:CsaTestCalls[1] | Should -BeLike '*-> https://*as Kept'
        "$env:GIT_CONFIG_COUNT $env:GIT_CONFIG_KEY_0 $env:GIT_CONFIG_VALUE_0" | Should -Be '1 user.name Kept'
        "$env:GIT_CONFIG_KEY_1 $env:GIT_CONFIG_VALUE_1" | Should -Be 'not.counted but theirs'
    }

    It 'never puts a git address in the debug log, since one can hold a password' {
        Set-Content -LiteralPath $env:GIT_CONFIG_GLOBAL -Value (New-Rule 'https://u:hunter2@mirror.example/' 'https://github.com/') -NoNewline
        $CsaLog = Join-Path $TestDrive 'debug.log'
        $script:Logged = @()
        Mock Write-CsaNativeLog { $script:Logged += ($PesterBoundParameters.Values | Out-String) }
        $null = Add-CsaMarketplace $script:Repo
        $script:Logged.Count | Should -BeGreaterThan 0
        "$($script:Logged)" | Should -Not -Match 'hunter2|mirror\.example'
    }

    It 'is handled at every place that adds a marketplace' {
        $code = @(Get-Content $script:Path | Where-Object { $_ -notmatch '^\s*#' })
        @($code -match 'claude plugin marketplace add').Count | Should -Be 2
        @($code -match '= Add-CsaMarketplace \$repo$').Count | Should -Be 2
    }
}
