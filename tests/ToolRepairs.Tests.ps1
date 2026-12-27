# Pester tests for #199 on Windows: the plan names each CSA tool its setup will rebuild, and why. The
# macOS half is in tests/test_venv_replacement.py. The tool folders are made for the test and `uv` is a
# stand-in that says where they are; nothing is installed.

Describe '<_>: CSA tool rebuilds in the plan' -ForEach @('windows-ai-tools.ps1', 'windows-plugins.ps1', 'windows-update.ps1') {
    BeforeAll {
        $script:Text = (Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/$_").Path) -replace "`r`n", "`n"
        . ([scriptblock]::Create([regex]::Match($script:Text, '(?ms)^function Get-CsaToolRepairs \{.*?^\}').Value))
        . ([scriptblock]::Create([regex]::Match($script:Text, '(?ms)^\$CSA_INTERNAL_SETUPS = @\(.*?^\)').Value))
        . ([scriptblock]::Create([regex]::Match($script:Text, "(?m)^\`$CsaPythonPreferred = '[^']+'").Value))
        function Has-Command { param([string]$Name) $script:HasUv }
        function Invoke-NativeOutput { param([scriptblock]$Call) $script:Root }
        function script:New-Tool {
            param([string]$Name, [string]$Python, [switch]$Husk, [switch]$NoPython, [string]$From = 'extras = ["server"]')
            $dir = Join-Path $script:Root $Name
            $null = New-Item -ItemType Directory -Force (Join-Path $dir 'Lib\site-packages')
            $home_ = Join-Path $script:Root 'a python'
            if (-not (Test-Path -LiteralPath $home_)) { $null = New-Item -ItemType Directory $home_ }
            [System.IO.File]::WriteAllText((Join-Path $home_ 'python.exe'), '')
            if ($NoPython) { $home_ = Join-Path $script:Root 'no python' }
            Set-Content -LiteralPath (Join-Path $dir 'pyvenv.cfg') -Value "home = $home_`nversion_info = $Python"
            Set-Content -LiteralPath (Join-Path $dir 'uv-receipt.toml') -Value "[tool]`nrequirements = [{ name = `"$Name`", $From }]"
            if (-not $Husk) { $null = New-Item -ItemType Directory -Force (Join-Path $dir 'Lib\site-packages\pkg') }
        }
    }

    BeforeEach {
        $script:HasUv = $true
        $script:Root = Join-Path $TestDrive "uv [tools] $([guid]::NewGuid())"
        $null = New-Item -ItemType Directory $script:Root
    }

    It 'lists a tool on another Python, one whose package is gone and one not from PyPI, and no others' {
        New-Tool 'csa-zendesk' '3.10.20'
        New-Tool 'csa-skilljar' "$CsaPythonPreferred.2" -Husk
        New-Tool 'csa-google-workspace' "$CsaPythonPreferred.2"
        New-Tool 'csa-other' '3.10.20'          # no setup owns it
        New-Tool 'csa-google-gmail-calendar' "$CsaPythonPreferred.2" -From 'directory = "C:/src/gmail"'
        $found = @(Get-CsaToolRepairs) | Sort-Object
        $found | Should -Be @('csa-google-gmail-calendar: it is pinned, or not from PyPI, and is replaced by the current PyPI release', 'csa-skilljar: its package is missing', 'csa-zendesk: it is Python 3.10')
    }

    It 'lists a tool whose own Python is gone, though the version is right' {
        New-Tool 'csa-zendesk' "$CsaPythonPreferred.2" -NoPython
        New-Tool 'csa-skilljar' "$CsaPythonPreferred.2"
        @(Get-CsaToolRepairs) | Should -Be 'csa-zendesk: the Python it runs on is gone'
    }

    It 'goes on when that Python is on a drive that is not there' {
        $ErrorActionPreference = 'Stop'   # as the installers have it
        $drive = 'Q', 'X', 'Y', 'Z', 'W' | Where-Object { -not (Test-Path "${_}:\") } | Select-Object -First 1
        New-Tool 'csa-zendesk' "$CsaPythonPreferred.2"
        Set-Content -LiteralPath (Join-Path $script:Root 'csa-zendesk\pyvenv.cfg') -Value "home = ${drive}:\py`nversion_info = $CsaPythonPreferred.2"
        New-Tool 'csa-skilljar' '3.9.1'
        @(Get-CsaToolRepairs) | Should -Contain 'csa-zendesk: the Python it runs on is gone'
        @(Get-CsaToolRepairs) | Should -Contain 'csa-skilljar: it is Python 3.9'
    }

    It 'goes on when a file cannot be read' {
        $ErrorActionPreference = 'Stop'          # as the scripts set it
        New-Tool 'csa-skilljar' '3.10.20'
        New-Tool 'csa-zendesk' '3.10.20'
        Mock Test-Path { Write-Error 'Access is denied' } -ParameterFilter { "$LiteralPath" -like '*csa-skilljar*' }
        Mock Get-Content { Write-Error 'Access is denied' } -ParameterFilter { "$LiteralPath" -like '*csa-skilljar*' }
        @(Get-CsaToolRepairs) | Should -Be 'csa-zendesk: it is Python 3.10'
    }

    It 'reads the source of a tool that has lost its pyvenv.cfg' {
        New-Tool 'csa-zendesk' '3.10.20' -From 'directory = "C:/src/zendesk"'
        Remove-Item -LiteralPath (Join-Path $script:Root 'csa-zendesk/pyvenv.cfg')
        @(Get-CsaToolRepairs) | Should -Match '^csa-zendesk: it is pinned, or not from PyPI'
    }

    It 'lists nothing on a new machine' {
        @(Get-CsaToolRepairs).Count | Should -Be 0
        $script:Root = Join-Path $TestDrive 'not there'
        @(Get-CsaToolRepairs).Count | Should -Be 0
        $script:HasUv = $false
        @(Get-CsaToolRepairs).Count | Should -Be 0
    }

    It 'is printed under the servers it is about, before anything runs' {
        New-Tool 'csa-zendesk' '3.10.20'
        $rows = [regex]::Match($script:Text, '(?ms)^    Write-Host "  Internal MCP servers.*?each prints what it may do before it is used"$').Value
        $said = @(& ([scriptblock]::Create($rows)) 6>&1 | ForEach-Object { "$_".Trim() })
        $said[-2] | Should -Be "rebuild csa-zendesk on Python ${CsaPythonPreferred}: it is Python 3.10"
        $said[-3] | Should -Match '^csa-'
    }
}
