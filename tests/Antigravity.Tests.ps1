# Pester tests for #167 on Windows: Antigravity CLI (agy) is installed with Google's install script, and
# kept only when Google signed it. The macOS half is tests/test_antigravity.py.
#
# The download step is a stand-in, so Google's script never runs. The signature check is the real one,
# asked about files whose signers are known: one signed by somebody else, and one not signed.
#
# What this does not prove: a real install, what `agy install` does to PATH, or `agy update`.

BeforeAll {
    function script:Get-Functions {
        param([string]$Script, [string[]]$Names)
        $text = (Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/$Script").Path) -replace "`r`n", "`n"
        foreach ($name in $Names) {
            $found = [regex]::Match($text, "(?ms)^function $name \{.*?^\}")
            if (-not $found.Success) { throw "$Script does not define $name" }
            $found.Value
        }
    }
    function script:New-Agy { $null = New-Item -ItemType Directory -Force (Split-Path $agy); Copy-Item "$env:SystemRoot\System32\curl.exe" $agy }
}

Describe 'windows-ai-tools.ps1: installing Antigravity CLI' {
    BeforeAll {
        # Invoke-AgyInstaller is left out on purpose: it is the one that downloads and runs Google's script.
        foreach ($code in (Get-Functions 'windows-ai-tools.ps1' @('Install-Antigravity', 'Test-AgySignedByGoogle', 'Test-AgyOrSetAside'))) { . ([scriptblock]::Create($code)) }
        function Invoke-AgyInstaller { throw 'not mocked' }
        function Has-Command { param($Name) $false }
        function Write-Info { param($Message) }
        function Write-Warn { param($Message) }
        function Refresh-Path { }
        function Add-UserPathFolder { param($Folder) }
        function Add-CsaTodo { param($Order, $Title, $InClaude, $Terminal) $true }
        $savedLocal = $env:LOCALAPPDATA
    }
    BeforeEach {
        $env:LOCALAPPDATA = "$TestDrive\local"; $agy = "$TestDrive\local\agy\bin\agy.exe"
        Remove-Item "$TestDrive\local" -Recurse -Force -ErrorAction SilentlyContinue
        Mock Write-Warn { }
        Mock Add-CsaTodo { $true }
        Mock Add-UserPathFolder { }
        Mock Invoke-AgyInstaller { New-Agy; 0 }
    }
    AfterEach { $env:LOCALAPPDATA = $savedLocal }

    It 'keeps a copy Google signed, puts it on PATH, and asks for the CSA account' {
        Mock Test-AgySignedByGoogle { $true }
        Install-Antigravity
        Test-Path $agy | Should -BeTrue
        Should -Invoke Add-UserPathFolder -Times 1 -Exactly -ParameterFilter { $Folder -eq (Split-Path $agy) }
        Should -Invoke Add-CsaTodo -Times 1 -Exactly -ParameterFilter { $Order -eq 20 -and $Title -match 'CSA Google account' -and $Title -match "Don't use a personal account" }
    }
    It 'sets aside a copy somebody else signed, and says so, when Google''s script <Why>' -ForEach @(@{ Why = 'succeeds'; Code = 0 }, @{ Why = 'fails'; Code = 1 }) {
        Mock Invoke-AgyInstaller { New-Agy; $Code }
        Install-Antigravity   # the real check, on Windows' own curl.exe
        Test-Path "$agy.not-signed-by-google" | Should -BeTrue
        Test-Path $agy | Should -BeFalse
        Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -match 'not signed by Google' }
        Should -Invoke Add-CsaTodo -Times 0 -Exactly -ParameterFilter { $Order -eq 20 }
    }
    It 'carries on, with a to-do, when <Why>' -ForEach @(
        @{ Why = 'the script fails'; Code = 1; Leaves = $true }, @{ Why = 'the script succeeds and leaves nothing'; Code = 0; Leaves = $false }) {
        Mock Invoke-AgyInstaller { $Code }
        { Install-Antigravity } | Should -Not -Throw
        Should -Invoke Add-CsaTodo -Times 1 -Exactly -ParameterFilter { $Order -eq 43 -and $Title -match 'could not be installed' }
    }
    It 'sets aside a copy that is already there and not signed by Google, and installs nothing' {
        New-Agy
        Install-Antigravity
        Test-Path $agy | Should -BeFalse
        Should -Invoke Invoke-AgyInstaller -Times 0 -Exactly
        Should -Invoke Add-CsaTodo -Times 1 -Exactly -ParameterFilter { $Title -match 'Tell CSA IT' }
    }
    It 'leaves a signed copy that is already there alone' {
        Mock Test-AgySignedByGoogle { $true }
        New-Agy
        Install-Antigravity
        Test-Path $agy | Should -BeTrue
        Should -Invoke Invoke-AgyInstaller -Times 0 -Exactly
    }
}

Describe 'windows-update.ps1: updating Antigravity CLI' {
    BeforeAll {
        foreach ($code in (Get-Functions 'windows-update.ps1' @('Update-Antigravity', 'Test-AgySignedByGoogle', 'Test-AgyOrSetAside'))) { . ([scriptblock]::Create($code)) }
        function Write-Info { param($Message) }
        function Write-Warn { param($Message) }
        function Invoke-NativeShow { param($Call) }
        $savedLocal = $env:LOCALAPPDATA
    }
    BeforeEach { $env:LOCALAPPDATA = "$TestDrive\u"; $agy = "$TestDrive\u\agy\bin\agy.exe"; Remove-Item "$TestDrive\u" -Recurse -Force -ErrorAction SilentlyContinue; Mock Write-Warn { }; Mock Invoke-NativeShow { $global:LASTEXITCODE = 0 } }
    AfterEach { $env:LOCALAPPDATA = $savedLocal }

    It 'does nothing without the copy Google''s script makes' {
        Update-Antigravity
        Should -Invoke Invoke-NativeShow -Times 0 -Exactly
    }
    It 'sets aside a copy that Google did not sign, and never runs it' {
        New-Agy
        Update-Antigravity
        Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -match "Don't run it" }
        Test-Path $agy | Should -BeFalse
        Should -Invoke Invoke-NativeShow -Times 0 -Exactly
    }
    It 'says so, and blocks it, when it can be neither moved nor deleted' {
        New-Agy
        $script:AgyBlocked = $false
        Mock Move-Item { throw 'locked' }
        Mock Remove-Item { }
        Update-Antigravity
        Should -Invoke Write-Warn -Times 1 -Exactly -ParameterFilter { $Message -match 'could not be removed' }
        Should -Invoke Invoke-NativeShow -Times 0 -Exactly
        $script:AgyBlocked | Should -BeTrue
    }
    It 'the summary of <_> does not run a blocked copy' -ForEach @('windows-ai-tools.ps1', 'windows-update.ps1') {
        $text = Get-Content -Raw "$PSScriptRoot/../scripts/$_"
        $text | Should -Match '(-not \$script:AgyBlocked -and \(Has-Command agy\)\) \{\s+\$agyVer|\$p\.Cmd -eq ''agy'' -and \$script:AgyBlocked\)\) \{ continue \})'
    }
    It 'sets it aside when the update brings one Google did not sign' {
        New-Agy
        $script:Asked = 0
        Mock Test-AgySignedByGoogle { $script:Asked++; $script:Asked -eq 1 }
        Update-Antigravity
        Should -Invoke Invoke-NativeShow -Times 1 -Exactly
        Test-Path $agy | Should -BeFalse
    }
    It 'says nothing more when Google signed it' {
        New-Agy
        Mock Test-AgySignedByGoogle { $true }
        Update-Antigravity
        Should -Invoke Write-Warn -Times 0 -Exactly
    }
}

Describe '<_>: whether Google signed it' -ForEach @('windows-ai-tools.ps1', 'windows-update.ps1') {
    BeforeAll { foreach ($code in (Get-Functions $_ @('Test-AgySignedByGoogle'))) { . ([scriptblock]::Create($code)) } }
    It 'says no to a file with no signature' {
        Set-Content "$TestDrive\plain.ps1" '1'
        Test-AgySignedByGoogle "$TestDrive\plain.ps1" | Should -BeFalse
    }
    It 'reads the signer''s O exactly: <Subject> -> <Want>' -ForEach @(
        @{ Subject = 'CN=Google LLC, O=Google LLC, L=Mountain View, S=California, C=US'; Status = 'Valid'; Want = $true }
        @{ Subject = 'CN=Google LLC, O=Google LLC, L=Mountain View, S=California, C=US'; Status = 'HashMismatch'; Want = $false }
        @{ Subject = 'CN=Google LLC, O=Somebody Else, C=US'; Status = 'Valid'; Want = $false }
        @{ Subject = 'CN="x, O=Google LLC", O=Somebody Else, C=US'; Status = 'Valid'; Want = $false }) {
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = $Status; SignerCertificate = [pscustomobject]@{ Subject = $Subject } } }
        Test-AgySignedByGoogle 'x' | Should -Be $Want
    }
}
