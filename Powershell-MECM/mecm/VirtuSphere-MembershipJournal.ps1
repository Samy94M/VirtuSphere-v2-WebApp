#Requires -Version 5.1

# Durable local outbox for MECM membership writes (ADR-0034 amendment 3).
# The file contains no secrets. Program Files is the default protected root;
# callers may supply a disposable root in tests.
$script:VsMembershipJournalSchema = 1
$script:VsMembershipJournalMaxEntries = 1000
$script:VsMembershipJournalMaxBytes = 1048576

function Get-VsMembershipJournalPath {
    param([string]$Root = $PSScriptRoot)
    return (Join-Path $Root 'membership-journal.json')
}

function Get-VsMembershipOperationId {
    param(
        [Parameter(Mandatory)][int]$VmId,
        [Parameter(Mandatory)][int]$RolloutRevision,
        [Parameter(Mandatory)][string]$ResourceId,
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][string]$Type,
        [Parameter(Mandatory)][string]$Change
    )
    $identity = '{0}|{1}|{2}|{3}|{4}|{5}' -f $VmId, $RolloutRevision, $ResourceId, $CollectionId, $Type, $Change
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($identity))).Replace('-', '').ToLowerInvariant())
    } finally {
        $sha.Dispose()
    }
}

# Journalrevision dieses Geraets (TS1-K7, Herkunft TS1-K6 Punkt 5). Anlegen,
# Replay und Klaerung rechnen mit genau dieser Zahl; vorher stand der
# Rueckfall nur beim Anlegen, Replay und Klaerung verglichen die rohe
# Revision, und ein Geraet ohne Revision haette seine eigenen Eintraege im
# naechsten Lauf als "andere Revision" gesehen.
# Rueckfall 1 fuer fehlende, leere oder nicht positive Werte: Das Journal
# nimmt nur Revisionen ab 1 an (Test-VsMembershipJournalEntry); eine 0 liesse
# den naechsten Lesevorgang das ganze Journal quarantinieren und jeden
# mutierenden Lauf sperren. 1 ist auch die Lesart des Portals fuer eine
# fehlende Revision (Vor-Cutover-Zweig, nur Revision 1 ohne Tombstone). Mit
# dem heutigen Portal greift der Zweig nicht: getDeviceList liefert nur Zeilen
# mit Revision ab 1 (Vorlagen sind gefiltert).
function Get-VsJournalRevision {
    param($RolloutRevision)
    $revision = 0
    if ($null -ne $RolloutRevision -and [int]::TryParse([string]$RolloutRevision, [ref]$revision) -and $revision -gt 0) {
        return $revision
    }
    return 1
}

# Eindeutiges 404 der VM (TS1-K7): Status 404 UND genau die Envelope, mit der
# mecm_updateid.php eine unbekannte VM ablehnt ({"error":"Unknown VM id"}).
# Nur dann ist die VM im Portal geloescht. Ein 404 mit anderem oder ohne Body
# (falscher Pfad, Proxy), 409, 5xx, Transportfehler und eine 2xx-Antwort ohne
# success sind nie eindeutig und entfernen nichts. Der Body kommt nur aus
# ErrorDetails (dort legt Invoke-RestMethod die Antwort ab); fehlt er, gilt
# die Antwort als unklar. Das Wort spiegelt mecm_updateid.php
# (reportMembership und updateDevice); ein Pester-Fall haelt beide gleich.
function Test-VsPortalUnknownVm {
    param($ErrorRecord)
    if ($null -eq $ErrorRecord -or $null -eq $ErrorRecord.Exception) { return $false }
    $statusCode = $null
    try {
        $response = $ErrorRecord.Exception.Response
        if ($response -and $response.StatusCode) { $statusCode = [int]$response.StatusCode }
    } catch { $statusCode = $null }
    if ($statusCode -ne 404) { return $false }
    $body = $null
    try {
        if ($ErrorRecord.ErrorDetails) { $body = [string]$ErrorRecord.ErrorDetails.Message }
    } catch { $body = $null }
    if ([string]::IsNullOrWhiteSpace($body)) { return $false }
    # Nur ein JSON-Objekt: PowerShell 7 loest ein Array mit einem Element in der
    # Pipeline auf, Windows PowerShell 5.1 nicht. Der Text entscheidet auf beiden.
    if (-not $body.TrimStart().StartsWith('{', [StringComparison]::Ordinal)) { return $false }
    try {
        $parsed = $body | ConvertFrom-Json -ErrorAction Stop
    } catch { return $false }
    if ($null -eq $parsed -or $parsed -is [string] -or $parsed -is [array]) { return $false }
    $names = @($parsed.PSObject.Properties | ForEach-Object { $_.Name })
    if ($names.Count -ne 1 -or $names[0] -cne 'error') { return $false }
    return [string]::Equals([string]$parsed.error, 'Unknown VM id', [StringComparison]::Ordinal)
}

function Test-VsMembershipJournalEntry {
    param($Entry)
    if ($null -eq $Entry) { return $false }
    if ([string]$Entry.operation_id -notmatch '^[0-9a-f]{64}$') { return $false }
    $vmId = 0; $revision = 0
    if (-not [int]::TryParse([string]$Entry.vm_id, [ref]$vmId) -or $vmId -le 0) { return $false }
    if (-not [int]::TryParse([string]$Entry.rollout_revision, [ref]$revision) -or $revision -le 0) { return $false }
    if ([string]::IsNullOrWhiteSpace([string]$Entry.resource_id)) { return $false }
    if ([string]::IsNullOrWhiteSpace([string]$Entry.collection_id)) { return $false }
    if ([string]::IsNullOrWhiteSpace([string]$Entry.collection_name)) { return $false }
    if ([string]$Entry.type -notin @('os', 'package', 'mission')) { return $false }
    if ([string]$Entry.change -notin @('added', 'removed')) { return $false }
    if ([string]$Entry.state -notin @('intent', 'remote_confirmed', 'uncertain')) { return $false }
    return $true
}

function Get-VsMembershipJournalQuarantines {
    param([Parameter(Mandatory)][string]$Path)
    $directory = Split-Path $Path -Parent
    if ([string]::IsNullOrWhiteSpace($directory)) { $directory = '.' }
    if (-not (Test-Path -LiteralPath $directory -ErrorAction Stop)) { return @() }

    $prefix = (Split-Path $Path -Leaf) + '.quarantine.'
    try {
        return @(Get-ChildItem -LiteralPath $directory -File -ErrorAction Stop | Where-Object {
            $_.Name.StartsWith($prefix, [StringComparison]::Ordinal) -and $_.Name.EndsWith('.json', [StringComparison]::Ordinal)
        })
    } catch {
        throw ('Membership-Journal-Quarantaene konnte nicht sicher gelesen werden; mutierender Lauf blockiert: {0}' -f $_.Exception.Message)
    }
}

function Read-VsMembershipJournal {
    param([string]$Path)
    $quarantines = @(Get-VsMembershipJournalQuarantines -Path $Path)
    if ($quarantines.Count -gt 0) {
        throw ('Membership-Journal besitzt {0} ungeklaerte Quarantaenedatei(en); vor einem mutierenden Lauf manuell pruefen und entfernen.' -f $quarantines.Count)
    }
    if (-not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]@{ schema = $script:VsMembershipJournalSchema; entries = @() }
    }
    try {
        $item = Get-Item -LiteralPath $Path -ErrorAction Stop
        if ($item.Length -gt $script:VsMembershipJournalMaxBytes) { throw 'Journal ueberschreitet das Bytelimit.' }
        # Windows PowerShell 5.1 decodes a BOM-less Get-Content read through
        # the active ANSI code page. The journal writer deliberately emits
        # BOM-less UTF-8, so the reader must select UTF-8 explicitly as well.
        # Decode bytes directly: StreamReader BOM auto-detection can replace a
        # strict supplied encoding with a replacement-fallback UTF-8 decoder.
        $utf8 = New-Object Text.UTF8Encoding($false, $true)
        $rawBytes = [IO.File]::ReadAllBytes($Path)
        $offset = if ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF) { 3 } else { 0 }
        $json = $utf8.GetString($rawBytes, $offset, $rawBytes.Length - $offset)
        $document = $json | ConvertFrom-Json -ErrorAction Stop
        if ([int]$document.schema -ne $script:VsMembershipJournalSchema) { throw 'Unbekannte Journalschemaversion.' }
        $entries = @($document.entries)
        if ($entries.Count -gt $script:VsMembershipJournalMaxEntries) { throw 'Journal ueberschreitet das Eintragslimit.' }
        foreach ($entry in $entries) {
            if (-not (Test-VsMembershipJournalEntry -Entry $entry)) { throw 'Journal enthaelt einen ungueltigen Eintrag.' }
        }
        return [pscustomobject]@{ schema = $script:VsMembershipJournalSchema; entries = $entries }
    } catch {
        $readError = $_.Exception.Message
        $quarantine = '{0}.quarantine.{1}.{2}.json' -f $Path, (Get-Date -Format 'yyyyMMddHHmmss'), ([guid]::NewGuid().ToString('N'))
        try {
            Move-Item -LiteralPath $Path -Destination $quarantine -ErrorAction Stop
        } catch {
            throw ('Membership-Journal ist unlesbar und konnte nicht sicher quarantiniert werden; mutierender Lauf blockiert: {0}; Quarantaenefehler: {1}' -f $readError, $_.Exception.Message)
        }
        throw ('Membership-Journal ist unlesbar und wurde quarantiniert; mutierender Lauf bleibt bis zur manuellen Klaerung blockiert: {0}' -f $readError)
    }
}

function Write-VsMembershipJournal {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyCollection()][array]$Entries
    )
    if ($Entries.Count -gt $script:VsMembershipJournalMaxEntries) { throw 'Membership-Journal ist voll.' }
    $document = [ordered]@{ schema = $script:VsMembershipJournalSchema; entries = @($Entries) }
    $json = $document | ConvertTo-Json -Depth 8 -Compress
    $utf8 = New-Object Text.UTF8Encoding($false, $true)
    $bytes = $utf8.GetBytes($json)
    if ($bytes.Length -gt $script:VsMembershipJournalMaxBytes) { throw 'Membership-Journal ueberschreitet das Bytelimit.' }
    $directory = Split-Path $Path -Parent
    if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force -ErrorAction Stop | Out-Null }
    $temp = Join-Path $directory ('.membership-journal-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temp, $json, $utf8)
        if (Test-Path -LiteralPath $Path) {
            $backup = Join-Path $directory ('.membership-journal-' + [guid]::NewGuid().ToString('N') + '.bak')
            try { [IO.File]::Replace($temp, $Path, $backup, $true) } finally {
                if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue }
            }
        } else {
            [IO.File]::Move($temp, $Path)
        }
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
}

function Enter-VsMembershipJournalInstance {
    param([string]$Path)
    $lockPath = $Path + '.lock'
    $directory = Split-Path $lockPath -Parent
    if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force -ErrorAction Stop | Out-Null }
    try {
        return [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch {
        # Jede Ausnahme von Open landet hier, nicht nur die Sperre einer zweiten
        # Instanz (TS1-K6, S2d-B-4). Die Meldung nennt deshalb die erkannte
        # Ursache und immer den Originaltext, damit fehlende Rechte nicht als
        # zweite Instanz erscheinen.
        throw ('Membership-Journal nicht sperrbar: {0} ({1}).' -f (Get-VsMembershipJournalLockFailureCause -Exception $_.Exception), $_.Exception.Message)
    }
}

# Ordnet eine Ausnahme von [IO.File]::Open der Sperrdatei einer Ursache zu.
# Nur eine Freigabe- oder Sperrverletzung ist eine zweite Instanz: unter
# Windows Win32 32/33 im HResult. Unter .NET auf Linux und macOS ist
# FileShare.None ein flock(LOCK_EX|LOCK_NB); scheitert er, traegt die
# IOException die rohe errno EWOULDBLOCK als HResult (Linux 11, macOS 35;
# CI-GH, Linux-Lauf der Tests). Zugriffsverweigerung ist ein Rechteproblem;
# alles andere (fehlender Ordner, Datentraeger) bleibt allgemein und traegt den
# Originaltext.
function Get-VsMembershipJournalLockFailureCause {
    param([Parameter(Mandatory)][Exception]$Exception)
    $inner = $Exception
    if ($inner -is [Management.Automation.MethodInvocationException] -and $null -ne $inner.InnerException) {
        $inner = $inner.InnerException
    }
    if ($inner -is [UnauthorizedAccessException]) { return 'kein Zugriff auf die Sperrdatei' }
    $sharingCodes = @(32, 33)
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        $sharingCodes = @(11)
        if ([Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::OSX)) { $sharingCodes = @(35) }
    }
    if ($inner.GetType() -eq [IO.IOException] -and $sharingCodes -contains ($inner.HResult -band 0xFFFF)) {
        return 'durch eine andere Device-Sync-Instanz gesperrt'
    }
    return 'Sperrdatei nicht zu oeffnen'
}

function New-VsMembershipJournalEntry {
    param(
        [Parameter(Mandatory)][int]$VmId,
        [Parameter(Mandatory)][int]$RolloutRevision,
        [Parameter(Mandatory)][string]$ResourceId,
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][string]$CollectionName,
        [Parameter(Mandatory)][ValidateSet('os','package','mission')][string]$Type,
        [Parameter(Mandatory)][ValidateSet('added','removed')][string]$Change,
        [ValidateSet('intent','remote_confirmed','uncertain')][string]$State = 'intent'
    )
    return [pscustomobject][ordered]@{
        operation_id = Get-VsMembershipOperationId -VmId $VmId -RolloutRevision $RolloutRevision -ResourceId $ResourceId -CollectionId $CollectionId -Type $Type -Change $Change
        vm_id = $VmId
        rollout_revision = $RolloutRevision
        resource_id = $ResourceId
        collection_id = $CollectionId
        collection_name = $CollectionName
        type = $Type
        change = $Change
        state = $State
        updated_at = (Get-Date).ToUniversalTime().ToString('o')
        reason = ''
    }
}

function Set-VsMembershipJournalEntry {
    param([string]$Path, [Parameter(Mandatory)]$Entry)
    $journal = Read-VsMembershipJournal -Path $Path
    $entries = @()
    $replaced = $false
    foreach ($current in @($journal.entries)) {
        if ([string]$current.operation_id -eq [string]$Entry.operation_id) {
            $entries += , $Entry; $replaced = $true
        } else { $entries += , $current }
    }
    if (-not $replaced) { $entries += , $Entry }
    Write-VsMembershipJournal -Path $Path -Entries $entries
}

function Set-VsMembershipJournalState {
    param(
        [string]$Path,
        [Parameter(Mandatory)][string]$OperationId,
        [Parameter(Mandatory)][ValidateSet('remote_confirmed','uncertain')][string]$State,
        [string]$Reason = ''
    )
    $journal = Read-VsMembershipJournal -Path $Path
    $found = $false
    foreach ($entry in @($journal.entries)) {
        if ([string]$entry.operation_id -eq $OperationId) {
            $entry.state = $State
            $entry.updated_at = (Get-Date).ToUniversalTime().ToString('o')
            $entry.reason = $Reason
            $found = $true
        }
    }
    if (-not $found) { throw 'Membership-Journaleintrag fehlt.' }
    Write-VsMembershipJournal -Path $Path -Entries @($journal.entries)
}

function Remove-VsMembershipJournalEntries {
    param(
        [string]$Path,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$OperationIds
    )
    $remove = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($operationId in @($OperationIds)) { [void]$remove.Add([string]$operationId) }
    $journal = Read-VsMembershipJournal -Path $Path
    $remaining = @($journal.entries | Where-Object { -not $remove.Contains([string]$_.operation_id) })
    Write-VsMembershipJournal -Path $Path -Entries $remaining
}

function Remove-VsMembershipJournalEntry {
    param([string]$Path, [Parameter(Mandatory)][string]$OperationId)
    Remove-VsMembershipJournalEntries -Path $Path -OperationIds @($OperationId)
}

function Get-VsMembershipJournalEntriesForVm {
    param([string]$Path, [Parameter(Mandatory)][int]$VmId)
    $journal = Read-VsMembershipJournal -Path $Path
    return @($journal.entries | Where-Object { [int]$_.vm_id -eq $VmId })
}
