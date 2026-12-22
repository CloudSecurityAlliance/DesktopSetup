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
        function Write-CsaLog { }
        function Read-Host { param([string]$Prompt) $script:Asked += $Prompt; $script:Answer }
        function script:Row { param($Kind, $Client, $Text) [pscustomobject]@{ Kind = $Kind; Client = $Client; Text = $Text } }
    }

    BeforeEach {
        $script:HasUv = $true
        $script:Said = @()
        $script:Asked = @()
        $script:Calls = @()
        $script:Answer = ''
        $script:OldNonInteractive = $env:NONINTERACTIVE
        $env:NONINTERACTIVE = $null
        Mock Write-Host { $script:Said += "$Object" }
    }

    AfterEach { $env:NONINTERACTIVE = $script:OldNonInteractive }

    Context 'the questions' {
        BeforeEach {
            Mock Invoke-CsaHistoryTool {
                $script:Calls += ($ToolArgs -join ' ')
                if ($ToolArgs -contains '--raise') { return , @(Row 'done' 'Gemini CLI' 'now keeps conversations for at least 90 days') }
                return , @((Row 'done' 'Claude Code' 'now keeps conversations for at least 90 days'), (Row 'short' 'Gemini CLI' 'set to delete conversations after 7d'))
            }
        }

        It 'raises a shorter period after a yes' {
            $script:Answer = 'y'
            Setup-HistoryRetention
            $script:Asked | Should -Be 'Raise Gemini CLI to 90 days? [y/N]'
            $script:Calls | Should -Be @('apply', 'apply --raise gemini')
            $script:Said | Should -Contain 'DONE Gemini CLI now keeps conversations for at least 90 days'
            $script:Said | Should -Contain 'WARN Gemini CLI: set to delete conversations after 7d'
        }

        It 'leaves it after <Name>' -TestCases @(@{ Name = 'Enter'; Reply = '' }, @{ Name = 'a no'; Reply = 'n' }, @{ Name = 'end of input'; Reply = $null }) {
            param($Name, $Reply)
            $script:Answer = $Reply
            Setup-HistoryRetention
            $script:Asked.Count | Should -Be 1
            $script:Calls | Should -Be 'apply'
        }

        It 'leaves it, and asks nothing, when NONINTERACTIVE is <Value>' -TestCases @(@{ Value = '1' }, @{ Value = 'true' }) {
            param($Value)
            $env:NONINTERACTIVE = $Value
            $script:Answer = 'y'
            Setup-HistoryRetention
            $script:Asked.Count | Should -Be 0
            $script:Calls | Should -Be 'apply'
        }
    }

    Context 'when it cannot run' {
        It 'says so without Python, in the plan too' {
            $script:HasUv = $false
            Mock Get-Command { [pscustomobject]@{ Source = 'C:\Users\x\AppData\Local\Microsoft\WindowsApps\python.exe' } } -ParameterFilter { "$Name" -eq 'python' }
            Setup-HistoryRetention
            ($script:Said -join "`n") | Should -Match "WARN Couldn't check"
            Show-CsaHistoryPreview
            ($script:Said -join "`n") | Should -Match "what each client does now couldn't be checked"
        }

        It 'says so when the download fails, and leaves no file' {
            function uv { $global:LASTEXITCODE = 0; 'python' }
            Mock Invoke-WebRequest { $script:File = $OutFile; Set-Content -LiteralPath $OutFile 'half'; throw 'no network' }
            Setup-HistoryRetention
            ($script:Said -join "`n") | Should -Match "WARN Couldn't check"
            Test-Path -LiteralPath $script:File | Should -BeFalse
        }
    }

    It "reads uv's and the tool's output as UTF-8, and puts the console's own encoding back" {
        function uv { $global:LASTEXITCODE = 0; 'python' }
        Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile 'x' }
        Mock Invoke-NativeCapture { $script:During += [Console]::OutputEncoding.WebName; [pscustomobject]@{ ExitCode = 0; Output = 'python' } }
        $script:During = @()
        $original = [Console]::OutputEncoding
        try {
            [Console]::OutputEncoding = [System.Text.Encoding]::ASCII
            $null = Invoke-CsaHistoryTool @('plan')
            $script:During | Should -Be @('utf-8', 'utf-8')   # finding Python, then the tool
            [Console]::OutputEncoding.WebName | Should -Be 'us-ascii'
        } finally {
            [Console]::OutputEncoding = $original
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
        $old = @{ GEMINI_CLI_SYSTEM_SETTINGS_PATH = $env:GEMINI_CLI_SYSTEM_SETTINGS_PATH; GEMINI_CLI_HOME = $env:GEMINI_CLI_HOME; HOME = $env:HOME; USERPROFILE = $env:USERPROFILE; CLAUDE_CONFIG_DIR = $env:CLAUDE_CONFIG_DIR }
        try {
            $env:HOME = $homeDir
            $env:USERPROFILE = $homeDir
            $env:CLAUDE_CONFIG_DIR = $null
            $env:GEMINI_CLI_HOME = $null
            $env:GEMINI_CLI_SYSTEM_SETTINGS_PATH = Join-Path $homeDir 'system/settings.json'
            $settings = Join-Path $homeDir '.claude/settings.json'
            Show-CsaHistoryPreview
            Test-Path -LiteralPath $settings | Should -BeFalse
            ($script:Said -join "`n") | Should -Match 'Claude Code: deletes conversations after 30 days'
            Setup-HistoryRetention
            (Get-Content -Raw -LiteralPath $settings | ConvertFrom-Json).cleanupPeriodDays | Should -Be 90
            ($script:Said -join "`n") | Should -Match 'DONE Claude Code now keeps'
            Test-Path -LiteralPath $script:File | Should -BeFalse

            if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
                # A file only its owner may read, in a folder others may: replacing it must not open it.
                Set-Content -LiteralPath $settings '{"theme": "dark"}'
                $null = icacls $homeDir /grant '*S-1-1-0:(OI)(CI)R'
                $null = icacls $settings /inheritance:r /grant:r "$([Security.Principal.WindowsIdentity]::GetCurrent().Name):F"
                $LASTEXITCODE | Should -Be 0
                $before = (Get-Acl -LiteralPath $settings).Sddl
                Setup-HistoryRetention
                (Get-Content -Raw -LiteralPath $settings | ConvertFrom-Json).cleanupPeriodDays | Should -Be 90
                (Get-Acl -LiteralPath $settings).Sddl | Should -Be $before
            }
        } finally {
            foreach ($name in $old.Keys) { [Environment]::SetEnvironmentVariable($name, $old[$name]) }
        }
    }
}
