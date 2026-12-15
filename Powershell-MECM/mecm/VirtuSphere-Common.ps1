#Requires -Version 5.1
# ============================================================================
# VirtuSphere-Common.ps1 - gemeinsame Bausteine der MECM-Server-Skripte
# ----------------------------------------------------------------------------
# Wird von den Sync-Skripten dot-gesourct:  . "$PSScriptRoot\VirtuSphere-Common.ps1"
# Konfiguration kommt ausschliesslich aus der Registry
# (HKLM:\SOFTWARE\VirtuSphere\MECM, geschrieben von install-VirtuSphere-MECM.ps1)
# - keine IPs, DNS-Namen, UNC-Pfade oder Site-Codes im Code.
# ============================================================================

# Set-StrictMode faengt den Fehler, der in einer Endlosschleife als SYSTEM am
# teuersten ist: ein vertippter Variablenname ist sonst ein stilles $null, der
# Loop laeuft weiter und tut nichts - ohne Log, ohne Absturz, ohne Hinweis.
#
# Bewusst Version 1.0 und nicht Latest: ab 2.0 wirft PowerShell auch beim Zugriff
# auf eine nicht vorhandene *Property*, und diese Skripte lesen JSON-Antworten,
# in denen optionale Felder legitim fehlen ($device.mission, $cfg.DeployTo). Eine
# strengere Stufe kann "optionales Feld fehlt" nicht von "Tippfehler" unterscheiden
# und wuerde die Sync-Skripte in Produktion zum Absturz bringen. Version 1.0 deckt
# genau die Variablen ab, um die es geht.
Set-StrictMode -Version 1.0

# Gemeinsamer Laufzeitvertrag des MECM-Server-Dateisatzes. Skripte, die neuere
# Common-Funktionen benoetigen, pruefen diesen Wert direkt nach dem Dot-Sourcing.
# Der Installer vergleicht die Literale zusaetzlich im Staging und nach der
# Aktivierung, damit ein gemischter Satz gar nicht erst gestartet wird.
$script:VsMecmServerContractVersion = 5

$script:VsRegistryPath = 'HKLM:\SOFTWARE\VirtuSphere\MECM'

# SSoT fuer den MECM-Ordnernamen der Paket-Collections/-Applications.
# Packages-Sync (liest den Ordner) und Autoimporter (befuellt ihn) muessen
# denselben Namen nutzen, sonst warnt der Sende-Guard dauerhaft.
$script:VsApplicationsFolderName = 'VirtuSphere_Applications'

# SSoT der erlaubten InstallationBehaviorType-Werte einer config.json.
# Zwei Seiten beantworten dieselbe Frage: der Autoimporter legt die
# Detection-Klausel auf HKLM oder HKCU, und Package_Vorlage\install.ps1 schreibt
# den Schluessel dorthin. Sie rieten frueher entgegengesetzt (Autoimporter auf
# InstallForSystem, Vorlage auf InstallForUser), also griff die Erkennung bei
# einem fehlenden oder vertippten Wert nie und die App stand dauerhaft auf
# Fehler. Der erste Eintrag ist der Standard; die Vorlage fuehrt das Literal
# gespiegelt, weil sie allein in den Paketordner kopiert wird und Common dort
# nie existiert.
$script:VsInstallationBehaviorTypes = @('InstallForSystem', 'InstallForUser')

# ErrorAction der config.json: Pflicht, genau diese Werte (ohne Unterschied zu
# Gross-/Kleinschreibung, wie der Wrapper es prueft). Die Paketvorlage fuehrt die
# Liste gespiegelt; der Zwillingstest leitet beide Seiten aus dem AST ab (PS-10).
$script:VsPackageErrorActions = @('Stop', 'Continue')

# SSoT der Schalter, mit denen VirtuSphere eine powershell.exe startet - in den
# geplanten Aufgaben, in den Deployment-Types der Client-Apps und in denen des
# Autoimporters. Alles davon laeuft als SYSTEM.
#
# -NoProfile: ein maschinenweites Profil (AllUsersAllHosts) ist Fremdcode im
#   Installations- bzw. Sync-Prozess und kann Kodierung, PSModulePath oder
#   $ErrorActionPreference setzen, die die Skripte nicht erwarten. Ein
#   unbeaufsichtigter Dienst laedt kein Profil.
# -NonInteractive: ohne den Schalter kann eine Rueckfrage die Bereitstellung
#   haengen lassen, bis MECM sie abbricht - unter SYSTEM sieht sie niemand.
#
# Die Paketvorlage fuehrt dieselbe Zeichenkette als Literal, weil sie einzeln in
# den Paketordner kopiert wird und diese Datei nie sieht; ein Test haelt sie
# gegen die Konstante.
$script:VsPowerShellArgs = '-NoProfile -ExecutionPolicy Bypass -NonInteractive'

# Vollstaendige Kommandozeile fuer ein Skript. Der Pfad wird in
# Anfuehrungszeichen gesetzt, weil er Leerzeichen enthalten kann
# (C:\Program Files\VirtuSphere\mecm).
function Get-VsPowerShellCommandLine {
    param([Parameter(Mandatory)][string]$ScriptPath)
    return ('powershell.exe {0} -File "{1}"' -f $script:VsPowerShellArgs, $ScriptPath)
}

function Get-VsDangerousFileSystemAclEntries {
    param([Parameter(Mandatory)]$Acl)
    $broadSids = @('S-1-1-0', 'S-1-5-11', 'S-1-5-32-545')
    $writeMask = [Security.AccessControl.FileSystemRights]::WriteData -bor
        [Security.AccessControl.FileSystemRights]::AppendData -bor
        [Security.AccessControl.FileSystemRights]::WriteAttributes -bor
        [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor
        [Security.AccessControl.FileSystemRights]::Delete -bor
        [Security.AccessControl.FileSystemRights]::ChangePermissions -bor
        [Security.AccessControl.FileSystemRights]::TakeOwnership
    return @($Acl.Access | Where-Object {
        $entry = $_
        if ($entry.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { return $false }
        try { $sid = $entry.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { $sid = [string]$entry.IdentityReference }
        return $broadSids -contains $sid -and (([int64]$entry.FileSystemRights -band [int64]$writeMask) -ne 0)
    })
}

# ---------------------------------------------------------------------------
# Konfiguration
# ---------------------------------------------------------------------------
function Get-VsConfig {
    try {
        $raw = Get-ItemProperty -Path $script:VsRegistryPath -ErrorAction Stop
    } catch {
        return $null
    }

    if ([string]::IsNullOrWhiteSpace($raw.VirtuSphere_WebAPI)) {
        return $null
    }

    # Die Fallback-Werte spiegeln die Parameter-Defaults von
    # install-VirtuSphere-MECM.ps1 - dort ist die SSoT, hier nur Notnagel.
    [pscustomobject]@{
        WebApi                 = [string]$raw.VirtuSphere_WebAPI            # z.B. virtusphere.lan:8021
        # http (LAN-Default) oder https, sobald das Portal auf TLS umgestellt ist.
        # Ohne diesen Schalter waere ein HTTPS-Umstieg des Portals das Ende der
        # MECM-Integration: die Maschinen-API ist zwar redirect-exempt, aber wer
        # HTTP abschaltet, schaltet die Sync-Skripte mit ab.
        Scheme                 = if ($raw.Scheme) { [string]$raw.Scheme } else { 'http' }
        # SHA-1-Fingerabdruck des Portal-Zertifikats, ohne Trennzeichen. Nur fuer
        # Scheme=https relevant und dann die EINZIGE Art, einem selbstsignierten
        # Zertifikat zu vertrauen: hinterlegt statt Pruefung abgeschaltet. Leer
        # heisst normale Kettenpruefung (also ein Zertifikat aus einer PKI, der
        # der Rechner schon vertraut).
        CertThumbprint         = ([string]$raw.CertThumbprint) -replace '[^0-9A-Fa-f]', ''
        ReportToken            = [string]$raw.ReportToken                    # optional
        PackagesRoot           = if ($raw.PackagesRoot) { [string]$raw.PackagesRoot } else { 'D:\VirtuSphere\Packages' }
        PackagesShare          = [string]$raw.PackagesShare                  # UNC fuer ContentLocation
        DpGroupName            = if ($raw.DpGroupName) { [string]$raw.DpGroupName } else { 'DP Group - VirtuSphere-Applications' }
        SiteCodeFallback       = [string]$raw.MECM_SiteCode
        # Optionaler SMS-Provider-Rechner (Installer-Param -ProviderMachine).
        # Leer = Get-VsProviderMachine erkennt lokal per WMI/PSDrive.
        ProviderMachine        = [string]$raw.MECM_ProviderMachine
        DeviceSyncInterval     = if ($raw.DeviceSyncIntervalSeconds) { [int]$raw.DeviceSyncIntervalSeconds } else { 10 }
        PackagesSyncInterval   = if ($raw.PackagesSyncIntervalSeconds) { [int]$raw.PackagesSyncIntervalSeconds } else { 60 }
        ImporterInterval       = if ($raw.ImporterIntervalSeconds) { [int]$raw.ImporterIntervalSeconds } else { 60 }
        SiteHealthInterval     = if ($raw.SiteHealthIntervalSeconds) { [int]$raw.SiteHealthIntervalSeconds } else { 300 }
        LogRoot                = if ($raw.LogRoot) { [string]$raw.LogRoot } elseif ($env:ProgramFiles) { Join-Path $env:ProgramFiles 'VirtuSphere\Logs' } else { Join-Path ([System.IO.Path]::GetTempPath()) 'VirtuSphere-Logs' }
    }
}

# ---------------------------------------------------------------------------
# Logging-Fassade
# ---------------------------------------------------------------------------
# Die Logging-/Retention-Domaene ist seit Etappe 10D ein lokales, mit dem
# Serverpaket installiertes Modul. Common bleibt der oeffentliche Dot-Source-
# Pfad. Fehlende oder unpassende Dateien muessen hier sichtbar scheitern, bevor
# eine geplante Aufgabe ohne Diagnosekanal in ihre Endlosschleife geht.
$script:VsExpectedLoggingContractVersion = 1
$loggingModule = Join-Path $PSScriptRoot 'VirtuSphere-Logging.ps1'
if (-not (Test-Path $loggingModule)) {
    throw ('VirtuSphere-Logging-Modul fehlt: {0}. Installer erneut ausfuehren.' -f $loggingModule)
}
. $loggingModule
$loggingVersion = Get-VsLoggingContractVersion
if ($loggingVersion -ne $script:VsExpectedLoggingContractVersion) {
    throw ('VirtuSphere-Logging-Modul hat Version {0}, erwartet wird {1}. Serverpaket vollstaendig aktualisieren.' -f $loggingVersion, $script:VsExpectedLoggingContractVersion)
}

# ---------------------------------------------------------------------------
# WebAPI-Aufrufe (inkl. optionalem Token-Header)
# ---------------------------------------------------------------------------
function Get-VsApiHeaders {
    param([Parameter(Mandatory)]$Config)
    $headers = @{}
    if (-not [string]::IsNullOrWhiteSpace($Config.ReportToken)) {
        $headers['X-VirtuSphere-Token'] = $Config.ReportToken
    }
    $headers['X-VirtuSphere-Correlation'] = (Get-VsCorrelationId)
    $headers
}

function ConvertTo-VsUtf8JsonBytes {
    param([Parameter(Mandatory)]$Value, [int]$Depth = 6)
    $json = ConvertTo-Json -InputObject $Value -Depth $Depth
    # PowerShell enumerates collections written by a function. A byte[] written
    # directly therefore reaches Invoke-RestMethod as object[]; its body binder
    # no longer takes the binary branch and converts that object to text. The
    # unary comma is consumed by the function-output pipeline and emits the
    # byte[] itself as one object, preserving both its CLR type and exact bytes.
    return ,([Text.Encoding]::UTF8.GetBytes($json))
}

# Baut die Basis-URL. Das Schema kommt aus der Registry (Scheme=https), Default
# bleibt http (LAN-Projektziel). EINZIGE Schema-Stelle der Server-Skripte.
function Get-VsApiBaseUrl {
    param([Parameter(Mandatory)]$Config)
    $scheme = if ($Config.Scheme) { [string]$Config.Scheme } else { 'http' }
    return ('{0}://{1}' -f $scheme, $Config.WebApi)
}

# TLS-Vorbereitung fuer Windows PowerShell 5.1. Zwilling der gleichnamigen
# Funktion in clients\VirtuSphere-Client-Common.ps1 (ADR-0029 erlaubt Zwillinge
# ausdruecklich: die Client-Skripte kommen einzeln per MECM-Paket auf die VM und
# koennen diese Datei nicht laden).
#
# Warum es das hier ueberhaupt braucht: die Client-Seite machte es richtig, die
# Serverseite nicht. TLS 1.2 setzte AUSSCHLIESSLICH der Installer, in seinem
# eigenen Prozess; die vier Aufgaben laufen in eigenen Prozessen, und unter
# PS 5.1 ist der Vorgabewert von SecurityProtocol je nach Windows-Version zu alt
# (SSL3/TLS1). Ein Portal auf TLS 1.2+ haette die vier Aufgaben also mit einem
# Handshake-Fehler stillgelegt, waehrend Scheme=https laengst konfigurierbar war.
#
# Selbstsigniert wird ueber den HINTERLEGTEN FINGERABDRUCK vertraut, nicht durch
# Abschalten der Pruefung: ein Zertifikatswechsel bleibt damit eine bewusste
# Handlung (der Abruf schlaegt fehl, bis der neue Fingerabdruck eingetragen ist)
# statt einer dauerhaft blinden Verbindung, die jeder im Netz beantworten kann.
function Initialize-VsTls {
    param($Config)

    $scheme = if ($Config -and $Config.Scheme) { [string]$Config.Scheme } else { 'http' }
    if ($scheme -ne 'https') { return }

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    } catch { Write-Debug $_ }

    $pinned = if ($Config) { [string]$Config.CertThumbprint } else { '' }
    if ([string]::IsNullOrWhiteSpace($pinned)) { return }

    $expected = $pinned.ToUpperInvariant()
    try {
        [System.Net.ServicePointManager]::ServerCertificateValidationCallback = {
            param($senderObject, $certificate, $chain, $sslPolicyErrors)
            # Alle vier Parameter schreibt die Delegatensignatur von
            # RemoteCertificateValidationCallback vor, auch die zwei, die diese
            # Entscheidung nicht braucht: der Pin schaut auf das Zertifikat selbst,
            # nicht auf die Kette (die bei selbstsigniert ohnehin fehlschlaegt).
            $null = $senderObject, $chain
            if ($sslPolicyErrors -eq [System.Net.Security.SslPolicyErrors]::None) { return $true }
            if (-not $certificate) { return $false }
            # GetCertHashString() ist der SHA-1-Fingerabdruck ohne Trennzeichen,
            # dieselbe Form, die die MECM-Konsole und certlm.msc anzeigen. Wirft es
            # (kaputtes Handle, kein Zertifikat), ist die Antwort NEIN: ein
            # Fingerabdruck, den wir nicht lesen koennen, ist keiner, der passt.
            try {
                $actual = $certificate.GetCertHashString()
            } catch {
                Write-Debug $_
                return $false
            }
            return ($actual.ToUpperInvariant() -eq $expected)
        }.GetNewClosure()
    } catch { Write-Debug $_ }
}

# Normalisiert und validiert eine WebApi-Adresse auf die kanonische host:port-Form
# (kein Schema, kein Pfad, kein Trailing-Slash) und wirft bei klar kaputter
# Eingabe. Der Installer schreibt darueber in die Registry: Get-VsApiBaseUrl setzt
# das Schema selbst davor, ein mitgegebenes "http://" ergaebe sonst
# "http://http://...". Als reine Funktion in Common, damit Pester sie deckt.
function Convert-VsWebApi {
    param([Parameter(Mandatory)][string]$WebApi)
    $value = ($WebApi -replace '^\s*https?://', '').Trim().TrimEnd('/')
    if ($value -match '/') {
        throw "WebApi darf nur host:port sein, keinen Pfad: '$value' (Beispiel: virtusphere.lan:8021)."
    }
    if ($value -notmatch '^[A-Za-z0-9]([A-Za-z0-9.\-]*[A-Za-z0-9])?(:\d+)?$') {
        throw "WebApi ist kein gueltiges host:port: '$value' (Beispiel: virtusphere.lan:8021 oder 192.0.2.5:8021)."
    }
    return $value
}

# Liest den Antwort-Body aus einer fehlgeschlagenen Invoke-RestMethod-Exception.
#
# Das ist der Windows-PowerShell-5.1-Fallstrick, wegen dem die WebApp bisher ins
# Leere sprach: Invoke-RestMethod wirft bei 4xx/5xx eine WebException und wirft
# den Body dabei weg. Die WebApp baut aber genau dort ihre JSON-Envelope
# ({"error":"..."}) - und das Skript loggte nur "(400) Bad Request", nie den
# Grund. Wer den Fehler liest, will den Grund.
function Get-VsErrorDetail {
    param([Parameter(Mandatory)]$ErrorRecord)

    $detail = [string]$ErrorRecord.Exception.Message

    $response = $null
    if ($ErrorRecord.Exception.PSObject.Properties['Response']) {
        $response = $ErrorRecord.Exception.Response
    }
    $body = $null
    try {
        if ($ErrorRecord.ErrorDetails -and -not [string]::IsNullOrWhiteSpace([string]$ErrorRecord.ErrorDetails.Message)) {
            $body = [string]$ErrorRecord.ErrorDetails.Message
        }
    } catch { Write-Debug $_ }
    if (-not $response -and [string]::IsNullOrWhiteSpace($body)) { return $detail }
    try {
        # PS 5.1 / .NET Framework: HttpWebResponse mit Stream. Kein Vorab-Check auf
        # die Methode: sie kann als ScriptMethod, Methode oder gar nicht da sein,
        # und der try/catch faengt jeden dieser Faelle ohnehin ab.
        $stream = if ($response -and [string]::IsNullOrWhiteSpace($body)) { $response.GetResponseStream() } else { $null }
        if ($stream) {
            $reader = New-Object System.IO.StreamReader($stream)
            try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
        }
    } catch {
        # Der Body ist ein Bonus, kein Muss: die Statuszeile bleibt in jedem Fall.
        $body = $null
    }

    if ([string]::IsNullOrWhiteSpace($body)) { return $detail }

    # Die Envelope der WebApp ist {"error": "..."} bzw. {"message": "..."}.
    try {
        $parsed = $body | ConvertFrom-Json -ErrorAction Stop
        foreach ($field in 'error', 'message') {
            if ($parsed.PSObject.Properties[$field] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.$field)) {
                $message = Get-VsTruncatedUtf8 -Text ([string]$parsed.$field) -MaxBytes 512
                return ('{0} | WebApp: {1}' -f $detail, $message)
            }
        }
    } catch {
        # Kein JSON (z.B. eine nginx-Fehlerseite): gekuerzt anhaengen, damit der
        # Operator sieht, dass die Antwort gar nicht von der WebApp kam.
        $snippet = ($body -replace '\s+', ' ').Trim()
        if ($snippet.Length -gt 200) { $snippet = $snippet.Substring(0, 200) + '...' }
        if ($snippet) { return ('{0} | Antwort: {1}' -f $detail, $snippet) }
    }

    return $detail
}

# HTTP-Statuscode einer fehlgeschlagenen Anfrage, oder $null.
function Get-VsErrorStatusCode {
    param([Parameter(Mandatory)]$ErrorRecord)
    try {
        $response = $ErrorRecord.Exception.Response
        if ($response -and $response.StatusCode) { return [int]$response.StatusCode }
    } catch { Write-Debug $_ }
    return $null
}

# --- Laufkategorie eines Sync-Fehlers (AV-F30, PS-21, PS-26) ----------------
#
# Eine Exception, die eine feste Kategorie tragen soll, markiert sich selbst
# ueber Exception.Data. Der aeussere Catch liest nur die Markierung, nie den
# Fehlertext. Geschlossen: nur Kategorien aus VsRunSyncErrorCategories.
$script:VsRunCategoryMarkerKey = 'VsRunCategory'

function New-VsRunCategoryError {
    param(
        [Parameter(Mandatory)][string]$Message,
        [Parameter(Mandatory)][ValidateSet('source_changing', 'journal_blocked')][string]$Category
    )
    $exception = New-Object System.Exception $Message
    $exception.Data[$script:VsRunCategoryMarkerKey] = $Category
    return $exception
}

# Kategorie, mit der eine Exception markiert wurde, sonst $null.
function Get-VsExceptionRunCategory {
    param($ErrorRecord)
    if ($null -eq $ErrorRecord -or $null -eq $ErrorRecord.Exception) { return $null }
    $data = $ErrorRecord.Exception.Data
    if ($null -eq $data -or -not $data.Contains($script:VsRunCategoryMarkerKey)) { return $null }
    $value = [string]$data[$script:VsRunCategoryMarkerKey]
    if ($script:VsRunSyncErrorCategories -contains $value) { return $value }
    return $null
}

# Kategorie eines Schleifenfehlers nach Phase. Das Portal gilt als abgelehnt,
# wenn es mit einem HTTP-Status geantwortet hat; als nicht erreichbar nur, wenn
# gar keine Antwort kam. Eine markierte Exception gewinnt vor der Phase.
function Get-VsSyncFailureCategory {
    param(
        [Parameter(Mandatory)][string]$Phase,
        $ErrorRecord
    )
    $marked = Get-VsExceptionRunCategory -ErrorRecord $ErrorRecord
    if ($marked) { return $marked }
    switch ($Phase) {
        'portal' {
            if ($null -ne (Get-VsErrorStatusCode -ErrorRecord $ErrorRecord)) { return 'portal_rejected' }
            return 'portal_unreachable'
        }
        'journal' { return 'journal_blocked' }
        default { return 'mecm_unavailable' }
    }
}

# Detailtext fuer das Portal: Kategorie, dann der Fehlertext nach Schwaerzung
# (Geheimnisse ueber die Logging-Redaktion, Laufwerks- und UNC-Pfade) und
# Kuerzung auf 512 Bytes. Der Rohtext bleibt dem lokalen Log vorbehalten.
function Get-VsRunFailureDetail {
    param(
        [Parameter(Mandatory)][string]$Category,
        [Parameter(Mandatory)]$ErrorRecord
    )
    $text = [string](Get-VsErrorDetail -ErrorRecord $ErrorRecord)
    $safe = Protect-VsLogText -Text $text
    # UNC zuerst, dann Laufwerkspfade: Zwischensegmente duerfen Leerzeichen tragen
    # (Program Files), das letzte Segment endet am naechsten Leerraum.
    $safe = [regex]::Replace($safe, '\\\\[^\s''"]+', '<Pfad>')
    $safe = [regex]::Replace($safe, '[A-Za-z]:\\(?:[^\\\r\n:*?"<>|]+\\)*[^\s\\''"<>|]*', '<Pfad>')
    $safe = [regex]::Replace($safe, '[\x00-\x1F\x7F]+', ' ').Trim()
    $bounded = Get-VsTruncatedUtf8 -Text $safe -MaxBytes 512
    return ('{0}: {1}' -f $Category, $bounded)
}

function Invoke-VsApi {
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][string]$Path,          # z.B. /mecm-api.php?action=getDeviceList
        [ValidateSet('GET', 'POST')][string]$Method = 'GET',
        $Body = $null,
        [int]$TimeoutSec = 15
    )

    $params = @{
        Uri        = ('{0}{1}' -f (Get-VsApiBaseUrl -Config $Config), $Path)
        Method     = $Method
        TimeoutSec = $TimeoutSec
        Headers    = (Get-VsApiHeaders -Config $Config)
    }
    if ($null -ne $Body) {
        # -InputObject statt Pipeline: Windows PowerShell 5.1 packt eine
        # einelementige Liste auf dem Weg durch die Pipeline aus und serialisiert
        # sie als Objekt statt als Array. Der Packages-Sync ist der einzige
        # Aufrufer, der eine Liste sendet; bei genau einem Katalogeintrag
        # (frische Site) antwortet mecm_packages.php dann dauerhaft 400, weil es
        # ueber die Werte des Objekts iteriert und Strings statt Eintraege
        # findet. Dieselbe 5.1-Eigenart ist in mecm_new-device-sync.ps1 fuer die
        # Empfangsrichtung dokumentiert; hier ist die Senderichtung.
        # Ein fertiges byte[] geht unveraendert durch: Send-VsDeviceCauseReport
        # misst seinen kompakten Body vor dem Senden gegen die Bytegrenze, und
        # gesendet werden muss genau das Gemessene. Zuweisung je Zweig, nicht als
        # if-Ausdruck: dessen Pipeline wuerde das byte[] zu object[] aufzaehlen.
        if ($Body -is [byte[]]) {
            $params['Body'] = $Body
        } else {
            $params['Body'] = ConvertTo-VsUtf8JsonBytes -Value $Body -Depth 6
        }
        $params['ContentType'] = 'application/json; charset=utf-8'
    }

    Invoke-RestMethod @params
}

# H01-2: Eine 2xx-Antwort ist erst dann eine Quittung, wenn das Portal sie als
# solche schreibt. mecm_updateid.php antwortet nur nach dem Commit mit
# {"success": "..."}; Invoke-RestMethod laesst aber jede 2xx-Antwort durch, auch
# die HTML-Seite eines falschen Ziels oder Proxys. Wer danach lokal etwas
# loescht (die Membership-Journaleintraege) oder sich einen gesendeten Stand
# merkt (der Katalog-Hash im Packages-Sync), prueft vorher hier. Ohne
# success-Feld wirft die Funktion, damit der catch-Zweig des Aufrufers greift.
# Gleiche Pruefung wie der Client-Ready-ACK in clients/VirtuSphere-Client-Common.ps1.
function Assert-VsPortalSuccess {
    param(
        $Response,
        [Parameter(Mandatory)][string]$Operation
    )

    $value = $null
    if ($Response -is [System.Collections.IDictionary]) {
        $value = $Response['success']
    } elseif ($null -ne $Response -and $Response -isnot [string]) {
        $property = $Response.PSObject.Properties['success']
        if ($null -ne $property) { $value = $property.Value }
    }
    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) {
        throw ("Portal hat {0} nicht bestaetigt: Antwort ohne success-Feld." -f $Operation)
    }
}

# ===========================================================================
# Run-Report-Kanal (ADR-0018): mecm_report.php?action=reportRun
# ----------------------------------------------------------------------------
# Loest die frueheren Heartbeats ab (Send-VsHeartbeat ist entfernt: kein Aufrufer
# mehr, und die Serverseite nimmt action=heartbeat nur noch fuer Alt-Skripte an).
# Die drei Sync-Tasks melden Start UND Ergebnis
# jedes Laufs, der neue Site-Health-Task nur das Ergebnis. Die PHP-Seite
# (lib/run_report.php, lib/constants.php) ist die SSoT des Wire-Contracts; die
# Tabellen und Muster hier sind order-exakte Spiegel und duerfen nicht driften.
# ===========================================================================

# 32 Hex (klein) pro Lauf, neu je Iteration. Spiegelt VIRTUSPHERE_RUN_ID_PATTERN
# (/\A[0-9a-f]{32}\z/). Guid('N') ist bereits klein; ToLowerInvariant sichert es.
function New-VsRunId {
    return ([guid]::NewGuid().ToString('N')).ToLowerInvariant()
}

# Wire-Bounds (Spiegel von lib/constants.php).
$script:VsRunIntervalMinSeconds = 5       # VIRTUSPHERE_HEARTBEAT_INTERVAL_MIN_SECONDS
$script:VsRunIntervalMaxSeconds = 3600    # VIRTUSPHERE_HEARTBEAT_INTERVAL_MAX_SECONDS
$script:VsRunDurationMsMax       = 86400000 # VIRTUSPHERE_RUN_DURATION_MS_MAX
$script:VsRunScriptVersionMaxChars = 32   # VIRTUSPHERE_RUN_SCRIPT_VERSION_MAX_CHARS
# Das Detail wird in zwei Schritten gekuerzt. Erst auf 2048 UTF-8-Klartextbytes
# (gewoehnlicher Text bleibt damit vollstaendig). Dann beim Senden anhand der
# SERIALISIERTEN Laenge des ganzen Bodys, damit VIRTUSPHERE_CLIENT_EVENT_MAX_BODY_BYTES
# (= 8192, Spiegel lib/constants.php) nie ueberschritten wird: sonst antwortet der
# Server 413 und der Bericht geht verloren. Windows PowerShell 5.1 escaped <, >, &
# und ' als \u00XX (je 6 Bytes) sowie " und \ mit Backslash; Nicht-ASCII (z.B.
# Umlaute, Euro) bleibt unescaped und geht 1:1 als UTF-8 durch. 2048 Bytes lauter Hochzeichen
# wuerden daher rund 12 KB, deshalb kappt Limit-VsReportDetailToBody. Der Server
# kappt zusaetzlich bei 1024 Zeichen.
$script:VsReportDetailMaxBytes = 2048
$script:VsClientEventBodyMaxBytes = 8192  # VIRTUSPHERE_CLIENT_EVENT_MAX_BODY_BYTES
# Der Server speichert hoechstens so viele Zeichen (mb_substr). Format-VsRunDetail
# fuellt die Ursachenliste nur bis hierhin, damit der Server nie mitten in einer
# Ursache abschneidet und die Angabe "(+n weitere)" verliert (AR1).
$script:VsReportDetailMaxChars = 1024     # VIRTUSPHERE_CLIENT_EVENT_DETAIL_MAX_CHARS

# ---------------------------------------------------------------------------
# Build-Kennung und Installationsmanifest
# ---------------------------------------------------------------------------
# `git archive` ersetzt die Platzhalter in Powershell-MECM/BUILD.json
# (.gitattributes: export-subst) durch Commit und Commitdatum. Ein Git-Checkout
# behaelt die Platzhalter; der Build heisst dann "unbekannt" und wird nie
# geraten. Der Installer schreibt beim Aktivieren manifest.json in das
# Installationsverzeichnis: Build, Modus und SHA-256 jeder Serverdatei. Jede
# Aufgabe vergleicht beim Start ihre Dateien damit und haengt den Build an ihre
# Kennung im Laufbericht. So zeigt die Systemstatusseite, welcher Stand
# wirklich laeuft, und eine von Hand kopierte oder umkodierte Datei faellt auf
# (Anlass 15.10.2026: der Stand auf dem MECM-Server liess sich keinem Commit
# zuordnen).
$script:VsServerManifestName = 'manifest.json'
$script:VsServerBuildFileName = 'BUILD.json'
# Release-Nummer JJJJ.MM.N aus Powershell-MECM/VERSION. N hoechstens 99: dann
# bleibt jede Kennung mit Release innerhalb der 32 Wire-Zeichen.
$script:VsServerReleaseFileName = 'VERSION'
$script:VsReleasePattern = '^[0-9]{4}\.(0[1-9]|1[0-2])\.[1-9][0-9]?$'

function Get-VsServerBuildInfo {
    param([Parameter(Mandatory)][string]$PackageRoot)
    $result = [pscustomobject]@{ Commit = ''; Date = ''; Release = '' }
    $path = Join-Path $PackageRoot $script:VsServerBuildFileName
    try {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $raw = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ([string]$raw.commit -cmatch '^[0-9a-f]{40}$') {
                $result.Commit = [string]$raw.commit
                if ([string]$raw.date -match '^\d{4}-\d{2}-\d{2}$') { $result.Date = [string]$raw.date }
            }
        }
    } catch {
        Write-Debug $_
    }
    # VERSION wird unabhaengig von BUILD.json gelesen: ein Git-Checkout hat die
    # Datei, aber keinen eingesetzten Commit. Nur ein gueltiger Inhalt zaehlt.
    try {
        $releasePath = Join-Path $PackageRoot $script:VsServerReleaseFileName
        if (Test-Path -LiteralPath $releasePath -PathType Leaf) {
            $release = ([string](Get-Content -LiteralPath $releasePath -Raw -ErrorAction Stop)).Trim()
            if ($release -cmatch $script:VsReleasePattern) { $result.Release = $release }
        }
    } catch {
        Write-Debug $_
    }
    return $result
}

function New-VsServerManifest {
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string[]]$FileNames,
        [Parameter(Mandatory)]$Build,
        [Parameter(Mandatory)][string]$Mode
    )
    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($name in @($FileNames | Sort-Object)) {
        $path = Join-Path $Directory $name
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
        [void]$entries.Add([ordered]@{ path = $name; length = [long]$item.Length; sha256 = $hash })
    }
    $manifest = [ordered]@{
        schema_version = 1
        commit = [string]$Build.Commit
        commit_date = [string]$Build.Date
        release = $(if ($Build.PSObject.Properties['Release']) { [string]$Build.Release } else { '' })
        installed_at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        mode = $Mode
        files = $entries.ToArray()
    }
    $target = Join-Path $Directory $script:VsServerManifestName
    [IO.File]::WriteAllText($target, (($manifest | ConvertTo-Json -Depth 4) + "`n"), (New-Object Text.UTF8Encoding($false)))
    return $target
}

# Liest das Manifest und prueft jede eingetragene Datei. Zusaetzliche Dateien im
# Verzeichnis (Journal, Altdateien) sind kein Befund; sie werden nicht geladen.
function Get-VsServerFileSetState {
    param([Parameter(Mandatory)][string]$InstallDir)
    $state = [pscustomobject]@{ ManifestPresent = $false; Commit = ''; Date = ''; Release = ''; Checked = 0; Deviations = @() }
    $path = Join-Path $InstallDir $script:VsServerManifestName
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $state }
    $state.ManifestPresent = $true
    $deviations = New-Object System.Collections.Generic.List[string]
    try {
        $manifest = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ([string]$manifest.commit -cmatch '^[0-9a-f]{40}$') {
            $state.Commit = [string]$manifest.commit
            $state.Date = [string]$manifest.commit_date
        }
        # Eine fehlende oder ungueltige release ist keine Abweichung: aeltere
        # Manifeste haben kein Feld dafuer.
        if (($manifest.release -is [string]) -and ($manifest.release -cmatch $script:VsReleasePattern)) {
            $state.Release = [string]$manifest.release
        }
        $entries = @($manifest.files)
        if ([int]$manifest.schema_version -ne 1 -or $entries.Count -eq 0) { [void]$deviations.Add($script:VsServerManifestName) }
        foreach ($entry in $entries) {
            $name = [string]$entry.path
            if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\.ps1$') { [void]$deviations.Add($script:VsServerManifestName); continue }
            $file = Join-Path $InstallDir $name
            if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { [void]$deviations.Add($name); continue }
            $state.Checked++
            $item = Get-Item -LiteralPath $file -Force -ErrorAction Stop
            $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
            if ($item.Length -ne [long]$entry.length -or $hash -cne [string]$entry.sha256) { [void]$deviations.Add($name) }
        }
    } catch {
        Write-Debug $_
        [void]$deviations.Add($script:VsServerManifestName)
    }
    $state.Deviations = $deviations.ToArray()
    return $state
}

# Rein: Grundkennung plus Build. "+2026.10.1" = Release aus VERSION (bevorzugt,
# Entscheidung 16.10.2026; dann wird kein Commit angehaengt). Ohne gueltige
# Release: "+1234567" = Commit, "+unbekannt" = installiert aus einem
# Git-Checkout, "+ohne-manifest" = nicht ueber den Installer installiert.
# Nachsatz "-abw" = mindestens eine Datei weicht vom Manifest ab.
function Format-VsReportedScriptVersion {
    param([Parameter(Mandatory)][string]$BaseVersion, [Parameter(Mandatory)]$State)
    $suffix = 'unbekannt'
    $release = ''
    if ($null -ne $State.PSObject.Properties['Release']) { $release = [string]$State.Release }
    if (-not $State.ManifestPresent) {
        $suffix = 'ohne-manifest'
    } elseif ($release -cmatch $script:VsReleasePattern) {
        $suffix = $release
    } elseif ([string]$State.Commit -cmatch '^[0-9a-f]{40}$') {
        $suffix = ([string]$State.Commit).Substring(0, 7)
    }
    $value = '{0}+{1}' -f $BaseVersion, $suffix
    if (@($State.Deviations).Count -gt 0) { $value += '-abw' }
    if ($value.Length -gt $script:VsRunScriptVersionMaxChars) { $value = $value.Substring(0, $script:VsRunScriptVersionMaxChars) }
    return $value
}

# Einmal je Aufgabenstart nach Initialize-VsLog: prueft den Dateisatz, schreibt
# genau eine Zeile ins Tageslog und liefert die Kennung fuer jeden Laufbericht.
function Resolve-VsReportedScriptVersion {
    param([Parameter(Mandatory)][string]$BaseVersion, [Parameter(Mandatory)][string]$InstallDir)
    $state = Get-VsServerFileSetState -InstallDir $InstallDir
    $reported = Format-VsReportedScriptVersion -BaseVersion $BaseVersion -State $state
    if (-not $state.ManifestPresent) {
        Write-VsLog -Level WARN -Message ("Kein Installationsmanifest in {0}: Build unbekannt. Serverpaket mit install-VirtuSphere-MECM.ps1 installieren, nicht von Hand kopieren. Kennung {1}." -f $InstallDir, $reported)
    } elseif (@($state.Deviations).Count -gt 0) {
        Write-VsLog -Level WARN -Message ("Dateien weichen vom Installationsmanifest ab: {0}. Serverpaket vollstaendig mit dem Installer neu installieren. Kennung {1}." -f (@($state.Deviations) -join ', '), $reported)
    } else {
        $build = if ($state.Commit) { '{0} vom {1}' -f $state.Commit, $state.Date } else { 'unbekannt (aus einem Git-Checkout installiert)' }
        Write-VsLog -Message ("Build {0}; {1} Datei(en) wie installiert. Kennung {2}." -f $build, $state.Checked, $reported)
    }
    return $reported
}

# Untergrenze je Aufgabe: darunter kostet ein Lauf mehr als er einbringt (der
# Device-Sync fragt eine Liste ab, der Autoimporter kopiert Dateien und legt
# Applications an). Die Obergrenze ist fuer alle die des Wire-Contracts, denn
# ein Intervall, das der Report nicht tragen kann, wird beim Melden geklemmt -
# die Statusseite nennt dann einen Takt, in dem die Aufgabe gar nicht laeuft.
# Diese Tabelle ist die SSoT: die ValidateRange-Attribute von
# install-VirtuSphere-MECM.ps1 spiegeln sie, VirtuSphere.RunReport.Tests.ps1
# pinnt beide Seiten gegeneinander.
$script:VsIntervalBounds = [ordered]@{
    'device-sync'      = @{ Floor = 5;  Setting = 'DeviceSyncIntervalSeconds' }
    'packages-sync'    = @{ Floor = 10; Setting = 'PackagesSyncIntervalSeconds' }
    'autoimporter'     = @{ Floor = 30; Setting = 'ImporterIntervalSeconds' }
    'mecm-site-health' = @{ Floor = 60; Setting = 'SiteHealthIntervalSeconds' }
}

# Liefert den Takt, in dem die Aufgabe wirklich laeuft UND den sie meldet: eine
# Zahl, nie zwei. Ein Wert ausserhalb der Spanne wird geklemmt und die Korrektur
# protokolliert. Still zu klemmen hiesse, den Sleep und den Report auseinander
# laufen zu lassen: die Statusseite verspricht ("welcher Wert tatsaechlich
# gilt", help.stack_a6_p1) genau diesen einen Wert, und ab dem Dreifachen der
# gemeldeten Zahl faerbt sie die Zeile ein - eine Aufgabe stuende dauerhaft auf
# "Verzoegert", waehrend sie exakt das tut, was eingestellt wurde.
function Resolve-VsInterval {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][int]$Configured
    )

    if (-not $script:VsIntervalBounds.Contains($Source)) {
        throw ('Resolve-VsInterval: unbekannte Quelle {0}' -f $Source)
    }
    $floor = [int]$script:VsIntervalBounds[$Source].Floor
    $ceiling = $script:VsRunIntervalMaxSeconds

    $effective = $Configured
    if ($effective -lt $floor) { $effective = $floor }
    if ($effective -gt $ceiling) { $effective = $ceiling }

    if ($effective -ne $Configured) {
        Write-VsLog -Level WARN -Message (
            'Eingestelltes Intervall {0}s liegt ausserhalb der erlaubten Spanne {1}..{2}s - es gilt {3}s. Registry-Wert {4} korrigieren.' -f
                $Configured, $floor, $ceiling, $effective, $script:VsIntervalBounds[$Source].Setting)
    }

    return $effective
}

# Zustellfehler des Run-Reports werden hoechstens einmal pro Fenster ins
# Tageslog geschrieben (fire-and-forget: der Sync darf nie daran haengen).
$script:VsReportThrottleSeconds = 300
$script:VsReportLastFailureLog  = $null

# Erlaubte Summary-Schluessel je Quelle (Spiegel VIRTUSPHERE_RUN_SUMMARY_FIELDS).
$script:VsRunSummaryFields = @{
    'device-sync'      = @('received', 'imported', 'item_failures', 'data_warnings', 'resource_update_failures')
    'packages-sync'    = @('packages', 'task_sequences', 'sent', 'unchanged')
    'autoimporter'     = @('folders', 'created', 'removed', 'open_points', 'unchanged', 'templates_outdated', 'scan')
    'mecm-site-health' = @('site_code', 'provider', 'raw_status')
}
# Summary-Schluessel, deren Wert ein kurzer String ist statt eines Zaehlers
# (Spiegel VIRTUSPHERE_RUN_SUMMARY_STRING_FIELDS). `scan` (full oder retry,
# SY3-a) kennt erst ein Portal ab 2026.11.8: Portal zuerst ausrollen, ein
# aelteres lehnt den unbekannten Schluessel mit 400 ab.
$script:VsRunSummaryStringFields = @('site_code', 'provider', 'scan')

# Fehlerkategorien der Sync-Quellen (Spiegel VIRTUSPHERE_RUN_SYNC_ERROR_CATEGORIES).
$script:VsRunSyncErrorCategories = @('portal_unreachable', 'mecm_unavailable', 'partial_failure', 'source_missing', 'catalog_conflict', 'journal_blocked', 'portal_rejected', 'source_changing')
# Site-Health-Kategorien mit fester Outcome-Bindung
# (Spiegel VIRTUSPHERE_RUN_SITE_ERROR_OUTCOME): ein Providerfehler ist grau
# (unknown), nie "MECM kritisch".
$script:VsRunSiteErrorOutcome = @{
    'site_warning'           = 'warning'
    'site_critical'          = 'fail'
    'provider_access_denied' = 'unknown'
    'provider_unreachable'   = 'unknown'
    'query_failed'           = 'unknown'
}

# Standortteile (Spiegel VIRTUSPHERE_SITE_PART* in lib/mecm_site_parts.php): Zaehlung
# der Standortsystemrollen und Komponenten, die MECM selbst als Warnung (1) oder
# kritisch (2) fuehrt, je Typname und Status. Nur Typnamen, nie Servernamen und
# nie MECM-Meldungstexte; das Muster laesst keinen Punkt, Backslash oder @ zu.
# Die Bewertung (Kernteil/unterstuetzend) macht allein das Portal.
# \A und \z statt ^ und $: $ liesse in .NET einen abschliessenden Zeilenumbruch zu.
$script:VsSitePartNamePattern = '\A[A-Za-z][A-Za-z0-9 _-]{0,63}\z'
$script:VsSitePartMaxEntries = 24
$script:VsSitePartStatuses = @(1, 2)
# Konsolenansicht "Since 12:00:00 AM" unter Monitoring > Component Status
# (SMS_ComponentSummarizer verlangt ein TallyInterval in der Abfrage).
$script:VsComponentTallyInterval = '0001128000100008'

# --- Ursachen eines Warnlaufs ----------------------------------------------
#
# Die Systemstatus-Karte zeigt "Datenwarnungen: 3" und klappt darunter das
# `detail` auf. Device-Sync und Autoimporter sendeten dort `-Detail $null`: die
# Zahl nannte keine VM, der Aufklappblock wurde gar nicht gerendert, und der
# naechste saubere Lauf ueberschrieb die 3 mit 0. Damit war die Warnung
# vollstaendig wertlos, obwohl VM- und Collection-Name schon auf der Leitung
# lagen.
#
# Das Vokabular ist GESCHLOSSEN. Der Text landet unveraendert auf einer
# Portalseite, also darf er nicht aus einer Exception-Message stammen: die traegt
# je MECM-Version und -Sprache anderen Wortlaut und irgendwann einen Pfad oder
# einen Kontonamen. Ein Code plus die Namen, um die es geht, ist alles, was der
# Operator braucht, um die Zeile zu finden.
$script:VsRunCauseVocabulary = @(
    'mission_missing',           # VM ohne Mission: nichts zuzuweisen
    'mac_missing',               # VM ohne PXE-MAC: keine Netzwerkkarte auf der WDS-Portgruppe mit MAC (PXE kann nie greifen)
    'pxe_nic_ambiguous',         # mehrere Netzwerkkarten auf der WDS-Portgruppe: keine eindeutige PXE-MAC
    'mac_conflict',              # Rolloutname mit fremder MAC ODER MAC mit fremdem Namen
    'device_import_failed',      # Import-CMComputerInformation fehlgeschlagen
    # --- Identitaet des Rolloutnamens (Etappe 14D, ADR-0043) ---------------
    #
    # Bewusst KEIN `device_name_conflict`: ein Name mit fremder MAC und eine MAC
    # mit fremdem Namen sind dieselbe Frage aus zwei Richtungen, und zwei Codes
    # dafuer haetten den Operator zwei verschiedene Zeilen suchen lassen. Der
    # eine bestehende `mac_conflict` traegt beide Richtungen weiter.
    'device_name_invalid',       # Rolloutname fehlt oder ist kein NetBIOS-Name: kein Import moeglich
    'device_identity_ambiguous', # mehrere MECM-Datensaetze passen auf Name/MAC/ResourceID
    'previous_resource_present', # Tombstone: das alte MECM-Geraet ist noch da und muss von Hand geloescht werden
    'resource_id_missing',       # gebundene ResourceID existiert in MECM nicht mehr
    'resource_mac_conflict',     # gebundene ResourceID traegt eine andere MAC als das Portal
    'stale_rollout_revision',    # Portal wies die Rueckmeldung als veraltete Rolloutrevision ab (409)
    'collection_missing',        # Zielcollection existiert nicht
    'collection_assign_failed',  # Add-CMDeviceCollectionDirectMembershipRule fehlgeschlagen
    'collection_update_failed',  # Invoke-CMCollectionUpdate fehlgeschlagen
    'collection_folder_failed',  # Ordner/Verschieben fehlgeschlagen
    'collection_remove_failed',  # Remove der EIGENEN Regel fehlgeschlagen (ADR-0034)
    'membership_provenance_invalid', # Owned-Regel ohne vollstaendige ID/Name/Typ-Provenienz
    'membership_identity_ambiguous', # Collectionname/Desired-Typ nicht eindeutig
    'membership_query_failed',  # Live-Membership konnte nicht sicher gelesen werden
    'membership_operation_uncertain', # Journal-Intent ohne sicher quittiertes Remote-Ergebnis
    'membership_report_pending', # Bestaetigtes Remote-Ergebnis wurde replayt; Portalbestand neu lesen
    'membership_report_failed',  # Provenienz-Meldung ans Portal fehlgeschlagen (ADR-0034)
    'resource_id_pending',       # MECM hat noch keine ResourceID vergeben
    'resource_update_failed',    # ResourceID-Rueckmeldung ans Portal fehlgeschlagen
    'package_config_invalid',    # config.json unlesbar oder Pflichtfeld fehlt
    'package_content_failed',    # Hinweis (AV2): mindestens ein DP meldet einen Verteilfehler; sperrt nichts
    'package_content_in_progress', # Hinweis (AV2): MECM verteilt noch; sperrt nichts
    'package_content_unknown',   # eigene Application-/Auftragsidentitaet oder Verteilart nicht lesbar: kein Auftrag in diesem Lauf
    'package_content_request_failed', # Contentauftrag nicht moeglich (DP-Gruppe fehlt) oder von MECM nicht angenommen (AV2)
    'package_content_group_empty', # DP-Gruppe der Erstverteilung hat keine Mitglieder: kein Ziel fuer den Inhalt (AV-F27)
    'package_definition_drift',  # Application/Deployment-Type nicht eindeutig oder vertragswidrig
    'package_source_missing',    # files-Pfad des Paketordners fehlt
    'package_source_unreadable', # Paketordner nicht vollstaendig lesbar (gesperrte/halb kopierte Datei, Verknuepfung, Langpfad); ab dem 3. Versuch sichtbar (AUT1, F-5, F-6)
    'package_source_duplicate',  # zwei Paketordner mit demselben Namen-Version oder einem nur in Gross-/Kleinschreibung verschiedenen ProjectName (AUT1, F-8)
    'package_version_not_raised', # Dateien oder config.json geaendert, version nicht angehoben: kein MECM-Write (AV-R01)
    'package_version_not_higher', # neue version nicht hoeher als die hoechste vorhandene in MECM: nichts angelegt (AV-R02)
    'package_version_invalid',   # neue version nicht aus Zahlen und Punkten: nichts angelegt (AV-R03)
    'package_deploy_failed',     # New-CMApplicationDeployment fehlgeschlagen
    'package_deployto_missing',  # DeployTo-Collection existiert in MECM nicht (AR1, F-3); dauerhaft bis Konfig- oder MECM-Aenderung
    'package_deployto_ambiguous', # mehrere Collections tragen den DeployTo-Namen (AR1, F-3)
    'package_deployto_invalid',  # DeployTo nennt die eigene Collection des Pakets (AR1, F-16)
    'package_scan_failed',       # Paket brach mit einem MECM-Fehler ab, MECM antwortet; die uebrigen Pakete liefen weiter (AR1, F-4)
    'package_cleanup_failed',    # Alt-Version nicht vollstaendig entfernt
    'package_folder_failed',     # Application nicht in den Ordner VirtuSphere_Applications verschoben (PS-09, AV-F28)
    'package_template_failed'    # Vorlagen-install.ps1 nicht ueberschrieben
)

# Geraetebezogene Ursachen (MX1, FM-05): die 23 Codes des Vokabulars, die genau
# eine VM in der MECM-Warteschlange halten. Nur sie gehen als Paar aus VM-ID,
# Rolloutrevision und Code an reportDeviceCauses. Spiegel von
# VIRTUSPHERE_DEVICE_SYNC_CAUSES (Docker/WebAPI/lib/device_sync_cause_constants.php)
# in derselben Reihenfolge; ein Code je Zeile ohne Kommentar, weil beide Seiten
# die Liste der anderen per Regex lesen. collection_update_failed fehlt bewusst:
# es betrifft nur eine Collection. collection_missing und collection_folder_failed
# stehen hier, gepaart werden sie aber nur am Abschnitt einer VM (die Stelle
# entscheidet, nicht der Code).
$script:VsDeviceCauseCodes = @(
    'mission_missing'
    'mac_missing'
    'pxe_nic_ambiguous'
    'mac_conflict'
    'device_name_invalid'
    'device_identity_ambiguous'
    'previous_resource_present'
    'resource_id_missing'
    'resource_mac_conflict'
    'device_import_failed'
    'resource_id_pending'
    'stale_rollout_revision'
    'collection_missing'
    'collection_folder_failed'
    'collection_assign_failed'
    'collection_remove_failed'
    'membership_provenance_invalid'
    'membership_identity_ambiguous'
    'membership_query_failed'
    'membership_operation_uncertain'
    'membership_report_pending'
    'membership_report_failed'
    'resource_update_failed'
)

function New-VsRunCauseList {
    return New-Object System.Collections.Generic.List[string]
}

# Verteilzustand des Application-Contents (B7, ADR-0034):
# not_started | in_progress | succeeded | failed | unknown.
#
# Die boolesche Vorgaengerfrage ("ist ueberhaupt verteilt?") las Targeted > 0
# als erledigt, und NumberErrors las niemand: eine Verteilung, die auf jedem DP
# scheiterte, galt als fertig, der Autoimporter merkte den Stamp, die Karte
# blieb gruen, und jede Client-Installation schlug fehl. Mehrwertig entscheidet
# der Aufrufer selbst. Seit AV2 (ADR-0034 Amendment 7) ist der Stand nur noch
# Anzeige: failed und in_progress sind Hinweise, not_started waehlt die
# Erstverteilung, und nichts davon haelt Dateistand oder Deployments auf.
#
# Adressierung ausschliesslich ueber das eindeutig aufgeloeste Application-
# Objekt (-InputObject). Get-CMDistributionStatus -Id erwartet eine PackageID,
# keine CI_ID; -Name kann bei Mehrdeutigkeit das falsche Objekt treffen.
# `unknown` bei jeder Schema-/Identitaetsunsicherheit.
#
# Bewusst weiterhin die Summe ueber alle Verteilungspunkte, nicht "liegt er auf
# genau dieser DP-Gruppe": Get-CMDistributionStatus kennt die Gruppe nicht, und
# fuer die Installation, die genau eine DP-Gruppe anlegt, ist beides dasselbe
# (benannte Grenze, unveraendert).
function Get-VsContentDistributionSnapshot {
    param(
        [Parameter(Mandatory)][string]$ApplicationName,
        $Application = $null,
        [AllowNull()]$ExpectedSourceVersion = $null
    )
    try {
        if (-not $Application) {
            $applicationMatches = @(Get-CMApplication -Name $ApplicationName -Fast -ErrorAction Stop)
            if ($applicationMatches.Count -ne 1) { return [pscustomobject]@{ State = 'unknown'; SourceVersion = $null } }
            $Application = $applicationMatches[0]
        }
        $appName = if ($Application.PSObject.Properties['LocalizedDisplayName']) { [string]$Application.LocalizedDisplayName } else { '' }
        $ciId = if ($Application.PSObject.Properties['CI_ID']) { $Application.CI_ID } else { $null }
        $packageId = if ($Application.PSObject.Properties['PackageID']) { [string]$Application.PackageID } else { '' }
        if ($appName -ne $ApplicationName -or $null -eq $ciId -or [string]::IsNullOrWhiteSpace($packageId)) { return [pscustomobject]@{ State = 'unknown'; SourceVersion = $null } }
        $status = @(Get-CMDistributionStatus -InputObject $Application -ErrorAction Stop)
    } catch {
        Write-Debug $_
        return [pscustomobject]@{ State = 'unknown'; SourceVersion = $null }
    }
    if (@($status).Count -eq 0) { return [pscustomobject]@{ State = 'not_started'; SourceVersion = $null; TargetCount = 0 } }

    $targeted = 0
    $success = 0
    $distErrors = 0
    $inProgress = 0
    $unknown = 0
    $sourceVersions = @{}
    foreach ($entry in $status) {
        foreach ($field in @('Targeted', 'NumberSuccess', 'NumberErrors', 'NumberInProgress', 'NumberUnknown', 'SourceVersion')) {
            if (-not $entry.PSObject.Properties[$field]) { return [pscustomobject]@{ State = 'unknown'; SourceVersion = $null } }
        }
        $values = @{}
        foreach ($field in @('Targeted', 'NumberSuccess', 'NumberErrors', 'NumberInProgress', 'NumberUnknown', 'SourceVersion')) {
            $parsed = 0
            if (-not [int]::TryParse([string]$entry.$field, [ref]$parsed) -or $parsed -lt 0) { return [pscustomobject]@{ State = 'unknown'; SourceVersion = $null } }
            $values[$field] = $parsed
        }
        $sourceVersions[[int]$values.SourceVersion] = $true
        if ($null -ne $ExpectedSourceVersion) {
            $expected = 0
            if (-not [int]::TryParse([string]$ExpectedSourceVersion, [ref]$expected) -or $expected -lt 0) { return [pscustomobject]@{ State = 'unknown'; SourceVersion = $null } }
        }
        $targeted += $values.Targeted
        $success += $values.NumberSuccess
        $distErrors += $values.NumberErrors
        $inProgress += $values.NumberInProgress
        $unknown += $values.NumberUnknown
    }
    $uniformSourceVersion = if ($sourceVersions.Count -eq 1) { [int]@($sourceVersions.Keys)[0] } else { $null }
    if ($null -ne $ExpectedSourceVersion -and ($null -eq $uniformSourceVersion -or $uniformSourceVersion -ne $expected)) {
        return [pscustomobject]@{ State = 'in_progress'; SourceVersion = $uniformSourceVersion; TargetCount = $targeted }
    }
    $classified = $success + $distErrors + $inProgress + $unknown
    if ($classified -gt $targeted) { return [pscustomobject]@{ State = 'unknown'; SourceVersion = $uniformSourceVersion } }
    if ($distErrors -gt 0) { return [pscustomobject]@{ State = 'failed'; SourceVersion = $uniformSourceVersion; TargetCount = $targeted } }
    if ($sourceVersions.Count -gt 1) { return [pscustomobject]@{ State = 'in_progress'; SourceVersion = $null; TargetCount = $targeted } }
    if ($targeted -le 0) { return [pscustomobject]@{ State = 'not_started'; SourceVersion = $uniformSourceVersion; TargetCount = 0 } }
    if ($success -eq $targeted -and $inProgress -eq 0 -and $unknown -eq 0) { return [pscustomobject]@{ State = 'succeeded'; SourceVersion = $uniformSourceVersion; TargetCount = $targeted } }
    return [pscustomobject]@{ State = 'in_progress'; SourceVersion = $uniformSourceVersion; TargetCount = $targeted }
}

function Get-VsContentDistributionState {
    param(
        [Parameter(Mandatory)][string]$ApplicationName,
        $Application = $null,
        [AllowNull()]$ExpectedSourceVersion = $null
    )
    return (Get-VsContentDistributionSnapshot -ApplicationName $ApplicationName -Application $Application -ExpectedSourceVersion $ExpectedSourceVersion).State
}

# Stable provider identities for the Application package and its one managed
# Deployment Type. Application package/source versions are not a content
# revision for Applications: MECM keeps the package version at 1 and gives
# an updated Deployment Type a new ContentId. Callers therefore bind the
# distribution observation to these provider-owned identifiers instead of
# inferring completion from SourceVersion growth.
function Get-VsApplicationContentIdentity {
    param(
        [Parameter(Mandatory)]$Application,
        [Parameter(Mandatory)][string]$ExpectedName
    )
    foreach ($field in @('LocalizedDisplayName', 'ModelName', 'PackageID')) {
        if (-not $Application.PSObject.Properties[$field]) {
            return [pscustomobject]@{ State = 'unknown'; ModelName = ''; PackageId = '' }
        }
    }
    $name = [string]$Application.LocalizedDisplayName
    $modelName = [string]$Application.ModelName
    $packageId = [string]$Application.PackageID
    if ($name -ne $ExpectedName -or [string]::IsNullOrWhiteSpace($modelName) -or [string]::IsNullOrWhiteSpace($packageId)) {
        return [pscustomobject]@{ State = 'unknown'; ModelName = ''; PackageId = '' }
    }
    return [pscustomobject]@{ State = 'known'; ModelName = $modelName; PackageId = $packageId }
}

function Get-VsDeploymentTypeContentIdentity {
    param(
        [Parameter(Mandatory)]$DeploymentType,
        [Parameter(Mandatory)][string]$ExpectedName,
        [Parameter(Mandatory)][string]$ExpectedApplicationModelName
    )
    foreach ($field in @('AppModelName', 'ModelName', 'CI_UniqueID', 'ContentId')) {
        if (-not $DeploymentType.PSObject.Properties[$field]) {
            return [pscustomobject]@{ State = 'unknown'; DeploymentTypeModelName = ''; DeploymentTypeId = ''; ContentId = '' }
        }
    }
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($field in @('LocalizedDisplayName', 'DeploymentTypeName')) {
        if ($DeploymentType.PSObject.Properties[$field] -and -not [string]::IsNullOrWhiteSpace([string]$DeploymentType.$field)) {
            [void]$names.Add([string]$DeploymentType.$field)
        }
    }
    $appModelName = [string]$DeploymentType.AppModelName
    $deploymentTypeModelName = [string]$DeploymentType.ModelName
    $deploymentTypeId = [string]$DeploymentType.CI_UniqueID
    $contentId = [string]$DeploymentType.ContentId
    if ($names.Count -eq 0 -or $ExpectedName -notin @($names) -or $appModelName -cne $ExpectedApplicationModelName -or
        [string]::IsNullOrWhiteSpace($deploymentTypeModelName) -or [string]::IsNullOrWhiteSpace($deploymentTypeId) -or
        [string]::IsNullOrWhiteSpace($contentId)) {
        return [pscustomobject]@{ State = 'unknown'; DeploymentTypeModelName = ''; DeploymentTypeId = ''; ContentId = '' }
    }
    return [pscustomobject]@{
        State = 'known'; DeploymentTypeModelName = $deploymentTypeModelName
        DeploymentTypeId = $deploymentTypeId; ContentId = $contentId
    }
}

# Hat die DP-Gruppe der Erstverteilung Mitglieder? (AV-F27)
#
# Eine Gruppe ohne Verteilungspunkt bekommt nie ein Verteilziel. Der
# Erstauftrag blieb dann ohne Bindung dauerhaft "unterwegs", und die Ursache stand
# nirgends. Die Antwort kommt aus der Gruppe selbst, nicht aus dem Verteilstand, damit
# eine verzoegerte Projektion nicht als leere Gruppe gilt.
#
# Liefert 'empty' (Gruppe ohne Mitglieder), 'has_members' oder 'unknown'. Unsicherheit
# (fehlender Name, Providerfehler, Gruppe nicht eindeutig) ist 'unknown' und
# aendert am bisherigen Verhalten nichts.
function Get-VsDistributionPointGroupState {
    param([string]$GroupName)
    if ([string]::IsNullOrWhiteSpace($GroupName)) { return 'unknown' }
    try {
        $groups = @(Get-CMDistributionPointGroup -Name $GroupName -ErrorAction Stop)
        if ($groups.Count -ne 1) { return 'unknown' }
        $points = @(Get-CMDistributionPoint -DistributionPointGroup $groups[0] -ErrorAction Stop)
        if ($points.Count -eq 0) { return 'empty' }
        return 'has_members'
    } catch {
        Write-Debug $_
        return 'unknown'
    }
}

# Liegt diese Collection oder Application schon im VirtuSphere-Ordner?
#
# Auch hier gilt Unsicherheit als "ja": ein wiederholtes Move-CMObject auf ein
# Objekt, das schon dort liegt, ist harmlos, aber eine Fehlmeldung pro Durchlauf
# ist es nicht. Die Unsicherheit steht seit AUT1 (F-14) einmal je Objekt und
# Prozess im Log, statt still ein Providerproblem zu verdecken. Der ObjectPath
# traegt den Ordnerpfad OHNE Site-Drive-Praefix und ohne Knotentyp
# ('/VirtuSphere_Applications'), Move-CMObject erwartet ihn MIT. Verglichen wird
# deshalb der Ordnername als ganzes einziges Segment (F-14): '-like *Leaf' liess
# 'X_VirtuSphere_Applications' und jeden Unterordner gleichen Namens als
# "schon dort" durch. Gross-/Kleinschreibung wie MECM ohne Unterschied.
$script:VsOrgFolderUncertainLogged = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

function Test-VsInOrgFolder {
    param(
        [Parameter(Mandatory)][Alias('Object')]$Collection,
        [Parameter(Mandatory)][string]$FolderPath
    )
    try {
        $current = [string]$Collection.ObjectPath
    } catch {
        $label = try { [string]$(if ($Collection.PSObject.Properties['Name']) { $Collection.Name } else { $Collection.LocalizedDisplayName }) } catch { '' }
        if ($script:VsOrgFolderUncertainLogged.Add($label)) {
            Write-VsLog -Level WARN -Context $label -Message ("Ordnerlage nicht lesbar ({0}); gilt als im Ordner, kein Verschub." -f $_.Exception.Message)
        }
        return $true
    }
    if ([string]::IsNullOrWhiteSpace($current)) { return $false }

    $leaf = ($FolderPath -split '\\')[-1]
    $segments = @($current.Trim() -split '[\\/]' | Where-Object { $_ -ne '' })
    return ($segments.Count -eq 1 -and $segments[0] -eq $leaf)
}

# Traegt der Paketordner schon das Vorlagen-install.ps1?
#
# Das Self-Healing lief nur im $isNew-Zweig: schlug das Kopieren dort fehl (Datei
# gesperrt, Share kurz weg), existierte die Application danach, der naechste
# Durchlauf war also nicht mehr "neu", und die paketeigene install.ps1 blieb fuer
# immer stehen - unter einer gruenen Karte, obwohl die Vorlage laut Vertrag
# gewinnt. Verglichen wird der Inhalt, nicht das Datum: Copy-Item -Force setzt
# die Zeitstempel, ein Hash-Vergleich beantwortet dagegen genau die Frage, ob
# noch kopiert werden muss.
#
# Anders als bei den beiden Helfern oben gilt Unsicherheit hier als "nein":
# ein erneutes Kopieren ist idempotent, und ein unlesbarer Hash ist selbst ein
# offener Punkt, der gemeldet werden soll.
function Test-VsTemplateScriptCurrent {
    param(
        [Parameter(Mandatory)][string]$TemplateFile,
        [Parameter(Mandatory)][string]$PackageFile
    )
    # Eine vorhandene paketeigene install.ps1 ist auch ohne Vorlage ein
    # ausfuehrbares Bestandspaket. Fehlen beide Dateien, ist das Paket dagegen
    # unvollstaendig und darf nicht als aktuell in die MECM-Definition gelangen.
    if (-not (Test-Path -LiteralPath $TemplateFile -PathType Leaf)) {
        if (-not (Test-Path -LiteralPath $PackageFile -PathType Leaf)) { return $false }
        try {
            [void](Get-FileHash -LiteralPath $PackageFile -Algorithm SHA256 -ErrorAction Stop)
            return $true
        } catch {
            Write-Debug $_
            return $false
        }
    }
    if (-not (Test-Path -LiteralPath $PackageFile -PathType Leaf)) { return $false }   # erwartete generierte Datei fehlt

    try {
        $template = (Get-FileHash -LiteralPath $TemplateFile -Algorithm SHA256 -ErrorAction Stop).Hash
        $package = (Get-FileHash -LiteralPath $PackageFile -Algorithm SHA256 -ErrorAction Stop).Hash
    } catch {
        Write-Debug $_
        return $false
    }
    return ($template -eq $package)
}

# Uebergangsmodus Altvorlage (MC-R4, verengt am 15.10.2026). Eine Vorlage ganz
# ohne reporting-Eintrag stammt aus einem Stand vor dem Paketreporter
# (22.09.2026) und bleibt unter -ServerOnly eingefroren. Fuer sie gilt bis zum
# Cutover der damalige Vertrag: nur install.ps1 wird in die Pakete abgeglichen,
# kein Reporter erreicht Pakete oder Clients. Ein vorhandener, aber
# unvollstaendiger oder beschaedigter reporting-Satz ist KEIN Altbestand und
# bleibt package_template_failed. Der volle Installer legt reporting immer an,
# damit endet der Modus mit dem Cutover von selbst.
function Test-VsLegacyPackageTemplate {
    param([Parameter(Mandatory)][string]$TemplateRoot)
    return ((Test-Path -LiteralPath (Join-Path $TemplateRoot 'install.ps1') -PathType Leaf) -and
        -not (Test-Path -LiteralPath (Join-Path $TemplateRoot 'reporting')))
}

# SHA-256 einer Paketdatei fuer den Stempel. Eine gesperrte oder gerade
# geschriebene Datei ist ein Quellzustand im Wandel (source_changing), kein
# MECM-Ausfall: der Aufrufer soll weder die Verbindung zuruecksetzen noch pausieren.
function Get-VsStampFileHash {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Relative
    )
    try {
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash
    } catch {
        # Get-FileHash verpackt den Lesefehler in WriteErrorException mit der Id
        # FileReadError; ein direkter IOException-Treffer zaehlt ebenso.
        $inner = $_.Exception
        $locked = ($inner -is [System.IO.IOException]) -or ($inner.InnerException -is [System.IO.IOException]) -or ([string]$_.FullyQualifiedErrorId -like 'FileReadError*')
        if ($locked) {
            throw (New-VsRunCategoryError -Message ("Paketdatei ist gesperrt oder nicht lesbar: {0}" -f $Relative) -Category 'source_changing')
        }
        throw
    }
}

# Hash-Cache des Datei-Stamps (AV-F13, AL1 09.11.2026). Der Autoimporter bildet
# den Stamp jede Minute ueber den ganzen files-Baum; ohne Cache las er dafuer
# jedesmal jeden Installer vollstaendig. Ein Eintrag gilt nur, solange voller
# Pfad (ordinal), Laenge, LastWriteTimeUtc und die NTFS-Aenderungszeit
# (ChangeTime) gleich sind. ChangeTime schreibt das Dateisystem bei jeder
# Inhalts- oder Metadatenaenderung fort, auch wenn ein Werkzeug die
# LastWriteTime danach zuruecksetzt (robocopy /COPY:T, SetFileTime); sie ist
# ueber die normalen Datei-APIs nicht setzbar. Der Cache lebt im Prozess: nach
# einem Neustart wird einmal alles gehasht. Der Stamp selbst bleibt unveraendert
# (gleicher Inhalt, gleicher Stamp, keine Neuverteilung).
#
# Grenzen gegen falsches Gruen:
# - Ohne lesbare ChangeTime (Add-Type gesperrt, Dateisystem ohne ChangeTime)
#   wird die Datei nie gemerkt, sondern wie vor AL1 jeden Lauf gehasht.
# - Eine Datei, deren LastWriteTime oder ChangeTime juenger als SettleSeconds
#   ist (oder in der Zukunft liegt), wird nie gemerkt, sondern jeden Lauf neu
#   gehasht ("racy" Eintraege wie bei git). Eine gerade kopierte oder
#   geschriebene Datei landet so nicht mit einem Zwischenstand im Cache.
# - Ein Eintrag verfaellt zufaellig zwischen der Haelfte und dem Ganzen von
#   MaxAgeSeconds; dann wird die Datei wieder voll gehasht. Zufaellig, damit
#   nicht alle Eintraege im selben Lauf verfallen: ein voller Hash in einem Lauf
#   dauert so lange wie frueher jeder Lauf und ueberschritte die Meldefrist des
#   Portals, die sich nach der Dauer des letzten Laufs richtet. 0 schaltet den
#   Ablauf ab.
$script:VsStampHashCache = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
$script:VsStampHashCacheSettleSeconds = 120
$script:VsStampHashCacheMaxAgeSeconds = 86400
$script:VsStampHashCacheRandom = New-Object System.Random
$script:VsFileChangeTimeReady = $null
# Laufspeicher (AR1, F-1): ein Hash je Datei je Lauf. Der Autoimporter bildet in
# einem Scan erst den Gesamtstamp und dann je Paket den Paketstamp ueber dieselben
# Dateien. Der Hash-Cache oben merkt eine gerade geschriebene Datei bewusst nicht
# (racy), also wurde genau die Datei, die den Scan ausgeloest hat (etwa ein
# frisch kopierter Installer), zweimal voll gelesen. Der Laufspeicher gilt nur
# zwischen zwei Aufrufen von Start-VsStampHashRun (Beginn jedes Laufs; ohne
# diesen Aufruf ist er aus) und nur bei unveraenderter Laenge, LastWriteTime und
# ChangeTime; ohne lesbare ChangeTime merkt er nichts, wie der Cache.
$script:VsStampRunHashes = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
$script:VsStampRunActive = $false

function Clear-VsStampHashCache {
    $script:VsStampHashCache.Clear()
    $script:VsStampRunHashes.Clear()
}

# Grenze eines Laufs: verwirft den Laufspeicher des vorigen Laufs und schaltet ihn
# fuer diesen Lauf ein.
function Start-VsStampHashRun {
    $script:VsStampRunHashes.Clear()
    $script:VsStampRunActive = $true
    Reset-VsStampRunStats
}

function Set-VsStampRunHashEntry {
    param(
        [Parameter(Mandatory)][string]$FullName,
        [Parameter(Mandatory)][long]$Length,
        [Parameter(Mandatory)][long]$Ticks,
        [Parameter(Mandatory)][long]$ChangeTicks,
        [Parameter(Mandatory)][string]$Hash
    )
    if (-not $script:VsStampRunActive -or $ChangeTicks -le 0) { return }
    $script:VsStampRunHashes[$FullName] = [pscustomobject]@{ Length = $Length; Ticks = $Ticks; ChangeTicks = $ChangeTicks; Hash = $Hash }
}

# NTFS-ChangeTime einer Datei als .NET-Ticks (UTC) ueber FILE_BASIC_INFO. Oeffnet
# nur mit FILE_READ_ATTRIBUTES, also auch bei einer exklusiv gesperrten Datei.
# 0 heisst "nicht lesbar"; dann merkt der Cache die Datei nicht.
function Get-VsFileChangeTicks {
    param([Parameter(Mandatory)][string]$Path)
    if ($null -eq $script:VsFileChangeTimeReady) {
        try {
            if (-not ('VirtuSphere.FileChangeTime' -as [type])) {
                Add-Type -Language CSharp -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace VirtuSphere {
    public static class FileChangeTime {
        [StructLayout(LayoutKind.Sequential)]
        private struct FILE_BASIC_INFO {
            public long CreationTime, LastAccessTime, LastWriteTime, ChangeTime;
            public uint FileAttributes;
        }
        [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
        private static extern SafeFileHandle CreateFileW(string name, uint access, uint share,
            IntPtr securityAttributes, uint disposition, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError=true)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle handle, int infoClass,
            out FILE_BASIC_INFO info, uint size);

        // FILE_READ_ATTRIBUTES, FILE_SHARE_READ|WRITE|DELETE, OPEN_EXISTING,
        // FILE_FLAG_BACKUP_SEMANTICS; FileBasicInfo = 0.
        public static long GetUtcTicks(string path) {
            using (SafeFileHandle handle = CreateFileW(path, 0x80, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero)) {
                if (handle.IsInvalid) { return 0; }
                FILE_BASIC_INFO info;
                if (!GetFileInformationByHandleEx(handle, 0, out info, (uint)Marshal.SizeOf(typeof(FILE_BASIC_INFO)))) { return 0; }
                if (info.ChangeTime <= 0) { return 0; }
                return DateTime.FromFileTimeUtc(info.ChangeTime).Ticks;
            }
        }
    }
}
'@
            }
            $script:VsFileChangeTimeReady = $true
        } catch {
            $script:VsFileChangeTimeReady = $false
            Write-VsLog -Level WARN -Message ('Aenderungszeit der Paketdateien nicht lesbar, Hash-Cache des Datei-Stamps bleibt aus: {0}' -f $_.Exception.Message)
        }
    }
    if (-not $script:VsFileChangeTimeReady) { return 0L }
    try {
        return [VirtuSphere.FileChangeTime]::GetUtcTicks($Path)
    } catch {
        # Without kernel32 (pwsh outside Windows) the P/Invoke throws on the
        # first call. That is "not readable" as well: the cache stays off.
        $script:VsFileChangeTimeReady = $false
        Write-VsLog -Level WARN -Message ('Aenderungszeit der Paketdateien nicht lesbar, Hash-Cache des Datei-Stamps bleibt aus: {0}' -f $_.Exception.Message)
        return 0L
    }
}

function Get-VsStampHashCacheEntry {
    param(
        [Parameter(Mandatory)][string]$FullName,
        [Parameter(Mandatory)][long]$Length,
        [Parameter(Mandatory)][long]$Ticks,
        [Parameter(Mandatory)][long]$ChangeTicks
    )
    if ($ChangeTicks -le 0) { return $null }
    $entry = $null
    if (-not $script:VsStampHashCache.TryGetValue($FullName, [ref]$entry)) { return $null }
    if ($entry.Length -ne $Length -or $entry.Ticks -ne $Ticks -or $entry.ChangeTicks -ne $ChangeTicks) { return $null }
    if ($entry.ExpiresTicks -gt 0 -and [DateTime]::UtcNow.Ticks -ge $entry.ExpiresTicks) { return $null }
    return $entry.Hash
}

# Merkt einen frisch gelesenen Hash unter den Werten VOR dem Hashen. Der Aufrufer
# ruft das erst nach seiner Laengen-/Zeitpruefung. Hat sich die ChangeTime
# waehrend des Hashens bewegt, trifft der Eintrag nie wieder: der naechste Lauf
# liest die neue ChangeTime und hasht neu.
function Set-VsStampHashCacheEntry {
    param(
        [Parameter(Mandatory)][string]$FullName,
        [Parameter(Mandatory)][long]$Length,
        [Parameter(Mandatory)][long]$Ticks,
        [Parameter(Mandatory)][long]$ChangeTicks,
        [Parameter(Mandatory)][string]$Hash
    )
    [void]$script:VsStampHashCache.Remove($FullName)
    if ($ChangeTicks -le 0) { return }
    $now = [DateTime]::UtcNow.Ticks
    $settleTicks = [long]$script:VsStampHashCacheSettleSeconds * [TimeSpan]::TicksPerSecond
    if (($now - $Ticks) -lt $settleTicks -or ($now - $ChangeTicks) -lt $settleTicks) { return }
    $expires = 0L
    if ($script:VsStampHashCacheMaxAgeSeconds -gt 0) {
        $lifetime = [double]$script:VsStampHashCacheMaxAgeSeconds * (0.5 + 0.5 * $script:VsStampHashCacheRandom.NextDouble())
        $expires = $now + [long]($lifetime * [TimeSpan]::TicksPerSecond)
    }
    $script:VsStampHashCache[$FullName] = [pscustomobject]@{
        Length = $Length; Ticks = $Ticks; ChangeTicks = $ChangeTicks; Hash = $Hash; ExpiresTicks = $expires
    }
}

# Entfernte Dateien fallen aus dem Cache: alle Eintraege unter Root, die der
# vollstaendige Scan nicht mehr gesehen hat.
function Remove-VsStampHashCacheOrphans {
    param(
        [Parameter(Mandatory)][string]$Root,
        [AllowEmptyCollection()][string[]]$Seen = @()
    )
    $prefix = $Root.TrimEnd('\', '/') + '\'
    $keep = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($name in $Seen) { [void]$keep.Add($name) }
    foreach ($key in @($script:VsStampHashCache.Keys)) {
        if ($key.StartsWith($prefix, [StringComparison]::Ordinal) -and -not $keep.Contains($key)) {
            [void]$script:VsStampHashCache.Remove($key)
        }
    }
}

# Hash einer Stamp-Datei aus dem Cache oder frisch gelesen. Die Pruefung auf
# Aenderung waehrend des Scans bleibt beim Aufrufer: er merkt den Hash erst,
# wenn Laenge und Zeitstempel danach noch dieselben sind. $ChangeTicks traegt
# die ChangeTime von vor dem Hashen zum Aufrufer.
function Get-VsCachedStampFileHash {
    param(
        [Parameter(Mandatory)][System.IO.FileInfo]$File,
        [Parameter(Mandatory)][string]$Relative,
        [Parameter(Mandatory)][ref]$Fresh,
        [Parameter(Mandatory)][ref]$ChangeTicks
    )
    $ChangeTicks.Value = Get-VsFileChangeTicks -Path $File.FullName
    $script:VsStampRunStats.Files++
    $runEntry = $null
    if ($script:VsStampRunActive -and $ChangeTicks.Value -gt 0 -and $script:VsStampRunHashes.TryGetValue($File.FullName, [ref]$runEntry) -and
        $runEntry.Length -eq $File.Length -and $runEntry.Ticks -eq $File.LastWriteTimeUtc.Ticks -and $runEntry.ChangeTicks -eq $ChangeTicks.Value) {
        $Fresh.Value = $false
        $script:VsStampRunStats.CacheHits++
        return $runEntry.Hash
    }
    $cached = Get-VsStampHashCacheEntry -FullName $File.FullName -Length $File.Length -Ticks $File.LastWriteTimeUtc.Ticks -ChangeTicks $ChangeTicks.Value
    if ($cached) {
        $Fresh.Value = $false
        $script:VsStampRunStats.CacheHits++
        return $cached
    }
    $Fresh.Value = $true
    $hash = Get-VsStampFileHash -Path $File.FullName -Relative $Relative
    $script:VsStampRunStats.Hashed++
    $script:VsStampRunStats.HashedBytes += [long]$File.Length
    return $hash
}

# --- Dateiauswahl des Stamps (AUT1, F-17) ----------------------------------
#
# Eine Regel je Baum, als Daten statt viermal als Literal. Paketordner: -Force-
# Semantik, versteckte Dateien gehoeren zum Paket, MECM verteilt sie mit (AV-F26,
# PS-06). Verwaltungsdateien von Explorer und Finder (Thumbs.db, desktop.ini,
# .DS_Store), Office-Sperrdateien (~$, .~) und halb kopierte Dateien (.tmp,
# .partial) zaehlen nicht: sie aendern sich ohne Paketaenderung. MECM verteilt
# sie trotzdem mit; eine Aenderung nur an ihnen erkennt der Autoimporter nicht
# (Nutzer 28.11.2026, N5). Paketvorlage: nur .gitkeep faellt weg.
# Namen ohne Gross-/Kleinschreibung wie zuvor (-notmatch, -notin, -ne).
$script:VsStampFileRules = @{
    Package  = [pscustomobject]@{
        NamePatterns = @('^(\.~|~\$)', '^(?i:thumbs\.db|desktop\.ini|\.ds_store)$')
        Extensions   = @('.tmp', '.partial')
        Names        = @()
    }
    Template = [pscustomobject]@{
        NamePatterns = @()
        Extensions   = @()
        Names        = @('.gitkeep')
    }
}

# Laufzaehler des Stamps (AUT1, F-9): Start-VsStampHashRun setzt sie je Lauf
# zurueck, die Abschlusszeile des Autoimporters nennt sie.
$script:VsStampRunStats = [pscustomobject]@{ Files = 0; Hashed = 0; HashedBytes = 0L; CacheHits = 0 }

function Reset-VsStampRunStats {
    $script:VsStampRunStats.Files = 0
    $script:VsStampRunStats.Hashed = 0
    $script:VsStampRunStats.HashedBytes = 0L
    $script:VsStampRunStats.CacheHits = 0
}

# Ein Quellordner, der sich nicht vollstaendig lesen laesst (AUT1, F-5, F-6). Der
# Grund bleibt im Log; das Portal sieht package_source_unreadable mit dem Ordner.
#   locked         Datei gesperrt oder nicht lesbar (Virenscanner, offenes Handle)
#   changing       Datei oder Dateiliste hat sich waehrend des Scans geaendert
#   link           Verknuepfung (Junction, Symlink): wird nicht verfolgt (N3)
#   path_too_long  Pfad laenger als das Dateisystem-API erlaubt
#   access_denied  Ordner oder Datei ohne Leserecht
function New-VsStampUnreadableError {
    param(
        [Parameter(Mandatory)][string]$Message,
        [Parameter(Mandatory)][ValidateSet('locked', 'changing', 'link', 'path_too_long', 'access_denied')][string]$Reason
    )
    $err = New-VsRunCategoryError -Message $Message -Category 'source_changing'
    $err.Data['VsStampUnreadableReason'] = $Reason
    return $err
}

# Grund eines markierten Lesefehlers der Paketquelle oder '' (kein Quellfehler).
# Nur Markierungen zaehlen: im Paketrahmen kann ein MECM-Cmdlet selbst eine
# UnauthorizedAccessException werfen, das ist kein unlesbarer Ordner.
function Get-VsStampUnreadableReason {
    param([Parameter(Mandatory)]$ErrorRecord)
    $exception = if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $ErrorRecord.Exception } else { $ErrorRecord }
    for ($e = $exception; $null -ne $e; $e = $e.InnerException) {
        if ($e.Data -and $e.Data.Contains('VsStampUnreadableReason')) { return [string]$e.Data['VsStampUnreadableReason'] }
    }
    if ($ErrorRecord -is [System.Management.Automation.ErrorRecord] -and
        (Get-VsExceptionRunCategory -ErrorRecord $ErrorRecord) -eq 'source_changing') { return 'locked' }
    return ''
}

# Dateisystemgrund eines unmarkierten .NET-Fehlers (nur fuer reine Dateisystem-
# aufrufe): path_too_long, access_denied oder ''.
function Get-VsFileSystemFailureReason {
    param([Parameter(Mandatory)]$ErrorRecord)
    $exception = if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $ErrorRecord.Exception } else { $ErrorRecord }
    for ($e = $exception; $null -ne $e; $e = $e.InnerException) {
        if ($e -is [System.IO.PathTooLongException]) { return 'path_too_long' }
        if ($e -is [System.UnauthorizedAccessException]) { return 'access_denied' }
    }
    return ''
}

# Alle Stamp-Dateien unter $Root, ohne Verknuepfungen zu verfolgen (AUT1, F-5,
# N3): Get-ChildItem -Recurse folgt in Windows PowerShell 5.1 Junctions und
# Verzeichnis-Symlinks, ein Zyklus endete im Pfadlaengenfehler, ein Ziel ausserhalb
# des Baums wurde mitgehasht. Eine Verknuepfung im Baum ist jetzt ein Lesefehler
# des Ordners (Grund link): Stamp und MECM-Content sollen nicht auseinanderlaufen.
# Sortiert ordinal (F-19): die Kultur des Kontos (SYSTEM gegen interaktiv) aendert
# die Reihenfolge nicht mehr. -LegacyOrder sortiert wie bis autoimporter/2.4 nach
# der Kultur des Prozesses; nur der Uebergang der gespeicherten Manifeste (N1)
# braucht das.
function Get-VsStampFiles {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][ValidateSet('Package', 'Template')][string]$Kind,
        [switch]$LegacyOrder
    )
    $rule = $script:VsStampFileRules[$Kind]
    $files = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    $pending = New-Object System.Collections.Generic.Stack[System.IO.DirectoryInfo]
    $pending.Push((New-Object System.IO.DirectoryInfo -ArgumentList $Root))
    try {
        while ($pending.Count -gt 0) {
            $directory = $pending.Pop()
            foreach ($entry in $directory.GetFileSystemInfos()) {
                if (($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                    throw (New-VsStampUnreadableError -Message ("Verknuepfung im Paketordner wird nicht verfolgt: {0}" -f $entry.FullName.Substring($Root.Length).TrimStart('\', '/')) -Reason 'link')
                }
                if ($entry -is [System.IO.DirectoryInfo]) { $pending.Push($entry); continue }
                $name = $entry.Name
                $excluded = $rule.Names -contains $name -or $rule.Extensions -contains $entry.Extension
                foreach ($pattern in $rule.NamePatterns) { if ($name -match $pattern) { $excluded = $true } }
                if (-not $excluded) { $files.Add([System.IO.FileInfo]$entry) }
            }
        }
    } catch {
        # .NET-Fehler kommen in einer MethodInvocationException an; der Grund steht
        # in der inneren Exception.
        $reason = Get-VsFileSystemFailureReason -ErrorRecord $_
        if ($reason -eq 'path_too_long') { throw (New-VsStampUnreadableError -Message 'Pfad im Paketordner ist zu lang.' -Reason 'path_too_long') }
        if ($reason -eq 'access_denied') { throw (New-VsStampUnreadableError -Message 'Ordner oder Datei im Paketordner ist nicht lesbar (Zugriff verweigert).' -Reason 'access_denied') }
        throw
    }
    if ($LegacyOrder) { return @($files.ToArray() | Sort-Object FullName) }
    $array = $files.ToArray()
    $keys = [string[]]@($array | ForEach-Object { $_.FullName })
    [Array]::Sort($keys, $array, [StringComparer]::Ordinal)
    return $array
}

# Teile '<relativ>|<Laenge>|<Hash>' eines Baums. Ein Lesefehler einer Datei wirft
# (Grund locked); eine Aenderung waehrend des Scans wirft (Grund changing).
function Get-VsStampParts {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][ValidateSet('Package', 'Template')][string]$Kind,
        [string]$Prefix = '',
        [switch]$LegacyOrder
    )
    $label = if ($Kind -eq 'Template') { 'Paketvorlagendatei' } else { 'Paketdatei' }
    $files = @(Get-VsStampFiles -Root $Root -Kind $Kind -LegacyOrder:$LegacyOrder)
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($Root.Length).TrimStart('\', '/').Replace('\', '/')
        $beforeLength = $file.Length
        $beforeTicks = $file.LastWriteTimeUtc.Ticks
        $fresh = $false
        $changeTicks = 0L
        $hash = Get-VsCachedStampFileHash -File $file -Relative ($Prefix + $relative) -Fresh ([ref]$fresh) -ChangeTicks ([ref]$changeTicks)
        $after = New-Object System.IO.FileInfo -ArgumentList $file.FullName
        if (-not $after.Exists -or $after.Length -ne $beforeLength -or $after.LastWriteTimeUtc.Ticks -ne $beforeTicks) {
            throw (New-VsStampUnreadableError -Message ("{0} hat sich waehrend des Scans geaendert: {1}" -f $label, $relative) -Reason 'changing')
        }
        if ($fresh) {
            Set-VsStampHashCacheEntry -FullName $file.FullName -Length $beforeLength -Ticks $beforeTicks -ChangeTicks $changeTicks -Hash $hash
            Set-VsStampRunHashEntry -FullName $file.FullName -Length $beforeLength -Ticks $beforeTicks -ChangeTicks $changeTicks -Hash $hash
        }
        $parts.Add(('{0}{1}|{2}|{3}' -f $Prefix, $relative, $beforeLength, $hash))
    }
    $afterNames = @(Get-VsStampFiles -Root $Root -Kind $Kind -LegacyOrder:$LegacyOrder | ForEach-Object { $_.FullName })
    if ((@($files | ForEach-Object { $_.FullName }) -join "`n") -cne ($afterNames -join "`n")) {
        throw (New-VsStampUnreadableError -Message ("{0}liste hat sich waehrend des Scans geaendert." -f $label) -Reason 'changing')
    }
    Remove-VsStampHashCacheOrphans -Root $Root -Seen @($files | ForEach-Object { $_.FullName })
    return , $parts
}

function ConvertTo-VsStampHash {
    param([Parameter(Mandatory)][AllowEmptyCollection()]$Parts)
    $payload = @($Parts) -join "`n"
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($payload))).Replace('-', '')) } finally { $sha.Dispose() }
}

# Stamp eines Paketordners (das Manifest des Contentauftrags) oder, mit
# -TemplatePath, zusaetzlich der Vorlage. Fuer denselben Baum bytegleich zu
# autoimporter/2.4 bis auf die ordinale Sortierung (F-19); -LegacyOrder liefert
# den alten Wert, damit ein gespeichertes Manifest ohne Neuverteilung und ohne
# Warnung uebernommen wird (N1).
function Get-VsFilesManifestStamp {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$TemplateScript = '',
        [string]$TemplatePath = '',
        [switch]$LegacyOrder
    )
    if (-not (Test-Path -LiteralPath $Path)) { return 'missing' }
    $root = (Get-Item -LiteralPath $Path -Force -ErrorAction Stop).FullName.TrimEnd('\', '/')
    $parts = Get-VsStampParts -Root $root -Kind Package -LegacyOrder:$LegacyOrder
    if ($parts.Count -eq 0) { return 'empty' }

    if ($TemplateScript) {
        if (Test-Path -LiteralPath $TemplateScript) {
            $templateHash = (Get-FileHash -LiteralPath $TemplateScript -Algorithm SHA256 -ErrorAction Stop).Hash
            $parts.Add(('template|{0}' -f $templateHash))
        } else { $parts.Add('template|absent') }
    }
    if ($TemplatePath) {
        foreach ($part in (Get-VsTemplateStampParts -TemplatePath $TemplatePath)) { $parts.Add($part) }
    }
    return (ConvertTo-VsStampHash -Parts $parts)
}

function Get-VsTemplateStampParts {
    param([Parameter(Mandatory)][string]$TemplatePath)
    if (-not (Test-Path -LiteralPath $TemplatePath -PathType Container)) {
        $absent = New-Object System.Collections.Generic.List[string]
        $absent.Add('template-tree|absent')
        return , $absent
    }
    $templateRoot = (Get-Item -LiteralPath $TemplatePath -Force -ErrorAction Stop).FullName.TrimEnd('\', '/')
    return , (Get-VsStampParts -Root $templateRoot -Kind Template -Prefix 'template/')
}

# Dateistand des Autoimporters (AUT1, F-6, F-10): je Paketordner der Paketstamp,
# dazu die Vorlage. Ein unlesbarer Ordner blockiert nicht mehr alle Pakete (F-6
# "je Paket", Nutzer 28.11.2026): er steht mit seinem Grund in Unreadable und als
# fester Marker im Gesamtstamp, die uebrigen werden gescannt. Eine gesperrte Datei
# der VORLAGE gilt fuer alle Pakete und wirft weiter (source_changing). Lose
# Dateien direkt unter files gehoeren zu keinem Paket und zaehlen nicht.
# Folders ist ordinal; Set-VsImporterTreeFolder ersetzt einen Eintrag nach der
# Bearbeitung (F-10), Get-VsImporterTreeStamp bildet daraus den Gesamtstamp.
function Get-VsImporterTreeState {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$TemplatePath = ''
    )
    $folders = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $unreadable = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $root = (Get-Item -LiteralPath $Path -Force -ErrorAction Stop).FullName.TrimEnd('\', '/')
    foreach ($directory in @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction Stop)) {
        if (($directory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $folders[$directory.Name] = 'unreadable'
            $unreadable[$directory.Name] = 'link'
            continue
        }
        try {
            $folders[$directory.Name] = Get-VsFilesManifestStamp -Path $directory.FullName
        } catch {
            $reason = Get-VsStampUnreadableReason -ErrorRecord $_
            if ($reason -eq '') { $reason = Get-VsFileSystemFailureReason -ErrorRecord $_ }
            if ($reason -eq '') { throw }
            $folders[$directory.Name] = 'unreadable'
            $unreadable[$directory.Name] = $reason
        }
    }
    $templateParts = New-Object System.Collections.Generic.List[string]
    if ($TemplatePath) {
        foreach ($part in (Get-VsTemplateStampParts -TemplatePath $TemplatePath)) { $templateParts.Add([string]$part) }
    }
    return [pscustomobject]@{ Folders = $folders; Unreadable = $unreadable; TemplateParts = $templateParts }
}

function Set-VsImporterTreeFolder {
    param([Parameter(Mandatory)]$TreeState, [Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$Stamp)
    $TreeState.Folders[$Folder] = $Stamp
}

function Get-VsImporterTreeStamp {
    param([Parameter(Mandatory)]$TreeState)
    [string[]]$names = @($TreeState.Folders.Keys)
    [Array]::Sort($names, [StringComparer]::Ordinal)
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($name in $names) { $parts.Add(('folder/{0}|{1}' -f $name, $TreeState.Folders[$name])) }
    foreach ($part in $TreeState.TemplateParts) { $parts.Add([string]$part) }
    return (ConvertTo-VsStampHash -Parts $parts)
}

# Prueft den vollstaendigen, von der Vorlage verwalteten Paketdateisatz. Die
# paketeigene config.json und Nutzlast unter powershell/ gehoeren ausdruecklich
# nicht dazu. Alte reporting-Generationen duerfen vorhanden bleiben, weil ein
# bereits gestarteter Wrapper seine Generation bis zum Ende festhaelt.
function Test-VsPackageTemplateSetCurrent {
    param(
        [Parameter(Mandatory)][string]$TemplateRoot,
        [Parameter(Mandatory)][string]$PackageRoot
    )
    try {
        if (Test-VsLegacyPackageTemplate -TemplateRoot $TemplateRoot) {
            return (Test-VsTemplateScriptCurrent -TemplateFile (Join-Path $TemplateRoot 'install.ps1') -PackageFile (Join-Path $PackageRoot 'install.ps1'))
        }
        $descriptorPath = Join-Path (Join-Path $TemplateRoot 'reporting') 'current.json'
        $wrapperPath = Join-Path $TemplateRoot 'install.ps1'
        if (-not (Test-Path -LiteralPath $wrapperPath -PathType Leaf) -or
            -not (Test-Path -LiteralPath $descriptorPath -PathType Leaf)) { return $false }
        $descriptor = Get-Content -LiteralPath $descriptorPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ([int]$descriptor.schema_version -ne 1 -or
            [string]$descriptor.bundle_id -notmatch '^[0-9a-f]{64}$' -or
            [string]$descriptor.wrapper_sha256 -notmatch '^[0-9a-f]{64}$') { return $false }
        $templateWrapperHash = (Get-FileHash -LiteralPath $wrapperPath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
        if ($templateWrapperHash -cne [string]$descriptor.wrapper_sha256) { return $false }

        $bundleRoot = Join-Path (Join-Path $TemplateRoot 'reporting') ([string]$descriptor.bundle_id)
        $manifestPath = Join-Path $bundleRoot 'manifest.json'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { return $false }
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ([int]$manifest.schema_version -ne 1 -or [string]$manifest.bundle_id -cne [string]$descriptor.bundle_id) { return $false }
        foreach ($contractName in @('common', 'logging', 'adapter', 'host')) {
            $manifestContract = $manifest.contracts.PSObject.Properties[$contractName]
            $descriptorContract = $descriptor.contracts.PSObject.Properties[$contractName]
            if ($null -eq $manifestContract -or $null -eq $descriptorContract -or
                [int]$manifestContract.Value -lt 1 -or [int]$manifestContract.Value -ne [int]$descriptorContract.Value) { return $false }
        }
        $entries = @($manifest.files)
        if ($entries.Count -lt 1) { return $false }
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach ($entry in $entries) {
            $relative = [string]$entry.path
            $length = 0L
            if ($relative -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\.ps1$' -or
                -not $seen.Add($relative) -or
                -not [long]::TryParse([string]$entry.length, [ref]$length) -or $length -lt 0 -or
                [string]$entry.sha256 -notmatch '^[0-9a-f]{64}$') { return $false }
            $source = Join-Path $bundleRoot $relative
            if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { return $false }
            $item = Get-Item -LiteralPath $source -Force -ErrorAction Stop
            if ($item.Length -ne $length -or
                (Get-FileHash -LiteralPath $source -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant() -cne [string]$entry.sha256) { return $false }
        }
        $orderedEntryNames = @($entries | ForEach-Object { [string]$_.path })
        if (($orderedEntryNames -join "`n") -cne (@($orderedEntryNames | Sort-Object) -join "`n")) { return $false }
        $bundleBasis = @($entries | ForEach-Object { '{0}|{1}|{2}' -f $_.path, ([long]$_.length), $_.sha256 }) -join "`n"
        $bundleSha = [Security.Cryptography.SHA256]::Create()
        try {
            $calculatedBundleId = ([BitConverter]::ToString($bundleSha.ComputeHash([Text.Encoding]::UTF8.GetBytes($bundleBasis))).Replace('-', '')).ToLowerInvariant()
        } finally { $bundleSha.Dispose() }
        if ($calculatedBundleId -cne [string]$descriptor.bundle_id) { return $false }
        $bundleNames = @(Get-ChildItem -LiteralPath $bundleRoot -File -Force -ErrorAction Stop | Sort-Object Name | ForEach-Object { $_.Name })
        $manifestNames = @(@($entries | ForEach-Object { [string]$_.path }) + 'manifest.json' | Sort-Object)
        if (($bundleNames -join "`n") -cne ($manifestNames -join "`n")) { return $false }

        foreach ($relative in @('install.ps1', 'reporting/current.json', ('reporting/{0}/manifest.json' -f $descriptor.bundle_id)) +
            @($entries | ForEach-Object { 'reporting/{0}/{1}' -f $descriptor.bundle_id, $_.path })) {
            $templateFile = Join-Path $TemplateRoot $relative
            $packageFile = Join-Path $PackageRoot $relative
            if (-not (Test-Path -LiteralPath $packageFile -PathType Leaf) -or
                (Get-Item -LiteralPath $templateFile -Force -ErrorAction Stop).Length -ne (Get-Item -LiteralPath $packageFile -Force -ErrorAction Stop).Length -or
                (Get-FileHash -LiteralPath $templateFile -Algorithm SHA256 -ErrorAction Stop).Hash -cne
                    (Get-FileHash -LiteralPath $packageFile -Algorithm SHA256 -ErrorAction Stop).Hash) { return $false }
        }
        return $true
    } catch {
        Write-Debug $_
        return $false
    }
}

# Publiziert eine Reporter-Generation zuerst und schaltet ihren Deskriptor
# zuletzt um. config.json und powershell/ bleiben Paketinhalt des Operators.
# Eine alte Generation wird absichtlich nicht geloescht; dafuer fehlt ein
# sicherer Leser-/Lebenszeitvertrag.
function Sync-VsPackageTemplateSet {
    param(
        [Parameter(Mandatory)][string]$TemplateRoot,
        [Parameter(Mandatory)][string]$PackageRoot
    )
    if (-not (Test-Path -LiteralPath $PackageRoot -PathType Container)) {
        throw ("Paketordner fehlt: {0}" -f $PackageRoot)
    }
    if (Test-VsLegacyPackageTemplate -TemplateRoot $TemplateRoot) {
        # Altvorlage: genau das Verhalten vor dem Paketreporter.
        $legacyTemplate = Join-Path $TemplateRoot 'install.ps1'
        $legacyTarget = Join-Path $PackageRoot 'install.ps1'
        Copy-Item -LiteralPath $legacyTemplate -Destination $legacyTarget -Force -ErrorAction Stop
        if (-not (Test-VsTemplateScriptCurrent -TemplateFile $legacyTemplate -PackageFile $legacyTarget)) {
            throw 'Kopie stimmt nach dem Schreiben nicht mit der Vorlage ueberein.'
        }
        return
    }
    $descriptorSource = Join-Path (Join-Path $TemplateRoot 'reporting') 'current.json'
    $descriptor = Get-Content -LiteralPath $descriptorSource -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $bundleId = [string]$descriptor.bundle_id
    if ($bundleId -notmatch '^[0-9a-f]{64}$') { throw 'Reporter-Deskriptor enthaelt keine gueltige Bundle-ID.' }
    $sourceBundle = Join-Path (Join-Path $TemplateRoot 'reporting') $bundleId
    $targetReporting = Join-Path $PackageRoot 'reporting'
    $targetBundle = Join-Path $targetReporting $bundleId
    New-Item -ItemType Directory -Path $targetReporting -Force -ErrorAction Stop | Out-Null
    if (Test-Path -LiteralPath $targetBundle -PathType Container) {
        $sourceFiles = @(Get-ChildItem -LiteralPath $sourceBundle -File -Force -ErrorAction Stop | Sort-Object Name)
        $targetFiles = @(Get-ChildItem -LiteralPath $targetBundle -File -Force -ErrorAction Stop | Sort-Object Name)
        if (($sourceFiles.Name -join "`n") -cne ($targetFiles.Name -join "`n")) {
            throw 'Vorhandene Reporter-Generation hat nicht den erwarteten vollstaendigen Dateisatz.'
        }
        foreach ($sourceFile in $sourceFiles) {
            $targetFile = Join-Path $targetBundle $sourceFile.Name
            if ($sourceFile.Length -ne (Get-Item -LiteralPath $targetFile -Force -ErrorAction Stop).Length -or
                (Get-FileHash -LiteralPath $sourceFile.FullName -Algorithm SHA256 -ErrorAction Stop).Hash -cne
                    (Get-FileHash -LiteralPath $targetFile -Algorithm SHA256 -ErrorAction Stop).Hash) {
                throw ('Vorhandene Reporter-Generation ist beschaedigt: {0}' -f $sourceFile.Name)
            }
        }
    } else {
        $stageBundle = Join-Path $targetReporting ('.stage-' + [guid]::NewGuid().ToString('N'))
        try {
            Copy-Item -LiteralPath $sourceBundle -Destination $stageBundle -Recurse -Force -ErrorAction Stop
            Move-Item -LiteralPath $stageBundle -Destination $targetBundle -ErrorAction Stop
        } finally {
            if (Test-Path -LiteralPath $stageBundle) { Remove-Item -LiteralPath $stageBundle -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
    $wrapperSource = Join-Path $TemplateRoot 'install.ps1'
    $wrapperTarget = Join-Path $PackageRoot 'install.ps1'
    Copy-Item -LiteralPath $wrapperSource -Destination $wrapperTarget -Force -ErrorAction Stop

    $descriptorTarget = Join-Path $targetReporting 'current.json'
    $descriptorTemp = Join-Path $targetReporting ('.current-' + [guid]::NewGuid().ToString('N') + '.json')
    $descriptorBackup = Join-Path $targetReporting ('.previous-' + [guid]::NewGuid().ToString('N') + '.json')
    $descriptorExisted = Test-Path -LiteralPath $descriptorTarget -PathType Leaf
    $descriptorReplaced = $false
    $descriptorPublished = $false
    try {
        Copy-Item -LiteralPath $descriptorSource -Destination $descriptorTemp -Force -ErrorAction Stop
        if ($descriptorExisted) {
            [IO.File]::Replace($descriptorTemp, $descriptorTarget, $descriptorBackup, $true)
            $descriptorReplaced = $true
        } else {
            Move-Item -LiteralPath $descriptorTemp -Destination $descriptorTarget -ErrorAction Stop
        }
        $descriptorPublished = $true
        if (-not (Test-VsPackageTemplateSetCurrent -TemplateRoot $TemplateRoot -PackageRoot $PackageRoot)) {
            throw 'Publizierter Paketvorlagensatz stimmt nach dem Umschalten nicht mit der Quelle ueberein.'
        }
    } catch {
        if ($descriptorReplaced -and (Test-Path -LiteralPath $descriptorBackup -PathType Leaf)) {
            [IO.File]::Replace($descriptorBackup, $descriptorTarget, $null, $true)
        } elseif ($descriptorPublished -and -not $descriptorExisted) {
            Remove-Item -LiteralPath $descriptorTarget -Force -ErrorAction SilentlyContinue
        }
        throw
    } finally {
        Remove-Item -LiteralPath $descriptorTemp -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $descriptorBackup -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------------------
# Contentauftraege (AV2, ADR-0034 Amendment 7)
# ---------------------------------------------------------------------------
# Ein Auftrag ist nur an Manifest und Application-Identitaet (ModelName,
# PackageID) gebunden. DP-Zustaende, DP-Zielmengen und Kopiernachweise sind
# Sache von MECM und sperren nichts. Je Manifest und Application nimmt MECM
# hoechstens einen Auftrag an: ein nicht bestaetigter Aufruf wird nur
# wiederholt, wenn MECM ihn nachweislich nicht angenommen hat.
#
# Schema 3 liegt unter ContentRequests. Der Schema-1/2-Bestand unter
# ContentTracking wird nur gelesen und uebernommen, nie veraendert: ein
# Rueckweg auf eine aeltere Serverversion findet ihn unveraendert vor.

# Hoechstens so oft liest ein ruhiger Lauf den Verteilstand der Pakete mit
# Hinweis neu. Das ist kein Abgleich und aendert nichts in MECM (AV-R07).
$script:VsDistributionHintRefreshSeconds = 1800

function Get-VsApplicationNameHash {
    param([Parameter(Mandatory)][string]$ApplicationName)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($ApplicationName))).Replace('-', ''))
    } finally { $sha.Dispose() }
}

# Alter Trackingschluessel (Schema 1/2), nur noch Lesequelle der Uebernahme.
function Get-VsPackageContentTrackingKey {
    param([Parameter(Mandatory)][string]$ApplicationName)
    return (Join-Path (Join-Path $script:VsRegistryPath 'ContentTracking') (Get-VsApplicationNameHash -ApplicationName $ApplicationName))
}

function Get-VsPackageContentRequestKey {
    param([Parameter(Mandatory)][string]$ApplicationName)
    return (Join-Path (Join-Path $script:VsRegistryPath 'ContentRequests') (Get-VsApplicationNameHash -ApplicationName $ApplicationName))
}

# State: none | intent | requested.
# Origin: current (Schema 3), migrated (aus ContentTracking uebernommen),
# invalid (Eintrag unvollstaendig, gilt als kein Auftrag), absent (kein
# Eintrag), unreadable (Registry nicht lesbar: kein Auftrag in diesem Lauf).
function New-VsContentRequestRecord {
    param(
        [Parameter(Mandatory)][ValidateSet('none', 'intent', 'requested')][string]$State,
        [Parameter(Mandatory)][ValidateSet('current', 'migrated', 'invalid', 'absent', 'unreadable')][string]$Origin,
        [string]$Manifest = '',
        [string]$RequestKind = '',
        [string]$ApplicationModelName = '',
        [string]$ApplicationPackageId = '',
        [string]$BaselineContentId = ''
    )
    return [pscustomobject]@{
        State = $State; Origin = $Origin; Manifest = $Manifest; RequestKind = $RequestKind
        ApplicationModelName = $ApplicationModelName; ApplicationPackageId = $ApplicationPackageId
        BaselineContentId = $BaselineContentId
    }
}

function Get-VsRegistryRecordText {
    param([AllowNull()]$Raw, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Raw -or -not $Raw.PSObject.Properties[$Name]) { return '' }
    return [string]$Raw.$Name
}

# Reiner Leser fuer Schema 3. $Raw ist das Ergebnis von Get-ItemProperty.
function ConvertFrom-VsContentRequestRecord {
    param([Parameter(Mandatory)][string]$ApplicationName, [AllowNull()]$Raw)
    $invalid = New-VsContentRequestRecord -State none -Origin invalid
    $schema = 0
    if (-not [int]::TryParse((Get-VsRegistryRecordText -Raw $Raw -Name 'Schema'), [ref]$schema) -or $schema -ne 3) { return $invalid }
    $state = Get-VsRegistryRecordText -Raw $Raw -Name 'State'
    $manifest = Get-VsRegistryRecordText -Raw $Raw -Name 'Manifest'
    $kind = Get-VsRegistryRecordText -Raw $Raw -Name 'RequestKind'
    $model = Get-VsRegistryRecordText -Raw $Raw -Name 'ApplicationModelName'
    $packageId = Get-VsRegistryRecordText -Raw $Raw -Name 'ApplicationPackageId'
    $baseline = Get-VsRegistryRecordText -Raw $Raw -Name 'BaselineContentId'
    if ((Get-VsRegistryRecordText -Raw $Raw -Name 'ApplicationName') -cne $ApplicationName -or
        $state -cnotin @('intent', 'requested') -or $manifest -cnotmatch '^[A-F0-9]{64}$' -or
        $kind -cnotin @('initial', 'update') -or [string]::IsNullOrWhiteSpace($model) -or
        [string]::IsNullOrWhiteSpace($packageId) -or [string]::IsNullOrWhiteSpace($baseline)) {
        return $invalid
    }
    return New-VsContentRequestRecord -State $state -Origin current -Manifest $manifest -RequestKind $kind `
        -ApplicationModelName $model -ApplicationPackageId $packageId -BaselineContentId $baseline
}

# Reine Uebernahme des Schema-1/2-Bestands. Uebernommen werden nur Manifest und
# Identitaet; die alte DP-Baseline (DistributionBaseline) und die gebundene
# ContentId zaehlen nicht mehr: ein ersetzter DP sperrte sonst fuer immer.
#  - Schema 2 pending/complete oder bestaetigter intent: requested
#  - Schema 2 unbestaetigter intent: intent (der Annahmenachweis entscheidet)
#  - Schema 1 pending/complete: requested ohne Identitaet; der Controller
#    prueft dann das Eigentum der Application wie bei einer neu angelegten
#  - alles andere: kein Auftrag (hoechstens ein neuer, dann Schema 3)
function ConvertFrom-VsLegacyContentTracking {
    param([Parameter(Mandatory)][string]$ApplicationName, [AllowNull()]$Raw)
    $invalid = New-VsContentRequestRecord -State none -Origin invalid
    $state = Get-VsRegistryRecordText -Raw $Raw -Name 'State'
    $manifest = Get-VsRegistryRecordText -Raw $Raw -Name 'Manifest'
    if ((Get-VsRegistryRecordText -Raw $Raw -Name 'ApplicationName') -cne $ApplicationName -or
        $manifest -cnotmatch '^[A-F0-9]{64}$') {
        return $invalid
    }
    $schema = 0
    [void][int]::TryParse((Get-VsRegistryRecordText -Raw $Raw -Name 'Schema'), [ref]$schema)
    if ($schema -ne 2) {
        if ($state -cin @('pending', 'complete')) {
            return New-VsContentRequestRecord -State requested -Origin migrated -Manifest $manifest -RequestKind update
        }
        return $invalid
    }
    $kind = Get-VsRegistryRecordText -Raw $Raw -Name 'RequestKind'
    $model = Get-VsRegistryRecordText -Raw $Raw -Name 'ApplicationModelName'
    $packageId = Get-VsRegistryRecordText -Raw $Raw -Name 'ApplicationPackageId'
    $baseline = Get-VsRegistryRecordText -Raw $Raw -Name 'BaselineContentId'
    $confirmed = Get-VsRegistryRecordText -Raw $Raw -Name 'RequestConfirmed'
    if ($kind -cnotin @('initial', 'update') -or [string]::IsNullOrWhiteSpace($model) -or
        [string]::IsNullOrWhiteSpace($packageId) -or [string]::IsNullOrWhiteSpace($baseline)) {
        return $invalid
    }
    $migratedState = if ($state -cin @('pending', 'complete') -or ($state -ceq 'intent' -and $confirmed -eq '1')) {
        'requested'
    } elseif ($state -ceq 'intent' -and $confirmed -eq '0') { 'intent' } else { '' }
    if ($migratedState -eq '') { return $invalid }
    return New-VsContentRequestRecord -State $migratedState -Origin migrated -Manifest $manifest -RequestKind $kind `
        -ApplicationModelName $model -ApplicationPackageId $packageId -BaselineContentId $baseline
}

function Read-VsRegistryKeyProperties {
    param([Parameter(Mandatory)][string]$Key)
    if (-not (Test-Path -LiteralPath $Key -ErrorAction Stop)) { return $null }
    return Get-ItemProperty -LiteralPath $Key -ErrorAction Stop
}

function Get-VsPackageContentRequest {
    param([Parameter(Mandatory)][string]$ApplicationName)
    try {
        $current = Read-VsRegistryKeyProperties -Key (Get-VsPackageContentRequestKey -ApplicationName $ApplicationName)
        if ($null -ne $current) { return ConvertFrom-VsContentRequestRecord -ApplicationName $ApplicationName -Raw $current }
        $legacy = Read-VsRegistryKeyProperties -Key (Get-VsPackageContentTrackingKey -ApplicationName $ApplicationName)
    } catch {
        Write-Debug $_
        return New-VsContentRequestRecord -State none -Origin unreadable
    }
    if ($null -eq $legacy) { return New-VsContentRequestRecord -State none -Origin absent }
    return ConvertFrom-VsLegacyContentTracking -ApplicationName $ApplicationName -Raw $legacy
}

function Set-VsPackageContentRequest {
    param(
        [Parameter(Mandatory)][string]$ApplicationName,
        [Parameter(Mandatory)][ValidateSet('intent', 'requested')][string]$State,
        [Parameter(Mandatory)][ValidatePattern('^[A-F0-9]{64}$')][string]$Manifest,
        [Parameter(Mandatory)][ValidateSet('initial', 'update')][string]$RequestKind,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ApplicationModelName,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ApplicationPackageId,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$BaselineContentId
    )
    $key = Get-VsPackageContentRequestKey -ApplicationName $ApplicationName
    if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force -ErrorAction Stop | Out-Null }
    # State ist der Commit-Marker. Ein Abbruch waehrend der Einzelwrites bleibt
    # unlesbar und wird nie als angenommener Auftrag gelesen.
    New-ItemProperty -LiteralPath $key -Name State -Value 'invalid' -PropertyType String -Force -ErrorAction Stop | Out-Null
    New-ItemProperty -LiteralPath $key -Name ApplicationName -Value $ApplicationName -PropertyType String -Force -ErrorAction Stop | Out-Null
    New-ItemProperty -LiteralPath $key -Name Schema -Value 3 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
    New-ItemProperty -LiteralPath $key -Name Manifest -Value $Manifest -PropertyType String -Force -ErrorAction Stop | Out-Null
    New-ItemProperty -LiteralPath $key -Name RequestKind -Value $RequestKind -PropertyType String -Force -ErrorAction Stop | Out-Null
    New-ItemProperty -LiteralPath $key -Name ApplicationModelName -Value $ApplicationModelName -PropertyType String -Force -ErrorAction Stop | Out-Null
    New-ItemProperty -LiteralPath $key -Name ApplicationPackageId -Value $ApplicationPackageId -PropertyType String -Force -ErrorAction Stop | Out-Null
    New-ItemProperty -LiteralPath $key -Name BaselineContentId -Value $BaselineContentId -PropertyType String -Force -ErrorAction Stop | Out-Null
    New-ItemProperty -LiteralPath $key -Name RequestedAtUtc -Value ((Get-Date).ToUniversalTime().ToString('o')) -PropertyType String -Force -ErrorAction Stop | Out-Null
    New-ItemProperty -LiteralPath $key -Name State -Value $State -PropertyType String -Force -ErrorAction Stop | Out-Null
}

# Nach einem von MECM erfolgreich zurueckgekehrten Aufruf: nur der Commit-Marker
# wechselt von intent auf requested, die uebrigen Felder bleiben die des Intents.
function Confirm-VsPackageContentRequest {
    param([Parameter(Mandatory)][string]$ApplicationName)
    $key = Get-VsPackageContentRequestKey -ApplicationName $ApplicationName
    New-ItemProperty -LiteralPath $key -Name State -Value 'requested' -PropertyType String -Force -ErrorAction Stop | Out-Null
}

# Entfernt beim Bereinigen einer Application beide Trackingschluessel.
function Remove-VsPackageContentTracking {
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ApplicationName)
    foreach ($key in @((Get-VsPackageContentRequestKey -ApplicationName $ApplicationName),
        (Get-VsPackageContentTrackingKey -ApplicationName $ApplicationName))) {
        if (Test-Path -LiteralPath $key) {
            Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction Stop
        }
    }
}

# Gehoert eine Application VirtuSphere? Marker in der Beschreibung oder Lage im
# Ordner VirtuSphere_Applications. Unsicherheit heisst "nein": eine namensgleiche
# fremde Application wird nie uebernommen (ADR-0034 Amendment 1).
function Test-VsManagedPackageApplication {
    param([Parameter(Mandatory)]$Application)
    if ($Application.PSObject.Properties['LocalizedDescription'] -and
        [string]$Application.LocalizedDescription -ceq $script:VsManagedPackageApplicationMarker) {
        return $true
    }
    if (-not $Application.PSObject.Properties['ObjectPath']) { return $false }
    $segments = @(([string]$Application.ObjectPath).Trim() -split '[\\/]' | Where-Object { $_ -ne '' })
    return ($segments.Count -gt 0 -and $segments[-1] -ceq $script:VsApplicationsFolderName)
}

# Reine Entscheidung je Paket und Scan (AV2). Action:
#  none     Auftrag fuer dieses Manifest liegt vor, nichts anzufordern
#  adopt    ohne MECM-Aufruf als angenommen speichern: ein Intent ist durch
#           MECM belegt, oder eine neu angelegte eigene Application mit
#           gleichem Manifest ist schon verteilt
#  request  genau einen Auftrag stellen; seit AV-R01 nur noch die
#           Erstverteilung (RequestKind initial)
#  blocked  kein Auftrag moeglich; Cause nennt den offenen Punkt
#  foreign  Identitaet gewechselt, Application gehoert nicht VirtuSphere
#  frozen   Dateien geaendert, version nicht angehoben (AV-R01): kein MECM-Write
#           fuer dieses Paket, Cause package_version_not_raised
# Confirmed sagt, ob fuer die aktuelle Identitaet und das aktuelle Manifest
# danach ein angenommener Auftrag besteht (Voraussetzung der Bereinigung).
# Der DP-Stand (DistributionState) waehlt nur die Auftragsart und belegt die
# Annahme einer Erstverteilung; er sperrt nie.
function Get-VsContentRequestDecision {
    param(
        [Parameter(Mandatory)]$Request,
        [Parameter(Mandatory)][string]$Manifest,
        [Parameter(Mandatory)][string]$ApplicationModelName,
        [Parameter(Mandatory)][string]$ApplicationPackageId,
        [Parameter(Mandatory)][string]$DeploymentTypeContentId,
        [Parameter(Mandatory)][bool]$ApplicationOwned,
        [Parameter(Mandatory)][ValidateSet('not_started', 'in_progress', 'succeeded', 'failed', 'unknown')][string]$DistributionState,
        [AllowEmptyString()][string]$DpGroupName = '',
        [AllowEmptyString()][string]$LegacyManifest = ''
    )
    $decision = {
        param([string]$Action, [string]$Reason, [string]$RequestKind = '', [string]$Cause = '', [bool]$Confirmed = $false)
        [pscustomobject]@{ Action = $Action; Reason = $Reason; RequestKind = $RequestKind; Cause = $Cause; Confirmed = $Confirmed }
    }
    if ([string]$Request.Origin -eq 'unreadable') {
        return (& $decision 'blocked' 'request_unreadable' '' 'package_content_unknown')
    }
    $hasRecord = [string]$Request.State -in @('intent', 'requested')
    $sameIdentity = $hasRecord -and [string]$Request.ApplicationModelName -ceq $ApplicationModelName -and
        [string]$Request.ApplicationPackageId -ceq $ApplicationPackageId
    if ($hasRecord -and -not $sameIdentity -and -not $ApplicationOwned) {
        return (& $decision 'foreign' 'application_not_owned' '' 'package_definition_drift')
    }
    $distributed = $DistributionState -in @('in_progress', 'succeeded', 'failed')

    # Das Manifest, das MECM fuer diese Application nachweislich angenommen hat.
    $acceptedManifest = ''
    $adoptReason = ''
    if ([string]$Request.State -eq 'requested') {
        $acceptedManifest = [string]$Request.Manifest
        if (-not $sameIdentity) { $adoptReason = 'identity_rebound' }
    } elseif ([string]$Request.State -eq 'intent' -and $sameIdentity) {
        $accepted = if ([string]$Request.RequestKind -eq 'update') {
            $DeploymentTypeContentId -cne [string]$Request.BaselineContentId
        } else { $distributed }
        if ($accepted) {
            $acceptedManifest = [string]$Request.Manifest
            $adoptReason = 'intent_accepted'
        }
    }

    if ($acceptedManifest -ne '' -and $acceptedManifest -ceq $Manifest) {
        if ($sameIdentity -and $adoptReason -eq '') {
            # Erstauftrag angenommen, aber noch kein Ziel: liegt es an einer
            # leeren DP-Gruppe, wird das genannt (AV-F27). Kein neuer Aufruf.
            if ($DistributionState -eq 'not_started' -and (Get-VsDistributionPointGroupState -GroupName $DpGroupName) -eq 'empty') {
                return (& $decision 'blocked' 'dp_group_empty' '' 'package_content_group_empty' $true)
            }
            return (& $decision 'none' 'already_requested' '' '' $true)
        }
        if ($sameIdentity) {
            return (& $decision 'adopt' $adoptReason ([string]$Request.RequestKind) '' $true)
        }
        # Neu angelegte eigene Application mit unveraendertem Inhalt: ohne
        # Auftrag uebernehmen, wenn MECM sie bereits verteilt. Sonst braucht sie
        # genau eine Erstverteilung.
        if ($distributed) {
            return (& $decision 'adopt' $adoptReason 'update' '' $true)
        }
    }

    # Ein Auftrag ist noetig.
    if ($DistributionState -eq 'not_started') {
        if ([string]::IsNullOrWhiteSpace($DpGroupName)) {
            return (& $decision 'blocked' 'dp_group_missing' '' 'package_content_request_failed')
        }
        if ((Get-VsDistributionPointGroupState -GroupName $DpGroupName) -eq 'empty') {
            return (& $decision 'blocked' 'dp_group_empty' '' 'package_content_group_empty')
        }
        return (& $decision 'request' 'initial' 'initial')
    }
    if ($DistributionState -eq 'unknown' -and -not ($sameIdentity -and [string]$Request.State -eq 'requested')) {
        # Ohne lesbaren Verteilstand ist nicht entscheidbar, ob Erst- oder
        # Updateauftrag; der naechste Lauf versucht es erneut.
        return (& $decision 'blocked' 'distribution_unknown' '' 'package_content_unknown')
    }

    # Versionsmodell (AV-R01, Nutzer 28.11.2026): unter derselben version gibt es
    # keine neue Contentversion mehr. Bis autoimporter/2.4 stand hier ein
    # Updateauftrag (Update-CMDistributionPoint) je neuem Dateimanifest.
    #  - Kein Auftrag dieser Identitaet bekannt (Altbestand ohne Tracking, AV-F06,
    #    AV-E21, oder eine neu angelegte Application), MECM verteilt aber schon:
    #    der aktuelle Stand wird ohne MECM-Aufruf als Baseline uebernommen. Eine
    #    fremde Application wird nie uebernommen.
    #  - Das gespeicherte Manifest ist der Stand vor der ordinalen Sortierung
    #    (F-19, N1): ohne Neuverteilung und ohne Warnung auf den neuen Wert heben.
    #  - Sonst: Dateien oder config.json geaendert, version nicht angehoben. Kein
    #    MECM-Write fuer dieses Paket; die Warnung bleibt, bis die Aenderung
    #    zurueckgenommen oder die version angehoben ist.
    if (-not $sameIdentity) {
        if (-not $ApplicationOwned) {
            return (& $decision 'foreign' 'application_not_owned' '' 'package_definition_drift')
        }
        return (& $decision 'adopt' 'baseline_adopted' 'update' '' $true)
    }
    if ($LegacyManifest -ne '' -and $acceptedManifest -ne '' -and $acceptedManifest -ceq $LegacyManifest) {
        $kind = if ([string]$Request.RequestKind -in @('initial', 'update')) { [string]$Request.RequestKind } else { 'update' }
        return (& $decision 'adopt' 'order_migrated' $kind '' $true)
    }
    return (& $decision 'frozen' 'version_not_raised' '' 'package_version_not_raised')
}

# Ruhiger Lauf: Verteilstand der Pakete mit Hinweis neu lesen (nur lesen).
# succeeded streicht den Hinweis, failed/in_progress ersetzt ihn; alles andere
# und jeder Lesefehler behaelt den bisherigen Hinweis.
function Update-VsDistributionHints {
    param([Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.Dictionary[string, string]]$Hints)
    $result = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($name in @($Hints.Keys | Sort-Object)) {
        $previous = $Hints[$name]
        $next = $previous
        try {
            $applications = @(Get-CMApplication -Name $name -ErrorAction Stop)
            if ($applications.Count -eq 1) {
                $state = (Get-VsContentDistributionSnapshot -ApplicationName $name -Application $applications[0]).State
                if ($state -eq 'succeeded') { $next = '' }
                elseif ($state -eq 'failed') { $next = 'package_content_failed' }
                elseif ($state -eq 'in_progress') { $next = 'package_content_in_progress' }
            }
        } catch {
            Write-Debug $_
        }
        if ($next -ne '') { $result[$name] = $next }
    }
    return , $result
}

# Hinweiscode fuer den Verteilstand eines Pakets; '' heisst kein Hinweis.
function Get-VsDistributionHintCause {
    param([AllowEmptyString()][string]$DistributionState, [bool]$RequestedNow = $false)
    if ($RequestedNow) { return 'package_content_in_progress' }
    if ($DistributionState -eq 'failed') { return 'package_content_failed' }
    if ($DistributionState -eq 'in_progress') { return 'package_content_in_progress' }
    return ''
}

# ---------------------------------------------------------------------------
# Autoimporter-Robustheit (AR1, 10.11.2026): DeployTo, Paketfehler, Wiederholliste
# ---------------------------------------------------------------------------
#
# Zustand des DeployTo-Ziels eines Pakets (F-3, F-16): none | self | missing |
# ambiguous | ready. Die Syntax hat Read-VsPackageConfig schon geprueft (keine
# Wildcards, kein Randleerraum), also ist die Abfrage exakt. DeployTo darf eine
# Device- oder eine User-Collection sein; der Aufrufer liest deshalb mit
# Get-CMCollection, nicht mit Get-CMDeviceCollection. Ein Providerfehler der
# Abfrage wird nicht verschluckt: $Lookup wirft, und der Paket-Catch des
# Autoimporters entscheidet, ob MECM weg ist oder nur dieses Paket scheiterte.
# MECM vergleicht Collection-Namen ohne Gross-/Kleinschreibung, deshalb -eq.
function Get-VsDeployToState {
    param(
        [AllowEmptyString()][string]$DeployTo,
        [Parameter(Mandatory)][string]$FullName,
        [bool]$OwnCollection = $false,
        [Parameter(Mandatory)][scriptblock]$Lookup
    )
    if ([string]::IsNullOrEmpty($DeployTo)) { return 'none' }
    # Die eigene Collection traegt schon das Required-Deployment; das
    # Available-Deployment wurde dort frueher still uebersprungen (F-16).
    if ($OwnCollection -and $DeployTo -eq $FullName) { return 'self' }
    $found = @(& $Lookup $DeployTo | Where-Object { $null -ne $_ -and [string]$_.Name -eq $DeployTo })
    if ($found.Count -eq 0) { return 'missing' }
    if ($found.Count -gt 1) { return 'ambiguous' }
    return 'ready'
}

# Antwortet der SMS-Provider ueber das Site-Drive? Der Paket-Catch (F-4) fragt
# das, statt den Fehlertext zu deuten (der wechselt mit MECM-Version und
# Sprache): Antwortet MECM, scheiterte nur dieses Paket, und die folgenden laufen
# weiter. Antwortet MECM nicht, ist es ein Verbindungsfehler, und erst dann setzt
# der aeussere Catch die Verbindung zurueck und meldet mecm_unavailable.
function Test-VsCmProviderConnection {
    param([string]$SiteCode)
    if ([string]::IsNullOrWhiteSpace($SiteCode)) { return $false }
    try {
        $site = Get-CMSite -SiteCode $SiteCode -ErrorAction Stop
        return ($null -ne $site)
    } catch {
        Write-Debug $_
        return $false
    }
}

# Die Ursachen, die seit Position $Start in die Liste kamen: die eines Pakets.
function Get-VsRunCausesSince {
    param([Parameter(Mandatory)][AllowEmptyCollection()]$Causes, [int]$Start = 0)
    $slice = New-Object System.Collections.Generic.List[string]
    for ($i = [Math]::Max(0, $Start); $i -lt @($Causes).Count; $i++) { $slice.Add([string]$Causes[$i]) }
    # Flach in die Pipeline: Aufrufer sammeln mit @().
    return $slice.ToArray()
}

# --- Wiederholliste offener Punkte (F-1) ------------------------------------
#
# Frueher hielt jeder offene Punkt den Dateistand zurueck: elf dauerhaft fehlende
# DeployTo-Collections zwangen jede Minute einen Vollscan mit doppeltem Hashen und
# allen MECM-Abfragen je Paket. Jetzt merkt der Scan den Dateistand immer, und
# jedes Paket mit offenen Punkten steht mit seinen Ursachen in der Wiederholliste
# (Schluessel: Paketordner, ordinal). Ruhige Laeufe melden die Ursachen weiter
# (warning, partial_failure, offene Punkte), ein faelliger Eintrag wird allein
# erneut bearbeitet. Behoben ist ein Punkt erst, wenn dieses Paket ohne Ursache
# durchlaeuft. Prozessintern: nach einem Neustart scannt der erste Lauf voll.
#
# Abstand: vorruebergehende Ursachen ab dem Takt verdoppelt bis
# $script:VsImporterRetryMaxSeconds. Ursachen, die nur eine Aenderung in MECM
# behebt (fehlende oder mehrdeutige DeployTo-Collection, Definitionsdrift), gleich
# mit dem Hoechstabstand, damit sie nicht jede Minute eine WARN-Zeile schreiben.
# Ursachen, die nur eine Dateiaenderung behebt (ungueltige config.json, DeployTo
# auf die eigene Collection), werden nie wiederholt: Die Dateiaenderung loest
# ohnehin einen Vollscan aus.
#
# Versionsmodell (AV-R01, AUT1): Ursachen, die nur eine Dateiaenderung behebt,
# sind auch die Versionsbefunde (Dateien geaendert ohne Anhebung, Version nicht
# hoeher, Version ungueltig) und der doppelte Quellordner.
#
# Leise Ursachen (AUT1, F-6, Nutzer 28.11.2026: Schwelle 3): ein unlesbarer
# Quellordner (gesperrte, halb kopierte Datei, Verknuepfung, Langpfad) wird wie
# eine voruebergehende Ursache wiederholt, erscheint aber erst ab dem dritten
# Versuch in Folge als offener Punkt im Portal; davor steht er nur als WARN im Log.
$script:VsImporterRetryMaxSeconds = 3600
$script:VsImporterMecmFixCauses = @('package_deployto_missing', 'package_deployto_ambiguous', 'package_definition_drift')
$script:VsImporterFileFixCauses = @(
    'package_config_invalid', 'package_deployto_invalid', 'package_source_duplicate',
    'package_version_not_raised', 'package_version_not_higher', 'package_version_invalid'
)
$script:VsImporterQuietCauses = @('package_source_unreadable')
$script:VsImporterQuietAttempts = 3

function New-VsImporterOpenPackageSet {
    return , (New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal))
}

function Get-VsRunCauseCode {
    param([AllowEmptyString()][string]$Cause)
    return ([string]$Cause -split ' ', 2)[0]
}

function Get-VsImporterRetryDelaySeconds {
    param([Parameter(Mandatory)][int]$Attempt, [Parameter(Mandatory)][int]$IntervalSeconds, [bool]$MecmFix = $false)
    $max = [int]$script:VsImporterRetryMaxSeconds
    if ($MecmFix) { return $max }
    [double]$delay = [Math]::Max(1, $IntervalSeconds)
    for ($i = 1; $i -lt $Attempt -and $delay -lt $max; $i++) { $delay = $delay * 2 }
    return [int][Math]::Min($delay, $max)
}

# Traegt das Ergebnis eines bearbeiteten Pakets ein. Ohne Ursachen faellt der
# Eintrag weg ('healed', wenn es einen gab, sonst 'clean'); mit Ursachen zaehlt
# der Versuch hoch und der naechste Termin wird gesetzt ('open').
function Set-VsImporterOpenPackage {
    param(
        [Parameter(Mandatory)]$OpenPackages,
        [Parameter(Mandatory)][string]$Folder,
        [AllowEmptyCollection()][string[]]$Causes = @(),
        [Parameter(Mandatory)][int]$IntervalSeconds,
        [Nullable[datetime]]$Now = $null
    )
    $at = if ($null -ne $Now) { [datetime]$Now } else { Get-Date }
    $previous = $null
    $had = $OpenPackages.TryGetValue($Folder, [ref]$previous)
    $list = @($Causes | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($list.Count -eq 0) {
        if ($had) { [void]$OpenPackages.Remove($Folder); return 'healed' }
        return 'clean'
    }
    $codes = @($list | ForEach-Object { Get-VsRunCauseCode -Cause $_ })
    $fileFixOnly = @($codes | Where-Object { $script:VsImporterFileFixCauses -notcontains $_ }).Count -eq 0
    $mecmFixOnly = @($codes | Where-Object { $script:VsImporterFileFixCauses -notcontains $_ -and $script:VsImporterMecmFixCauses -notcontains $_ }).Count -eq 0
    $attempt = if ($had) { [int]$previous.Attempts + 1 } else { 1 }
    $delay = Get-VsImporterRetryDelaySeconds -Attempt $attempt -IntervalSeconds $IntervalSeconds -MecmFix $mecmFixOnly
    $due = if ($fileFixOnly) { [datetime]::MaxValue } else { $at.AddSeconds($delay) }
    # Versuche in Folge mit einer leisen Ursache (F-6); eine Unterbrechung zaehlt neu.
    $hasQuiet = @($codes | Where-Object { $script:VsImporterQuietCauses -contains $_ }).Count -gt 0
    $quietStreak = 0
    if ($hasQuiet) {
        $previousStreak = if ($had -and $previous.PSObject.Properties['QuietStreak']) { [int]$previous.QuietStreak } else { 0 }
        $quietStreak = $previousStreak + 1
    }
    $OpenPackages[$Folder] = [pscustomobject]@{
        Causes = [string[]]$list; Attempts = $attempt; DueAt = $due; DelaySeconds = $(if ($fileFixOnly) { 0 } else { $delay })
        QuietStreak = $quietStreak
    }
    return 'open'
}

# Ist diese Ursache eines Eintrags schon sichtbar? Leise Ursachen erst ab
# $script:VsImporterQuietAttempts Versuchen in Folge.
function Test-VsImporterCauseVisible {
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Cause)
    if ($script:VsImporterQuietCauses -notcontains (Get-VsRunCauseCode -Cause $Cause)) { return $true }
    $streak = if ($Entry.PSObject.Properties['QuietStreak']) { [int]$Entry.QuietStreak } else { 0 }
    return ($streak -ge $script:VsImporterQuietAttempts)
}

# Paketordner, deren Wiederholung faellig ist (ordinal sortiert).
function Get-VsImporterDueFolders {
    param([Parameter(Mandatory)]$OpenPackages, [Nullable[datetime]]$Now = $null)
    $at = if ($null -ne $Now) { [datetime]$Now } else { Get-Date }
    $due = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($key in @($OpenPackages.Keys)) {
        if ($OpenPackages[$key].DueAt -le $at) { [void]$due.Add([string]$key) }
    }
    return , $due
}

# Alle sichtbaren offenen Ursachen in fester Reihenfolge (Ordner ordinal), fuer
# Detail und Zaehler jedes Laufs. Leise Ursachen unter der Schwelle fehlen (F-6).
function Get-VsImporterOpenCauses {
    param([Parameter(Mandatory)]$OpenPackages)
    [string[]]$keys = @($OpenPackages.Keys)
    [Array]::Sort($keys, [StringComparer]::Ordinal)
    $all = New-Object System.Collections.Generic.List[string]
    foreach ($key in $keys) {
        $entry = $OpenPackages[$key]
        foreach ($cause in @($entry.Causes)) {
            if (Test-VsImporterCauseVisible -Entry $entry -Cause ([string]$cause)) { $all.Add([string]$cause) }
        }
    }
    # Flach in die Pipeline: Aufrufer sammeln mit @().
    return $all.ToArray()
}

# Nach einem Vollscan: Eintraege von Ordnern, die der Scan nicht mehr gesehen hat
# (geloescht oder umbenannt), fallen weg.
function Limit-VsImporterOpenPackages {
    param([Parameter(Mandatory)]$OpenPackages, [Parameter(Mandatory)][AllowEmptyCollection()]$Seen)
    foreach ($key in @($OpenPackages.Keys)) {
        if (-not $Seen.Contains([string]$key)) { [void]$OpenPackages.Remove($key) }
    }
}

# ---------------------------------------------------------------------------
# Identitaet eines MECM-Geraets (Etappe 14D, ADR-0043)
# ---------------------------------------------------------------------------
#
# Normalisierter Vergleichsschluessel eines Windows-Rolloutnamens. Spiegelt
# mecm_hostname_key() auf der PHP-Seite EXAKT: trimmen und ASCII-Case-Fold, nie
# kuerzen, nie reparieren. Getrimmt werden genau die Zeichen von PHP trim()
# (Leerzeichen, Tab, LF, CR, NUL, VT), gefaltet nur A-Z: .NET Trim() nahm auch
# Unicode-Leerraum weg und ToLowerInvariant() faltete auch Nicht-ASCII, PHP nicht
# (AW4, gemeinsame Vektoren in Docker/WebAPI/tests/fixtures/hostname-key-vectors.json).
# Die reine ASCII-Faltung haengt auch von keiner Locale ab: unter einer
# tuerkischen bildete ToLower() das I nicht auf i ab.
$script:VsHostnameTrimChars = [char[]]@([char]0x20, [char]0x09, [char]0x0A, [char]0x0D, [char]0x00, [char]0x0B)
function ConvertTo-VsHostnameKey {
    param([string]$Hostname)
    if ($null -eq $Hostname) { return '' }
    $chars = $Hostname.Trim($script:VsHostnameTrimChars).ToCharArray()
    for ($i = 0; $i -lt $chars.Length; $i++) {
        $code = [int]$chars[$i]
        if ($code -ge 65 -and $code -le 90) { $chars[$i] = [char]($code + 32) }
    }
    return (-join $chars)
}

# Ist der Name als MECM-Geraetename ueberhaupt verwendbar? Spiegelt
# mecm_hostname_is_rollout_valid(): NetBIOS, hoechstens 15 Zeichen, kein Punkt,
# kein fuehrender/abschliessender Bindestrich; getrimmt wie dort.
function Test-VsRolloutHostname {
    param([string]$Hostname)
    if ($null -eq $Hostname) { return $false }
    return ($Hostname.Trim($script:VsHostnameTrimChars) -cmatch '^[A-Za-z0-9]([A-Za-z0-9-]{0,13}[A-Za-z0-9])?$')
}

# Baut die drei Multimaps eines Scans aus der Get-CMDevice-Vollabfrage.
#
# MULTImaps, nicht Hashtabellen mit einem Wert: der Vorgaenger war
# `$mecmDevices[$d.Name] = $d`, also "last wins". Zwei Datensaetze mit demselben
# Namen (nach einer Windows-Umbenennung, nach einem manuellen Reimport) loeschten
# sich damit still gegenseitig aus, und welcher gewann, entschied die
# Reihenfolge der Providerantwort. Eine Mehrdeutigkeit MUSS ein Fehler sein und
# darf keine Auswahlheuristik werden; dafuer muss sie ueberhaupt erst sichtbar
# bleiben.
#
# Der Name wird normalisiert abgelegt (MECM vergleicht Geraetenamen selbst
# case-insensitiv), die MACs ueber ConvertTo-VsNormalizedMacList. Ein Datensatz kann
# mehrere MACs tragen; jede zaehlt.
function New-VsMecmDeviceIndex {
    param($Devices)

    $index = @{
        ByResourceId = @{}
        ByName       = @{}
        ByMac        = @{}
    }
    foreach ($device in @($Devices)) {
        if ($null -eq $device) { continue }

        $resourceId = "$($device.ResourceID)"
        if (-not [string]::IsNullOrWhiteSpace($resourceId)) {
            if (-not $index.ByResourceId.ContainsKey($resourceId)) { $index.ByResourceId[$resourceId] = @() }
            $index.ByResourceId[$resourceId] += $device
        }

        $nameKey = ConvertTo-VsHostnameKey ([string]$device.Name)
        if ($nameKey -ne '') {
            if (-not $index.ByName.ContainsKey($nameKey)) { $index.ByName[$nameKey] = @() }
            $index.ByName[$nameKey] += $device
        }

        # MACAddress ist je nach Abfrage ein Einzelwert, eine Liste oder ein
        # Text mit mehreren MACs (Get-CMDevice -Fast). Alle drei ueber
        # ConvertTo-VsNormalizedMacList, damit ein Datensatz mit zwei NICs unter
        # jeder seiner MACs auffindbar ist.
        foreach ($mac in @(ConvertTo-VsNormalizedMacList $device.MACAddress)) {
            if (-not $index.ByMac.ContainsKey($mac)) { $index.ByMac[$mac] = @() }
            $index.ByMac[$mac] += $device
        }
    }

    return $index
}

# Treffer eines Multimaps als ECHTES Array.
#
# Ohne diese Funktion nicht zu haben: `@($map[$key])` auf einem fehlenden
# Schluessel liefert `$null`, und `@($null)` ist ein Array mit EINEM Element.
# Jede `Count -eq 0`-Pruefung lief damit ins Leere, und ein unbekannter Name
# plus eine unbekannte MAC sahen aus wie zwei Treffer mit derselben (leeren)
# ResourceID: die Aufloesung antwortete `use` mit leerer ResourceID, statt zu
# importieren. Gemessen, nicht vermutet - der Entscheidungstisch zeigte es.
#
# Die Rueckgabe wird bewusst NICHT mit `,` array-verpackt: PowerShell entrollt
# ein leeres Array zu "nichts", und `@(nichts)` beim Aufrufer ist genau das
# leere Array, das gebraucht wird. `,@()` haette stattdessen ein Array MIT einem
# leeren Array geliefert - Count 1 - und damit denselben Fehler eine Ebene
# hoeher wiederholt. Jeder Aufrufer klammert deshalb in `@(...)`.
function Get-VsIndexHits {
    param($Map, [string]$Key)
    if ([string]::IsNullOrWhiteSpace($Key) -or $null -eq $Map -or -not $Map.ContainsKey($Key)) { return @() }
    $hits = @($Map[$Key] | Where-Object { $null -ne $_ })
    return $hits
}

# Entscheidet, WELCHER MECM-Datensatz zu dieser VM gehoert, oder dass keiner
# gehoert und warum. Rein: keine Providerabfrage, kein Schreiben, damit die
# Pester-Suite jeden Zweig ohne MECM fahren kann.
#
# Rueckgabe: @{ Action = 'use'|'import'|'block'; ResourceId = <string>; Cause = <Code> }
#
# Die Reihenfolge ist die Aussage:
#
#  1. Eine gebundene ResourceID ist die Identitaet. Nur sie wird aufgeloest, und
#     ein ABWEICHENDER Anzeigename ist dann KEIN Befund: nach dem Rollout darf
#     Windows/Discovery den Namen des Datensatzes aendern (das ist der von
#     Microsoft vorgesehene Weg), und VirtuSphere bewertet das nicht als Fehler,
#     benennt nicht um und warnt nicht alle zehn Sekunden. Fehlt die ResourceID
#     oder traegt sie eine fremde MAC, wird blockiert: ein aehnlich benannter
#     Ersatzdatensatz wird NIE adoptiert. Fremd heisst: keine MAC, die das
#     Portal fuer DIESE VM kennt (-KnownMacs, alle Interfaces). Nach dem Rollout
#     meldet Discovery die Karten, die Windows tatsaechlich nutzt; wird die
#     PXE-/DHCP-Karte danach abgeschaltet, traegt der Datensatz nur noch die
#     statische MAC (MECM-ID1, VM-05111). Import und Erstbindung unten bleiben
#     bei der DHCP-MAC allein.
#  2. Ohne Bindung blockiert ein noch vorhandenes Vorgaengergeraet (Tombstone).
#     Ist es in MECM wirklich weg, ist der Tombstone veraltet und der Weg frei;
#     das Portal raeumt ihn beim naechsten erfolgreichen Binden ab.
#  3. Im ERSTEN Rollout darf genau ein Objekt uebernommen werden, und nur wenn
#     Name UND MAC gemeinsam eindeutig auf denselben Datensatz zeigen. Das ist
#     der Import-/Cache-Race: der vorige Scan hat importiert, die Rueckmeldung
#     ging verloren. Alles andere bleibt in der Warteschlange.
function Resolve-VsDeviceIdentity {
    param(
        [Parameter(Mandatory)]$Index,
        [string]$RolloutHostname,
        [string]$Mac,
        [string]$BoundResourceId = '',
        [string]$PreviousResourceId = '',
        [string[]]$KnownMacs = @()
    )

    $block = { param([string]$cause) return @{ Action = 'block'; ResourceId = ''; Cause = $cause } }

    if (-not (Test-VsRolloutHostname $RolloutHostname)) { return (& $block 'device_name_invalid') }
    if ([string]::IsNullOrWhiteSpace($Mac)) { return (& $block 'mac_missing') }

    if (-not [string]::IsNullOrWhiteSpace($BoundResourceId)) {
        $hits = @(Get-VsIndexHits -Map $Index.ByResourceId -Key $BoundResourceId)
        if ($hits.Count -eq 0) { return (& $block 'resource_id_missing') }
        if ($hits.Count -gt 1) { return (& $block 'device_identity_ambiguous') }

        $vmMacs = @{ $Mac = $true }
        foreach ($knownMac in @($KnownMacs)) {
            $normalizedKnown = ConvertTo-VsNormalizedMac ([string]$knownMac)
            if ($normalizedKnown) { $vmMacs[$normalizedKnown] = $true }
        }
        $found = $false
        foreach ($normalizedRecordMac in @(ConvertTo-VsNormalizedMacList $hits[0].MACAddress)) {
            if ($vmMacs.ContainsKey($normalizedRecordMac)) { $found = $true; break }
        }
        if (-not $found) { return (& $block 'resource_mac_conflict') }

        return @{ Action = 'use'; ResourceId = "$($hits[0].ResourceID)"; Cause = '' }
    }

    if (-not [string]::IsNullOrWhiteSpace($PreviousResourceId) -and $Index.ByResourceId.ContainsKey($PreviousResourceId)) {
        return (& $block 'previous_resource_present')
    }

    $nameHits = @(Get-VsIndexHits -Map $Index.ByName -Key (ConvertTo-VsHostnameKey $RolloutHostname))
    $macHits = @(Get-VsIndexHits -Map $Index.ByMac -Key $Mac)

    if ($nameHits.Count -gt 1 -or $macHits.Count -gt 1) { return (& $block 'device_identity_ambiguous') }
    if ($nameHits.Count -eq 0 -and $macHits.Count -eq 0) { return @{ Action = 'import'; ResourceId = ''; Cause = '' } }
    if ($nameHits.Count -eq 1 -and $macHits.Count -eq 1 -and "$($nameHits[0].ResourceID)" -eq "$($macHits[0].ResourceID)") {
        return @{ Action = 'use'; ResourceId = "$($nameHits[0].ResourceID)"; Cause = '' }
    }

    # Name mit fremder MAC, MAC mit fremdem Namen, oder beide auf verschiedene
    # Datensaetze. Ein Code fuer alle drei: es ist dieselbe Frage aus drei
    # Richtungen, und ein zweiter Code haette den Operator zwei Zeilen suchen
    # lassen, die dieselbe Handarbeit verlangen.
    return (& $block 'mac_conflict')
}

# ---------------------------------------------------------------------------
# MECM-Mitgliedschafts-Reconciliation (ADR-0034)
# ---------------------------------------------------------------------------
# Pure Planfunktion: desired (Portalwunsch, {name,type}), owned (Provenienz,
# {collection_id,collection_name}), present (aktuelle Direct-Rules) -> Buckets.
# Die IDENTISCHE Abbildung existiert auf der PHP-Seite (lib/mecm_plan.php);
# beide laufen die gemeinsamen Vektoren in
# Docker/WebAPI/tests/fixtures/mecm-plan-vectors.json, damit Portal-Vorschau
# und Sync-Apply nie auseinanderlaufen. Die eine Sicherheitsregel: `remove`
# enthaelt nur Regeln, die owned UND present UND nicht mehr desired sind - eine
# Hand-Regel hat keine Provenienz und ist konstruktionsbedingt unantastbar
# (preserve_manual/foreign werden nie angefasst, adoptiert wird nur im Portal).
# ---------------------------------------------------------------------------
function Get-VsMembershipPlan {
    param(
        [array]$Desired = @(),
        [array]$Owned = @(),
        [array]$Present = @()
    )

    $ownedById = [System.Collections.Generic.Dictionary[string,object]]::new([System.StringComparer]::Ordinal)
    foreach ($rule in @($Owned)) { if ($null -ne $rule) { $ownedById[[string]$rule.collection_id] = $rule } }
    $desiredByName = [System.Collections.Generic.Dictionary[string,object]]::new([System.StringComparer]::Ordinal)
    foreach ($target in @($Desired)) { if ($null -ne $target) { $desiredByName[[string]$target.name] = $target } }

    $plan = @{ add = @(); preserve = @(); preserve_manual = @(); remove = @(); stale_owned = @(); foreign = @() }
    $presentNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $presentIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($rule in @($Present)) {
        if ($null -eq $rule) { continue }
        $id = [string]$rule.collection_id
        $name = [string]$rule.collection_name
        [void]$presentIds.Add($id)
        [void]$presentNames.Add($name)
        if ($desiredByName.ContainsKey($name)) {
            if ($ownedById.ContainsKey($id)) { $plan.preserve += , $rule } else { $plan.preserve_manual += , $rule }
        } elseif ($ownedById.ContainsKey($id)) {
            # A remove is reported back with the authoritative provenance type
            # and name. The observed rule only proves presence and deliberately
            # carries no ownership metadata.
            $plan.remove += , $ownedById[$id]
        } else {
            $plan.foreign += , $rule
        }
    }
    $desiredNames = [string[]]@($desiredByName.Keys)
    [Array]::Sort($desiredNames, [System.StringComparer]::Ordinal)
    foreach ($name in $desiredNames) {
        if (-not $presentNames.Contains($name)) { $plan.add += , $desiredByName[$name] }
    }
    # Owned, aber nicht mehr vorhanden: jemand hat unsere Regel direkt in MECM
    # entfernt. Die Provenienz ist verfallen und wird zurueckgemeldet, nie
    # zurueckgekaempft - MECM bleibt die Wahrheit (Entscheidung 1).
    foreach ($id in @($ownedById.Keys)) {
        if (-not $presentIds.Contains([string]$id)) { $plan.stale_owned += , $ownedById[$id] }
    }

    return $plan
}

function Test-VsMembershipPlanOperations {
    param([Parameter(Mandatory)]$Plan)
    $validTypes = @('os', 'package', 'mission')
    foreach ($target in @($Plan.add)) {
        if ($null -eq $target -or [string]::IsNullOrWhiteSpace([string]$target.name) -or [string]$target.type -notin $validTypes) {
            return $false
        }
    }
    foreach ($rule in @($Plan.remove)) {
        if ($null -eq $rule -or [string]::IsNullOrWhiteSpace([string]$rule.collection_id) -or
            [string]::IsNullOrWhiteSpace([string]$rule.collection_name) -or [string]$rule.type -notin $validTypes) {
            return $false
        }
    }
    return $true
}

function Test-VsDesiredMembershipTargets {
    param([array]$Desired = @())
    $typesByName = [System.Collections.Generic.Dictionary[string,string]]::new([System.StringComparer]::Ordinal)
    foreach ($target in @($Desired)) {
        $name = [string]$target.name
        $type = [string]$target.type
        if ([string]::IsNullOrWhiteSpace($name) -or $type -notin @('os', 'package', 'mission')) { return $false }
        if ($typesByName.ContainsKey($name) -and $typesByName[$name] -ne $type) { return $false }
        $typesByName[$name] = $type
    }
    return $true
}

# ---------------------------------------------------------------------------
# Klaerung ungeklaerter Membership-Journaleintraege (TS1-K5, ADR-0034
# Amendment 9). Rein: keine Providerabfrage, kein Schreiben.
#
# Kandidat ist ein Eintrag, der `intent` oder `uncertain` ist oder zu einer
# anderen Rolloutrevision oder ResourceID gehoert (auch `remote_confirmed`,
# etwa der Rest nach einer 409). Ein bestaetigter Eintrag des aktuellen
# Rollouts ist kein Kandidat; er geht wie bisher in den Replay.
#
# Klaeren heisst: den Eintrag aus dem Journal nehmen, nachdem die tatsaechliche
# Mitgliedschaft gelesen wurde. Das begruendet weder Eigentum noch Adoption und
# meldet nichts; der Plan des Laufs leitet danach aus Portal und Live-Bestand
# neu ab. Gesperrt bleibt nur, was sich nicht lesen laesst, und eine Regel am
# noch vorhandenen alten MECM-Geraet.
#
# Zweistufig, damit der Aufrufer das Lesen nicht ueberspringen kann: ohne
# ReadState ('not_read') antwortet die Funktion mit Action 'read' und der
# ResourceID, deren Mitgliedschaft zu lesen ist; mit dem gelesenen Zustand
# entscheidet sie. Action: replay | read | clear | keep_blocked.
# ---------------------------------------------------------------------------
function Get-VsJournalClearance {
    param(
        [Parameter(Mandatory)]$Entry,
        $CurrentRevision,
        [Parameter(Mandatory)][string]$CurrentResourceId,
        [bool]$CollectionKnown = $true,
        [bool]$PreviousResourceKnown = $false,
        [ValidateSet('not_read', 'present', 'absent', 'unknown')][string]$ReadState = 'not_read'
    )

    $decide = {
        param([string]$action, [string]$outcome, [string]$cause = '', [string]$level = 'INFO', [string]$readResourceId = '')
        return [pscustomobject]@{ Action = $action; Outcome = $outcome; Cause = $cause; Level = $level; ReadResourceId = $readResourceId }
    }

    $entryResourceId = [string]$Entry.resource_id
    $resourceChanged = -not [string]::Equals($entryResourceId, $CurrentResourceId, [StringComparison]::Ordinal)
    $revisionChanged = ([int]$Entry.rollout_revision -ne [int]$CurrentRevision)
    if (-not $resourceChanged -and -not $revisionChanged -and [string]$Entry.state -eq 'remote_confirmed') {
        return (& $decide 'replay' 'not_candidate')
    }

    # Zeile 1: andere ResourceID, altes Geraet steht nicht mehr im MECM-Bestand
    # dieses Scans. Ohne Geraet traegt keine Regel mehr eine Mitgliedschaft; die
    # Identitaetsaufloesung hat ein noch vorhandenes Vorgaengergeraet vorher
    # schon als previous_resource_present gesperrt.
    if ($resourceChanged -and -not $PreviousResourceKnown) { return (& $decide 'clear' 'resource_changed') }
    # Zeile 2: die Collection gibt es nicht mehr (AV-F03), also auch keine Regel.
    if (-not $CollectionKnown) { return (& $decide 'clear' 'collection_gone') }

    $readResourceId = if ($resourceChanged) { $entryResourceId } else { $CurrentResourceId }
    if ($ReadState -eq 'not_read') { return (& $decide 'read' 'read_required' '' 'INFO' $readResourceId) }
    # Zeile 3: nicht lesbar. Kein Ausgang ist bestimmbar; die VM bleibt gesperrt
    # und der naechste Lauf liest erneut.
    if ($ReadState -eq 'unknown') { return (& $decide 'keep_blocked' 'membership_unreadable' 'membership_query_failed' 'WARN' $readResourceId) }

    if ($resourceChanged) {
        # Restfall von Zeile 1: das alte Geraet besteht noch, passt aber nicht
        # mehr zu dieser VM. Eine dort noch vorhandene Regel ist eine Handsache
        # (altes Geraet loeschen), danach klaert der naechste Lauf den Eintrag.
        if ($ReadState -eq 'present') { return (& $decide 'keep_blocked' 'previous_resource_rule_present' 'previous_resource_present' 'WARN' $readResourceId) }
        return (& $decide 'clear' 'resource_changed' '' 'INFO' $readResourceId)
    }

    switch ([string]$Entry.change) {
        'added' {
            # Zeile 5: die Regel ist da, aber ihr Ursprung ist nicht belegt.
            # Praesenz begruendet nie Eigentum (Amendment 3); der Plan sieht sie
            # als preserve_manual und entfernt sie nie. Ist sie nicht mehr
            # gewuenscht, entfernt sie der Bediener in der MECM-Konsole.
            if ($ReadState -eq 'present') { return (& $decide 'clear' 'add_present_unowned' '' 'WARN' $readResourceId) }
            return (& $decide 'clear' 'add_not_applied' '' 'INFO' $readResourceId)
        }
        'removed' {
            if ($ReadState -eq 'present') { return (& $decide 'clear' 'remove_not_applied' '' 'INFO' $readResourceId) }
            return (& $decide 'clear' 'remove_applied_or_gone' '' 'INFO' $readResourceId)
        }
    }
    # Das Journal laesst nur added/removed zu; alles andere bleibt ungeklaert.
    return (& $decide 'keep_blocked' 'change_unknown' 'membership_operation_uncertain' 'WARN' $readResourceId)
}

function Get-VsDirectMembershipState {
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)]$ResourceId
    )
    try {
        $rules = @(Get-CMDeviceCollectionDirectMembershipRule -CollectionId $CollectionId -ResourceId $ResourceId -ErrorAction Stop)
        if ($rules.Count -eq 0) {
            return [pscustomobject]@{ State = 'absent'; Rule = $null }
        }
        return [pscustomobject]@{ State = 'present'; Rule = $rules[0] }
    } catch {
        Write-Debug $_
        return [pscustomobject]@{ State = 'unknown'; Rule = $null }
    }
}

# Haengt eine Ursache an die Liste eines Laufs. ValidateSet statt eines freien
# Strings, damit ein Tippfehler beim Aufruf sofort auffaellt;
# $script:VsRunCauseVocabulary weiter oben ist die SSoT und wird von der
# Pester-Suite in beide Richtungen dagegen gehalten.
function Add-VsRunCause {
    param(
        [Parameter(Mandatory)]$Causes,
        [Parameter(Mandatory)]
        [ValidateSet('mission_missing', 'mac_missing', 'pxe_nic_ambiguous', 'mac_conflict', 'device_import_failed',
            'device_name_invalid', 'device_identity_ambiguous', 'previous_resource_present',
            'resource_id_missing', 'resource_mac_conflict', 'stale_rollout_revision',
            'collection_missing', 'collection_assign_failed', 'collection_update_failed',
            'collection_folder_failed', 'collection_remove_failed', 'membership_provenance_invalid', 'membership_identity_ambiguous',
            'membership_query_failed', 'membership_operation_uncertain', 'membership_report_pending', 'membership_report_failed',
            'resource_id_pending', 'resource_update_failed',
            'package_config_invalid', 'package_content_failed', 'package_content_in_progress',
            'package_content_unknown', 'package_content_request_failed', 'package_content_group_empty', 'package_definition_drift', 'package_source_missing',
            'package_source_unreadable', 'package_source_duplicate', 'package_version_not_raised', 'package_version_not_higher', 'package_version_invalid',
            'package_deploy_failed', 'package_deployto_missing', 'package_deployto_ambiguous', 'package_deployto_invalid',
            'package_scan_failed', 'package_cleanup_failed', 'package_folder_failed', 'package_template_failed')]
        [string]$Cause,
        [string]$Target = '',
        [string]$Collection = ''
    )
    if ($null -eq $Causes) { return }

    # Format-VsRunDetail separates records with "; ". Escape that delimiter
    # inside free MECM/source names so one name cannot manufacture another
    # structured cause when the portal reads the bounded detail.
    $escapeValue = {
        param([string]$Value)
        return $Value.Trim().Replace('%', '%25').Replace(';', '%3B').Replace("`r", '%0D').Replace("`n", '%0A')
    }
    $parts = @($Cause)
    if (-not [string]::IsNullOrWhiteSpace($Target)) { $parts += ('target={0}' -f (& $escapeValue $Target)) }
    if (-not [string]::IsNullOrWhiteSpace($Collection)) { $parts += ('collection={0}' -f (& $escapeValue $Collection)) }
    $Causes.Add(($parts -join ' '))
}

# Fasst die Ursachen eines Laufs zu EINER Detailzeile zusammen. Gedeckelt, weil
# ein Lauf ueber hundert VMs sonst eine Detailzeile erzeugt, die der Server
# ohnehin abschneidet: dann besser ehrlich sagen, wie viele nicht dastehen.
# Liefert $null bei leerer Liste, damit ein sauberer Lauf kein leeres Detail
# sendet.
#
# Gefuellt wird bis zur Grenze, nicht bis zu einer festen Anzahl (AR1): frueher
# standen fest 10 Ursachen da und "(+12 weitere)", obwohl alle 22 gepasst
# haetten. Eine Ursache steht ganz da oder gar nicht; die Grenze gilt fuer die
# Zeile samt Rest-Angabe, in UTF-8-Bytes (VsReportDetailMaxBytes) UND in
# Zeichen (VsReportDetailMaxChars, die Kappung des Servers). Die Reihenfolge
# bleibt: was der Aufrufer zuerst nennt (offene Punkte vor Hinweisen), steht da.
function Format-VsRunDetail {
    param(
        $Causes,
        [int]$MaxBytes = $script:VsReportDetailMaxBytes,
        [int]$MaxChars = $script:VsReportDetailMaxChars
    )
    if ($null -eq $Causes -or @($Causes).Count -eq 0) { return $null }

    $all = @($Causes)
    $line = ''
    $shown = 0
    for ($i = 0; $i -lt $all.Count; $i++) {
        $candidate = if ($shown -eq 0) { [string]$all[$i] } else { $line + '; ' + [string]$all[$i] }
        $rest = $all.Count - $i - 1
        $probe = if ($rest -gt 0) { $candidate + ('; (+{0} weitere)' -f $rest) } else { $candidate }
        if ($probe.Length -gt $MaxChars -or [System.Text.Encoding]::UTF8.GetByteCount($probe) -gt $MaxBytes) { break }
        $line = $candidate
        $shown++
    }
    if ($shown -lt $all.Count) {
        $more = '(+{0} weitere)' -f ($all.Count - $shown)
        $line = if ($shown -eq 0) { $more } else { $line + '; ' + $more }
    }
    return $line
}

# Kuerzt einen String auf hoechstens $MaxBytes UTF-8-Bytes, ohne eine
# Mehrbyte-Sequenz zu zerschneiden (sonst waere der Body kein gueltiges UTF-8).
function Get-VsTruncatedUtf8 {
    param([string]$Text, [int]$MaxBytes)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    if ($bytes.Length -le $MaxBytes) { return $Text }
    $count = $MaxBytes
    # Ein Fortsetzungsbyte ist 10xxxxxx (0x80..0xBF). Solange das erste
    # ABGESCHNITTENE Byte ein solches ist, stehen wir mitten in einer Sequenz
    # und muessen zurueck bis zur naechsten Zeichengrenze.
    while ($count -gt 0 -and ($bytes[$count] -band 0xC0) -eq 0x80) { $count-- }
    return [System.Text.Encoding]::UTF8.GetString($bytes, 0, $count)
}

# Bereinigt Detail-Text fuer den Run-Report: Steuerzeichen raus (wie der Server,
# [\x00-\x1F\x7F] -> Leerzeichen), den Rueckkanal-Token redigieren, falls er je
# im Text auftaucht, und in BYTES kuerzen. Liefert $null bei leerem Ergebnis.
function Get-VsReportDetail {
    param([string]$Text, [string]$Token)
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $clean = [regex]::Replace($Text, '[\x00-\x1F\x7F]+', ' ')
    if (-not [string]::IsNullOrWhiteSpace($Token)) {
        $clean = $clean.Replace($Token, '[redacted]')
    }
    $clean = $clean.Trim()
    if ($clean -eq '') { return $null }
    return (Get-VsTruncatedUtf8 -Text $clean -MaxBytes $script:VsReportDetailMaxBytes)
}

# Die Bytes, die der Body mit diesem Detail tatsaechlich auf die Leitung bringt:
# dieselbe Serialisierung wie Invoke-VsApi (ConvertTo-VsUtf8JsonBytes, Depth 6).
function Get-VsRunReportBodyBytes {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Body, [string]$Detail)
    $probe = [ordered]@{}
    foreach ($key in @($Body.Keys)) { $probe[$key] = $Body[$key] }
    $probe['detail'] = $Detail
    return (ConvertTo-VsUtf8JsonBytes -Value $probe -Depth 6).Length
}

# Kuerzt das Detail so, dass der GESENDETE Body VIRTUSPHERE_CLIENT_EVENT_MAX_BODY_BYTES
# nicht ueberschreitet. Gemessen wird die serialisierte Form (' & Co. zaehlen
# sechs Bytes), nicht der Klartext. Gesucht wird der laengste Praefix per binaerer
# Suche; die Serialisierung waechst mit jedem Zeichen, daher ist das Verfahren
# eindeutig. Ein Surrogatpaar wird nicht halbiert. Liefert $null, wenn nichts passt.
function Limit-VsReportDetailToBody {
    param([string]$Detail, [Parameter(Mandatory)][System.Collections.IDictionary]$Body)
    if ([string]::IsNullOrEmpty($Detail)) { return $null }
    $max = $script:VsClientEventBodyMaxBytes
    if ((Get-VsRunReportBodyBytes -Body $Body -Detail $Detail) -le $max) { return $Detail }

    $lo = 0
    $hi = $Detail.Length
    while ($lo -lt $hi) {
        $mid = [int][Math]::Floor(($lo + $hi + 1) / 2)
        if ((Get-VsRunReportBodyBytes -Body $Body -Detail $Detail.Substring(0, $mid)) -le $max) {
            $lo = $mid
        } else {
            $hi = $mid - 1
        }
    }
    if ($lo -gt 0 -and [char]::IsHighSurrogate($Detail[$lo - 1])) { $lo-- }
    if ($lo -le 0) { return $null }
    return $Detail.Substring(0, $lo)
}

# Baut das Summary-Objekt einer Quelle aus einer Hashtable: nur Whitelist-
# Schluessel, Zaehler als nicht-negative Ganzzahl, die zwei String-Felder als
# String. Liefert $null, wenn nichts uebrig bleibt (ein leeres Objekt lehnt der
# Server als Liste ab, deshalb nie senden).
function New-VsRunSummary {
    param(
        [Parameter(Mandatory)][ValidateSet('device-sync', 'packages-sync', 'autoimporter', 'mecm-site-health')][string]$Source,
        [hashtable]$Values
    )
    if (-not $Values) { return $null }
    $allowed = $script:VsRunSummaryFields[$Source]
    $clean = @{}
    foreach ($key in @($Values.Keys)) {
        if ($allowed -notcontains $key) { continue }
        $val = $Values[$key]
        if ($null -eq $val) { continue }
        if ($script:VsRunSummaryStringFields -contains $key) {
            $clean[$key] = [string]$val
            continue
        }
        $n = 0
        if ([int]::TryParse([string]$val, [ref]$n)) {
            if ($n -lt 0) { $n = 0 }
            $clean[$key] = $n
        }
    }
    if ($clean.Count -eq 0) { return $null }
    return $clean
}

# Zentrale Kategorisierung: gilt eine Fehlerkategorie fuer diese Quelle und
# dieses Outcome? Site-Health-Kategorien sind an ein festes Outcome gebunden,
# die Sync-Quellen teilen einen Satz. Spiegelt run_report_validate_error_category().
function Test-VsRunErrorCategory {
    param([string]$Source, [string]$Outcome, [string]$Category)
    if ([string]::IsNullOrWhiteSpace($Category)) { return $false }
    if ($Source -eq 'mecm-site-health') {
        if (-not $script:VsRunSiteErrorOutcome.ContainsKey($Category)) { return $false }
        return ($script:VsRunSiteErrorOutcome[$Category] -eq $Outcome)
    }
    return ($script:VsRunSyncErrorCategories -contains $Category)
}

# Loggt einen Zustellfehler des Run-Reports hoechstens einmal pro Throttle-
# Fenster ins Tageslog; dazwischen bleibt es bei Write-Debug (Opt-in-Konsole).
function Write-VsRunReportFailure {
    param([Parameter(Mandatory)]$ErrorRecord)
    $msg = 'Run-Report nicht zugestellt: {0}' -f (Get-VsErrorDetail -ErrorRecord $ErrorRecord)
    $now = Get-Date
    $due = $true
    if ($script:VsReportLastFailureLog) {
        if (($now - $script:VsReportLastFailureLog).TotalSeconds -lt $script:VsReportThrottleSeconds) { $due = $false }
    }
    if ($due) {
        # WARN, nicht DEBUG. Ein verlorener Run-Report heisst: die Statusseite
        # weiss von diesem Lauf nichts und faerbt die Zeile mit der Zeit gelb bis
        # rot, waehrend die Aufgabe tadellos laeuft. Auf DEBUG war das im
        # Tageslog nicht zu sehen, und die Doku behauptete ohnehin WARN. Gedrosselt
        # bleibt es: ein dauerhaft unerreichbares Portal soll das Log nicht fluten.
        Write-VsLog -Level WARN -Message $msg
        $script:VsReportLastFailureLog = $now
    } else {
        Write-Debug $msg
    }
}

# Fire-and-forget Run-Report (ADR-0018): baut den Body nach dem Wire-Contract,
# kuerzt Detail VOR dem Senden in Bytes und POSTet mit 5s-Timeout ueber
# Invoke-VsApi (gleicher Token-/Korrelations-Header wie der Heartbeat). Ein
# Zustellfehler wird NUR gedrosselt geloggt und NIE geworfen: der eigentliche
# MECM-Lauf darf daran nicht haengen. Kein Replay-Queue - der Server dedupt einen
# identisch wiederholten completed-run_id, die Ankunftsreihenfolge ist die Wahrheit.
function Send-VsRunReport {
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][ValidateSet('device-sync', 'packages-sync', 'autoimporter', 'mecm-site-health')][string]$Source,
        # Nicht $Event: das ist eine automatische PowerShell-Variable. Das
        # Wire-Feld heisst weiterhin "event".
        [Parameter(Mandatory)][ValidateSet('started', 'completed')][string]$RunEvent,
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][int]$IntervalSeconds,
        [ValidateSet('ok', 'warning', 'fail', 'unknown')][string]$Outcome,
        [string]$ErrorCategory,
        [int]$DurationMs,
        [string]$Detail,
        [hashtable]$Summary,
        # Nur mecm-site-health: Ergebnis von Get-VsMecmSiteParts.
        [System.Collections.IDictionary]$SiteParts,
        [string]$ScriptVersion
    )

    # interval_seconds in die gueltige Spanne klemmen, damit ein exotisch
    # konfiguriertes Intervall den Report nicht garantiert mit 400 verwirft.
    $interval = [int]$IntervalSeconds
    if ($interval -lt $script:VsRunIntervalMinSeconds) { $interval = $script:VsRunIntervalMinSeconds }
    if ($interval -gt $script:VsRunIntervalMaxSeconds) { $interval = $script:VsRunIntervalMaxSeconds }

    $body = [ordered]@{
        source           = $Source
        event            = $RunEvent
        run_id           = $RunId
        interval_seconds = $interval
    }
    if (-not [string]::IsNullOrWhiteSpace($ScriptVersion)) {
        $sv = $ScriptVersion
        if ($sv.Length -gt $script:VsRunScriptVersionMaxChars) { $sv = $sv.Substring(0, $script:VsRunScriptVersionMaxChars) }
        $body['script_version'] = $sv
    }

    if ($RunEvent -eq 'completed') {
        # outcome ist bei completed Pflicht; ein fehlender Wert waere ein
        # Programmierfehler im Aufrufer - dann ehrlich unknown melden.
        $effectiveOutcome = if ([string]::IsNullOrWhiteSpace($Outcome)) { 'unknown' } else { $Outcome }
        $body['outcome'] = $effectiveOutcome

        if ($effectiveOutcome -ne 'ok' -and -not [string]::IsNullOrWhiteSpace($ErrorCategory)) {
            $body['error_category'] = $ErrorCategory
        }

        if ($PSBoundParameters.ContainsKey('DurationMs')) {
            $d = [int]$DurationMs
            if ($d -lt 0) { $d = 0 }
            if ($d -gt $script:VsRunDurationMsMax) { $d = $script:VsRunDurationMsMax }
            $body['duration_ms'] = $d
        }

        if ($Summary) {
            $summaryClean = New-VsRunSummary -Source $Source -Values $Summary
            if ($null -ne $summaryClean) { $body['summary'] = $summaryClean }
        }

        # Eigenes Top-Level-Feld, kein Summary-Schluessel: ein aelteres Portal
        # ignoriert es und nimmt das Urteil trotzdem an.
        if ($Source -eq 'mecm-site-health' -and $null -ne $SiteParts) {
            $body['site_parts'] = $SiteParts
            Limit-VsSitePartsToBody -Body $body
        }

        # Zuletzt, weil die Laenge des Detail-Anteils vom uebrigen Body abhaengt.
        $detailClean = Get-VsReportDetail -Text $Detail -Token $Config.ReportToken
        $detailClean = Limit-VsReportDetailToBody -Detail $detailClean -Body $body
        if ($null -ne $detailClean) { $body['detail'] = $detailClean }
    }

    try {
        Invoke-VsApi -Config $Config -Path '/mecm_report.php?action=reportRun' -Method POST -Body $body -TimeoutSec 5 | Out-Null
    } catch {
        # Die Standortteile duerfen das Urteil nie kosten: lehnt ein Portal den
        # Bericht MIT site_parts ab (400), geht einmal die Basismeldung ohne
        # Teile raus. Ein Portal mit MSB kennt das Feld, ein aelteres ignoriert
        # es; der Rueckfall deckt einen Formfehler und Unerwartetes.
        $status = Get-VsErrorStatusCode -ErrorRecord $_
        if ($status -eq 400 -and $body.Contains('site_parts')) {
            Write-VsLog -Level WARN -Message 'Run-Report mit site_parts abgelehnt (400); sende die Basismeldung ohne Standortteile.'
            $body.Remove('site_parts')
            try {
                Invoke-VsApi -Config $Config -Path '/mecm_report.php?action=reportRun' -Method POST -Body $body -TimeoutSec 5 | Out-Null
            } catch {
                Write-VsRunReportFailure -ErrorRecord $_
            }
        } else {
            Write-VsRunReportFailure -ErrorRecord $_
        }
    }
}

# ===========================================================================
# Ursache je VM (MX1, FM-05): mecm_report.php?action=reportDeviceCauses
# ----------------------------------------------------------------------------
# Eigener Anzeigekanal neben reportRun (reportRun bleibt unveraendert). Der
# Device-Sync meldet je VM aus getDeviceList die eine Ursache, die sie gerade in
# der Warteschlange haelt: VM-ID, Rolloutrevision aus derselben Zeile und den
# ersten geraetebezogenen Code ihres Durchgangs. Geschlossenes Schema wie
# reportPackageRun; das Portal (lib/device_sync_cause_constants.php) ist die SSoT
# der Zahlen unten, Pester haelt den Spiegel. Portal first: ein altes Portal
# antwortet 400 (unbekannte Aktion) oder bei mehr als 8 KB 413; dann ruht der
# Versand 15 Minuten. Ein Zustellfehler ist nie ein Lauffehler und faerbt den
# Laufbericht nicht: sonst waere bei altem Portal jeder Lauf gelb.
# ===========================================================================
$script:VsDeviceCauseSchemaVersion = 1          # VIRTUSPHERE_DEVICE_SYNC_CAUSE_SCHEMA_VERSION
$script:VsDeviceCauseMaxEntries = 500           # VIRTUSPHERE_DEVICE_SYNC_CAUSE_MAX_ENTRIES
$script:VsDeviceCauseMaxBodyBytes = 65536       # VIRTUSPHERE_DEVICE_SYNC_CAUSE_MAX_BODY_BYTES
$script:VsDeviceCauseVmIdMax = 2147483647       # VIRTUSPHERE_DEVICE_SYNC_CAUSE_VM_ID_MAX
# Rhythmus (Q3): bei geaendertem Inhalt sofort, sonst alle 300 s zur Auffrischung.
$script:VsDeviceCauseRefreshSeconds = 300
# Pause nach einer Antwort, die ein Portal ohne diese Aktion gibt.
$script:VsDeviceCausePauseSeconds = 900
$script:VsDeviceCausePauseStatusCodes = @(400, 404, 413)
# Zustand im Prozess: zuletzt quittierter Stand, Pause, gedrosseltes Log.
$script:VsDeviceCauseAcknowledged = $null
$script:VsDeviceCausePausedUntil = $null
$script:VsDeviceCauseLastNoticeLog = $null

# Sammlung eines Laufs: VM-ID (Text) -> Eintrag, in Reihenfolge von getDeviceList.
function New-VsDeviceCauseSet {
    return (New-Object System.Collections.Specialized.OrderedDictionary)
}

# Positive Ganzzahl aus einem getDeviceList-Feld (JSON-Zahl oder Ziffernfolge),
# sonst $null. Nichts wird geraten: leer, 0, negativ, Bruch oder zu gross ergibt
# kein Paar. Fehlt die Revision (Portal vor Etappe 14D), entfaellt das Paar.
function ConvertTo-VsDeviceCauseNumber {
    param($Value)
    if ($null -eq $Value -or $Value -is [bool]) { return $null }
    $text = ([string]$Value).Trim()
    if ($text -cnotmatch '^[0-9]{1,10}$') { return $null }
    $number = [long]$text
    if ($number -lt 1 -or $number -gt $script:VsDeviceCauseVmIdMax) { return $null }
    return [int]$number
}

# Haengt die Ursache einer VM an (Q4: eine je VM, die erste geraetebezogene der
# uebergebenen Ursachenzeilen). Eine VM, die schon einen Eintrag hat, behaelt ihn.
# Die Zeilen sind die von Add-VsRunCause ("<code> target=..."); gepaart wird nur
# ein Code aus $script:VsDeviceCauseCodes.
function Add-VsDeviceCause {
    param(
        [System.Collections.IDictionary]$DeviceCauses,
        $VmId,
        $RolloutRevision,
        [object[]]$Causes = @()
    )
    if ($null -eq $DeviceCauses) { return }
    $vm = ConvertTo-VsDeviceCauseNumber -Value $VmId
    $revision = ConvertTo-VsDeviceCauseNumber -Value $RolloutRevision
    if ($null -eq $vm -or $null -eq $revision) { return }
    $key = [string]$vm
    if ($DeviceCauses.Contains($key)) { return }
    foreach ($cause in @($Causes)) {
        $code = ([string]$cause).Split(' ')[0]
        if ($script:VsDeviceCauseCodes -ccontains $code) {
            $DeviceCauses[$key] = [ordered]@{ vm_id = $vm; rollout_revision = $revision; code = $code }
            return
        }
    }
}

# Body als kompaktes UTF-8 (ohne BOM). Kompakt, weil Windows PowerShell 5.1 sonst
# so tief einrueckt, dass 500 Eintraege rund 107 statt 46 KB brauchen.
function ConvertTo-VsDeviceCauseBodyBytes {
    param([Parameter(Mandatory)][string]$RunId, [bool]$Complete, [object[]]$Entries = @())
    $body = [ordered]@{
        schema_version = $script:VsDeviceCauseSchemaVersion
        run_id         = $RunId
        complete       = $Complete
        causes         = [object[]]@($Entries)
    }
    $json = ConvertTo-Json -InputObject $body -Depth 6 -Compress
    return , ([Text.Encoding]::UTF8.GetBytes($json))
}

# Inhalt eines Berichts fuer den Rhythmus: unabhaengig von der Reihenfolge der
# Warteschlange und ohne run_id (die ist je Lauf neu).
function Get-VsDeviceCauseSignature {
    param([bool]$Complete, [object[]]$Entries = @())
    $parts = @($Entries | Sort-Object { [int]$_['vm_id'] } | ForEach-Object {
        '{0}:{1}:{2}' -f $_['vm_id'], $_['rollout_revision'], $_['code']
    })
    return ('complete={0};{1}' -f $Complete.ToString().ToLowerInvariant(), ($parts -join ','))
}

# Eine 2xx-Antwort ist erst mit success und dem Echo dieser run_id eine Quittung
# (wie Assert-VsPortalSuccess; Echo wie bei reportPackageRun, ADR-0044).
function Test-VsDeviceCauseAcknowledgement {
    param($Response, [Parameter(Mandatory)][string]$RunId)
    try { Assert-VsPortalSuccess -Response $Response -Operation 'reportDeviceCauses' } catch { return $false }
    $echo = $null
    if ($Response -is [System.Collections.IDictionary]) {
        $echo = $Response['run_id']
    } else {
        $property = $Response.PSObject.Properties['run_id']
        if ($null -ne $property) { $echo = $property.Value }
    }
    return ([string]$echo -ceq $RunId)
}

# Gedrosseltes Tageslog des Ursachenkanals (eigenes Fenster neben dem Run-Report).
function Write-VsDeviceCauseNotice {
    param([Parameter(Mandatory)][string]$Message, [Parameter(Mandatory)][datetime]$Now)
    $last = $script:VsDeviceCauseLastNoticeLog
    if ($null -ne $last) {
        $elapsed = ($Now - $last).TotalSeconds
        if ($elapsed -ge 0 -and $elapsed -lt $script:VsReportThrottleSeconds) {
            Write-Debug $Message
            return
        }
    }
    Write-VsLog -Level WARN -Message $Message
    $script:VsDeviceCauseLastNoticeLog = $Now
}

# Sendet die Ursachen eines Laufs. Wirft nie und aendert keinen Laufzustand.
# -Complete heisst: der Durchgang lief ohne Ausnahme ueber den vollstaendigen
# getDeviceList-Schnappschuss, das Portal darf damit seine Tabelle ersetzen. Mehr
# als 500 Eintraege oder mehr als 64 KiB kuerzen hinten und senden complete=false
# (das Portal ergaenzt dann nur). Den gesendeten Stand merkt sich die Funktion
# erst nach der Quittung. Rueckgabe fuer Tests und Diagnose: skipped, paused,
# unchanged, sent, unconfirmed oder failed.
function Send-VsDeviceCauseReport {
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][string]$RunId,
        [bool]$Complete = $false,
        [System.Collections.IDictionary]$DeviceCauses,
        [datetime]$Now = (Get-Date)
    )
    try {
        $entries = @()
        if ($null -ne $DeviceCauses) { $entries = @($DeviceCauses.Values) }
        # Ohne vollstaendigen Durchgang und ohne Ursache gibt es nichts zu sagen.
        if (-not $Complete -and $entries.Count -eq 0) { return 'skipped' }

        $paused = $script:VsDeviceCausePausedUntil
        if ($null -ne $paused -and $Now -lt $paused -and ($paused - $Now).TotalSeconds -le $script:VsDeviceCausePauseSeconds) { return 'paused' }

        $effectiveComplete = $Complete
        $sendEntries = $entries
        if ($sendEntries.Count -gt $script:VsDeviceCauseMaxEntries) {
            $sendEntries = @($sendEntries | Select-Object -First $script:VsDeviceCauseMaxEntries)
            $effectiveComplete = $false
        }
        $bytes = ConvertTo-VsDeviceCauseBodyBytes -RunId $RunId -Complete $effectiveComplete -Entries $sendEntries
        if ($bytes.Length -gt $script:VsDeviceCauseMaxBodyBytes) {
            # Laengster Praefix, der passt (binaere Suche; der Body waechst mit
            # jedem Eintrag).
            $effectiveComplete = $false
            $lo = 0
            $hi = $sendEntries.Count
            while ($lo -lt $hi) {
                $mid = [int][Math]::Floor(($lo + $hi + 1) / 2)
                $probe = ConvertTo-VsDeviceCauseBodyBytes -RunId $RunId -Complete $false -Entries @($sendEntries | Select-Object -First $mid)
                if ($probe.Length -le $script:VsDeviceCauseMaxBodyBytes) { $lo = $mid } else { $hi = $mid - 1 }
            }
            $sendEntries = @($sendEntries | Select-Object -First $lo)
            $bytes = ConvertTo-VsDeviceCauseBodyBytes -RunId $RunId -Complete $false -Entries $sendEntries
        }
        if ($sendEntries.Count -lt $entries.Count) {
            Write-VsDeviceCauseNotice -Now $Now -Message ('Ursachenbericht gekuerzt: {0} von {1} VMs gesendet, complete=false.' -f $sendEntries.Count, $entries.Count)
        }

        $signature = Get-VsDeviceCauseSignature -Complete $effectiveComplete -Entries $sendEntries
        $acknowledged = $script:VsDeviceCauseAcknowledged
        if ($null -ne $acknowledged -and [string]$acknowledged.Signature -ceq $signature) {
            $age = ($Now - [datetime]$acknowledged.At).TotalSeconds
            if ($age -ge 0 -and $age -lt $script:VsDeviceCauseRefreshSeconds) { return 'unchanged' }
        }

        try {
            $response = Invoke-VsApi -Config $Config -Path '/mecm_report.php?action=reportDeviceCauses' -Method POST -Body $bytes -TimeoutSec 5
        } catch {
            $status = Get-VsErrorStatusCode -ErrorRecord $_
            if ($null -ne $status -and $script:VsDeviceCausePauseStatusCodes -contains [int]$status) {
                $script:VsDeviceCausePausedUntil = $Now.AddSeconds($script:VsDeviceCausePauseSeconds)
                Write-VsDeviceCauseNotice -Now $Now -Message ('Ursachenbericht abgelehnt (HTTP {0}), Versand ruht {1} Minuten; kennt das Portal reportDeviceCauses noch nicht? {2}' -f $status, [int]($script:VsDeviceCausePauseSeconds / 60), (Get-VsErrorDetail -ErrorRecord $_))
            } else {
                Write-VsDeviceCauseNotice -Now $Now -Message ('Ursachenbericht nicht zugestellt: {0}' -f (Get-VsErrorDetail -ErrorRecord $_))
            }
            return 'failed'
        }
        if (-not (Test-VsDeviceCauseAcknowledgement -Response $response -RunId $RunId)) {
            Write-VsDeviceCauseNotice -Now $Now -Message 'Ursachenbericht ohne Quittung (success oder run_id fehlt); der naechste Lauf sendet erneut.'
            return 'unconfirmed'
        }
        $script:VsDeviceCauseAcknowledged = [pscustomobject]@{ Signature = $signature; At = $Now }
        return 'sent'
    } catch {
        # Letzte Sicherung: auch ein Programmierfehler hier darf den Sync nicht stoppen.
        try { Write-VsDeviceCauseNotice -Now (Get-Date) -Message ('Ursachenbericht nicht gebaut: {0}' -f $_.Exception.Message) } catch { Write-Debug $_ }
        return 'failed'
    }
}

# ===========================================================================
# Regeln ohne Provenienz (TS1-K8, ADR-0034 Amendment 11): reportUnownedMemberships
# ----------------------------------------------------------------------------
# Anzeigekanal wie reportDeviceCauses. Der Device-Sync meldet je VM, deren
# Mitgliedschaft er vollstaendig gelesen hat, die geprobten CollectionIDs und
# darunter die gewuenschten, vorhandenen Regeln ohne Provenienz (Plan-Topf
# preserve_manual). Das begruendet kein Eigentum: uebernehmen kann eine Regel nur
# ein Mensch im Portal. Das Portal (lib/mecm_unowned_report.php) ist die SSoT der
# Zahlen unten, Pester haelt den Spiegel. Jeder Eintrag gilt fuer sich, also teilt
# der Versand grosse Berichte in mehrere Anfragen. Ein altes Portal antwortet 400
# (unbekannte Aktion); dann ruht der Versand 15 Minuten. Ein Zustellfehler ist
# nie ein Lauffehler und aendert weder Ursachen noch Zaehler noch Journal.
# ===========================================================================
$script:VsUnownedReportSchemaVersion = 1        # VIRTUSPHERE_MECM_UNOWNED_REPORT_SCHEMA_VERSION
$script:VsUnownedReportMaxEntries = 500         # VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_ENTRIES
$script:VsUnownedReportMaxProbed = 200          # VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_PROBED
$script:VsUnownedReportMaxBodyBytes = 262144    # VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_BODY_BYTES
$script:VsUnownedReportPauseSeconds = 900
$script:VsUnownedReportPauseStatusCodes = @(400, 404, 413)
$script:VsUnownedReportPausedUntil = $null
$script:VsUnownedReportLastNoticeLog = $null

# Gleiche Form wie im Portal (mecm_unowned_report_collection_id_valid und
# mecm_unowned_report_rule): ein Wert, den das Portal ablehnen wuerde, geht nie
# auf die Leitung, weil eine 400 den ganzen Bericht verwirft.
function Test-VsUnownedCollectionId {
    param($Value)
    return ($Value -is [string] -and $Value -cmatch '\A[\x21-\x7E]{1,16}\z')
}

function Test-VsUnownedCollectionName {
    param($Value)
    if (-not ($Value -is [string]) -or $Value.Length -eq 0 -or $Value -cne $Value.Trim()) { return $false }
    if ($Value -match '[\x00-\x1F\x7F]') { return $false }
    # mb_strlen im Portal zaehlt Codepunkte; ein Ersatzpaar ist ein Codepunkt.
    $codePoints = 0
    for ($i = 0; $i -lt $Value.Length; $i++) {
        if (-not [char]::IsLowSurrogate($Value[$i])) { $codePoints++ }
    }
    return ($codePoints -le 255)
}

# Ein Berichtseintrag einer VM aus ihrem Plan, oder $null. ProbedIds sind die
# CollectionIDs, deren Mitgliedschaft dieser Lauf erfolgreich gelesen hat;
# Desired liefert den Typ je Name. Mehr geprobte IDs als die Portalgrenze ergeben
# keinen Eintrag (nichts wird abgeschnitten, das Portal behaelt den alten Stand).
function New-VsUnownedObservation {
    param(
        $VmId,
        $RolloutRevision,
        [Parameter(Mandatory)]$Plan,
        [object[]]$ProbedIds = @(),
        [object[]]$Desired = @()
    )
    $vm = ConvertTo-VsDeviceCauseNumber -Value $VmId
    $revision = ConvertTo-VsDeviceCauseNumber -Value $RolloutRevision
    if ($null -eq $vm -or $null -eq $revision) { return $null }

    $probed = New-Object System.Collections.Generic.List[string]
    $probedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($id in @($ProbedIds)) {
        if (-not (Test-VsUnownedCollectionId -Value $id)) { continue }
        if ($probedSet.Add([string]$id)) { $probed.Add([string]$id) }
    }
    if ($probed.Count -gt $script:VsUnownedReportMaxProbed) { return $null }

    $typeByName = [System.Collections.Generic.Dictionary[string,string]]::new([System.StringComparer]::Ordinal)
    foreach ($target in @($Desired)) {
        if ($null -ne $target -and -not $typeByName.ContainsKey([string]$target.name)) { $typeByName[[string]$target.name] = [string]$target.type }
    }
    $unowned = New-Object System.Collections.Generic.List[object]
    $unownedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($rule in @($Plan.preserve_manual)) {
        if ($null -eq $rule) { continue }
        $id = [string]$rule.collection_id
        $name = [string]$rule.collection_name
        if (-not $probedSet.Contains($id) -or -not (Test-VsUnownedCollectionName -Value $name)) { continue }
        if (-not $typeByName.ContainsKey($name) -or $typeByName[$name] -notin @('os', 'package', 'mission')) { continue }
        if (-not $unownedSet.Add($id)) { continue }
        $unowned.Add([ordered]@{ collection_id = $id; collection_name = $name; type = $typeByName[$name] })
    }
    return [ordered]@{
        vm_id            = $vm
        rollout_revision = $revision
        probed           = [object[]]$probed.ToArray()
        unowned          = [object[]]$unowned.ToArray()
    }
}

# Body als kompaktes UTF-8 (ohne BOM), aus den einzeln serialisierten Eintraegen
# zusammengesetzt, damit die Teilung nach Bytes nicht jeden Teil neu serialisiert.
function ConvertTo-VsUnownedReportBodyBytes {
    param([Parameter(Mandatory)][string]$RunId, [string[]]$EntryJson = @())
    $head = ConvertTo-Json -InputObject ([ordered]@{ schema_version = $script:VsUnownedReportSchemaVersion; run_id = $RunId }) -Compress
    $json = $head.Substring(0, $head.Length - 1) + ',"entries":[' + (@($EntryJson) -join ',') + ']}'
    return , ([Text.Encoding]::UTF8.GetBytes($json))
}

function ConvertTo-VsUnownedEntryJson {
    param([Parameter(Mandatory)]$Entry)
    return (ConvertTo-Json -InputObject $Entry -Depth 6 -Compress)
}

# Teilt die Eintraege in Anfragen von hoechstens MaxEntries Eintraegen und
# MaxBodyBytes Bytes. Ein Eintrag, der allein zu gross ist, entfaellt (das Portal
# behaelt fuer diese VM den alten Stand). Rueckgabe: Liste von string[]-Teilen.
function Split-VsUnownedReport {
    param([Parameter(Mandatory)][string]$RunId, [object[]]$Entries = @())
    $chunks = New-Object System.Collections.Generic.List[object]
    $current = New-Object System.Collections.Generic.List[string]
    $baseBytes = (ConvertTo-VsUnownedReportBodyBytes -RunId $RunId).Length
    $currentBytes = $baseBytes
    $dropped = 0
    foreach ($entry in @($Entries)) {
        if ($null -eq $entry) { continue }
        $json = ConvertTo-VsUnownedEntryJson -Entry $entry
        $size = [Text.Encoding]::UTF8.GetByteCount($json)
        if ($baseBytes + $size -gt $script:VsUnownedReportMaxBodyBytes) { $dropped++; continue }
        $separator = if ($current.Count -gt 0) { 1 } else { 0 }
        if ($current.Count -ge $script:VsUnownedReportMaxEntries -or $currentBytes + $separator + $size -gt $script:VsUnownedReportMaxBodyBytes) {
            $chunks.Add([string[]]$current.ToArray())
            $current = New-Object System.Collections.Generic.List[string]
            $currentBytes = $baseBytes
            $separator = 0
        }
        $current.Add($json)
        $currentBytes += $separator + $size
    }
    if ($current.Count -gt 0) { $chunks.Add([string[]]$current.ToArray()) }
    return [pscustomobject]@{ Chunks = $chunks.ToArray(); Dropped = $dropped }
}

# Quittung nur mit success und dem Echo dieser run_id (wie reportDeviceCauses).
function Test-VsUnownedReportAcknowledgement {
    param($Response, [Parameter(Mandatory)][string]$RunId)
    try { Assert-VsPortalSuccess -Response $Response -Operation 'reportUnownedMemberships' } catch { return $false }
    $echo = $null
    if ($Response -is [System.Collections.IDictionary]) {
        $echo = $Response['run_id']
    } else {
        $property = $Response.PSObject.Properties['run_id']
        if ($null -ne $property) { $echo = $property.Value }
    }
    return ([string]$echo -ceq $RunId)
}

# Gedrosseltes Log dieses Kanals (eigenes Fenster).
function Write-VsUnownedReportNotice {
    param([Parameter(Mandatory)][string]$Message, [Parameter(Mandatory)][datetime]$Now)
    $last = $script:VsUnownedReportLastNoticeLog
    if ($null -ne $last) {
        $elapsed = ($Now - $last).TotalSeconds
        if ($elapsed -ge 0 -and $elapsed -lt $script:VsReportThrottleSeconds) {
            Write-Debug $Message
            return
        }
    }
    Write-VsLog -Level WARN -Message $Message
    $script:VsUnownedReportLastNoticeLog = $Now
}

# Sendet die Beobachtungen eines Laufs. Wirft nie und aendert keinen Laufzustand.
# Rueckgabe fuer Tests und Diagnose: skipped, paused, sent, unconfirmed oder failed.
function Send-VsUnownedReport {
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][string]$RunId,
        [object[]]$Entries = @(),
        [datetime]$Now = (Get-Date)
    )
    try {
        $sendEntries = @($Entries | Where-Object { $null -ne $_ })
        if ($sendEntries.Count -eq 0) { return 'skipped' }
        $paused = $script:VsUnownedReportPausedUntil
        if ($null -ne $paused -and $Now -lt $paused -and ($paused - $Now).TotalSeconds -le $script:VsUnownedReportPauseSeconds) { return 'paused' }

        $split = Split-VsUnownedReport -RunId $RunId -Entries $sendEntries
        if ($split.Dropped -gt 0) {
            Write-VsUnownedReportNotice -Now $Now -Message ('Bericht nicht verwalteter Mitgliedschaften: {0} VM-Eintrag/Eintraege allein groesser als {1} Bytes, nicht gesendet.' -f $split.Dropped, $script:VsUnownedReportMaxBodyBytes)
        }
        foreach ($chunk in @($split.Chunks)) {
            $bytes = ConvertTo-VsUnownedReportBodyBytes -RunId $RunId -EntryJson $chunk
            try {
                $response = Invoke-VsApi -Config $Config -Path '/mecm_report.php?action=reportUnownedMemberships' -Method POST -Body $bytes -TimeoutSec 5
            } catch {
                $status = Get-VsErrorStatusCode -ErrorRecord $_
                if ($null -ne $status -and $script:VsUnownedReportPauseStatusCodes -contains [int]$status) {
                    $script:VsUnownedReportPausedUntil = $Now.AddSeconds($script:VsUnownedReportPauseSeconds)
                    Write-VsUnownedReportNotice -Now $Now -Message ('Bericht nicht verwalteter Mitgliedschaften abgelehnt (HTTP {0}), Versand ruht {1} Minuten; kennt das Portal reportUnownedMemberships noch nicht? {2}' -f $status, [int]($script:VsUnownedReportPauseSeconds / 60), (Get-VsErrorDetail -ErrorRecord $_))
                } else {
                    Write-VsUnownedReportNotice -Now $Now -Message ('Bericht nicht verwalteter Mitgliedschaften nicht zugestellt: {0}' -f (Get-VsErrorDetail -ErrorRecord $_))
                }
                return 'failed'
            }
            if (-not (Test-VsUnownedReportAcknowledgement -Response $response -RunId $RunId)) {
                Write-VsUnownedReportNotice -Now $Now -Message 'Bericht nicht verwalteter Mitgliedschaften ohne Quittung (success oder run_id fehlt); der naechste Lauf sendet erneut.'
                return 'unconfirmed'
            }
        }
        return 'sent'
    } catch {
        # Letzte Sicherung: auch ein Programmierfehler hier darf den Sync nicht stoppen.
        try { Write-VsUnownedReportNotice -Now (Get-Date) -Message ('Bericht nicht verwalteter Mitgliedschaften nicht gebaut: {0}' -f $_.Exception.Message) } catch { Write-Debug $_ }
        return 'failed'
    }
}

# ===========================================================================
# Namenspruefung vor der Bereitstellung (AW4, ADR-0043 Amendment 4)
# ----------------------------------------------------------------------------
# getNameCheckList liefert die Windows-Hostnamen der VMs, die noch nicht an
# MECM gebunden sind (meist noch ohne MAC, weil sie noch nicht bereitgestellt
# sind). Der Sync vergleicht sie mit demselben Geraeteindex wie die
# Identitaetsaufloesung und meldet ueber reportNameCheck nur die Treffer:
# ResourceIDs (hoechstens fuenf), Anzahl, mit/ohne MAC. Keine fremden Namen,
# keine fremden MACs, keine Schreibaktion in MECM. Eigener Fehlerpfad: ein
# Fehler hier aendert weder outcome noch Zaehler noch Ursachen des Laufs. Das
# Portal (lib/mecm_name_check_constants.php) ist die SSoT der Zahlen unten,
# Pester (VirtuSphere.MecmNameCheck.Tests.ps1) haelt den Spiegel. Portal first:
# ein altes Portal antwortet 400 (unbekannte Aktion); dann ruht nur die
# Namenspruefung 15 Minuten.
# ===========================================================================
$script:VsNameCheckSchemaVersion = 1          # VIRTUSPHERE_MECM_NAME_CHECK_SCHEMA_VERSION
$script:VsNameCheckMaxEntries = 500           # VIRTUSPHERE_MECM_NAME_CHECK_MAX_ENTRIES
$script:VsNameCheckMaxBodyBytes = 65536       # VIRTUSPHERE_MECM_NAME_CHECK_MAX_BODY_BYTES
$script:VsNameCheckMaxDevices = 5             # VIRTUSPHERE_MECM_NAME_CHECK_MAX_DEVICES
$script:VsNameCheckResourceIdMax = 4294967295 # VIRTUSPHERE_MECM_NAME_CHECK_RESOURCE_ID_MAX
$script:VsNameCheckIntervalSeconds = 900      # VIRTUSPHERE_MECM_NAME_CHECK_INTERVAL_SECONDS
# Die Liste wird hoechstens so oft gelesen; eine geaenderte Liste prueft sofort.
$script:VsNameCheckListPollSeconds = 60
$script:VsNameCheckPauseSeconds = 900
$script:VsNameCheckPauseStatusCodes = @(400, 404, 413)
# Zustand im Prozess: naechster Listenabruf, letzte Pruefung, Pause, Log.
$script:VsNameCheckListDue = [datetime]::MinValue
$script:VsNameCheckLastAt = $null
$script:VsNameCheckLastSignature = $null
$script:VsNameCheckPausedUntil = $null
$script:VsNameCheckLastNoticeLog = $null

# Eine MECM-ResourceID als Zahl (1 bis 2^32-1), sonst $null. Nichts wird geraten.
function ConvertTo-VsNameCheckResourceId {
    param($Value)
    if ($null -eq $Value -or $Value -is [bool]) { return $null }
    $text = ([string]$Value).Trim()
    if ($text -cnotmatch '^[0-9]{1,10}$') { return $null }
    $number = [long]$text
    if ($number -lt 1 -or $number -gt $script:VsNameCheckResourceIdMax) { return $null }
    return $number
}

# Die reine Entscheidung je VM: $null (kein Treffer) oder der Treffer mit
# device_count und hoechstens fuenf Geraeten {resource_id, has_mac}, nach
# ResourceID sortiert. Dieselbe Regel wie Resolve-VsDeviceIdentity fuer eine
# ungebundene VM, vorweggenommen: kein Geraet mit dem Namen ist frei; genau ein
# Geraet mit dem Namen, das eine MAC dieser VM traegt, wuerde der Import
# uebernehmen; alles andere sperrt nach der Bereitstellung (mac_conflict oder
# device_identity_ambiguous) und ist deshalb schon jetzt ein Treffer.
function Get-VsNameCheckHit {
    param(
        [Parameter(Mandatory)]$Index,
        [string]$Hostname,
        [string[]]$Macs = @()
    )
    if (-not (Test-VsRolloutHostname $Hostname)) { return $null }
    $records = @(Get-VsIndexHits -Map $Index.ByName -Key (ConvertTo-VsHostnameKey $Hostname))
    $byId = [System.Collections.Generic.SortedDictionary[long,object]]::new()
    foreach ($record in $records) {
        $resourceId = ConvertTo-VsNameCheckResourceId $record.ResourceID
        if ($null -eq $resourceId -or $byId.ContainsKey($resourceId)) { continue }
        $byId[$resourceId] = @(ConvertTo-VsNormalizedMacList $record.MACAddress)
    }
    if ($byId.Count -eq 0) { return $null }
    if ($byId.Count -eq 1) {
        $vmMacs = @{}
        foreach ($mac in @($Macs)) {
            $normalized = ConvertTo-VsNormalizedMac ([string]$mac)
            if ($normalized) { $vmMacs[$normalized] = $true }
        }
        foreach ($recordMacs in $byId.Values) {
            foreach ($recordMac in @($recordMacs)) {
                if ($vmMacs.ContainsKey([string]$recordMac)) { return $null }
            }
        }
    }
    $devices = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $byId.GetEnumerator()) {
        if ($devices.Count -ge $script:VsNameCheckMaxDevices) { break }
        $devices.Add([ordered]@{ resource_id = [long]$entry.Key; has_mac = (@($entry.Value).Count -gt 0) })
    }
    return [ordered]@{ device_count = [int]$byId.Count; devices = [object[]]$devices.ToArray() }
}

# Liest die Antwort von getNameCheckList: Ok, Truncated und die VMs mit
# vm_id, rollout_revision, vm_hostname und macs. Eine Zeile mit unbrauchbaren
# Werten faellt weg (das Portal liefert sie nie); ein unbekanntes Schema ist
# kein Ergebnis.
function ConvertFrom-VsNameCheckList {
    param($Response)
    $fail = @{ Ok = $false; Truncated = $false; Vms = @() }
    if ($null -eq $Response) { return $fail }
    $schema = $Response.PSObject.Properties['schema_version']
    if ($null -eq $schema -or [string]$schema.Value -cne [string]$script:VsNameCheckSchemaVersion) { return $fail }
    $truncatedProperty = $Response.PSObject.Properties['truncated']
    $vmsProperty = $Response.PSObject.Properties['vms']
    if ($null -eq $truncatedProperty -or $truncatedProperty.Value -isnot [bool] -or $null -eq $vmsProperty) { return $fail }
    $vms = New-Object System.Collections.Generic.List[object]
    foreach ($vm in @($vmsProperty.Value | ForEach-Object { $_ })) {
        if ($null -eq $vm) { continue }
        $vmId = ConvertTo-VsDeviceCauseNumber -Value $vm.vm_id
        $revision = ConvertTo-VsDeviceCauseNumber -Value $vm.rollout_revision
        $hostname = [string]$vm.vm_hostname
        if ($null -eq $vmId -or $null -eq $revision -or -not (Test-VsRolloutHostname $hostname) -or $hostname -cne $hostname.Trim()) { continue }
        $macs = @(@($vm.macs) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
        $vms.Add([pscustomobject]@{ VmId = $vmId; Revision = $revision; Hostname = $hostname; Macs = $macs })
    }
    return @{ Ok = $true; Truncated = [bool]$truncatedProperty.Value; Vms = $vms.ToArray() }
}

# Inhalt der Liste fuer den Takt: geaendert heisst sofort pruefen.
function Get-VsNameCheckListSignature {
    param([object[]]$Vms = @(), [bool]$Truncated)
    $parts = @(@($Vms) | Sort-Object { [int]$_.VmId } | ForEach-Object {
        '{0}:{1}:{2}:{3}' -f $_.VmId, $_.Revision, (ConvertTo-VsHostnameKey $_.Hostname), ((@($_.Macs | ForEach-Object { ConvertTo-VsNormalizedMac ([string]$_) }) | Sort-Object) -join '|')
    })
    return ('truncated={0};{1}' -f $Truncated.ToString().ToLowerInvariant(), ($parts -join ','))
}

# Body als kompaktes UTF-8 (ohne BOM), wie beim Ursachenbericht.
function ConvertTo-VsNameCheckBodyBytes {
    param([Parameter(Mandatory)][string]$RunId, [bool]$Complete, [object[]]$Entries = @())
    $body = [ordered]@{
        schema_version = $script:VsNameCheckSchemaVersion
        run_id         = $RunId
        complete       = $Complete
        hits           = [object[]]@($Entries)
    }
    $json = ConvertTo-Json -InputObject $body -Depth 8 -Compress
    return , ([Text.Encoding]::UTF8.GetBytes($json))
}

# Eine 2xx-Antwort ist erst mit success und dem Echo dieser run_id eine Quittung.
function Test-VsNameCheckAcknowledgement {
    param($Response, [Parameter(Mandatory)][string]$RunId)
    try { Assert-VsPortalSuccess -Response $Response -Operation 'reportNameCheck' } catch { return $false }
    $echo = $null
    if ($Response -is [System.Collections.IDictionary]) {
        $echo = $Response['run_id']
    } else {
        $property = $Response.PSObject.Properties['run_id']
        if ($null -ne $property) { $echo = $property.Value }
    }
    return ([string]$echo -ceq $RunId)
}

# Gedrosseltes Tageslog der Namenspruefung (eigenes Fenster).
function Write-VsNameCheckNotice {
    param([Parameter(Mandatory)][string]$Message, [Parameter(Mandatory)][datetime]$Now)
    $last = $script:VsNameCheckLastNoticeLog
    if ($null -ne $last) {
        $elapsed = ($Now - $last).TotalSeconds
        if ($elapsed -ge 0 -and $elapsed -lt $script:VsReportThrottleSeconds) {
            Write-Debug $Message
            return
        }
    }
    Write-VsLog -Level WARN -Message $Message
    $script:VsNameCheckLastNoticeLog = $Now
}

# Haelt die Namenspruefung nach einer Antwort an, die ein Portal ohne diese
# Aktionen gibt (400, 404) oder die die Groesse ablehnt (413).
function Set-VsNameCheckPauseOnStatus {
    param($ErrorRecord, [Parameter(Mandatory)][datetime]$Now, [Parameter(Mandatory)][string]$What)
    $status = Get-VsErrorStatusCode -ErrorRecord $ErrorRecord
    if ($null -ne $status -and $script:VsNameCheckPauseStatusCodes -contains [int]$status) {
        $script:VsNameCheckPausedUntil = $Now.AddSeconds($script:VsNameCheckPauseSeconds)
        Write-VsNameCheckNotice -Now $Now -Message ('{0} abgelehnt (HTTP {1}), Namenspruefung ruht {2} Minuten; kennt das Portal die Namenspruefung noch nicht? {3}' -f $What, $status, [int]($script:VsNameCheckPauseSeconds / 60), (Get-VsErrorDetail -ErrorRecord $ErrorRecord))
    } else {
        Write-VsNameCheckNotice -Now $Now -Message ('{0} fehlgeschlagen: {1}' -f $What, (Get-VsErrorDetail -ErrorRecord $ErrorRecord))
    }
}

# Sendet die Treffer einer Pruefung. Mehr als 500 Eintraege oder mehr als
# 64 KiB kuerzen hinten und senden complete=false (das Portal ergaenzt dann nur).
# Rueckgabe: sent, unconfirmed oder failed.
function Send-VsNameCheckReport {
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][string]$RunId,
        [bool]$Complete = $false,
        [object[]]$Entries = @(),
        [datetime]$Now = (Get-Date)
    )
    $entries = @($Entries)
    $effectiveComplete = $Complete
    $sendEntries = $entries
    if ($sendEntries.Count -gt $script:VsNameCheckMaxEntries) {
        $sendEntries = @($sendEntries | Select-Object -First $script:VsNameCheckMaxEntries)
        $effectiveComplete = $false
    }
    $bytes = ConvertTo-VsNameCheckBodyBytes -RunId $RunId -Complete $effectiveComplete -Entries $sendEntries
    if ($bytes.Length -gt $script:VsNameCheckMaxBodyBytes) {
        $effectiveComplete = $false
        $lo = 0
        $hi = $sendEntries.Count
        while ($lo -lt $hi) {
            $mid = [int][Math]::Floor(($lo + $hi + 1) / 2)
            $probe = ConvertTo-VsNameCheckBodyBytes -RunId $RunId -Complete $false -Entries @($sendEntries | Select-Object -First $mid)
            if ($probe.Length -le $script:VsNameCheckMaxBodyBytes) { $lo = $mid } else { $hi = $mid - 1 }
        }
        $sendEntries = @($sendEntries | Select-Object -First $lo)
        $bytes = ConvertTo-VsNameCheckBodyBytes -RunId $RunId -Complete $false -Entries $sendEntries
    }
    if ($sendEntries.Count -lt $entries.Count) {
        Write-VsNameCheckNotice -Now $Now -Message ('Namenspruefung gekuerzt: {0} von {1} Treffern gesendet, complete=false.' -f $sendEntries.Count, $entries.Count)
    }
    try {
        $response = Invoke-VsApi -Config $Config -Path '/mecm_report.php?action=reportNameCheck' -Method POST -Body $bytes -TimeoutSec 5
    } catch {
        Set-VsNameCheckPauseOnStatus -ErrorRecord $_ -Now $Now -What 'Bericht der Namenspruefung'
        return 'failed'
    }
    if (-not (Test-VsNameCheckAcknowledgement -Response $response -RunId $RunId)) {
        Write-VsNameCheckNotice -Now $Now -Message 'Bericht der Namenspruefung ohne Quittung (success oder run_id fehlt); die naechste Pruefung sendet erneut.'
        return 'unconfirmed'
    }
    return 'sent'
}

# Ein Durchgang der Namenspruefung, aufgerufen nach jedem Lauf des Device-Syncs.
# -Index ist der Geraeteindex dieses Laufs, wenn der Lauf MECM gelesen hat;
# sonst liest -ReadDevices (Get-CMDevice -Fast) nur, wenn geprueft wird. Geprueft
# wird hoechstens alle 15 Minuten oder sofort bei geaenderter Liste; die Liste
# selbst wird hoechstens einmal je Minute gelesen. Wirft nie. Rueckgabe fuer
# Tests und Diagnose: paused, idle, failed, unchanged, sent, unconfirmed.
function Invoke-VsNameCheck {
    param(
        [Parameter(Mandatory)]$Config,
        $Index = $null,
        [scriptblock]$ReadDevices,
        [datetime]$Now = (Get-Date)
    )
    try {
        $paused = $script:VsNameCheckPausedUntil
        if ($null -ne $paused -and $Now -lt $paused -and ($paused - $Now).TotalSeconds -le $script:VsNameCheckPauseSeconds) { return 'paused' }
        if ($Now -lt $script:VsNameCheckListDue) { return 'idle' }
        $script:VsNameCheckListDue = $Now.AddSeconds($script:VsNameCheckListPollSeconds)

        try {
            $response = Invoke-VsApi -Config $Config -Path '/mecm-api.php?action=getNameCheckList' -TimeoutSec 20
        } catch {
            Set-VsNameCheckPauseOnStatus -ErrorRecord $_ -Now $Now -What 'Liste der Namenspruefung'
            return 'failed'
        }
        $list = ConvertFrom-VsNameCheckList -Response $response
        if (-not $list.Ok) {
            Write-VsNameCheckNotice -Now $Now -Message 'Liste der Namenspruefung unbrauchbar (Schema oder Felder); keine Pruefung.'
            return 'failed'
        }

        $signature = Get-VsNameCheckListSignature -Vms $list.Vms -Truncated $list.Truncated
        $last = $script:VsNameCheckLastAt
        $intervalDue = $null -eq $last -or ($Now - [datetime]$last).TotalSeconds -ge $script:VsNameCheckIntervalSeconds -or ($Now - [datetime]$last).TotalSeconds -lt 0
        if (-not $intervalDue -and $signature -ceq [string]$script:VsNameCheckLastSignature) { return 'unchanged' }
        # Auch ein misslungener Versuch zaehlt als Pruefung: sonst liefe die
        # MECM-Vollabfrage bei einem gestoerten Provider jede Minute.
        $script:VsNameCheckLastAt = $Now
        $script:VsNameCheckLastSignature = $signature

        $entries = New-Object System.Collections.Generic.List[object]
        if (@($list.Vms).Count -gt 0) {
            if ($null -eq $Index) {
                if ($null -eq $ReadDevices) { return 'failed' }
                try {
                    $Index = New-VsMecmDeviceIndex -Devices @(& $ReadDevices)
                } catch {
                    Write-VsNameCheckNotice -Now $Now -Message ('Namenspruefung: MECM-Geraete nicht lesbar, naechste Pruefung in {0} Minuten: {1}' -f [int]($script:VsNameCheckIntervalSeconds / 60), $_.Exception.Message)
                    return 'failed'
                }
            }
            foreach ($vm in @($list.Vms)) {
                $hit = Get-VsNameCheckHit -Index $Index -Hostname $vm.Hostname -Macs $vm.Macs
                if ($null -eq $hit) { continue }
                $entries.Add([ordered]@{
                    vm_id            = [int]$vm.VmId
                    rollout_revision = [int]$vm.Revision
                    vm_hostname      = [string]$vm.Hostname
                    device_count     = [int]$hit.device_count
                    devices          = [object[]]@($hit.devices)
                })
            }
        }
        if ($entries.Count -gt 0) {
            Write-VsLog -Message ('Namenspruefung: {0} von {1} VMs tragen einen Windows-Hostnamen, den in MECM schon ein Geraet traegt.' -f $entries.Count, @($list.Vms).Count)
        }
        return (Send-VsNameCheckReport -Config $Config -RunId (New-VsRunId) -Complete (-not $list.Truncated) -Entries $entries.ToArray() -Now $Now)
    } catch {
        try { Write-VsNameCheckNotice -Now (Get-Date) -Message ('Namenspruefung nicht ausgefuehrt: {0}' -f $_.Exception.Message) } catch { Write-Debug $_ }
        return 'failed'
    }
}

# ---------------------------------------------------------------------------
# MECM Site-Health (Provider-Aufloesung + SMS_SummarizerSiteStatus)
# ---------------------------------------------------------------------------

# Reine Status-Abbildung (SMS_SummarizerSiteStatus.Status -> Outcome/Kategorie):
# 0=OK, 1=Warnung, 2=Kritisch, alles andere unbekannt. Als reine Funktion, damit
# Pester sie ohne MECM prueft. Spiegelt VIRTUSPHERE_RUN_SITE_ERROR_OUTCOME.
function Get-VsSiteHealthOutcome {
    param([Parameter(Mandatory)][int]$RawStatus)
    switch ($RawStatus) {
        0 { return [pscustomobject]@{ Outcome = 'ok';      ErrorCategory = $null } }
        1 { return [pscustomobject]@{ Outcome = 'warning'; ErrorCategory = 'site_warning' } }
        2 { return [pscustomobject]@{ Outcome = 'fail';    ErrorCategory = 'site_critical' } }
        default { return [pscustomobject]@{ Outcome = 'unknown'; ErrorCategory = 'query_failed' } }
    }
}

# provider_unreachable wird erst nach dem ZWEITEN aufeinanderfolgenden Fehlzyklus
# gemeldet: der erste kann ein MECM-Neustart sein, den man nicht sofort als
# Fehler schreiben will. Vorher wird die Kategorie auf query_failed gedaempft.
# Reine Funktion, damit Pester die Zwei-Zyklen-Regel ohne die Endlosschleife deckt.
function Get-VsSiteHealthReportCategory {
    param([string]$Category, [int]$ConsecutiveFailures)
    if ($Category -eq 'provider_unreachable' -and $ConsecutiveFailures -lt 2) {
        return 'query_failed'
    }
    return $Category
}

# A run can legally outlive the report contract's one-day duration bound.
# Convert and clamp before casting to Int32; casting a larger TotalMilliseconds
# value directly would make the error reporter itself throw on a very long run.
function Get-VsRunDurationMilliseconds {
    param([Parameter(Mandatory)][datetime]$StartedAt, [datetime]$Now = (Get-Date))
    $milliseconds = ($Now - $StartedAt).TotalMilliseconds
    if ($milliseconds -lt 0) { return 0 }
    if ($milliseconds -gt $script:VsRunDurationMsMax) { return [int]$script:VsRunDurationMsMax }
    return [int][Math]::Floor($milliseconds)
}

# Kategorisiert einen Provider-Fehler sprachunabhaengig ueber den HRESULT und
# best-effort ueber den Meldungstext. NIE wird die volle MECM-Meldung uebernommen;
# der Aufrufer meldet nur die Kategorie.
function Get-VsProviderFaultCategory {
    param([Parameter(Mandatory)]$ErrorRecord)
    $msg = ''
    $hres = 0
    try { $msg = [string]$ErrorRecord.Exception.Message } catch { Write-Debug $_ }
    try { if ($ErrorRecord.Exception.HResult) { $hres = [int]$ErrorRecord.Exception.HResult } } catch { Write-Debug $_ }

    # 0x80070005 = Zugriff verweigert; -2147024891 als signed int.
    if ($hres -eq -2147024891 -or $msg -match '(?i)access is denied|access denied|zugriff verweigert|E_ACCESSDENIED|0x80070005') {
        return 'provider_access_denied'
    }
    # 0x800706BA = RPC-Server nicht verfuegbar; -2147023174 signed.
    if ($hres -eq -2147023174 -or $msg -match '(?i)RPC server is unavailable|server is unavailable|cannot connect|network path|could not be resolved|not reachable|nicht erreichbar|timed out|0x800706BA') {
        return 'provider_unreachable'
    }
    return 'query_failed'
}

# Loest die SMS-Provider-Maschine in fester Reihenfolge auf:
#  1. -ProviderMachine (Installer-Param) bzw. Registry MECM_ProviderMachine,
#  2. lokale WMI-Erkennung: antwortet root\SMS __NAMESPACE lokal, ist der lokale
#     Rechner der Provider,
#  3. Root des initialisierten CMSite-PSDrive,
#  4. lokaler Rechnername als letzter Notnagel.
function Get-VsProviderMachine {
    param($Config, [string]$ProviderMachine)

    if (-not [string]::IsNullOrWhiteSpace($ProviderMachine)) { return $ProviderMachine.Trim() }
    if ($Config -and -not [string]::IsNullOrWhiteSpace($Config.ProviderMachine)) { return ([string]$Config.ProviderMachine).Trim() }

    try {
        $ns = Get-CimInstance -Namespace 'root\SMS' -ClassName '__NAMESPACE' -ErrorAction Stop |
            Where-Object { $_.Name -like 'site_*' } | Select-Object -First 1
        if ($ns) { return $env:COMPUTERNAME }
    } catch { Write-Debug $_ }

    try {
        $drive = Get-PSDrive -PSProvider CMSite -ErrorAction Stop | Select-Object -First 1
        if ($drive -and -not [string]::IsNullOrWhiteSpace($drive.Root)) { return [string]$drive.Root }
    } catch { Write-Debug $_ }

    return $env:COMPUTERNAME
}

# Fragt SMS_SummarizerSiteStatus fuer den konfigurierten Site-Code per CIM ab.
# Kein ConfigurationManager-Modul noetig und keines wird geladen: der PSDrive-
# Fallback in Get-VsProviderMachine liest hoechstens ein bereits vorhandenes
# CMSite-PSDrive, importiert aber selbst kein Modul (in einem SYSTEM-Prozess
# waere ein Modul-Load unnoetig schwer und fehleranfaellig). Liefert immer ein
# Objekt (wirft nie), mit Site-Code, Provider, numerischem Rohstatus und
# abgeleitetem Outcome/Kategorie. Reports kopieren nie die MECM-Statusmeldung -
# nur diese vier Werte; die Zaehlung der Rollen und Komponenten (site_parts)
# liefert getrennt Get-VsMecmSiteParts.
function Get-VsMecmSiteHealth {
    param($Config, [string]$ProviderMachine)

    # Health is about the configured Site, never the first site namespace or
    # PSDrive that happens to be visible. Missing configuration is unknown.
    $siteCode = if ($Config -and -not [string]::IsNullOrWhiteSpace($Config.SiteCodeFallback)) {
        ([string]$Config.SiteCodeFallback).Trim()
    } else { $null }
    $provider = Get-VsProviderMachine -Config $Config -ProviderMachine $ProviderMachine

    $result = [pscustomobject]@{
        SiteCode      = $siteCode
        Provider      = $provider
        RawStatus     = $null
        Outcome       = 'unknown'
        ErrorCategory = 'query_failed'
    }

    # Jeder Fehlerpfad schreibt EINE WARN-Zeile mit seiner Ursache. Der Report
    # traegt nur die Kategorie; ohne diese Zeile stand nirgends, warum "unknown".
    # Die Ausnahme-Meldung bleibt lokal (Get-VsErrorDetail, gekuerzt) und geht nie
    # an das Portal.
    if ([string]::IsNullOrWhiteSpace($siteCode)) {
        Write-VsLog -Level WARN -Message 'Site-Health: kein Site-Code konfiguriert (SiteCodeFallback fehlt); ohne Abfrage unknown.'
        return $result
    }

    try {
        $namespace = 'root\SMS\site_{0}' -f $siteCode
        $cimParams = @{
            Namespace   = $namespace
            ClassName   = 'SMS_SummarizerSiteStatus'
            ErrorAction = 'Stop'
        }
        if (-not [string]::IsNullOrWhiteSpace($provider) -and $provider -ne $env:COMPUTERNAME) {
            $cimParams['ComputerName'] = $provider
        }

        $all = @(Get-CimInstance @cimParams)
        $matching = @($all | Where-Object { [string]$_.SiteCode -eq $siteCode })
        if ($matching.Count -ne 1) {
            Write-VsLog -Level WARN -Message ('Site-Health: SMS_SummarizerSiteStatus lieferte {0} Zeilen fuer Site {1} (erwartet genau 1); unknown.' -f $matching.Count, $siteCode)
            $result.ErrorCategory = 'query_failed'
            return $result
        }
        $status = $matching[0]
        if (-not $status.PSObject.Properties['Status']) {
            Write-VsLog -Level WARN -Message ('Site-Health: Spalte Status fehlt in der Antwort fuer Site {0}; unknown.' -f $siteCode)
            return $result
        }

        $raw = 0
        if (-not [int]::TryParse([string]$status.Status, [ref]$raw)) {
            Write-VsLog -Level WARN -Message ('Site-Health: Status fuer Site {0} ist keine ganze Zahl und nicht lesbar; unknown.' -f $siteCode)
            return $result
        }
        $mapped = Get-VsSiteHealthOutcome -RawStatus $raw
        $result.RawStatus     = $raw
        $result.Outcome       = $mapped.Outcome
        $result.ErrorCategory = $mapped.ErrorCategory
        return $result
    } catch {
        $result.Outcome       = 'unknown'
        $result.ErrorCategory = Get-VsProviderFaultCategory -ErrorRecord $_
        Write-VsLog -Level WARN -Message ('Site-Health: Abfrage fuer Site {0} fehlgeschlagen ({1}): {2}' -f $siteCode, $result.ErrorCategory, (Get-VsErrorDetail -ErrorRecord $_))
        return $result
    }
}

# Reine Zaehlung (Pester ohne MECM): Summarizer-Zeilen der konfigurierten Site
# -> Liste {name, status, count} je Typname und Status 1/2, kritisch zuerst,
# hoechstens VsSitePartMaxEntries Eintraege. Ein Name ausserhalb des Musters wird
# nie gesendet, sondern wie jeder abgeschnittene Eintrag in Omitted gezaehlt
# (Anzahl der nicht uebertragenen Instanzen). Omitted > 0 heisst fuer das
# Portal: das MECM-Urteil gilt.
# Gezaehlt werden Instanzen, keine Zeilen: SMS_SiteSystemSummarizer hat je
# Speicherobjekt (Laufwerk, SQL-DB, SQL-Log) eine Zeile, ein DP mit zwei
# Laufwerken waere sonst doppelt. Je Typname und Instanz ($InstanceProperty:
# SiteSystem bzw. MachineName) zaehlt der schlechteste Status einmal. Die
# Instanz dient nur dem Zusammenfassen und verlaesst die Funktion nie. Fehlt
# sie, zaehlt die Zeile als eigene Instanz.
function ConvertTo-VsSitePartList {
    param(
        [object[]]$Rows,
        [Parameter(Mandatory)][string]$NameProperty,
        [Parameter(Mandatory)][string]$InstanceProperty,
        [Parameter(Mandatory)][string]$SiteCode
    )
    $worst = @{}
    $omitted = 0
    $index = 0
    foreach ($row in @($Rows)) {
        $index++
        if ($null -eq $row) { continue }
        if ([string]$row.SiteCode -ne $SiteCode) { continue }
        $status = 0
        if (-not [int]::TryParse([string]$row.Status, [ref]$status)) { continue }
        if ($script:VsSitePartStatuses -notcontains $status) { continue }
        $name = [string]$row.$NameProperty
        $instance = [string]$row.$InstanceProperty
        if ([string]::IsNullOrEmpty($instance)) { $instance = '#' + $index }
        # '|' steht nie in einem erlaubten Namen; ein ungueltiger Name wird
        # unter seinem Rohtext zusammengefasst und spaeter nur gezaehlt.
        $key = '{0}|{1}' -f $name, $instance
        if (-not $worst.ContainsKey($key) -or $status -gt [int]$worst[$key].Status) {
            $worst[$key] = [pscustomobject]@{ Name = $name; Status = $status }
        }
    }
    $counts = @{}
    foreach ($item in $worst.Values) {
        # -cnotmatch: wie PHP case-sensitiv (beide Muster nennen ohnehin A-Z und a-z).
        if ($item.Name -cnotmatch $script:VsSitePartNamePattern) { $omitted++; continue }
        $key = '{0}|{1}' -f $item.Name, $item.Status
        if ($counts.ContainsKey($key)) {
            $counts[$key].count = [int]$counts[$key].count + 1
        } else {
            $counts[$key] = [ordered]@{ name = $item.Name; status = [int]$item.Status; count = 1 }
        }
    }
    $sorted = @($counts.Values | Sort-Object -Property `
        @{ Expression = { [int]$_.status }; Descending = $true },
        @{ Expression = { [int]$_.count }; Descending = $true },
        @{ Expression = { [string]$_.name }; Descending = $false })
    $entries = @($sorted | Select-Object -First $script:VsSitePartMaxEntries)
    foreach ($dropped in @($sorted | Select-Object -Skip $script:VsSitePartMaxEntries)) {
        $omitted += [int]$dropped.count
    }
    return [pscustomobject]@{ Entries = $entries; Omitted = [int]$omitted }
}

# Zaehlt die Standortsystemrollen (SMS_SiteSystemSummarizer.Role) und
# Komponenten (SMS_ComponentSummarizer.ComponentName, Konsolenansicht "Since
# 12:00:00 AM") mit Status Warnung oder kritisch. Liefert das site_parts-Objekt
# oder $null, wenn eine der beiden Abfragen scheitert (eine WARN-Zeile): dann
# zeigt das Portal das MECM-Urteil unveraendert. Wirft nie; das Urteil aus
# Get-VsMecmSiteHealth bleibt davon unberuehrt. Servernamen (SiteSystem,
# MachineName) fassen nur lokal Zeilen zusammen und werden nie gesendet;
# Meldungstexte werden nie gelesen.
function Get-VsMecmSiteParts {
    param([Parameter(Mandatory)][string]$SiteCode, [string]$Provider)
    $cimParams = @{
        Namespace   = ('root\SMS\site_{0}' -f $SiteCode)
        ErrorAction = 'Stop'
    }
    if (-not [string]::IsNullOrWhiteSpace($Provider) -and $Provider -ne $env:COMPUTERNAME) {
        $cimParams['ComputerName'] = $Provider
    }
    try {
        $roleRows = @(Get-CimInstance @cimParams -ClassName 'SMS_SiteSystemSummarizer' -Filter 'Status <> 0')
        $componentRows = @(Get-CimInstance @cimParams -ClassName 'SMS_ComponentSummarizer' -Filter ("TallyInterval = '{0}' AND Status <> 0" -f $script:VsComponentTallyInterval))
    } catch {
        Write-VsLog -Level WARN -Message ('Site-Health: Rollen-/Komponentenstatus fuer Site {0} nicht lesbar ({1}): {2}' -f $SiteCode, (Get-VsProviderFaultCategory -ErrorRecord $_), (Get-VsErrorDetail -ErrorRecord $_))
        return $null
    }
    $roles = ConvertTo-VsSitePartList -Rows $roleRows -NameProperty 'Role' -InstanceProperty 'SiteSystem' -SiteCode $SiteCode
    $components = ConvertTo-VsSitePartList -Rows $componentRows -NameProperty 'ComponentName' -InstanceProperty 'MachineName' -SiteCode $SiteCode
    return [ordered]@{
        roles      = @($roles.Entries)
        components = @($components.Entries)
        omitted    = [int]($roles.Omitted + $components.Omitted)
    }
}

# Haelt den Body mit site_parts unter VIRTUSPHERE_CLIENT_EVENT_MAX_BODY_BYTES:
# PowerShell 5.1 serialisiert eingerueckt, 48 lange Namen koennten die Grenze
# reissen. Entfernt dann je Schritt den letzten Eintrag der laengeren Liste
# (dort stehen Warnungen und kleine Zaehler) und zaehlt ihn in omitted.
function Limit-VsSitePartsToBody {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Body)
    $parts = $Body['site_parts']
    if ($null -eq $parts) { return }
    while ((Get-VsRunReportBodyBytes -Body $Body -Detail $null) -gt $script:VsClientEventBodyMaxBytes) {
        $kind = if (@($parts['components']).Count -ge @($parts['roles']).Count) { 'components' } else { 'roles' }
        $list = @($parts[$kind])
        if ($list.Count -eq 0) { $Body.Remove('site_parts'); return }
        $parts['omitted'] = [int]$parts['omitted'] + [int]$list[$list.Count - 1].count
        $parts[$kind] = @($list | Select-Object -First ($list.Count - 1))
    }
}

# ---------------------------------------------------------------------------
# MAC-Normalisierung (kanonisch: Grossbuchstaben, Doppelpunkte)
#
# Diese Funktion existiert dreimal: hier, in clients\VirtuSphere-Client-Common.ps1
# und als virtusphere_normalize_mac() in PHP. Die drei laufen auf verschiedenen
# Maschinen (MECM-Server, Client, WebApp) und koennen sich keine Datei teilen. Sie
# duerfen aber nicht auseinanderlaufen: das Portal schreibt die MAC, MECM sucht sie
# per exaktem Match: eine abweichende Schreibweise macht eine VM fuer MECM
# unauffindbar, ohne jede Fehlermeldung (TESTPLAN-Befund 2.2).
#
# Gemeinsame Wahrheit ist Docker\WebAPI\tests\fixtures\mac-vectors.json; PHPUnit
# und Pester pruefen beide Seiten dagegen. Wer diese Funktion aendert, aendert
# alle drei oder bricht den Build.
# ---------------------------------------------------------------------------
function ConvertTo-VsNormalizedMac {
    param([string]$Mac)
    if ([string]::IsNullOrWhiteSpace($Mac)) { return $null }
    $hex = ($Mac -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
    if ($hex.Length -ne 12) { return $null }
    return ($hex -split '(?<=\G..)(?=.)') -join ':'
}

# Zerlegt eine MAC-Angabe eines MECM-Datensatzes in einzelne, normalisierte MACs.
# Die einzige Stelle dafuer: Index und Identitaetspruefung lesen MECM-MACs nur
# hierueber.
#
# Dieselbe Eigenschaft kommt in zwei Formen: SMS_R_System.MACAddresses liefert
# eine Liste, `Get-CMDevice -Fast` dagegen MACAddress als EINEN Text
# ("00:50:56:AA:BB:21, 00:50:56:AA:BB:22"). Der Text als Ganzes hat 24
# Hexzeichen und faellt in ConvertTo-VsNormalizedMac durch; ein Geraet mit zwei
# NICs war damit unter keiner MAC auffindbar und blockierte als mac_conflict
# bzw. resource_mac_conflict (MC-MAC1, 04.11.2026).
#
# Getrennt wird an Komma, Semikolon und Leerraum; jedes Teil geht einzeln durch
# die strenge ConvertTo-VsNormalizedMac, ein unbrauchbares Teil faellt weg. Eine
# MAC, die der Datensatz doppelt nennt, zaehlt einmal: sonst laege er zweimal
# unter derselben MAC im Index und waere mit sich selbst mehrdeutig.
# Rueckgabe ohne `,`-Verpackung; jeder Aufrufer klammert in `@(...)`.
function ConvertTo-VsNormalizedMacList {
    param($Value)
    $macs = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($Value)) {
        if ($null -eq $item) { continue }
        foreach ($part in ([string]$item -split '[,;\s]+')) {
            $mac = ConvertTo-VsNormalizedMac $part
            if ($mac -and -not $macs.Contains($mac)) { $macs.Add($mac) }
        }
    }
    return $macs.ToArray()
}

# ---------------------------------------------------------------------------
# Paket-Konfiguration (config.json der Paketordner)
# ---------------------------------------------------------------------------
# Liegt hier und nicht im Autoimporter, weil der Autoimporter eine Endlosschleife
# ist: was in ihm steht, kann kein Test aufrufen, ohne sie zu starten.
#
# Liefert $null bei Pflichtfeldfehlern (Aufrufer ueberspringt den Ordner).
function Read-VsPackageConfig {
    param([Parameter(Mandatory)][string]$Folder)

    # -LiteralPath (AUT1, F-7): ein Ordnername mit [ oder ] war fuer -Path ein
    # Wildcard, config.json galt als "nicht gefunden", ohne Logzeile.
    $configPath = Join-Path $Folder 'config.json'
    $context = Split-Path $Folder -Leaf
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        Write-VsLog -Level WARN -Context $context -Message 'config.json fehlt im Paketordner - uebersprungen. Ein Hilfsordner gehoert nicht unter files; ein leerer Ordner wird ohne offenen Punkt uebergangen.'
        return $null
    }

    try {
        # Ohne -Encoding liest Windows PowerShell 5.1 eine BOM-lose UTF-8-Datei als
        # ANSI: aus einem Umlaut werden zwei Zeichen (Mojibake), und der Fehler landet
        # in DeployTo und ProjectName. -Encoding UTF8 liest auch eine Datei mit BOM
        # korrekt (das BOM wird entfernt).
        $cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Write-VsLog -Level WARN -Context $context -Message 'config.json ist kein gueltiges JSON - uebersprungen.'
        return $null
    }
    if (-not $cfg) {
        Write-VsLog -Level WARN -Context $context -Message 'config.json ist leer - uebersprungen.'
        return $null
    }
    if ($cfg.ProjectName -isnot [string] -or $cfg.version -isnot [string] -or
        [string]::IsNullOrWhiteSpace($cfg.ProjectName) -or [string]::IsNullOrWhiteSpace($cfg.version)) {
        Write-VsLog -Level WARN -Context $context -Message 'ProjectName und version muessen nichtleere JSON-Zeichenketten sein; keine Zahl, Liste oder Objekt. Paket uebersprungen.'
        return $null
    }
    if ($cfg.ProjectName -cne $cfg.ProjectName.Trim() -or $cfg.version -cne $cfg.version.Trim() -or
        $cfg.ProjectName -match '[\r\n*?\[\]]' -or $cfg.version -match '[\s*?\[\]]') {
        Write-VsLog -Level WARN -Context $context -Message 'ProjectName/version enthalten Rand-Leerraum, Steuerzeichen oder Wildcards; version darf keinen Leerraum enthalten. Werte werden nicht automatisch umbenannt.'
        return $null
    }
    # DeployTo nach derselben Regel wie ProjectName/version (AR1, F-3). Frueher
    # wurde der Wert ungeprueft per [string] zum Collection-Namen: eine Liste wurde
    # zu "a b", eine Zahl zu "5", ein Randleerzeichen oder ein Wildcard traf in
    # MECM eine andere oder keine Collection. Fehlt das Feld, ist es null oder
    # leer, gibt es kein Zusatz-Deployment. Ob die Collection existiert, prueft
    # erst der Autoimporter gegen MECM.
    if ($cfg.PSObject.Properties['DeployTo'] -and $null -ne $cfg.DeployTo) {
        if ($cfg.DeployTo -isnot [string]) {
            Write-VsLog -Level WARN -Context $context -Message 'DeployTo muss eine JSON-Zeichenkette mit genau einem Collection-Namen sein (leer = kein Zusatz-Deployment); keine Zahl, Liste oder Objekt. Paket uebersprungen.'
            return $null
        }
        if ($cfg.DeployTo -ne '' -and ($cfg.DeployTo -cne $cfg.DeployTo.Trim() -or $cfg.DeployTo -match '[\x00-\x1F\x7F*?\[\]]')) {
            Write-VsLog -Level WARN -Context $context -Message 'DeployTo enthaelt Rand-Leerraum, Steuerzeichen oder Wildcards (* ? [ ]); erwartet wird der exakte Name einer Collection. Wert wird nicht automatisch korrigiert. Paket uebersprungen.'
            return $null
        }
    }
    # Der Katalog trennt "Name-Version" am LETZTEN Bindestrich (lib/repo/catalog.php).
    # Eine version mit Bindestrich (z.B. "1.0-beta") wuerde die Basisnamen-Gruppierung
    # fuer Retire/Relink verschieben, daher hier hart ablehnen.
    if ([string]$cfg.version -match '-') {
        Write-VsLog -Level WARN -Context $context -Message ('version "{0}" enthaelt einen Bindestrich. Bindestriche sind nur in ProjectName erlaubt; version z.B. "0.2". Eine neue Version ergibt einen neuen Anwendungsnamen. Paket uebersprungen.' -f $cfg.version)
        return $null
    }
    # ErrorAction hat dieselbe Regel wie der Paketwrapper (Package_Vorlage\install.ps1):
    # Stop oder Continue. Fehlt es oder ist es ungueltig, bricht der Wrapper auf
    # jedem Client mit Exit 1 ab. Dieses Paket wird deshalb nicht importiert und
    # verteilt, sondern bleibt als offener Punkt stehen (PS-10, AV-F25).
    if ([string]$cfg.ErrorAction -notin $script:VsPackageErrorActions) {
        Write-VsLog -Level WARN -Context $context -Message ('ErrorAction fehlt oder ist nicht Stop/Continue (Wert: "{0}"). Der Paketwrapper bricht sonst auf jedem Client ab. Paket uebersprungen.' -f [string]$cfg.ErrorAction)
        return $null
    }
    # InstallationBehaviorType: zwei getrennte Entscheidungen.
    #
    # Ein FEHLENDES Feld ist harmlos. Die Blaupause in der README nennt
    # InstallForSystem, das ist der Normalfall, und ein Bestandspaket ohne das
    # Feld darf nicht verschwinden. Es wird deshalb im eingelesenen Objekt
    # kanonisch gesetzt (die config.json bleibt unveraendert), damit der
    # Autoimporter nur noch einen bekannten Wert
    # sieht; die Vorlage kommt fuer denselben Ordner zum selben Zweig.
    #
    # Ein UNBEKANNTER Wert ist laut. "InstalForSystem" ist keine
    # Meinungsaeusserung, sondern ein Tippfehler, und config.json wird von Hand
    # gepflegt. Ohne diese Pruefung legte MECM die Detection auf HKLM, waehrend
    # das Installationsskript nach HKCU schrieb: die App galt nie als
    # installiert und wurde bei jedem Re-Evaluierungszyklus erneut versucht,
    # ohne dass die Ursache irgendwo stand.
    #
    # -eq vergleicht case-insensitiv, 'installforsystem' wird also akzeptiert
    # und hier auf die kanonische Schreibweise gebracht.
    $behavior = [string]$cfg.InstallationBehaviorType
    if ([string]::IsNullOrWhiteSpace($behavior)) {
        $behavior = $script:VsInstallationBehaviorTypes[0]
    } else {
        $canonical = @($script:VsInstallationBehaviorTypes | Where-Object { $_ -eq $behavior })
        if ($canonical.Count -eq 0) {
            Write-VsLog -Level WARN -Context $context -Message ('InstallationBehaviorType "{0}" ist unbekannt (erlaubt: {1}) - uebersprungen.' -f $behavior, ($script:VsInstallationBehaviorTypes -join ', '))
            return $null
        }
        $behavior = $canonical[0]
    }
    $cfg | Add-Member -NotePropertyName 'InstallationBehaviorType' -NotePropertyValue $behavior -Force

    # Ein Bindestrich im ProjectName ist erlaubt (Firefox-ESR), er landet links
    # vom letzten Bindestrich und damit im Basisnamen.
    $cfg | Add-Member -NotePropertyName 'FolderName' -NotePropertyValue $context -Force
    return $cfg
}

# Muster fuer die Alt-Versions-Bereinigung: EXAKT 'Name-<version ohne Bindestrich>'.
#
# Der Regex ist der Fix eines echten Datenverlust-Bugs: frueher wurde mit dem
# Wildcard 'Name*' geloescht, so dass ein Firefox-Update auch 'Firefox-ESR-115'
# mitnahm. Der Anker und das [^-]+ sind die ganze Verteidigung, deshalb hat das
# Muster eine eigene Funktion und einen eigenen Test.
function Get-VsSupersededNamePattern {
    param([Parameter(Mandatory)][string]$AppName)
    return ('^{0}-[^-]+$' -f [Regex]::Escape($AppName))
}

# A14b deliberately uses a narrower version language than the portal catalog.
# The portal has to display imported legacy/free-form versions and therefore
# uses PHP version_compare().  Automatic MECM deletion needs a total,
# reviewable order without PHP/PowerShell drift, so it accepts canonical
# unsigned dotted decimals only.  Anything else remains visible and blocks the
# cleanup plan instead of being guessed into an order.
$script:VsManagedPackageApplicationMarker = 'VirtuSphere managed package application contract v1'
$script:VsManagedPackageCollectionMarker = 'VirtuSphere managed package collection contract v1'

function ConvertTo-VsPackageVersionParts {
    param([Parameter(Mandatory)][string]$Version)
    if ($Version -cnotmatch '^(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*))*$') { return $null }
    return @($Version.Split('.') | ForEach-Object { [string]$_ })
}

function Compare-VsPackageVersion {
    param(
        [Parameter(Mandatory)][string]$Left,
        [Parameter(Mandatory)][string]$Right
    )
    $leftRaw = ConvertTo-VsPackageVersionParts -Version $Left
    $rightRaw = ConvertTo-VsPackageVersionParts -Version $Right
    if ($null -eq $leftRaw -or $null -eq $rightRaw) {
        throw "Nicht interpretierbare Paketversion: '$Left' / '$Right'."
    }
    $leftParts = @($leftRaw)
    $rightParts = @($rightRaw)
    $count = [Math]::Max($leftParts.Count, $rightParts.Count)
    for ($i = 0; $i -lt $count; $i++) {
        $l = if ($i -lt $leftParts.Count) { $leftParts[$i] } else { '0' }
        $r = if ($i -lt $rightParts.Count) { $rightParts[$i] } else { '0' }
        if ($l.Length -lt $r.Length) { return -1 }
        if ($l.Length -gt $r.Length) { return 1 }
        $cmp = [string]::CompareOrdinal($l, $r)
        if ($cmp -lt 0) { return -1 }
        if ($cmp -gt 0) { return 1 }
    }
    return 0
}

# --- Versionsmodell (AV-R01 bis AV-R03, Nutzer 28.11.2026) -------------------
#
# Eine Versionsnummer bezeichnet genau einen Inhalt. Eine neue Application
# entsteht nur fuer eine version aus Zahlen und Punkten (AV-R03), die numerisch
# echt hoeher ist als die hoechste in MECM vorhandene Application desselben
# Produkts (AV-R02; 1.0 und 1.0.0 sind gleich). Vorhanden heisst: ein Name
# '<Produkt>-<Rest>' mit dem Rest ohne Bindestrich (Katalogregel am letzten
# Bindestrich, also zaehlt 'Firefox-ESR-115' nicht zu 'Firefox') und mit
# kanonischer Version; MECM vergleicht Namen ohne Gross-/Kleinschreibung.
# Nicht kanonische Altnamen zaehlen nicht mit.
function Get-VsHighestPackageVersion {
    param(
        [Parameter(Mandatory)][string]$ProductName,
        [AllowEmptyCollection()][string[]]$Names = @()
    )
    $prefix = $ProductName + '-'
    $highest = ''
    foreach ($name in @($Names)) {
        $text = [string]$name
        if (-not $text.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $rest = $text.Substring($prefix.Length)
        if ($rest -eq '' -or $rest.Contains('-') -or $null -eq (ConvertTo-VsPackageVersionParts -Version $rest)) { continue }
        if ($highest -eq '' -or (Compare-VsPackageVersion -Left $rest -Right $highest) -gt 0) { $highest = $rest }
    }
    return $highest
}

# create | not_higher | invalid fuer eine version, deren Application es noch nicht gibt.
function Get-VsNewVersionDecision {
    param(
        [Parameter(Mandatory)][string]$Version,
        [AllowEmptyString()][string]$HighestVersion = ''
    )
    if ($null -eq (ConvertTo-VsPackageVersionParts -Version $Version)) { return 'invalid' }
    if ($HighestVersion -ne '' -and (Compare-VsPackageVersion -Left $Version -Right $HighestVersion) -le 0) { return 'not_higher' }
    return 'create'
}

# Doppelte Quellordner (AUT1, F-8, AV-F23): zwei Ordner mit demselben
# '<ProjectName>-<version>' ohne Gross-/Kleinschreibung, oder ProjectNames, die
# sich nur in der Schreibweise unterscheiden (MECM vergleicht Namen ohne
# Gross-/Kleinschreibung, die Bereinigung gruppiert ordinal). Liefert je
# betroffenem Ordner die uebrigen Ordner der Gruppe. Keiner der Ordner wird
# bearbeitet: Welcher Inhalt gemeint ist, entscheidet der Bediener.
function Get-VsPackageSourceDuplicates {
    param([Parameter(Mandatory)][AllowEmptyCollection()]$Packages)
    $result = New-Object 'System.Collections.Generic.Dictionary[string,string[]]' ([StringComparer]::Ordinal)
    $byName = New-Object 'System.Collections.Generic.Dictionary[string,System.Collections.Generic.List[object]]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($package in @($Packages)) {
        $product = [string]$package.ProjectName
        if (-not $byName.ContainsKey($product)) { $byName[$product] = New-Object 'System.Collections.Generic.List[object]' }
        $byName[$product].Add($package)
    }
    foreach ($product in @($byName.Keys)) {
        $items = $byName[$product].ToArray()
        $spellings = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach ($item in $items) { [void]$spellings.Add([string]$item.ProjectName) }
        $groups = New-Object 'System.Collections.Generic.List[object[]]'
        if ($spellings.Count -gt 1) {
            $groups.Add([object[]]$items)
        } else {
            $byVersion = New-Object 'System.Collections.Generic.Dictionary[string,System.Collections.Generic.List[object]]' ([StringComparer]::OrdinalIgnoreCase)
            foreach ($item in $items) {
                $key = [string]$item.version
                if (-not $byVersion.ContainsKey($key)) { $byVersion[$key] = New-Object 'System.Collections.Generic.List[object]' }
                $byVersion[$key].Add($item)
            }
            foreach ($key in @($byVersion.Keys)) { if ($byVersion[$key].Count -gt 1) { $groups.Add($byVersion[$key].ToArray()) } }
        }
        foreach ($group in $groups) {
            $folders = [string[]]@($group | ForEach-Object { [string]$_.FolderName })
            if ($folders.Count -lt 2) { continue }
            foreach ($folder in $folders) { $result[$folder] = [string[]]@($folders | Where-Object { $_ -cne $folder }) }
        }
    }
    return , $result
}

function Get-VsPackageSourceSelections {
    param([Parameter(Mandatory)]$Packages)
    $groups = New-Object 'System.Collections.Generic.Dictionary[string,System.Collections.Generic.List[object]]' ([StringComparer]::Ordinal)
    foreach ($package in @($Packages)) {
        $product = [string]$package.ProjectName
        if (-not $groups.ContainsKey($product)) { $groups[$product] = New-Object 'System.Collections.Generic.List[object]' }
        $groups[$product].Add($package)
    }
    $result = New-Object System.Collections.Generic.List[object]
    foreach ($product in @($groups.Keys | Sort-Object)) {
        # Der Dictionarywert ist eine List[object]. @($list) trifft in Windows
        # PowerShell 5.1 den fehlerhaften PSEnumerableBinder.
        $items = $groups[$product].ToArray()
        $versions = @($items | ForEach-Object { [string]$_.version })
        $unsupported = @($versions | Where-Object { $null -eq (ConvertTo-VsPackageVersionParts -Version $_) })
        # Numeric equivalents (1, 1.0) must not pick a target by directory order.
        $duplicates = @($versions | Group-Object {
            if ($null -ne (ConvertTo-VsPackageVersionParts -Version $_)) { $_ -replace '(\.0)+$', '' } else { $_ }
        } | Where-Object Count -gt 1 | ForEach-Object Name)
        if ($unsupported.Count -gt 0 -or $duplicates.Count -gt 0) {
            $result.Add([pscustomobject]@{
                ProductName = $product; State = 'blocked'; TargetVersion = ''; TargetName = ''
                SourceVersions = $versions; Blockers = @(
                    @($unsupported | ForEach-Object { "unsupported_version:$($_)" }) +
                    @($duplicates | ForEach-Object { "duplicate_version:$($_)" })
                )
            })
            continue
        }
        $target = $versions[0]
        foreach ($candidate in $versions) {
            if ((Compare-VsPackageVersion -Left $candidate -Right $target) -gt 0) { $target = $candidate }
        }
        $result.Add([pscustomobject]@{
            ProductName = $product; State = 'ready'; TargetVersion = $target
            TargetName = ('{0}-{1}' -f $product, $target); SourceVersions = $versions; Blockers = @()
        })
    }
    return $result.ToArray()
}

# Retained objects are not automatically obsolete. Only a numeric version that
# is strictly below the proven numeric source ceiling is an old-object finding.
# Equal, newer and non-numeric inventory stays unclassified; a blocked selection
# with any non-numeric source has no comparable ceiling at all.
function Get-VsPackageRetainedNames {
    param([string]$ProductName, [array]$SourceVersions, [array]$Selections, [AllowEmptyCollection()][array]$Names)
    $selection = if ($Selections.Count -eq 1) { $Selections[0] } else { $null }
    $sources = if ($selection) { @($selection.SourceVersions) } else { @($SourceVersions) }
    $comparisonTarget = $null
    if ($selection -and $selection.State -eq 'ready') {
        $comparisonTarget = [string]$selection.TargetVersion
    } elseif ($selection -and $sources.Count -gt 0 -and
        @($sources | Where-Object { $null -eq (ConvertTo-VsPackageVersionParts -Version $_) }).Count -eq 0) {
        $comparisonTarget = [string]$sources[0]
        foreach ($source in @($sources | Select-Object -Skip 1)) {
            if ((Compare-VsPackageVersion -Left $source -Right $comparisonTarget) -gt 0) { $comparisonTarget = [string]$source }
        }
    }
    $prefix = $ProductName + '-'
    foreach ($name in @($Names | Sort-Object -Unique)) {
        if (-not ([string]$name).StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
        $version = ([string]$name).Substring($prefix.Length)
        if ($sources -ccontains $version) { continue }
        if ($null -eq $comparisonTarget -or $null -eq (ConvertTo-VsPackageVersionParts -Version $version)) { continue }
        if ((Compare-VsPackageVersion -Left $version -Right $comparisonTarget) -lt 0) { $name }
    }
}

# Blocker code of one application reference found by the reference scan (AV4,
# ADR-0034 Amendment 13). A supersedence relation in either direction and the
# membership in an application group block like every other reference, with
# their own code for the log line; a group scan that could not be read
# completely blocks as well. A reference without a known reason stays
# application_referenced, so an unknown reason never unblocks.
function Get-VsPackageRetirementReferenceBlocker {
    param([Parameter(Mandatory)]$Reference)
    $reason = if ($Reference.PSObject.Properties['Reason']) { [string]$Reference.Reason } else { '' }
    switch -CaseSensitive ($reason) {
        'supersedence' { return 'application_supersedence_present' }
        'application_group' { return 'application_group_member' }
        'application_group_scan_unknown' { return 'application_group_scan_unknown' }
        default { return 'application_referenced' }
    }
}

function Get-VsPackageRetirementPlan {
    param(
        [Parameter(Mandatory)]$Selection,
        [Parameter(Mandatory)]$Applications,
        [Parameter(Mandatory)]$Collections,
        [AllowEmptyCollection()][array]$Deployments = @(),
        [Parameter(Mandatory)]$Replacement,
        [Parameter(Mandatory)]$References,
        [Parameter(Mandatory)][bool]$ReferenceScanComplete
    )
    $blockers = New-Object System.Collections.Generic.List[string]
    $items = New-Object System.Collections.Generic.List[object]
    if ([string]$Selection.State -ne 'ready') {
        foreach ($reason in @($Selection.Blockers)) { $blockers.Add([string]$reason) }
    }
    if (-not $ReferenceScanComplete) { $blockers.Add('reference_scan_incomplete') }
    # Retirement readiness follows the same boundary as deployment readiness
    # (AV2, ADR-0034 Amendment 7): a content request MECM accepted for the
    # current application identity and manifest is enough. DP success, DP
    # target sets and copy evidence are MECM's business and never veto the
    # removeOldVersion plan. MECM must show that a distribution exists at all
    # (failed, in_progress or succeeded), so an unaccepted intent or a not yet
    # started distribution never retires the previous usable generation.
    $replacementContentState = [string]$Replacement.ContentState
    $replacementDistributionState = [string]$Replacement.DistributionState
    if ([string]$Replacement.Name -cne [string]$Selection.TargetName -or
        -not [bool]$Replacement.Owned -or [int]$Replacement.DeploymentTypeCount -ne 1 -or
        -not [bool]$Replacement.RequestConfirmed -or
        $replacementContentState -cne 'requested' -or
        $replacementDistributionState -notin @('failed', 'in_progress', 'succeeded') -or
        -not [bool]$Replacement.DeploymentReady) {
        $blockers.Add('replacement_not_ready')
    }
    $sourceVersions = @($Selection.SourceVersions)
    $prefix = ([string]$Selection.ProductName) + '-'
    # A name belongs to this product only if the rest after '<ProductName>-'
    # has no hyphen (catalog rule: name and version split at the LAST hyphen,
    # a version never contains one). 'Firefox-ESR-115' is product
    # 'Firefox-ESR', version '115': it is neither a candidate nor a blocker
    # of 'Firefox' (AV3). Such a rest never passed the version check below,
    # so this only drops its candidate_version_unsupported blocker; the
    # removal list stays the same. A rest without a hyphen that is not a
    # version still blocks.
    foreach ($application in @($Applications)) {
        $name = [string]$application.LocalizedDisplayName
        if ([string]::IsNullOrWhiteSpace($name)) { $name = [string]$application.Name }
        if (-not $name.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
        $version = $name.Substring($prefix.Length)
        if ($version.Contains('-')) { continue }
        if ($null -eq (ConvertTo-VsPackageVersionParts -Version $version)) {
            $blockers.Add(('candidate_version_unsupported:{0}' -f $name)); continue
        }
        if ($sourceVersions -ccontains $version -or (Compare-VsPackageVersion -Left $version -Right ([string]$Selection.TargetVersion)) -ge 0) { continue }
        $id = [string]$application.CI_ID
        if ([string]::IsNullOrWhiteSpace($id) -or [string]$application.LocalizedDescription -cne $script:VsManagedPackageApplicationMarker) {
            $blockers.Add(('application_not_owned:{0}' -f $name)); continue
        }
        $applicationReferences = @($References | Where-Object { [string]$_.TargetType -ceq 'application' -and [string]$_.TargetId -ceq $id })
        if ($applicationReferences.Count -gt 0) {
            foreach ($code in @($applicationReferences | ForEach-Object { Get-VsPackageRetirementReferenceBlocker -Reference $_ } | Sort-Object -Unique)) {
                $blockers.Add(('{0}:{1}' -f $code, $name))
            }
            continue
        }
        $items.Add([pscustomobject]@{ Kind = 'application'; Id = $id; Name = $name; Version = $version })
    }
    foreach ($collection in @($Collections)) {
        $name = [string]$collection.Name
        if (-not $name.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
        $version = $name.Substring($prefix.Length)
        if ($version.Contains('-')) { continue }
        if ($null -eq (ConvertTo-VsPackageVersionParts -Version $version)) {
            $blockers.Add(('candidate_version_unsupported:{0}' -f $name)); continue
        }
        if ($sourceVersions -ccontains $version -or (Compare-VsPackageVersion -Left $version -Right ([string]$Selection.TargetVersion)) -ge 0) { continue }
        $id = [string]$collection.CollectionID
        if ([string]::IsNullOrWhiteSpace($id) -or [string]$collection.Comment -cne $script:VsManagedPackageCollectionMarker) {
            $blockers.Add(('collection_not_owned:{0}' -f $name)); continue
        }
        if (@($References | Where-Object { [string]$_.TargetType -ceq 'collection' -and [string]$_.TargetId -ceq $id }).Count -gt 0) {
            $blockers.Add(('collection_referenced:{0}' -f $name)); continue
        }
        $items.Add([pscustomobject]@{ Kind = 'collection'; Id = $id; Name = $name; Version = $version })
    }
    # Deployments are explicit plan units and must disappear before their
    # application. Collections follow last, after all assignments are gone.
    foreach ($deployment in @($Deployments)) {
        $name = [string]$deployment.ApplicationName
        $id = [string]$deployment.DeploymentId
        if ([string]::IsNullOrWhiteSpace($name) -or [string]::IsNullOrWhiteSpace($id)) {
            $blockers.Add('deployment_identity_unknown'); continue
        }
        $version = if ($name.StartsWith($prefix, [StringComparison]::Ordinal)) { $name.Substring($prefix.Length) } else { '' }
        if ([string]::IsNullOrWhiteSpace($version) -or $null -eq (ConvertTo-VsPackageVersionParts -Version $version) -or
            $sourceVersions -ccontains $version -or
            (Compare-VsPackageVersion -Left $version -Right ([string]$Selection.TargetVersion)) -ge 0) { continue }
        $items.Add([pscustomobject]@{
            Kind = 'deployment'; Id = $id; Name = $name; Version = $version
            CollectionName = [string]$deployment.CollectionName
        })
    }
    $kindOrder = @{ deployment = 0; application = 1; collection = 2 }
    $orderedItems = @($items | Sort-Object @{ Expression = { $kindOrder[[string]$_.Kind] } }, Name, Id)
    $orderedBlockers = @($blockers | Sort-Object -Unique)
    $state = if ($orderedBlockers.Count -eq 0) { 'ready' } else { 'blocked' }
    $canonical = [ordered]@{ Schema = 3; ProductName = [string]$Selection.ProductName; TargetName = [string]$Selection.TargetName; State = $state; Items = $orderedItems; Blockers = $orderedBlockers }
    $json = ConvertTo-Json -InputObject $canonical -Depth 6 -Compress
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($json))).Replace('-', '').ToLowerInvariant()) } finally { $sha.Dispose() }
    return [pscustomobject]@{ Schema = 3; ProductName = $canonical.ProductName; TargetName = $canonical.TargetName; State = $state; Items = $orderedItems; Blockers = $orderedBlockers; PlanHash = $hash }
}

function Invoke-VsPackageRetirementPlan {
    param(
        [Parameter(Mandatory)]$ApprovedPlan,
        [Parameter(Mandatory)]$CurrentPlan,
        [scriptblock]$RemoveDeployment,
        [Parameter(Mandatory)][scriptblock]$RemoveApplication,
        [Parameter(Mandatory)][scriptblock]$RemoveCollection
    )
    if ([int]$ApprovedPlan.Schema -ne 3 -or [int]$CurrentPlan.Schema -ne 3 -or
        [string]$ApprovedPlan.State -cne 'ready' -or [string]$CurrentPlan.State -cne 'ready' -or
        [string]$ApprovedPlan.PlanHash -cne [string]$CurrentPlan.PlanHash) {
        throw 'Bereinigungsplan ist blockiert oder veraltet; es wurde nichts entfernt.'
    }
    $results = New-Object System.Collections.Generic.List[object]
    $total = @($CurrentPlan.Items).Count
    $position = 0
    foreach ($item in @($CurrentPlan.Items)) {
        $position++
        Write-Host ("[{0}/{1}] RUN cleanup {2}:{3}" -f $position, $total, $item.Kind, $item.Id)
        try {
            if ([string]$item.Kind -ceq 'deployment') {
                if (-not $RemoveDeployment) { throw 'Deployment-Removehandler fehlt.' }
                & $RemoveDeployment $item
            }
            elseif ([string]$item.Kind -ceq 'application') { & $RemoveApplication $item }
            elseif ([string]$item.Kind -ceq 'collection') { & $RemoveCollection $item }
            else { throw ("Unbekannter Bereinigungstyp: {0}" -f $item.Kind) }
            $results.Add([pscustomobject]@{ Kind = $item.Kind; Id = $item.Id; Name = $item.Name; State = 'removed' })
            Write-Host ("[{0}/{1}] pass cleanup {2}:{3}" -f $position, $total, $item.Kind, $item.Id)
        } catch {
            $results.Add([pscustomobject]@{ Kind = $item.Kind; Id = $item.Id; Name = $item.Name; State = 'failed'; Error = $_.Exception.Message })
            Write-Host ("[{0}/{1}] fail cleanup {2}:{3}" -f $position, $total, $item.Kind, $item.Id)
            break
        }
    }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------
# MECM Site-Code + Site-Drive
# ---------------------------------------------------------------------------
function Get-VsSiteCode {
    param($Config)

    try {
        $ns = Get-CimInstance -Namespace 'root\SMS' -ClassName '__NAMESPACE' -ErrorAction Stop |
            Where-Object { $_.Name -like 'site_*' } | Select-Object -First 1
        if ($ns) { return ($ns.Name -replace '^site_', '') }
    } catch { Write-Debug $_ }

    try {
        $drive = Get-PSDrive -PSProvider CMSite -ErrorAction Stop | Select-Object -First 1
        if ($drive) { return $drive.Name }
    } catch { Write-Debug $_ }

    if ($Config -and -not [string]::IsNullOrWhiteSpace($Config.SiteCodeFallback)) {
        return $Config.SiteCodeFallback
    }

    return $null
}

# Importiert das ConfigurationManager-Modul und wechselt ins Site-Drive.
# Liefert den Site-Code oder $null (Aufrufer entscheidet ueber Retry/Abbruch).
function Initialize-VsCmSite {
    param($Config)

    $siteCode = Get-VsSiteCode -Config $Config
    if (-not $siteCode) {
        Write-VsLog -Level ERROR -Message 'Site-Code nicht ermittelbar (WMI, PSDrive, Registry).'
        return $null
    }

    try {
        if (-not (Get-Module ConfigurationManager)) {
            $modulePath = Join-Path (Split-Path $env:SMS_ADMIN_UI_PATH -Parent) 'ConfigurationManager.psd1'
            Import-Module $modulePath -ErrorAction Stop
        }
        Set-Location ("{0}:" -f $siteCode) -ErrorAction Stop
        return $siteCode
    } catch {
        Write-VsLog -Level ERROR -Message ("MECM-Initialisierung fehlgeschlagen: {0}" -f $_.Exception.Message)
        return $null
    }
}
