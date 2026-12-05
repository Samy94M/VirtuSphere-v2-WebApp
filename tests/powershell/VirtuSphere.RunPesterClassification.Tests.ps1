# Klassifikation des blockierenden Pester-Laufs in scripts/run-pester.ps1: ein
# kaputter Lauf darf nie als gruen enden. Der Runner laeuft als Kindprozess gegen
# ein Testdouble des Pester-Moduls in exakt der Version aus tool-lock.json. Das
# Double liefert je Szenario ein festes Ergebnisobjekt. So wird die Klassifikation
# des Runners selbst ausgefuehrt, ohne von Pester-Interna abzuhaengen.

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:RealRunner = Join-Path (Join-Path $script:RepoRoot 'scripts') 'run-pester.ps1'
    $realLock = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'tool-lock.json') -Raw | ConvertFrom-Json
    $script:PesterVersion = [string]$realLock.powershellModules.Pester
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    # Kindprozess auf dem Host dieser Suite (Windows PowerShell 5.1 oder pwsh).
    $script:EngineExe = (Get-Process -Id $PID).Path

    # Testdouble: nur New-PesterConfiguration und Invoke-Pester. Das Szenario
    # kommt aus der Umgebung des Kindprozesses (VS_STUB_SCENARIO).
    $script:StubRoot = Join-Path $TestDrive 'stub-modules'
    $stubDir = Join-Path (Join-Path $script:StubRoot 'Pester') $script:PesterVersion
    New-Item -ItemType Directory -Path $stubDir -Force | Out-Null
    $stubManifest = @'
@{
    RootModule        = 'Pester.psm1'
    ModuleVersion     = '__VERSION__'
    GUID              = '5d0c2f7e-3a1b-4c8e-9b6d-2f4a8e1c7b90'
    Author            = 'VirtuSphere-Test'
    Description       = 'Testdouble fuer run-pester.ps1, kein echtes Pester'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('New-PesterConfiguration', 'Invoke-Pester')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
'@
    $stubModule = @'
function New-PesterConfiguration {
    [pscustomobject]@{
        Run          = [pscustomobject]@{ Path = $null; PassThru = $false }
        Output       = [pscustomobject]@{ Verbosity = 'Normal' }
        Filter       = [pscustomobject]@{ ExcludeTag = @() }
        CodeCoverage = [pscustomobject]@{ Enabled = $false; Path = @(); OutputPath = $null; UseBreakpoints = $true }
        TestRegistry = [pscustomobject]@{ Enabled = $true }
    }
}

function New-StubError {
    param([string]$Message)
    return [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new($Message), 'StubFramework', [System.Management.Automation.ErrorCategory]::NotSpecified, $null)
}

function New-StubRun {
    param([string]$Result, [int]$Total, [int]$Passed, [int]$Failed, [int]$FailedContainers, [int]$FailedBlocks, [object[]]$Containers)
    return [pscustomobject]@{
        Result                = $Result
        TotalCount            = $Total
        PassedCount           = $Passed
        FailedCount           = $Failed
        SkippedCount          = 0
        FailedContainersCount = $FailedContainers
        FailedBlocksCount     = $FailedBlocks
        FailedContainers      = @()
        FailedBlocks          = @()
        Containers            = $Containers
        CodeCoverage          = $null
    }
}

# Ein nicht ausgefuehrter Test, wie Pester ihn in Skipped/Inconclusive/NotRun fuehrt.
function New-StubTest {
    param([string]$File, [string]$Name, [string]$Reason = '')
    $errors = @()
    if ($Reason -ne '') { $errors = @(New-StubError $Reason) }
    return [pscustomobject]@{ ExpandedPath = $Name; Block = [pscustomobject]@{ BlockContainer = [pscustomobject]@{ Item = $File } }; ErrorRecord = $errors }
}

function Add-StubUnexecuted {
    param($Run, [object[]]$Skipped = @(), [object[]]$Inconclusive = @(), [object[]]$NotRun = @())
    $Run.SkippedCount = $Skipped.Count
    $Run | Add-Member -NotePropertyName InconclusiveCount -NotePropertyValue $Inconclusive.Count
    $Run | Add-Member -NotePropertyName NotRunCount -NotePropertyValue $NotRun.Count
    $Run | Add-Member -NotePropertyName Skipped -NotePropertyValue $Skipped
    $Run | Add-Member -NotePropertyName Inconclusive -NotePropertyValue $Inconclusive
    $Run | Add-Member -NotePropertyName NotRun -NotePropertyValue $NotRun
    return $Run
}

function Invoke-Pester {
    param($Configuration)
    # Partitionsszenarien: das Ergebnis haengt an den Dateien des Auftrags.
    # alpha, beta und gamma treffen je einen anderen von vier Coverage-Befehlen.
    if ([string]$env:VS_STUB_SCENARIO -like 'partition-*') {
        # Ein Verzeichnis (Einzelprozess) steht wie bei Pester fuer seine Testdateien.
        $items = @($Configuration.Run.Path | ForEach-Object {
                if (Test-Path -LiteralPath ([string]$_) -PathType Container) {
                    Get-ChildItem -LiteralPath ([string]$_) -Filter '*.Tests.ps1' | Sort-Object Name | ForEach-Object { $_.Name }
                } else { Split-Path ([string]$_) -Leaf }
            })
        Write-Host ('stub ran ' + ($items -join ','))
        Write-Host ('stub testregistry=' + $Configuration.TestRegistry.Enabled)
        if (@('partition-crash', 'partition-red-and-crash') -contains $env:VS_STUB_SCENARIO -and $items -contains 'gamma.Tests.ps1') { [Environment]::Exit(9) }
        $containers = @(foreach ($item in $items) {
                $broken = (@('partition-container-fails', 'partition-red-and-crash') -contains $env:VS_STUB_SCENARIO -and $item -eq 'beta.Tests.ps1')
                $errors = @()
                if ($broken) { $errors = @(New-StubError 'Discovery broke in beta') }
                # Laufzeit je Datei aus VS_STUB_DURATIONS ('alpha=9;beta=1'), sonst keine.
                $seconds = $null
                foreach ($pair in @(([string]$env:VS_STUB_DURATIONS) -split ';')) {
                    if ($pair -match '^([a-z]+)=([0-9.]+)$' -and $item -eq ($Matches[1] + '.Tests.ps1')) { $seconds = [double]$Matches[2] }
                }
                [pscustomobject]@{ Item = $item; Result = $(if ($broken) { 'Failed' } else { 'Passed' }); ErrorRecord = $errors; Duration = $seconds }
            })
        $failedContainers = @($containers | Where-Object { $_.Result -eq 'Failed' }).Count
        $run = New-StubRun -Result $(if ($failedContainers -gt 0) { 'Failed' } else { 'Passed' }) -Total $items.Count -Passed ($items.Count - $failedContainers) `
            -Failed 0 -FailedContainers $failedContainers -FailedBlocks 0 -Containers $containers
        if ($Configuration.CodeCoverage.Enabled) {
            Write-Host ('stub coverage breakpoints=' + $Configuration.CodeCoverage.UseBreakpoints)
            Write-Host ('stub coverage paths=' + (@($Configuration.CodeCoverage.Path | ForEach-Object { Split-Path ([string]$_) -Leaf }) -join ','))
            $hitLines = @(foreach ($item in $items) { @{ 'alpha.Tests.ps1' = 1; 'beta.Tests.ps1' = 2; 'gamma.Tests.ps1' = 3 }[$item] })
            $commands = @(1..4 | ForEach-Object { [pscustomobject]@{ File = 'C:\fake\Common.ps1'; StartLine = $_; StartColumn = 1; EndLine = $_; EndColumn = 9 } })
            $hit = @($commands | Where-Object { $hitLines -contains $_.StartLine })
            $run.CodeCoverage = [pscustomobject]@{
                CoveragePercent  = ($hit.Count / 4) * 100
                CommandsExecuted = $hit
                CommandsMissed   = @($commands | Where-Object { $hitLines -notcontains $_.StartLine })
            }
            # Eine Bibliothek, die kein Test laedt: der Gesamtwert haelt trotzdem (60 %).
            if ($env:VS_STUB_SCENARIO -eq 'partition-untouched') {
                $run.CodeCoverage.CommandsMissed += [pscustomobject]@{ File = 'C:\fake\VirtuSphere-Leer.ps1'; StartLine = 1; StartColumn = 1; EndLine = 1; EndColumn = 9 }
                $run.CodeCoverage.CoveragePercent = ($hit.Count / 5) * 100
            }
            # Direkt laufende Skripte (AW3): je zwei Befehle; alpha trifft den ersten,
            # in 'partition-scripts-cold' trifft keiner einen.
            if ([string]$env:VS_STUB_SCENARIO -like 'partition-scripts*') {
                foreach ($path in @($Configuration.CodeCoverage.Path | Where-Object { (Split-Path ([string]$_) -Leaf) -notlike 'VirtuSphere-*.ps1' })) {
                    $first = [pscustomobject]@{ File = [string]$path; StartLine = 1; StartColumn = 1; EndLine = 1; EndColumn = 9 }
                    $second = [pscustomobject]@{ File = [string]$path; StartLine = 2; StartColumn = 1; EndLine = 2; EndColumn = 9 }
                    if ($env:VS_STUB_SCENARIO -eq 'partition-scripts' -and $items -contains 'alpha.Tests.ps1') {
                        $run.CodeCoverage.CommandsExecuted = @($run.CodeCoverage.CommandsExecuted) + $first
                    } else {
                        $run.CodeCoverage.CommandsMissed = @($run.CodeCoverage.CommandsMissed) + $first
                    }
                    $run.CodeCoverage.CommandsMissed = @($run.CodeCoverage.CommandsMissed) + $second
                }
            }
        }
        if ($env:VS_STUB_SCENARIO -eq 'partition-skips') {
            $run = Add-StubUnexecuted $run -Skipped @(foreach ($item in $items) { New-StubTest $item ('Block.skips in ' + $item) 'is skipped, because no NTFS' })
        }
        if ($env:VS_STUB_SCENARIO -eq 'partition-inconclusive' -and $items -contains 'beta.Tests.ps1') {
            $run = Add-StubUnexecuted $run -Inconclusive @(New-StubTest 'beta.Tests.ps1' 'Block.undecided' 'is inconclusive, because no sh')
        }
        return $run
    }
    switch ([string]$env:VS_STUB_SCENARIO) {
        'healthy' {
            return New-StubRun -Result 'Passed' -Total 3 -Passed 3 -Failed 0 -FailedContainers 0 -FailedBlocks 0 -Containers @(
                [pscustomobject]@{ Item = 'healthy.Tests.ps1'; Result = 'Passed'; ErrorRecord = @() }
            )
        }
        'failed-containers' {
            return New-StubRun -Result 'Failed' -Total 874 -Passed 0 -Failed 0 -FailedContainers 2 -FailedBlocks 0 -Containers @(
                [pscustomobject]@{ Item = 'a.Tests.ps1'; Result = 'Failed'; ErrorRecord = @(New-StubError 'Framework failed: TestRegistry HKCU') },
                [pscustomobject]@{ Item = 'b.Tests.ps1'; Result = 'Failed'; ErrorRecord = @(New-StubError 'Parse error line 1') }
            )
        }
        'failed-blocks' {
            return New-StubRun -Result 'Failed' -Total 10 -Passed 9 -Failed 0 -FailedContainers 0 -FailedBlocks 1 -Containers @(
                [pscustomobject]@{ Item = 'blocks.Tests.ps1'; Result = 'Passed'; ErrorRecord = @() }
            )
        }
        'no-result' { return }
        'zero-tests' {
            return New-StubRun -Result 'Passed' -Total 0 -Passed 0 -Failed 0 -FailedContainers 0 -FailedBlocks 0 -Containers @(
                [pscustomobject]@{ Item = 'empty.Tests.ps1'; Result = 'Passed'; ErrorRecord = @() }
            )
        }
        'skipped' {
            return Add-StubUnexecuted (New-StubRun -Result 'Passed' -Total 5 -Passed 3 -Failed 0 -FailedContainers 0 -FailedBlocks 0 -Containers @(
                    [pscustomobject]@{ Item = 'some.Tests.ps1'; Result = 'Passed'; ErrorRecord = @() })) -Skipped @(
                (New-StubTest 'C:\repo\some.Tests.ps1' 'Block.first' 'is skipped, because no NTFS'), (New-StubTest 'C:\repo\some.Tests.ps1' 'Block.second'))
        }
        'all-skipped' {
            return Add-StubUnexecuted (New-StubRun -Result 'Passed' -Total 1 -Passed 0 -Failed 0 -FailedContainers 0 -FailedBlocks 0 -Containers @(
                    [pscustomobject]@{ Item = 'some.Tests.ps1'; Result = 'Passed'; ErrorRecord = @() })) -Skipped @(New-StubTest 'some.Tests.ps1' 'Block.only')
        }
        'inconclusive' {
            return Add-StubUnexecuted (New-StubRun -Result 'Passed' -Total 2 -Passed 1 -Failed 0 -FailedContainers 0 -FailedBlocks 0 -Containers @(
                    [pscustomobject]@{ Item = 'some.Tests.ps1'; Result = 'Passed'; ErrorRecord = @() })) -Inconclusive @(New-StubTest 'some.Tests.ps1' 'Block.undecided' 'is inconclusive, because no sh')
        }
        'not-run' {
            return Add-StubUnexecuted (New-StubRun -Result 'Passed' -Total 2 -Passed 1 -Failed 0 -FailedContainers 0 -FailedBlocks 0 -Containers @(
                    [pscustomobject]@{ Item = 'some.Tests.ps1'; Result = 'Passed'; ErrorRecord = @() })) -NotRun @(New-StubTest 'some.Tests.ps1' 'Block.untouched')
        }
        'failed-and-inconclusive' {
            return Add-StubUnexecuted (New-StubRun -Result 'Failed' -Total 2 -Passed 0 -Failed 1 -FailedContainers 0 -FailedBlocks 0 -Containers @(
                    [pscustomobject]@{ Item = 'some.Tests.ps1'; Result = 'Failed'; ErrorRecord = @() })) -Inconclusive @(New-StubTest 'some.Tests.ps1' 'Block.undecided')
        }
        default { throw ('unbekanntes Stub-Szenario: {0}' -f $env:VS_STUB_SCENARIO) }
    }
}
'@
    [System.IO.File]::WriteAllText((Join-Path $stubDir 'Pester.psd1'), $stubManifest.Replace('__VERSION__', $script:PesterVersion), $script:Utf8)
    [System.IO.File]::WriteAllText((Join-Path $stubDir 'Pester.psm1'), $stubModule, $script:Utf8)

    # Testdouble fuer PSScriptAnalyzer: VS_STUB_ANALYZER entscheidet je Lauf.
    $analyzerDir = Join-Path $script:StubRoot 'PSScriptAnalyzer'
    New-Item -ItemType Directory -Path $analyzerDir -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $analyzerDir 'PSScriptAnalyzer.psm1'), @'
function Invoke-ScriptAnalyzer {
    param($Path, [switch]$Recurse, $Settings)
    $tooling = ([string]$Settings -like '*Tooling*')
    $mode = [string]$env:VS_STUB_ANALYZER
    if ($mode -eq 'throws' -and -not $tooling) { throw 'stub analyzer broke' }
    if ($mode -eq 'throws-then-finds' -and -not $tooling) { throw 'stub analyzer broke' }
    if ($mode -eq 'tooling-throws' -and $tooling) { throw 'stub analyzer broke' }
    if (($mode -eq 'finds' -and -not $tooling) -or ($mode -eq 'throws-then-finds' -and $tooling)) {
        [pscustomobject]@{ Severity = 'Warning'; ScriptName = 'x.ps1'; ScriptPath = 'x.ps1'; Line = 1; Message = 'stub finding'; RuleName = 'StubRule' }
    }
}
'@, $script:Utf8)
    [System.IO.File]::WriteAllText((Join-Path $analyzerDir 'PSScriptAnalyzer.psd1'),
        "@{ RootModule = 'PSScriptAnalyzer.psm1'; ModuleVersion = '99.0.0'; GUID = '8a5f0a51-6f0e-4a2b-9a47-4f3f6f2f4b11'; FunctionsToExport = @('Invoke-ScriptAnalyzer') }", $script:Utf8)

    # Gefaelschtes Repo: Kopie des echten Runners, Lockdatei nur mit Pester-Version
    # (optional mit Coverage-Floor), ein Dummy-Test und ein leeres Powershell-MECM.
    function New-FakeRepo {
        param([string]$Root, [bool]$WithCoverageFloor, [string[]]$ExtraTests = @())
        $scriptsDir = Join-Path $Root 'scripts'
        New-Item -ItemType Directory -Path $scriptsDir -Force | Out-Null
        Copy-Item -LiteralPath $script:RealRunner -Destination (Join-Path $scriptsDir 'run-pester.ps1') -Force
        $checkLib = Join-Path (Join-Path $scriptsDir 'lib') 'check'
        New-Item -ItemType Directory -Path $checkLib -Force | Out-Null
        foreach ($module in @('child-streams.ps1', 'runtime.ps1')) {
            Copy-Item -LiteralPath (Join-Path (Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib') 'check') $module) -Destination $checkLib -Force
        }
        $lock = '{ "version": 1, "powershellModules": { "Pester": "' + $script:PesterVersion + '" }'
        if ($WithCoverageFloor) { $lock += ', "pesterCoverageFloorPercent": 55' }
        $lock += ' }'
        [System.IO.File]::WriteAllText((Join-Path $scriptsDir 'tool-lock.json'), $lock, $script:Utf8)
        $testsDir = Join-Path (Join-Path $Root 'tests') 'powershell'
        New-Item -ItemType Directory -Path $testsDir -Force | Out-Null
        $dummy = @'
Describe 'Dummy' { It 'laeuft' { $true | Should -BeTrue } }
'@
        if ($ExtraTests.Count -gt 0) {
            # Partitionsfaelle: gleich grosse Dateien, je eine je Teil.
            foreach ($name in $ExtraTests) { [System.IO.File]::WriteAllText((Join-Path $testsDir ($name + '.Tests.ps1')), $dummy, $script:Utf8) }
        } else {
            [System.IO.File]::WriteAllText((Join-Path $testsDir 'Dummy.Tests.ps1'), $dummy, $script:Utf8)
        }
        # Zwei Bibliotheken auf zwei Ebenen, ein direkt laufendes Skript und eine Datei, die keines ist.
        $mecmDir = Join-Path (Join-Path $Root 'Powershell-MECM') 'mecm'
        New-Item -ItemType Directory -Path $mecmDir -Force | Out-Null
        foreach ($path in @((Join-Path $mecmDir 'VirtuSphere-Deep.ps1'), (Join-Path (Split-Path $mecmDir -Parent) 'VirtuSphere-Top.ps1'), (Join-Path $mecmDir 'mecm_loop.ps1'), (Join-Path $mecmDir 'VirtuSphere-Note.md'))) {
            [System.IO.File]::WriteAllText($path, "Write-Output 1`n", $script:Utf8)
        }
    }

    $script:PlainRoot = Join-Path $TestDrive 'plain'
    $script:FloorRoot = Join-Path $TestDrive 'floor'
    $script:PartitionRoot = Join-Path $TestDrive 'partition'
    New-FakeRepo -Root $script:PlainRoot -WithCoverageFloor $false
    New-FakeRepo -Root $script:FloorRoot -WithCoverageFloor $true
    New-FakeRepo -Root $script:PartitionRoot -WithCoverageFloor $true -ExtraTests @('alpha', 'beta', 'gamma')
    # Wie PartitionRoot, nur benutzt gamma das TestRegistry-Laufwerk. Der Name
    # ist zusammengesetzt, damit diese Datei selbst es nicht benutzt.
    $script:RegistryRoot = Join-Path $TestDrive 'registry'
    New-FakeRepo -Root $script:RegistryRoot -WithCoverageFloor $true -ExtraTests @('alpha', 'beta', 'gamma')
    $registryDrive = 'TestRegistry' + ':\'
    [System.IO.File]::WriteAllText((Join-Path (Join-Path (Join-Path $script:RegistryRoot 'tests') 'powershell') 'gamma.Tests.ps1'),
        ("Describe 'Dummy' { It 'laeuft' { Test-Path '" + $registryDrive + "' | Should -BeTrue } }`n"), $script:Utf8)
    # Teilung nach Laufzeit (QL3 A1): vier gleich grosse Dateien, also teilt die
    # Groesse anders als die gemessene Laufzeit.
    $script:DurationRoot = Join-Path $TestDrive 'duration'
    New-FakeRepo -Root $script:DurationRoot -WithCoverageFloor $true -ExtraTests @('alpha', 'beta', 'gamma', 'delta')

    # Der Laufzeitspeicher eines Fake-Repos: Temp-Pfad mit dem Schluessel je
    # Checkout aus runtime.ps1, wie ihn der Runner ableitet.
    . (Join-Path (Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib') 'check') 'runtime.ps1')
    function Get-FakeDurationStore {
        param([string]$Root)
        return (Join-Path ([System.IO.Path]::GetTempPath()) ('virtusphere-pester-durations-' + (Get-CheckoutCacheKey $Root) + '.json'))
    }
    $script:FakeRoots = @($script:PlainRoot, $script:FloorRoot, $script:PartitionRoot, $script:RegistryRoot, $script:DurationRoot)
    foreach ($root in $script:FakeRoots) { Remove-Item -LiteralPath (Get-FakeDurationStore $root) -Force -ErrorAction SilentlyContinue }

    # Startet den Runner als Kindprozess. Das Testdouble steht nur in der Umgebung
    # dieses Kindes vorn im Modulpfad; die Umgebung der Suite bleibt unberuehrt.
    function Invoke-StubRunner {
        param([string]$Root, [string]$Scenario, [string]$ExtraArguments = '', [string]$Durations = '', [string]$Analyzer = '')
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:EngineExe
        $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path (Join-Path $Root 'scripts') 'run-pester.ps1') + '" ' + $(if ($Analyzer -eq '') { '-SkipAnalyzer ' } else { '' }) + $ExtraArguments
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $psi.EnvironmentVariables['PSModulePath'] = $script:StubRoot + [System.IO.Path]::PathSeparator + $env:PSModulePath
        $psi.EnvironmentVariables['VS_STUB_SCENARIO'] = $Scenario
        $psi.EnvironmentVariables['VS_STUB_DURATIONS'] = $Durations
        $psi.EnvironmentVariables['VS_STUB_ANALYZER'] = $Analyzer
        $process = [System.Diagnostics.Process]::Start($psi)
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrText = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        $exitCode = $process.ExitCode
        $process.Dispose()
        return @{ ExitCode = $exitCode; Output = ([string]$stdoutTask.Result + "`n" + $stderrText) }
    }
}

Describe 'run-pester.ps1 classifies the blocking Pester run' {
    It 'excludes no test from the blocking run (AU6)' {
        # Bis AU6 lief ein Register ueber ExcludeTag am Gate vorbei: 35 gruene
        # Regressionstests, deren Rot nichts bewirkte.
        $runner = [System.IO.File]::ReadAllText($script:RealRunner)
        $runner | Should -Not -Match 'ExcludeTag|ExcludePath|Filter\.(Tag|FullName)'
        @([regex]::Matches($runner, 'Invoke-Pester -Configuration')).Count | Should -Be 2 -Because 'Einzelprozess und Teil, kein Lauf daneben'
    }

    It 'passes a healthy run and prints the real test count' {
        $result = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'healthy'
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'pass Pester'
        $result.Output | Should -Match '3 Test\(s\) gruen'
    }

    It 'fails a run whose containers failed although FailedCount is 0' {
        $result = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'failed-containers'
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Not -Match 'pass Pester'
        $result.Output | Should -Match 'Container gescheitert: a\.Tests\.ps1: Framework failed: TestRegistry HKCU'
        $result.Output | Should -Match 'Container gescheitert: b\.Tests\.ps1: Parse error line 1'
        $result.Output | Should -Match '\] fail Pester'
    }

    It 'fails a run whose setup or teardown block failed' {
        $result = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'failed-blocks'
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Not -Match 'pass Pester'
        $result.Output | Should -Match '1 Setup/Teardown-Bloecke gescheitert'
    }

    It 'reports a missing Pester result object as infrastructure error' {
        $result = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'no-result'
        $result.ExitCode | Should -Be 3
        $result.Output | Should -Match 'infrastructure_error .*Invoke-Pester lieferte kein Ergebnisobjekt'
        $result.Output | Should -Not -Match 'pass Pester'
    }

    It 'treats an empty discovery as infrastructure error and not as green' {
        $result = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'zero-tests'
        $result.ExitCode | Should -Be 3
        $result.Output | Should -Match 'infrastructure_error .*0 Tests entdeckt'
        $result.Output | Should -Not -Match 'pass Pester'
    }

    # AU9 (W-08): kein fehlendes Urteil verdeckt einen Befund.
    It 'keeps an analyzer finding red when the Pester unit ends without a verdict' {
        foreach ($scenario in @('no-result', 'zero-tests')) {
            $result = Invoke-StubRunner -Root $script:PlainRoot -Scenario $scenario -Analyzer 'finds'
            $result.ExitCode | Should -Be 1 -Because $scenario
            $result.Output | Should -Match '\[1/3\] fail PSScriptAnalyzer \(Powershell-MECM\): 1 Befund'
            $result.Output | Should -Match '\[3/3\] infrastructure_error Pester \(tests\\powershell\): '
        }
        # Derselbe Analyzer ohne Befund: die Einheit ohne Urteil bleibt Infrastruktur.
        (Invoke-StubRunner -Root $script:PlainRoot -Scenario 'no-result' -Analyzer 'clean').ExitCode | Should -Be 3
    }

    It 'keeps an analyzer finding red when the pinned Pester is missing' {
        $lockPath = Join-Path (Join-Path $script:PlainRoot 'scripts') 'tool-lock.json'
        $original = [System.IO.File]::ReadAllText($lockPath)
        try {
            [System.IO.File]::WriteAllText($lockPath, $original.Replace($script:PesterVersion, '99.9.9'), $script:Utf8)
            $red = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'healthy' -Analyzer 'finds'
            $missing = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'healthy' -Analyzer 'clean'
        } finally {
            [System.IO.File]::WriteAllText($lockPath, $original, $script:Utf8)
        }
        $red.ExitCode | Should -Be 1
        $missing.ExitCode | Should -Be 3
        $missing.Output | Should -Match '\[3/3\] infrastructure_error Pester \(tests\\powershell\): Modul Pester 99\.9\.9 fehlt'
    }

    It 'runs the later units after an analyzer unit without a verdict' {
        $green = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'healthy' -Analyzer 'throws'
        $green.ExitCode | Should -Be 3
        $green.Output | Should -Match '\[1/3\] infrastructure_error PSScriptAnalyzer \(Powershell-MECM\): stub analyzer broke'
        $green.Output | Should -Match '\[2/3\] pass PSScriptAnalyzer'
        $green.Output | Should -Match '\[3/3\] pass Pester'
        $green.Output | Should -Not -Match 'PowerShell-Pruefungen gruen'
        $red = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'failed-blocks' -Analyzer 'throws'
        $red.ExitCode | Should -Be 1
        $red.Output | Should -Match '\[3/3\] fail Pester'
        (Invoke-StubRunner -Root $script:PlainRoot -Scenario 'healthy' -Analyzer 'throws-then-finds').ExitCode | Should -Be 1
        # The second analyzer unit behaves the same.
        $tooling = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'healthy' -Analyzer 'tooling-throws'
        $tooling.ExitCode | Should -Be 3
        $tooling.Output | Should -Match '\[2/3\] infrastructure_error PSScriptAnalyzer \(scripts, tests.powershell\): stub analyzer broke'
        $tooling.Output | Should -Match '\[3/3\] pass Pester'
        (Invoke-StubRunner -Root $script:PlainRoot -Scenario 'failed-blocks' -Analyzer 'tooling-throws').ExitCode | Should -Be 1
        (Invoke-StubRunner -Root $script:PlainRoot -Scenario 'healthy' -Analyzer 'clean').ExitCode | Should -Be 0
    }

    # AU9 (T-12): was nicht lief, steht je Umgebung in der Ausgabe.
    It 'names every skipped test and the environment, and stays green' {
        $result = Invoke-StubRunner -Root $script:PlainRoot -Scenario 'skipped'
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'uebersprungen: some\.Tests\.ps1: Block\.first \(is skipped, because no NTFS\)'
        $result.Output | Should -Match 'uebersprungen: some\.Tests\.ps1: Block\.second'
        $system = if ($env:OS -eq 'Windows_NT') { 'Windows' } else { 'Linux' }
        $result.Output | Should -Match ('    Pester-Umgebung ' + $system + ', PowerShell ' + $PSVersionTable.PSVersion.Major + '\.\d+[^:]*: 3 gruen, 2 uebersprungen, 0 unentschieden, 0 nicht gelaufen')
        if ($system -eq 'Windows') { $result.Output | Should -Match 'Pester-Umgebung Windows, PowerShell \d\.\d+, (nicht )?erhoeht:' }
    }

    It 'treats undecided, untouched and only skipped tests as no verdict' {
        foreach ($case in @(
                @{ Scenario = 'inconclusive'; Line = 'unentschieden: some\.Tests\.ps1: Block\.undecided \(is inconclusive, because no sh\)'; Reason = '1 Test\(s\) unentschieden, 0 nicht gelaufen' },
                @{ Scenario = 'not-run'; Line = 'nicht gelaufen: some\.Tests\.ps1: Block\.untouched'; Reason = '0 Test\(s\) unentschieden, 1 nicht gelaufen' },
                @{ Scenario = 'all-skipped'; Line = 'uebersprungen: some\.Tests\.ps1: Block\.only'; Reason = 'kein Test gelaufen, 1 uebersprungen' })) {
            $result = Invoke-StubRunner -Root $script:PlainRoot -Scenario $case.Scenario
            $result.ExitCode | Should -Be 3 -Because $case.Scenario
            $result.Output | Should -Match $case.Line
            $result.Output | Should -Match ('infrastructure_error Pester \(tests\\powershell\): ' + $case.Reason)
            $result.Output | Should -Not -Match '\] pass Pester'
        }
        (Invoke-StubRunner -Root $script:PlainRoot -Scenario 'failed-and-inconclusive').ExitCode | Should -Be 1
    }

    It 'fails a configured coverage floor when the run carries no coverage result' {
        $result = Invoke-StubRunner -Root $script:FloorRoot -Scenario 'healthy'
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'Coverage-Ergebnis fehlt'
        $result.Output | Should -Not -Match 'pass Pester'
    }
}

Describe 'run-pester.ps1 partitions the Pester suite into child processes' {
    It 'streams every part, unites the counts and the coverage like one process' {
        $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-healthy'
        $result.ExitCode | Should -Be 0
        foreach ($k in 1..3) {
            $result.Output | Should -Match ('\[{0}/3\] RUN  Pester-Teil {0}/3 \(1 Dateien\)' -f $k)
            $result.Output | Should -Match ('\[Teil {0}/3\] stub ran (alpha|beta|gamma)\.Tests\.ps1' -f $k)
            $result.Output | Should -Match ('\[{0}/3\] pass Pester-Teil {0}/3: 1 Test\(s\), 0 rot \(\d+\.\ds\)' -f $k)
            # Coverage ueber den Profiler-Tracer, in jedem Teil.
            $result.Output | Should -Match ('\[Teil {0}/3\] stub coverage breakpoints=False' -f $k)
        }
        # Jeder Teil allein deckt 25 % ab; vereinigt sind es drei von vier Befehlen.
        $result.Output | Should -Match 'Coverage 75% \(Floor 55%\)'
        $result.Output | Should -Match 'pass Pester \(tests\\powershell\): 3 Test\(s\) gruen'

        $single = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-healthy' -ExtraArguments '-Partitions 1'
        $single.ExitCode | Should -Be 0
        $single.Output | Should -Not -Match 'Pester-Teil'
        $single.Output | Should -Match 'stub coverage breakpoints=False'
        $single.Output | Should -Match 'Coverage 75% \(Floor 55%\)'
        # Keine Datei benutzt das TestRegistry-Laufwerk, also kein Pester-Schluessel unter HKCU.
        $result.Output | Should -Not -Match 'stub testregistry=True'
        $single.Output | Should -Match 'stub testregistry=False'
    }

    It 'enables TestRegistry only for the part whose file uses it' {
        $result = Invoke-StubRunner -Root $script:RegistryRoot -Scenario 'partition-healthy'
        $result.ExitCode | Should -Be 0
        $lines = @($result.Output -split "`r?`n")
        $gammaPart = @($lines | Where-Object { $_ -match '^\[Teil (\d)/3\] stub ran gamma\.Tests\.ps1' } | ForEach-Object { $Matches[1] })
        $gammaPart.Count | Should -Be 1
        foreach ($k in 1..3) {
            $expected = if ([string]$k -eq $gammaPart[0]) { 'True' } else { 'False' }
            $result.Output | Should -Match ('\[Teil {0}/3\] stub testregistry={1}' -f $k, $expected)
        }
        $single = Invoke-StubRunner -Root $script:RegistryRoot -Scenario 'partition-healthy' -ExtraArguments '-Partitions 1'
        $single.Output | Should -Match 'stub testregistry=True'
    }

    It 'measures every library and every directly run script, derived from the tree, in every part and in the single process (AU6, AW3)' {
        foreach ($arguments in @('', '-Partitions 1')) {
            $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-healthy' -ExtraArguments $arguments
            $result.ExitCode | Should -Be 0
            $paths = @([regex]::Matches($result.Output, 'stub coverage paths=([^\r\n]*)') | ForEach-Object { $_.Groups[1].Value })
            $paths.Count | Should -Be $(if ($arguments) { 1 } else { 3 })
            # Erst die Bibliotheken, dann die Skripte; die .md-Datei ist keines.
            $paths | Select-Object -Unique | Should -Be 'VirtuSphere-Deep.ps1,VirtuSphere-Top.ps1,mecm_loop.ps1'
        }
    }

    It 'judges the directly run scripts against their own floor and the libraries against theirs (AW3)' {
        $lockPath = Join-Path (Join-Path $script:PartitionRoot 'scripts') 'tool-lock.json'
        $original = [System.IO.File]::ReadAllText($lockPath)
        try {
            $open = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-scripts'
            [System.IO.File]::WriteAllText($lockPath, $original.Replace('"pesterCoverageFloorPercent": 55', '"pesterCoverageFloorPercent": 55, "pesterScriptCoverageFloorPercent": 50'), $script:Utf8)
            $held = @('', '-Partitions 1' | ForEach-Object { Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-scripts' -ExtraArguments $_ })
            [System.IO.File]::WriteAllText($lockPath, $original.Replace('"pesterCoverageFloorPercent": 55', '"pesterCoverageFloorPercent": 55, "pesterScriptCoverageFloorPercent": 51'), $script:Utf8)
            $broken = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-scripts'
        } finally {
            [System.IO.File]::WriteAllText($lockPath, $original, $script:Utf8)
        }
        $open.ExitCode | Should -Be 0
        $open.Output | Should -Match 'Coverage Skripte 50% \(ohne Floor\)'
        foreach ($result in $held) {
            $result.ExitCode | Should -Be 0
            # Die Skripte zaehlen nicht in den Bibliothekswert: der bleibt drei von vier.
            $result.Output | Should -Match 'Coverage vereinigt: 3 von 4 Befehlen'
            $result.Output | Should -Match 'Coverage 75% \(Floor 55%\)'
            $result.Output | Should -Match 'Coverage je Datei: mecm[\\/]mecm_loop\.ps1: 1 von 2 Befehlen'
            $result.Output | Should -Match 'Coverage Skripte vereinigt: 1 von 2 Befehlen'
            $result.Output | Should -Match 'Coverage Skripte 50% \(Floor 50%\)'
        }
        if (Test-Path 'HKCU:\') {
            $broken.ExitCode | Should -Be 1
            $broken.Output | Should -Match 'Coverage-Ratchet verletzt: 50% < Floor 51% \(direkt laufende Skripte'
            $broken.Output | Should -Not -Match 'pass Pester \('
        } else {
            $broken.ExitCode | Should -Be 0
            $broken.Output | Should -Match 'Coverage Skripte 50% unter Floor 51% - nur informativ'
        }
    }

    It 'names a directly run script that no test executes, and the group floor judges it (AW3)' {
        $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-scripts-cold'
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'Coverage Hinweis: Skript mecm_loop\.ps1 fuehrt kein Test aus'
        $result.Output | Should -Match 'Coverage Skripte 0% \(ohne Floor\)'
        $result.Output | Should -Not -Match 'Coverage fehlt: mecm_loop'
    }

    It 'reports a tree without directly run scripts as infrastructure error when their floor is set (AW3)' {
        $lockPath = Join-Path (Join-Path $script:PartitionRoot 'scripts') 'tool-lock.json'
        $loop = Join-Path (Join-Path (Join-Path $script:PartitionRoot 'Powershell-MECM') 'mecm') 'mecm_loop.ps1'
        $original = [System.IO.File]::ReadAllText($lockPath)
        Move-Item -LiteralPath $loop -Destination ($loop + '.weg')
        try {
            [System.IO.File]::WriteAllText($lockPath, $original.Replace('"pesterCoverageFloorPercent": 55', '"pesterCoverageFloorPercent": 55, "pesterScriptCoverageFloorPercent": 50'), $script:Utf8)
            $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-healthy'
        } finally {
            [System.IO.File]::WriteAllText($lockPath, $original, $script:Utf8)
            Move-Item -LiteralPath ($loop + '.weg') -Destination $loop
        }
        $result.ExitCode | Should -Be 3
        $result.Output | Should -Match 'infrastructure_error .*kein direkt laufendes Skript fuer die Coverage gefunden'
    }

    It 'prints the measured commands per file and in total (AU6)' {
        foreach ($arguments in @('', '-Partitions 1')) {
            $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-healthy' -ExtraArguments $arguments
            $result.Output | Should -Match 'Coverage je Datei: .*Common\.ps1: 3 von 4 Befehlen'
            $result.Output | Should -Match 'Coverage vereinigt: 3 von 4 Befehlen'
        }
    }

    It 'fails a run whose coverage is below the floor where the registry provider exists, and only there' {
        # Drei von vier Befehlen sind 75 %: 75 haelt, 76 reisst. Ohne
        # Registry-Provider (pwsh unter Linux) bleibt der Riss eine Anzeige.
        $lockPath = Join-Path (Join-Path $script:PartitionRoot 'scripts') 'tool-lock.json'
        $original = [System.IO.File]::ReadAllText($lockPath)
        try {
            [System.IO.File]::WriteAllText($lockPath, $original.Replace('"pesterCoverageFloorPercent": 55', '"pesterCoverageFloorPercent": 75'), $script:Utf8)
            $held = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-healthy'
            $held.ExitCode | Should -Be 0
            $held.Output | Should -Match 'Coverage 75% \(Floor 75%\)'

            [System.IO.File]::WriteAllText($lockPath, $original.Replace('"pesterCoverageFloorPercent": 55', '"pesterCoverageFloorPercent": 76'), $script:Utf8)
            $broken = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-healthy'
        } finally {
            [System.IO.File]::WriteAllText($lockPath, $original, $script:Utf8)
        }
        if (Test-Path 'HKCU:\') {
            $broken.ExitCode | Should -Be 1
            $broken.Output | Should -Match 'Coverage-Ratchet verletzt: 75% < Floor 76%'
            $broken.Output | Should -Not -Match 'pass Pester \('
        } else {
            $broken.ExitCode | Should -Be 0
            $broken.Output | Should -Match 'Coverage 75% unter Floor 76% - nur informativ'
        }
    }

    It 'fails a run that never loads one library although the total holds the floor (AU6)' {
        foreach ($arguments in @('', '-Partitions 1')) {
            $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-untouched' -ExtraArguments $arguments
            $result.Output | Should -Match 'Coverage 60% \(Floor 55%\)'
            $result.Output | Should -Match 'Coverage fehlt: VirtuSphere-Leer\.ps1 wird von keinem Test geladen'
            $result.ExitCode | Should -Be $(if (Test-Path 'HKCU:\') { 1 } else { 0 })
        }
    }

    It 'reports a tree without libraries as infrastructure error when a floor is set (AU6)' {
        $hidden = Join-Path $script:PartitionRoot 'Powershell-MECM-weg'
        $tree = Join-Path $script:PartitionRoot 'Powershell-MECM'
        Move-Item -LiteralPath $tree -Destination $hidden
        New-Item -ItemType Directory -Path $tree | Out-Null
        try {
            $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-healthy'
        } finally {
            Remove-Item -LiteralPath $tree -Recurse -Force
            Move-Item -LiteralPath $hidden -Destination $tree
        }
        $result.ExitCode | Should -Be 3
        $result.Output | Should -Match 'infrastructure_error .*keine Bibliothek fuer die Coverage gefunden'
    }

    It 'fails the run when a container of one part failed and names it' {
        $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-container-fails'
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'fail Pester-Teil \d/3'
        $result.Output | Should -Match 'Container gescheitert: beta\.Tests\.ps1: Discovery broke in beta'
        $result.Output | Should -Match '\] fail Pester \(tests\\powershell\): 0 Test\(s\) rot, 1 Container gescheitert'
        $result.Output | Should -Not -Match 'pass Pester \('
    }

    It 'keeps a red part red when another part ends without a result (AU9)' {
        $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-red-and-crash'
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'fail Pester-Teil \d/3'
        $result.Output | Should -Match 'infrastructure_error Pester \(tests\\powershell\): Pester-Teil\(e\) \d ohne Ergebnis'
    }

    It 'unites what the parts did not run (AU9)' {
        $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-skips'
        $result.ExitCode | Should -Be 0
        foreach ($name in @('alpha', 'beta', 'gamma')) {
            $result.Output | Should -Match ('(?m)^    uebersprungen: ' + $name + '\.Tests\.ps1: Block\.skips in ' + $name + '\.Tests\.ps1 \(is skipped, because no NTFS\)')
        }
        $result.Output | Should -Match 'Pester-Umgebung [^:]+: 3 gruen, 3 uebersprungen, 0 unentschieden, 0 nicht gelaufen'
        $undecided = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-inconclusive'
        $undecided.ExitCode | Should -Be 3
        $undecided.Output | Should -Match 'unentschieden: beta\.Tests\.ps1: Block\.undecided'
    }

    It 'reports a part that ends without a result as infrastructure error, never as green' {
        $result = Invoke-StubRunner -Root $script:PartitionRoot -Scenario 'partition-crash'
        $result.ExitCode | Should -Be 3
        $result.Output | Should -Match 'infrastructure_error Pester-Teil \d/3: kein Ergebnis \(Exit 9'
        $result.Output | Should -Match 'infrastructure_error Pester \(tests\\powershell\): Pester-Teil\(e\) \d ohne Ergebnis'
        $result.Output | Should -Not -Match 'pass Pester \('
    }
}

Describe 'run-pester.ps1 splits the parts by measured duration (QL3 A1)' {
    BeforeEach {
        $script:DurationStore = Get-FakeDurationStore $script:DurationRoot
        Remove-Item -LiteralPath $script:DurationStore -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path (Join-Path (Join-Path $script:DurationRoot 'tests') 'powershell') 'epsilon.Tests.ps1') -Force -ErrorAction SilentlyContinue
    }

    It 'splits by size without measurements, stores the green durations, then splits by them' {
        $first = Invoke-StubRunner -Root $script:DurationRoot -Scenario 'partition-healthy' -ExtraArguments '-Partitions 2' -Durations 'alpha=9;beta=1;gamma=1;delta=1'
        $first.ExitCode | Should -Be 0
        $first.Output | Should -Match 'Teilung nach Dateigroesse: keine Laufzeiten dieses Checkouts'
        # Gleich grosse Dateien: nach Pfad abwechselnd, alpha und delta in Teil 1.
        $first.Output | Should -Match '\[Teil 1/2\] stub ran alpha\.Tests\.ps1,delta\.Tests\.ps1'
        $first.Output | Should -Match '\[Teil 2/2\] stub ran beta\.Tests\.ps1,gamma\.Tests\.ps1'
        $stored = (Get-Content -Raw -LiteralPath $script:DurationStore | ConvertFrom-Json).files
        $stored.'alpha.Tests.ps1' | Should -Be 9
        $stored.'beta.Tests.ps1' | Should -Be 1
        @($stored.PSObject.Properties).Count | Should -Be 4

        $second = Invoke-StubRunner -Root $script:DurationRoot -Scenario 'partition-healthy' -ExtraArguments '-Partitions 2'
        $second.ExitCode | Should -Be 0
        $second.Output | Should -Match 'Teilung nach gemessener Laufzeit: 4 von 4 Dateien gemessen, erwartet 9s/3s'
        $second.Output | Should -Match '\[Teil 1/2\] stub ran alpha\.Tests\.ps1(\r?\n|$)'
        $second.Output | Should -Match '\[Teil 2/2\] stub ran beta\.Tests\.ps1,delta\.Tests\.ps1,gamma\.Tests\.ps1'
        # Coverage und Zaehler haengen nie an der Teilung.
        $second.Output | Should -Match 'Coverage 75% \(Floor 55%\)'
        $second.Output | Should -Match 'pass Pester \(tests\\powershell\): 4 Test\(s\) gruen'
        # Ohne Messwerte dieses Laufs bleiben die alten stehen.
        (Get-Content -Raw -LiteralPath $script:DurationStore | ConvertFrom-Json).files.'alpha.Tests.ps1' | Should -Be 9
    }

    It 'weighs a file without measurement by its size at the measured seconds per byte' {
        $null = Invoke-StubRunner -Root $script:DurationRoot -Scenario 'partition-healthy' -ExtraArguments '-Partitions 2' -Durations 'alpha=9;beta=1;gamma=1;delta=1'
        $testsDir = Join-Path (Join-Path $script:DurationRoot 'tests') 'powershell'
        Copy-Item -LiteralPath (Join-Path $testsDir 'alpha.Tests.ps1') -Destination (Join-Path $testsDir 'epsilon.Tests.ps1')
        # 12 s auf vier gleich grosse Dateien: epsilon wiegt 3 s und kommt vor beta.
        $result = Invoke-StubRunner -Root $script:DurationRoot -Scenario 'partition-healthy' -ExtraArguments '-Partitions 2'
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'Teilung nach gemessener Laufzeit: 4 von 5 Dateien gemessen, erwartet 9s/6s'
        $result.Output | Should -Match '\[Teil 2/2\] stub ran epsilon\.Tests\.ps1,beta\.Tests\.ps1,delta\.Tests\.ps1,gamma\.Tests\.ps1'
    }

    It 'keeps the old duration of a failed container and drops files that are gone' {
        $null = Invoke-StubRunner -Root $script:DurationRoot -Scenario 'partition-healthy' -ExtraArguments '-Partitions 2' -Durations 'alpha=9;beta=1;gamma=1;delta=1'
        $data = Get-Content -Raw -LiteralPath $script:DurationStore | ConvertFrom-Json
        $data.files | Add-Member -NotePropertyName 'removed.Tests.ps1' -NotePropertyValue 7
        [System.IO.File]::WriteAllText($script:DurationStore, (ConvertTo-Json -InputObject $data -Depth 3), $script:Utf8)
        $result = Invoke-StubRunner -Root $script:DurationRoot -Scenario 'partition-container-fails' -ExtraArguments '-Partitions 2' -Durations 'alpha=2;beta=50;gamma=2;delta=2'
        $result.ExitCode | Should -Be 1
        $stored = (Get-Content -Raw -LiteralPath $script:DurationStore | ConvertFrom-Json).files
        $stored.'beta.Tests.ps1' | Should -Be 1
        $stored.'alpha.Tests.ps1' | Should -Be 2
        $stored.PSObject.Properties['removed.Tests.ps1'] | Should -BeNullOrEmpty
    }

    It 'falls back to size when the store is unreadable and stays green' {
        [System.IO.File]::WriteAllText($script:DurationStore, '{ kaputt', $script:Utf8)
        $result = Invoke-StubRunner -Root $script:DurationRoot -Scenario 'partition-healthy' -ExtraArguments '-Partitions 2'
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'Teilung nach Dateigroesse'
        $result.Output | Should -Match '\[Teil 1/2\] stub ran alpha\.Tests\.ps1,delta\.Tests\.ps1'
    }

    It 'stores the durations of a single-process run as well' {
        $result = Invoke-StubRunner -Root $script:DurationRoot -Scenario 'partition-healthy' -ExtraArguments '-Partitions 1' -Durations 'alpha=4;beta=3;gamma=2;delta=1'
        $result.ExitCode | Should -Be 0
        (Get-Content -Raw -LiteralPath $script:DurationStore | ConvertFrom-Json).files.'beta.Tests.ps1' | Should -Be 3
    }
}

AfterAll {
    foreach ($root in @($script:FakeRoots)) { Remove-Item -LiteralPath (Get-FakeDurationStore $root) -Force -ErrorAction SilentlyContinue }
}
