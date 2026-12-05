# Pester-Suite fuer den Sende-Guard des Packages-Sync (T-05 aus dem Audit
# 2026-09-28, Mutant M8). Ein leerer Katalog darf nicht an das Portal gehen: der
# Lauf meldet dann warning/source_missing. Ohne den Guard saehe derselbe Lauf als
# fail/portal_unreachable aus, weil das Portal den leeren Payload ablehnt.
# Zweiter Teil (Zwilling zu H01-2): nur eine Antwort mit success ist eine
# Quittung; sonst bleibt der Katalogstand ungemerkt und der Lauf meldet fail.
#
# Der Hauptschleifenkoerper wird aus dem AST des Skripts uebernommen und genau
# einmal ausgefuehrt. MECM, Portal und Berichtsweg sind Stubs; die Schleife selbst
# und die echte Common-Bibliothek laufen unveraendert.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.PackagesSyncGuard.Tests.ps1

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:MecmDir = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm'
    $script:CommonPath = Join-Path $script:MecmDir 'VirtuSphere-Common.ps1'
    $script:PackagesSyncPath = Join-Path $script:MecmDir 'mecm_Packages-TaskSeq-sync.ps1'

    function Invoke-InFileScope {
        param([string]$Path, [scriptblock]$Body, [object[]]$Arguments = @())
        & {
            param($p, $b, $a)
            . $p
            & $b @a
        } $Path $Body $Arguments
    }

    # Die Hauptschleife: das while, das den Ordner ueber Get-CMFolder einsammelt.
    # Die Selbstheilungs-Warteschleife auf die Registry hat kein Get-CMFolder.
    $source = Get-Content -LiteralPath $script:PackagesSyncPath -Raw
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:PackagesSyncPath, [ref]$tokens, [ref]$parseErrors)
    $loops = @($ast.FindAll({ param($n)
        $n -is [System.Management.Automation.Language.WhileStatementAst] -and $n.Body.Extent.Text -match 'Get-CMFolder'
    }, $true))
    if ($loops.Count -ne 1) { throw 'Die Hauptschleife des Packages-Sync ist nicht eindeutig.' }
    $statements = @($loops[0].Body.Statements)
    $script:LoopBody = $source.Substring($statements[0].Extent.StartOffset, $statements[-1].Extent.EndOffset - $statements[0].Extent.StartOffset)
    . (Join-Path $PSScriptRoot 'VirtuSphere.SourceBlock.ps1')
    $script:LoopBlock = New-VsSourceBlock -Path $script:PackagesSyncPath -Extent $statements

    function Invoke-PackagesSyncOnce {
        param([Parameter(Mandatory)][ValidateSet('empty-catalog', 'folder-missing', 'one-package', 'html-200', 'json-no-success')][string]$Scenario)
        Invoke-InFileScope -Path $script:CommonPath -Arguments @($Scenario, $script:LoopBlock) -Body {
            param($scenario, $loopBlock)
            $apiCalls = New-Object System.Collections.Generic.List[string]
            $completed = New-Object System.Collections.Generic.List[object]
            $logs = New-Object System.Collections.Generic.List[string]

            function Write-VsLog {
                param([string]$Level = 'INFO', [string]$Context = '-', [string]$Message = '')
                [void]$logs.Add($Message)
            }
            function Send-VsRunReport {
                param($Config, $Source, $RunEvent, $RunId, $IntervalSeconds, $Outcome, $ErrorCategory, $DurationMs, $Detail, $Summary, $ScriptVersion)
                if ($RunEvent -eq 'completed') {
                    [void]$completed.Add([pscustomobject]@{ Outcome = $Outcome; ErrorCategory = $ErrorCategory; Detail = $Detail; Summary = $Summary })
                }
            }
            function Get-CMFolder {
                param($Name, $ErrorAction)
                if ($scenario -eq 'folder-missing') { return $null }
                return [pscustomobject]@{ ObjectType = 5000; ContainerNodeID = 'ABC' }
            }
            function Get-CimInstance {
                param($Namespace, $Query, $ErrorAction)
                if ($scenario -in @('one-package', 'html-200', 'json-no-success')) { return @([pscustomobject]@{ Name = 'Agent-1.0' }) }
                return @()
            }
            function Get-CMTaskSequence {
                param([switch]$Fast, $ErrorAction)
                return @()
            }
            function Invoke-VsApi {
                param($Config, $Path, $Method, $Body)
                [void]$apiCalls.Add([string]$Path)
                # Invoke-RestMethod liefert eine HTML-Seite als String, JSON als Objekt.
                switch ($scenario) {
                    'html-200' { return '<!DOCTYPE html><html><body>Proxy-Anmeldung</body></html>' }
                    'json-no-success' { return [pscustomobject]@{ packages = 1; task_sequences = 0 } }
                }
                # Die Erfolgshuelle von mecm_packages.php.
                return [pscustomobject]@{ success = 'Daten erfolgreich empfangen'; packages = 1; task_sequences = 0 }
            }
            # Nach einem Durchlauf stoppt das Sleep die Endlosschleife.
            function Start-Sleep {
                param($Seconds)
                throw 'ONCE-STOP'
            }

            $config = [pscustomobject]@{ LogRoot = (Join-Path ([System.IO.Path]::GetTempPath()) 'vs-packages-sync-guard') }
            $folderName = 'VirtuSphere_Applications'
            $intervalSeconds = 300
            $SCRIPT_VERSION = 'packages-sync/test'
            $siteCode = 'P01'
            $lastPayloadHash = ''
            $lastFullSync = [datetime]::MinValue
            $forceSyncEverySeconds = 3600
            $sha = [System.Security.Cryptography.SHA256]::Create()
            $consecutiveErrors = 0

            $stopped = $false
            try {
                . $loopBlock
            } catch {
                if ($_.Exception.Message -ne 'ONCE-STOP') { throw }
                $stopped = $true
            }
            [pscustomobject]@{
                Stopped = $stopped
                LastPayloadHash = $lastPayloadHash
                LastFullSync = $lastFullSync
                ApiCalls = $apiCalls.ToArray()
                Completed = $completed.ToArray()
                Logs = $logs.ToArray()
            }
        }
    }
}

Describe 'Packages-Sync T-05: der Sende-Guard fuer einen leeren Katalog ist getestet' {
    It 'die Schleife enthaelt den Guard fuer den leeren Katalog (Vorbedingung dieser Suite)' {
        $script:LoopBody | Should -Match 'if \(\$payload\.Count -eq 0\)'
    }

    It 'legt den Hash-Anbieter einmal an, nicht je Schleifendurchlauf' {
        # AU6 (E11.2): die Endlosschleife legte ihn sonst jede Minute neu an. Gegen
        # alle Schleifen geprueft, nicht nur gegen die erste (die wartet auf die Registry).
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:PackagesSyncPath, [ref]$null, [ref]$null)
        $creates = @($ast.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Extent.Text -match 'SHA256'
        }, $true))
        $creates.Count | Should -BeGreaterThan 0 -Because 'sonst prueft dieser Test die falsche Stelle'
        $loops = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.LoopStatementAst] }, $true))
        $loops.Count | Should -BeGreaterThan 1
        foreach ($create in $creates) {
            @($loops | Where-Object { $create.Extent.StartOffset -gt $_.Extent.StartOffset -and $create.Extent.EndOffset -lt $_.Extent.EndOffset }).Count |
                Should -Be 0 -Because ('Zeile {0} legt den Anbieter in einer Schleife an' -f $create.Extent.StartLineNumber)
        }
    }

    It 'ein leerer Katalog wird nicht an das Portal gesendet und meldet warning/source_missing' {
        $r = Invoke-PackagesSyncOnce -Scenario 'empty-catalog'
        $r.Stopped | Should -BeTrue -Because 'sonst lief die Schleife nicht genau einmal'
        $r.ApiCalls.Count | Should -Be 0 -Because 'ein leerer Payload zoege den Katalog im Portal zurueck'
        $r.Completed.Count | Should -Be 1
        $r.Completed[0].Outcome | Should -Be 'warning'
        $r.Completed[0].ErrorCategory | Should -Be 'source_missing'
        ($r.Logs -join "`n") | Should -Match 'Katalog leer' -Because 'der Grund steht im lokalen Log'
    }

    It 'ein fehlender Ordner sendet ebenfalls nichts und meldet warning/source_missing' {
        $r = Invoke-PackagesSyncOnce -Scenario 'folder-missing'
        $r.Stopped | Should -BeTrue
        $r.ApiCalls.Count | Should -Be 0
        $r.Completed[0].Outcome | Should -Be 'warning'
        $r.Completed[0].ErrorCategory | Should -Be 'source_missing'
    }

    It 'Gegenprobe: ein Katalog mit Eintraegen wird gesendet und meldet ok' {
        # Ohne diesen Fall koennte der Fixture-Aufbau selbst den Sendepfad verfehlen,
        # und die beiden Tests darueber waeren gruen, ohne etwas zu pruefen.
        $r = Invoke-PackagesSyncOnce -Scenario 'one-package'
        $r.ApiCalls.Count | Should -Be 1
        $r.Completed[0].Outcome | Should -Be 'ok'
        $r.Completed[0].ErrorCategory | Should -BeNullOrEmpty
    }
}

Describe 'Packages-Sync: nur eine Antwort mit success quittiert den Katalog' {
    It 'eine gueltige Antwort merkt den Katalogstand und meldet ok mit sent=1' {
        $r = Invoke-PackagesSyncOnce -Scenario 'one-package'
        $r.ApiCalls.Count | Should -Be 1
        $r.LastPayloadHash | Should -Not -BeNullOrEmpty
        $r.LastFullSync | Should -BeGreaterThan ([datetime]::MinValue)
        $r.Completed[0].Outcome | Should -Be 'ok'
        $r.Completed[0].Summary.sent | Should -Be 1
        ($r.Logs -join "`n") | Should -Match 'Katalog gesendet: 1 Pakete'
    }

    It 'eine HTML-Seite mit Status 200 (falsches Ziel, Proxy) setzt keinen Hash und meldet fail/portal_unreachable' {
        $r = Invoke-PackagesSyncOnce -Scenario 'html-200'
        $r.Stopped | Should -BeTrue
        $r.ApiCalls.Count | Should -Be 1
        $r.LastPayloadHash | Should -BeNullOrEmpty -Because 'sonst haelt der naechste Lauf den Katalog fuer gesendet'
        $r.LastFullSync | Should -Be ([datetime]::MinValue)
        $r.Completed[0].Outcome | Should -Be 'fail'
        $r.Completed[0].ErrorCategory | Should -Be 'portal_unreachable'
        $r.Completed[0].Summary.sent | Should -Be 0
        $r.Completed[0].Detail | Should -Match '^portal_unreachable: .*success'
    }

    It 'JSON ohne success setzt keinen Hash und meldet fail/portal_unreachable' {
        $r = Invoke-PackagesSyncOnce -Scenario 'json-no-success'
        $r.ApiCalls.Count | Should -Be 1
        $r.LastPayloadHash | Should -BeNullOrEmpty
        $r.Completed[0].Outcome | Should -Be 'fail'
        $r.Completed[0].ErrorCategory | Should -Be 'portal_unreachable'
        $r.Completed[0].Summary.sent | Should -Be 0
        ($r.Logs -join "`n") | Should -Match 'success'
    }
}
