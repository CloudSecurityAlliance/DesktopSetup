# Pester tests for #229 item 4 on Windows: the work tools name and join their apps as macOS does.
# macOS builds the same text with csa_labels in macos-work-tools.sh. Join-Labels and the two app
# lists are taken from the shipping script.

BeforeAll {
    $script:Path = (Resolve-Path "$PSScriptRoot/../scripts/windows-work-tools.ps1").Path
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Path, [ref]$null, [ref]$errors)
    if ($errors) { throw "cannot parse $($script:Path): $($errors.Count) error(s)" }
    $definition = $ast.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Join-Labels' }, $true)
    if (-not $definition) { throw "$($script:Path) does not define Join-Labels" }
    . ([scriptblock]::Create($definition.Extent.Text))
    $text = Get-Content -Raw $script:Path
    foreach ($name in 'CoreApps', 'DevWingetApps') {
        $list = [regex]::Match($text, "(?ms)^\`$$name = @\(.*?^\)").Value
        if (-not $list) { throw "$($script:Path) does not define `$$name" }
        . ([scriptblock]::Create($list))
    }
}

Describe 'The work tools name their apps as macOS does (#229)' {
    It 'joins the core apps in the next steps as macOS does' {
        Join-Labels $CoreApps ', and ' | Should -Be '1Password, Slack, Zoom, Google Chrome, and Microsoft Office'
    }

    It 'calls the editor VS Code, as macOS and both summaries do' {
        Join-Labels $DevWingetApps | Should -Be 'VS Code, AWS CLI'
    }

    It 'joins one app, or none, without a separator' {
        Join-Labels @(@{ Label = 'Slack' }) ', and ' | Should -Be 'Slack'
        Join-Labels @() ', and ' | Should -Be ''
    }

    It 'builds the next steps from the list' {
        $text | Should -Match ([regex]::Escape('Write-Host "  - Sign in to $(Join-Labels $CoreApps '', and '')"'))
    }
}
