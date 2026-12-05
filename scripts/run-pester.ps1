#Requires -Version 5.1
<#
.SYNOPSIS
    Faehrt die PowerShell-Pruefungen: PSScriptAnalyzer ueber Powershell-MECM
    (Server-Regelsatz PSScriptAnalyzerSettings.psd1), PSScriptAnalyzer ueber
    scripts und tests\powershell (Tooling-Regelsatz
    PSScriptAnalyzerSettings.Tooling.psd1) und die Pester-Suite unter
    tests\powershell.

.DESCRIPTION
    Dev-Host- und CI-Tooling (ADR-0028-Familie): nichts davon wird ausgeliefert.
    Die PowerShell-Skripte laufen als SYSTEM in Endlosschleifen auf dem
    MECM-Server und auf frisch ausgerollten Clients; bis 2026-07 hat sie nichts
    geprueft. Dieses Skript ist der Einstiegspunkt fuer beides, lokal wie in CI.

    Module (Pester >= 5, PSScriptAnalyzer) kommen aus der PSGallery und werden
    NICHT eingecheckt - dasselbe Muster wie Playwright und Infection.

.PARAMETER SkipAnalyzer
    Nur die Pester-Suite fahren. Entfaellt damit beide PSScriptAnalyzer-Laeufe
    (Powershell-MECM und scripts/tests-Tooling).

.PARAMETER SkipTests
    Nur PSScriptAnalyzer fahren.

.PARAMETER Partitions
    Die Pester-Suite in so vielen Kindprozessen gleichzeitig fahren (Standard
    3, hoechstens so viele wie Testdateien; 1 = ein Prozess wie bis C2). Die
    Dateien werden nach ihrer im letzten Lauf dieses Checkouts gemessenen
    Laufzeit verteilt, ohne Messwert nach ihrer Groesse (siehe
    Get-PesterFileWeights), nie nach einer Namensliste. Zaehler, gescheiterte Container und die
    Coverage der Kinder werden zu einem Ergebnis vereinigt; Floor, Ausgabe
    und Exitcodes sind dieselben wie im Einzelprozess.

.PARAMETER PartitionSpec
    Intern: Pfad der Auftragsdatei eines Kindprozesses. Nicht von Hand setzen.

.EXAMPLE
    powershell -NoProfile -File scripts\run-pester.ps1

.NOTES
    Exitcodes: 0 alles gruen; 1 Analyzer-Befunde oder rote Tests; 3 kein
    Urteil (Infrastruktur, nicht Befund). check.ps1 unterscheidet
    fail/infrastructure_error ausschliesslich ueber diesen Code, nie ueber
    Textmuster im Output: Testnamen duerfen jedes Wort enthalten.
    3 steht fuer alles, was ein Urteil verhindert: Modul fehlt, Kindprozess
    ohne Ergebnisdatei, kein Ergebnisobjekt, 0 Tests, nicht gelaufene oder
    unentschiedene Tests. Den Grund nennt die Zeile
    '[n/total] infrastructure_error <Einheit>: <Grund>'. Ein Befund, der schon
    vorliegt, geht vor (1), und eine Einheit ohne Urteil haelt die folgenden
    nicht auf (AU9, W-08).
#>
[CmdletBinding()]
param(
    [switch]$SkipAnalyzer,
    [switch]$SkipTests,
    [ValidateRange(1, 16)][int]$Partitions = 3,
    [string]$PartitionSpec = ''
)

Set-StrictMode -Version 1.0
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path $PSScriptRoot -Parent
$scriptRoot = Join-Path $repoRoot 'Powershell-MECM'
# Join-Path statt eines Literals mit Backslash: dieses Skript laeuft auch unter
# pwsh auf Linux (CI), wo '\' kein Pfadtrenner ist.
$testRoot = Join-Path (Join-Path $repoRoot 'tests') 'powershell'
$failed = $false
# Eine Einheit blieb ohne Urteil. Rot geht vor (siehe .NOTES).
$withoutVerdict = $false
$unitTotal = 0
# Zwei Analyzer-Laeufe: Powershell-MECM (Server-Regelsatz) und scripts/tests (Tooling-Regelsatz).
if (-not $SkipAnalyzer) { $unitTotal += 2 }
if (-not $SkipTests) { $unitTotal++ }
$unitPosition = 0

# Die Einheit n/total endet ohne Urteil; der Aufrufer faehrt danach mit der
# naechsten Einheit fort oder beendet die letzte ueber Stop-WithoutVerdict.
function Write-WithoutVerdict {
    param([string]$Reason)
    Write-Host ('[{0}/{1}] infrastructure_error {2}: {3}' -f $unitPosition, $unitTotal, $unitName, $Reason) -ForegroundColor Red
}

# Ende des Laufs in der letzten Einheit: ein frueherer Befund verschwindet nie
# hinter dem fehlenden Urteil.
function Stop-WithoutVerdict {
    param([string]$Reason)
    Write-WithoutVerdict $Reason
    if ($failed) { exit 1 }
    exit 3
}

# Uebersprungene, unentschiedene und nicht gelaufene Tests eines Run-Objekts:
# Art, Datei, Testpfad und Grund (T-12).
function Get-PesterUnexecutedTests {
    param($Run)
    return @(foreach ($kind in @('Skipped', 'Inconclusive', 'NotRun')) {
            foreach ($test in @(Get-PesterRunValue $Run $kind)) {
                if ($null -eq $test) { continue }
                $file = ''
                $block = Get-PesterRunValue $test 'Block'
                $container = Get-PesterRunValue (Get-PesterRunValue $block 'BlockContainer') 'Item'
                if ($null -eq $container) { $container = Get-PesterRunValue (Get-PesterRunValue (Get-PesterRunValue $block 'Root') 'BlockContainer') 'Item' }
                if ($null -ne $container) { $file = Split-Path ([string]$container) -Leaf }
                $name = [string](Get-PesterRunValue $test 'ExpandedPath')
                if ($name -eq '') { $name = [string](Get-PesterRunValue $test 'Name') }
                [pscustomobject]@{ kind = $kind; file = $file; name = $name; reason = (Get-PesterContainerErrorLine $test) }
            }
        })
}

# Die Umgebung, von der abhaengt, welche Tests laufen: System, Engine, Rechte.
function Get-PesterEnvironmentName {
    $system = 'Linux'
    $rights = ''
    if ($env:OS -eq 'Windows_NT') {
        $system = 'Windows'
        $principal = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
        $rights = ', nicht erhoeht'
        if ($principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) { $rights = ', erhoeht' }
    }
    return ('{0}, PowerShell {1}.{2}{3}' -f $system, $PSVersionTable.PSVersion.Major, $PSVersionTable.PSVersion.Minor, $rights)
}

# Liest eine Eigenschaft defensiv: fehlt sie (andere Pester-Version, Testdouble),
# ist das Ergebnis $null statt eines Abbruchs.
function Get-PesterRunValue {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

# Erste Zeile der ersten Fehlermeldung eines Containers; leer, wenn keine da ist.
function Get-PesterContainerErrorLine {
    param($Container)
    try {
        $first = @(Get-PesterRunValue $Container 'ErrorRecord') | Where-Object { $null -ne $_ } | Select-Object -First 1
        if ($null -eq $first) { return '' }
        $message = ''
        if ($first -is [System.Management.Automation.ErrorRecord]) {
            $message = [string]$first.Exception.Message
        } else {
            $message = [string]$first
        }
        return [string](@($message -split '\r?\n') | Select-Object -First 1)
    } catch {
        Write-Debug $_
        return ''
    }
}

# Gemessene Laufzeit eines Containers in Sekunden (Pester: Discovery, Testcode
# und Framework zusammen); ohne Messwert 0. Nur fuer die Teilung (QL3 A1).
function Get-PesterContainerSeconds {
    param($Container)
    $duration = Get-PesterRunValue $Container 'Duration'
    if ($duration -is [TimeSpan]) { return [Math]::Round($duration.TotalSeconds, 3) }
    if ($null -ne $duration) {
        $seconds = 0.0
        if ([double]::TryParse([string]$duration, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$seconds)) { return $seconds }
    }
    return 0.0
}

# Coverage ueber den Profiler-Tracer statt ueber Breakpoints (C2, gemessen am
# 08.11.2026): Testphase 563 s statt 1392 s bei 85,73 % statt 85,94 %. Die 8
# abweichenden der 3727 Befehle sind Messmethode, kein Testverlust: Breakpoints
# zaehlen in mehrzeiligen Hashtable-Literalen den ungenutzten else-Zweig als
# getroffen, der Tracer zaehlt Parameter-Defaults. Pester 6 macht den Tracer
# zum Standard. Eine Quelle fuer Einzel- und Kindprozess.
$coverageUseBreakpoints = $false

# TestRegistry nur, wenn eine Testdatei des Laufs TestRegistry: benutzt (C2,
# aus den Dateien abgeleitet, keine Liste). Pester legt dafuer je Container
# einen Schluessel unter HKCU\Software\Pester an; parallele Pester-Prozesse
# (Partitionen, Laeufe anderer Worktrees) stoeren sich dort: am 08.11.2026
# scheiterte ein Container mit "Es sind keine Daten mehr verfuegbar" in
# New-RandomTempRegistry, das Pester selbst als Parallelfall kennt.
function Test-PesterUsesTestRegistry {
    param([string[]]$Paths)
    foreach ($path in $Paths) {
        if (Test-Path -LiteralPath $path -PathType Container) {
            $files = @(Get-ChildItem -LiteralPath $path -Recurse -File -Filter '*.Tests.ps1')
        } else {
            $files = @(Get-Item -LiteralPath $path)
        }
        foreach ($file in $files) {
            if ([System.IO.File]::ReadAllText($file.FullName) -match 'TestRegistry:') { return $true }
        }
    }
    return $false
}

# Coverage-Befehle eines Laufs, gezaehlt je Position (Datei, Start, Ende): die
# Position ist die Identitaet, ueber die sich die Kinder exakt vereinigen
# lassen. Kompakt fuer die Ergebnisdatei: eine Dateitabelle und je Position
# @(Dateiindex, Startzeile, Startspalte, Endzeile, Endspalte, analysiert, ausgefuehrt).
function ConvertTo-PesterCoverageTally {
    param($Coverage)
    $files = New-Object System.Collections.Generic.List[string]
    $tally = @{}
    foreach ($pair in @(@{ List = $Coverage.CommandsExecuted; Hit = 1 }, @{ List = $Coverage.CommandsMissed; Hit = 0 })) {
        foreach ($command in @($pair.List)) {
            if ($null -eq $command) { continue }
            $fileIndex = $files.IndexOf([string]$command.File)
            if ($fileIndex -lt 0) { $files.Add([string]$command.File); $fileIndex = $files.Count - 1 }
            $key = ('{0}|{1}|{2}|{3}|{4}' -f $fileIndex, $command.StartLine, $command.StartColumn, $command.EndLine, $command.EndColumn)
            if (-not $tally.ContainsKey($key)) {
                $tally[$key] = @($fileIndex, [int]$command.StartLine, [int]$command.StartColumn, [int]$command.EndLine, [int]$command.EndColumn, 0, 0)
            }
            $tally[$key][5] = $tally[$key][5] + 1
            $tally[$key][6] = $tally[$key][6] + $pair.Hit
        }
    }
    return [ordered]@{ files = @($files); entries = @(foreach ($entry in $tally.Values) { , $entry }) }
}

# Coverage je gemessener Datei aus Zeilen mit File, Analyzed und Hit (Einzel-
# und Partitionslauf gleich). Nur Nachweis: das Gate entscheidet am Gesamtwert.
function Get-PesterCoverageByFile {
    param([object[]]$Entries)
    $byFile = @{}
    foreach ($entry in @($Entries)) {
        if ($null -eq $entry) { continue }
        $file = [string]$entry.File
        if (-not $byFile.ContainsKey($file)) { $byFile[$file] = @{ Analyzed = 0; Hit = 0 } }
        $byFile[$file].Analyzed += [int]$entry.Analyzed
        $byFile[$file].Hit += [int]$entry.Hit
    }
    return @(foreach ($file in @($byFile.Keys | Sort-Object)) {
            [pscustomobject]@{ File = $file; Analyzed = $byFile[$file].Analyzed; Hit = $byFile[$file].Hit }
        })
}

# --- Kindprozess einer Partition --------------------------------------------
# Faehrt genau die Dateien seines Auftrags mit derselben Konfiguration wie der
# Einzelprozess und schreibt das Run-Objekt als JSON. Klassifiziert wird nur im
# Elternprozess; hier zaehlt allein, ob ein Ergebnis entstanden ist.
if ($PartitionSpec -ne '') {
    try {
        $spec = Get-Content -Raw -LiteralPath $PartitionSpec | ConvertFrom-Json
        Import-Module $spec.pesterPath -ErrorAction Stop
        $config = New-PesterConfiguration
        $config.Run.Path = [string[]]@($spec.files)
        $config.Run.PassThru = $true
        $config.Output.Verbosity = 'Detailed'
        $config.TestRegistry.Enabled = (Test-PesterUsesTestRegistry @($spec.files))
        if ($null -ne $spec.coverage) {
            $config.CodeCoverage.Enabled = $true
            $config.CodeCoverage.Path = [string[]]@($spec.coverage.paths)
            $config.CodeCoverage.OutputPath = [string]$spec.coverage.outputPath
            $config.CodeCoverage.UseBreakpoints = $coverageUseBreakpoints
        }
        $result = Invoke-Pester -Configuration $config
    } catch {
        Write-Host ('Pester-Teil: infrastructure_error: {0}' -f $_.Exception.Message) -ForegroundColor Red
        exit 3
    }
    $run = @($result) | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Result'] -and $_.PSObject.Properties['Containers'] } | Select-Object -Last 1
    if ($null -eq $run) {
        Write-Host 'Pester-Teil: infrastructure_error: Invoke-Pester lieferte kein Ergebnisobjekt' -ForegroundColor Red
        exit 3
    }
    $coverageOut = $null
    $runCoverage = Get-PesterRunValue $run 'CodeCoverage'
    if ($null -ne $runCoverage) { $coverageOut = ConvertTo-PesterCoverageTally $runCoverage }
    $partResult = [ordered]@{
        result                = [string](Get-PesterRunValue $run 'Result')
        totalCount            = [int](Get-PesterRunValue $run 'TotalCount')
        passedCount           = [int](Get-PesterRunValue $run 'PassedCount')
        failedCount           = [int](Get-PesterRunValue $run 'FailedCount')
        failedContainersCount = [int](Get-PesterRunValue $run 'FailedContainersCount')
        failedBlocksCount     = [int](Get-PesterRunValue $run 'FailedBlocksCount')
        skippedCount          = [int](Get-PesterRunValue $run 'SkippedCount')
        inconclusiveCount     = [int](Get-PesterRunValue $run 'InconclusiveCount')
        notRunCount           = [int](Get-PesterRunValue $run 'NotRunCount')
        unexecuted            = @(Get-PesterUnexecutedTests $run)
        containers            = @(foreach ($container in @($run.Containers)) {
                if ($null -eq $container) { continue }
                [ordered]@{ item = [string]$container.Item; result = [string]$container.Result; error = (Get-PesterContainerErrorLine $container)
                    duration = (Get-PesterContainerSeconds $container) }
            })
        coverage              = $coverageOut
    }
    # Erst vollstaendig schreiben, dann umbenennen: der Elternprozess liest nie
    # eine halbe Datei.
    $partial = [string]$spec.resultPath + '.partial'
    [System.IO.File]::WriteAllText($partial, (ConvertTo-Json -InputObject $partResult -Depth 6 -Compress), (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $partial -Destination ([string]$spec.resultPath) -Force
    exit 0
}

# --- Gewicht je Testdatei: gemessene Dauer des letzten Laufs (QL3 A1) ----------
# Bis 11.11.2026 war das Gewicht die Dateigroesse. Sie sagt wenig ueber die
# Laufzeit: die RestoreRoot-Tests haben 63 Faelle in einer kleinen Datei und
# brauchten 224 s, die Teile liefen 473, 179 und 105 s. Jetzt zaehlt die
# Laufzeit, die Pester im letzten Lauf dieses Checkouts je Datei gemessen hat.
# Der Speicher liegt unter dem Temp-Pfad, getrennt je Checkout ueber denselben
# Schluessel wie der PHPStan-Cache (Get-CheckoutCacheKey, runtime.ps1); zwei
# Worktrees teilen ihn nie. Er ist nur ein Hinweis fuer die Teilung: fehlt er,
# ist er unlesbar oder fehlt einer Datei der Messwert, gilt fuer sie die Groesse,
# umgerechnet ueber das Verhaeltnis Sekunden je Byte der gemessenen Dateien.
# Welche Tests laufen, Coverage, Klassifikation und Exitcodes haengen nie daran.
function Get-PesterDurationStorePath {
    param([string]$Root)
    return (Join-Path ([System.IO.Path]::GetTempPath()) ('virtusphere-pester-durations-' + (Get-CheckoutCacheKey $Root) + '.json'))
}

# Schluessel einer Testdatei im Speicher: Pfad unter tests/powershell mit '/'.
function Get-PesterDurationKey {
    param([string]$Path)
    if (-not [System.IO.Path]::IsPathRooted($Path)) { $Path = Join-Path $testRoot $Path }
    $full = [System.IO.Path]::GetFullPath($Path)
    $base = [System.IO.Path]::GetFullPath($testRoot).TrimEnd('\', '/')
    if ($full.StartsWith($base, [System.StringComparison]::OrdinalIgnoreCase)) { $full = $full.Substring($base.Length).TrimStart('\', '/') }
    return ($full -replace '\\', '/')
}

# Liest den Speicher als Tabelle Schluessel -> Sekunden; alles Unlesbare ist leer.
function Read-PesterDurations {
    param([string]$Path)
    $table = @{}
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $table }
    try {
        $data = Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json
        foreach ($property in @($data.files.PSObject.Properties)) {
            $seconds = [double]$property.Value
            if ($seconds -gt 0) { $table[[string]$property.Name] = $seconds }
        }
    } catch {
        Write-Debug $_
        return @{}
    }
    return $table
}

# Gewichte aller Dateien in Sekunden. Ohne einen einzigen Messwert bleibt es bei
# der Groesse in Bytes; die Reihenfolge ist dann dieselbe wie vor A1.
function Get-PesterFileWeights {
    param([System.IO.FileInfo[]]$Files, [hashtable]$Durations)
    $measuredSeconds = 0.0
    $measuredBytes = 0.0
    foreach ($file in $Files) {
        $key = Get-PesterDurationKey $file.FullName
        if ($Durations.ContainsKey($key)) { $measuredSeconds += $Durations[$key]; $measuredBytes += [double]$file.Length }
    }
    $perByte = 1.0
    if ($measuredSeconds -gt 0 -and $measuredBytes -gt 0) { $perByte = $measuredSeconds / $measuredBytes }
    $weights = @{}
    $measured = 0
    foreach ($file in $Files) {
        $key = Get-PesterDurationKey $file.FullName
        if ($Durations.ContainsKey($key)) {
            $weights[$file.FullName] = [double]$Durations[$key]
            $measured++
        } else {
            $weights[$file.FullName] = [double]$file.Length * $perByte
        }
    }
    return @{ Weights = $weights; Measured = $measured }
}

# Schreibt die Messwerte dieses Laufs in den Speicher. Uebernommen wird nur ein
# Container, der gruen lief: ein frueh gescheiterter waere zu leicht. Dateien,
# die es nicht mehr gibt, fallen heraus. Erst vollstaendig schreiben, dann
# umbenennen; ein Fehler hier ist nur eine Warnung, nie ein Gate-Ergebnis.
function Save-PesterDurations {
    param([string]$Path, [hashtable]$Previous, [object[]]$Containers, [System.IO.FileInfo[]]$Files)
    try {
        $known = @{}
        foreach ($file in $Files) { $known[(Get-PesterDurationKey $file.FullName)] = $true }
        $next = @{}
        foreach ($key in $Previous.Keys) { if ($known.ContainsKey($key)) { $next[$key] = $Previous[$key] } }
        foreach ($container in @($Containers)) {
            if ($null -eq $container -or [string]$container.Result -ne 'Passed') { continue }
            $item = $container.Item
            if ($item -is [System.IO.FileInfo]) { $item = $item.FullName }
            $seconds = [double](Get-PesterContainerSeconds $container)
            $key = Get-PesterDurationKey ([string]$item)
            if ($seconds -gt 0 -and $known.ContainsKey($key)) { $next[$key] = $seconds }
        }
        $ordered = [ordered]@{}
        foreach ($key in @($next.Keys | Sort-Object)) { $ordered[$key] = $next[$key] }
        $partial = $Path + '.' + $PID + '.partial'
        [System.IO.File]::WriteAllText($partial, (ConvertTo-Json -InputObject ([ordered]@{ version = 1; files = $ordered }) -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $partial -Destination $Path -Force
    } catch {
        Write-Host ('    Pester-Laufzeiten nicht gespeichert ({0}); der naechste Lauf teilt nach Groesse' -f $_.Exception.Message) -ForegroundColor Yellow
    }
}

# Verteilung nach der LPT-Regel: schwerste Datei zuerst in die leichteste
# Partition, bei gleichem Gewicht nach Pfad. Leere Partitionen entstehen nicht
# (Anzahl <= Dateien). Gleicher Speicher, gleiche Dateien: gleicher Plan.
function Get-PesterPartitionPlan {
    param([System.IO.FileInfo[]]$Files, [int]$Count, [hashtable]$Weights)
    $parts = @(for ($i = 0; $i -lt $Count; $i++) { @{ Files = New-Object System.Collections.Generic.List[string]; Weight = 0.0; Index = $i } })
    foreach ($file in @($Files | Sort-Object @{ Expression = { $Weights[$_.FullName] }; Descending = $true }, FullName)) {
        $target = $parts | Sort-Object { $_.Weight }, { $_.Index } | Select-Object -First 1
        $target.Files.Add($file.FullName)
        $target.Weight += $Weights[$file.FullName]
    }
    return $parts
}

# Vereinigt die Ergebnisse der Kinder zu einem Objekt mit den Eigenschaften, die
# die Klassifikation unten vom Run-Objekt liest. Gesamtergebnis wie bei Pester:
# Failed vor Passed vor NotRun. Coverage: je Position die analysierte Anzahl
# und die groesste ausgefuehrte Anzahl eines Kindes, begrenzt auf die analysierte.
function Merge-PesterPartitionResult {
    param([object[]]$Parts, [bool]$CoverageConfigured)
    $results = @($Parts | ForEach-Object { $_.result })
    $merged = 'NotRun'
    if ($results -contains 'Failed') { $merged = 'Failed' } elseif ($results -contains 'Passed') { $merged = 'Passed' }
    $coverage = $null
    if ($CoverageConfigured -and @($Parts | Where-Object { $null -eq $_.coverage }).Count -eq 0) {
        $analyzed = @{}
        $hit = @{}
        foreach ($part in $Parts) {
            $files = @($part.coverage.files)
            foreach ($entry in @($part.coverage.entries)) {
                if ($null -eq $entry) { continue }
                $key = ('{0}|{1}|{2}|{3}|{4}' -f $files[[int]$entry[0]], $entry[1], $entry[2], $entry[3], $entry[4])
                $analyzed[$key] = [Math]::Max([int]$analyzed[$key], [int]$entry[5])
                $hit[$key] = [Math]::Max([int]$hit[$key], [int]$entry[6])
            }
        }
        $analyzedTotal = 0
        $hitTotal = 0
        $rows = @(foreach ($key in $analyzed.Keys) {
                $keyHit = [Math]::Min($analyzed[$key], $hit[$key])
                $analyzedTotal += $analyzed[$key]
                $hitTotal += $keyHit
                # Der Schluessel beginnt mit dem Dateipfad; '|' steht in keinem Windows-Pfad.
                [pscustomobject]@{ File = ($key -split '\|')[0]; Analyzed = $analyzed[$key]; Hit = $keyHit }
            })
        $percent = 0.0
        if ($analyzedTotal -gt 0) { $percent = ($hitTotal / $analyzedTotal) * 100 }
        $coverage = [pscustomobject]@{
            CoveragePercent       = $percent
            CommandsAnalyzedCount = $analyzedTotal
            CommandsExecutedCount = $hitTotal
            Files                 = @(Get-PesterCoverageByFile $rows)
        }
    }
    $sum = { param($Name) $total = 0; foreach ($part in $Parts) { $total += [int]$part.$Name }; $total }
    return [pscustomobject]@{
        Result                = $merged
        TotalCount            = (& $sum 'totalCount')
        PassedCount           = (& $sum 'passedCount')
        FailedCount           = (& $sum 'failedCount')
        FailedContainersCount = (& $sum 'failedContainersCount')
        FailedBlocksCount     = (& $sum 'failedBlocksCount')
        SkippedCount          = (& $sum 'skippedCount')
        InconclusiveCount     = (& $sum 'inconclusiveCount')
        NotRunCount           = (& $sum 'notRunCount')
        Unexecuted            = @(foreach ($part in $Parts) { foreach ($test in @($part.unexecuted)) { if ($null -ne $test) { $test } } })
        Containers            = @(foreach ($part in $Parts) {
                foreach ($container in @($part.containers)) {
                    if ($null -eq $container) { continue }
                    $errors = @()
                    if ([string]$container.error -ne '') { $errors = @([string]$container.error) }
                    [pscustomobject]@{ Item = [string]$container.item; Result = [string]$container.result; ErrorRecord = $errors }
                }
            })
        CodeCoverage          = $coverage
    }
}

# --- PSScriptAnalyzer -------------------------------------------------------
if (-not $SkipAnalyzer) {
    $unitPosition++
    $unitName = 'PSScriptAnalyzer (Powershell-MECM)'
    Write-Host ('[{0}/{1}] RUN  {2}' -f $unitPosition, $unitTotal, $unitName) -ForegroundColor Cyan
    $findings = $null
    try {
        if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) {
            throw 'Modul PSScriptAnalyzer fehlt (Install-Module PSScriptAnalyzer -Scope CurrentUser)'
        }
        Import-Module PSScriptAnalyzer -ErrorAction Stop
        $settings = Join-Path $repoRoot 'PSScriptAnalyzerSettings.psd1'
        $findings = @(Invoke-ScriptAnalyzer -Path $scriptRoot -Recurse -Settings $settings)
    } catch {
        # Ohne Urteil; die folgenden Einheiten laufen trotzdem (AU9).
        Write-WithoutVerdict $_.Exception.Message
        $withoutVerdict = $true
        $findings = $null
    }

    if ($null -ne $findings -and $findings.Count -gt 0) {
        $findings | Sort-Object Severity, ScriptName, Line | ForEach-Object {
            Write-Host ('    {0,-11} {1}:{2} {3} [{4}]' -f $_.Severity, (Split-Path $_.ScriptPath -Leaf), $_.Line, $_.Message, $_.RuleName) -ForegroundColor Yellow
        }
        Write-Host ('[{0}/{1}] fail {2}: {3} Befund(e)' -f $unitPosition, $unitTotal, $unitName, $findings.Count) -ForegroundColor Red
        $failed = $true
    } elseif ($null -ne $findings) {
        Write-Host ('[{0}/{1}] pass {2}: keine Befunde' -f $unitPosition, $unitTotal, $unitName) -ForegroundColor Green
    }
}

# --- PSScriptAnalyzer (Tooling) ---------------------------------------------
# Eigener Regelsatz fuer scripts/ und tests/powershell: dieselben Befundtexte
# wie oben, nur Pfade und Settings-Datei sind andere.
if (-not $SkipAnalyzer) {
    $unitPosition++
    $unitName = 'PSScriptAnalyzer (scripts, tests\powershell)'
    Write-Host ('[{0}/{1}] RUN  {2}' -f $unitPosition, $unitTotal, $unitName) -ForegroundColor Cyan
    $findings = $null
    try {
        if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) {
            throw 'Modul PSScriptAnalyzer fehlt (Install-Module PSScriptAnalyzer -Scope CurrentUser)'
        }
        Import-Module PSScriptAnalyzer -ErrorAction Stop
        $toolingSettings = Join-Path $repoRoot 'PSScriptAnalyzerSettings.Tooling.psd1'
        $toolingPaths = @((Join-Path $repoRoot 'scripts'), $testRoot)
        $findings = @(foreach ($toolingPath in $toolingPaths) { Invoke-ScriptAnalyzer -Path $toolingPath -Recurse -Settings $toolingSettings })
    } catch {
        # Ohne Urteil; die folgenden Einheiten laufen trotzdem (AU9).
        Write-WithoutVerdict $_.Exception.Message
        $withoutVerdict = $true
        $findings = $null
    }

    if ($null -ne $findings -and $findings.Count -gt 0) {
        $findings | Sort-Object Severity, ScriptName, Line | ForEach-Object {
            Write-Host ('    {0,-11} {1}:{2} {3} [{4}]' -f $_.Severity, (Split-Path $_.ScriptPath -Leaf), $_.Line, $_.Message, $_.RuleName) -ForegroundColor Yellow
        }
        Write-Host ('[{0}/{1}] fail {2}: {3} Befund(e)' -f $unitPosition, $unitTotal, $unitName, $findings.Count) -ForegroundColor Red
        $failed = $true
    } elseif ($null -ne $findings) {
        Write-Host ('[{0}/{1}] pass {2}: keine Befunde' -f $unitPosition, $unitTotal, $unitName) -ForegroundColor Green
    }
}

# --- Pester -----------------------------------------------------------------
if (-not $SkipTests) {
    $unitPosition++
    $unitName = 'Pester (tests\powershell)'
    Write-Host ('[{0}/{1}] RUN  {2}' -f $unitPosition, $unitTotal, $unitName) -ForegroundColor Cyan
    # Exakte Version aus der Tool-Lockdatei (AP4-SSoT, dieselbe Datei lesen
    # check.ps1 und ci.yml). Kein Fallback auf "irgendein Pester >= 5": ein
    # anderes Major hat andere Semantik (6.0.0 brach 2026-07-16 unter Linux,
    # waehrend es unter Windows gruen war), und ein stiller Fallback waere
    # genau der Versions-Drift, den die Lockdatei verhindern soll.
    $lockPath = Join-Path $PSScriptRoot 'tool-lock.json'
    $lockedPester = $null
    if (Test-Path $lockPath) {
        try {
            $lockedPester = [string](Get-Content -Raw -Path $lockPath | ConvertFrom-Json).powershellModules.Pester
        } catch {
            Write-Host ('tool-lock.json unlesbar: {0}' -f $_.Exception.Message) -ForegroundColor Red
            Stop-WithoutVerdict 'tool-lock.json unlesbar'
        }
    }
    if ($lockedPester) {
        $pester = Get-Module -ListAvailable Pester | Where-Object { "$($_.Version)" -eq $lockedPester } | Select-Object -First 1
        if (-not $pester) {
            Write-Host ('Pester {0} (tool-lock.json) fehlt. Install-Module Pester -RequiredVersion {0} -Scope CurrentUser -Force -SkipPublisherCheck' -f $lockedPester) -ForegroundColor Red
            Stop-WithoutVerdict ('Modul Pester{0} fehlt' -f $(if ($lockedPester) { ' ' + $lockedPester } else { '' }))
        }
    } else {
        # Ohne Lockdatei (Checkout-Fragment, Fixture-Root): dev-freundlicher
        # Minimalanspruch wie vor AP4.
        $pester = Get-Module -ListAvailable Pester | Where-Object { $_.Version.Major -ge 5 } | Sort-Object Version -Descending | Select-Object -First 1
        if (-not $pester) {
            Write-Host 'Pester 5+ fehlt (die Windows-Inbox-Version 3.4 reicht nicht). Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser -Force -SkipPublisherCheck' -ForegroundColor Red
            Stop-WithoutVerdict ('Modul Pester{0} fehlt' -f $(if ($lockedPester) { ' ' + $lockedPester } else { '' }))
        }
    }
    try { Import-Module $pester.Path -ErrorAction Stop } catch { Stop-WithoutVerdict $_.Exception.Message }

    $config = New-PesterConfiguration
    $config.Run.Path = $testRoot
    $config.Run.PassThru = $true
    $config.Output.Verbosity = 'Detailed'
    # Coverage-Ratchet (AP5, AU6): gemessen wird jede Bibliothek unter
    # Powershell-MECM. Was eine Bibliothek ist, sagt der Name VirtuSphere-*.ps1,
    # nie eine Liste; eine neue Datei zaehlt von selbst mit, und
    # VirtuSphere.CoverageScope.Tests.ps1 haelt Name und Verwendung zusammen.
    # Der Deckungsgrad darf nur steigen. Der Floor steht in tool-lock.json
    # (pesterCoverageFloorPercent) und wird nur auf Windows durchgesetzt: die
    # Registry-Testbloecke existieren unter pwsh/Linux nicht, dort waere
    # derselbe Floor unerreichbar.
    # Zweite Gruppe (AW3): jede andere .ps1 unter Powershell-MECM ist ein direkt
    # laufendes Skript (Installer, Schleifen, Client-Phasen, Paketvorlage,
    # Standortwerkzeuge), ebenfalls abgeleitet, nie gelistet. Ihre Tests laden
    # Ausschnitte ueber New-VsSourceBlock (tests/powershell/VirtuSphere.SourceBlock.ps1),
    # damit der Tracer die Befehle der Datei zuordnet; vor AW3 standen alle auf 0
    # (AU6, 01.12.2026). Die Gruppe hat ihren eigenen Floor
    # (pesterScriptCoverageFloorPercent); der Bibliotheks-Floor gilt weiter nur
    # den Bibliotheken.
    $coverageFloor = $null
    $scriptCoverageFloor = $null
    if ($lockedPester -and (Test-Path $lockPath)) {
        try {
            $lockData = Get-Content -Raw -Path $lockPath | ConvertFrom-Json
            if ($lockData.PSObject.Properties['pesterCoverageFloorPercent']) {
                $coverageFloor = [double]$lockData.pesterCoverageFloorPercent
            }
            if ($lockData.PSObject.Properties['pesterScriptCoverageFloorPercent']) {
                $scriptCoverageFloor = [double]$lockData.pesterScriptCoverageFloorPercent
            }
        } catch { Write-Debug $_ }
    }
    $scriptFiles = @(Get-ChildItem -LiteralPath $scriptRoot -Recurse -File -Filter '*.ps1' | Where-Object { $_.Extension -eq '.ps1' } | Sort-Object FullName)
    $libraryPaths = @($scriptFiles | Where-Object { $_.Name -like 'VirtuSphere-*.ps1' } | ForEach-Object { $_.FullName })
    $directScriptPaths = @($scriptFiles | Where-Object { $_.Name -notlike 'VirtuSphere-*.ps1' } | ForEach-Object { $_.FullName })
    $coveragePaths = @($libraryPaths) + @($directScriptPaths)
    if ($null -ne $coverageFloor -and $libraryPaths.Count -eq 0) {
        Stop-WithoutVerdict 'keine Bibliothek fuer die Coverage gefunden'
    }
    if ($null -ne $scriptCoverageFloor -and $directScriptPaths.Count -eq 0) {
        Stop-WithoutVerdict 'kein direkt laufendes Skript fuer die Coverage gefunden'
    }
    if ($null -ne $coverageFloor) {
        $config.CodeCoverage.Enabled = $true
        $config.CodeCoverage.Path = $coveragePaths
        $config.CodeCoverage.OutputPath = Join-Path ([System.IO.Path]::GetTempPath()) 'vs-pester-coverage.xml'
        $config.CodeCoverage.UseBreakpoints = $coverageUseBreakpoints
    }

    $testFiles = @(Get-ChildItem -LiteralPath $testRoot -Recurse -File -Filter '*.Tests.ps1' | Sort-Object FullName)
    $config.TestRegistry.Enabled = (Test-PesterUsesTestRegistry @($testFiles | ForEach-Object { $_.FullName }))
    $partitionCount = [Math]::Min($Partitions, $testFiles.Count)
    # Laufzeitspeicher dieses Checkouts (QL3 A1); runtime.ps1 definiert nur Funktionen.
    . (Join-Path (Join-Path (Join-Path $PSScriptRoot 'lib') 'check') 'runtime.ps1')
    $durationStore = Get-PesterDurationStorePath $repoRoot
    $previousDurations = Read-PesterDurations $durationStore
    if ($partitionCount -le 1) {
        try { $result = Invoke-Pester -Configuration $config } catch { Stop-WithoutVerdict $_.Exception.Message }
        $resultRun = @($result) | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Containers'] } | Select-Object -Last 1
        if ($null -ne $resultRun) { Save-PesterDurations -Path $durationStore -Previous $previousDurations -Containers @($resultRun.Containers) -Files $testFiles }
    } else {
        # --- Partitionen: K Kindprozesse, Zeilen live mit Praefix [Teil k/K] ---
        . (Join-Path (Join-Path (Join-Path $PSScriptRoot 'lib') 'check') 'child-streams.ps1')
        $partRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('vs-pester-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $partRoot -ErrorAction Stop | Out-Null
        $engine = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        $weighting = Get-PesterFileWeights -Files $testFiles -Durations $previousDurations
        $plan = @(Get-PesterPartitionPlan -Files $testFiles -Count $partitionCount -Weights $weighting.Weights)
        if ($weighting.Measured -gt 0) {
            $expected = @($plan | ForEach-Object { $_.Weight.ToString('0', [System.Globalization.CultureInfo]::InvariantCulture) + 's' }) -join '/'
            Write-Host ('    Teilung nach gemessener Laufzeit: {0} von {1} Dateien gemessen, erwartet {2}' -f $weighting.Measured, $testFiles.Count, $expected)
        } else {
            Write-Host ('    Teilung nach Dateigroesse: keine Laufzeiten dieses Checkouts ({0})' -f $durationStore)
        }
        $children = @()
        $parts = @()
        $partMissing = @()
        try {
            for ($k = 1; $k -le $partitionCount; $k++) {
                $resultPath = Join-Path $partRoot ('part-' + $k + '.json')
                $specData = [ordered]@{ pesterPath = [string]$pester.Path; files = @($plan[$k - 1].Files); resultPath = $resultPath; coverage = $null }
                if ($null -ne $coverageFloor) {
                    $specData.coverage = [ordered]@{ paths = $coveragePaths; outputPath = (Join-Path $partRoot ('coverage-' + $k + '.xml')) }
                }
                $specPath = Join-Path $partRoot ('part-' + $k + '.spec.json')
                [System.IO.File]::WriteAllText($specPath, (ConvertTo-Json -InputObject $specData -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
                Write-Host ('[{0}/{1}] RUN  Pester-Teil {0}/{1} ({2} Dateien)' -f $k, $partitionCount, $plan[$k - 1].Files.Count) -ForegroundColor Cyan
                $child = Start-StreamedChild -Exe $engine `
                    -ArgumentLine ('-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -PartitionSpec "' + $specPath + '"') `
                    -OutPath (Join-Path $partRoot ('part-' + $k + '.out')) -ErrPath (Join-Path $partRoot ('part-' + $k + '.err'))
                $child.Index = $k
                $child.ResultPath = $resultPath
                $children += $child
            }
            while (@($children | Where-Object { -not $_.Finished }).Count -gt 0) {
                foreach ($child in @($children | Where-Object { -not $_.Finished })) {
                    foreach ($line in @(Read-StreamedChildLines $child)) { Write-Host ('[Teil {0}/{1}] {2}' -f $child.Index, $partitionCount, $line) }
                    if (-not (Test-StreamedChildExited $child)) { continue }
                    foreach ($line in @(Read-StreamedChildLines $child -Final)) { Write-Host ('[Teil {0}/{1}] {2}' -f $child.Index, $partitionCount, $line) }
                    foreach ($line in @(Close-StreamedChild $child)) { Write-Host ('[Teil {0}/{1}] stderr: {2}' -f $child.Index, $partitionCount, $line) -ForegroundColor Yellow }
                    $seconds = $child.Watch.Elapsed.TotalSeconds.ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture)
                    $part = $null
                    if ((Test-Path -LiteralPath $child.ResultPath) -and $child.ExitCode -eq 0) {
                        try { $part = Get-Content -Raw -LiteralPath $child.ResultPath | ConvertFrom-Json } catch { $part = $null }
                    }
                    if ($null -eq $part) {
                        $partMissing += $child.Index
                        Write-Host ('[{0}/{1}] infrastructure_error Pester-Teil {0}/{1}: kein Ergebnis (Exit {2}, {3}s)' -f $child.Index, $partitionCount, $child.ExitCode, $seconds) -ForegroundColor Red
                        continue
                    }
                    $parts += $part
                    $partWord = 'pass'
                    $partColor = 'Green'
                    if ($part.result -eq 'Failed' -or $part.failedCount -gt 0 -or $part.failedContainersCount -gt 0 -or $part.failedBlocksCount -gt 0) { $partWord = 'fail'; $partColor = 'Red'; $failed = $true }
                    Write-Host ('[{0}/{1}] {2} Pester-Teil {0}/{1}: {3} Test(s), {4} rot ({5}s)' -f $child.Index, $partitionCount, $partWord, $part.totalCount, $part.failedCount, $seconds) -ForegroundColor $partColor
                }
                if (@($children | Where-Object { -not $_.Finished }).Count -gt 0) { Start-Sleep -Milliseconds 250 }
            }
        } finally {
            # Nur bei Abbruch wirksam: die eigenen Kinder samt Baum beenden.
            Stop-StreamedChildren $children
            Remove-Item -Recurse -Force -LiteralPath $partRoot -ErrorAction SilentlyContinue
        }
        if ($partMissing.Count -gt 0) {
            # Ein rotes Teil steht schon in $failed und geht vor.
            Stop-WithoutVerdict ('Pester-Teil(e) {0} ohne Ergebnis' -f ($partMissing -join ', '))
        }
        Save-PesterDurations -Path $durationStore -Previous $previousDurations -Containers @($parts | ForEach-Object { @($_.containers) }) -Files $testFiles
        $result = Merge-PesterPartitionResult -Parts $parts -CoverageConfigured ($null -ne $coverageFloor)
    }

    # Nur das Run-Objekt klassifizieren. Invoke-Pester kann neben dem Ergebnis
    # weitere Objekte in die Pipeline geben; ein Array ohne Result/Containers
    # liefert leere Zaehler. So lief 2026-09-28 "Failed: 874" durch, und die
    # Ausgabe meldete trotzdem "Test(s) gruen" ohne Zahl.
    $run = @($result) | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Result'] -and $_.PSObject.Properties['Containers'] } | Select-Object -Last 1
    if ($null -eq $run) {
        Stop-WithoutVerdict 'Invoke-Pester lieferte kein Ergebnisobjekt'
    }

    $pesterFailed = $false
    $coverage = Get-PesterRunValue $run 'CodeCoverage'
    if ($null -ne $coverageFloor) {
        # Coverage ist konfiguriert: fehlt das Ergebnis, ist der Lauf rot und
        # wird nicht still uebersprungen.
        if ($null -eq $coverage) {
            Write-Host '    Coverage-Ergebnis fehlt: Coverage ist konfiguriert, der Lauf liefert kein CodeCoverage-Objekt' -ForegroundColor Red
            $pesterFailed = $true
            $failed = $true
        } else {
            $fileRows = Get-PesterRunValue $coverage 'Files'
            if ($null -eq $fileRows) {
                $fileRows = Get-PesterCoverageByFile @(foreach ($pair in @(@{ List = $coverage.CommandsExecuted; Hit = 1 }, @{ List = $coverage.CommandsMissed; Hit = 0 })) {
                        foreach ($command in @($pair.List)) {
                            if ($null -ne $command) { [pscustomobject]@{ File = $command.File; Analyzed = 1; Hit = $pair.Hit } }
                        }
                    })
            }
            $fileRows = @($fileRows)
            foreach ($row in $fileRows) {
                $shown = ([string]$row.File).Replace($scriptRoot, '').TrimStart('\', '/')
                Write-Host ('    Coverage je Datei: {0}: {1} von {2} Befehlen' -f $shown, $row.Hit, $row.Analyzed)
            }
            # Gruppen: was zur Skriptliste gehoert, ist ein direkt laufendes Skript;
            # alles andere zaehlt wie bisher zu den Bibliotheken.
            $scriptSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
            foreach ($path in $directScriptPaths) { [void]$scriptSet.Add([System.IO.Path]::GetFullPath($path)) }
            $isScriptRow = { param($row) [string]$row.File -ne '' -and $scriptSet.Contains([System.IO.Path]::GetFullPath([string]$row.File)) }
            $libraryRows = @($fileRows | Where-Object { -not (& $isScriptRow $_) })
            $scriptRows = @($fileRows | Where-Object { & $isScriptRow $_ })
            $groupPercent = {
                param($rows)
                $sums = @($rows) | Measure-Object -Property Hit, Analyzed -Sum
                if (@($rows).Count -eq 0 -or [double]$sums[1].Sum -eq 0) { return [double]0 }
                return [math]::Round(100 * [double]$sums[0].Sum / [double]$sums[1].Sum, 1)
            }
            $fileSums = $libraryRows | Measure-Object -Property Hit, Analyzed -Sum
            Write-Host ('    Coverage vereinigt: {0} von {1} Befehlen' -f $fileSums[0].Sum, $fileSums[1].Sum)
            $percent = & $groupPercent $libraryRows
            $enforce = (Test-Path 'HKCU:\')
            # Eine Bibliothek ohne einen einzigen getroffenen Befehl laedt kein
            # Test; im Gesamtwert kann sie untergehen.
            $untouched = @($libraryRows | Where-Object { $_.Hit -eq 0 })
            foreach ($row in $untouched) {
                Write-Host ('    Coverage fehlt: {0} wird von keinem Test geladen' -f (Split-Path ([string]$row.File) -Leaf)) -ForegroundColor $(if ($enforce) { 'Red' } else { 'Yellow' })
            }
            # Direkt laufende Skripte: der Gruppen-Floor ist der Ratchet. Ein Skript
            # ohne Treffer steht als Hinweis in der Ausgabe (manche pruefen ihre
            # Tests nur am Text); ein Rueckfall auf [scriptblock]::Create haelt
            # VirtuSphere.SourceBlock.Tests.ps1 auf.
            if ($directScriptPaths.Count -gt 0) {
                $scriptSums = $scriptRows | Measure-Object -Property Hit, Analyzed -Sum
                Write-Host ('    Coverage Skripte vereinigt: {0} von {1} Befehlen' -f $(if ($scriptRows.Count) { $scriptSums[0].Sum } else { 0 }), $(if ($scriptRows.Count) { $scriptSums[1].Sum } else { 0 }))
                foreach ($row in @($scriptRows | Where-Object { $_.Hit -eq 0 })) {
                    Write-Host ('    Coverage Hinweis: Skript {0} fuehrt kein Test aus' -f (Split-Path ([string]$row.File) -Leaf)) -ForegroundColor Yellow
                }
                $scriptPercent = & $groupPercent $scriptRows
                if ($null -eq $scriptCoverageFloor) {
                    Write-Host ('    Coverage Skripte {0}% (ohne Floor)' -f $scriptPercent)
                } elseif ($scriptPercent -lt $scriptCoverageFloor) {
                    if ($enforce) {
                        Write-Host ('    Coverage-Ratchet verletzt: {0}% < Floor {1}% (direkt laufende Skripte unter Powershell-MECM)' -f $scriptPercent, $scriptCoverageFloor) -ForegroundColor Red
                        $pesterFailed = $true
                        $failed = $true
                    } else {
                        Write-Host ('    Coverage Skripte {0}% unter Floor {1}% - nur informativ (kein Registry-Provider, Windows-Job setzt durch)' -f $scriptPercent, $scriptCoverageFloor) -ForegroundColor Yellow
                    }
                } else {
                    Write-Host ('    Coverage Skripte {0}% (Floor {1}%)' -f $scriptPercent, $scriptCoverageFloor) -ForegroundColor Green
                }
            }
            if ($enforce -and $untouched.Count -gt 0) {
                $pesterFailed = $true
                $failed = $true
            }
            if ($percent -lt $coverageFloor) {
                if ($enforce) {
                    Write-Host ('    Coverage-Ratchet verletzt: {0}% < Floor {1}% (Bibliotheken unter Powershell-MECM)' -f $percent, $coverageFloor) -ForegroundColor Red
                    $pesterFailed = $true
                    $failed = $true
                } else {
                    Write-Host ('    Coverage {0}% unter Floor {1}% - nur informativ (kein Registry-Provider, Windows-Job setzt durch)' -f $percent, $coverageFloor) -ForegroundColor Yellow
                }
            } else {
                Write-Host ('    Coverage {0}% (Floor {1}%)' -f $percent, $coverageFloor) -ForegroundColor Green
            }
        }
    }

    # Nicht nur FailedCount: ein Container, der schon in der Discovery stirbt
    # (Parse-/Setup-Fehler), hat 0 rote Tests und waere sonst still gruen
    # (so geschehen 2026-07-16 mit einem Parse-Fehler in ErrorPaths). Dasselbe
    # gilt fuer gescheiterte Setup-/Teardown-Bloecke (FailedBlocksCount) und fuer
    # ein Gesamtergebnis, das nicht 'Passed' ist.
    $pesterResult = [string](Get-PesterRunValue $run 'Result')
    $failedCount = [int](Get-PesterRunValue $run 'FailedCount')
    $failedContainersCount = [int](Get-PesterRunValue $run 'FailedContainersCount')
    $failedBlocksCount = [int](Get-PesterRunValue $run 'FailedBlocksCount')
    $totalCount = [int](Get-PesterRunValue $run 'TotalCount')
    $passedCount = [int](Get-PesterRunValue $run 'PassedCount')
    $skippedCount = [int](Get-PesterRunValue $run 'SkippedCount')
    $inconclusiveCount = [int](Get-PesterRunValue $run 'InconclusiveCount')
    $notRunCount = [int](Get-PesterRunValue $run 'NotRunCount')
    $failedContainers = @($run.Containers | Where-Object { $null -ne $_ -and $_.Result -eq 'Failed' })
    $pesterRunFailed = ($pesterResult -ne 'Passed') -or ($failedCount -gt 0) -or ($failedContainersCount -gt 0) -or ($failedBlocksCount -gt 0) -or ($failedContainers.Count -gt 0)

    # Was hier nicht lief, je Umgebung und namentlich (T-12). Welche Tests das
    # sind, haengt an System, Engine und Rechten des Laufs.
    $unexecuted = Get-PesterRunValue $run 'Unexecuted'
    if ($null -eq $unexecuted) { $unexecuted = Get-PesterUnexecutedTests $run }
    $kindNames = @{ Skipped = 'uebersprungen'; Inconclusive = 'unentschieden'; NotRun = 'nicht gelaufen' }
    foreach ($test in @($unexecuted)) {
        $reason = if ([string]$test.reason -ne '') { ' (' + $test.reason + ')' } else { '' }
        Write-Host ('    {0}: {1}: {2}{3}' -f $kindNames[[string]$test.kind], $test.file, $test.name, $reason) -ForegroundColor Yellow
    }
    Write-Host ('    Pester-Umgebung {0}: {1} gruen, {2} uebersprungen, {3} unentschieden, {4} nicht gelaufen' -f (Get-PesterEnvironmentName), $passedCount, $skippedCount, $inconclusiveCount, $notRunCount)

    if ($pesterRunFailed -or $pesterFailed) {
        if ($pesterResult -ne 'Passed') {
            Write-Host ('    Pester-Gesamtergebnis: "{0}"' -f $pesterResult) -ForegroundColor Red
        }
        foreach ($container in @($failedContainers | Select-Object -First 10)) {
            Write-Host ('    Container gescheitert: {0}: {1}' -f [string]$container.Item, (Get-PesterContainerErrorLine $container)) -ForegroundColor Red
        }
        Write-Host ('[{0}/{1}] fail {2}: {3} Test(s) rot, {4} Container gescheitert, {5} Setup/Teardown-Bloecke gescheitert' -f $unitPosition, $unitTotal, $unitName, $failedCount, $failedContainers.Count, $failedBlocksCount) -ForegroundColor Red
        $failed = $true
    } elseif ($totalCount -eq 0) {
        # Nichts gescheitert, aber auch nichts geprueft: ein leerer Lauf ist kein Gruen.
        Stop-WithoutVerdict '0 Tests entdeckt'
    } elseif ($inconclusiveCount -gt 0 -or $notRunCount -gt 0) {
        # Unentschieden heisst: eine Voraussetzung fehlte. Ohne Filter bleibt auch
        # kein Test ungelaufen. Beides war in der CI 0 (AU9) und ist kein Gruen.
        Stop-WithoutVerdict ('{0} Test(s) unentschieden, {1} nicht gelaufen' -f $inconclusiveCount, $notRunCount)
    } elseif ($passedCount -eq 0) {
        Stop-WithoutVerdict ('kein Test gelaufen, {0} uebersprungen' -f $skippedCount)
    } else {
        Write-Host ('[{0}/{1}] pass {2}: {3} Test(s) gruen' -f $unitPosition, $unitTotal, $unitName, $passedCount) -ForegroundColor Green
    }
}

if ($failed) { exit 1 }
if ($withoutVerdict) { exit 3 }
Write-Host 'PowerShell-Pruefungen gruen.' -ForegroundColor Green
exit 0
