# Pester tests for #203 on Windows: the step that keeps AI conversation history for 90 days. The tool it
# runs, csa-history-retention.py, has its own tests in tests/test_history_retention.py. Here `uv`, the
# download and the settings are stand-ins; the last case runs the real tool on a throwaway home folder.

Describe '<_>: conversation history' -ForEach @('windows-ai-tools.ps1', 'windows-update.ps1') {
    BeforeAll {
        $script:Scripts = (Resolve-Path "$PSScriptRoot/../scripts").Path
        $script:Text = (Get-Content -Raw (Join-Path $script:Scripts $_)) -replace "`r`n", "`n"
        foreach ($name in 'Invoke-CsaHistoryTool', 'Show-CsaHistoryPreview', 'Setup-HistoryRetention', 'Invoke-NativeCapture') {
            $source = [regex]::Match($script:Text, "(?ms)^function $name \{.*?^\}").Value
            $source | Should -Not -BeNullOrEmpty
            . ([scriptblock]::Create($source))
        }
        $CsaRawBase = 'https://example.invalid/scripts'
        function Has-Command { param([string]$Name) $script:HasUv }
        function Write-CsaNativeLog { }
        function Write-Info { param([string]$Message) $script:Said += "INFO $Message" }
        function Write-Success { param([string]$Message) $script:Said += "DONE $Message" }
        function Write-Warn { param([string]$Message) $script:Said += "WARN $Message" }
        function Confirm-Step { param([string]$Message) $script:Asked += $Message; $script:Answer }
        function script:Row { param($Kind, $Client, $Text) [pscustomobject]@{ Kind = $Kind; Client = $Client; Text = $Text } }
    }

    BeforeEach {
        $script:HasUv = $true
        $script:Said = @()
        $script:Asked = @()
        $script:Calls = @()
        $script:Answer = $false
        $script:OldNonInteractive = $env:NONINTERACTIVE
        $env:NONINTERACTIVE = $null
        Mock Write-Host { $script:Said += "$Object" }
    }

    AfterEach { $env:NONINTERACTIVE = $script:OldNonInteractive }

    Context 'the questions' {
        BeforeEach {
            Mock Invoke-CsaHistoryTool {
                $script:Calls += ($ToolArgs -join ' ')
                if ($ToolArgs -contains '--raise') { return , @(Row 'done' 'Gemini CLI' 'now keeps conversations for 90 days') }
                return , @((Row 'done' 'Claude Code' 'now keeps conversations for 90 days'), (Row 'short' 'Gemini CLI' 'set to delete conversations after 7d'))
            }
        }

        It 'raises a shorter period after a yes' {
            $script:Answer = $true
            Setup-HistoryRetention
            $script:Asked | Should -Be 'Raise Gemini CLI to 90 days?'
            $script:Calls | Should -Be @('apply', 'apply --raise gemini')
            $script:Said | Should -Contain 'DONE Gemini CLI now keeps conversations for 90 days'
            $script:Said | Should -Contain 'WARN Gemini CLI: set to delete conversations after 7d'
        }

        It 'leaves it after a no' {
            Setup-HistoryRetention
            $script:Asked.Count | Should -Be 1
            $script:Calls | Should -Be 'apply'
        }

        It 'leaves it, and asks nothing, when nobody is there' {
            $env:NONINTERACTIVE = '1'
            $script:Answer = $true
            Setup-HistoryRetention
            $script:Asked.Count | Should -Be 0
            $script:Calls | Should -Be 'apply'
        }
    }

    Context 'when it cannot run' {
        It 'says so without uv' {
            $script:HasUv = $false
            Setup-HistoryRetention
            ($script:Said -join "`n") | Should -Match "WARN Couldn't check"
            { Show-CsaHistoryPreview } | Should -Not -Throw
        }

        It 'says so when the download fails, and leaves no file' {
            function uv { $global:LASTEXITCODE = 0; 'python' }
            Mock Invoke-WebRequest { $script:File = $OutFile; Set-Content -LiteralPath $OutFile 'half'; throw 'no network' }
            Setup-HistoryRetention
            ($script:Said -join "`n") | Should -Match "WARN Couldn't check"
            Test-Path -LiteralPath $script:File | Should -BeFalse
        }
    }

    It 'runs the real tool: the plan writes nothing, the step sets 90 days, and the file is removed' {
        $python = @(Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue |
            Where-Object { $_.Source -notlike '*WindowsApps*' })[0].Source
        $python | Should -Not -BeNullOrEmpty
        $script:Python = $python
        function uv { $global:LASTEXITCODE = 0; $script:Python }
        Mock Invoke-WebRequest { $script:File = $OutFile; Copy-Item (Join-Path $script:Scripts 'csa-history-retention.py') $OutFile }
        $homeDir = Join-Path $TestDrive "home $([guid]::NewGuid())"
        $null = New-Item -ItemType Directory (Join-Path $homeDir '.claude')
        $old = @{ HOME = $env:HOME; USERPROFILE = $env:USERPROFILE; CLAUDE_CONFIG_DIR = $env:CLAUDE_CONFIG_DIR }
        try {
            $env:HOME = $homeDir
            $env:USERPROFILE = $homeDir
            $env:CLAUDE_CONFIG_DIR = $null
            $settings = Join-Path $homeDir '.claude/settings.json'
            Show-CsaHistoryPreview
            Test-Path -LiteralPath $settings | Should -BeFalse
            ($script:Said -join "`n") | Should -Match 'Claude Code: deletes conversations after 30 days'
            Setup-HistoryRetention
            (Get-Content -Raw -LiteralPath $settings | ConvertFrom-Json).cleanupPeriodDays | Should -Be 90
            ($script:Said -join "`n") | Should -Match 'DONE Claude Code now keeps'
            Test-Path -LiteralPath $script:File | Should -BeFalse
        } finally {
            foreach ($name in $old.Keys) { [Environment]::SetEnvironmentVariable($name, $old[$name]) }
        }
    }
}
