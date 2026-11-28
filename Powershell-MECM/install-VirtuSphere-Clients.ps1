#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Client-Packaging (MC01-Uebergang: mutierender Apply gesperrt).

.DESCRIPTION
    MC01-Uebergang: der Zielgraph ist getInfos -> hostname -> VMDisksOnline
    -> staticip; ausgerollt ist er nicht. Apply bleibt bis zum geordneten
    Dependency-Cutover (MC03) gesperrt; dieser Stand aendert keinen
    MECM-Bestand und keinen Content.

    Heute tut jeder Lauf genau das:
      1. liest die Standortwerte aus der ACL-geprueften
         C:\ProgramData\VirtuSphere\MECM\ClientPackaging.psd1 und prueft den
         Graphen der vier Client-Anwendungen,
      2. initialisiert die MECM-Site,
      3. faehrt den read-only MC02-Preflight und gibt seinen Bericht als JSON
         aus,
      4. endet: mit -ValidateOnly mit Exit 1 (CanApply ist bis zum Cutover
         immer falsch), sonst mit dem Abbruch "MC02-Preflight blockiert Apply".

    Erst nach dem Cutover erreichbar und dann durch einen geprueften Ablauf
    ersetzt sind die alten Apply-Schritte je Client-Phase: Content
    bereitstellen (Client-Skript, Common-Fassade und lokales Loggingmodul in
    <PackagesBase>\<Ordner>), MECM-Application und eigenen Deployment Type
    anlegen, die Abhaengigkeitskette pruefen und den Content an die
    DP-Gruppe der Standortdatei verteilen. Ein Deployment an eine Collection
    legt der Installer nie an.

    Muss auf dem MECM-Server mit installierter MECM-Konsole laufen.
    Einzelparameter fuer WebAPI, Paketpfade und DP-Gruppe gibt es nicht; die
    Werte kommen nur aus der Standortdatei.

.PARAMETER ValidateOnly
    Nur Preflight: gibt den Bericht aus und endet mit Exit 0, wenn Apply
    moeglich waere, sonst mit Exit 1. Bis zum Cutover ist das immer Exit 1;
    das ist der erwartete Stand, kein Fehler am Standort.

.EXAMPLE
    .\install-VirtuSphere-Clients.ps1 -ValidateOnly

    Liest den Standort und gibt den Preflight-Bericht aus; aendert nichts.

.EXAMPLE
    .\install-VirtuSphere-Clients.ps1

    Derselbe Preflight; bricht danach bis zum Cutover mit "MC02-Preflight
    blockiert Apply" ab und aendert nichts.
#>
[CmdletBinding()]
param([switch]$ValidateOnly)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 1.0

$SourceDir = Join-Path $PSScriptRoot 'clients'

. (Join-Path $PSScriptRoot 'mecm\VirtuSphere-Common.ps1')
. (Join-Path $PSScriptRoot 'mecm\VirtuSphere-ClientPackaging.ps1')
. (Join-Path $PSScriptRoot 'mecm\VirtuSphere-ClientPreflight.ps1')

# Zwei Klassen von Warnung, Einordnung an der Aufrufstelle (dieselbe Trennung
# wie in install-VirtuSphere-MECM.ps1):
#
# Write-Warn = BLOCKER. Die Applikation, ihre Content-Verteilung oder die
#   Freigabe hat nicht funktioniert; die Schlusszeile und der Exit-Code lesen
#   den Zaehler.
# Write-Hint = HINWEIS. Der Lauf ist gelungen, es gibt nur etwas zu wissen:
#   DpGroupName der Standortdatei leer (der Admin verteilt dann bewusst von
#   Hand), der
#   Paketordner ist fuer Benutzer beschreibbar (eine ACL-Entscheidung), und die
#   explizite manuelle Content-Verteilung ist eine bewusste Betriebsart.
$script:VsInstallBlockers = 0
function Write-Step { param([string]$Message) ; Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Ok   { param([string]$Message) ; Write-Host "    OK  $Message" -ForegroundColor Green }
function Write-Warn {
    param([string]$Message)
    $script:VsInstallBlockers++
    # Ueber Write-VsLog: das Log wurde bisher initialisiert und nie benutzt,
    # waehrend genau eine Erstinbetriebnahme spaeter nachvollzogen werden muss.
    Write-VsLog -Level WARN -Context 'client-packaging' -Message ("    !!  {0}" -f $Message) -Color Yellow
}
function Write-Hint {
    param([string]$Message)
    Write-VsLog -Level INFO -Context 'client-packaging' -Message ("    ~~  {0}" -f $Message) -Color DarkYellow
}

# Log vor der ersten Warnung initialisieren: die Freigabe- und ACL-Pruefung
# laeuft vor der MECM-Site, ihre Meldungen gehoeren trotzdem ins Tageslog.
# Get-VsConfig braucht kein CM (nur die Registry) und darf $null sein.
$config = Get-VsConfig
$logRoot = if ($config) { $config.LogRoot } else { $null }
Initialize-VsLog -Component 'client-packaging' -LogRoot $logRoot

# Import prueft jedes Feld; WebApi/Scheme/Pin mit derselben Funktion, die der
# Client auf bootstrap.json anwendet. Die Werte werden unveraendert verwendet.
$site = Import-VsClientPackagingConfig -ClientSourceDir $SourceDir
$ContentShare = [string]$site.ContentShare
$PackagesBase = [string]$site.PackagesBase
$DpGroupName = [string]$site.DpGroupName
$AppFolder = 'VirtuSphere_Core'
$WebApi = [string]$site.WebApi
$Scheme = [string]$site.Scheme
$CertThumbprint = [string]$site.CertThumbprint
$bootstrap = @{ Schema = 1; WebAPI = $WebApi; Scheme = $Scheme; CertThumbprint = $CertThumbprint }
$specs = Get-VsClientAppSpecs
Assert-VsClientAppSpecGraph -Specs $specs

# MC02 begins with a read-only inventory on every invocation. A blocked or
# incomplete report exits before Copy-VsClientContent or any CM write. The
# report answers RBAC view, source mapping, references and deployment policy;
# CanApply stays false until the ordered cutover (MC03) exists, so every run
# ends here today: -ValidateOnly with exit 1, otherwise with the throw below.
# The MC01 guard after it is not reached today; it stays as the second lock in
# case CanApply ever turns true before the cutover.
$siteCode = Initialize-VsCmSite -Config $config
if (-not $siteCode) { throw 'MECM-Site nicht initialisierbar (MECM-Konsole/Site-Drive pruefen).' }
$preflight = Get-VsClientPreflightReport -Config $site -Specs $specs -ClientSourceDir $SourceDir -SiteCode $siteCode
$preflight | ConvertTo-Json -Depth 12 | Write-Output
if ($ValidateOnly) {
    if ($preflight.CanApply) { exit 0 }
    exit 1
}
if (-not $preflight.CanApply) {
    throw ('MC02-Preflight blockiert Apply: {0} Befund(e), Plan-ID {1}. Keine Content-/MECM-Aenderung.' -f @($preflight.Findings).Count, $preflight.PlanId)
}
# MC01 beschreibt bereits den neuen Zielgraphen. Der bisherige Re-Run kann
# alte Dependencies nur ergaenzen, nicht geordnet entfernen. Ein Apply damit
# koennte aus Alt- und Zielgraph einen Zyklus erzeugen. Den read-only
# Preflight (MC02) gibt es; er beendet den Lauf heute schon oben. Diese
# zweite Sperre greift, falls CanApply vor dem freigegebenen Cutover
# (MC03/MC07) je wahr wird: bis dahin veraendert der Installer weder Content
# noch MECM-Objekte.
if (Test-VsClientApplyBlocked -Specs $specs) {
    throw 'MC01-Zielgraph ist noch nicht fuer Apply freigegeben: der geordnete Dependency-Cutover (MC03) fehlt. Keine Content-/MECM-Aenderung ausgefuehrt.'
}
$serverLoggingVersion = Get-VsLoggingContractVersion
$clientLoggingVersion = Get-VsClientLoggingPackageVersion -SourceDir $SourceDir
if ($clientLoggingVersion -ne $serverLoggingVersion) {
    throw ('Logging-Vertrag weicht ab: Servermodul Version {0}, Clientmodul Version {1}. Vollstaendiges Paket verwenden.' -f $serverLoggingVersion, $clientLoggingVersion)
}

# --- Content bereitstellen (kein CM noetig, hier scharf pruefbar) -----------
# Initialize-VsCmSite hat ins CM-Laufwerk gewechselt. Von dort loesen Test-Path
# und Get-ChildItem keine UNC-Pfade auf (an einem Standort am 02.11.2026 im
# Notfalllauf umgangen). Der Datei- und Share-Teil laeuft deshalb wie im
# Preflight an der Systemlaufwerkswurzel; danach zurueck ins CM-Laufwerk.
Push-Location -LiteralPath (Get-VsFileSystemRoot)
try {
Write-Step 'Stelle Client-Content bereit (Skript + Common + Loggingmodul je Ordner)'
$stagedContent = @{}
foreach ($spec in $specs) {
    $dest = Copy-VsClientContent -Spec $spec -SourceDir $SourceDir -PackagesBase $PackagesBase -Bootstrap $bootstrap
    $stagedContent[[string]$spec.AppName] = $dest
    Write-Ok ("{0}: {1} + Common.ps1 + Logging.ps1 + Bootstrap -> {2}" -f $spec.AppName, $spec.Script, $dest)
}

# ContentShare MUSS die Freigabe von PackagesBase sein: gestaged wird lokal nach
# PackagesBase\<Ordner>, die App-ContentLocation zeigt aber auf ContentShare\<Ordner>.
# Zeigen die beiden auf verschiedene Ordner, hat jede App leeren Content - ohne
# Fehler beim Anlegen, der Client bekommt beim Deploy "Content not found".
# Ein Dateiname beweist weder denselben Share noch aktuellen Inhalt. Fuer jeden
# Ordner wird deshalb das vollstaendige, sortierte Pfad/Laenge/SHA-256-Manifest
# des lokalen Satzes mit dem tatsaechlichen ContentShare verglichen. Auch alte
# Zusatzdateien sind Drift, weil MECM sie sonst weiter verteilen koennte.
$contentManifestBlockers = @()
foreach ($spec in $specs) {
    $publishedPath = Join-Path $ContentShare $spec.Folder
    try {
        $contentIssues = @(Compare-VsClientContentManifest -StagedPath $stagedContent[[string]$spec.AppName] -PublishedPath $publishedPath)
        if ($contentIssues.Count -gt 0) {
            $contentManifestBlockers += [string]$spec.AppName
            Write-Warn ("ContentShare-Manifest fuer '{0}' weicht ab ({1}). ContentLocation wird nicht als aktuell bestaetigt." -f $spec.AppName, ($contentIssues -join ', '))
        } else {
            Write-Ok ("{0}: vollstaendiges ContentShare-Manifest stimmt" -f $spec.AppName)
        }
    } catch {
        $contentManifestBlockers += [string]$spec.AppName
        Write-Warn ("ContentShare fuer '{0}' nicht vollstaendig pruefbar: {1}" -f $spec.AppName, (Get-VsErrorDetail -ErrorRecord $_))
    }
}
if ($contentManifestBlockers.Count -gt 0) {
    throw ("ContentShare-Manifestpruefung fehlgeschlagen ({0}). Vor der ersten MECM-Aenderung abbrechen; Freigabepfad, Leserechte und Inhalt korrigieren und den Installer erneut starten." -f ($contentManifestBlockers -join ', '))
}

# Der Client-Content laeuft als SYSTEM auf jedem Client. Ist PackagesBase fuer
# normale Benutzer beschreibbar, waere das Codeausfuehrung als SYSTEM (dieselbe
# Klasse wie der Paket-files-Ordner beim Server-Installer). Nur warnen - der Fix
# ist eine ACL-Entscheidung des Admins. Bei Nur-Lese-Rechten fuer Benutzer
# (Normalfall) schlaegt der Filter nicht an.
$writableByUsers = Get-VsDangerousFileSystemAclEntries -Acl (Get-Acl -Path $PackagesBase)
if ($writableByUsers) {
    Write-Hint ("PackagesBase '{0}' ist fuer normale Benutzer beschreibbar. Der Content laeuft als SYSTEM auf den Clients: Schreibrechte auf Administratoren/SYSTEM begrenzen." -f $PackagesBase)
}
} finally {
    Pop-Location
}

# --- MECM-Site initialisieren -----------------------------------------------
Write-Step 'MECM-Site aus Preflight bestaetigt'
Write-Ok "Site-Drive $siteCode aktiv"

# Application-Ordner sicherstellen (Get-/New-CMFolder erwarten RELATIVE Pfade).
$appFolderRelative = "Application\{0}" -f $AppFolder
if (-not (Get-CMFolder -FolderPath $appFolderRelative -ErrorAction SilentlyContinue)) {
    try {
        New-CMFolder -Name $AppFolder -ParentFolderPath 'Application' -ErrorAction Stop | Out-Null
        Write-Ok ("Application-Ordner '{0}' angelegt" -f $AppFolder)
    } catch {
        Write-Warn ("Application-Ordner '{0}' nicht anlegbar: {1}" -f $AppFolder, (Get-VsErrorDetail -ErrorRecord $_))
    }
}
$appFolderPath = "{0}:\Application\{1}" -f $siteCode, $AppFolder

# --- Je App: anlegen wenn fehlend, Content verteilen ------------------------
Write-Step 'Applikationen anlegen (falls fehlend) und Content verteilen'
function New-VsManagedClientDeploymentType {
    param([Parameter(Mandatory)]$Spec)
    $clauses = @()
    foreach ($val in $Spec.DetectionValues) {
        $clauses += New-CMDetectionClauseRegistryKeyValue -Hive LocalMachine `
            -KeyName $Spec.DetectionKey -ValueName $Spec.DetectionName `
            -PropertyType (Get-VsDetectionClausePropertyType -DetectionType $Spec.DetectionType) -ExpressionOperator IsEquals `
            -ExpectedValue $val -Value
    }
    $dtParams = @{
        ApplicationName = $Spec.AppName
        DeploymentTypeName = ("{0} Deployment" -f $Spec.AppName)
        ContentLocation = (Join-Path $ContentShare $Spec.Folder)
        InstallCommand = (Get-VsClientInstallCommand -Spec $Spec)
        AddDetectionClause = $clauses
        RebootBehavior = 'BasedOnExitCode'
        InstallationBehaviorType = 'InstallForSystem'
        MaximumRuntimeMins = $Spec.MaximumRuntimeMins
    }
    if ($clauses.Count -gt 1) {
        $dtParams['DetectionClauseConnector'] = @(
            for ($i = 1; $i -lt $clauses.Count; $i++) {
                @{ LogicalName = $clauses[$i].Setting.LogicalName; Connector = 'OR' }
            }
        )
    }
    Add-CMScriptDeploymentType @dtParams -ErrorAction Stop | Out-Null
}

foreach ($spec in $specs) {
    try {
        $applicationMatches = @(Get-CMApplication -Name $spec.AppName -ErrorAction Stop)
        if ($applicationMatches.Count -gt 1) { throw ("Applicationname '{0}' ist mehrdeutig." -f $spec.AppName) }
        $existing = if ($applicationMatches.Count -eq 1) { $applicationMatches[0] } else { $null }
        $wasCreated = $false
        if ($null -eq $existing) {
            Write-Ok ("NEU: erstelle Application '{0}'" -f $spec.AppName)
            New-CMApplication -Name $spec.AppName -Description $spec.ManagedMarker -ErrorAction Stop | Out-Null
            # Ein fehlgeschlagener Umzug ist kosmetisch: die Application bleibt im
            # Stammordner und funktioniert. Deshalb eine WARN-Zeile im Tageslog, aber
            # kein Blocker (Write-Warn wuerde den Exit-Code auf 1 setzen) (PS-32).
            try {
                Get-CMApplication -Name $spec.AppName -Fast | Move-CMObject -FolderPath $appFolderPath -ErrorAction Stop | Out-Null
            } catch {
                Write-VsLog -Level WARN -Context 'client-packaging' -Message ("    !   Application '{0}' liegt nicht im Ordner {1}: {2}" -f $spec.AppName, $appFolderPath, (Get-VsErrorDetail -ErrorRecord $_)) -Color Yellow
            }
            $createdMatches = @(Get-CMApplication -Name $spec.AppName -ErrorAction Stop)
            if ($createdMatches.Count -ne 1) { throw ("Neu angelegte Application '{0}' ist nicht eindeutig lesbar." -f $spec.AppName) }
            $existing = $createdMatches[0]
            $wasCreated = $true
        } else {
            Write-Ok ("'{0}' existiert bereits - verwaltete Pflichtteile werden geprueft." -f $spec.AppName)
        }

        if (-not (Test-VsClientApplicationOwnership -Application $existing -Spec $spec -AppFolder $AppFolder)) {
            throw ("Application '{0}' traegt weder den VirtuSphere-Marker noch den eindeutigen Legacy-Ordnernachweis. Gleichnamigen Fremdbestand nicht veraendern." -f $spec.AppName)
        }

        $deploymentTypeName = "{0} Deployment" -f $spec.AppName
        $allDeploymentTypes = @(Get-CMDeploymentType -ApplicationName $spec.AppName -ErrorAction Stop)
        $deploymentTypes = @($allDeploymentTypes | Where-Object { [string]$_.LocalizedDisplayName -eq $deploymentTypeName -or [string]$_.DeploymentTypeName -eq $deploymentTypeName })
        if ($allDeploymentTypes.Count -ne $deploymentTypes.Count) {
            throw ("Application '{0}' enthaelt fremde oder manuell benannte Deployment Types; keine Definition wird blind ueberschrieben." -f $spec.AppName)
        }
        if ($deploymentTypes.Count -eq 0) {
            New-VsManagedClientDeploymentType -Spec $spec
            Write-Ok ("Fehlenden verwalteten Deployment Type fuer '{0}' ergaenzt" -f $spec.AppName)
            $deploymentTypes = @(Get-CMDeploymentType -ApplicationName $spec.AppName -DeploymentTypeName $deploymentTypeName -ErrorAction Stop)
        } elseif ($deploymentTypes.Count -gt 1) {
            throw ("Deployment Type '{0}' ist mehrdeutig; keine Definition wird blind ueberschrieben." -f $deploymentTypeName)
        }
        if ($deploymentTypes.Count -ne 1) { throw ("Deployment Type '{0}' ist nach Reconciliation nicht eindeutig lesbar." -f $deploymentTypeName) }
        $returnCodes = @(Get-CMDeploymentTypeReturnCode -InputObject $deploymentTypes[0] -ErrorAction Stop)
        $contractIssues = @(Get-VsClientDeploymentTypeContractIssues -DeploymentType $deploymentTypes[0] -Spec $spec `
            -ContentLocation (Join-Path $ContentShare $spec.Folder) -InstallCommand (Get-VsClientInstallCommand -Spec $spec) -ReturnCodes $returnCodes)
        if ($contractIssues.Count -gt 0) {
            throw ("Deployment Type '{0}' weicht vom verwalteten Vertrag ab ({1}). Manuelle/fremde Definition bleibt unveraendert." -f $deploymentTypeName, ($contractIssues -join ', '))
        }
        Write-Ok ("'{0}': DT, Detection, Installationskontext, Content und Returncodes entsprechen dem Vertrag" -f $spec.AppName)

        # Content verteilen bzw. aktualisieren (der DP muss die ersetzten Dateien
        # neu ziehen, sonst serviert er die alten). Nicht fatal.
        if ([string]::IsNullOrWhiteSpace($DpGroupName)) {
            # Hinweis: ein leeres DpGroupName in der Standortdatei heisst
            # ausdruecklich "der Admin verteilt manuell", also eine Wahl und
            # kein Fehlschlag (Import-VsClientPackagingConfig laesst es zu).
            Write-Hint ("DpGroupName in der Standortdatei leer - '{0}' NICHT verteilt. Manuell verteilen." -f $spec.AppName)
        } else {
            try {
                if ($wasCreated) {
                    Start-CMContentDistribution -ApplicationName $spec.AppName -DistributionPointGroupName $DpGroupName -ErrorAction Stop | Out-Null
                    Write-Ok ("'{0}' an DP-Gruppe '{1}' verteilt" -f $spec.AppName, $DpGroupName)
                } else {
                    Update-CMDistributionPoint -ApplicationName $spec.AppName -DeploymentTypeName ("{0} Deployment" -f $spec.AppName) -ErrorAction Stop | Out-Null
                    Write-Ok ("Content von '{0}' neu verteilt (ersetzte Dateien)" -f $spec.AppName)
                }
            } catch {
                Write-Warn ("Content-Verteilung fuer '{0}' fehlgeschlagen - ggf. schon verteilt oder manuell anstossen: {1}" -f $spec.AppName, (Get-VsErrorDetail -ErrorRecord $_))
            }
        }
    } catch {
        Write-Warn ("Application '{0}' fehlgeschlagen: {1}" -f $spec.AppName, (Get-VsErrorDetail -ErrorRecord $_))
    }
}

# --- Abhaengigkeitskette verdrahten -----------------------------------------
# Chain from Get-VsClientAppSpecs (getInfos -> hostname -> VMDisksOnline ->
# staticip). Every re-run verifies the graph;
# otherwise a half-created application remains permanently installable out of
# order. Existing matching groups are preserved and never duplicated.
Write-Step 'Pruefe und repariere Abhaengigkeitskette'
foreach ($spec in $specs) {
    if (-not $spec.DependsOn) { continue }
    try {
        $dtMatches = @(Get-CMDeploymentType -ApplicationName $spec.AppName -ErrorAction Stop)
        $depMatches = @(Get-CMDeploymentType -ApplicationName $spec.DependsOn -ErrorAction Stop)
        if ($dtMatches.Count -ne 1 -or $depMatches.Count -ne 1) { throw 'Deployment-Type-Aufloesung ist nicht eindeutig.' }
        $groupName = "Requires {0}" -f $spec.DependsOn
        $groups = @(Get-CMDeploymentTypeDependencyGroup -InputObject $dtMatches[0] -ErrorAction Stop |
            Where-Object { [string]$_.GroupName -eq $groupName -or [string]$_.LocalizedDisplayName -eq $groupName })
        if ($groups.Count -gt 1) { throw ("Dependency-Gruppe '{0}' ist mehrdeutig." -f $groupName) }
        if ($groups.Count -eq 0) {
            $group = New-CMDeploymentTypeDependencyGroup -InputObject $dtMatches[0] -GroupName $groupName -ErrorAction Stop
            Add-CMDeploymentTypeDependency -DeploymentTypeDependency $depMatches[0] -IsAutoInstall $true -InputObject $group -ErrorAction Stop | Out-Null
            Write-Ok ("Fehlende Abhaengigkeit {0} -> {1} ergaenzt" -f $spec.AppName, $spec.DependsOn)
        } else {
            $dependencies = @(Get-CMDeploymentTypeDependency -InputObject $groups[0] -ErrorAction Stop)
            if ($dependencies.Count -eq 0) {
                Add-CMDeploymentTypeDependency -DeploymentTypeDependency $depMatches[0] -IsAutoInstall $true -InputObject $groups[0] -ErrorAction Stop | Out-Null
                Write-Ok ("Leere Pflichtgruppe repariert: {0} -> {1}" -f $spec.AppName, $spec.DependsOn)
            } elseif ($dependencies.Count -ne 1 -or $null -eq $dependencies[0].CI_ID -or $null -eq $depMatches[0].CI_ID -or [int]$dependencies[0].CI_ID -ne [int]$depMatches[0].CI_ID) {
                throw ("Dependency-Gruppe '{0}' zeigt nicht eindeutig auf den erwarteten Deployment Type; Fremdgraph bleibt unveraendert." -f $groupName)
            } else {
                Write-Ok ("Abhaengigkeitsgruppe {0} -> {1} eindeutig bestaetigt" -f $spec.AppName, $spec.DependsOn)
            }
        }
    } catch {
        Write-Warn ("Abhaengigkeit {0} -> {1} nicht sicher nachweisbar/reparierbar: {2}" -f $spec.AppName, $spec.DependsOn, (Get-VsErrorDetail -ErrorRecord $_))
    }
}

# --- Abschluss --------------------------------------------------------------
# Jeder App-Fehler war eine blosse Warnung, und die gruene Schlusszeile stand
# unbedingt darunter: eine Erstinstallation, bei der keine einzige Application
# entstanden ist, meldete "bereit" und endete mit 0. Die Zahl steht in der
# Zeile, weil ein Exit-Code fuer einen Menschen vor der Konsole unsichtbar ist.
Write-Host ''
if ($script:VsInstallBlockers -eq 0) {
    Write-Host 'Client-Applikationen bereit.' -ForegroundColor Green
} else {
    Write-Host ('Client-Applikationen mit {0} offene(n) Punkt(en) - die mit "!!" markierten Zeilen oben pruefen.' -f $script:VsInstallBlockers) -ForegroundColor Yellow
}
Write-Host ''
Write-Host 'Naechste Schritte:' -ForegroundColor Gray
Write-Host ('  1. In der Konsole unter Softwarebibliothek > Anwendungen > {0} die vier Apps pruefen (Detection, Abhaengigkeitskette, verteilter Content).' -f $AppFolder) -ForegroundColor Gray
Write-Host '  2. WICHTIG bei client_hostname: dass die Detection BEIDE Werte als ODER prueft - Status = "Erfolgreich" ODER "Uebersprungen". Nur mit beiden wird ein domaenengebundener Client (der "Uebersprungen" schreibt) je als installiert erkannt, sonst laeuft er endlos. Der DetectionClauseConnector wird per Skript gesetzt, ist aber die eine CM-Stelle, die hier nicht testbar war - in der Konsole gegenpruefen.' -ForegroundColor Gray
Write-Host '  3. Deployment an die Ziel-Collection(s) anlegen (Required) - das macht der Admin bewusst, dieses Skript deployt nicht.' -ForegroundColor Gray
Write-Host '  4. Bei client_hostname pruefen, dass der Rueckgabecode 1641 als "Erfolg mit Neustart" gilt (MECM-Standardtabelle deckt das ab).' -ForegroundColor Gray

# Maschinenlesbare Fassung der Schlusszeile. Der Content-Teil weiter oben bricht
# bei einem Fehler weiterhin hart ab ($ErrorActionPreference = 'Stop'); der
# Zaehler betrifft nur die CM-Phase.
if ($script:VsInstallBlockers -gt 0) { exit 1 }
exit 0
