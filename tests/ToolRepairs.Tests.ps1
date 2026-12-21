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
            param([string]$Name, [string]$Python, [switch]$Husk)
            $dir = Join-Path $script:Root $Name
            $null = New-Item -ItemType Directory -Force (Join-Path $dir 'Lib\site-packages')
            Set-Content -LiteralPath (Join-Path $dir 'pyvenv.cfg') -Value "home = C:\py`nversion_info = $Python"
            if (-not $Husk) { $null = New-Item -ItemType Directory -Force (Join-Path $dir 'Lib\site-packages\pkg') }
        }
    }

    BeforeEach {
        $script:HasUv = $true
        $script:Root = Join-Path $TestDrive "uv [tools] $([guid]::NewGuid())"
        $null = New-Item -ItemType Directory $script:Root
    }

    It 'lists a tool on another Python and one whose package is gone, and no others' {
        New-Tool 'csa-zendesk' '3.10.20'
        New-Tool 'csa-skilljar' "$CsaPythonPreferred.2" -Husk
        New-Tool 'csa-google-workspace' "$CsaPythonPreferred.2"
        New-Tool 'csa-other' '3.10.20'          # no setup owns it
        $found = @(Get-CsaToolRepairs) | Sort-Object
        $found | Should -Be @('csa-skilljar: its package is missing', 'csa-zendesk: it is Python 3.10')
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
