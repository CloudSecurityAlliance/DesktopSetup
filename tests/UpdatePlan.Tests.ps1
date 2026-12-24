# Pester tests for #229 item 2 on Windows: the updater's plan names the plugin marketplaces and
# the CSA MCP server only when Claude Code is installed, as macos-update.sh's preflight does.
# Without claude, Install-Plugins and Register-CSAMcpServer return at once, so a plan that named
# them promised a step the run never takes.
#
# Show-Preflight is taken from the shipping script's syntax tree and rendered; what it prints is
# read from the information stream Write-Host writes to (6), as the console shows it. Every
# function it calls is replaced by an empty stand-in, so only its own lines are read.

BeforeAll {
    $path = (Resolve-Path "$PSScriptRoot/../scripts/windows-update.ps1").Path
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
    if ($errors) { throw "cannot parse ${path}: $($errors.Count) error(s)" }
    $definition = $ast.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Show-Preflight' }, $true)
    if (-not $definition) { throw "$path does not define Show-Preflight" }
    . ([scriptblock]::Create($definition.Extent.Text))

    # A stand-in for each script function it calls (a cmdlet such as Write-Host stays real),
    # except Has-Command, whose own parameters the tests' mocks filter on.
    $defined = @{}
    foreach ($f in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        $defined[$f.Name] = $true
    }
    foreach ($call in $definition.Body.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $name = $call.GetCommandName()
        if ($name -and $defined.ContainsKey($name) -and $name -notin 'Show-Preflight', 'Has-Command') {
            . ([scriptblock]::Create("function $name { param([Parameter(ValueFromRemainingArguments)]`$Rest) }"))
        }
    }
    function script:Has-Command { param([string]$Name) }
    $CSA_MCP_NAME = 'csa-mcp'
    $CSA_INTERNAL_SETUPS = @('csa-one-setup.ps1')

    function script:Get-Shown {
        param([scriptblock]$Block)
        @(& $Block 6>&1 | ForEach-Object { "$_" })
    }
}

Describe 'windows-update.ps1: the plan names only what the run will do (#229 item 2)' {
    It 'names the marketplaces and the CSA MCP server when Claude Code is installed' {
        Mock Has-Command { $true }
        $shown = Get-Shown { Show-Preflight }
        @($shown | Where-Object { $_ -like '  Plugin marketplaces:*' }).Count | Should -Be 1
        @($shown | Where-Object { $_ -like '  CSA MCP server     :*' }).Count | Should -Be 1
    }

    It 'names neither without Claude Code, and says Claude Code is skipped' {
        Mock Has-Command { $Name -ne 'claude' }
        $shown = Get-Shown { Show-Preflight }
        $shown | Where-Object { $_ -like '*Plugin marketplaces*' } | Should -BeNullOrEmpty
        $shown | Where-Object { $_ -like '*CSA MCP server*' } | Should -BeNullOrEmpty
        $shown | Where-Object { $_ -like '*sign in with a free CSA account*' } | Should -BeNullOrEmpty
        @($shown | Where-Object { $_ -like '  Claude Code        : skipped*' }).Count | Should -Be 1
    }
}
