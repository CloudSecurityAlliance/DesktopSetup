# Pester tests for #229 item 4 on Windows: the work tools name and join their apps as macOS does.
# macOS builds the same text with csa_labels in macos-work-tools.sh, and prints exactly:
#   Sign in to 1Password, Slack, Zoom, Google Chrome, and Microsoft Office
#   1) Core — 1Password, Slack, Zoom, Google Chrome, Microsoft Office, Git, GitHub CLI
#   2) Core + Developer — adds VS Code, AWS CLI, Wrangler
# (Windows writes "-" for macOS's "—": check-same-words.py records why.)
#
# Join-Labels, Select-Profile, Show-Summary and the two app lists are taken from the shipping
# script, and the menu and the summary are rendered with what they print captured, so a line
# that is never shown fails here whatever the source says. Everything they call is replaced;
# a new helper either function starts calling fails here as "not recognized", not silently.

BeforeAll {
    $script:Path = (Resolve-Path "$PSScriptRoot/../scripts/windows-work-tools.ps1").Path
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Path, [ref]$null, [ref]$errors)
    if ($errors) { throw "cannot parse $($script:Path): $($errors.Count) error(s)" }
    foreach ($name in 'Join-Labels', 'Select-Profile', 'Show-Summary') {
        $definition = $ast.Find({ param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
        if (-not $definition) { throw "$($script:Path) does not define $name" }
        . ([scriptblock]::Create($definition.Extent.Text))
    }
    $text = Get-Content -Raw $script:Path
    foreach ($name in 'CoreApps', 'DevWingetApps') {
        $list = [regex]::Match($text, "(?ms)^\`$$name = @\(.*?^\)").Value
        if (-not $list) { throw "$($script:Path) does not define `$$name" }
        . ([scriptblock]::Create($list))
    }

    # What the two functions call, so that each can be replaced by a Mock.
    function Write-Info { param([string]$Message) }
    function Write-Success { param([string]$Message) }
    function Write-CsaLog { param($Line, $Kind) }
    function Has-Command { param([string]$Name) }
    function Get-ToolVersion { param($Name, $Arg) }
    function Test-WingetInstalled { param([string]$Id) }
    function Invoke-NativeCapture { param([scriptblock]$Command) }
    function Invoke-NativeOutput { param([scriptblock]$Command) }

    # Shown once, matched case-sensitively: Pester's -Contain ignores case.
    $script:CoreSignIn = '  - Sign in to 1Password, Slack, Zoom, Google Chrome, and Microsoft Office'
    $script:SavedNonInteractive = $env:NONINTERACTIVE
}

AfterAll {
    if ($null -ne $script:SavedNonInteractive) { $env:NONINTERACTIVE = $script:SavedNonInteractive }
    else { Remove-Item env:NONINTERACTIVE -ErrorAction SilentlyContinue }
}

Describe 'The work tools name their apps as macOS does (#229)' {
    BeforeEach {
        $script:Shown = @()
        Mock Write-Host { $script:Shown += "$Object" }
        Mock Write-Info { $script:Shown += "==> $Message" }
        Mock Write-Success { $script:Shown += "==> $Message" }
        Mock Write-CsaLog {}
        Mock Has-Command { $false }
        Mock Get-ToolVersion { '1.0' }
        Mock Test-WingetInstalled { $false }
        Mock Invoke-NativeCapture { [pscustomobject]@{ Output = '' } }
        Mock Invoke-NativeOutput { 'set' }
        Mock Read-Host { '1' }
        Remove-Item env:NONINTERACTIVE -ErrorAction SilentlyContinue
    }

    It 'shows the menu with the apps named, ordered and joined as macOS does' {
        Select-Profile
        @($script:Shown | Where-Object { $_ -ceq '  1) Core - 1Password, Slack, Zoom, Google Chrome, Microsoft Office, Git, GitHub CLI' }).Count | Should -Be 1 -Because "it prints   1) Core - 1Password, Slack, Zoom, Google Chrome, Microsoft Office, Git, GitHub CLI"
        @($script:Shown | Where-Object { $_ -ceq '  2) Core + Developer - adds VS Code, AWS CLI, Wrangler' }).Count | Should -Be 1 -Because "it prints   2) Core + Developer - adds VS Code, AWS CLI, Wrangler"
    }

    It 'tells Core users to sign in to every core app, joined as macOS does' {
        $script:InstallDev = $false
        Show-Summary
        @($script:Shown | Where-Object { $_ -ceq $script:CoreSignIn }).Count | Should -Be 1 -Because "it prints the core sign-in line"
    }

    It 'tells Developer users the same, and calls the editor VS Code' {
        $script:InstallDev = $true
        Mock Test-WingetInstalled { $Id -eq 'Microsoft.VisualStudioCode' }
        Show-Summary
        @($script:Shown | Where-Object { $_ -ceq $script:CoreSignIn }).Count | Should -Be 1 -Because "it prints the core sign-in line"
        @($script:Shown | Where-Object { $_ -ceq '  VS Code ........... installed' }).Count | Should -Be 1 -Because "it prints   VS Code ........... installed"
    }

    It 'joins one app, or none, without a separator, even under strict mode' {
        Set-StrictMode -Version Latest
        try {
            Join-Labels @(@{ Label = 'Slack' }) ', and ' | Should -BeExactly 'Slack'
            Join-Labels @() ', and ' | Should -BeExactly ''
            Join-Labels $null ', and ' | Should -BeExactly ''
        } finally {
            Set-StrictMode -Off
        }
    }
}
