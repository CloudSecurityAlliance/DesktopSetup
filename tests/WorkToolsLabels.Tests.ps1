# Pester tests for #229 item 4 on Windows: the work tools name and join their apps as macOS does.
# macOS builds the same text with csa_labels in macos-work-tools.sh, and prints exactly:
#   Sign in to 1Password, Slack, Zoom, Google Chrome, and Microsoft Office
#   1) Core — 1Password, Slack, Zoom, Google Chrome, Microsoft Office, Git, GitHub CLI
#   2) Core + Developer — adds VS Code, AWS CLI, Wrangler
# (Windows writes "-" for macOS's "—": check-same-words.py records why.)
# tests/test_work_tools_labels.py renders macOS's menu and summary and requires these same lines
# there, read from this file, so neither platform's text can change alone.
#
# Join-Labels, Select-Profile, Show-Summary and the two app lists are taken from the shipping
# script's syntax tree. The menu and the summary are rendered, and what they print is read
# from the information stream Write-Host writes to (6), as the console shows it, so a
# line that is never shown - not printed, printed only sometimes, or printed and suppressed -
# fails here whatever the source says. What they call is replaced; a new helper either
# function starts calling fails here as "not recognized", not silently.

BeforeAll {
    # First, so that AfterAll restores it even when the setup below throws.
    $script:SavedNonInteractive = $env:NONINTERACTIVE

    $script:Path = (Resolve-Path "$PSScriptRoot/../scripts/windows-work-tools.ps1").Path
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Path, [ref]$null, [ref]$errors)
    if ($errors) { throw "cannot parse $($script:Path): $($errors.Count) error(s)" }
    foreach ($name in 'Join-Labels', 'Select-Profile', 'Show-Summary', 'Show-Preflight') {
        $definition = $ast.Find({ param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
        if (-not $definition) { throw "$($script:Path) does not define $name" }
        . ([scriptblock]::Create($definition.Extent.Text))
    }
    # The lists' own top-level assignments, however they are spaced.
    foreach ($name in 'CoreApps', 'DevWingetApps') {
        $assignment = $ast.Find({ param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $node.Parent -eq $ast.EndBlock -and
            $node.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $node.Left.VariablePath.UserPath -eq $name }, $false)
        if (-not $assignment) { throw "$($script:Path) does not assign `$$name at the top level" }
        . ([scriptblock]::Create($assignment.Extent.Text))
    }

    # What the two functions call, so that each can be replaced by a Mock.
    function Write-Info { param([string]$Message) }
    function Write-Success { param([string]$Message) }
    function Write-CsaLog { param($Line, $Kind) }
    function Has-Command { param([string]$Name) }
    function Get-ToolVersion { param([string]$Command, [string[]]$Arguments) }
    # The stand-in takes the shipping helper's parameters, so a filter on them means what it says.
    $realVersion = $ast.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-ToolVersion' }, $true)
    $realParams = @($realVersion.Body.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) -join ','
    if ($realParams -ne 'Command,Arguments') { throw "Get-ToolVersion takes ($realParams) now: update its stand-in" }
    function Test-WingetInstalled { param([string]$Id) }
    function Invoke-NativeCapture { param([scriptblock]$Command) }
    function Invoke-NativeOutput { param([scriptblock]$Command) }
    function Get-NpmForecast { }

    # The lines a function showed, as the console would: Write-Host's records (tagged PSHOST;
    # Write-Information's are hidden by default), a -NoNewline write joined to the next one,
    # and whatever it wrote to the pipeline, which the console prints too.
    function script:Get-Shown {
        param([scriptblock]$Run)
        $lines = New-Object System.Collections.Generic.List[string]
        $pending = ''
        foreach ($record in @(& $Run 6>&1)) {
            if ($record -isnot [System.Management.Automation.InformationRecord]) {
                # Pipeline output ends its line, after any -NoNewline text before it.
                foreach ($line in (($pending + "$record") -split '\r?\n')) { $lines.Add($line) }
                $pending = ''
                continue
            }
            if ($record.Tags -notcontains 'PSHOST') { continue }
            $pending += "$($record.MessageData)"
            if (-not ($record.MessageData -is [System.Management.Automation.HostInformationMessage] -and
                      $record.MessageData.NoNewLine)) {
                foreach ($line in ($pending -split '\r?\n')) { $lines.Add($line) }
                $pending = ''
            }
        }
        if ($pending) { foreach ($line in ($pending -split '\r?\n')) { $lines.Add($line) } }
        return ,$lines.ToArray()
    }

    $script:CoreSignIn = '  - Sign in to 1Password, Slack, Zoom, Google Chrome, and Microsoft Office'
    $script:EditorLine = '  VS Code ........... installed'
    # Where the menu asked for its answer, among the lines shown.
    $script:Prompt = '<<the profile prompt>>'
}

AfterAll {
    if ($null -ne $script:SavedNonInteractive) { $env:NONINTERACTIVE = $script:SavedNonInteractive }
    else { Remove-Item env:NONINTERACTIVE -ErrorAction SilentlyContinue }
}

Describe 'The work tools name their apps as macOS does (#229)' {
    BeforeEach {
        # Write-Info and Write-Success print through Write-Host in the script too.
        Mock Write-Info { Write-Host "==> $Message" }
        Mock Write-Success { Write-Host "==> $Message" }
        Mock Write-CsaLog {}
        Mock Has-Command { $false }
        Mock Get-ToolVersion { '1.0' }
        Mock Test-WingetInstalled { $false }
        Mock Invoke-NativeCapture { [pscustomobject]@{ Output = '' } }
        Mock Invoke-NativeOutput { 'set' }
        Mock Read-Host { Write-Host $script:Prompt; '1' }
        Remove-Item env:NONINTERACTIVE -ErrorAction SilentlyContinue
    }

    # Each expected line is matched exactly once and case-sensitively: Pester's -Contain ignores case.
    It 'shows the menu with the apps named, ordered and joined as macOS does' {
        $shown = Get-Shown { Select-Profile }
        $core = '  1) Core - 1Password, Slack, Zoom, Google Chrome, Microsoft Office, Git, GitHub CLI'
        $dev = '  2) Core + Developer - adds VS Code, AWS CLI, Wrangler'
        @($shown | Where-Object { $_ -ceq $core }).Count | Should -Be 1 -Because 'the menu shows the core profile once, on its own line'
        @($shown | Where-Object { $_ -ceq $dev }).Count | Should -Be 1 -Because 'the menu shows the developer profile once, on its own line'
        [array]::IndexOf($shown, $core) | Should -BeLessThan ([array]::IndexOf($shown, $dev)) -Because 'option 1 comes first'
        [array]::IndexOf($shown, $dev) | Should -BeLessThan ([array]::IndexOf($shown, $script:Prompt)) -Because 'both options are on screen before the menu asks'
    }

    It 'tells <Profile> users, <Gh> and <Editor>, to sign in to every core app, joined as macOS does' -ForEach @(
        foreach ($profile in 'Core', 'Developer') {
            foreach ($gh in 'without gh', 'with gh') {
                foreach ($editor in 'VS Code missing', 'VS Code installed') {
                    @{ Profile = $profile; Dev = ($profile -eq 'Developer'); Gh = $gh; Editor = $editor }
                }
            }
        }
    ) {
        $script:InstallDev = $Dev
        if ($Gh -eq 'with gh') { Mock Has-Command { $Name -eq 'gh' } }
        $vsCode = $Editor -eq 'VS Code installed'
        if ($vsCode) { Mock Test-WingetInstalled { $Id -eq 'Microsoft.VisualStudioCode' } }
        $shown = Get-Shown { Show-Summary }
        @($shown | Where-Object { $_ -ceq $script:CoreSignIn }).Count | Should -Be 1 -Because 'the next steps name every core app once'
        $editorLines = @($shown | Where-Object { $_ -ceq $script:EditorLine }).Count
        $editorLines | Should -Be ([int]($Dev -and $vsCode)) -Because 'only the developer summary reports the editor, as VS Code, and only when it is installed'
    }

    It 'tells unattended Core users to sign in too' {
        $env:NONINTERACTIVE = '1'
        $script:InstallDev = $false
        $shown = Get-Shown { Show-Summary }
        @($shown | Where-Object { $_ -ceq $script:CoreSignIn }).Count | Should -Be 1 -Because 'an unattended run still ends with the next steps'
    }

    It 'joins one app, or none, and skips a missing entry, even under strict mode' {
        Set-StrictMode -Version Latest
        try {
            Join-Labels @(@{ Label = 'Slack' }) ', and ' | Should -BeExactly 'Slack'
            Join-Labels @() ', and ' | Should -BeExactly ''
            Join-Labels $null ', and ' | Should -BeExactly ''
            Join-Labels @(@{ Label = 'Slack' }, $null, @{ Label = 'Zoom' }) ', and ' | Should -BeExactly 'Slack, and Zoom'
        } finally {
            Set-StrictMode -Off
        }
    }
}

Describe 'The developer plan shows an installed CLI''s version, as macOS''s does (#229 item 8)' {
    BeforeEach {
        Mock Write-Info { Write-Host "==> $Message" }
        Mock Has-Command { $false }
        Mock Get-ToolVersion { 'aws-cli/2.31.0 Python/3.13.7 Windows/11 exe/AMD64' }
        Mock Test-WingetInstalled { $true }
        Mock Get-ItemPropertyValue { 1 }
        function Refresh-Path { }  # the plan refreshes PATH first (#238); these cases read no PATH
        Mock Get-NpmForecast { 'present' }
        $script:InstallDev = $true
    }
    AfterEach { $script:InstallDev = $false }

    # One AWS CLI row, whatever it says: two would contradict each other.
    function script:AwsRows { param([string[]]$Shown) @($Shown | Where-Object { $_ -match '^\s*AWS CLI\b' }) }

    It 'shows the AWS CLI''s version when aws is on PATH' {
        Mock Has-Command { $Name -eq 'aws' }
        $shown = Get-Shown { Show-Preflight }
        $shown -ccontains '  AWS CLI .... installed (aws-cli/2.31.0 Python/3.13.7 Windows/11 exe/AMD64)' | Should -BeTrue -Because '  AWS CLI .... installed (aws-cli/2.31.0 Python/3.13.7 Windows/11 exe/AMD64)'
        $shown -ccontains '  VS Code .... installed' | Should -BeTrue -Because '  VS Code .... installed'
        (AwsRows $shown).Count | Should -Be 1
        Should -Invoke Get-ToolVersion -ParameterFilter { $Command -eq 'aws' -and ($Arguments -join ' ') -ceq '--version' }
    }

    It 'says only installed when aws is not on PATH yet' {
        $shown = Get-Shown { Show-Preflight }
        $shown -ccontains '  AWS CLI .... installed' | Should -BeTrue -Because '  AWS CLI .... installed'
        (AwsRows $shown).Count | Should -Be 1
        Should -Invoke Get-ToolVersion -Times 0 -ParameterFilter { $Command -eq 'aws' }
    }

    It 'says install when the AWS CLI is not installed, whatever is on PATH' {
        Mock Has-Command { $Name -eq 'aws' }
        Mock Test-WingetInstalled { $Id -ne 'Amazon.AWSCLI' }
        $shown = Get-Shown { Show-Preflight }
        $shown -ccontains '  AWS CLI .... install via winget' | Should -BeTrue -Because '  AWS CLI .... install via winget'
        (AwsRows $shown).Count | Should -Be 1
    }

    It 'says only installed when aws prints no version' {
        Mock Has-Command { $Name -eq 'aws' }
        Mock Get-ToolVersion { $null }
        $shown = Get-Shown { Show-Preflight }
        $shown -ccontains '  AWS CLI .... installed' | Should -BeTrue -Because '  AWS CLI .... installed'
        (AwsRows $shown).Count | Should -Be 1
    }
}
