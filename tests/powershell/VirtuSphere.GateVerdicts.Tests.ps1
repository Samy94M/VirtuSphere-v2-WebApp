# AU9: gates that could be green without checking anything, and the label of a
# run without a verdict. The pushed span of name-denylist, the csp-patterns modes
# and the empty PHPUnit suite run end to end in scripts/test-guards.ps1; this file
# holds the decisions that need no container.
# ASCII only: Windows PowerShell 5.1 reads UTF-8 without BOM as ANSI.

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:ModuleDir = Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib') 'check'
    . (Join-Path $script:ModuleDir 'runtime.ps1')
    . (Join-Path $script:ModuleDir 'registry.ps1')
    . (Join-Path $script:ModuleDir 'gates-fast.ps1')
    . (Join-Path $script:ModuleDir 'gates-integration.ps1')

    # The registered gates of both modules, as check.ps1 would register them.
    $gates = New-Object System.Collections.ArrayList
    $allLanes = @('Fast', 'Integration', 'Release')
    $intRel = @('Integration', 'Release')
    Register-FastCheckGates
    Register-IntegrationCheckGates
    $script:Gates = $gates

    function Get-GateBody {
        param([string]$Name)
        $found = @($script:Gates | Where-Object { $_.Name -eq $Name })
        if ($found.Count -ne 1) { throw ('gate not registered exactly once: ' + $Name) }
        return $found[0].Body
    }
    function New-ToolResult {
        param([int]$ExitCode, [string[]]$Output = @(), [bool]$StartFailed = $false)
        return @{ ExitCode = $ExitCode; Output = $Output; StartFailed = $StartFailed }
    }
}

Describe 'powershell-tests labels a run without a verdict with its own reason (W-08)' {
    BeforeEach {
        $scriptDir = Join-Path $script:RepoRoot 'scripts'
        $script:Child = $null
        Mock Invoke-Tool { return $script:Child }
    }

    It 'is infrastructure_error with the reason of the runner, not "module missing"' {
        $script:Child = New-ToolResult 3 @(
            '[3/3] RUN  Pester (tests\powershell)',
            '[Teil 1/3]   [+] infrastructure_error Module fehlen',
            '[2/3] infrastructure_error Pester-Teil 2/3: kein Ergebnis (Exit 9, 1.0s)',
            '[3/3] infrastructure_error Pester (tests\powershell): Pester-Teil(e) 2 ohne Ergebnis')
        $outcome = & (Get-GateBody 'powershell-tests')
        $outcome.class | Should -Be 'infrastructure_error'
        $outcome.detail | Should -Be 'PowerShell-Pruefungen ohne Urteil: Pester (tests\powershell): Pester-Teil(e) 2 ohne Ergebnis'
    }

    It 'names every unit without a verdict and says so when the runner named none' {
        $script:Child = New-ToolResult 3 @(
            '[1/3] infrastructure_error PSScriptAnalyzer (Powershell-MECM): Modul PSScriptAnalyzer fehlt',
            '[3/3] infrastructure_error Pester (tests\powershell): Modul Pester 5.7.1 fehlt')
        (& (Get-GateBody 'powershell-tests')).detail | Should -Be ('PowerShell-Pruefungen ohne Urteil: PSScriptAnalyzer (Powershell-MECM): Modul PSScriptAnalyzer fehlt; ' +
            'Pester (tests\powershell): Modul Pester 5.7.1 fehlt')
        $script:Child = New-ToolResult 3 @('abgebrochen')
        (& (Get-GateBody 'powershell-tests')).detail | Should -Be 'PowerShell-Pruefungen ohne Urteil: run-pester.ps1 nannte keinen Grund'
    }

    It 'stays fail on exit 1 whatever the output says, and names a unit without a verdict next to it' {
        $script:Child = New-ToolResult 1 @('[1/3] fail PSScriptAnalyzer (Powershell-MECM): 1 Befund(e)',
            '[3/3] infrastructure_error Pester (tests\powershell): Pester-Teil(e) 2 ohne Ergebnis')
        $outcome = & (Get-GateBody 'powershell-tests')
        $outcome.class | Should -Be 'fail'
        $outcome.detail | Should -Be 'PowerShell-Pruefungen rot, dazu ohne Urteil: Pester (tests\powershell): Pester-Teil(e) 2 ohne Ergebnis (exit 1)'
        $script:Child = New-ToolResult 1 @('[3/3] fail Pester (tests\powershell): 1 Test(s) rot')
        (& (Get-GateBody 'powershell-tests')).detail | Should -Be 'PowerShell-Pruefungen rot (exit 1)'
    }

    It 'shows skips and environment of a green run in the gate detail (T-12)' {
        $script:Child = New-ToolResult 0 @('    Pester-Umgebung Linux, PowerShell 7.4: 1972 gruen, 19 uebersprungen, 0 unentschieden, 0 nicht gelaufen')
        $outcome = & (Get-GateBody 'powershell-tests')
        $outcome.class | Should -Be 'pass'
        $outcome.detail | Should -Be 'PSScriptAnalyzer und Pester gruen (Linux, PowerShell 7.4: 1972 gruen, 19 uebersprungen, 0 unentschieden, 0 nicht gelaufen)'
    }

    It 'reports a runner that never started as infrastructure_error' {
        $script:Child = New-ToolResult 127 @('nicht gefunden') $true
        (& (Get-GateBody 'powershell-tests')).class | Should -Be 'infrastructure_error'
    }
}

Describe 'no Pester test claims an undecided result for a platform (T-12)' {
    It 'keeps Set-ItResult -Inconclusive to missing prerequisites' {
        # run-pester.ps1 gives a run with an undecided test no verdict. A test that
        # only belongs to one platform is -Skipped.
        $found = @(Get-ChildItem -LiteralPath $PSScriptRoot -Recurse -File -Filter '*.Tests.ps1' | ForEach-Object {
                foreach ($line in [System.IO.File]::ReadAllLines($_.FullName)) {
                    if ($line -match 'Set-ItResult\s+-Inconclusive') { $_.Name + ': ' + $line.Trim() }
                }
            } | Where-Object { $_ -notlike 'VirtuSphere.GateVerdicts.Tests.ps1:*' })
        @($found | Where-Object { $_ -match '\$env:OS|IsWindows|OnWindows|PSEdition' }) | Should -BeNullOrEmpty
    }
}

Describe 'a PHPUnit gate without a test is not green (W-10)' {
    BeforeEach {
        $script:JUnit = Join-Path $TestDrive ('junit-' + [guid]::NewGuid().ToString('N') + '.xml')
        function Set-JUnit {
            param([string]$Cases)
            [System.IO.File]::WriteAllText($script:JUnit, '<?xml version="1.0"?><testsuites><testsuite name="unit">' + $Cases + '</testsuite></testsuites>')
        }
    }

    It 'passes with the test count of the report' {
        Set-JUnit '<testcase name="a"/><testsuite name="inner"><testcase name="b"/></testsuite>'
        $outcome = Format-PhpUnitResult (New-ToolResult 0) $script:JUnit 'gruen' 'rot'
        $outcome.class | Should -Be 'pass'
        $outcome.detail | Should -Be 'gruen, 2 Test(s)'
    }

    It 'is infrastructure_error on exit 0 with zero tests, without a report or with an unreadable one' {
        Set-JUnit ''
        (Format-PhpUnitResult (New-ToolResult 0) $script:JUnit 'gruen' 'rot').class | Should -Be 'infrastructure_error'
        [System.IO.File]::WriteAllText($script:JUnit, '<testsuites')
        (Format-PhpUnitResult (New-ToolResult 0) $script:JUnit 'gruen' 'rot').class | Should -Be 'infrastructure_error'
        (Format-PhpUnitResult (New-ToolResult 0) ($script:JUnit + '.missing') 'gruen' 'rot').class | Should -Be 'infrastructure_error'
    }

    It 'stays fail on a red run with or without a report' {
        Set-JUnit '<testcase name="a"/>'
        $red = Format-PhpUnitResult (New-ToolResult 1) $script:JUnit 'gruen' 'rot'
        $red.class | Should -Be 'fail'
        $red.detail | Should -Be 'rot (exit 1)'
        (Format-PhpUnitResult (New-ToolResult 255) ($script:JUnit + '.missing') 'gruen' 'rot').class | Should -Be 'fail'
        Set-JUnit ''
        (Format-PhpUnitResult (New-ToolResult 1) $script:JUnit 'gruen' 'rot').detail | Should -Be 'rot, 0 Tests im Bericht (exit 1)'
    }

    It 'passes --fail-on-empty-test-suite and reads its own report in both gates' {
        foreach ($case in @(@{ Gate = 'phpunit-unit'; Report = 'phpunit-unit.xml' }, @{ Gate = 'phpunit-full'; Report = 'phpunit-full.xml' })) {
            $body = [string](Get-GateBody $case.Gate)
            $body | Should -Match "'--fail-on-skipped', '--fail-on-empty-test-suite'," -Because $case.Gate
            $body | Should -Match ("'--log-junit', '/qa-evidence/" + [regex]::Escape($case.Report) + "'") -Because $case.Gate
            $body | Should -Match ("Format-PhpUnitResult \`$r \(Join-Path \`$artifactDir '" + [regex]::Escape($case.Report) + "'\)") -Because $case.Gate
            $body | Should -Not -Match 'Format-ToolResult' -Because $case.Gate
        }
    }
}

Describe 'csp-patterns reads the whole tree in the Release lane (W-05)' {
    BeforeEach {
        $script:Child = $null
        $script:Modes = @()
        Mock Invoke-CheckShell { $script:Modes += $Arguments; return $script:Child }
    }

    It 'asks for --tree in the Release lane and for --worktree in the others' {
        $script:Child = New-ToolResult 0 @('7 PHP-Datei(en) geprueft (--x)')
        foreach ($Lane in @('Fast', 'Integration', 'Release', 'release')) { (& (Get-GateBody 'csp-patterns')).class | Should -Be 'pass' }
        $script:Modes | Should -Be @('--worktree', '--worktree', '--tree', '--tree')
    }

    It 'names the number of scanned files and is never green without it' {
        $Lane = 'Release'
        $script:Child = New-ToolResult 0 @('WARN: [csp.line-budget] x', '655 PHP-Datei(en) geprueft (--tree)')
        (& (Get-GateBody 'csp-patterns')).detail | Should -Be '655 PHP-Datei(en) geprueft (--tree), keine harten CSP-Befunde (1 Warnung(en))'
        $script:Child = New-ToolResult 0
        (& (Get-GateBody 'csp-patterns')).class | Should -Be 'infrastructure_error'
        foreach ($id in @('no-git', 'git-error', 'scan-error', 'zero-match')) {
            $script:Child = New-ToolResult 2 @('BLOCK: [csp.' + $id + '] x')
            (& (Get-GateBody 'csp-patterns')).class | Should -Be 'infrastructure_error' -Because $id
        }
        $script:Child = New-ToolResult 2 @('BLOCK: [csp.nonce] x', '655 PHP-Datei(en) geprueft (--tree)')
        (& (Get-GateBody 'csp-patterns')).class | Should -Be 'fail'
    }
}

Describe 'name-denylist is never green without a checked commit or file (W-01)' {
    BeforeEach {
        $repoRoot = $TestDrive -replace '\\', '/'
        $shExe = 'sh'
        $script:Child = $null
        Mock Test-Command { return $true }
        Mock Invoke-CheckShell { return $script:Child }
        Mock Get-NameDenylistScope { return @{ Outcome = $null; Arguments = @('--range', 'a..b'); Label = 'a..b' } }
    }

    It 'needs a result line that counts something' {
        $script:Child = New-ToolResult 0 @('[0/2] Namensschutz ueber 2 Commit(s)', '2 Commit(s) ohne Treffer.')
        $outcome = & (Get-GateBody 'name-denylist')
        $outcome.class | Should -Be 'pass'
        $outcome.detail | Should -Be 'a..b: 2 Commit(s) ohne Treffer.'
        $script:Child = New-ToolResult 0 @('Stand HEAD ohne Treffer, 4199 Datei(en) geprueft.')
        (& (Get-GateBody 'name-denylist')).class | Should -Be 'pass'
        foreach ($empty in @('Bereich a..b enthaelt keine Commits.', 'Stand HEAD ohne Treffer, 0 Datei(en) geprueft.', '')) {
            $script:Child = New-ToolResult 0 @($empty)
            (& (Get-GateBody 'name-denylist')).class | Should -Be 'infrastructure_error' -Because $empty
        }
        $script:Child = New-ToolResult 1 @('1 von 2 Commit(s) mit Treffer.')
        (& (Get-GateBody 'name-denylist')).class | Should -Be 'fail'
    }
}
