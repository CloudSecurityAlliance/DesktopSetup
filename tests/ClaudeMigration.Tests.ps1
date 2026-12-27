# Pester tests for #271 on Windows: the Claude Code a PC already has goes only once the new one runs. The
# macOS half, and what the real installer was measured to do, are in tests/test_claude_migration.py.
#
# What this does not prove: a real migration. The download hands back a stand-in installer, and winget and npm are
# stand-ins that remove a stand-in old copy.

Describe 'windows-ai-tools.ps1: moving Claude Code to the native installer' {
    BeforeAll {
        $text = (Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/windows-ai-tools.ps1").Path) -replace "`r`n", "`n"
        foreach ($name in 'Has-Command', 'Invoke-NativeOutput', 'Invoke-NativeShow', 'Invoke-NativeNpm', 'Migrate-Claude',
                          'Test-ClaudeRuns', 'Install-ClaudeNative', 'Install-Claude') {
            $found = [regex]::Match($text, "(?ms)^function $name \{.*?^\}")
            if (-not $found.Success) { throw "windows-ai-tools.ps1 does not define $name" }
            $code = $found.Value
            # A function named irm would not do: PowerShell runs its own alias first, so the real installer ran.
            if ($name -eq 'Install-ClaudeNative') {
                $code = $code -replace '\birm https://claude\.ai/install\.ps1\b', 'Get-StandInInstaller'
                if ($code -notmatch 'Get-StandInInstaller \| iex' -or $code -match '\b(irm|iwr|curl|https?:)') { throw 'the download was not replaced; not running the real installer' }
            }
            . ([scriptblock]::Create($code))
        }
        function Write-CsaNativeLog { }
        function Write-Info { param($Message) }
        function Write-Warn { param($Message) $script:Steps += 'warn' }
        function Add-CsaTodo { $script:Steps += 'todo'; $true }
        function Abort { param($Message) $script:Steps += 'abort'; throw "ABORT: $Message" }
        function Refresh-Path { }
        function Get-ToolVersion { '1' }
        function winget { $script:Steps += 'remove-old'; Remove-Item "$TestDrive\old\claude.cmd" -ErrorAction SilentlyContinue; $global:LASTEXITCODE = 0 }
        function npm { if ("$args" -match 'claude-code') { winget }; $global:LASTEXITCODE = 0 }
        function Get-StandInInstaller {
            $script:Steps += 'install'
            if ($script:Mode -eq 'offline') { throw 'no network' }
            if ($script:Mode -eq 'broken') { return '$null = 1' }
            $old = "$TestDrive\old\claude.cmd"
            if ($script:Mode -eq 'eats' -and (Test-Path $old)) { return "Remove-Item '$old'" }
            # curl.exe stands in for the new claude.exe: a real program that answers --version with 0.
            return "Set-StrictMode -Version Latest; Copy-Item '$env:SystemRoot\System32\curl.exe' '$env:USERPROFILE\.local\bin\claude.exe'"
        }
        $savedPath = $env:PATH; $savedProfile = $env:USERPROFILE
        # The user PATH is the machine's own, so the lines that change it are not run here.
        $body = ${function:Install-Claude}.ToString() -replace '(?s)    \$userPath = .*?\n    \}\n', ''
        Set-Item function:Install-Claude ([scriptblock]::Create($body))
    }
    BeforeEach {
        $env:USERPROFILE = "$TestDrive\home"; $new = "$TestDrive\home\.local\bin\claude.exe"
        Remove-Item "$TestDrive\home", "$TestDrive\old" -Recurse -Force -ErrorAction SilentlyContinue
        $null = New-Item -ItemType Directory -Force "$TestDrive\home\.local\bin", "$TestDrive\old"
        Set-Content "$TestDrive\old\claude.cmd" '@exit /b 0'
        $env:PATH = "$TestDrive\old;$env:SystemRoot\System32"
        $script:Steps = @()

    }
    AfterEach { $env:PATH = $savedPath; $env:USERPROFILE = $savedProfile }

    It 'removes the <From> copy after the new one runs' -ForEach @(@{ From = 'winget' }, @{ From = 'npm' }) {
        $script:Mode = 'works'; $script:claudeMigration = @($From)
        Install-Claude
        $script:Steps | Should -Be @('install', 'remove-old')
        Test-Path $new | Should -BeTrue
    }
    It 'keeps the old copy, with a to-do, when the download fails' {
        $script:Mode = 'offline'; $script:claudeMigration = @('winget')
        Install-Claude
        $script:Steps | Should -Be @('install', 'warn', 'warn', 'todo')
        Test-Path "$TestDrive\old\claude.cmd" | Should -BeTrue
    }
    It 'keeps the old copy when the installer says it worked and nothing runs' {
        $script:Mode = 'broken'; $script:claudeMigration = @('winget')
        Install-Claude
        $script:Steps | Should -Be @('install', 'install', 'warn', 'todo')
        Test-Path "$TestDrive\old\claude.cmd" | Should -BeTrue
    }
    It 'installs again when the installer removed the command it made' {
        $script:Mode = 'eats'; $script:claudeMigration = @('npm')
        Install-Claude
        $script:Steps | Should -Be @('install', 'install', 'remove-old')
        Test-Path $new | Should -BeTrue
    }
    It 'ends the run when there was no copy and the download fails' {
        Remove-Item "$TestDrive\old\claude.cmd"
        $script:Mode = 'offline'; $script:claudeMigration = @()
        { Install-Claude } | Should -Throw 'ABORT*'
    }
    It 'does nothing when Claude Code is there and came the right way' {
        $script:Mode = 'works'; $script:claudeMigration = @()
        Install-Claude
        $script:Steps | Should -BeNullOrEmpty
    }
}
