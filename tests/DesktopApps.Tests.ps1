# Pester tests for the Windows desktop-AI-app logic: windows-update.ps1's wait before
# `winget upgrade --all` replaces a running app (Claude, ChatGPT, Gemini, Copilot).
#
# What this proves, and what it does not. It locks down the DECISIONS, which are pure logic and
# testable on any runtime: which processes count as the app (by image path, in this user's
# session only - the session-0 services Claude and Copilot run would make a wait endless), that
# winget is asked about running apps only, that nobody-at-the-keyboard means no wait, that an
# interactive wait can always be left, that an app still running is HELD BACK from the upgrade
# rather than replaced anyway, and that the hold is removed afterwards. It does NOT prove the
# path patterns match what these apps really run from on Windows, or that winget's `list` and
# `pin` answer the way they are used here. Those were measured on 2026-10-25 for ChatGPT, Gemini
# and Copilot, recorded beside $DesktopApps; what is still unmeasured is listed in #161.
#
# The same discipline as NativeWrappers.Tests.ps1: functions are loaded out of the shipping
# scripts through PowerShell's own parser, never copied, so the tests cannot drift from them.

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

    function script:New-FakeProcess {
        param([string]$Path, [int]$SessionId = 1, [switch]$PathThrows, [switch]$Windowed)
        $p = New-Object PSObject
        Add-Member -InputObject $p -MemberType NoteProperty -Name SessionId -Value $SessionId
        # A real handle is an IntPtr; zero, as for a process with no window, is what most are.
        $handle = if ($Windowed) { [IntPtr]4242 } else { [IntPtr]::Zero }
        Add-Member -InputObject $p -MemberType NoteProperty -Name MainWindowHandle -Value $handle
        if ($PathThrows) {
            Add-Member -InputObject $p -MemberType ScriptProperty -Name Path -Value { throw 'Access is denied' }
        } else {
            Add-Member -InputObject $p -MemberType NoteProperty -Name Path -Value $Path
        }
        return $p
    }
}

Describe 'windows-update.ps1' {
    BeforeAll {
        $source = "$PSScriptRoot/../scripts/windows-update.ps1"
        foreach ($text in (Get-FunctionClosure -Path $source -Roots @(
                'Get-RunningDesktopApps', 'Test-DesktopAppRunning', 'Test-WingetUpgradePending',
                'Get-DesktopAppsAwaitingClose', 'Wait-ForAppExit', 'Get-DesktopAppPatterns',
                'Add-WingetHold', 'Remove-WingetHold', 'Update-Winget'))) {
            . ([scriptblock]::Create($text))
        }
        # The table of apps is data, not a function: evaluate its right-hand side as written.
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$null, [ref]$errors)
        $assignment = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $node.Left.Extent.Text -eq '$DesktopApps'
        }, $false)
        if (-not $assignment) { throw 'cannot find $DesktopApps in windows-update.ps1' }
        $script:DesktopApps = @(& ([scriptblock]::Create($assignment.Right.Extent.Text)))
        $script:Claude = $script:DesktopApps | Where-Object { $_.Name -eq 'Claude Desktop' }
        $script:Gemini = $script:DesktopApps | Where-Object { $_.Name -eq 'Gemini Desktop' }
        $script:ChatGpt = $script:DesktopApps | Where-Object { $_.Name -eq 'ChatGPT Desktop' }
    }

    Describe 'which processes count as a desktop app' {
        BeforeEach {
            Mock Get-GeminiDesktopEntry {
                [pscustomobject]@{ DisplayName = 'Gemini'; Publisher = 'Google LLC'
                                   InstallLocation = 'C:\Users\someone\AppData\Local\Programs\Gemini' }
            }
            # Our own session is 1. Session 0 is where Windows runs services.
            Mock Get-Process -ParameterFilter { $Id -contains $PID } { New-FakeProcess -Path 'C:\me.exe' -SessionId 1 }
            Mock Get-Process {
                @(
                    (New-FakeProcess -Path 'C:\Program Files\WindowsApps\Claude_3.6556.2.0_x64__pzs8sxrjxfjjc\app\claude.exe'),
                    # Copilot's proxy runs as a service: never exits when Copilot is quit.
                    (New-FakeProcess -Path 'C:\Program Files (x86)\Microsoft\Copilot\Application\mscopilot_proxy.exe' -SessionId 0),
                    (New-FakeProcess -Path 'C:\Users\someone\AppData\Local\Programs\Gemini\Gemini.exe'),
                    # Not ChatGPT Desktop: a folder that merely shares the MSIX identity's name.
                    (New-FakeProcess -Path 'C:\Tools\OpenAI.Codex\codex.exe'),
                    (New-FakeProcess -Path $null),
                    (New-FakeProcess -PathThrows)
                )
            }
        }

        It 'finds apps by image path in this session, and ignores services, look-alikes and unreadable processes' {
            $names = @(Get-RunningDesktopApps | ForEach-Object { $_.Name })
            $names | Should -Be @('Claude Desktop', 'Gemini Desktop')
        }

        It 'reports a single app as running or not' {
            Test-DesktopAppRunning 'Claude Desktop' | Should -BeTrue
            Test-DesktopAppRunning 'Copilot Desktop' | Should -BeFalse
        }

        It 'does not take any Gemini.exe for Gemini Desktop when its install folder is known' {
            Mock Get-Process {
                @((New-FakeProcess -Path 'C:\Users\someone\Downloads\Gemini.exe'))
            }
            @(Get-RunningDesktopApps).Count | Should -Be 0
        }

        # Measured 2026-10-25: Copilot pre-launches at sign-in with no window and no tray icon, and
        # stays resident after its window is closed. Counting that would ask for a quit nobody can do.
        It 'does not count Copilot as open while it is only resident, with no window' {
            Mock Get-Process {
                @(
                    (New-FakeProcess -Path 'C:\Program Files (x86)\Microsoft\Copilot\Application\copilotapp.exe'),
                    (New-FakeProcess -Path 'C:\Program Files (x86)\Microsoft\Copilot\Application\undocked_copilot\copilotapphost.exe')
                )
            }
            @(Get-RunningDesktopApps).Count | Should -Be 0
        }

        It 'counts Copilot as open once it has a window' {
            Mock Get-Process {
                @((New-FakeProcess -Path 'C:\Program Files (x86)\Microsoft\Copilot\Application\copilotapp.exe' -Windowed))
            }
            @(Get-RunningDesktopApps | ForEach-Object { $_.Name }) | Should -Be @('Copilot Desktop')
        }

        It 'still counts the other apps with no window, since they keep running in the tray' {
            Mock Get-Process {
                @((New-FakeProcess -Path 'C:\Program Files\WindowsApps\OpenAI.Codex_26.1013.4894.0_x64__2p2nqsd0c76g0\app\ChatGPT.exe'))
            }
            @(Get-RunningDesktopApps | ForEach-Object { $_.Name }) | Should -Be @('ChatGPT Desktop')
        }
    }

    Describe 'where Gemini Desktop is looked for' {
        It 'uses the install folder from its uninstall entry, escaped' {
            Mock Get-GeminiDesktopEntry { [pscustomobject]@{ InstallLocation = 'C:\Apps\Gem[ini]\' } }
            Get-DesktopAppPatterns $script:Gemini | Should -Be @('C:\Apps\Gem`[ini`]\*')
        }

        It 'falls back to the folder of its DisplayIcon' {
            Mock Get-GeminiDesktopEntry { [pscustomobject]@{ DisplayIcon = '"C:\Apps\Gemini\Gemini.exe",0' } }
            Get-DesktopAppPatterns $script:Gemini | Should -Be @('C:\Apps\Gemini\*')
        }

        It 'falls back to the file name only when nothing says where it is' {
            Mock Get-GeminiDesktopEntry { $null }
            Get-DesktopAppPatterns $script:Gemini | Should -Be @('*\Gemini.exe')
        }

        It 'leaves every other app on its fixed patterns' {
            Mock Get-GeminiDesktopEntry { throw 'must not be asked' }
            Get-DesktopAppPatterns $script:Claude | Should -Be @($script:Claude.Paths)
        }
    }

    Describe 'which running apps winget is about to replace' {
        It 'asks winget only about apps that are running, and keeps those with an update waiting' {
            Mock Get-RunningDesktopApps { @($script:Claude, $script:Gemini) }
            Mock Test-WingetUpgradePending { $Id -eq 'Anthropic.Claude' }

            $due = @(Get-DesktopAppsAwaitingClose)

            $due.Count | Should -Be 1
            $due[0].Name | Should -Be 'Claude Desktop'
            Should -Invoke Test-WingetUpgradePending -Times 2 -Exactly
        }

        # Measured 2026-10-25: winget listed and upgraded the Store ChatGPT as the community
        # OpenAI.ChatGPT, and reported nothing pending for 9PLM9XGG6VKS. Asking only the Store id
        # let `upgrade --all` replace a running ChatGPT with no wait and no hold.
        It 'finds the upgrade under whichever id winget correlated, and names that id for the hold' {
            Mock Get-RunningDesktopApps { @($script:ChatGpt) }
            Mock Test-WingetUpgradePending { $Id -eq 'OpenAI.ChatGPT' }

            $due = @(Get-DesktopAppsAwaitingClose)

            $due.Count | Should -Be 1
            $due[0].Name | Should -Be 'ChatGPT Desktop'
            $due[0].Id | Should -Be 'OpenAI.ChatGPT'
            $due[0].Source | Should -Be ''
        }

        It 'falls back to the Store id, with its source, when that is the one pending' {
            Mock Get-RunningDesktopApps { @($script:ChatGpt) }
            Mock Test-WingetUpgradePending { $Id -eq '9PLM9XGG6VKS' -and $Source -eq 'msstore' }

            $due = @(Get-DesktopAppsAwaitingClose)

            $due.Count | Should -Be 1
            $due[0].Id | Should -Be '9PLM9XGG6VKS'
            $due[0].Source | Should -Be 'msstore'
        }

        It 'names an app once, even if more than one of its ids reports an upgrade' {
            Mock Get-RunningDesktopApps { @($script:ChatGpt) }
            Mock Test-WingetUpgradePending { $true }
            @(Get-DesktopAppsAwaitingClose).Count | Should -Be 1
            Should -Invoke Test-WingetUpgradePending -Times 1 -Exactly
        }

        It 'asks about Copilot under the id winget gave the Edge Update copy' {
            $copilot = $script:DesktopApps | Where-Object { $_.Name -eq 'Copilot Desktop' }
            @($copilot.Ids | ForEach-Object { $_.Id }) | Should -Contain 'Microsoft.365Copilot'
        }

        It 'costs no winget call at all when nothing is running' {
            Mock Get-RunningDesktopApps { @() }
            Mock Test-WingetUpgradePending { $true }
            @(Get-DesktopAppsAwaitingClose).Count | Should -Be 0
            Should -Invoke Test-WingetUpgradePending -Times 0 -Exactly
        }

        It 'reads a pending upgrade from winget, and passes the source for the Store id' {
            Mock Invoke-NativeOutput { @('Name     Id           Version Available', 'ChatGPT  9PLM9XGG6VKS 26.1    26.2') }
            Test-WingetUpgradePending '9PLM9XGG6VKS' 'msstore' | Should -BeTrue
            Should -Invoke Invoke-NativeOutput -Times 1 -Exactly -ParameterFilter { $Call.ToString() -match '--source \$Source' }

            Mock Invoke-NativeOutput { @('No installed package found matching input criteria.') }
            Test-WingetUpgradePending 'Anthropic.Claude' '' | Should -BeFalse
        }
    }

    Describe 'waiting for an app to be quit' {
        BeforeEach {
            $script:checks = 0
            $script:runningFor = 0
            $script:answers = @()
            Mock Test-DesktopAppRunning { $script:checks++; return ($script:checks -le $script:runningFor) }
            Mock Start-Sleep { }
            Mock Write-Host { }
            Mock Confirm-Step {
                $next = $script:answers[0]
                $script:answers = @($script:answers | Select-Object -Skip 1)
                return $next
            }
            $script:savedNonInteractive = $env:NONINTERACTIVE
            $env:NONINTERACTIVE = $null
        }
        AfterEach {
            $env:NONINTERACTIVE = $script:savedNonInteractive
        }

        It 'does not wait for an app that is not running' {
            Wait-ForAppExit 'Claude Desktop' | Should -BeTrue
            Should -Invoke Start-Sleep -Times 0 -Exactly
        }

        It 'with nobody at the keyboard, does not wait at all and reports the app as still running' {
            $env:NONINTERACTIVE = '1'
            $script:runningFor = 100000
            Wait-ForAppExit 'Claude Desktop' | Should -BeFalse
            Should -Invoke Start-Sleep -Times 0 -Exactly
            Should -Invoke Confirm-Step -Times 0 -Exactly
        }

        It 'waits until the app exits, without asking inside the first minute' {
            $script:runningFor = 4
            Wait-ForAppExit 'Claude Desktop' | Should -BeTrue
            Should -Invoke Start-Sleep -Times 3 -Exactly
            Should -Invoke Confirm-Step -Times 0 -Exactly
        }

        It 'asks after a minute, and a no ends the wait with the app still running' {
            $script:runningFor = 100000
            $script:answers = @($false)
            Wait-ForAppExit 'Claude Desktop' | Should -BeFalse
            Should -Invoke Start-Sleep -Times 30 -Exactly
            Should -Invoke Confirm-Step -Times 1 -Exactly -ParameterFilter { $Message -like 'Claude Desktop is still running*' }
        }

        It 'a yes waits another minute and asks again' {
            $script:runningFor = 100000
            $script:answers = @($true, $false)
            Wait-ForAppExit 'Claude Desktop' | Should -BeFalse
            Should -Invoke Start-Sleep -Times 60 -Exactly
            Should -Invoke Confirm-Step -Times 2 -Exactly
        }

        It 'tells Copilot users to close its window, not to look for a tray icon it does not have' {
            $script:runningFor = 2
            Wait-ForAppExit 'Copilot Desktop' | Should -BeTrue
            Should -Invoke Write-Host -ParameterFilter { $Object -like '*Close its window*' }
            Should -Invoke Write-Host -Times 0 -Exactly -ParameterFilter { $Object -like '*system tray*' }
        }

        It 'tells everyone else to quit from the tray' {
            $script:runningFor = 2
            Wait-ForAppExit 'Claude Desktop' | Should -BeTrue
            Should -Invoke Write-Host -ParameterFilter { $Object -like '*system tray*' }
        }

        It 'an app quit while the question was on screen counts as quit, even after a no' {
            # 32 checks: the first, then one per poll until the minute is up. The 33rd - the
            # re-check after the answer - finds it gone.
            $script:runningFor = 32
            $script:answers = @($false)
            Wait-ForAppExit 'Claude Desktop' | Should -BeTrue
            Should -Invoke Confirm-Step -Times 1 -Exactly
        }
    }

    Describe 'an app still running is held back from the upgrade, not replaced' {
        BeforeEach {
            $script:order = @()
            Mock Has-Command { $true }
            Mock Write-Info { }
            Mock Write-Warn { }
            Mock Invoke-NativeShow {
                if ($Call.ToString() -match 'upgrade --all') {
                    $script:order += 'upgrade'
                    if ($script:upgradeThrows) { throw 'winget died' }
                }
            }
            Mock Get-DesktopAppsAwaitingClose { @($script:Claude) }
            Mock Add-WingetHold { $script:order += 'hold'; return $script:holdResult }
            Mock Remove-WingetHold { $script:order += 'release' }
            $script:upgradeThrows = $false
            $script:holdResult = 'added'
        }

        It 'holds a declined app back for the upgrade, and releases it afterwards' {
            Mock Wait-ForAppExit { $false }
            Update-Winget
            $script:order | Should -Be @('hold', 'upgrade', 'release')
        }

        It 'never removes a pin the person set themselves' {
            Mock Wait-ForAppExit { $false }
            $script:holdResult = 'existing'
            Update-Winget
            $script:order | Should -Be @('hold', 'upgrade')
        }

        It 'holds nothing back when the app was quit' {
            Mock Wait-ForAppExit { $true }
            Update-Winget
            $script:order | Should -Be @('upgrade')
        }

        It 'releases its pin even when the upgrade itself fails' {
            Mock Wait-ForAppExit { $false }
            $script:upgradeThrows = $true
            { Update-Winget } | Should -Throw
            $script:order | Should -Be @('hold', 'upgrade', 'release')
        }
    }

    Describe 'placing the hold' {
        # What Get-DesktopAppsAwaitingClose hands over: the app and the one id winget will use.
        BeforeAll {
            $script:ClaudeDue  = @{ Name = 'Claude Desktop';  Id = 'Anthropic.Claude'; Source = '' }
            $script:ChatGptDue = @{ Name = 'ChatGPT Desktop'; Id = '9PLM9XGG6VKS';     Source = 'msstore' }
        }

        It "treats the person's own pin as theirs, and adds none" {
            Mock Invoke-NativeOutput { @('Name    Id               Version', 'Claude  Anthropic.Claude 3.6556.2') }
            Mock Invoke-NativeQuiet { 0 }
            Add-WingetHold $script:ClaudeDue | Should -Be 'existing'
            Should -Invoke Invoke-NativeQuiet -Times 0 -Exactly
        }

        # Measured 2026-10-25: `pin list --id X --exact` ignores the filter and prints every pin.
        It "does not take a pin on another app for the person's pin on this one" {
            Mock Invoke-NativeOutput { @('Name    Id             Version', 'ChatGPT OpenAI.ChatGPT 26.1013') }
            Mock Invoke-NativeQuiet { 0 }
            Add-WingetHold $script:ClaudeDue | Should -Be 'added'
        }

        It 'adds a pin, with the source for the Store app, and reports it as ours' {
            Mock Invoke-NativeOutput { @('There are no pins configured.') }
            Mock Invoke-NativeQuiet { 0 }
            Add-WingetHold $script:ChatGptDue | Should -Be 'added'
            Should -Invoke Invoke-NativeQuiet -Times 1 -Exactly -ParameterFilter { $Call.ToString() -match 'pin add .*--source \$App.Source' }
        }

        It 'reports a pin winget refused' {
            Mock Invoke-NativeOutput { @() }
            Mock Invoke-NativeQuiet { 1 }
            Add-WingetHold $script:ClaudeDue | Should -Be 'failed'
        }
    }
}

Describe 'windows-ai-tools.ps1: installing Copilot Desktop' {
    BeforeAll {
        foreach ($text in (Get-FunctionClosure -Path "$PSScriptRoot/../scripts/windows-ai-tools.ps1" -Roots @('Install-CopilotDesktop'))) {
            . ([scriptblock]::Create($text))
        }
    }
    BeforeEach {
        Mock Test-CopilotDesktop { $false }
        Mock Invoke-NativeShow { }
        Mock Write-Info { }
        Mock Write-Warn { }
        $script:savedNonInteractive = $env:NONINTERACTIVE
    }
    AfterEach {
        $env:NONINTERACTIVE = $script:savedNonInteractive
    }

    # The machine-wide MSI raises a UAC prompt, which nobody answers in a headless run.
    It 'with nobody at the keyboard, does not start an install that needs administrator permission' {
        $env:NONINTERACTIVE = '1'
        Install-CopilotDesktop
        Should -Invoke Invoke-NativeShow -Times 0 -Exactly
    }

    It 'installs Microsoft.Copilot when somebody is there' {
        $env:NONINTERACTIVE = $null
        Install-CopilotDesktop
        Should -Invoke Invoke-NativeShow -Times 1 -Exactly -ParameterFilter { $Call.ToString() -match 'Microsoft\.Copilot' }
    }
}

# Measured 2026-10-25 (#161): non-elevated winget picks Claude's old .exe build, and its MSIX is
# refused without admin, so Claude Desktop comes from Anthropic's ClaudeSetup.exe, which raises its
# own UAC prompt. These lock down what is run, and when it is not.
Describe 'windows-ai-tools.ps1: installing Claude Desktop' {
    BeforeAll {
        foreach ($text in (Get-FunctionClosure -Path "$PSScriptRoot/../scripts/windows-ai-tools.ps1" -Roots @('Install-ClaudeDesktop'))) {
            . ([scriptblock]::Create($text))
        }
        $script:ClaudeSetupUrl = 'https://api.anthropic.com/api/desktop/win32/{0}/setup/latest/redirect'
        $script:ClaudeDownloadPage = 'https://claude.com/download'
        # Windows-only cmdlets; Pester can only mock a command that exists.
        if (-not (Get-Command Get-AuthenticodeSignature -ErrorAction SilentlyContinue)) {
            function script:Get-AuthenticodeSignature { param([string]$FilePath) }
        }
        if (-not (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue)) {
            function script:Get-AppxPackage { param([string]$Name) }
        }
        # Loaded only if the code under test calls them; a stub makes "never called" assertable
        # whether it does or not.
        if (-not (Get-Command Invoke-NativeShow -ErrorAction SilentlyContinue)) {
            function script:Invoke-NativeShow { param([scriptblock]$Call) }
        }
        if (-not (Get-Command Get-NativeArch -ErrorAction SilentlyContinue)) {
            function script:Get-NativeArch { 'x64' }
        }
        if (-not (Get-Command Add-CsaTodo -ErrorAction SilentlyContinue)) {
            function script:Add-CsaTodo { param($Order, $Title, $InClaude, $Terminal) $true }
        }
        if (-not (Get-Command Write-CsaLog -ErrorAction SilentlyContinue)) {
            function script:Write-CsaLog { param($Message, $Kind) }
        }
    }
    BeforeEach {
        Mock Invoke-NativeOutput { @() }   # winget list: not installed
        Mock Get-AppxPackage { }           # nor does Windows have it, whatever this PC has
        Mock Invoke-NativeShow { }
        Mock Get-NativeArch { 'x64' }
        Mock Invoke-WebRequest { }
        Mock Get-AuthenticodeSignature {
            $script:order += 'verify'
            [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{
                Subject = 'OID.1.3.6.1.4.1.311.60.2.1.3=US, SERIALNUMBER=4860621, C=US, S=California, L=San Francisco, O="Anthropic, PBC", CN="Anthropic, PBC"' } }
        }
        Mock Start-Process { $script:order += 'run'; [pscustomobject]@{ ExitCode = 0 } }
        Mock Remove-Item { }
        Mock New-Item { }
        $script:order = @()
        Mock Open-ReadOnlyLock {
            $script:order += 'lock'
            $l = New-Object PSObject
            Add-Member -InputObject $l -MemberType ScriptMethod -Name Dispose -Value { $script:order += 'unlock' }
            return $l
        }
        Mock Add-CsaTodo { $true }
        Mock Write-Host { }
        Mock Write-CsaLog { }
        $script:savedNonInteractive = $env:NONINTERACTIVE
        $env:NONINTERACTIVE = $null
        # Install-ClaudeDesktop does Join-Path $env:TEMP ...; TEMP is set on Windows only (#169).
        # New-Item and Remove-Item are mocked, so nothing is written under it.
        $script:savedTemp = $env:TEMP
        $env:TEMP = $TestDrive
    }
    AfterEach {
        $env:NONINTERACTIVE = $script:savedNonInteractive
        $env:TEMP = $script:savedTemp
    }

    It 'runs the current ClaudeSetup.exe from api.anthropic.com, never winget' {
        Install-ClaudeDesktop
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $Uri -eq 'https://api.anthropic.com/api/desktop/win32/x64/setup/latest/redirect' }
        Should -Invoke Start-Process -Times 1 -Exactly
        Should -Invoke Invoke-NativeShow -Times 0 -Exactly
        Should -Invoke Add-CsaTodo -Times 0 -Exactly
        Should -Invoke Remove-Item -Times 1 -Exactly
    }

    It 'asks for the Arm installer on an Arm machine' {
        Mock Get-NativeArch { 'arm64' }
        Install-ClaudeDesktop
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $Uri -like '*/win32/arm64/setup/*' }
    }

    It 'does nothing when Claude Desktop is already installed' {
        Mock Invoke-NativeOutput { @('Name   Id               Version', 'Claude Anthropic.Claude 3.6556.2.0') }
        Install-ClaudeDesktop
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }

    It 'with nobody at the keyboard, downloads and runs nothing, and leaves a to-do' {
        $env:NONINTERACTIVE = '1'
        Install-ClaudeDesktop
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Add-CsaTodo -Times 1 -Exactly
    }

    It 'never runs an installer that is not signed by Anthropic' {
        Mock Get-AuthenticodeSignature {
            [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'O="Someone Else", CN="Anthropic, PBC"' } }
        }
        Install-ClaudeDesktop
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Add-CsaTodo -Times 1 -Exactly
        Should -Invoke Remove-Item -Times 1 -Exactly
    }

    It 'never runs an installer whose signature is not valid' {
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'HashMismatch'; SignerCertificate = $null } }
        Install-ClaudeDesktop
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'a declined or timed-out admin prompt (exit 1, measured) leaves a to-do' {
        Mock Start-Process { [pscustomobject]@{ ExitCode = 1 } }
        Install-ClaudeDesktop
        Should -Invoke Add-CsaTodo -Times 1 -Exactly
        Should -Invoke Remove-Item -Times 1 -Exactly
    }

    It 'a failed download leaves a to-do and runs nothing' {
        Mock Invoke-WebRequest { throw '403' }
        Install-ClaudeDesktop
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Add-CsaTodo -Times 1 -Exactly
    }

    It 'locks the file before checking its signature, and holds it until after the run' {
        Install-ClaudeDesktop
        $script:order | Should -Be @('lock', 'verify', 'run', 'unlock')
    }

    It 'a folder it cannot create leaves a to-do instead of stopping the installer' {
        Mock New-Item { throw 'Access is denied' }
        { Install-ClaudeDesktop } | Should -Not -Throw
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Add-CsaTodo -Times 1 -Exactly
    }

    It 'accepts only an organisation of exactly "Anthropic, PBC", not one containing it' {
        $sig = { param($subject) [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = $subject } } }
        Test-AnthropicSigner (& $sig 'O="Anthropic, PBC", CN="Anthropic, PBC"') | Should -BeTrue
        Test-AnthropicSigner (& $sig 'O="Anthropic, PBC Holdings", CN="Anthropic, PBC"') | Should -BeFalse
        Test-AnthropicSigner (& $sig 'O="Evil O=""Anthropic, PBC"" Ltd", CN=x') | Should -BeFalse
        Test-AnthropicSigner (& $sig 'O="anthropic, pbc"') | Should -BeFalse
        Test-AnthropicSigner (& $sig 'not a distinguished name ===') | Should -BeFalse
        Test-AnthropicSigner $null | Should -BeFalse
    }
}
