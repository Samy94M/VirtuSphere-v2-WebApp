# Dot-sourced check module. Importing defines functions only.

# Urteil ueber die Advisory-Werkzeuge (NF2). Ein Fund steht im Bericht des
# Werkzeugs. Der Exitcode allein reicht nicht: composer, npm und trivy benutzen 1
# fuer Funde und zugleich fuer eigene Fehler. Ohne Bericht gibt es kein Urteil,
# das ist infrastructure_error, nie pass und nie "meldet Advisories".

# Der JSON-Block einer gemischten Ausgabe (stdout und stderr): von der ersten
# Zeile "{" bis zur letzten Zeile "}". $null, wenn er fehlt oder nicht lesbar ist.
function Get-JsonReport {
    param([string[]]$Output = @())
    $lines = @(@($Output) | ForEach-Object { ([string]$_).TrimEnd() })
    $first = [array]::IndexOf($lines, '{')
    $last = [array]::LastIndexOf($lines, '}')
    if ($first -lt 0 -or $last -le $first) { return $null }
    try {
        return ((($lines[$first..$last]) -join "`n") | ConvertFrom-Json)
    } catch {
        return $null
    }
}

# Anzahl der Eintraege eines JSON-Felds, das Composer leer als [] und gefuellt als
# Objekt (Paketname => ...) schreibt.
function Get-JsonEntryNames {
    param($Value)
    if ($null -eq $Value -or $Value -is [array]) { return @() }
    return @($Value.PSObject.Properties | ForEach-Object { $_.Name })
}

# Composer 2.10.2: Application::doRun() setzt den Code jeder TransportException
# auf Installer::ERROR_TRANSPORT_EXCEPTION = 100 (Netz, DNS, TLS, HTTP-Status).
function Test-ComposerTransportFailure {
    param($Result)
    return ((-not $Result.StartFailed) -and $Result.ExitCode -eq 100)
}

# Die Meldung aus dem umbrochenen Fehlerkasten von Symfony Console: jede
# Inhaltszeile traegt vorn und hinten zwei Leerzeichen, der Umbruch trennt mitten
# im Wort.
function Get-ComposerErrorText {
    param([string[]]$Output = @())
    $text = ''
    $inside = $false
    foreach ($line in @($Output)) {
        $line = [string]$line
        if ($line -match '^In \S+ line \d+:\s*$') { $inside = $true; continue }
        if (-not $inside) { continue }
        if ($line.Trim() -eq '') {
            if ($text -ne '') { break }
            continue
        }
        if (-not $line.StartsWith('  ')) { break }
        $content = $line.Substring(2)
        if ($content.EndsWith('  ')) { $content = $content.Substring(0, $content.Length - 2) }
        $text += $content
    }
    return $text.Trim()
}

# Ergebnis von `composer audit --locked --format=json`. Auditor::audit() kennt nur
# 0 und STATUS_FAILED = 1 und schreibt davor den Bericht; 1 ohne Bericht ist ein
# Abbruch (Antwort kein JSON, Lock fehlt). $Partial ist derselbe Lauf mit
# --ignore-unreachable, nur nach einem Transportfehler: sein Fund zaehlt, sein
# Gruen nie.
function Get-ComposerAuditOutcome {
    param($Result, $Partial = $null)
    if ($Result.StartFailed) { return New-InfraResult (Get-ToolStartFailureDetail $Result) $Result.Output }
    $output = @($Result.Output)
    $source = $Result
    $suffix = ''
    if ((Test-ComposerTransportFailure $Result) -and $null -ne $Partial) {
        $output += @('== zweiter Lauf: --ignore-unreachable, exit ' + $Partial.ExitCode + ' ==') + @($Partial.Output)
        $source = $Partial
        $suffix = ', obwohl eine Advisory-Quelle nicht erreichbar war'
    }
    $report = Get-JsonReport $source.Output
    if ($null -ne $report -and $null -eq $report.PSObject.Properties['advisories']) { $report = $null }
    if ($source.ExitCode -eq 1 -and $null -ne $report) {
        $names = @()
        $counts = @()
        foreach ($field in @('advisories', 'abandoned', 'filter')) {
            $entries = @(Get-JsonEntryNames $report.$field)
            $counts += ('{0} {1}' -f $field, $entries.Count)
            $names += $entries
        }
        return New-FailResult ('composer audit meldet Funde{0}: {1} (Pakete je Art: {2})' -f $suffix, ((@($names | Sort-Object -Unique)) -join ', '), ($counts -join ', ')) $output
    }
    if (Test-ComposerTransportFailure $Result) {
        $reason = Get-ComposerErrorText $Result.Output
        if ($reason -eq '') { $reason = 'ohne Meldung' }
        return New-InfraResult ('Advisory-Quelle nicht erreichbar (composer, exit 100): ' + $reason) $output
    }
    if ($Result.ExitCode -eq 0 -and $null -ne $report) {
        if ($null -ne $report.PSObject.Properties['unreachable-repositories']) {
            return New-InfraResult ('Advisory-Quelle nicht erreichbar: ' + (@($report.'unreachable-repositories') -join '; ')) $output
        }
        return New-PassResult 'keine bekannten Advisories' $output
    }
    $reason = Get-ComposerErrorText $Result.Output
    if ($reason -ne '') { $reason = ': ' + $reason }
    return New-InfraResult ('composer audit ohne Bericht (exit {0}){1}' -f $Result.ExitCode, $reason) $output
}

# Ergebnis von `npm audit --json`: ein Urteil traegt auditReportVersion und
# metadata.vulnerabilities, ein Netz- oder Registryfehler stattdessen message und
# error, beides mit Exit 1.
function Get-NpmAuditOutcome {
    param($Result, [string]$ReportPath)
    if ($Result.StartFailed) { return New-InfraResult (Get-ToolStartFailureDetail $Result) $Result.Output }
    $head = @($Result.Output | Select-Object -First 40)
    $report = Get-JsonReport $Result.Output
    $hasVerdict = $null -ne $report -and $null -ne $report.PSObject.Properties['auditReportVersion'] -and
        $null -ne $report.PSObject.Properties['metadata'] -and $null -ne $report.metadata.vulnerabilities
    if ($hasVerdict -and $Result.ExitCode -eq 0) { return New-PassResult ('keine high/critical-Advisories; Bericht: ' + $ReportPath) }
    if ($hasVerdict -and $Result.ExitCode -eq 1) { return New-FailResult ('npm audit meldet Advisories ab high (Bericht: ' + $ReportPath + ')') $head }
    $reason = ''
    if ($null -ne $report -and $null -ne $report.PSObject.Properties['message']) { $reason = ': ' + [string]$report.message }
    return New-InfraResult ('npm audit ohne Urteil (exit {0}){1} (Bericht: {2})' -f $Result.ExitCode, $reason, $ReportPath) $head
}

# Exitcode, den trivy fuer Funde bekommt (--exit-code). Eigene Fehler, auch ein
# nicht ladbares CVE-Datenbankabbild, enden mit 1 (trivy 0.72.0, gemessen).
# build-offline-bundle.sh benutzt dieselbe Zahl (AdvisoryResults.Tests.ps1).
function Get-TrivyFindingExitCode {
    return 10
}
