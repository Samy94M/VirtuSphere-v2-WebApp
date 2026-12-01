# AU3: scripts/select-ci-lane.sh decides whether a push to main runs the Fast
# lane (the whole span touches only docs/register/) or the full lanes. Every
# case is a real commit sequence in a throwaway Git repository under TestDrive.
# How .github/workflows/ci.yml uses the result is pinned by
# Docker/WebAPI/tests/Static/CiArtifactContractTest.php.
# ASCII only: Windows PowerShell 5.1 reads UTF-8 without BOM as ANSI.

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:Selector = (Join-Path (Join-Path $script:RepoRoot 'scripts') 'select-ci-lane.sh') -replace '\\', '/'
    . (Join-Path (Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib') 'check') 'runtime.ps1')
    $script:ShExe = Find-Sh
    if (-not $script:ShExe) { throw 'sh not found: the lane selection cannot be proven (infrastructure)' }
    $script:GitExe = (Get-Command git -ErrorAction SilentlyContinue).Source
    if (-not $script:GitExe) { throw 'git not found: the lane selection cannot be proven (infrastructure)' }

    $script:Work = Join-Path $TestDrive 'au3'
    New-Item -ItemType Directory -Path $script:Work -Force | Out-Null
    $script:EmptyGitConfig = Join-Path $script:Work 'gitconfig-empty'
    Set-Content -LiteralPath $script:EmptyGitConfig -Value '' -Encoding Ascii
    $script:RepoCounter = 0

    function ConvertTo-NativeArgument {
        param([string]$Value)
        if ($Value -eq '') { return '""' }
        if ($Value -notmatch '[\s"]') { return $Value }
        return '"' + (($Value -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
    }

    # sh's directory first in PATH (Git's sh.exe started directly has no
    # usr/bin otherwise) and a hermetic global Git config.
    function Invoke-Native {
        param(
            [Parameter(Mandatory)][string]$FilePath,
            [string[]]$Arguments = @(),
            [Parameter(Mandatory)][string]$WorkDir,
            [hashtable]$Environment = @{}
        )
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $FilePath
        $psi.Arguments = (@($Arguments | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' ')
        $psi.WorkingDirectory = $WorkDir
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.EnvironmentVariables['PATH'] = (Split-Path $script:ShExe -Parent) + [IO.Path]::PathSeparator + $env:PATH
        $psi.EnvironmentVariables['GIT_CONFIG_GLOBAL'] = $script:EmptyGitConfig
        # The real job runs in GitHub Actions too: its own values must not leak in.
        foreach ($name in @('CI_EVENT_NAME', 'CI_BEFORE', 'CI_AFTER')) { $psi.EnvironmentVariables.Remove($name) }
        foreach ($key in $Environment.Keys) { $psi.EnvironmentVariables[$key] = [string]$Environment[$key] }
        $process = [Diagnostics.Process]::Start($psi)
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Stdout = $stdout.Result; Stderr = $stderr.Result }
    }

    function Invoke-TestGit {
        param([string]$Repo, [Parameter(ValueFromRemainingArguments)][string[]]$Arguments)
        $r = Invoke-Native -FilePath $script:GitExe -Arguments $Arguments -WorkDir $Repo
        if ($r.ExitCode -ne 0) { throw ('git {0} failed: {1}{2}' -f ($Arguments -join ' '), $r.Stdout, $r.Stderr) }
        return $r.Stdout.Trim()
    }

    function Set-RepoFile {
        param([string]$Repo, [string]$Path, [string]$Text = "text`n")
        $file = Join-Path $Repo $Path
        New-Item -ItemType Directory -Force -Path (Split-Path $file -Parent) | Out-Null
        [IO.File]::WriteAllText($file, $Text, (New-Object Text.UTF8Encoding $false))
    }

    function Save-Commit {
        param([string]$Repo, [string]$Message = 'change')
        Invoke-TestGit $Repo add '--all' | Out-Null
        Invoke-TestGit $Repo commit '--quiet' '--allow-empty' '--message' $Message | Out-Null
        return Invoke-TestGit $Repo 'rev-parse' HEAD
    }

    # One base repository, built once; every case works on its own copy.
    $script:Template = Join-Path $script:Work 'template'
    New-Item -ItemType Directory -Path $script:Template -Force | Out-Null
    Invoke-TestGit $script:Template init '--quiet' | Out-Null
    Invoke-TestGit $script:Template 'symbolic-ref' HEAD refs/heads/main | Out-Null
    foreach ($setting in @(
        @('user.name', 'AU3 Test'), @('user.email', 'au3@example.test'),
        @('core.autocrlf', 'false'), @('commit.gpgsign', 'false'), @('core.hooksPath', 'no-hooks')
    )) { Invoke-TestGit $script:Template config $setting[0] $setting[1] | Out-Null }
    Set-RepoFile $script:Template 'docs/register/README.md' "# Register`n"
    Set-RepoFile $script:Template 'docs/register/2026-12-01-A.md' "# A (01.12.2026): one`n`nline 1`nline 2`nline 3`n"
    Set-RepoFile $script:Template 'Docker/app.php' "<?php`n// one`n// two`n// three`n"
    $script:Base = Save-Commit $script:Template 'base'

    function New-TestRepo {
        $script:RepoCounter++
        $repo = Join-Path $script:Work ('repo-' + $script:RepoCounter)
        Copy-Item -LiteralPath $script:Template -Destination $repo -Recurse -Force
        return [pscustomobject]@{ Path = $repo; Base = $script:Base }
    }
    function Invoke-Selector {
        param([string]$Repo, [string]$Before, [string]$After, [string]$EventName = 'push')
        return Invoke-Native -FilePath $script:ShExe -Arguments @($script:Selector) -WorkDir $script:Work -Environment @{
            VIRTUSPHERE_CHECK_ROOT = ($Repo -replace '\\', '/')
            CI_EVENT_NAME = $EventName; CI_BEFORE = $Before; CI_AFTER = $After
        }
    }

    # The whole stdout is asserted: it goes to GITHUB_OUTPUT.
    function Assert-Lane {
        param($Result, [string]$Lane, [string]$Reason)
        $Result.ExitCode | Should -Be 0 -Because $Result.Stderr
        $Result.Stdout | Should -BeExactly ("lane=$Lane`n") -Because $Result.Stderr
        $Result.Stderr | Should -Match $Reason
    }
}

# Git marks its objects read-only, and Pester removes a TestDrive that still
# holds files from a root-level BeforeAll without -Force.
AfterAll {
    if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force }
}

Describe 'select-ci-lane.sh: spans that touch only the register' {
    It 'chooses fast for a changed and a new register file, also with umlauts and spaces in the name' {
        $repo = New-TestRepo
        Set-RepoFile $repo.Path 'docs/register/2026-12-01-A.md' "# A (01.12.2026): two`n"
        Set-RepoFile $repo.Path ('docs/register/2026-12-02 ' + [char]0x00FC + '.md')
        $after = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'fast' 'alle 2 Pfad'
    }

    It 'chooses fast for several register commits' {
        $repo = New-TestRepo
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-B.md'
        Save-Commit $repo.Path | Out-Null
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-C.md'
        $after = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'fast' 'alle 2 Pfad'
    }

    It 'chooses fast for a deleted register file and for a rename inside the register' {
        $repo = New-TestRepo
        Invoke-TestGit $repo.Path mv docs/register/2026-12-01-A.md docs/register/2026-12-02-A.md | Out-Null
        $renamed = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $renamed) 'fast' 'alle 2 Pfad'
        Invoke-TestGit $repo.Path rm '--quiet' docs/register/2026-12-02-A.md | Out-Null
        $deleted = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $renamed $deleted) 'fast' 'alle 1 Pfad'
    }

    It 'chooses fast for a register branch merged over a main that already moved' {
        $repo = New-TestRepo
        Invoke-TestGit $repo.Path checkout '--quiet' '-b' side | Out-Null
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-B.md'
        Save-Commit $repo.Path | Out-Null
        Invoke-TestGit $repo.Path checkout '--quiet' main | Out-Null
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// moved`n"
        $before = Save-Commit $repo.Path
        Invoke-TestGit $repo.Path merge '--quiet' '--no-ff' '--no-edit' side | Out-Null
        $after = Invoke-TestGit $repo.Path 'rev-parse' HEAD
        Assert-Lane (Invoke-Selector $repo.Path $before $after) 'fast' 'alle 1 Pfad'
    }
}

Describe 'select-ci-lane.sh: one path outside the register is enough for full' {
    It 'chooses full for a mixed commit' {
        $repo = New-TestRepo
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-B.md'
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// changed`n"
        $after = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'full' '1 von 2 Pfad'
    }

    It 'reads the whole span, not only the last commit' {
        $repo = New-TestRepo
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// changed`n"
        $code = Save-Commit $repo.Path
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-B.md'
        $after = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'full' '1 von 2 Pfad'
        Assert-Lane (Invoke-Selector $repo.Path $code $after) 'fast' 'alle 1 Pfad'
    }

    It 'counts a change that the same push takes back' {
        $repo = New-TestRepo
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// changed`n"
        Save-Commit $repo.Path | Out-Null
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// one`n// two`n// three`n"
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-B.md'
        $after = Save-Commit $repo.Path
        Invoke-TestGit $repo.Path diff '--name-only' $repo.Base $after | Should -BeExactly 'docs/register/2026-12-02-B.md'
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'full' '1 von 2 Pfad'
    }

    It 'chooses full for a rename out of and into the register' {
        $repo = New-TestRepo
        Invoke-TestGit $repo.Path mv docs/register/2026-12-01-A.md docs/A.md | Out-Null
        $out = Save-Commit $repo.Path
        Invoke-TestGit $repo.Path diff '--name-status' '-M' $repo.Base $out | Should -Match '^R100'
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $out) 'full' '1 von 2 Pfad'
        Invoke-TestGit $repo.Path mv docs/A.md docs/register/2026-12-01-A.md | Out-Null
        $in = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $out $in) 'full' '1 von 2 Pfad'
    }

    It 'chooses full for a deletion outside the register' {
        $repo = New-TestRepo
        Invoke-TestGit $repo.Path rm '--quiet' Docker/app.php | Out-Null
        $after = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'full' '1 von 1 Pfad'
    }

    It 'chooses full for neighbours of the register path: <_>' -ForEach @(
        'docs/register-alt/B.md', 'docs/registerB.md', 'docs/REGISTER.md', 'Docker/docs/register/B.md'
    ) {
        $repo = New-TestRepo
        Set-RepoFile $repo.Path $_
        $after = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'full' '1 von 1 Pfad'
    }

    It 'chooses full when the register directory becomes a file' {
        $repo = New-TestRepo
        Invoke-TestGit $repo.Path rm '--quiet' '-r' docs/register | Out-Null
        Set-RepoFile $repo.Path 'docs/register'
        $after = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'full' '1 von 3 Pfad'
    }

    It 'sees code on a merged branch and code that only the merge commit itself adds' {
        $repo = New-TestRepo
        Invoke-TestGit $repo.Path checkout '--quiet' '-b' side | Out-Null
        Set-RepoFile $repo.Path 'Docker/side.php'
        Save-Commit $repo.Path | Out-Null
        Invoke-TestGit $repo.Path checkout '--quiet' main | Out-Null
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-B.md'
        $before = Save-Commit $repo.Path
        Invoke-TestGit $repo.Path merge '--quiet' '--no-ff' '--no-edit' side | Out-Null
        $merged = Invoke-TestGit $repo.Path 'rev-parse' HEAD
        Assert-Lane (Invoke-Selector $repo.Path $before $merged) 'full' '1 von 1 Pfad'

        Invoke-TestGit $repo.Path checkout '--quiet' '-b' side2 | Out-Null
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-C.md'
        Save-Commit $repo.Path | Out-Null
        Invoke-TestGit $repo.Path checkout '--quiet' main | Out-Null
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-D.md'
        Save-Commit $repo.Path | Out-Null
        Invoke-TestGit $repo.Path merge '--quiet' '--no-ff' '--no-commit' side2 | Out-Null
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// in the merge`n"
        $evil = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $merged $evil) 'full' '1 von 3 Pfad'
    }
}

Describe 'select-ci-lane.sh: both path sets are needed at a merge' {
    BeforeEach {
        # main changes code and register, side only the register; the merge is open.
        $repo = New-TestRepo
        Invoke-TestGit $repo.Path checkout '--quiet' '-b' side | Out-Null
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-B.md'
        Save-Commit $repo.Path | Out-Null
        Invoke-TestGit $repo.Path checkout '--quiet' main | Out-Null
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// moved`n"
        $before = Save-Commit $repo.Path
        Invoke-TestGit $repo.Path merge '--quiet' '--no-ff' '--no-commit' side | Out-Null
    }

    It 'the commit paths catch code in the merge commit that the next commit takes back' {
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// in the merge`n"
        $merge = Save-Commit $repo.Path
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// moved`n"
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-C.md'
        Invoke-TestGit $repo.Path add '--all' | Out-Null
        # As a merge whose result equals main, the take-back itself names no code path.
        $tree = Invoke-TestGit $repo.Path 'write-tree'
        $after = Invoke-TestGit $repo.Path 'commit-tree' $tree '-p' $merge '-p' $before '-m' 'take back'
        Assert-Lane (Invoke-Selector $repo.Path $before $after) 'full' '1 von 3 Pfad'
    }

    It 'the span ends catch a merge that drops code of main' {
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// one`n// two`n// three`n"
        $after = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $before $after) 'full' '1 von 2 Pfad'
    }
}

Describe 'select-ci-lane.sh: doubt chooses full' {
    BeforeAll {
        $script:Shared = New-TestRepo
        Set-RepoFile $script:Shared.Path 'docs/register/2026-12-02-B.md'
        $script:SharedAfter = Save-Commit $script:Shared.Path
    }

    It 'the shared span itself is fast, so each case below proves its own reason' {
        Assert-Lane (Invoke-Selector $script:Shared.Path $script:Shared.Base $script:SharedAfter) 'fast' 'alle 1 Pfad'
    }

    It 'chooses full for an empty span and for a span of empty commits' {
        $repo = New-TestRepo
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $repo.Base) 'full' 'leere Spanne'
        $after = Save-Commit $repo.Path 'empty'
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'full' 'leere Spanne'
    }

    It 'chooses full for an unusable before: <Name>' -ForEach @(
        @{ Name = 'unknown commit'; Before = ('1' * 40); Reason = 'Vorgaenger ist im Checkout unbekannt' }
        @{ Name = 'first push'; Before = ('0' * 40); Reason = 'Vorgaenger ist im Checkout unbekannt' }
        @{ Name = 'empty'; Before = ''; Reason = 'keine Commit-ID' }
        @{ Name = 'ref name'; Before = 'HEAD~1'; Reason = 'keine Commit-ID' }
        @{ Name = 'option'; Before = '--help'; Reason = 'keine Commit-ID' }
        @{ Name = 'short id'; Before = 'abcdef1'; Reason = 'keine Commit-ID' }
        @{ Name = 'shell text'; Before = '$(echo x); lane=fast'; Reason = 'keine Commit-ID' }
    ) {
        Assert-Lane (Invoke-Selector $script:Shared.Path $Before $script:SharedAfter) 'full' $Reason
    }

    It 'chooses full for an unknown or malformed end of the span' {
        $repo = New-TestRepo
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base ('1' * 40)) 'full' 'Ende der Spanne ist im Checkout unbekannt'
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base 'HEAD') 'full' 'Ende der Spanne ist keine Commit-ID'
    }

    It 'chooses full when before is not an ancestor (forced push)' {
        $repo = New-TestRepo
        Set-RepoFile $repo.Path 'Docker/app.php' "<?php`n// dropped`n"
        $dropped = Save-Commit $repo.Path
        Invoke-TestGit $repo.Path reset '--quiet' '--hard' $repo.Base | Out-Null
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-B.md'
        $after = Save-Commit $repo.Path
        Assert-Lane (Invoke-Selector $repo.Path $dropped $after) 'full' 'kein Vorfahr'
    }

    It 'chooses full for another trigger: <_>' -ForEach @('pull_request', 'workflow_dispatch', 'schedule', '') {
        Assert-Lane (Invoke-Selector $script:Shared.Path $script:Shared.Base $script:SharedAfter -EventName $_) 'full' 'kein Push'
    }

    It 'chooses full in a shallow checkout' {
        $repo = New-TestRepo
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-B.md'
        $after = Save-Commit $repo.Path
        Set-RepoFile $repo.Path '.git/shallow' ($repo.Base + "`n")
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'full' 'flacher Checkout'
    }

    It 'chooses full outside a Git work tree' {
        $dir = Join-Path $script:Work 'no-git'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Assert-Lane (Invoke-Selector $dir ('1' * 40) ('2' * 40)) 'full' 'kein Git-Arbeitsbaum'
    }

    It 'chooses full when Git cannot read an object of the span' {
        $repo = New-TestRepo
        Set-RepoFile $repo.Path 'docs/register/2026-12-02-B.md'
        $after = Save-Commit $repo.Path
        $tree = Invoke-TestGit $repo.Path 'rev-parse' ($after + '^{tree}')
        Remove-Item -LiteralPath (Join-Path $repo.Path ('.git/objects/{0}/{1}' -f $tree.Substring(0, 2), $tree.Substring(2))) -Force
        Assert-Lane (Invoke-Selector $repo.Path $repo.Base $after) 'full' 'gescheitert'
    }
}
