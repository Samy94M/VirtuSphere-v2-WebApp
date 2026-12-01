# Dot-sourced check module. Importing defines functions only.

# QL2: Die Ansible-Vertragsskripte fuehren ihre Faelle auf einem begrenzten
# Pool aus (Docker/qa-ansible/contract_cases.py); die Zeilen verschiedener
# Faelle verschraenken sich, und die Ergebnisnummern laufen nicht in Ordnung.
# Ein gruener Schritt muss trotzdem jeden Fall 1..total genau einmal mit RUN
# und genau einmal mit seiner pass-Zeile zeigen, RUN zuerst (A22). Sonst ist
# der Schritt rot: ein Pool, der einen Fall verschluckt, sieht nicht gruen aus.
function Get-ContractCaseProgress {
    param([string[]]$Output = @(), [string]$ResultWord)
    $headerPattern = '^contract cases: (\d+), workers: (\d+)$'
    $header = @(@($Output) | Where-Object { $_ -match $headerPattern })
    if ($header.Count -ne 1) { return @{ Problem = ('{0} Kopfzeilen "contract cases: N, workers: W" statt einer' -f $header.Count) } }
    $null = $header[0] -match $headerPattern
    $total = [int]$Matches[1]
    $workers = [int]$Matches[2]
    if ($total -lt 1) { return @{ Problem = 'keine Faelle (Zero-Match)' } }
    $runAt = @{}
    $doneAt = @{}
    $index = 0
    foreach ($line in @($Output)) {
        $index++
        if (-not ($line -cmatch '^\[(\d+)/(\d+)\] (\S+) ')) { continue }
        $number = [int]$Matches[1]
        $word = $Matches[3]
        if (([int]$Matches[2] -ne $total) -or ($number -lt 1) -or ($number -gt $total)) {
            return @{ Problem = ('Zeile ausserhalb von 1..{0}: {1}' -f $total, $line) }
        }
        if ($word -ceq 'RUN') {
            if ($runAt.ContainsKey($number)) { return @{ Problem = ('Fall {0}/{1} hat zwei RUN-Zeilen' -f $number, $total) } }
            $runAt[$number] = $index
        } elseif ($word -ceq $ResultWord) {
            if ($doneAt.ContainsKey($number)) { return @{ Problem = ('Fall {0}/{1} hat zwei Ergebniszeilen' -f $number, $total) } }
            if (-not $runAt.ContainsKey($number)) { return @{ Problem = ('Fall {0}/{1} meldet sein Ergebnis vor RUN' -f $number, $total) } }
            $doneAt[$number] = $index
        } else {
            return @{ Problem = ('Fall {0}/{1} endet mit "{2}" in einem gruenen Lauf' -f $number, $total, $word) }
        }
    }
    foreach ($number in 1..$total) {
        if (-not ($runAt.ContainsKey($number) -and $doneAt.ContainsKey($number))) {
            return @{ Problem = ('Fall {0}/{1} ohne RUN- und {2}-Zeile' -f $number, $total, $ResultWord) }
        }
    }
    return @{ Problem = $null; Total = $total; Workers = $workers }
}

# QL2: Ein Gate aus mehreren Werkzeugschritten legt die Ausgabe ALLER Schritte
# im Gate-Log ab und nennt im Detail die Dauer je Schritt; vorher landete nur
# das letzte Werkzeugergebnis im Log. Der erste rote Schritt beendet das Gate.
function Invoke-ContractSteps {
    param([object[]]$Steps, [string]$OkDetail)
    $output = @()
    $timings = @()
    foreach ($step in $Steps) {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $r = Invoke-Tool 'docker' $step.Arguments -Live:([bool]$step.Live)
        $watch.Stop()
        $seconds = ([math]::Round($watch.Elapsed.TotalSeconds, 1)).ToString([System.Globalization.CultureInfo]::InvariantCulture)
        $output += ('== {0}: exit {1}, {2}s ==' -f $step.Label, $r.ExitCode, $seconds)
        $output += @($r.Output)
        $timing = '{0} {1}s' -f $step.Label, $seconds
        if (($r.ExitCode -eq 0) -and (-not $r.StartFailed) -and $step.ResultWord) {
            $progress = Get-ContractCaseProgress -Output $r.Output -ResultWord $step.ResultWord
            if ($progress.Problem) {
                return New-FailResult ('{0}: Fortschrittszeilen verletzen A22: {1}' -f $step.Label, $progress.Problem) $output
            }
            $timing = '{0} {1} Faelle {2}s ({3} Arbeiter)' -f $step.Label, $progress.Total, $seconds, $progress.Workers
        }
        $timings += $timing
        $stepOutcome = Format-ToolResult @{ ExitCode = $r.ExitCode; Output = $output; StartFailed = $r.StartFailed } $OkDetail $step.FailDetail
        if ($stepOutcome.class -ne 'pass') {
            $stepOutcome.detail = '{0} [{1}]' -f $stepOutcome.detail, ($timings -join '; ')
            return $stepOutcome
        }
    }
    return New-PassResult ('{0} [{1}]' -f $OkDetail, ($timings -join '; ')) $output
}

# AU9 (W-01): welche Commits das Gate name-denylist prueft.
#   Push in der CI  die gepushte Spanne CI_BEFORE..CI_AFTER, dieselben Werte wie
#                   scripts/select-ci-lane.sh. origin/main ist dort schon der
#                   gepushte Commit, origin/main..HEAD also immer leer.
#   sonst           origin/main..HEAD, die neue Historie vor dem Push.
# Eine leere Spanne oder ein unbekannter Vorgaenger prueft den ganzen Stand. Ohne
# verlaessliche Historie (flacher Checkout, Spanne passt nicht zum Checkout,
# origin/main fehlt) ist das Ergebnis infrastructure_error.
function Get-NameDenylistScope {
    $git = { param([string[]]$GitArguments) Invoke-Tool 'git' (@('-C', $repoRoot) + $GitArguments) }
    $tree = { param([string]$Reason) @{ Outcome = $null; Arguments = @('--tree', 'HEAD'); Label = ('ganzer Stand ({0})' -f $Reason) } }
    $infra = { param([string]$Detail, $Output) @{ Outcome = (New-InfraResult $Detail $Output) } }
    $objectId = '^(?:[0-9a-f]{40}|[0-9a-f]{64})$'
    if ("$env:CI_EVENT_NAME" -ceq 'push') {
        $head = & $git @('rev-parse', '--verify', '--quiet', 'HEAD^{commit}')
        $headId = (@($head.Output) -join '').Trim()
        if ($head.ExitCode -ne 0 -or $headId -cnotmatch $objectId -or "$env:CI_AFTER" -cne $headId) {
            return (& $infra 'CI_AFTER ist nicht der ausgecheckte Stand; die gepushte Spanne ist nicht ableitbar' $head.Output)
        }
        $shallow = & $git @('rev-parse', '--is-shallow-repository')
        if ($shallow.ExitCode -ne 0 -or (@($shallow.Output) -join '').Trim() -cne 'false') {
            return (& $infra 'flacher Checkout; die gepushte Spanne ist nicht vollstaendig (fetch-depth: 0)' $shallow.Output)
        }
        $base = "$env:CI_BEFORE"
        if ($base -cnotmatch $objectId) { return (& $tree 'Vorgaenger ist keine Commit-ID') }
        $known = & $git @('cat-file', '-e', ($base + '^{commit}'))
        if ($known.ExitCode -ne 0) { return (& $tree 'Vorgaenger ist im Checkout unbekannt') }
        $range = $base + '..' + $headId
        $label = $base.Substring(0, 8) + '..' + $headId.Substring(0, 8)
    } else {
        $base = 'origin/main'
        $probe = & $git @('rev-parse', '--verify', '--quiet', ($base + '^{commit}'))
        if ($probe.ExitCode -ne 0) {
            return (& $infra ('Basis {0} fehlt im Repo; ohne sie ist der Bereich nicht ableitbar (git fetch origin)' -f $base) $probe.Output)
        }
        $range = $base + '..HEAD'
        $label = $range
    }
    $count = & $git @('rev-list', '--count', $range, '--')
    $countText = (@($count.Output) -join '').Trim()
    if ($count.ExitCode -ne 0 -or $countText -notmatch '^\d+$') { return (& $infra ('Bereich {0} nicht lesbar' -f $label) $count.Output) }
    if ([int]$countText -eq 0) { return (& $tree ('{0} ohne Commits' -f $label)) }
    return @{ Outcome = $null; Arguments = @('--range', $range); Label = $label }
}

# AU9 (W-08): warum run-pester.ps1 ohne Urteil blieb, aus seiner eigenen
# Ergebniszeile. Nur fuer die Beschriftung; ueber die Klasse entscheidet allein
# der Exitcode. Zeilen der Teile ('[Teil k/K]', 'Pester-Teil k/K') zaehlen nicht.
function Get-RunPesterInfraReasons {
    param([string[]]$Output = @())
    return @(@($Output) | Where-Object { "$_" -match '^\[\d+/\d+\] infrastructure_error (?!Pester-Teil \d)\S' } |
        ForEach-Object { ("$_" -replace '^\[\d+/\d+\] infrastructure_error ', '').Trim() })
}

# AU9 (T-12): die Zaehlerzeile des Pesterlaufs samt Umgebung; leer, wenn keine da ist.
function Get-RunPesterEnvironmentLine {
    param([string[]]$Output = @())
    $lines = @(@($Output) | Where-Object { "$_" -match '^    Pester-Umgebung ' })
    if ($lines.Count -eq 0) { return '' }
    return ("$($lines[-1])".Trim() -replace '^Pester-Umgebung ', '')
}

function Register-FastCheckGates {
    Add-Gate -Name 'compose-config' -Lanes $allLanes -Kind 'container' -Body {
        $r = Invoke-Tool 'docker' @('compose', '--project-directory', $repoRoot, 'config', '--quiet')
        Format-ToolResult $r 'docker-compose.yml valide' 'docker compose config meldet Fehler'
    }

    Add-Gate -Name 'compose-hardening' -Lanes $allLanes -Kind 'container' -Body {
        # Haertungs-Contract (AP8): read_only/cap_drop/cap_add/no-new-privileges/
        # Limits/Healthchecks/service_healthy/tools-Profil/Digest-Pins, semantisch
        # ueber docker compose config. Das Skript liest VIRTUSPHERE_CHECK_ROOT
        # selbst (vererbt sich an den Kindprozess, so beweisen es die Guards).
        $hostExe = 'powershell'
        if ($PSVersionTable.PSEdition -eq 'Core') { $hostExe = 'pwsh' }
        $r = Invoke-Tool $hostExe @('-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-File', (Join-Path $scriptDir 'check-compose-hardening.ps1'))
        if ($r.ExitCode -eq 0) { return New-PassResult 'Container-Haertung, Runtime-Tags und Basis-Digests gepinnt' $r.Output }
        if ($r.ExitCode -eq 2) { return New-InfraResult 'check-compose-hardening: Pruefumgebung unvollstaendig' $r.Output }
        New-FailResult ('Haertungs-Contract verletzt (exit ' + $r.ExitCode + ')') $r.Output
    }

    # C1: php-lint (Container-Weg), phpunit-unit, phpstan und die ansible-*-Gates
    # lesen den geprueften Pruefstand dieses Laufs (Get-FastGateSource,
    # runtime.ps1) statt der 9p-Freigabe des Arbeitsbaums (A26).
    Add-Gate -Name 'php-lint' -Lanes $allLanes -Kind 'container' -Body {
        $r = $null
        $source = $null
        if ((Test-Command 'php') -and $shExe) {
            $r = Invoke-CheckShell 'php-lint-all.sh' @()
        } elseif ((Test-Command 'docker') -and (Test-DockerImage $toolImages.php)) {
            $source = Get-FastGateSource
            if ($source.Outcome) { return $source.Outcome }
            $r = Invoke-Tool 'docker' (@('run', '--rm',
                '-v', ($scriptDir + ':/checker:ro')) + (Get-FastSourceMountArgs $source '/checkroot') + @(
                '-e', 'VIRTUSPHERE_CHECK_ROOT=/checkroot',
                $toolImages.php, 'sh', '/checker/php-lint-all.sh'))
        } else {
            return New-InfraResult 'weder Host-PHP+sh noch Projekt-Image verfuegbar'
        }
        if ($r.ExitCode -eq 9) { return New-InfraResult 'php-lint fand keine Dateien oder kein php (Zero-Match)' $r.Output }
        Add-FastSourceNote (Format-ToolResult $r (@($r.Output) -join '; ') 'php -l meldet Syntaxfehler') $source
    }

    Add-Gate -Name 'phpunit-unit' -Lanes $allLanes -Kind 'container' -Body {
        if (-not (Test-DockerImage $toolImages.php)) { return New-InfraResult ('Projekt-Image {0} fehlt' -f $toolImages.php) }
        $source = Get-FastGateSource
        if ($source.Outcome) { return $source.Outcome }
        $qaAppEnvFile = Get-QaAppEnvFile
        # docker run mit vollem Repo statt exec in den App-Container: die
        # Repo-Level-Contract-Tests (nginx/php-Config) sehen sonst ihre Dateien
        # nicht und wuerden skippen; die Fast-Lane laeuft ohne Skips. Das Repo
        # ist der Pruefstand dieses Laufs, beschreibbar wie bei phpunit-full,
        # weil Docker darin die Mountpunkte fuer tmpfs und .env anlegt.
        $r = Invoke-Tool 'docker' (@('run', '--rm') + (Get-FastSourceMountArgs $source '/repo' -Writable) + @('-w', '/repo/Docker/WebAPI',
            '-v', (($artifactDir -replace '\\', '/') + ':/qa-evidence'),
            '--tmpfs', '/repo/Docker/WebAPI/var:mode=1777', '--tmpfs', '/repo/Docker/WebAPI/logs:mode=1777',
            '-v', ($qaAppEnvFile + ':/repo/.env:ro'), '-v', ($qaAppEnvFile + ':/repo/Docker/WebAPI/.env:ro'),
            $toolImages.php, 'php', 'vendor/bin/phpunit', '--testsuite', 'unit', '--fail-on-skipped', '--fail-on-empty-test-suite',
            '--log-junit', '/qa-evidence/phpunit-unit.xml'))
        Add-FastSourceNote (Format-PhpUnitResult $r (Join-Path $artifactDir 'phpunit-unit.xml') 'Unit/Static-Suite gruen (ohne Skips)' 'PHPUnit Unit/Static rot oder geskippt') $source
    }

    Add-Gate -Name 'phpstan' -Lanes $allLanes -Kind 'container' -Body {
        if (-not (Test-DockerImage $toolImages.php)) { return New-InfraResult ('weder Container {0} noch Image {1} verfuegbar' -f $phpContainer, $toolImages.php) }
        $source = Get-FastGateSource
        if ($source.Outcome) { return $source.Outcome }
        # Ergebniscache je Checkout ausserhalb der Release-Lane, unter flock
        # (Get-PhpStanCacheSetup, runtime.ps1). Der Pruefstand ist
        # schreibgeschuetzt; PHPStan braucht weder .env noch var/ oder logs/.
        # Zwei Configs mit eigenem Level (ADR-0015, Amendment 30.11.2026); beide
        # laufen immer, ein Rot der ersten verdeckt keins der zweiten.
        $runs = @()
        foreach ($config in Get-PhpStanConfigs) {
            $cache = Get-PhpStanCacheSetup -Lane $Lane -Config $config.Name
            if ($cache.Outcome) { return $cache.Outcome }
            $r = Invoke-AppComposer @('run', $config.Script, '--', '-vv') -Mounts ((Get-FastSourceMountArgs $source '/repo') + $cache.Mounts) -Command $cache.Command
            if ($null -eq $r) { return New-InfraResult ('weder Container {0} noch Image {1} verfuegbar' -f $phpContainer, $toolImages.php) }
            $runs += @{ Config = $config; Result = $r; State = (Get-PhpStanCacheState -Output $r.Output -Mode $cache.Mode) }
        }
        $merged = Merge-PhpStanRuns $runs
        Add-FastSourceNote (Format-ToolResult $merged.Result ('PHPStan gruen (Baseline-Ratchet); ' + $merged.Detail) ('PHPStan meldet neue Befunde; ' + $merged.Detail)) $source
    }

    Add-Gate -Name 'composer-validate' -Lanes $allLanes -Kind 'container' -Body {
        $v = Invoke-AppComposer @('validate', '--strict', '--no-check-publish')
        if ($null -eq $v) { return New-InfraResult ('weder Container {0} noch Image {1} verfuegbar' -f $phpContainer, $toolImages.php) }
        if ($v.ExitCode -ne 0) { return New-FailResult 'composer validate --strict rot' $v.Output }
        $p = Invoke-AppComposer @('check-platform-reqs')
        Format-ToolResult $p 'composer.json valide, Plattform-Anforderungen erfuellt' 'composer check-platform-reqs rot'
    }

    Add-Gate -Name 'composer-audit' -Lanes $allLanes -Kind 'container' -Network $true -Advisory $true -Body {
        # Das Urteil kommt aus dem JSON-Bericht, nie aus dem Exitcode allein
        # (Get-ComposerAuditOutcome, advisory-results.ps1).
        $auditArguments = @('audit', '--locked', '--format=json')
        $r = Invoke-AppComposer $auditArguments -Utf8
        if ($null -eq $r) { return New-InfraResult ('weder Container {0} noch Image {1} verfuegbar' -f $phpContainer, $toolImages.php) }
        # Faellt eine Quelle aus, bricht Composer ab, bevor es Funde der uebrigen
        # zeigt. Der zweite Lauf ueberspringt sie und kann nur aus
        # infrastructure_error ein fail machen, nie ein pass: allein waere er
        # ohne Netz gruen (gemessen, Exit 0).
        $partial = $null
        if (Test-ComposerTransportFailure $r) { $partial = Invoke-AppComposer ($auditArguments + @('--ignore-unreachable')) -Utf8 }
        Get-ComposerAuditOutcome $r $partial
    }

    Add-Gate -Name 'lang-parity' -Lanes $allLanes -Kind 'native' -Body {
        $r = Invoke-CheckPhp 'lang-audit.php' @('--ci')
        if ($null -eq $r) { return New-InfraResult 'weder Host-PHP noch Projekt-Image verfuegbar' }
        Format-ToolResult $r 'DE/EN-Paritaet, Placeholder, Anfuehrungszeichen, Strich und Umlaute sauber' 'Lang-Audit meldet Befunde im Sprachkatalog'
    }

    Add-Gate -Name 'enum-sync' -Lanes $allLanes -Kind 'native' -Body {
        $r = Invoke-CheckShell 'check-enum-sync.sh' @('--ci')
        if ($null -eq $r) { return New-InfraResult 'kein sh verfuegbar (Git Bash oder Docker noetig)' }
        Format-ToolResult $r 'ENUM-Spiegel synchron' 'ENUM-SSoT-Drift'
    }

    Add-Gate -Name 'php-version-sync' -Lanes $allLanes -Kind 'native' -Body {
        $r = Invoke-CheckShell 'check-php-version-sync.sh' @('--ci')
        if ($null -eq $r) { return New-InfraResult 'kein sh verfuegbar (Git Bash oder Docker noetig)' }
        Format-ToolResult $r 'PHP-Version ueberall synchron' 'PHP-Version-Drift'
    }

    Add-Gate -Name 'version-sync' -Lanes $allLanes -Kind 'native' -Body {
        $r = Invoke-CheckShell 'check-version-sync.sh' @('--ci')
        if ($null -eq $r) { return New-InfraResult 'kein sh verfuegbar (Git Bash oder Docker noetig)' }
        Format-ToolResult $r 'Release-Nummer ueberall synchron' 'Release-Nummer-Drift'
    }

    Add-Gate -Name 'bounds-sync' -Lanes $allLanes -Kind 'native' -Body {
        $r = Invoke-CheckPhp 'check-bounds-sync.php' @('--ci')
        if ($null -eq $r) { return New-InfraResult 'weder Host-PHP noch Projekt-Image verfuegbar' }
        Format-ToolResult $r 'keine ausgeschriebenen Grenzwerte' 'Grenzwert-Drift in Portal-Texten'
    }

    Add-Gate -Name 'file-size' -Lanes $allLanes -Kind 'native' -Body {
        $r = Invoke-CheckPhp 'check-file-size.php' @('--ci')
        if ($null -eq $r) { return New-InfraResult 'weder Host-PHP noch Projekt-Image verfuegbar' }
        Format-ToolResult $r 'ADR-0006-Budget eingehalten' 'PHP-Datei ueber Budget oder Ausnahme veraltet'
    }

    # Etappe 10C: persistierte Ereignisse haben genau einen Owner. Der Guard findet
    # freie Producer, unbekannte Codes, Registry-Umgehungen, verbotene Kontextfelder,
    # wiedereingefuehrte Freitextsinks und Token-faehige Logsignaturen.
    Add-Gate -Name 'audit-contract' -Lanes $allLanes -Kind 'native' -Body {
        $r = Invoke-CheckPhp 'check-audit-contract.php' @('--ci')
        if ($null -eq $r) { return New-InfraResult 'weder Host-PHP noch Projekt-Image verfuegbar' }
        Format-ToolResult $r 'Audit-SSoT eingehalten' 'Auditproducer ausserhalb der Registry'
    }

    Add-Gate -Name 'doc-hygiene' -Lanes $allLanes -Kind 'native' -Body {
        $r = Invoke-CheckShell 'check-doc-hygiene.sh' @('--ci')
        if ($null -eq $r) { return New-InfraResult 'kein sh verfuegbar (Git Bash oder Docker noetig)' }
        Format-ToolResult $r 'Agenten-Dokus sauber' 'Doku-Hygiene verletzt'
    }

    Add-Gate -Name 'doc-semantics' -Lanes $allLanes -Kind 'native' -Body {
        $r = Invoke-CheckShell 'check-doc-semantics.sh' @('--ci')
        if ($null -eq $r) { return New-InfraResult 'kein sh verfuegbar (Git Bash oder Docker noetig)' }
        Format-ToolResult $r 'Betriebsdoku ohne veraltbare Staende' 'Doku behauptet einen veralteten Stand'
    }

    # B1: CHANGELOG und Register nur als Fragmente je Paket. Der Waechter leitet
    # aus Git ab, was seit dem letzten Release-Commit und seit dem Archiv-Commit
    # neu ist; ohne Git oder mit flachem Klon meldet er [doc-fragments.no-git].
    Add-Gate -Name 'doc-fragments' -Lanes $allLanes -Kind 'native' -Body {
        $r = Invoke-CheckShell 'check-doc-fragments.sh' @('--ci')
        if ($null -eq $r) { return New-InfraResult 'kein sh verfuegbar (Git Bash oder Docker noetig)' }
        if ((@($r.Output) -join ' ') -match '\[doc-fragments\.no-git\]') { return New-InfraResult 'Fragment-Waechter ohne Git-Historie' $r.Output }
        Format-ToolResult $r 'CHANGELOG und Register nur als Fragmente' 'neuer Eintrag am alten Ort oder kaputtes Fragment'
    }

    # NS3/W3B: Namensschutz ueber jeden Commit, den ein Merge oder Push nach main
    # mitbringt: Nachricht, hinzugefuegte Zeilen und Dateinamen, auch ein spaeter
    # wieder entfernter Wert. Welche Spanne das ist, sagt Get-NameDenylistScope.
    # Dieselbe Pruefung wie die Hooks, dazu fuer Commits, die nie einen Hook sahen.
    # Kein Docker-Fallback: im Tooling-Container fehlen Repo-Historie und
    # Musterliste neben dem Skript. Exit 2 (Liste fehlt oder ist ungueltig) ist
    # rot: die Musterliste ist getrackt, und das Skript schliesst bewusst ab.
    Add-Gate -Name 'name-denylist' -Lanes $allLanes -Kind 'native' -Body {
        if (-not $shExe) { return New-InfraResult 'kein sh verfuegbar (Git Bash noetig)' }
        if (-not (Test-Command 'git')) { return New-InfraResult 'git nicht gefunden' }
        $scope = Get-NameDenylistScope
        if ($scope.Outcome) { return $scope.Outcome }
        Push-Location -LiteralPath $repoRoot
        try {
            $r = Invoke-CheckShell 'check-name-denylist.sh' $scope.Arguments
        } finally {
            Pop-Location
        }
        if ($r.StartFailed) { return New-InfraResult (Get-ToolStartFailureDetail $r) $r.Output }
        # Ohne Ergebniszeile ueber mindestens einen Commit oder eine Datei kein Gruen.
        $last = @($r.Output | Where-Object { $_ -match '^[1-9]\d* (von \d+ )?Commit\(s\)|^Stand .* [1-9]\d* Datei\(en\)' } | Select-Object -Last 1)
        $summary = if ($last.Count -gt 0) { $last[0].Trim() } else { '' }
        switch ($r.ExitCode) {
            0 {
                if ($summary -eq '') { return New-InfraResult ('{0}: Namensschutz ohne Ergebniszeile (Zero-Match)' -f $scope.Label) $r.Output }
                return New-PassResult ('{0}: {1}' -f $scope.Label, $summary) $r.Output
            }
            1 { return New-FailResult ('{0}: {1} Wert ersetzen, Commit neu schreiben' -f $scope.Label, $summary) $r.Output }
            2 { return New-FailResult 'Musterliste oder private Namensliste fehlt oder ist ungueltig (fail closed)' $r.Output }
            default { return New-InfraResult ('Namensschutz ohne Ergebnis (exit {0})' -f $r.ExitCode) $r.Output }
        }
    }

    # AU9 (W-05): Die Release-Lane laeuft auf sauberem Baum; --worktree saehe dort
    # keine Datei. Sie prueft deshalb alle PHP-Dateien (--tree), die anderen Lanes
    # die geaenderten des Arbeitsbaums (die gepushte Spanne prueft ci.yml).
    Add-Gate -Name 'csp-patterns' -Lanes $allLanes -Kind 'native' -Body {
        $mode = if ($Lane -eq 'Release') { '--tree' } else { '--worktree' }
        $r = Invoke-CheckShell 'lint-csp-patterns.sh' @($mode)
        if ($null -eq $r) { return New-InfraResult 'kein sh verfuegbar (Git Bash oder Docker noetig)' }
        if ($r.StartFailed) { return New-InfraResult (Get-ToolStartFailureDetail $r) $r.Output }
        $unread = @($r.Output | Where-Object { $_ -match '\[csp\.(no-git|git-error|scan-error|zero-match)\]' })
        if ($unread.Count -gt 0) { return New-InfraResult ('CSP-Scan ohne Ergebnis: ' + $unread[0]) $r.Output }
        $count = @($r.Output | Where-Object { $_ -match '^\d+ PHP-Datei\(en\) geprueft' } | Select-Object -Last 1)
        $scanned = if ($count.Count -gt 0) { $count[0].Trim() } else { '' }
        if ($r.ExitCode -eq 0) {
            if ($scanned -eq '') { return New-InfraResult 'CSP-Scan ohne Zahl der geprueften Dateien' $r.Output }
            $warnCount = @($r.Output | Where-Object { $_ -match '^WARN:' }).Count
            return New-PassResult ("{0}, keine harten CSP-Befunde ({1} Warnung(en))" -f $scanned, $warnCount) $r.Output
        }
        return New-FailResult ('harte CSP-Pattern-Befunde ({0})' -f $(if ($scanned) { $scanned } else { $mode })) $r.Output
    }

    Add-Gate -Name 'js-syntax' -Lanes $allLanes -Kind 'native' -Body {
        if (-not (Test-Command 'node')) { return New-InfraResult 'node nicht gefunden' }
        $assets = Join-Path (Join-Path (Join-Path (Join-Path $repoRoot 'Docker') 'WebAPI') 'portal') 'assets'
        $files = @(Get-ChildItem -Path $assets -Filter '*.js' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        if ($files.Count -eq 0) { return New-InfraResult 'keine Portal-JS-Dateien gefunden (Zero-Match)' }
        $bad = @()
        foreach ($f in $files) {
            $r = Invoke-Tool 'node' @('--check', $f)
            if ($r.ExitCode -ne 0) { $bad += $r.Output }
        }
        if ($bad.Count -gt 0) { return New-FailResult 'node --check meldet Syntaxfehler' $bad }
        New-PassResult ("{0} Portal-Skript(e) syntaktisch sauber" -f $files.Count)
    }

    Add-Gate -Name 'portal-assets-vendor-free' -Lanes $allLanes -Kind 'native' -Body {
        # Die Advisory-Gates sehen nur Pakete mit Lockdatei. Eine in
        # portal/assets abgelegte Bibliothek waere fuer composer-audit,
        # npm-audit und dependency-osv unsichtbar (DG1, Bericht F9.4); der Guard
        # haelt die Annahme "kein Fremd-JS/CSS" als Vertrag fest.
        $hostExe = 'powershell'
        if ($PSVersionTable.PSEdition -eq 'Core') { $hostExe = 'pwsh' }
        $r = Invoke-Tool $hostExe @('-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-File', (Join-Path $scriptDir 'check-portal-assets-vendor-free.ps1'))
        if ($r.StartFailed) { return New-InfraResult (Get-ToolStartFailureDetail $r) $r.Output }
        if ($r.ExitCode -eq 2) { return New-InfraResult 'portal/assets fehlt oder ohne JS/CSS (Zero-Match)' $r.Output }
        Format-ToolResult $r 'Portal-Assets ohne Fremdbibliothek' 'Fremdcode unter portal/assets ohne Lock und Advisory-Pruefung'
    }

    Add-Gate -Name 'powershell-syntax' -Lanes $allLanes -Kind 'native' -Body {
        $files = Get-CheckFiles @('*.ps1', '*.psm1', '*.psd1')
        if ($files.Count -eq 0) { return New-InfraResult 'keine PowerShell-Dateien gefunden (Zero-Match)' }
        $bad = @()
        foreach ($f in $files) {
            $tokens = $null
            $parseErrors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$tokens, [ref]$parseErrors)
            if ($parseErrors -and $parseErrors.Count -gt 0) {
                foreach ($e in $parseErrors) { $bad += ('{0}:{1} {2}' -f $f, $e.Extent.StartLineNumber, $e.Message) }
            }
        }
        if ($bad.Count -gt 0) { return New-FailResult 'PowerShell-Parserfehler' $bad }
        New-PassResult ("{0} PowerShell-Datei(en) geparst" -f $files.Count)
    }

    Add-Gate -Name 'powershell-tests' -Lanes $allLanes -Kind 'native' -Body {
        $hostExe = 'powershell'
        if ($PSVersionTable.PSEdition -eq 'Core') { $hostExe = 'pwsh' }
        # Pester can run for minutes. Stream each child line while retaining the
        # complete output for the gate artifact and exit-code classification.
        $r = Invoke-Tool $hostExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $scriptDir 'run-pester.ps1')) -Live
        # Die Klasse kommt aus dem Exitcode von run-pester.ps1 (3 = ohne Urteil),
        # niemals aus einem Textmuster: der CI-Lauf 2026-07-16 klassifizierte 44
        # rote Tests als "Module fehlen", weil ein Testname das Wort "fehlt"
        # enthielt. Den Grund nennt die Ergebniszeile des Runners selbst (AU9).
        $reasons = @(Get-RunPesterInfraReasons $r.Output)
        if (-not $r.StartFailed -and $r.ExitCode -eq 3) {
            $reason = if ($reasons.Count -gt 0) { $reasons -join '; ' } else { 'run-pester.ps1 nannte keinen Grund' }
            return New-InfraResult ('PowerShell-Pruefungen ohne Urteil: ' + $reason) $r.Output
        }
        $counts = Get-RunPesterEnvironmentLine $r.Output
        $okDetail = 'PSScriptAnalyzer und Pester gruen'
        if ($counts -ne '') { $okDetail += ' (' + $counts + ')' }
        $failDetail = 'PowerShell-Pruefungen rot'
        if ($reasons.Count -gt 0) { $failDetail += ', dazu ohne Urteil: ' + ($reasons -join '; ') }
        Format-ToolResult $r $okDetail $failDetail
    }

    Add-Gate -Name 'yaml-lint' -Lanes $allLanes -Kind 'container' -Body {
        $files = Get-CheckFiles @('*.yml', '*.yaml')
        if ($files.Count -eq 0) { return New-InfraResult 'keine YAML-Dateien gefunden (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.yamllint)) {
            if ($NoNetwork) { return New-InfraResult ('Tool-Image {0} fehlt lokal (NoNetwork: kein Pull)' -f $toolImages.yamllint) }
        }
        $rel = ConvertTo-RepoRelative $files
        # new-lines deaktiviert: die Zeilenenden haengen am Checkout (CRLF unter
        # Windows via .gitattributes/autocrlf), nicht am Dateiinhalt.
        $dockerArgs = @('run', '--rm', '-v', ($repoRoot + ':/data:ro'), '-w', '/data', $toolImages.yamllint,
            '-s', '-d', '{extends: relaxed, rules: {line-length: disable, new-lines: disable}}') + $rel
        $r = Invoke-Tool 'docker' $dockerArgs
        if ($r.ExitCode -gt 1 -and (@($r.Output) -join ' ') -match 'pull|not found|no such') {
            return New-InfraResult ('Tool-Image {0} nicht verfuegbar' -f $toolImages.yamllint) $r.Output
        }
        Format-ToolResult $r ("{0} YAML-Datei(en) sauber" -f $rel.Count) 'yamllint meldet Befunde'
    }

    Add-Gate -Name 'actionlint' -Lanes $allLanes -Kind 'container' -Body {
        $wfDir = Join-Path (Join-Path $repoRoot '.github') 'workflows'
        if (-not (Test-Path $wfDir)) { return New-InfraResult 'kein .github/workflows unter dem Pruef-Root (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.actionlint)) {
            if ($NoNetwork) { return New-InfraResult ('Tool-Image {0} fehlt lokal (NoNetwork: kein Pull)' -f $toolImages.actionlint) }
        }
        $r = Invoke-Tool 'docker' @('run', '--rm', '-v', ($repoRoot + ':/repo:ro'), '-w', '/repo', $toolImages.actionlint)
        if ($r.ExitCode -gt 1 -and (@($r.Output) -join ' ') -match 'pull|not found|no such') {
            return New-InfraResult ('Tool-Image {0} nicht verfuegbar' -f $toolImages.actionlint) $r.Output
        }
        Format-ToolResult $r 'GitHub-Workflows sauber' 'actionlint meldet Befunde'
    }

    # Ein eigenes Gate ansible-syntax (ansible-playbook --syntax-check je Playbook)
    # entfiel mit C2 (R2, Nutzerentscheid 08.11.2026): ansible-lint --strict fuehrt
    # den Syntaxcheck selbst aus und wurde per Mutation bei YAML-Fehler und
    # unbekanntem Play-Schluesselwort rot (docs/register/2026-11-08-C2.md).
    Add-Gate -Name 'ansible-lint' -Lanes $allLanes -Kind 'container' -Body {
        if (-not (Test-Path (Join-Path $repoRoot 'Ansible'))) { return New-InfraResult 'kein Ansible/ unter dem Pruef-Root (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.ansible)) {
            return New-InfraResult ('QA-Ansible-Image {0} fehlt (docker build -f Docker/qa-ansible/Dockerfile -t virtusphere-qa-ansible:latest .)' -f $toolImages.ansible)
        }
        $source = Get-FastGateSource
        if ($source.Outcome) { return $source.Outcome }
        $r = Invoke-Tool 'docker' (@('run', '--rm') + (Get-FastSourceMountArgs $source '/repo') + @('-w', '/repo', $toolImages.ansible, 'ansible-lint', '--strict', 'Ansible/'))
        Add-FastSourceNote (Format-ToolResult $r 'ansible-lint --strict sauber' 'ansible-lint meldet Befunde') $source
    }

    Add-Gate -Name 'ansible-module-contract' -Lanes $allLanes -Kind 'container' -Body {
        # ansible-lint (mit Syntaxcheck) liest die Playbooks, ruft aber
        # kein Modul auf. Genau dort lag der Befund: jedes benutzte community.vmware-
        # Modul importiert vmware_rest_client, der ohne die Python-Bibliothek
        # `requests` abbricht - und die stand weder in der QA-Toolchain noch in den
        # dokumentierten Host-Voraussetzungen. Auf einem nach Doku aufgesetzten
        # Ansible-Host war damit der komplette ESXi-Teil funktionslos, waehrend
        # ansible-lint --strict gruen meldete. Sechs der sieben Inventar-Abfragen
        # laufen unter ignore_errors und haetten "0 Datastores" gemeldet.
        #
        # Dieses Gate ruft jedes Modul mit gueltigen Argumenten gegen 127.0.0.1:443:
        # der Verbindungsfehler ist der Gutfall, eine fehlende Bibliothek, ein
        # Argumentfehler oder ein verschwundenes Modul sind Befunde. Dazu haelt es die
        # Deprecations der INSTALLIERTEN Collection gegen die eingecheckte Liste,
        # damit eine Frist im Repo steht, ohne dass Prosa sie spiegeln muss.
        $contract = Join-Path $repoRoot 'Docker/qa-ansible/module-contract.sh'
        if (-not (Test-Path $contract)) { return New-InfraResult 'Docker/qa-ansible/module-contract.sh fehlt unter dem Pruef-Root (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.ansible)) {
            return New-InfraResult ('QA-Ansible-Image {0} fehlt (docker build -f Docker/qa-ansible/Dockerfile -t virtusphere-qa-ansible:latest .)' -f $toolImages.ansible)
        }
        $source = Get-FastGateSource
        if ($source.Outcome) { return $source.Outcome }
        $r = Invoke-Tool 'docker' (@('run', '--rm') + (Get-FastSourceMountArgs $source '/repo') + @('-w', '/repo',
            $toolImages.ansible, 'sh', '/repo/Docker/qa-ansible/module-contract.sh'))
        Add-FastSourceNote (Format-ToolResult $r 'Module und vollstaendiger Collection-Lock stimmen' 'Modul- oder Collection-Lock-Vertrag verletzt') $source
    }

    Add-Gate -Name 'ansible-powercycle-selection' -Lanes $allLanes -Kind 'container' -Body {
        # Wen der Power-Cycle schalten darf, ist reine Jinja-Filterei und damit ohne
        # ESXi-Host beweisbar: das Fixture-Playbook rechnet die ZEICHENGLEICHEN
        # Ketten des Produktions-Playbooks (PowercyclePlaybookContractTest pinnt
        # beide aufeinander) gegen an/aus/suspendiert, fehlendes needs_mac, leere
        # Eingaben und zwei kaputte Modulantwort-Formen und assertet die
        # dokumentierte Auswahl. Der erste Lauf fand einen echten Fehlschluss: ein
        # dotted selectattr WIRFT auf einer Antwort ohne das Attribut, statt sie zu
        # filtern - deshalb prueft der Wachhund im Playbook mit map+default VOR der
        # Auswahl.
        $fixture = Join-Path $repoRoot 'Docker/qa-ansible/powercycle-selection-fixtures.yml'
        if (-not (Test-Path $fixture)) { return New-InfraResult 'powercycle-selection-fixtures.yml fehlt unter dem Pruef-Root (Zero-Match)' }
        # K4a: Export, Start und Autostart ueberstehen einen kurzen ESXi-Aussetzer
        # (bis zu drei Wiederholungen je Aufruf, RETRY-Zeile mit Ursache) und
        # schreiben je VM ihre [n/total]-Zeilen. Dieselbe Stellvertreter-Technik
        # wie beim Ablauf: die Produktions-Playbooks laufen gegen einen geskripteten Host.
        $retry = Join-Path $repoRoot 'Docker/qa-ansible/esxi-step-retry-contract.py'
        if (-not (Test-Path $retry)) { return New-InfraResult 'esxi-step-retry-contract.py fehlt unter dem Pruef-Root (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.ansible)) {
            return New-InfraResult ('QA-Ansible-Image {0} fehlt (docker build -f Docker/qa-ansible/Dockerfile -t virtusphere-qa-ansible:latest .)' -f $toolImages.ansible)
        }
        $source = Get-FastGateSource
        if ($source.Outcome) { return $source.Outcome }
        # Die Arbeiterzahl der Vertragsskripte (QL2) reicht der Runner aus der
        # Host-Umgebung durch; ungesetzt gilt der Standard des Skripts.
        $container = @('run', '--rm') + (Get-FastSourceMountArgs $source '/repo') + @('-w', '/repo', '-e', 'VIRTUSPHERE_QA_CONTRACT_WORKERS', $toolImages.ansible)
        Add-FastSourceNote -Source $source -Outcome (Invoke-ContractSteps -OkDetail 'Powercycle-Auswahl, Powercycle-Ablauf und Wiederholung von Export, Start und Autostart bewiesen' -Steps @(
            @{ Label = 'Auswahl'; FailDetail = 'Powercycle-Auswahl weicht vom Vertrag ab'
               Arguments = $container + @('ansible-playbook', '/repo/Docker/qa-ansible/powercycle-selection-fixtures.yml') },
            @{ Label = 'Ablauf'; FailDetail = 'Powercycle-Ablauf weicht vom Vertrag ab'; Live = $true; ResultWord = 'pass'
               Arguments = $container + @('python', '/repo/Docker/qa-ansible/powercycle-sequence-contract.py') },
            @{ Label = 'Wiederholung'; FailDetail = 'Export-, Start- oder Autostart-Wiederholung weicht vom Vertrag ab'; Live = $true; ResultWord = 'pass'
               Arguments = $container + @('python', '/repo/Docker/qa-ansible/esxi-step-retry-contract.py') }
        ))
    }

    Add-Gate -Name 'ansible-create-async' -Lanes $allLanes -Kind 'container' -Body {
        # Die Async-Naht des per-VM-Create ohne ESXi: ein Start mit poll 0 gibt
        # eine wiederauffindbare Job-ID zurueck, eine eigene spaetere Abfrage
        # findet sie im dedizierten Verzeichnis, meldet erst laufend und dann
        # fertig, und der gezielte Cleanup entfernt genau diese eine
        # Statusdatei. Statt vmware_guest laeuft ein sleep: die Naht gehoert
        # ansible-core, nicht der Collection.
        #
        # Der wichtigste Fall ist der unangenehme: eine unbekannte Job-ID
        # antwortet mit finished=1 und, unter failed_when: false, mit
        # failed=false. Ein verlorener Job saehe damit aus wie ein fertiger,
        # weshalb das Status-Playbook seine Unterscheidung auf die Anwesenheit
        # der Statusdatei stuetzt. Die Fixture pinnt beides.
        $fixture = Join-Path $repoRoot 'Docker/qa-ansible/create-async-fixtures.yml'
        $contract = Join-Path $repoRoot 'Docker/qa-ansible/create-async-contract.py'
        if (-not (Test-Path $fixture)) { return New-InfraResult 'create-async-fixtures.yml fehlt unter dem Pruef-Root (Zero-Match)' }
        if (-not (Test-Path $contract)) { return New-InfraResult 'create-async-contract.py fehlt unter dem Pruef-Root (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.ansible)) {
            return New-InfraResult ('QA-Ansible-Image {0} fehlt (docker build -f Docker/qa-ansible/Dockerfile -t virtusphere-qa-ansible:latest .)' -f $toolImages.ansible)
        }
        $source = Get-FastGateSource
        if ($source.Outcome) { return $source.Outcome }
        $container = @('run', '--rm') + (Get-FastSourceMountArgs $source '/repo') + @('-w', '/repo', '-e', 'VIRTUSPHERE_QA_CONTRACT_WORKERS', $toolImages.ansible)
        Add-FastSourceNote -Source $source -Outcome (Invoke-ContractSteps -OkDetail 'Async-Start, Produktionsstatus, Ergebniswahrheit und Cleanup bewiesen' -Steps @(
            @{ Label = 'Create-Async'; FailDetail = 'Async-Vertrag des per-VM-Create verletzt'; Live = $true; ResultWord = 'PASS'
               Arguments = $container + @('python3', '/repo/Docker/qa-ansible/create-async-contract.py', '/repo') }
        ))
    }

    Add-Gate -Name 'ansible-output-buffering' -Lanes $allLanes -Kind 'container' -Body {
        # Warum ein Gate fuer eine Umgebungsvariable: Der Create-Auftrag vom
        # 13.08.2026 endete mit "no output for 1800 seconds", waehrend vierzehn
        # von fuenfzehn VMs auf ESXi entstanden. Nicht der Task war zu Ende,
        # sondern der Ausgabestrom: Python puffert stdout blockweise, sobald er
        # kein Terminal ist, und der Worker liest ueber eine SSH-Pipe. Ein
        # Fortschrittsmarker im Playbook repariert das nicht, solange die Zeile
        # im Puffer steht.
        #
        # Die Probe misst deshalb Ankunftszeiten, nicht Text, und misst BEIDE
        # Faelle. Der Kontrollfall ohne PYTHONUNBUFFERED muss das Puffern
        # weiterhin zeigen; ohne ihn liesse eine Laufzeit, die ohnehin nie
        # puffert, jede Unbuffered-Behauptung durchgehen und das Gate bewachte
        # nichts. Sie braucht kein ESXi und kein Netz, nur die drei sleep-Items
        # der Fixture.
        $probe = Join-Path $repoRoot 'Docker/qa-ansible/output-buffering-probe.py'
        if (-not (Test-Path $probe)) { return New-InfraResult 'output-buffering-probe.py fehlt unter dem Pruef-Root (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.ansible)) {
            return New-InfraResult ('QA-Ansible-Image {0} fehlt (docker build -f Docker/qa-ansible/Dockerfile -t virtusphere-qa-ansible:latest .)' -f $toolImages.ansible)
        }
        $source = Get-FastGateSource
        if ($source.Outcome) { return $source.Outcome }
        $r = Invoke-Tool 'docker' (@('run', '--rm') + (Get-FastSourceMountArgs $source '/repo') + @('-w', '/repo',
            $toolImages.ansible, 'python3', '/repo/Docker/qa-ansible/output-buffering-probe.py'))
        if ($r.ExitCode -eq 2) { return New-InfraResult 'Buffering-Probe ohne brauchbare Umgebung (Fixture/ansible-playbook)' $r.Output }
        Add-FastSourceNote (Format-ToolResult $r 'Ausgabe kommt ohne PYTHONUNBUFFERED gesammelt, mit ihr laufend' 'Buffering-Vertrag der Playbookausgabe verletzt') $source
    }

    Add-Gate -Name 'ansible-vars-files-lifetime' -Lanes $allLanes -Kind 'container' -Body {
        # K21 loescht accounts.yml (ESXi-Passwort) an jedem Auftragsende, auch
        # unter einem Schritt, der nicht zurueckgemeldet hat. Die erste
        # Begruendung ("vars_files beim Play-Start gelesen") hat die
        # Astra-Pruefung vom 12.10.2026 widerlegt. Zulaessig ist das Loeschen nur
        # wegen zweier Tatsachen der Ansible-Laufzeit, die diese Probe misst:
        # vars_files wird je Task neu gelesen (fehlt die Datei, sind die Werte
        # ab dem naechsten Task undefiniert, auch im always), und ein Playbook
        # ohne lesenden Kanal endet an seiner naechsten Ausgabe. Ein
        # Ansible-Update kann beides lautlos aendern; dann ist die Begruendung im
        # Amendment ADR-0041 neu zu lesen, nicht die Probe.
        #
        # Jeder Fall hat seinen Kontrollfall (ohne Loeschen liest das Playbook
        # den Wert, mit Leser erreicht es den Marker). Ohne ihn bewiese ein
        # Playbook, das ohnehin nie liest, gar nichts. Kein ESXi, kein Netz.
        $probe = Join-Path $repoRoot 'Docker/qa-ansible/vars-files-lifetime-probe.py'
        if (-not (Test-Path $probe)) { return New-InfraResult 'vars-files-lifetime-probe.py fehlt unter dem Pruef-Root (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.ansible)) {
            return New-InfraResult ('QA-Ansible-Image {0} fehlt (docker build -f Docker/qa-ansible/Dockerfile -t virtusphere-qa-ansible:latest .)' -f $toolImages.ansible)
        }
        $source = Get-FastGateSource
        if ($source.Outcome) { return $source.Outcome }
        $r = Invoke-Tool 'docker' (@('run', '--rm', '--network', 'none') + (Get-FastSourceMountArgs $source '/repo') + @('-w', '/repo',
            $toolImages.ansible, 'python3', '/repo/Docker/qa-ansible/vars-files-lifetime-probe.py'))
        if ($r.ExitCode -eq 2) { return New-InfraResult 'vars_files-Probe ohne brauchbare Umgebung (Fixture, ansible-playbook oder Kontrollfall)' $r.Output }
        Add-FastSourceNote (Format-ToolResult $r 'vars_files je Task gelesen, Playbook ohne Leser endet vor dem naechsten Task' 'Grundlage des Loeschens von accounts.yml verletzt') $source
    }

    Add-Gate -Name 'host-secret-cleanup' -Lanes $allLanes -Kind 'container' -Body {
        # K21-F (Entscheidung 5): der Ansible-Host raeumt verwaiste accounts.yml
        # (ESXi-Passwort) per systemd-Timer auf. Alter, Eigentuemer,
        # Verknuepfungen, Sperre, Tiefe, Root-Abbruch und der Installer werden in
        # einem Debian-Container gegen echte Dateien geprueft, ohne Netz und ohne
        # Host. Jede Regel hat einen Kontrollfall: der positive Fall (alt, eigen,
        # ungesperrt) muss entfernt werden, sonst wuerden die Behalte-Faelle auch
        # bei einem Lauf ohne Wirkung gruen.
        $probe = Join-Path $repoRoot 'tests/host-cleanup/host-cleanup-probe.sh'
        if (-not (Test-Path $probe)) { return New-InfraResult 'host-cleanup-probe.sh fehlt unter dem Pruef-Root (Zero-Match)' }
        $lockEntry = $toolLock.dockerImages.PSObject.Properties['hostCleanupProbe']
        if ((-not $lockEntry) -or (-not $lockEntry.Value.ref)) {
            return New-InfraResult 'Tool-Lockdatei ohne dockerImages.hostCleanupProbe.ref'
        }
        $probeImage = [string]$lockEntry.Value.ref
        if (-not (Test-DockerImage $probeImage)) {
            return New-InfraResult ('Probe-Image {0} fehlt lokal (docker pull debian:bookworm-slim; Digest laut scripts/tool-lock.json)' -f $probeImage)
        }
        $r = Invoke-Tool 'docker' @('run', '--rm', '--network', 'none', '-v', ($repoRoot + ':/repo:ro'), '-w', '/repo',
            $probeImage, 'sh', '/repo/tests/host-cleanup/host-cleanup-probe.sh', '/repo/Ansible/host-cleanup') -Live
        if ($r.ExitCode -eq 2) { return New-InfraResult 'Host-Cleanup-Probe ohne brauchbare Umgebung (Root oder Werkzeug fehlt)' $r.Output }
        Format-ToolResult $r 'Loeschregeln und Installer je Kontrollfall bestaetigt' 'Host-Aufraeumen oder Installer verletzt eine Regel (Kontrollfall rot)'
    }

    Add-Gate -Name 'yaml-roundtrip' -Lanes $allLanes -Kind 'container' -Body {
        # Golden-Mission semantisch durch den echten PyYAML-Loader (AP5): PHP
        # rendert die feindliche Fixture mit den Produktions-Generatoren,
        # roundtrip_verify.py laedt beide Artefakte mit yaml.safe_load (YAML 1.1,
        # wie Ansible) und deep-vergleicht gegen den expected-Vertrag der Fixture.
        $fixture = Join-Path $repoRoot 'Docker/WebAPI/tests/fixtures/golden-mission.json'
        if (-not (Test-Path $fixture)) { return New-InfraResult 'golden-mission.json fehlt unter dem Pruef-Root (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.php)) { return New-InfraResult ('Projekt-Image {0} fehlt' -f $toolImages.php) }
        if (-not (Test-DockerImage $toolImages.ansible)) {
            return New-InfraResult ('QA-Ansible-Image {0} fehlt (docker build -f Docker/qa-ansible/Dockerfile -t virtusphere-qa-ansible:latest .)' -f $toolImages.ansible)
        }
        $outDir = Join-Path $artifactDir 'yaml-roundtrip'
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null
        $outMount = ($outDir -replace '\\', '/')
        $render = Invoke-Tool 'docker' @('run', '--rm',
            '-v', ($repoRoot + ':/repo:ro'), '-v', ($outMount + ':/out'),
            $toolImages.php, 'php', '/repo/Docker/WebAPI/tests/tools/render-golden-serverlist.php',
            '/repo/Docker/WebAPI/tests/fixtures/golden-mission.json', '/out')
        if ($render.ExitCode -eq 2) { return New-InfraResult 'Golden-Renderer ohne brauchbare Umgebung (Fixture/Outdir)' $render.Output }
        if ($render.ExitCode -ne 0) { return New-FailResult 'Golden-Serverlist-Rendering rot (Generatorfehler)' $render.Output }
        foreach ($artifact in @('serverlist.yml', 'accounts.yml')) {
            if (-not (Test-Path (Join-Path $outDir $artifact))) {
                return New-InfraResult ('Renderer meldete Erfolg, aber {0} fehlt (Zero-Match)' -f $artifact)
            }
        }
        $verify = Invoke-Tool 'docker' @('run', '--rm',
            '-v', ($repoRoot + ':/repo:ro'), '-v', ($outMount + ':/out:ro'),
            $toolImages.ansible, 'python', '/repo/Ansible/tests/roundtrip_verify.py',
            '/repo/Docker/WebAPI/tests/fixtures/golden-mission.json', '/out')
        if ($verify.ExitCode -eq 2) { return New-InfraResult 'PyYAML-Verifier ohne brauchbare Umgebung' $verify.Output }
        Format-ToolResult $verify 'serverlist/accounts ueberleben den PyYAML-Roundtrip semantisch' 'PyYAML-Roundtrip weicht vom expected-Vertrag ab'
    }

    Add-Gate -Name 'shellcheck' -Lanes $allLanes -Kind 'container' -Body {
        $files = Get-CheckFiles @('*.sh')
        if ($files.Count -eq 0) { return New-InfraResult 'keine Shellskripte gefunden (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.shellcheck)) {
            if ($NoNetwork) { return New-InfraResult ('Tool-Image {0} fehlt lokal (NoNetwork: kein Pull)' -f $toolImages.shellcheck) }
        }
        $rel = ConvertTo-RepoRelative $files
        $r = Invoke-Tool 'docker' (@('run', '--rm', '-v', ($repoRoot + ':/mnt:ro'), $toolImages.shellcheck, '-S', 'warning') + $rel)
        if ($r.ExitCode -gt 1 -and (@($r.Output) -join ' ') -match 'pull|not found|no such') {
            return New-InfraResult ('Tool-Image {0} nicht verfuegbar' -f $toolImages.shellcheck) $r.Output
        }
        Format-ToolResult $r ("{0} Shellskript(e) sauber" -f $rel.Count) 'ShellCheck meldet Befunde'
    }

    Add-Gate -Name 'hadolint' -Lanes $allLanes -Kind 'container' -Body {
        $files = Get-Dockerfiles
        if ($files.Count -eq 0) { return New-InfraResult 'keine Dockerfiles gefunden (Zero-Match)' }
        if (-not (Test-DockerImage $toolImages.hadolint)) {
            if ($NoNetwork) { return New-InfraResult ('Tool-Image {0} fehlt lokal (NoNetwork: kein Pull)' -f $toolImages.hadolint) }
        }
        $rel = ConvertTo-RepoRelative $files
        $r = Invoke-Tool 'docker' (@('run', '--rm', '-v', ($repoRoot + ':/repo:ro'), '-w', '/repo', $toolImages.hadolint, 'hadolint') + $rel)
        if ($r.ExitCode -gt 1 -and (@($r.Output) -join ' ') -match 'pull|not found|no such') {
            return New-InfraResult ('Tool-Image {0} nicht verfuegbar' -f $toolImages.hadolint) $r.Output
        }
        Format-ToolResult $r ("{0} Dockerfile(s) sauber" -f $rel.Count) 'Hadolint meldet Befunde'
    }

    Add-Gate -Name 'python-client-tests' -Lanes $allLanes -Kind 'container' -Body {
        if (-not (Test-Path (Join-Path (Join-Path $repoRoot 'Ansible') 'tests'))) {
            return New-InfraResult 'Ansible/tests fehlt unter dem Pruef-Root (Zero-Match)'
        }
        if (-not (Test-DockerImage $toolImages.python)) {
            if ($NoNetwork) { return New-InfraResult ('Tool-Image {0} fehlt lokal (NoNetwork: kein Pull)' -f $toolImages.python) }
        }
        $r = Invoke-Tool 'docker' @('run', '--rm', '-v', ($repoRoot + ':/repo:ro'), '-w', '/repo', $toolImages.python, 'python', '-m', 'unittest', 'discover', '-s', 'Ansible/tests')
        Format-ToolResult $r 'Ansible-Python-Tests gruen' 'Ansible-Python-Tests rot'
    }

}
