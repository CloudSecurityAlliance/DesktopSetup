#!/usr/bin/env bash
# Everything CI runs, locally, in one command. Run it before pushing.
#
#   ./tools/check-all.sh
#
# What this proves and what it does not: `pwsh` on macOS is PowerShell 7, and the Windows
# scripts run under Windows PowerShell 5.1. The two differ on the very behaviour the
# Invoke-Native* wrappers exist for — see tests/NativeWrappers.Tests.ps1 for the measured
# table. So a green run here means "parses, analyses clean, and the wrapper contracts hold";
# it does not mean "works on Windows". Only a Windows machine proves that.
set -uo pipefail
cd "$(dirname "$0")/.."

fail=0
skipped=0
skipped_names=""
current_step=""
# The label is remembered as well as printed, so a skip can say WHICH check it was.
step() { current_step="$1"; printf '\n\033[1m==> %s\033[0m\n' "$1"; }
# Exit 77 means "could not run on this platform", not "passed". A check that cannot fail
# must never be counted as one that passed, so the summary reports skips separately - and
# NAMES them, because a bare "1 check(s) SKIPPED" is a number you read past. Knowing a check
# did not run is only useful if you know WHICH, and the name is free: step() already has it.
#
# (This was first written up as the cause of two scripts reaching CI without a version bump.
# It was not. That run's only skip was "debug mode shows prompts";
# check-script-versions.py exited 0, about the empty set, because its diff was commit-scoped
# and the edits were uncommitted - fixed there, not here.)
check() {
  "$@"; local rc=$?
  case $rc in
    0)  ;;
    77) skipped=$((skipped + 1))
        skipped_names="${skipped_names}${skipped_names:+|}${current_step:-$1}" ;;
    *)  fail=1; printf '\033[31m    FAILED: %s\033[0m\n' "$1" ;;
  esac
  # Return the command's own status. Without this, check() returned printf's 0 on failure, so
  # `check shellcheck … && echo clean` printed FAILED and then "clean" on the same run.
  return $rc
}

# Taken BEFORE any check runs, so the comparison at the end is "what did the suite change",
# not "is the tree clean" — the latter fails for anyone running this mid-edit, which is
# everyone, and a check that fails during normal work gets commented out (#72).
tree_before="$(git status --porcelain --untracked-files=all 2>/dev/null)"

step "bash -n"
for f in scripts/*.sh; do
  bash -n "$f" || { fail=1; echo "    FAILED: $f"; }
done
[[ $fail -eq 0 ]] && echo "    all shell scripts parse"

# The shellcheck CI runs, not whichever is installed: a local 0.11.0 once said "clean" where CI's
# 0.9.0 failed (#186). The tool pins one version for both, fetches it (sha256-checked, cached
# outside the repo), and exits 77, named below, when it can only run another version clean.
step "shellcheck, the version CI pins"
check python3 tools/check-shellcheck.py
check python3 tools/check-shellcheck.py --self-test

step "duplication"
check python3 tools/check-duplication.py --diff

step "native-call guards"
check python3 tools/check-powershell-native.py

step "pipeline assignments cannot kill the script"
check python3 tools/check-pipeline-assignments.py

step "paste safety"
check python3 tools/check-paste-safety.py

step "no CR in the index of anything we serve to a shell"
check python3 tools/check-line-endings.py

step "a changed script must bump its version"
check python3 tools/check-script-versions.py

step "the internal-setup list agrees across all six scripts"
check python3 tests/test_internal_setup_lists.py

step "the CSA Python pin is declared in all six scripts and they agree"
check python3 tests/test_python_pins.py
check python3 tests/test_python_pins.py --self-test

step "the log records what the user saw, prompts included"
check python3 tools/check-log-coverage.py

step "no tail-position conditionals under set -e"
check python3 tools/check-shell-tail-conditionals.py

step "every macOS script has a Windows counterpart with matching steps"
check python3 tools/check-parity.py
check python3 tools/check-same-words.py
check python3 tools/check-same-words.py --self-test

# Self-tests before it reports (exit 2 if the self-test fails); --self-test prints each case.
step "each work-tools script names its app sets once, and every consumer reads them"
check python3 tools/check-app-lists.py

step "the refresh tool can still report what moved"
check python3 tools/csa-refresh.py --self-test

step "TODO.md cites functions that exist, never line numbers"
check python3 tools/check-todo-citations.py

step "debug mode shows prompts"
check python3 tests/test_prompt_visibility.py

step "a headless run must not block on a prompt"
check python3 tests/test_headless.py

step "npm output filter"
check python3 tests/test_npm_output_filter.py

step "npm updates only what npm installed; npm itself is Homebrew's"
check python3 tests/test_homebrew_owns_npm.py

step "version floors"
check python3 tests/test_version_floors.py

step "macOS names one CSA Python: the 3.14 standard build, verified by running it"
check python3 tests/test_csa_python.py

step "venv replacement safety"
check python3 tests/test_venv_replacement.py

# Needs uv and PyPI; exits 77 (skipped, and named) without them. CI runs it in its own workflow,
# .github/workflows/doc-deps.yml (pull requests on the two scripts, and weekly), where it must run.
step "the document deps never bring in onnxruntime, resolved for real"
check python3 tools/check-doc-deps-resolve.py
check python3 tools/check-doc-deps-resolve.py --self-test

step "a failing tool must not kill the installer"
check python3 tests/test_survives_tool_failure.py

step "claude.ai connector tool changes only what it says"
check python3 tests/test_claude_connectors.py

# CI runs this under python3 and, on macOS, Apple's /usr/bin/python3 (3.9), which is what a stock
# Mac runs the audit with. That stub opens an install dialog without the Command Line Tools.
step "the CSA registration audit says what is wrong with each registration, and apply re-points only a planned dead one"
check python3 tests/test_mcp_registrations.py
check python3 tests/test_mcp_registrations.py --self-test
if [[ "$(uname -s)" == Darwin ]] && xcode-select -p >/dev/null 2>&1; then
  check /usr/bin/python3 tests/test_mcp_registrations.py
fi

step "the summary names one interpreter and reports its pip"
check python3 tests/test_summary_interpreter.py

step "a desktop app is replaced only after it is quit, and never mistaken for a look-alike"
check python3 tests/test_desktop_apps.py

step "a running AI client is named by its image path, never its name or the installer's own ancestry"
check python3 tests/test_running_clients.py

step "a Homebrew Codex CLI is migrated whether it is a cask or a formula"
check python3 tests/test_codex_migration.py

step "Antigravity CLI is kept only when Google signed it"
check python3 tests/test_antigravity.py

step "the old Claude Code goes only after the new one runs"
check python3 tests/test_claude_migration.py

step "the update plan says when its Homebrew list may be behind what brew update will see"
check python3 tests/test_brew_outdated_plan.py

step "a failed download is not a success, in every documented macOS command"
check python3 tests/test_install_command.py
check python3 tests/test_install_command.py --self-test

step "a leftover SSH rule does not stop the marketplaces"
check python3 tests/test_marketplace_https.py
check python3 tests/test_marketplace_https.py --self-test
check python3 tests/test_brew_access.py
check python3 tests/test_brew_access.py --self-test

step "a failed claude command's reason is shown, whichever stream it was printed on"
check python3 tests/test_failure_reason_shown.py
check python3 tests/test_failure_reason_shown.py --self-test

step "a Homebrew the macOS installers set up stays on PATH in new terminals, and the banner says so only then"
check python3 tests/test_brew_shellenv.py
check python3 tests/test_brew_shellenv.py --self-test
step "the work tools name and join their apps the same way on macOS and Windows"
check python3 tests/test_work_tools_labels.py
check python3 tests/test_work_tools_labels.py --self-test

step "AI conversation history is kept for 90 days, and nobody's own choice is overridden"
check python3 tests/test_history_retention.py
check python3 tests/test_history_retention.py --self-test

step "a run that fails says so, in its exit status and in the closing list"
check python3 tests/test_failures_are_reported.py
check python3 tests/test_failures_are_reported.py --self-test

step "the plan must cover what main() runs"
check python3 tools/check-plan-covers-steps.py

step "every fetch of this repository's raw files sends Cache-Control: no-cache"
check python3 tools/check-no-cache.py

if command -v pwsh >/dev/null; then
  step "powershell parse"
  check pwsh -NoProfile -c '
    $bad = $false
    Get-ChildItem scripts/*.ps1 | ForEach-Object {
      $e = $null
      [System.Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$null,[ref]$e) | Out-Null
      if ($e) { $bad = $true; Write-Host "    FAIL $($_.Name)"; $e | ForEach-Object { Write-Host "      $($_.Extent.StartLineNumber): $($_.Message)" } }
      else { Write-Host "    ok $($_.Name)" }
    }
    if ($bad) { exit 1 }'

  step "PSScriptAnalyzer"
  check pwsh -NoProfile -c '
    if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) { Write-Host "    skipped (Install-Module PSScriptAnalyzer -Scope CurrentUser)"; exit 77 }
    $r = Invoke-ScriptAnalyzer -Path scripts -Recurse -Severity Error
    if ($r) { $r | Format-Table -AutoSize; exit 1 }
    Write-Host "    no errors"'

  step "Pester"
  check pwsh -NoProfile -c '
    # 5.7.1 specifically — see the note in .github/workflows/lint.yml. Matching CI matters
    # more than being current: Pester 6 aborts the whole run under Windows PowerShell 5.1.
    if (-not (Get-Module -ListAvailable Pester | Where-Object Version -eq 5.7.1)) {
      Write-Host "    skipped (Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser)"; exit 77 }
    Remove-Module Pester -Force -ErrorAction SilentlyContinue
    Import-Module Pester -RequiredVersion 5.7.1
    $c = New-PesterConfiguration
    $c.Run.Path = "tests"; $c.Run.Exit = $true; $c.Output.Verbosity = "Normal"
    Invoke-Pester -Configuration $c'

  # CI's Windows job runs the suite under Windows PowerShell 5.1 too, the runtime the scripts
  # target, and the only place its native-stderr behaviour is exercised; on a Windows host this
  # does the same. 5.1 sees only its own module folders, so Pester 5.7.1 installed for pwsh 7
  # (Documents\PowerShell\Modules) is found there as well. Run from Git Bash, so the `sh` the
  # wrapper tests call is on PATH; from a bare powershell.exe they fail for want of it (#163).
  if command -v powershell.exe >/dev/null; then
    step "Pester under Windows PowerShell 5.1"
    check powershell.exe -NoProfile -Command '
      $m = Get-Module -ListAvailable Pester | Where-Object Version -eq 5.7.1 | Select-Object -First 1
      $p = if ($m) { $m.Path } else { Join-Path ([Environment]::GetFolderPath("MyDocuments")) "PowerShell\Modules\Pester\5.7.1\Pester.psd1" }
      if (-not (Test-Path -LiteralPath $p)) {
        Write-Host "    skipped (Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser, from powershell.exe)"; exit 77 }
      Import-Module $p
      $c = New-PesterConfiguration
      $c.Run.Path = "tests"; $c.Run.Exit = $true; $c.Output.Verbosity = "Normal"
      Invoke-Pester -Configuration $c'
  fi
else
  printf '\n\033[33m==> powershell checks skipped — brew install powershell\033[0m\n'
fi

# Last, so it sees everything the steps above did. Every assertion in the suite can pass while
# the run itself does damage: test_version_floors.py once installed a 167 MB Python into the
# repo on every Windows run and reported success (#67), found by `git status`, not by this
# script. --untracked-files=all because that is exactly the shape it took — a new directory.
# Known limit: a file that was ALREADY modified before the run and is modified again shows the
# same porcelain line both times, so an edit to an already-dirty file is not detected.
step "the checks must not change the working tree"
tree_after="$(git status --porcelain --untracked-files=all 2>/dev/null)"
if [[ "$tree_before" == "$tree_after" ]]; then
  echo "    unchanged"
else
  fail=1
  printf '\033[31m    FAILED: the checks changed the working tree:\033[0m\n'
  diff <(printf '%s\n' "$tree_before") <(printf '%s\n' "$tree_after") | sed -n 's/^[<>] /      /p'
fi

printf '\n'
if [[ $fail -eq 0 ]]; then
  printf '\033[32mall checks passed\033[0m — note this does NOT prove the .ps1 scripts work on Windows\n'
  if [[ $skipped -gt 0 ]]; then
    printf '\033[33m%d check(s) SKIPPED on this platform\033[0m - they did not pass, they did not run:\n' "$skipped"
    printf '%s\n' "$skipped_names" | tr '|' '\n' | sed 's/^/      - /'
  fi
else
  printf '\033[31msome checks failed\033[0m\n'
fi
exit $fail
