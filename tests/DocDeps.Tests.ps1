# Pester tests: on Windows pymupdf stays below 2, as macOS's CSA_DOC_PY_DEPS holds it. pymupdf 2.x
# requires onnxruntime, whose official builds send Microsoft telemetry by default. The macOS half
# is in tests/test_python_pins.py and the Default venv tests. pip and Python are stand-ins here:
# each call is recorded and answered from the test's own package list; nothing is installed.

BeforeAll {
    function script:Get-Block {
        param([string]$Text, [string]$Name)
        $m = [regex]::Match($Text, "(?ms)^function $Name \{.*?^\}")
        if (-not $m.Success) { throw "no function $Name" }
        return $m.Value
    }
    $script:Shared = @('Get-CsaPipPackages', 'Get-CsaMajorVersion', 'Show-CsaPymupdfLeftovers')
}

Describe '<_>: the pymupdf pin' -ForEach @('windows-ai-tools.ps1', 'windows-update.ps1') {
    BeforeAll {
        $script:File = $_
        $script:Text = (Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/$_").Path) -replace "`r`n", "`n"
        foreach ($name in $script:Shared) { . ([scriptblock]::Create((Get-Block $script:Text $name))) }
        . ([scriptblock]::Create([regex]::Match($script:Text, "(?m)^\`$CsaDocPyDeps = @\([^)]*\)").Value))
        if ($_ -eq 'windows-ai-tools.ps1') { . ([scriptblock]::Create((Get-Block $script:Text 'Install-DocPythonDeps'))) }
        else { . ([scriptblock]::Create((Get-Block $script:Text 'Update-Python'))) }

        function Has-Command { param([string]$Name) $Name -eq 'python' }
        function Write-Info { param([string]$Message) $script:Said += "INFO $Message" }
        function Write-Warn { param([string]$Message) $script:Said += "WARN $Message" }
        function Add-CsaInternalTodo { param([int]$Order, [string]$Title, [string]$Terminal = '-') $script:Todos += "$Order|$Title|$Terminal" }
        # Every native call: recorded with the package it names (the caller's $pkg, if any) and
        # the pip constraints in force, then answered from the test's state.
        function script:Invoke-Fake {
            param([scriptblock]$Call)
            $text = "$Call".Trim()
            $pkg = (Get-Variable -Name pkg -Scope 2 -ErrorAction SilentlyContinue).Value
            # The file a `-c $constraint` names, read while the call runs.
            $file = if ($text -match '-c \$constraint') { (Get-Variable -Name constraint -Scope 2 -ErrorAction SilentlyContinue).Value }
            $pin = if ($file -and (Test-Path -LiteralPath $file)) { (Get-Content -LiteralPath $file) -join ';' } else { '' }
            $script:Calls += [pscustomobject]@{ Text = $text; Pkg = $pkg; Pin = $pin; Env = $env:PIP_CONSTRAINT }
            $global:LASTEXITCODE = 0
            if ($text -match 'list --outdated') { return $script:Outdated }
            if ($text -match 'pip list --format=json') {
                # -InputObject, so one package is still a JSON array, on 5.1 as on 7.
                return (ConvertTo-Json -Compress -InputObject @($script:Have.GetEnumerator() | ForEach-Object { @{ name = $_.Key; version = $_.Value } }))
            }
            if ($text -match 'import yaml, pymupdf') { $global:LASTEXITCODE = $script:ImportCode; return }
            if ($text -match "install --quiet --upgrade pyyaml 'pymupdf>=1.24.3,<2'|install --upgrade 'pymupdf>=1.24.3,<2'") {
                $script:Have['PyMuPDF'] = '1.28.2'
            }
        }
        function Invoke-NativeOutput { param([scriptblock]$Call) Invoke-Fake $Call }
        function Invoke-NativeShow { param([scriptblock]$Call) $null = Invoke-Fake $Call }
        function Invoke-NativeQuiet { param([scriptblock]$Call) $null = Invoke-Fake $Call; return $global:LASTEXITCODE }
    }

    BeforeEach {
        $script:Said = @(); $script:Todos = @(); $script:Calls = @()
        $script:Have = @{ 'PyYAML' = '6.0.3'; 'PyMuPDF' = '1.28.2' }
        $script:Outdated = '[]'
        $script:ImportCode = 0
        Remove-Item env:PIP_CONSTRAINT -ErrorAction SilentlyContinue
    }

    It 'pins pymupdf below 2' {
        $CsaDocPyDeps | Should -Contain 'pymupdf>=1.24.3,<2'
    }

    It 'reads versions from pip, with names compared as pip compares them' {
        $script:Have = @{ 'PyMuPDF' = '2.3.0'; 'pymupdf_layout' = '1.0' }
        $have = Get-CsaPipPackages 'python'
        $have['pymupdf'] | Should -Be '2.3.0'
        $have.ContainsKey('pymupdf-layout') | Should -BeTrue
        Get-CsaMajorVersion '2.3.0' | Should -Be 2
        Get-CsaMajorVersion $null | Should -Be 0
    }

    It 'warns and adds a to-do for what pymupdf 2 left, uninstalling nothing' {
        $script:Have['onnxruntime'] = '1.32.0'
        $script:Have['pymupdf4llm'] = '0.2'
        Show-CsaPymupdfLeftovers 'python' (Get-CsaPipPackages 'python')
        $script:Said | Should -Match '^WARN python still has onnxruntime pymupdf4llm, which pymupdf 2 brought in'
        $script:Todos | Should -Be '44|Remove what pymupdf 2 left in python: onnxruntime pymupdf4llm (onnxruntime sends Microsoft telemetry by default)|python -m pip uninstall onnxruntime pymupdf4llm'
        @($script:Calls | Where-Object Text -match 'uninstall').Count | Should -Be 0
    }

    It 'says nothing of the leftovers while pymupdf 2 still needs them' {
        $script:Have = @{ 'PyMuPDF' = '2.3.0'; 'onnxruntime' = '1.32.0' }
        Show-CsaPymupdfLeftovers 'python' (Get-CsaPipPackages 'python')
        $script:Said.Count | Should -Be 0
        $script:Todos.Count | Should -Be 0
    }

    It 'replaces a pymupdf 2 with 1.x, and never imports the 2.x to check' {
        $script:Have['PyMuPDF'] = '2.3.0'
        $script:Have['onnxruntime'] = '1.32.0'
        if ($script:File -eq 'windows-ai-tools.ps1') { Install-DocPythonDeps } else { Update-Python }
        @($script:Calls | Where-Object Text -match 'import yaml, pymupdf').Count | Should -Be 0
        @($script:Calls | Where-Object Text -match "'pymupdf>=1.24.3,<2'").Count | Should -Be 1
        $script:Said | Should -Contain ($script:Said | Where-Object { $_ -match 'Replacing pymupdf 2\.3\.0 with 1\.x' })
        $script:Todos | Should -Match '^44\|Remove what pymupdf 2 left in python: onnxruntime'
    }

    It 'upgrades everything else under the pin, and keeps the person''s own PIP_CONSTRAINT in force' {
        if ($script:File -ne 'windows-update.ps1') { Set-ItResult -Skipped -Because 'only the update script upgrades other packages'; return }
        $env:PIP_CONSTRAINT = 'C:\mine.txt'
        $script:Outdated = '[{"name":"PyMuPDF","version":"1.28.2","latest_version":"2.3.0"},{"name":"requests","version":"2.31","latest_version":"2.33"}]'
        Update-Python
        $up = @($script:Calls | Where-Object { $_.Text -match 'install --upgrade (-c \$constraint )?\$pkg' })
        @($up | ForEach-Object Pkg) | Should -Be @('requests')
        $up[0].Pin | Should -Be 'pymupdf>=1.24.3,<2'
        $up[0].Env | Should -Be 'C:\mine.txt'
        @($script:Calls | Where-Object Text -match "install --upgrade 'pymupdf>=1.24.3,<2'").Count | Should -Be 1
        $env:PIP_CONSTRAINT | Should -Be 'C:\mine.txt'
    }

    It 'leaves a working pymupdf 1.x alone' {
        if ($script:File -eq 'windows-ai-tools.ps1') {
            Install-DocPythonDeps
            $script:Said | Should -Contain 'INFO Document preflight deps already installed; skipping'
        } else {
            Update-Python
            $script:Said | Should -Not -Match 'pymupdf'
        }
        @($script:Calls | Where-Object Text -match 'pymupdf>=').Count | Should -Be 0
        $script:Todos.Count | Should -Be 0
    }
}

Describe 'windows-update.ps1: Update-Python holds pymupdf below 2' {
    BeforeAll {
        $text = (Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/windows-update.ps1").Path) -replace "`r`n", "`n"
        $script:UpdateText = Get-Block $text 'Update-Python'
    }

    It 'never upgrades pymupdf unpinned, and upgrades within 1.x instead' {
        $script:UpdateText | Should -Not -Match "install --upgrade pymupdf\b"
        $script:UpdateText | Should -Match "install --upgrade 'pymupdf>=1.24.3,<2'"
    }
}

Describe 'the pymupdf pin is the same in both Windows scripts' {
    It '<_> is identical in windows-ai-tools.ps1 and windows-update.ps1' -ForEach @('Get-CsaPipPackages', 'Get-CsaMajorVersion', 'Show-CsaPymupdfLeftovers') {
        $a = (Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/windows-ai-tools.ps1").Path) -replace "`r`n", "`n"
        $b = (Get-Content -Raw (Resolve-Path "$PSScriptRoot/../scripts/windows-update.ps1").Path) -replace "`r`n", "`n"
        Get-Block $a $_ | Should -BeExactly (Get-Block $b $_)
    }
}
