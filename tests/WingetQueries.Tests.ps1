# Pester tests for #268: a winget query that fails for a moment is asked again, and is never read as
# "not installed". `winget` is a stand-in that fails as the real one was measured to: exit
# 0x8A150001, with no output. The real "no such package" is 0x8A150014.
#
# What this does not prove: how often the real winget fails, or that a retry always gets past it.

Describe '<_>: a winget query' -ForEach @('windows-ai-tools.ps1', 'windows-plugins.ps1', 'windows-update.ps1', 'windows-work-tools.ps1') {
    BeforeAll {
        $text = (Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/$_").Path) -replace "`r`n", "`n"
        . ([scriptblock]::Create([regex]::Match($text, '(?ms)^function Invoke-NativeOutput \{.*?^\}').Value))
        function Write-CsaNativeLog { }
        # Plays $script:Exits in order, then repeats the last one.
        function winget {
            $i = [Math]::Min($script:Calls, $script:Exits.Count - 1); $script:Calls++
            $global:LASTEXITCODE = $script:Exits[$i]
            if ($script:Exits[$i] -eq 0) { 'Claude Anthropic.Claude 1.2.3 winget' }
        }
    }
    BeforeEach { $script:Calls = 0; Mock Start-Sleep { } }

    It 'is asked again after an internal error, and the answer is used' {
        $script:Exits = @(-1978335231, -1978335231, 0)
        Invoke-NativeOutput { winget list --id Anthropic.Claude } | Should -Match 'Anthropic.Claude'
        $script:Calls | Should -Be 3
    }
    It 'is asked once when the package is not installed' {
        $script:Exits = @(-1978335212)
        Invoke-NativeOutput { winget list --id Anthropic.Claude } | Should -BeNullOrEmpty
        $script:Calls | Should -Be 1
        $LASTEXITCODE | Should -Be -1978335212
    }
    It 'gives up after four tries' {
        $script:Exits = @(-1978335231)
        Invoke-NativeOutput { winget list --id Anthropic.Claude } | Should -BeNullOrEmpty
        $script:Calls | Should -Be 4
        $LASTEXITCODE | Should -Be -1978335231
    }
}

Describe 'windows-ai-tools.ps1: what winget is asked about' {
    BeforeAll {
        $text = (Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/windows-ai-tools.ps1").Path) -replace "`r`n", "`n"
        foreach ($name in 'Get-WingetVersion', 'Test-ClaudeDesktop', 'Install-ClaudeDesktop') {
            $source = [regex]::Match($text, "(?ms)^function $name \{.*?^\}").Value
            if ($source) { . ([scriptblock]::Create($source)) }
        }
        function Invoke-NativeOutput { param([scriptblock]$Call) $script:Answer }
        function winget { $global:LASTEXITCODE = 0; $script:Answer }
        function Get-AppxPackage { param($Name) if ($script:Msix -and $Name -eq 'Claude') { 'Claude' } }
        function Write-Info { param($Message) $script:Said += $Message }
        function Write-Warn { param($Message) $script:Said += $Message }
        function Add-CsaTodo { $true }
        $script:WasNonInteractive = $env:NONINTERACTIVE
    }
    BeforeEach { $script:Said = @(); $script:Msix = $false; $env:NONINTERACTIVE = '1' }
    AfterEach { $env:NONINTERACTIVE = $script:WasNonInteractive }

    It 'reads the version in "> 8.12.50.20" as 8.12.50.20' {
        $script:Answer = '1Password AgileBits.1Password > 8.12.50.20 winget'
        Get-WingetVersion 'AgileBits.1Password' | Should -Be '8.12.50.20'
        $script:Answer = 'Claude Anthropic.Claude 19.39161.4.0 19.39161.7 winget'
        Get-WingetVersion 'Anthropic.Claude' | Should -Be '19.39161.4.0'
    }
    It 'does not install Claude Desktop over the one Windows has, when winget gives no answer' {
        $script:Answer = $null; $script:Msix = $true
        Install-ClaudeDesktop
        $script:Said | Should -Be 'Claude Desktop already installed; skipping'
    }
    It 'does not take Claude Code for Claude Desktop' {
        $script:Answer = 'Claude Code Anthropic.ClaudeCode 2.1.358 winget'
        Install-ClaudeDesktop
        "$($script:Said)" | Should -Match 'needs administrator permission'
    }
    It 'still goes on to install it where it is missing' {
        $script:Answer = $null
        Install-ClaudeDesktop
        "$($script:Said)" | Should -Match 'needs administrator permission'
    }
}
