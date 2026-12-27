# Pester tests for #238: the plan and the run read the same PATH, and a program winget already had
# doesn't end the run. winget is a stand-in that exits as the real one was measured to (1.30, Windows 11,
# 2026-12-27): 0x8A15002B for `install` of a package that is installed and current.
#
# What this does not prove: anything about a real fnm, or a real broken PATH entry.

Describe '<_>: PATH during a run' -ForEach @('windows-ai-tools.ps1', 'windows-work-tools.ps1') {
    BeforeAll {
        $file = $_
        $text = (Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/$file").Path) -replace "`r`n", "`n"
        foreach ($name in 'Has-Command', 'Refresh-Path', 'Test-WingetInstallWorked', 'Use-ProgramFolder', 'Install-Node') {
            # Every definition, in order, so the last one wins here as it does in the script.
            foreach ($found in [regex]::Matches($text, "(?ms)^function $name \{.*?^\}")) { . ([scriptblock]::Create($found.Value)) }
        }
        function Write-Info { param($Message) }
        function Write-Warn { param($Message) }
        function Abort { param($Message) throw "ABORT: $Message" }
        function Invoke-NativeOutput { param($Call) }
        function Invoke-NativeShow { param($Call) & $Call }
        function winget { $global:LASTEXITCODE = $script:WingetExit }
        $savedPath = $env:PATH
        $savedProgramFiles = $env:ProgramFiles
    }
    AfterEach { $env:PATH = $savedPath; $env:ProgramFiles = $savedProgramFiles }

    It 'keeps a folder only this window has' {
        $env:PATH = "C:\fnm-node;$env:SystemRoot\system32"
        Refresh-Path
        ($env:PATH -split ';') | Should -Contain 'C:\fnm-node'
    }
    It 'puts new Machine folders first and new User folders last, once each, and keeps the order between' {
        $env:PATH = 'C:\mine;C:\Windows\;C:\tools'
        Refresh-Path -Machine 'c:\windows;C:\new;;C:\new\' -User 'C:\tools\;C:\Users\me\bin;C:\new'
        $env:PATH | Should -Be 'C:\new;C:\mine;C:\Windows\;C:\tools;C:\Users\me\bin'
    }
    It 'changes nothing when there is nothing new' {
        $env:PATH = 'C:\mine;C:\Windows'
        Refresh-Path -Machine 'C:\Windows' -User ''
        $env:PATH | Should -Be 'C:\mine;C:\Windows'
    }
    It 'starts the administrator step by its full path' {
        $text | Should -Not -Match 'Start-Process\s+(-FilePath\s+)?["'']?(powershell|pwsh)\b'
    }
    It 'refreshes before the plan reads anything' {
        $plan = [regex]::Match($text, '(?ms)^function Show-Preflight \{\n(.*?)\n').Groups[1].Value
        $plan | Should -Match '^\s*Refresh-Path\b'
    }
    It 'carries on when winget already has a current Node, and uses it from its folder' {
        $env:ProgramFiles = "$TestDrive\pf"
        $null = New-Item -ItemType Directory -Force "$TestDrive\pf\nodejs"
        Set-Content "$TestDrive\pf\nodejs\node.cmd" '@echo v24.0.0'
        $env:PATH = "$env:SystemRoot\system32"
        Mock Refresh-Path {}
        Mock Write-Warn {}
        $script:WingetExit = -1978335189
        { Install-Node } | Should -Not -Throw
        Has-Command node | Should -BeTrue
        Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -match 'not on your PATH' }
    }
    It 'still ends the run when the install really fails' {
        $env:PATH = "$env:SystemRoot\system32"
        Mock Refresh-Path {}
        $script:WingetExit = -1978335212
        { Install-Node } | Should -Throw '*Failed to install Node.js*'
    }
}

# PowerShell keeps the last definition and says nothing. A second Test-WingetInstalled in windows-work-tools.ps1
# replaced the first, and a failed install went unnoticed (found by the review of #272).
Describe 'every Windows script' {
    It '<Name> defines each function once' -ForEach @(Get-ChildItem "$PSScriptRoot/../scripts/*.ps1" | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } }) {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
        $names = $ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] } | ForEach-Object Name
        @($names | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name) | Should -BeNullOrEmpty
    }
}
