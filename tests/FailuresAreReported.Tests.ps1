# Pester tests for how the Windows scripts end when something went wrong (#154, #156): a CSA setup
# that throws is named in the closing to-do list, and a Claude Desktop that has never been opened
# is mentioned. The macOS half is tests/test_failures_are_reported.py.
#
# What this does not prove: where Claude Desktop keeps its data on a real Windows machine, or how
# a real setup script fails. One that warns and RETURNS, rather than throwing, is not seen here at
# all; that is the setup scripts' half, in the gate repo. Both are on #184's list.

BeforeAll {
    # The text of every function reachable from $Roots, in definition order - the transitive
    # closure NativeWrappers.Tests.ps1 uses, for the reason it gives (#132). Returned as text
    # because a function dot-sourced inside this helper would vanish with its scope; each
    # Describe dot-sources the result into its own.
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
            $calls = $byName[$name].Body.FindAll(
                { $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)
            foreach ($call in $calls) {
                $called = $call.GetCommandName()
                if ($called -and $byName.ContainsKey($called) -and -not $needed.Contains($called)) {
                    $queue.Enqueue($called)
                }
            }
        }
        $texts = @()
        foreach ($definition in $definitions) {
            if ($needed.Contains($definition.Name)) { $texts += $definition.Extent.Text }
        }
        return $texts
    }

    # Three setups; the second dies.
    $script:Setups = @{
        'csa-one-setup.ps1'   = '$global:Ran += "one"'
        'csa-two-setup.ps1'   = '$global:Ran += "two"; throw "it broke"'
        'csa-three-setup.ps1' = '$global:Ran += "three"'
    }
    # Wrappers the session already had, put back at the end.
    $script:SavedGh = ${function:gh}
    $script:SavedWinget = ${function:winget}
    function global:gh {
        $flat = @(); foreach ($a in $args) { foreach ($x in @($a)) { $flat += "$x" } }
        $global:LASTEXITCODE = 0
        $leaf = ($flat[1] -split '/')[-1]
        if ($leaf -eq 'internal-setup') { return @($global:GhSetups.Keys) }
        if ($global:GhSetups.ContainsKey($leaf)) {
            return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($global:GhSetups[$leaf]))
        }
    }
    function global:winget { $global:WingetCalls += ($args -join ' '); $global:LASTEXITCODE = 0; $global:WingetText }
}

AfterAll {
    Remove-Item function:gh, function:winget -ErrorAction SilentlyContinue
    if ($script:SavedGh) { Set-Item function:global:gh $script:SavedGh }
    if ($script:SavedWinget) { Set-Item function:global:winget $script:SavedWinget }
    Remove-Variable GhSetups, Ran, WingetText, WingetCalls -Scope Global -ErrorAction SilentlyContinue
}

Describe '<_>: a failure reaches the end of the run' -ForEach @('windows-ai-tools.ps1', 'windows-plugins.ps1', 'windows-update.ps1') {
    BeforeAll {
        foreach ($text in (Get-FunctionClosure -Path "$PSScriptRoot/../scripts/$_" -Roots @('Invoke-CSAInternalSetup'))) {
            . ([scriptblock]::Create($text))
        }
        # Only windows-ai-tools.ps1 defines it, and nothing the loop calls names it as a command.
        if (-not (Get-Command Add-CsaTodo -ErrorAction SilentlyContinue)) {
            function script:Add-CsaTodo { param($Order, $Title, $InClaude, $Terminal) $false }
        }
        $CSA_MCP_GATE_REPO = 'example/gate'
        $CSA_INTERNAL_SETUPS = @('csa-one-setup.ps1', 'csa-two-setup.ps1', 'csa-three-setup.ps1')
        $CsaPythonPreferred = '3.14'
        $CsaLog = $null
        $script:SavedAppData = $env:APPDATA, $env:LOCALAPPDATA
    }

    AfterAll { $env:APPDATA, $env:LOCALAPPDATA = $script:SavedAppData }

    BeforeEach {
        $global:Ran = @(); $global:WingetCalls = @(); $global:WingetText = ''
        $global:GhSetups = $script:Setups.Clone()
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $env:APPDATA = Join-Path $root 'Roaming'; $env:LOCALAPPDATA = Join-Path $root 'Local'
        $null = New-Item -ItemType Directory -Path $env:APPDATA, $env:LOCALAPPDATA -Force
        Mock Write-Warn {}
        Mock Write-Info {}
        Mock Add-CsaTodo { $true }
    }

    It 'names the setup that threw, first in the list, and still runs the ones after it' {
        Invoke-CSAInternalSetup
        $global:Ran | Should -Be @('one', 'two', 'three')
        Should -Invoke Add-CsaTodo -Times 1 -Exactly
        Should -Invoke Add-CsaTodo -Times 1 -Exactly -ParameterFilter { $Order -eq 5 -and $Title -like 'Finish setting up csa-two:*' }
    }

    It 'warns instead when the script keeps no list' {
        Mock Add-CsaTodo { $false }
        Invoke-CSAInternalSetup
        Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like 'Finish setting up csa-two:*' }
    }

    It 'says nothing when every setup finished' {
        $global:GhSetups['csa-two-setup.ps1'] = '$global:Ran += "two"'
        Invoke-CSAInternalSetup
        $global:Ran | Should -Be @('one', 'two', 'three')
        Should -Invoke Add-CsaTodo -Times 0 -Exactly
        Should -Invoke Write-Warn -Times 0 -Exactly
    }

    It 'mentions a Claude Desktop that is installed and was never opened' {
        $global:WingetText = 'Claude  Anthropic.Claude  1.0'
        Show-ClaudeDesktopFirstRun
        Should -Invoke Add-CsaTodo -Times 1 -Exactly -ParameterFilter { $Order -eq 15 -and $Title -like 'Open Claude Desktop once*' }
        $global:WingetCalls | Should -BeLike '*--exact*'
    }

    It 'does not end the run when Windows gives no data folders' {
        $env:APPDATA = $null; $env:LOCALAPPDATA = $null
        { Show-ClaudeDesktopFirstRun } | Should -Not -Throw
        Should -Invoke Add-CsaTodo -Times 0 -Exactly
    }

    It 'neither ends the run nor guesses when a data folder is on a drive that is not there' {
        $global:WingetText = 'Claude  Anthropic.Claude  1.0'
        $env:APPDATA = 'Q:\Roaming'; $env:LOCALAPPDATA = 'Q:\Local'
        $ErrorActionPreference = 'Stop'
        { Show-ClaudeDesktopFirstRun } | Should -Not -Throw
        Should -Invoke Add-CsaTodo -Times 0 -Exactly
    }

    It 'says nothing when Desktop is not installed' {
        Show-ClaudeDesktopFirstRun
        Should -Invoke Add-CsaTodo -Times 0 -Exactly
    }

    It 'says nothing once Desktop has been opened, wherever it keeps its data' {
        $global:WingetText = 'Claude  Anthropic.Claude  1.0'
        $roaming = Join-Path $env:APPDATA 'Claude'
        $null = New-Item -ItemType Directory -Path $roaming -Force
        Show-ClaudeDesktopFirstRun
        Remove-Item $roaming
        $null = New-Item -ItemType Directory -Path (Join-Path $env:LOCALAPPDATA 'Packages/Claude_abc/LocalCache/Roaming/Claude') -Force
        Show-ClaudeDesktopFirstRun
        Should -Invoke Add-CsaTodo -Times 0 -Exactly
        $global:WingetCalls.Count | Should -Be 0
    }

    Context 'under a profile folder with square brackets in its name (#224)' {
        BeforeEach {
            # Created through .NET: the brackets are the point, and no cmdlet may read them as a pattern.
            $root = Join-Path $TestDrive ('[CSA] ' + [guid]::NewGuid().ToString('N'))
            $env:APPDATA = Join-Path $root 'Roaming'; $env:LOCALAPPDATA = Join-Path $root 'Local'
            $null = [System.IO.Directory]::CreateDirectory($env:APPDATA)
            $null = [System.IO.Directory]::CreateDirectory($env:LOCALAPPDATA)
            $global:WingetText = 'Claude  Anthropic.Claude  1.0'
        }

        It 'still mentions a Desktop that was never opened' {
            Show-ClaudeDesktopFirstRun
            Should -Invoke Add-CsaTodo -Times 1 -Exactly -ParameterFilter { $Order -eq 15 }
        }

        It 'says nothing once Desktop has been opened, in either place' {
            $roaming = [System.IO.Directory]::CreateDirectory((Join-Path $env:APPDATA 'Claude'))
            Show-ClaudeDesktopFirstRun
            $roaming.Delete()
            $null = [System.IO.Directory]::CreateDirectory((Join-Path $env:LOCALAPPDATA 'Packages\Claude_abc\LocalCache\Roaming\Claude'))
            Show-ClaudeDesktopFirstRun
            Should -Invoke Add-CsaTodo -Times 0 -Exactly
            $global:WingetCalls.Count | Should -Be 0
        }
    }
}

Describe 'windows-ai-tools.ps1: the real to-do list' {
    BeforeAll {
        foreach ($text in (Get-FunctionClosure -Path "$PSScriptRoot/../scripts/windows-ai-tools.ps1" -Roots @('Add-CsaInternalTodo', 'Add-CsaTodo', 'Show-CsaTodoList', 'Show-Summary'))) {
            . ([scriptblock]::Create($text))
        }
        $CsaLog = $null
        $script:SavedTodo = $env:CSA_TODO_FILE
    }

    AfterAll { if ($script:SavedTodo) { $env:CSA_TODO_FILE = $script:SavedTodo } else { Remove-Item env:CSA_TODO_FILE -ErrorAction SilentlyContinue } }

    BeforeEach {
        $env:CSA_TODO_FILE = Join-Path $TestDrive 'todo.tsv'
        $script:Shown = @()
        Mock Write-Host { $script:Shown += "$Object" }
        Mock Write-Warn {}
    }

    It 'shows the stopped setup before the sign-in it had already added' {
        $null = Add-CsaTodo 20 'Sign in to two' '-' '-'
        Add-CsaInternalTodo 5 'Finish setting up csa-two: setup stopped partway'
        Show-CsaTodoList
        @($script:Shown | Where-Object { $_ -match '^  \d\. ' }) | Should -Be @('  1. Finish setting up csa-two: setup stopped partway', '  2. Sign in to two')
        Should -Invoke Write-Warn -Times 0 -Exactly
    }

    It 'prints each of the summary''s own steps when the list cannot be written' {
        $env:CSA_TODO_FILE = Join-Path $TestDrive 'no-such-folder/todo.tsv'
        Mock Has-Command { $Name -eq 'gh' }
        Mock Get-ToolVersion { '1' }
        Mock Find-UsablePython {}
        Mock Test-ChatGptDesktop { $false }
        Mock Test-GeminiDesktop { $false }
        Mock Test-CopilotDesktop { $false }
        Mock Invoke-NativeQuiet { 1 }
        Mock Invoke-NativeOutput {}
        Mock Write-Success {}
        Mock Write-Info {}
        # Whether it is needed is tests/OnePasswordTodo.Tests.ps1's question; here it is.
        Mock Test-Needs1PasswordIntegration { $true }
        Show-Summary
        Should -Invoke Write-Warn -Times 3 -Exactly
        foreach ($step in 'gh auth login', 'git config --global user.name', 'Integrate with 1Password CLI') {
            Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -like "*$step*" }
        }
    }

    It 'claims nothing about an empty list, which means a write failed' {
        $null = New-Item -ItemType File -Path $env:CSA_TODO_FILE -Force
        Mock Write-Success {}
        Show-CsaTodoList
        Should -Invoke Write-Success -Times 0 -Exactly
        $script:Shown | Should -BeNullOrEmpty
    }
}

# The real last statement of each script, with Main replaced. `irm ... | iex` runs all three in the
# person's own window, so what one leaves behind the next one finds.
Describe '<_>: the to-do list belongs to one run' -ForEach @('windows-ai-tools.ps1', 'windows-plugins.ps1', 'windows-update.ps1') {
    BeforeAll {
        $path = (Resolve-Path "$PSScriptRoot/../scripts/$_").Path
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
        $last = $ast.EndBlock.Statements[-1]
        $last | Should -BeOfType [System.Management.Automation.Language.TryStatementAst]
        $script:Ending = [scriptblock]::Create($last.Extent.Text)
        $script:KeepsList = $_ -eq 'windows-ai-tools.ps1'
        if ($script:KeepsList) {
            foreach ($text in (Get-FunctionClosure -Path $path -Roots @('Open-CsaTodoLedger', 'Close-CsaTodoLedger'))) {
                . ([scriptblock]::Create($text))
            }
        }
        $script:MainEnds = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Main' }, $true))[0].Body.EndBlock.Statements[-1].Extent.Text
        function script:Main { $script:During = $env:CSA_TODO_FILE; if ($script:MainThrows) { throw 'it broke' } }
        function script:Write-CsaStateSnapshot {}
        function script:Write-CsaLogTail {}
        function script:Show-CsaDebugHint {}
        $script:SavedTodo = $env:CSA_TODO_FILE
    }

    AfterAll { if ($script:SavedTodo) { $env:CSA_TODO_FILE = $script:SavedTodo } else { Remove-Item env:CSA_TODO_FILE -ErrorAction SilentlyContinue } }

    BeforeEach {
        $script:Stale = Join-Path $TestDrive 'left-by-an-earlier-run.tsv'
        $env:CSA_TODO_FILE = $script:Stale
        $script:During = 'Main did not run'
    }

    It 'never adds to a list an earlier run left, and leaves none itself (aborted: <_>)' -ForEach @($false, $true) {
        $script:MainThrows = $_
        if ($_) { { & $script:Ending } | Should -Throw 'it broke' } else { & $script:Ending }
        if ($script:KeepsList) {
            $script:During | Should -Not -BeNullOrEmpty
            $script:During | Should -Not -Be $script:Stale
        } else {
            $script:During | Should -BeNullOrEmpty
        }
        $env:CSA_TODO_FILE | Should -BeNullOrEmpty
    }

    It 'has nothing after the closing list or the setups in Main' {
        $script:MainEnds | Should -Be $(if ($script:KeepsList) { 'Show-CsaTodoList' } else { 'Invoke-CSAInternalSetup' })
    }
}
