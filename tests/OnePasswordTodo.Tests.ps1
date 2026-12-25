# Pester tests for #229 item 1 on Windows: the closing to-do "Turn on the 1Password CLI
# integration" appears only when the integration is not on, as macos-ai-tools.sh's
# needs_1password_integration has it. Windows reads a different signal - the 1Password app's
# `developers.cliSharedLockState.enabled` setting - because op's own config never records an
# app sign-in there; the measurement is in the comment above Test-Needs1PasswordIntegration.
#
# What this does not prove: that 1Password keeps writing that key, under that name, in that
# file. It proves the other half: whatever it writes instead, the to-do comes back.

BeforeAll {
    $path = (Resolve-Path "$PSScriptRoot/../scripts/windows-ai-tools.ps1").Path
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
    if ($errors) { throw "cannot parse ${path}: $($errors.Count) error(s)" }
    $all = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
    $byName = @{}
    foreach ($f in $all) { $byName[$f.Name] = $f }

    # Show-Summary and, when the script has it, the detector are real. Every other script
    # function Show-Summary calls is an empty stand-in, except Has-Command and Add-CsaTodo,
    # whose parameters the tests' mocks read.
    $real = @('Show-Summary', 'Test-Needs1PasswordIntegration')
    foreach ($name in $real) {
        if ($byName.ContainsKey($name)) { . ([scriptblock]::Create($byName[$name].Extent.Text)) }
    }
    foreach ($call in $byName['Show-Summary'].Body.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $name = $call.GetCommandName()
        if ($name -and $byName.ContainsKey($name) -and $name -notin ($real + 'Has-Command', 'Add-CsaTodo')) {
            . ([scriptblock]::Create("function $name { param([Parameter(ValueFromRemainingArguments)]`$Rest) }"))
        }
    }
    function script:Has-Command { param([string]$Name) }
    function script:Add-CsaTodo { param($Order, $Title, $Owner, $Steps) $true }

    $script:SavedLocalAppData = $env:LOCALAPPDATA

    # Writes the app's settings file under a fake %LOCALAPPDATA%; $Json $null writes none.
    function script:Set-AppSettings {
        param([AllowNull()][string]$Json)
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path (Join-Path $root '1Password\settings') -Force
        if ($null -ne $Json) {
            [System.IO.File]::WriteAllText((Join-Path $root '1Password\settings\settings.json'), $Json)
        }
        $env:LOCALAPPDATA = $root
    }
}

AfterAll {
    $env:LOCALAPPDATA = $script:SavedLocalAppData
}

Describe 'windows-ai-tools.ps1: the 1Password to-do appears only when it is needed (#229 item 1)' {
    BeforeEach {
        Mock Add-CsaTodo { $true }
        Mock Write-Warn { }
    }

    It 'leaves the to-do out once the app integration is on' {
        Mock Has-Command { $Name -eq 'op' }
        Set-AppSettings '{"developers.experience.enabled": true, "developers.cliSharedLockState.enabled": true}'
        $null = Show-Summary 6>&1
        Should -Invoke Add-CsaTodo -Times 0 -Exactly -ParameterFilter { $Order -eq 42 }
    }

    It 'shows the to-do while the integration is off' {
        Mock Has-Command { $Name -eq 'op' }
        Set-AppSettings '{"developers.cliSharedLockState.enabled": false}'
        $null = Show-Summary 6>&1
        Should -Invoke Add-CsaTodo -Times 1 -Exactly -ParameterFilter { $Order -eq 42 }
    }

    It 'leaves the to-do out when op is not installed, as macOS does' {
        Mock Has-Command { $false }
        Set-AppSettings $null
        $null = Show-Summary 6>&1
        Should -Invoke Add-CsaTodo -Times 0 -Exactly -ParameterFilter { $Order -eq 42 }
    }
}

Describe 'Test-Needs1PasswordIntegration says something whenever it cannot tell' {
    BeforeEach { Mock Has-Command { $Name -eq 'op' } }

    It 'is true with no settings file' {
        Set-AppSettings $null
        Test-Needs1PasswordIntegration | Should -BeTrue
    }

    It 'is true when the file is not JSON' {
        Set-AppSettings '{ not json'
        Test-Needs1PasswordIntegration | Should -BeTrue
    }

    It 'is true when the file is empty' {
        Set-AppSettings ''
        Test-Needs1PasswordIntegration | Should -BeTrue
    }

    It 'is true when the key is missing' {
        Set-AppSettings '{"developers.experience.enabled": true}'
        Test-Needs1PasswordIntegration | Should -BeTrue
    }

    It 'is true when the value is the string "true", not a JSON true' {
        Set-AppSettings '{"developers.cliSharedLockState.enabled": "true"}'
        Test-Needs1PasswordIntegration | Should -BeTrue
    }

    It 'is true when LOCALAPPDATA is unset' {
        $env:LOCALAPPDATA = ''
        Test-Needs1PasswordIntegration | Should -BeTrue
    }

    It 'is false only for a JSON true' {
        Set-AppSettings '{"developers.cliSharedLockState.enabled": true}'
        Test-Needs1PasswordIntegration | Should -BeFalse
    }
}
