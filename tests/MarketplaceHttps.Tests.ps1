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

    # Every fixture file is written through this (#258). Under Windows PowerShell 5.1, a file in
    # %TEMP% rewritten or read straight after it was written fails now and then with "Stream was
    # not readable" or "being used by another process": something, most likely the real-time
    # scanner, holds the new file open for a moment. Measured on Windows 11 with Defender on,
    # 2026-12-24: plain Set-Content failed 2 in 1,000 write-write-read cycles under 5.1 (0 under
    # pwsh 7). This write then waits until an exclusive open succeeds, so nothing holds the file
    # when git or the script reads it, and it failed 0 in 1,000 under both.
    function script:Set-TestFile {
        param([string]$Path, [string]$Value)
        $deadline = [DateTime]::UtcNow.AddSeconds(5)
        while ($true) {
            try {
                [System.IO.File]::WriteAllText($Path, $Value)
                $held = [System.IO.File]::Open($Path, 'Open', 'ReadWrite', 'None')
                $held.Dispose()
                return
            } catch [System.IO.IOException] {
                if ([DateTime]::UtcNow -gt $deadline) { throw }
                Start-Sleep -Milliseconds 20
            }
        }
    }
    # An alias outranks a function, so one named claude would send these calls to the real CLI.
    $script:SavedAlias = Get-Alias claude -ErrorAction SilentlyContinue
    if ($script:SavedAlias) { Remove-Item alias:claude -Force }
    $script:SavedClaude = ${function:claude}
    function global:claude {
        $to = "$(git ls-remote --get-url "https://github.com/$($args[3]).git")"
        $global:CsaTestCalls += "$args -> $to as $(git config user.name)"
        $works = ($to -like 'https://github.com/*') -or ($global:CsaTestWorks -and $to -like $global:CsaTestWorks)
        if (-not $works) { "fatal: '$to' could not be cloned" }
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
    if ($script:SavedAlias) { Set-Alias claude $script:SavedAlias.Definition -Scope Global }
    foreach ($n in $script:Names) { [Environment]::SetEnvironmentVariable($n, $script:SavedEnv[$n]) }
}

Describe '<_>: a leftover SSH rule' -ForEach @('windows-ai-tools.ps1', 'windows-plugins.ps1', 'windows-update.ps1') {
    BeforeAll {
        $script:Path = (Resolve-Path "$PSScriptRoot/../scripts/$_").Path
        foreach ($text in (Get-FunctionClosure -Path $script:Path -Roots @('Add-CsaMarketplace'))) {
            . ([scriptblock]::Create($text))
        }
        $CsaLog = $null
        . ([scriptblock]::Create([regex]::Match((Get-Content -Raw $script:Path), '(?ms)^\$CsaSecretPatterns = @\(.*?^\)').Value))
    }

    BeforeEach {
        foreach ($n in $script:Names) { [Environment]::SetEnvironmentVariable($n, $null) }
        $env:GIT_CONFIG_GLOBAL = Join-Path $TestDrive 'gitconfig'
        $env:GIT_CONFIG_NOSYSTEM = '1'
        Set-TestFile $env:GIT_CONFIG_GLOBAL $script:Rule
        $global:CsaTestCalls = @(); $global:CsaTestWorks = ''
        $script:CsaSshRuleSaid = $false
        $script:Said = @()
        Mock Add-CsaInternalTodo { $script:Said += "${Title}: $Terminal" }
    }

    It 'does not stop the marketplace: <What>' -ForEach @(
        @{ What = 'git@';         Base = 'git@github.com:';       Of = 'https://github.com/' }
        @{ What = 'ssh://';       Base = 'ssh://git@github.com/'; Of = 'https://github.com/' }
        @{ What = 'port 443';     Base = 'ssh://git@ssh.github.com:443/'; Of = 'https://github.com/' }
        @{ What = 'one organisation'; Base = 'git@github.com:CloudSecurityAlliance-Internal/'; Of = 'https://github.com/CloudSecurityAlliance-Internal/' }
    ) {
        $config = New-Rule $Base $Of
        Set-TestFile $env:GIT_CONFIG_GLOBAL $config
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
            Set-TestFile $env:GIT_CONFIG_GLOBAL $case[0]
            $global:CsaTestWorks = $case[1]; $global:CsaTestCalls = @()
            (Add-CsaMarketplace $script:Repo).ExitCode | Should -Be 0
            $global:CsaTestCalls.Count | Should -Be 1
        }
        $script:Said.Count | Should -Be 0
    }

    It 'does not go around a mirror that is broken' {
        foreach ($base in 'https://mirror.example/', '/srv/mirror/', 'C:/mirror/', 'ssh://git@mirror.example/', 'git@mirror.example:', 'work-github:', 'ssh://git@github.com.example/') {
            Set-TestFile $env:GIT_CONFIG_GLOBAL (New-Rule $base 'https://github.com/')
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

    It 'does not put a password from a git address in the debug log' {
        Set-TestFile $env:GIT_CONFIG_GLOBAL (New-Rule 'https://u:hunter2@mirror.example/' 'https://github.com/')
        $CsaLog = Join-Path $TestDrive 'debug.log'
        Set-TestFile $CsaLog "`r`n"   # so that the header, which needs icacls, is not written
        $null = Add-CsaMarketplace $script:Repo
        $log = Get-Content -Raw $CsaLog
        $log | Should -Match 'u:<redacted>@mirror\.example.* could not be cloned'
        $log | Should -Not -Match 'hunter2'
        # The address git resolved is not there at all: only the failed add named it.
        @([regex]::Matches($log, 'mirror\.example')).Count | Should -Be 1
    }

    It 'is handled at every place that adds a marketplace' {
        $code = @(Get-Content $script:Path | Where-Object { $_ -notmatch '^\s*#' })
        @($code -match 'claude plugin marketplace add').Count | Should -Be 2
        @($code -match '= Add-CsaMarketplace \$repo$').Count | Should -Be 2
    }
}

Describe '<_>: a password in an address' -ForEach @('windows-ai-tools.ps1', 'windows-plugins.ps1', 'windows-update.ps1', 'windows-work-tools.ps1', 'clone-and-claude.ps1') {
    It 'is redacted, and nothing else in the line is' {
        $text = Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/$_").Path
        . ([scriptblock]::Create([regex]::Match($text, '(?ms)^\$CsaSecretPatterns = @\(.*?^\)').Value))
        foreach ($case in @(
            @("fatal: 'https://user:hunter2@mirror.example/a.git/': ssh://git@github.com:22/a at 10:30", "fatal: 'https://user:<redacted>@mirror.example/a.git/': ssh://git@github.com:22/a at 10:30"),
            @('https://user:hunter2-access_token=1@mirror.example/a', 'https://user:<redacted>@mirror.example/a'),
            @('https://mirror.example:8443?owner=dev@example.org', 'https://mirror.example:8443?owner=dev@example.org'),
            @("fatal: unable to access 'https://demo-token@mirror.example/r.git/': 403", "fatal: unable to access 'https://<redacted>@mirror.example/r.git/': 403"),
            @("http://demo-token:@mirror.example/r and https://demo-token:x-oauth-basic@github.com/o/r", "http://<redacted>:@mirror.example/r and https://<redacted>:<redacted>@github.com/o/r"),
            @("https://git@github.com/o/r https://github.com/o/r/@v1 ssh://deploy@mirror.example/r", "https://git@github.com/o/r https://github.com/o/r/@v1 ssh://deploy@mirror.example/r"),
            @("https://registry.npmjs.org/@openai/codex for dev@example.org", "https://registry.npmjs.org/@openai/codex for dev@example.org"),
            @("HTTPS://demo-token@mirror.example/r HTTP://demo-token:X-OAUTH-BASIC@mirror.example/r", "HTTPS://<redacted>@mirror.example/r HTTP://<redacted>:<redacted>@mirror.example/r"),
            @("https://git/@scope/pkg https://example.com,dev@example.org", "https://git/@scope/pkg https://example.com,dev@example.org"),
            @("['https://example.com','dev@example.org']", "['https://example.com','dev@example.org']"),
            @('["https://example.com","dev@example.org"]', '["https://example.com","dev@example.org"]')
        )) {
            $out = $case[0]
            foreach ($pattern in $CsaSecretPatterns) { $out = [regex]::Replace($out, $pattern, '${keep}<redacted>', 'IgnoreCase') }
            $out | Should -Be $case[1]
        }
    }
}
