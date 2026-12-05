#Requires -Version 5.1
# ============================================================================
# mecm_new-device-sync.ps1 - synchronisiert VMs aus der VirtuSphere-Datenbank
# nach MECM: importiert Geraete, weist OS-/Paket-/Mission-Collections zu und
# meldet die ResourceID zurueck.
# Laeuft als geplante Aufgabe "VirtuSphere MECM Devices Sync".
#
# Haertung/Optimierung gegenueber V2:
#  - Konfiguration aus Registry (keine harten IPs/Site-Codes)
#  - Leerlauf-Abkuerzung: bei 0 Devices werden die teuren MECM-Vollabfragen
#    uebersprungen (Normalfall alle 10s ist damit fast kostenlos)
#  - Collection-Cache je Scan statt Get-CMDeviceCollection pro Device/Paket
#  - Task-Sequence-Collections werden EINMAL pro Scan geprueft, nicht je Device
#  - MAC-Vergleich normalisiert (keine False-Positive-Konfliktwarnungen mehr)
#  - eingebettetes mission-Objekt aus getDeviceList statt N+1 getMissionName
#  - Ergebnisbericht (reportRun) je Scan; Site-Drive-Recovery nach wiederholten Fehlern
# ============================================================================

. "$PSScriptRoot\VirtuSphere-Common.ps1"
. "$PSScriptRoot\VirtuSphere-MembershipJournal.ps1"

$config = Get-VsConfig
if (-not $config) {
    # Auch ohne Registry-Konfiguration ins Dateilog schreiben (Default-LogRoot),
    # damit der Fehler bei einem SYSTEM-Task ohne Konsole sichtbar bleibt.
    Initialize-VsLog -Component 'device-sync'
    Write-VsLog -Level ERROR -Message 'Registry-Konfiguration fehlt (HKLM:\SOFTWARE\VirtuSphere\MECM). install-VirtuSphere-MECM.ps1 ausfuehren - warte auf Konfiguration.'
    # Selbstheilung statt exit 1: die 3 Taskplaner-Neustarts waeren nach
    # wenigen Minuten aufgebraucht, danach bliebe der Task bis zum Reboot tot.
    while (-not $config) {
        Start-Sleep -Seconds 60
        $config = Get-VsConfig
    }
    Write-VsLog -Message 'Registry-Konfiguration gefunden - starte.'
}
Initialize-VsLog -Component 'device-sync' -LogRoot $config.LogRoot
# TLS 1.2 und, bei Scheme=https mit hinterlegtem Fingerabdruck, das Pinning. Muss
# in JEDEM Aufgabenprozess passieren: der Installer setzte es nur in seinem.
Initialize-VsTls -Config $config
Write-VsLog -Message '=== Device-Sync gestartet ==='

$membershipJournalPath = Get-VsMembershipJournalPath -Root $PSScriptRoot
try {
    # Held for the complete process lifetime. The Task Scheduler setting is a
    # convenience; this OS lock is the actual two-instance safety boundary.
    $membershipJournalLock = Enter-VsMembershipJournalInstance -Path $membershipJournalPath
    if (-not $membershipJournalLock.CanRead) { throw 'Membership-Journalsperre ist nicht verwendbar.' }
    [void](Read-VsMembershipJournal -Path $membershipJournalPath)
} catch {
    Write-VsLog -Level ERROR -Message ("Membership-Journal nicht sicher verwendbar; Device-Sync beendet ohne MECM-Mutation: {0}" -f $_.Exception.Message)
    throw
}

# Skript-Version fuer den Run-Report (script_version, <=32 Zeichen).
# 2.2 (TS1-K8): sendet reportUnownedMemberships und klaert Eintraege geloeschter
# VMs ohne bestaetigtes Add aus der gelesenen MECM-Mitgliedschaft.
# 2.3 (AW4): Namenspruefung vor der Bereitstellung (getNameCheckList,
# reportNameCheck), hoechstens alle 15 Minuten oder bei geaenderter Liste.
$SCRIPT_VERSION = 'device-sync/2.3'
# Build und Dateisatz aus manifest.json des Installers an die Kennung haengen
# ("+<Commit>", "-abw" bei abweichender Datei); schreibt eine Logzeile.
$SCRIPT_VERSION = Resolve-VsReportedScriptVersion -BaseVersion $SCRIPT_VERSION -InstallDir $PSScriptRoot

$intervalSeconds = Resolve-VsInterval -Source 'device-sync' -Configured $config.DeviceSyncInterval
$siteCode = $null
$consecutiveErrors = 0
$loop = 0

# Legt eine Device Collection an (falls noetig) und verschiebt sie in den
# VirtuSphere-Ordner.
#
# Liefert Collection UND das Ergebnis des Verschiebens, weil der Fehlschlag den
# Aufrufer erreichen muss: er wurde vorher nur als WARN protokolliert, ohne
# Zaehler und ohne Ursache, also meldete der Lauf `ok`, waehrend die Collection
# im Wurzelordner liegen blieb. Ein Fehlerpfad ohne Zaehler erreicht den
# Run-Report nicht.
function New-VsDeviceCollection {
    param([string]$Name, [string]$FolderPath)
    # Get-CMDeviceCollection -Name wertet Wildcards aus (*, ?, [ ]), und Missions-
    # wie Task-Sequence-Namen duerfen solche Zeichen tragen: 'Lab*' traefe die
    # fremde Collection 'Lab1'. Deshalb zaehlt nur ein Treffer, dessen Name genau
    # der gesuchte ist (wie Get-VsDeployToState), und mehr als einer blockiert:
    # der Aufrufer meldet collection_missing, statt eine ID zu raten (K-02).
    $existing = @(Get-CMDeviceCollection -Name $Name -ErrorAction SilentlyContinue |
        Where-Object { $null -ne $_ -and [string]$_.Name -eq $Name })
    if ($existing.Count -gt 1) {
        throw ("{0} Device-Collections heissen '{1}'; keine Zuordnung, bis der Name in MECM eindeutig ist." -f $existing.Count, $Name)
    }
    # Eine bestehende Collection wird bewusst nicht angefasst: wo sie liegt, hat
    # dann jemand entschieden.
    if ($existing.Count -eq 1) { return [pscustomobject]@{ Collection = $existing[0]; FolderFailed = $false } }

    # Das Objekt, das New-CMDeviceCollection liefert, IST die angelegte
    # Collection. Ein Zuruecklesen ueber -Name faende bei einem Namen mit
    # Wildcard-Zeichen eine fremde oder gar keine. Nur wenn der Provider kein
    # Objekt mit CollectionID liefert, wird exakt gefiltert zurueckgelesen.
    $created = @(New-CMDeviceCollection -Name $Name -LimitingCollectionName 'All Systems' -Comment 'Autogeneriert by VirtuSphere' -ErrorAction Stop |
        Where-Object { $null -ne $_ -and $_.CollectionID }) | Select-Object -First 1
    Start-Sleep -Seconds 3
    if (-not $created) {
        $reread = @(Get-CMDeviceCollection -Name $Name -ErrorAction SilentlyContinue |
            Where-Object { $null -ne $_ -and [string]$_.Name -eq $Name })
        if ($reread.Count -gt 1) {
            throw ("{0} Device-Collections heissen nach dem Anlegen '{1}'; keine Zuordnung, bis der Name in MECM eindeutig ist." -f $reread.Count, $Name)
        }
        if ($reread.Count -eq 1) { $created = $reread[0] }
    }
    $folderFailed = $false
    if ($created -and $FolderPath) {
        try { $created | Move-CMObject -FolderPath $FolderPath -ErrorAction Stop | Out-Null } catch {
            Write-VsLog -Level WARN -Context $Name -Message ("Collection angelegt, aber Verschieben nach '{0}' fehlgeschlagen: {1}" -f $FolderPath, $_.Exception.Message)
            $folderFailed = $true
        }
    }
    return [pscustomobject]@{ Collection = $created; FolderFailed = $folderFailed }
}

# Decides what a stale-owned PLAN observation means after this run's actual
# adds. The plan deliberately keeps add(A) and stale_owned(A): one describes
# desired-versus-live, the other owned-versus-live. Only the apply boundary has
# the new exact CollectionID and knows whether the restoration really returned.
function Get-VsStaleOwnedDisposition {
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][string]$CollectionName,
        [array]$PlannedAdds = @(),
        [array]$AppliedAdds = @()
    )

    foreach ($applied in @($AppliedAdds)) {
        if ([string]::Equals([string]$applied.collection_id, $CollectionId, [StringComparison]::Ordinal)) {
            return 'restored_same_id'
        }
    }

    $isBeingRestored = $false
    foreach ($planned in @($PlannedAdds)) {
        if ([string]::Equals([string]$planned.name, $CollectionName, [StringComparison]::Ordinal)) {
            $isBeingRestored = $true
            break
        }
    }
    if (-not $isBeingRestored) { return 'withdraw' }

    foreach ($applied in @($AppliedAdds)) {
        if ([string]::Equals([string]$applied.collection_name, $CollectionName, [StringComparison]::Ordinal)) {
            return 'withdraw_replaced_id'
        }
    }
    return 'defer_until_restored'
}

# TS1-K5 (ADR-0034 Amendment 9): clears journal entries whose outcome was left
# open (intent after a crash, uncertain after a failed call or a 404/409 replay,
# another rollout revision or ResourceID) from the membership actually read.
# The decision table is Get-VsJournalClearance in Common. Clearing never claims
# ownership and never reports to the portal: the run's plan afterwards derives
# everything from portal and live state again. All cleared entries leave the
# journal in ONE replacement; the caller runs this in phase 'journal', because
# the membership reads cannot throw and the removal is the only write.
# Returns the entries for the replay (current confirmed ones and those still
# blocked), the cleared count and the causes of the entries still blocked.
function Clear-VsUncertainJournalEntries {
    param(
        [array]$JournalEntries = @(),
        $RolloutRevision,
        [Parameter(Mandatory)][string]$ResourceId,
        # An empty set must bind: it means "no collection known", every
        # entry is then collection_gone, never a binding error mid-scan.
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$KnownCollectionIds,
        [Parameter(Mandatory)][hashtable]$KnownResourceIds,
        [Parameter(Mandatory)][string]$JournalPath,
        [string]$DeviceName = '-'
    )

    $remaining = New-Object System.Collections.Generic.List[object]
    $clearedIds = New-Object System.Collections.Generic.List[string]
    $blockedCauses = New-Object System.Collections.Generic.List[string]
    $clearanceLines = New-Object System.Collections.Generic.List[object]
    foreach ($entry in @($JournalEntries)) {
        if ($null -eq $entry) { continue }
        $entryCollectionId = [string]$entry.collection_id
        $clearanceArgs = @{
            Entry                 = $entry
            CurrentRevision       = $RolloutRevision
            CurrentResourceId     = $ResourceId
            CollectionKnown       = $KnownCollectionIds.Contains($entryCollectionId)
            PreviousResourceKnown = $KnownResourceIds.ContainsKey([string]$entry.resource_id)
        }
        $readState = 'not_read'
        $decision = Get-VsJournalClearance @clearanceArgs
        if ($decision.Action -eq 'replay') {
            $remaining.Add($entry)
            continue
        }
        if ($decision.Action -eq 'read') {
            $readState = [string](Get-VsDirectMembershipState -CollectionId $entryCollectionId -ResourceId ([string]$decision.ReadResourceId)).State
            if ($readState -notin @('present', 'absent')) { $readState = 'unknown' }
            $decision = Get-VsJournalClearance @clearanceArgs -ReadState $readState
        }

        $operationText = [string]$entry.operation_id
        if ($operationText.Length -gt 12) { $operationText = $operationText.Substring(0, 12) }
        $reasonText = if ([string]::IsNullOrWhiteSpace([string]$entry.reason)) { '-' } else { [string]$entry.reason }
        $readText = if ($readState -eq 'not_read') { 'nicht gelesen' } else { $readState }
        $fields = "operation={0} aktion={1} collection={2} ({3}) zustand={4} grund={5} gelesen={6} ausgang={7} revision_eintrag={8} revision_aktuell={9} resource_eintrag={10} resource_aktuell={11}" -f `
            $operationText, [string]$entry.change, [string]$entry.collection_name, $entryCollectionId, [string]$entry.state, $reasonText, $readText, [string]$decision.Outcome, [string]$entry.rollout_revision, [string]$RolloutRevision, [string]$entry.resource_id, $ResourceId

        if ($decision.Action -eq 'clear') {
            $clearedIds.Add([string]$entry.operation_id)
            $clearedMessage = 'Journaleintrag aus gelesener Mitgliedschaft geklaert: ' + $fields
            # TS1-K8: the rule stays without provenance (preserve_manual); this
            # run reports it with reportUnownedMemberships, the editor shows it.
            if ([string]$decision.Outcome -eq 'add_present_unowned') {
                $clearedMessage += ' - Regel bleibt ohne Provenienz; das Portal zeigt sie im VM-Editor unter "Nicht verwaltete Mitgliedschaften", dort laesst sie sich uebernehmen.'
            }
            $clearanceLines.Add([pscustomobject]@{ Level = [string]$decision.Level; Message = $clearedMessage })
            continue
        }
        # keep_blocked: the entry stays; the replay loop marks it uncertain.
        $remaining.Add($entry)
        if (-not $blockedCauses.Contains([string]$decision.Cause)) { $blockedCauses.Add([string]$decision.Cause) }
        $clearanceLines.Add([pscustomobject]@{ Level = 'WARN'; Message = ('Journaleintrag nicht geklaert: {0} journal={1} - VM bleibt blockiert; naechster Lauf liest erneut.' -f $fields, $JournalPath) })
    }

    if ($clearedIds.Count -gt 0) {
        Remove-VsMembershipJournalEntries -Path $JournalPath -OperationIds $clearedIds.ToArray()
    }
    # Only after the removal succeeded: a line saying "geklaert" must be true.
    foreach ($line in $clearanceLines) {
        Write-VsDeviceLog -Level $line.Level -Context $DeviceName -Message $line.Message
    }
    return [pscustomobject]@{
        Remaining     = $remaining.ToArray()
        Cleared       = $clearedIds.Count
        BlockedCauses = $blockedCauses.ToArray()
    }
}

# TS1-K7 (ADR-0034 Amendment 10): the portal answered a replay of this VM with
# an unambiguous 404 (Test-VsPortalUnknownVm), so the VM is deleted there.
# Every journal entry of the VM leaves the journal in ONE replacement; a deleted
# VM holds no provenance any more, and getDeviceList never lists it again, so
# nothing would ever replay or clear its entries. This removes only journal
# entries: it never touches an MECM rule (the rules of a deleted VM's device
# are what the operator removes with the device) and never reports. Its only
# caller condition is Test-VsPortalUnknownVm; one log line per entry names the
# reason, written after the removal succeeded.
function Remove-VsUnknownVmJournalEntries {
    param(
        [Parameter(Mandatory)][int]$VmId,
        [Parameter(Mandatory)][string]$JournalPath,
        [string]$Context = '-',
        [Parameter(Mandatory)][ValidateSet('replay_listed_vm', 'replay_unlisted_vm')][string]$Trigger
    )
    $entries = @(Get-VsMembershipJournalEntriesForVm -Path $JournalPath -VmId $VmId)
    if ($entries.Count -eq 0) { return 0 }
    Remove-VsMembershipJournalEntries -Path $JournalPath -OperationIds @($entries | ForEach-Object { [string]$_.operation_id })
    foreach ($entry in $entries) {
        $operationText = [string]$entry.operation_id
        if ($operationText.Length -gt 12) { $operationText = $operationText.Substring(0, 12) }
        $reasonText = if ([string]::IsNullOrWhiteSpace([string]$entry.reason)) { '-' } else { [string]$entry.reason }
        Write-VsLog -Level WARN -Context $Context -Message ("Journaleintrag entfernt, VM im Portal geloescht (404 Unknown VM id, {0}): vm={1} operation={2} aktion={3} collection={4} ({5}) zustand={6} grund={7} revision={8} resource={9}" -f `
            $Trigger, $VmId, $operationText, [string]$entry.change, [string]$entry.collection_name, [string]$entry.collection_id, [string]$entry.state, $reasonText, [string]$entry.rollout_revision, [string]$entry.resource_id)
    }
    return $entries.Count
}

# TS1-K8: one membership read of the orphan pass through the reader the caller
# hands in (the device sync opens the MECM site lazily there, because an idle
# run has not opened it). Anything but present or absent, a throw included, is
# unknown: an unreadable state never clears anything.
function Read-VsOrphanMembershipState {
    param(
        [Parameter(Mandatory)][scriptblock]$Reader,
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][string]$ResourceId
    )
    $state = 'unknown'
    try {
        $state = [string](& $Reader $CollectionId $ResourceId)
    } catch {
        $state = 'unknown'
        Write-Debug $_
    }
    if ($state -notin @('present', 'absent')) { $state = 'unknown' }
    return $state
}

# TS1-K8 (ADR-0034 Amendment 11, user decision 28.11.2026 "Aus MECM lesen"):
# clears the journal entries of a VM outside getDeviceList from the membership
# actually read in MECM, for the entry's own CollectionID and ResourceID.
#  - absent: nothing in MECM carries the entry any more; it is cleared.
#  - present: the rule exists. It stays, the WARN line names the manual step;
#    VirtuSphere never removes a rule on its own, and presence claims nothing.
#  - unknown: the entry and every later one of the VM stay; the next pass reads
#    again.
# All cleared entries leave the journal in ONE replacement; the lines are
# written after it succeeded. Never reports to the portal, never writes MECM.
function Clear-VsOrphanJournalEntriesFromMecm {
    param(
        [Parameter(Mandatory)][int]$VmId,
        [array]$Entries = @(),
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][scriptblock]$ReadMembership,
        [string]$Context = '-',
        [Parameter(Mandatory)][ValidateSet('no_confirmed_add', 'resource_check', 'portal_409')][string]$Trigger
    )
    $clearedIds = New-Object System.Collections.Generic.List[string]
    $lines = New-Object System.Collections.Generic.List[object]
    $kept = 0
    $unreadable = $false
    foreach ($entry in @($Entries)) {
        if ($null -eq $entry) { continue }
        $operationText = [string]$entry.operation_id
        if ($operationText.Length -gt 12) { $operationText = $operationText.Substring(0, 12) }
        $reasonText = if ([string]::IsNullOrWhiteSpace([string]$entry.reason)) { '-' } else { [string]$entry.reason }
        $fields = 'vm={0} operation={1} aktion={2} collection={3} ({4}) zustand={5} grund={6} revision={7} resource={8} anlass={9}' -f `
            $VmId, $operationText, [string]$entry.change, [string]$entry.collection_name, [string]$entry.collection_id, [string]$entry.state, $reasonText, [string]$entry.rollout_revision, [string]$entry.resource_id, $Trigger
        if ($unreadable) {
            $kept++
            continue
        }
        $state = Read-VsOrphanMembershipState -Reader $ReadMembership -CollectionId ([string]$entry.collection_id) -ResourceId ([string]$entry.resource_id)
        if ($state -eq 'absent') {
            $clearedIds.Add([string]$entry.operation_id)
            $lines.Add([pscustomobject]@{ Level = 'INFO'; Message = ('Journaleintrag einer VM ausserhalb der Geraeteliste aus MECM geklaert, keine Regel vorhanden: ' + $fields) })
            continue
        }
        $kept++
        if ($state -eq 'present') {
            $lines.Add([pscustomobject]@{ Level = 'WARN'; Message = ('Journaleintrag einer VM ausserhalb der Geraeteliste bleibt, Regel in MECM vorhanden: {0} journal={1} - VirtuSphere entfernt die Regel nie selbst. Handgriff: Zuordnung in der MECM-Konsole pruefen und, wenn sie nicht mehr gebraucht wird, dort entfernen; der naechste Durchgang klaert den Eintrag dann.' -f $fields, $JournalPath) })
            continue
        }
        $unreadable = $true
        $lines.Add([pscustomobject]@{ Level = 'WARN'; Message = ('Mitgliedschaft fuer einen Journaleintrag einer VM ausserhalb der Geraeteliste nicht lesbar; Eintraege bleiben, der naechste Durchgang liest erneut: ' + $fields) })
    }
    if ($clearedIds.Count -gt 0) {
        Remove-VsMembershipJournalEntries -Path $JournalPath -OperationIds $clearedIds.ToArray()
    }
    foreach ($line in $lines) {
        Write-VsLog -Level $line.Level -Context $Context -Message $line.Message
    }
    return [pscustomobject]@{ Cleared = $clearedIds.Count; Kept = $kept; Unreadable = $unreadable }
}

# TS1-K7: journal entries of VMs that getDeviceList no longer lists. Without
# this pass nothing reads them again (the replay runs per listed VM), and a
# deleted VM's entries would fill the journal up to its bounds (1000 entries,
# 1 MiB) and then block every mutating run.
#
# Per VM, one confirmed add of the VM is replayed exactly as the listed replay
# would send it (deviceid, the entry's own rollout_revision, one membership);
# the portal's revision fence decides as for every replay:
#  - success: the entry is acknowledged and removed (with a confirmed remove of
#    the same exact CollectionID, revision and ResourceID, as the listed replay
#    pairs them), the VM still exists and is merely not queued;
#  - unambiguous 404: the VM is deleted, Remove-VsUnknownVmJournalEntries;
#  - anything else (409, other 404, 5xx, no success, transport): nothing
#    changes, the next pass asks again; a failure without an HTTP status
#    (transport, an answer without success) ends this pass.
# Only confirmed adds are replayed. A confirmed remove needs the live absence
# read of the listed replay first, and an intent or uncertain entry is never
# reported (reporting it would claim ownership from presence, ADR-0034
# Amendments 3/4). A VM with none of them keeps its entries; the pass names it.
# Bounded: at most MaxVms VMs per pass, continuing after AfterVmId, so a VM that
# always answers 409 cannot starve the others. The caller throttles the pass and
# counts a pass that failed on the journal as a data warning of the run.
#
# TS1-K8 (ADR-0034 Amendment 11), only with -ReadMembership (MECM reader):
#  - a VM without a confirmed add is cleared from MECM
#    (Clear-VsOrphanJournalEntriesFromMecm, `no_confirmed_add`) instead of only
#    being named;
#  - before a confirmed add is reported, the rule is read for the entry's exact
#    CollectionID and ResourceID. For a VM off the device list the pass knows no
#    current ResourceID, so this read is the ResourceID check: present reports as
#    before, absent reports nothing and clears from MECM (`resource_check`),
#    unknown keeps everything and ends the pass;
#  - a 409 (the entry's revision is no longer the VM's, a lasting state) clears
#    the VM's entries from MECM (`portal_409`) instead of asking again forever.
# Without the reader the pass behaves exactly as in TS1-K7.
function Invoke-VsOrphanJournalReplay {
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][AllowEmptyCollection()][hashtable]$QueuedVmIds,
        [Parameter(Mandatory)][string]$JournalPath,
        [ValidateRange(1, 100)][int]$MaxVms = 5,
        [int]$AfterVmId = 0,
        [scriptblock]$ReadMembership = $null
    )
    $result = [pscustomobject]@{ Probed = 0; Acknowledged = 0; Removed = 0; Kept = 0; Cleared = 0; LastVmId = $AfterVmId }
    $journal = Read-VsMembershipJournal -Path $JournalPath
    $byVm = @{}
    foreach ($entry in @($journal.entries)) {
        $vmKey = [string]([int]$entry.vm_id)
        if ($QueuedVmIds.ContainsKey($vmKey)) { continue }
        if (-not $byVm.ContainsKey($vmKey)) { $byVm[$vmKey] = New-Object System.Collections.Generic.List[object] }
        $byVm[$vmKey].Add($entry)
    }
    if ($byVm.Count -eq 0) { return $result }

    $vmIds = @($byVm.Keys | ForEach-Object { [int]$_ } | Sort-Object)
    $ordered = @(@($vmIds | Where-Object { $_ -gt $AfterVmId }) + @($vmIds | Where-Object { $_ -le $AfterVmId }))
    foreach ($vmId in @($ordered | Select-Object -First $MaxVms)) {
        $result.LastVmId = $vmId
        $entries = $byVm[[string]$vmId].ToArray()
        $context = 'VM {0}' -f $vmId
        $probe = @($entries | Where-Object { [string]$_.state -eq 'remote_confirmed' -and [string]$_.change -eq 'added' })[0]
        if ($null -eq $probe) {
            if ($null -ne $ReadMembership) {
                $clearance = Clear-VsOrphanJournalEntriesFromMecm -VmId $vmId -Entries $entries -JournalPath $JournalPath -ReadMembership $ReadMembership -Context $context -Trigger 'no_confirmed_add'
                $result.Cleared += $clearance.Cleared
                if ($clearance.Kept -gt 0) { $result.Kept++ }
                if ($clearance.Unreadable) { break }
                continue
            }
            $result.Kept++
            Write-VsLog -Level WARN -Context $context -Message ("Journal haelt {0} Eintrag/Eintraege einer VM ausserhalb der Geraeteliste ohne bestaetigtes Add; kein Replay moeglich, Eintraege bleiben (Zustaende: {1})." -f $entries.Count, ((@($entries | ForEach-Object { [string]$_.state + '/' + [string]$_.change }) | Sort-Object -Unique) -join ','))
            continue
        }
        if ($null -ne $ReadMembership) {
            $probeState = Read-VsOrphanMembershipState -Reader $ReadMembership -CollectionId ([string]$probe.collection_id) -ResourceId ([string]$probe.resource_id)
            if ($probeState -eq 'unknown') {
                $result.Kept++
                Write-VsLog -Level WARN -Context $context -Message ("Bestaetigtes Add einer VM ausserhalb der Geraeteliste nicht gemeldet: Mitgliedschaft in MECM nicht lesbar (collection={0} ({1}) resource={2}); Eintraege bleiben, der naechste Durchgang liest erneut." -f [string]$probe.collection_name, [string]$probe.collection_id, [string]$probe.resource_id)
                break
            }
            if ($probeState -eq 'absent') {
                # The confirmed add no longer holds on that exact device: no
                # report, which would give the portal provenance for a rule
                # that is gone. The entries are cleared from what MECM holds.
                $clearance = Clear-VsOrphanJournalEntriesFromMecm -VmId $vmId -Entries $entries -JournalPath $JournalPath -ReadMembership $ReadMembership -Context $context -Trigger 'resource_check'
                $result.Cleared += $clearance.Cleared
                if ($clearance.Kept -gt 0) { $result.Kept++ }
                if ($clearance.Unreadable) { break }
                continue
            }
        }
        $result.Probed++
        try {
            $replayBody = @{
                deviceid = [int]$probe.vm_id
                rollout_revision = [int]$probe.rollout_revision
                memberships = @(@{
                    collection_id = [string]$probe.collection_id
                    collection_name = [string]$probe.collection_name
                    type = [string]$probe.type
                    change = [string]$probe.change
                })
            }
            $replayResponse = Invoke-VsApi -Config $Config -Path '/mecm_updateid.php?action=reportMembership' -Method POST -Body $replayBody
            Assert-VsPortalSuccess -Response $replayResponse -Operation 'reportMembership'
            $acknowledgedOperationIds = @([string]$probe.operation_id)
            foreach ($pair in $entries) {
                if ([string]$pair.state -ne 'remote_confirmed' -or [string]$pair.change -ne 'removed') { continue }
                if ([string]$pair.collection_id -cne [string]$probe.collection_id -or [int]$pair.rollout_revision -ne [int]$probe.rollout_revision -or [string]$pair.resource_id -cne [string]$probe.resource_id) { continue }
                $acknowledgedOperationIds += @([string]$pair.operation_id)
            }
            Remove-VsMembershipJournalEntries -Path $JournalPath -OperationIds $acknowledgedOperationIds
            $result.Acknowledged += $acknowledgedOperationIds.Count
            Write-VsLog -Context $context -Message ("Journaleintrag einer VM ausserhalb der Geraeteliste nachgemeldet und quittiert: collection={0} ({1}) revision={2}." -f [string]$probe.collection_name, [string]$probe.collection_id, [string]$probe.rollout_revision)
        } catch {
            $replayError = $_
            if (Test-VsPortalUnknownVm -ErrorRecord $replayError) {
                $result.Removed += (Remove-VsUnknownVmJournalEntries -VmId $vmId -JournalPath $JournalPath -Context $context -Trigger 'replay_unlisted_vm')
                continue
            }
            if ($null -ne $ReadMembership -and (Get-VsErrorStatusCode -ErrorRecord $replayError) -eq 409) {
                # A lasting 409: the entries belong to an older revision of this
                # VM and would be refused on every pass. They are cleared from
                # what MECM holds; a rule that exists keeps its entry and names
                # the manual step.
                Write-VsLog -Level WARN -Context $context -Message ("Journaleintrag einer VM ausserhalb der Geraeteliste vom Portal mit 409 abgelehnt (Revision {0} nicht mehr aktuell); Eintraege werden aus MECM geklaert: {1}" -f [string]$probe.rollout_revision, (Get-VsErrorDetail -ErrorRecord $replayError))
                $clearance = Clear-VsOrphanJournalEntriesFromMecm -VmId $vmId -Entries $entries -JournalPath $JournalPath -ReadMembership $ReadMembership -Context $context -Trigger 'portal_409'
                $result.Cleared += $clearance.Cleared
                if ($clearance.Kept -gt 0) { $result.Kept++ }
                if ($clearance.Unreadable) { break }
                continue
            }
            $result.Kept++
            Write-VsLog -Level WARN -Context $context -Message ("Journaleintrag einer VM ausserhalb der Geraeteliste nicht quittiert; Eintraege bleiben, der naechste Durchgang fragt erneut: {0}" -f (Get-VsErrorDetail -ErrorRecord $replayError))
            if ($null -eq (Get-VsErrorStatusCode -ErrorRecord $replayError)) { break }
        }
    }
    return $result
}

# --- Gesperrte VMs (AV-F16) ----------------------------------------------------
#
# Eine dauerhaft gesperrte VM bleibt in der Warteschlange. Ohne Bremse lief jeder
# 10-Sekunden-Lauf die volle MECM-Inventur und schrieb je VM eine ERROR-Zeile
# (rund 8600 pro Tag und VM). Jetzt wird eine gesperrte VM nur neu geprueft, wenn
# sich ihre getDeviceList-Zeile aendert oder seit der letzten Pruefung
# $script:VsDeviceRecheckSeconds vergangen sind. Ist keine VM faellig, unterbleibt
# die MECM-Inventur ganz; die Ursachen gesperrter VMs kommen dann aus dem
# gespeicherten Zustand in den Lauf-Report, damit die Ampel gelb bleibt.
#
# Gebremst werden nur Sperren mit dauerhafter Ursache (Liste unten). Voruebergehende
# Zustaende (ResourceID steht aus, Providerfehler, Journal-Quittung offen) laufen
# wie bisher bei jedem Lauf weiter. Der Zustand liegt neben dem Membership-Journal.
$script:VsDeviceRecheckSeconds = 300
$script:VsDeviceBlockStateSchema = 1
$script:VsDeviceGatedCauses = @(
    'mission_missing', 'mac_missing', 'pxe_nic_ambiguous', 'mac_conflict', 'device_name_invalid',
    'device_identity_ambiguous', 'previous_resource_present', 'resource_id_missing',
    'resource_mac_conflict', 'collection_missing', 'membership_identity_ambiguous',
    'membership_provenance_invalid'
)
$script:VsPendingDevice = $null
$script:VsDeviceLogBuffer = $null

# SHA-256 ueber die getDeviceList-Zeile einer VM. Aendert sich die Zeile, ist die
# VM wieder faellig, auch wenn ihre Sperre nicht abgelaufen ist.
function Get-VsDeviceFingerprint {
    param([Parameter(Mandatory)]$Device)
    $json = $Device | ConvertTo-Json -Depth 8 -Compress
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($json))) -replace '-', '') } finally { $sha.Dispose() }
}

# Ist eine VM in diesem Lauf faellig? Rein: ohne Ein- und Ausgabe.
function Test-VsDeviceBlockDue {
    param(
        $Record,
        [Parameter(Mandatory)][string]$Fingerprint,
        [Parameter(Mandatory)][datetime]$Now,
        [int]$RecheckSeconds = 300
    )
    if ($null -eq $Record) { return [pscustomobject]@{ Due = $true; Reason = 'new' } }
    if ([string]$Record.fingerprint -cne $Fingerprint) { return [pscustomobject]@{ Due = $true; Reason = 'changed' } }
    $elapsed = ($Now - [datetime]$Record.checked_at).TotalSeconds
    if ($elapsed -ge $RecheckSeconds -or $elapsed -lt 0) { return [pscustomobject]@{ Due = $true; Reason = 'timer' } }
    return [pscustomobject]@{ Due = $false; Reason = 'held' }
}

# Liest den Sperrzustand (VM-Id -> Record). Fehlt die Datei, ist der Zustand leer.
# Eine unlesbare oder fremde Datei wird verworfen; dann prueft der naechste Lauf
# jede VM einmal vollstaendig.
function Read-VsDeviceBlockState {
    param([Parameter(Mandatory)][string]$Path)
    $states = @{}
    $readFailed = $false
    if (Test-Path -LiteralPath $Path) {
        try {
            $document = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
            if ([int]$document.schema -ne $script:VsDeviceBlockStateSchema) { throw 'Schema der Sperrdatei passt nicht.' }
            if ($null -ne $document.devices) {
                foreach ($property in @($document.devices.PSObject.Properties)) { $states[[string]$property.Name] = $property.Value }
            }
        } catch {
            $readFailed = $true
            $states = @{}
        }
    }
    return [pscustomobject]@{ States = $states; ReadFailed = $readFailed }
}

# Schreibt den Sperrzustand atomar (Temp-Datei, dann Ersetzen). $false, wenn das
# nicht gelang; der Lauf arbeitet dann mit dem Stand im Speicher weiter.
function Write-VsDeviceBlockState {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][hashtable]$States
    )
    $saved = $false
    $temp = Join-Path (Split-Path -Parent $Path) ('.device-block-state-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $json = ConvertTo-Json -InputObject ([ordered]@{ schema = $script:VsDeviceBlockStateSchema; devices = $States }) -Depth 8
        [IO.File]::WriteAllText($temp, $json, (New-Object Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $temp -Destination $Path -Force -ErrorAction Stop
        $saved = $true
    } catch {
        $saved = $false
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    return $saved
}

# Die PXE-Karte einer VM ist die eine Netzwerkkarte auf der WDS-Portgruppe der
# Mission. Dieselbe Regel wie im Portal (ansible_vm_needs_mac, db_importMAC.php):
# exakter, case-sensitiver Vergleich. Genau eine Karte liefert die Import-MAC;
# keine oder mehrere sind eine Sperre mit eigener Ursache.
function Get-VsPxeImportMac {
    param([Parameter(Mandatory)]$Device)
    $wdsVlan = if ($Device.mission) { [string]$Device.mission.wds_vlan } else { '' }
    $pxeNics = @()
    if (-not [string]::IsNullOrWhiteSpace($wdsVlan)) {
        $pxeNics = @($Device.interfaces | Where-Object { [string]$_.vlan -ceq $wdsVlan })
    }
    if ($pxeNics.Count -eq 1) {
        $mac = ConvertTo-VsNormalizedMac ([string]$pxeNics[0].mac)
        if ($mac) { return [pscustomobject]@{ Mac = $mac; Cause = '' } }
        return [pscustomobject]@{ Mac = $null; Cause = 'mac_missing' }
    }
    if ($pxeNics.Count -gt 1) { return [pscustomobject]@{ Mac = $null; Cause = 'pxe_nic_ambiguous' } }
    return [pscustomobject]@{ Mac = $null; Cause = 'mac_missing' }
}

# AV-F03: Eine Collection-ID, die der Collection-Cache dieses Scans nicht kennt,
# existiert in MECM nicht mehr. Ihre Regel gilt dann als nicht vorhanden, ohne
# Providerabfrage: ein Providerfehler dort wuerde die VM sonst dauerhaft festhalten.
function Get-VsKnownCollectionMembershipState {
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)]$ResourceId,
        [Parameter(Mandatory)][System.Collections.Generic.HashSet[string]]$KnownCollectionIds
    )
    if (-not $KnownCollectionIds.Contains($CollectionId)) {
        return [pscustomobject]@{ State = 'absent'; Rule = $null }
    }
    return Get-VsDirectMembershipState -CollectionId $CollectionId -ResourceId $ResourceId
}

# PS-23: Das Nachlesen nach einem Import laeuft mit -ErrorAction Stop. Ein
# Providerfehler wirft bis in den aeusseren Catch (mecm_unavailable); er darf nicht
# als leerer Bestand ("noch nicht sichtbar") durchschlagen.
function Get-VsPostImportIdentity {
    param(
        [Parameter(Mandatory)][string]$RolloutName,
        [Parameter(Mandatory)][string]$Mac
    )
    $fresh = New-VsMecmDeviceIndex -Devices @(Get-CMDevice -Name $RolloutName -Fast -ErrorAction Stop | Select-Object Name, MACAddress, ResourceID)
    return (Resolve-VsDeviceIdentity -Index $fresh -RolloutHostname $RolloutName -Mac $Mac)
}

# Schreibt eine Zeile der VM-Verarbeitung. Bei einer bekannten gesperrten VM sammelt
# der Puffer die Zeilen, bis Complete-VsPendingDeviceBlock entscheidet, ob sie
# gebraucht werden (Zustandswechsel) oder schweigen (unveraenderte Sperre).
function Write-VsDeviceLog {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('DEBUG', 'INFO', 'WARN', 'ERROR')][string]$Level = 'INFO',
        [string]$Context = '-'
    )
    if ($null -ne $script:VsDeviceLogBuffer) {
        $script:VsDeviceLogBuffer.Add([pscustomobject]@{ Message = $Message; Level = $Level; Context = $Context })
        return
    }
    Write-VsLog -Message $Message -Level $Level -Context $Context
}

# Uebernimmt die gespeicherte Sperre einer nicht faelligen VM in den Lauf: dieselben
# Ursachen und Zaehler wie beim letzten Durchgang, damit der Report gelb bleibt.
# Mit -DeviceCauses entsteht dazu ihr Paar fuer reportDeviceCauses (MX1): der erste
# gespeicherte Code und die Revision aus der aktuellen getDeviceList-Zeile. Ohne
# dieses Paar loeschte ein vollstaendiger Bericht die Ursache genau der dauerhaft
# gesperrten VMs bei fast jedem Lauf; der Sperrzustand bekommt dafuer kein neues
# Feld.
function Add-VsReplayedDeviceBlock {
    param(
        [Parameter(Mandatory)]$Record,
        [Parameter(Mandatory)]$Causes,
        [System.Collections.IDictionary]$DeviceCauses,
        $VmId,
        $RolloutRevision
    )
    foreach ($cause in @($Record.causes)) { $Causes.Add([string]$cause) }
    if ($null -ne $DeviceCauses) {
        Add-VsDeviceCause -DeviceCauses $DeviceCauses -VmId $VmId -RolloutRevision $RolloutRevision -Causes @($Record.causes)
    }
    return [pscustomobject]@{ ItemFailures = [int]$Record.item_failures; DataWarnings = [int]$Record.data_failures }
}

# Schliesst die zuletzt verarbeitete VM ab. Aus den Ursachen und Zaehlern dieses
# Durchgangs entsteht ihr neuer Sperrzustand, nur bei dauerhaften Ursachen.
#  - Unveraenderte Sperre: Pufferzeilen verwerfen; INFO nur beim Fristablauf.
#  - Neue oder geaenderte Sperre: Pufferzeilen schreiben (ERROR/WARN wie bisher).
#  - Aufgehobene Sperre: Pufferzeilen schreiben und einmal INFO.
# -Abort schreibt nur den Puffer (Lauf bricht mitten in der VM ab, Zustand bleibt).
# Mit -DeviceCauses entsteht aus den Ursachen ab CauseStart das Paar der VM fuer
# reportDeviceCauses (MX1), gesperrt oder nicht; ohne Ursache entsteht keines.
function Complete-VsPendingDeviceBlock {
    param(
        [Parameter(Mandatory)]$Causes,
        [int]$ItemFailures = 0,
        [int]$DataWarnings = 0,
        [Parameter(Mandatory)][hashtable]$BlockStates,
        [Parameter(Mandatory)][string]$StatePath,
        [System.Collections.IDictionary]$DeviceCauses,
        [switch]$Abort
    )
    $pending = $script:VsPendingDevice
    $buffer = $script:VsDeviceLogBuffer
    $script:VsPendingDevice = $null
    $script:VsDeviceLogBuffer = $null
    if ($null -eq $pending) { return }

    if ($Abort) {
        if ($null -ne $buffer) {
            foreach ($line in $buffer) { Write-VsLog -Level $line.Level -Message $line.Message -Context $line.Context }
        }
        return
    }

    $newCauses = @()
    for ($index = [int]$pending.CauseStart; $index -lt $Causes.Count; $index++) { $newCauses += [string]$Causes[$index] }
    if ($null -ne $DeviceCauses) {
        Add-VsDeviceCause -DeviceCauses $DeviceCauses -VmId $pending.Id -RolloutRevision $pending.RolloutRevision -Causes $newCauses
    }
    $gated = $newCauses.Count -gt 0
    foreach ($cause in $newCauses) {
        if ($script:VsDeviceGatedCauses -notcontains ([string]$cause).Split(' ')[0]) { $gated = $false }
    }
    $signature = if ($gated) { (@($newCauses | Sort-Object) -join '|') } else { '' }
    $previousSignature = [string]$pending.PreviousSignature
    $unchanged = $gated -and ($signature -ceq $previousSignature)
    $nowText = (Get-Date).ToString('o')

    if (-not $unchanged -and $null -ne $buffer) {
        foreach ($line in $buffer) { Write-VsLog -Level $line.Level -Message $line.Message -Context $line.Context }
    }

    $key = [string]$pending.Id
    if ($gated) {
        if ($unchanged -and [string]$pending.Reason -eq 'timer') {
            Write-VsLog -Context ([string]$pending.Name) -Message ('Weiterhin gesperrt, Ursache unveraendert: {0}' -f $signature)
        }
        $since = if ($unchanged -and [string]$pending.PreviousSince -ne '') { [string]$pending.PreviousSince } else { $nowText }
        $BlockStates[$key] = [ordered]@{
            fingerprint   = [string]$pending.Fingerprint
            checked_at    = $nowText
            since         = $since
            signature     = $signature
            name          = [string]$pending.Name
            causes        = @($newCauses)
            item_failures = [int]($ItemFailures - [int]$pending.ItemStart)
            data_failures = [int]($DataWarnings - [int]$pending.DataStart)
        }
    } else {
        if ($BlockStates.ContainsKey($key)) { $BlockStates.Remove($key) }
        if ($previousSignature -ne '') {
            Write-VsLog -Context ([string]$pending.Name) -Message 'Sperrgrund entfallen - die VM wird wieder regulaer geprueft.'
        }
    }

    if ($gated -or $previousSignature -ne '') {
        if (-not (Write-VsDeviceBlockState -Path $StatePath -States $BlockStates)) {
            Write-VsLog -Level WARN -Message 'Sperrzustand konnte nicht gespeichert werden; der naechste Lauf prueft die Sperre erneut.'
        }
    }
}

# Sperrzustand beim Start einlesen (Datei liegt neben dem Membership-Journal).
$deviceBlockStatePath = Join-Path $PSScriptRoot 'device-block-state.json'
$deviceBlockStateRead = Read-VsDeviceBlockState -Path $deviceBlockStatePath
$deviceBlockStates = $deviceBlockStateRead.States
if ($deviceBlockStateRead.ReadFailed) {
    Write-VsLog -Level WARN -Message 'Sperrzustand ist nicht lesbar - jede VM wird in diesem Lauf vollstaendig geprueft.'
}

# TS1-K7: journal entries of VMs outside getDeviceList (Invoke-VsOrphanJournalReplay).
# At most once an hour, at most five VMs; in memory only, a restart simply asks
# again. The first pass runs in the first run after the start.
$script:VsOrphanJournalSweepSeconds = 3600
$script:VsOrphanJournalSweepMaxVms = 5
$script:VsOrphanJournalSweepDue = [datetime]::MinValue
$script:VsOrphanJournalSweepCursor = 0
# TS1-K8: the pass reads MECM only when it has an entry to clear. An idle run has
# not opened the MECM site yet, so the reader opens it here like the scan does;
# without a site every read is unknown and nothing is cleared.
$script:VsOrphanMembershipReader = {
    param([string]$CollectionId, [string]$ResourceId)
    if (-not $script:siteCode) { $script:siteCode = Initialize-VsCmSite -Config $script:config }
    if (-not $script:siteCode) { return 'unknown' }
    return [string](Get-VsDirectMembershipState -CollectionId $CollectionId -ResourceId $ResourceId).State
}
# AW4: the name check reads MECM only when it checks and this run built no index.
# Like the orphan reader it opens the site itself; without a site it throws and
# the name check waits for its next interval (the sync itself is not touched).
$script:VsNameCheckDeviceReader = {
    if (-not $script:siteCode) { $script:siteCode = Initialize-VsCmSite -Config $script:config }
    if (-not $script:siteCode) { throw 'MECM-Site nicht initialisierbar.' }
    return @(Get-CMDevice -Fast -ErrorAction Stop | Select-Object Name, MACAddress, ResourceID)
}

while ($true) {
    $loop++
    $scanStart = Get-Date
    # Ein neuer Lauf beginnt: run_id minten, Start melden, dann die eine
    # Abschlussmeldung im finally garantieren (kein continue darf sie umgehen).
    $runId = New-VsRunId
    Send-VsRunReport -Config $config -Source 'device-sync' -RunEvent 'started' -RunId $runId -IntervalSeconds $intervalSeconds -ScriptVersion $SCRIPT_VERSION

    # Phase entscheidet die Fehlerkategorie (Get-VsSyncFailureCategory): bricht der
    # Geraetelisten-Abruf, hat das Portal entweder mit Status geantwortet
    # (portal_rejected) oder gar nicht (portal_unreachable). Die Journal-Phase meldet
    # journal_blocked, alles danach ist MECM (mecm_unavailable).
    $phase = 'portal'
    $outcome = 'ok'
    $category = $null
    $detail = $null
    $received = 0
    $imported = 0
    $itemFailures = 0
    $dataWarnings = 0
    $resourceUpdateFailures = 0
    $sleepSeconds = $intervalSeconds
    # Ursachen dieses Laufs mit VM- und Collection-Namen. Ohne sie zeigte die
    # Portalkarte "Datenwarnungen: 3" ohne eine einzige VM zu nennen.
    $causes = New-VsRunCauseList
    # Ursache je VM fuer reportDeviceCauses (MX1): Paare entstehen am Abschnitt
    # einer VM, nicht an den Aufrufstellen von Add-VsRunCause. complete wird erst
    # am Ende eines Durchgangs ohne Ausnahme wahr.
    $deviceCauses = New-VsDeviceCauseSet
    $deviceCausesComplete = $false
    # TS1-K8: per VM whose membership this run read completely, the probed
    # collections and the rules without provenance among them (display only).
    $unownedObservations = New-Object System.Collections.Generic.List[object]
    # AW4: the device index of THIS run, reused by the name check; never one of
    # an earlier run.
    $mecmIndex = $null

    try {
        # --- VirtuSphere-Geraeteliste laden --------------------------------
        # Windows PowerShell 5.1 gibt ein leeres JSON-Array aus
        # Invoke-RestMethod in einem direkten @(...)-Ausdruck als EIN
        # verschachteltes Object[] weiter. Das sah danach wie ein Device ohne
        # Namen/Mission aus. Erst separat empfangen und ueber die Pipeline
        # enumerieren: [] -> 0, ein Objekt -> 1, mehrere Objekte -> n.
        $deviceResponse = Invoke-VsApi -Config $config -Path '/mecm-api.php?action=getDeviceList' -TimeoutSec 20
        $devices = @($deviceResponse | ForEach-Object { $_ })
        $received = $devices.Count
        $phase = 'mecm'

        # Gesperrte VMs: wer ist in diesem Lauf faellig? (AV-F16) Ist keine faellig,
        # bleibt die MECM-Inventur aus. Zustaende entfernter VMs fallen weg.
        $deviceBlockNow = Get-Date
        $dueByDevice = @{}
        $fingerprintByDevice = @{}
        $queuedDeviceIds = @{}
        $anyDeviceDue = $false
        foreach ($queuedDevice in $devices) {
            $queuedKey = [string]$queuedDevice.id
            $queuedFingerprint = Get-VsDeviceFingerprint -Device $queuedDevice
            $fingerprintByDevice[$queuedKey] = $queuedFingerprint
            $queuedDecision = Test-VsDeviceBlockDue -Record $deviceBlockStates[$queuedKey] -Fingerprint $queuedFingerprint -Now $deviceBlockNow -RecheckSeconds $script:VsDeviceRecheckSeconds
            $dueByDevice[$queuedKey] = $queuedDecision
            $queuedDeviceIds[$queuedKey] = $true
            if ($queuedDecision.Due) { $anyDeviceDue = $true }
        }
        # TS1-K7: entries of VMs this complete list no longer names. Runs also
        # in an idle run (a deleted VM leaves exactly that). A portal refusal
        # inside the pass is an expected state and only a WARN line there. A
        # pass that could not read or write the journal is a data warning of
        # this run (no new cause code, the WARN line names it) and never ends
        # the run; the next pass is due an interval later either way.
        if ($scanStart -ge $script:VsOrphanJournalSweepDue) {
            $script:VsOrphanJournalSweepDue = $scanStart.AddSeconds($script:VsOrphanJournalSweepSeconds)
            try {
                $orphanSweep = Invoke-VsOrphanJournalReplay -Config $config -QueuedVmIds $queuedDeviceIds -JournalPath $membershipJournalPath `
                    -MaxVms $script:VsOrphanJournalSweepMaxVms -AfterVmId $script:VsOrphanJournalSweepCursor -ReadMembership $script:VsOrphanMembershipReader
                $script:VsOrphanJournalSweepCursor = [int]$orphanSweep.LastVmId
            } catch {
                $dataWarnings++
                Write-VsLog -Level WARN -Message ("Journaleintraege von VMs ausserhalb der Geraeteliste nicht geprueft; naechster Durchgang in {0} s: {1}" -f $script:VsOrphanJournalSweepSeconds, $_.Exception.Message)
            }
        }
        $staleBlockKeys = @($deviceBlockStates.Keys | Where-Object { -not $queuedDeviceIds.ContainsKey([string]$_) })
        if ($staleBlockKeys.Count -gt 0) {
            foreach ($staleKey in $staleBlockKeys) { $deviceBlockStates.Remove($staleKey) }
            if (-not (Write-VsDeviceBlockState -Path $deviceBlockStatePath -States $deviceBlockStates)) {
                Write-VsLog -Level WARN -Message 'Sperrzustand konnte nicht gespeichert werden; der naechste Lauf prueft die Sperre erneut.'
            }
        }

        if ($devices.Count -eq 0) {
            # Leerlauf-Abkuerzung: keine MECM-Vollabfragen ausloesen. Ein leerer
            # Scan ist ein gelungener Lauf (outcome bleibt ok).
        } elseif (-not $anyDeviceDue) {
            # Keine VM ist faellig: keine MECM-Inventur, nur die Ursachen der
            # gesperrten VMs aus dem Zustand in den Lauf-Report uebernehmen.
            foreach ($device in $devices) {
                $replayed = Add-VsReplayedDeviceBlock -Record $deviceBlockStates[[string]$device.id] -Causes $causes -DeviceCauses $deviceCauses -VmId $device.id -RolloutRevision $device.rollout_revision
                $itemFailures += $replayed.ItemFailures
                $dataWarnings += $replayed.DataWarnings
            }
        } else {
            if (-not $siteCode) {
                $siteCode = Initialize-VsCmSite -Config $config
                if (-not $siteCode) { throw 'MECM-Site nicht initialisierbar.' }
            }
            $osFolder = "{0}:\DeviceCollection\VirtuSphere_OS" -f $siteCode
            $missionFolder = "{0}:\DeviceCollection\VirtuSphere_Missions" -f $siteCode

            Write-VsLog -Message ("Scan #{0}: {1} Devices von VirtuSphere geladen." -f $loop, $devices.Count)

            # --- MECM-Daten EINMAL je Scan cachen ------------------------------
            #
            # -ErrorAction Stop auf allen drei Vollabfragen: ohne sie ist ein
            # Providerfehler nicht von "MECM ist leer" zu unterscheiden. Der Lauf
            # lief dann mit leeren Caches weiter und tat lauter falsche Dinge, die
            # alle nach Datenfehlern aussahen: jedes Device schien nicht in MECM
            # zu existieren (Re-Import), jede Zielcollection schien zu fehlen, und
            # keine Task-Sequence-Collection wurde angelegt. Der Wurf hier landet
            # im catch des Laufs und wird als mecm_unavailable gemeldet, was der
            # Wahrheit entspricht.
            # Drei Multimaps statt einer name-keyed Hashtabelle (Etappe 14D).
            # `$mecmDevices[$d.Name] = $d` loeste Duplikate still nach last-wins
            # auf; welcher von zwei gleichnamigen Datensaetzen gewann, entschied
            # die Reihenfolge der Providerantwort. Jetzt bleibt eine
            # Mehrdeutigkeit sichtbar und wird zum Fehler, nicht zur Heuristik.
            $mecmIndex = New-VsMecmDeviceIndex -Devices @(Get-CMDevice -Fast -ErrorAction Stop | Select-Object Name, MACAddress, ResourceID)
            $taskSequences = @(Get-CMTaskSequence -Fast -ErrorAction Stop | Select-Object -ExpandProperty Name)
            $collectionCache = [System.Collections.Generic.Dictionary[string,object]]::new([System.StringComparer]::Ordinal)
            $ambiguousCollectionNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            # Jede ID, die MECM heute kennt - auch die mehrdeutiger Namen. Eine
            # Owned-ID ausserhalb dieser Menge ist nicht vorhanden (AV-F03).
            $knownCollectionIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            foreach ($c in @(Get-CMDeviceCollection -ErrorAction Stop | Select-Object Name, CollectionID)) {
                if ($c.CollectionID) { [void]$knownCollectionIds.Add([string]$c.CollectionID) }
                if (-not $c.Name) { continue }
                $collectionName = [string]$c.Name
                if ($collectionCache.ContainsKey($collectionName)) {
                    [void]$ambiguousCollectionNames.Add($collectionName)
                    continue
                }
                $collectionCache[$collectionName] = $c.CollectionID
            }
            $collectionsToUpdate = @{}

            # Ordner sicherstellen. Get-/New-CMFolder erwarten laut MS-Doku
            # RELATIVE Pfade ohne Site-Drive-Praefix (anders als Move-CMObject).
            foreach ($folderName in @('VirtuSphere_OS', 'VirtuSphere_Missions')) {
                $fp = "DeviceCollection\{0}" -f $folderName
                if (-not (Get-CMFolder -FolderPath $fp -ErrorAction SilentlyContinue)) {
                    try { New-CMFolder -Name $folderName -ParentFolderPath 'DeviceCollection' -ErrorAction Stop | Out-Null } catch {
                        Write-VsLog -Level WARN -Context $folderName -Message ("Collection-Ordner konnte nicht angelegt werden: {0}" -f $_.Exception.Message)
                        $dataWarnings++
                        Add-VsRunCause -Causes $causes -Cause 'collection_folder_failed' -Target $folderName
                    }
                }
            }

            # --- Task-Sequence-Collections EINMAL je Scan ----------------------
            foreach ($tsName in $taskSequences) {
                if (-not $collectionCache.ContainsKey($tsName)) {
                    try {
                        $result = New-VsDeviceCollection -Name $tsName -FolderPath $osFolder
                        if ($result.Collection) { $collectionCache[$tsName] = $result.Collection.CollectionID }
                        if ($result.FolderFailed) {
                            $dataWarnings++
                            Add-VsRunCause -Causes $causes -Cause 'collection_folder_failed' -Collection $tsName
                        }
                    } catch {
                        Write-VsLog -Level WARN -Context $tsName -Message ("Task-Sequence-Collection konnte nicht angelegt werden: {0}" -f $_.Exception.Message)
                        $dataWarnings++
                        Add-VsRunCause -Causes $causes -Cause 'collection_missing' -Collection $tsName
                    }
                }
            }

            foreach ($device in $devices) {
                # Die vorige VM abschliessen, dann: gesperrt und nicht faellig -> nur
                # die gespeicherten Ursachen uebernehmen (AV-F16).
                Complete-VsPendingDeviceBlock -Causes $causes -ItemFailures $itemFailures -DataWarnings $dataWarnings -BlockStates $deviceBlockStates -StatePath $deviceBlockStatePath -DeviceCauses $deviceCauses
                $deviceBlockKey = [string]$device.id
                $deviceDecision = $dueByDevice[$deviceBlockKey]
                if (-not $deviceDecision.Due) {
                    $replayed = Add-VsReplayedDeviceBlock -Record $deviceBlockStates[$deviceBlockKey] -Causes $causes -DeviceCauses $deviceCauses -VmId $device.id -RolloutRevision $device.rollout_revision
                    $itemFailures += $replayed.ItemFailures
                    $dataWarnings += $replayed.DataWarnings
                    continue
                }
                # Diese VM ist faellig: ihr Durchgang sammelt Ursachen und Zaehler, und
                # ihre Zeilen gehen in den Puffer, wenn sie schon gesperrt war.
                $previousBlockRecord = $deviceBlockStates[$deviceBlockKey]
                $previousBlockSignature = ''
                $previousBlockSince = ''
                if ($null -ne $previousBlockRecord) {
                    $previousBlockSignature = [string]$previousBlockRecord.signature
                    $previousBlockSince = [string]$previousBlockRecord.since
                }
                $script:VsPendingDevice = @{
                    Id                = $deviceBlockKey
                    Name              = [string]$device.vm_name
                    RolloutRevision   = $device.rollout_revision
                    Fingerprint       = [string]$fingerprintByDevice[$deviceBlockKey]
                    Reason            = [string]$deviceDecision.Reason
                    PreviousSignature = $previousBlockSignature
                    PreviousSince     = $previousBlockSince
                    CauseStart        = $causes.Count
                    ItemStart         = $itemFailures
                    DataStart         = $dataWarnings
                }
                $script:VsDeviceLogBuffer = $null
                if ($previousBlockSignature -ne '') { $script:VsDeviceLogBuffer = New-Object System.Collections.Generic.List[object] }

                # $deviceName ist der ESXi-/Portalname und dient AUSSCHLIESSLICH
                # der Protokollierung: er benennt die Zeile, die der Operator im
                # Portal sucht. Was MECM als Geraetenamen bekommt, ist seit
                # Etappe 14D $rolloutName, der eingefrorene Rollout-Snapshot aus
                # dem Wire-Feld vm_hostname. Die beiden nie vertauschen: der eine
                # identifiziert die VM in ESXi, der andere den Windowsrechner.
                $deviceName = [string]$device.vm_name
                $rolloutName = [string]$device.vm_hostname
                $rolloutRevision = $device.rollout_revision
                # TS1-K7: one journal revision for create, replay and clearance
                # (Get-VsJournalRevision explains the fallback to 1). The wire
                # fields below keep sending the raw value as before.
                $deviceJournalRevision = Get-VsJournalRevision -RolloutRevision $rolloutRevision
                # AV-P0: Uebertragungszaehler dieses Lesevorgangs. updateDevice
                # meldet ihn zurueck, damit das Portal nur genau diese
                # Uebertragung aus der Warteschlange nimmt.
                $transferGeneration = $device.transfer_generation
                $boundResourceId = if ($device.mecm_id) { "$($device.mecm_id)" } else { '' }
                $previousResourceId = if ($device.previous_resource_id) { "$($device.previous_resource_id)" } else { '' }
                $deviceOS = [string]$device.vm_os
                $missionName = if ($device.mission) { [string]$device.mission.mission_name } else { '' }

                # PXE-MAC: die eine Netzwerkkarte auf der WDS-Portgruppe der Mission
                # (Regel wie im Portal). Keine oder mehrere Karten sind eine Sperre.
                $pxeImport = Get-VsPxeImportMac -Device $device
                $deviceMac = $pxeImport.Mac
                # Alle MACs, die das Portal fuer diese VM kennt (getDeviceList
                # liefert jedes Interface mit MAC). Sie gelten nur fuer die
                # Pruefung einer GEBUNDENEN ResourceID (MECM-ID1); Import und
                # Erstbindung nehmen die PXE-MAC der WDS-Karte von oben.
                $knownMacs = @($device.interfaces | Select-Object -ExpandProperty mac -ErrorAction SilentlyContinue)

                if ([string]::IsNullOrWhiteSpace($missionName)) {
                    Write-VsDeviceLog -Level WARN -Context $deviceName -Message ("Mission fehlt (Id {0}) - Device uebersprungen." -f $device.mission_id)
                    $dataWarnings++
                    Add-VsRunCause -Causes $causes -Cause 'mission_missing' -Target $deviceName
                    continue
                }
                if (-not $deviceMac) {
                    if ($pxeImport.Cause -eq 'pxe_nic_ambiguous') {
                        Write-VsDeviceLog -Level WARN -Context $deviceName -Message 'Mehrere Netzwerkkarten auf der WDS-Portgruppe - genau eine muss zugeordnet sein. Device uebersprungen.'
                        Add-VsRunCause -Causes $causes -Cause 'pxe_nic_ambiguous' -Target $deviceName
                    } else {
                        Write-VsDeviceLog -Level WARN -Context $deviceName -Message 'Keine PXE-MAC (keine Netzwerkkarte mit MAC auf der WDS-Portgruppe der Mission) - Device uebersprungen.'
                        Add-VsRunCause -Causes $causes -Cause 'mac_missing' -Target $deviceName
                    }
                    $dataWarnings++
                    continue
                }

                # Mission-Collection sicherstellen
                if (-not $collectionCache.ContainsKey($missionName)) {
                    try {
                        $result = New-VsDeviceCollection -Name $missionName -FolderPath $missionFolder
                        if ($result.Collection) { $collectionCache[$missionName] = $result.Collection.CollectionID }
                        if ($result.FolderFailed) {
                            $dataWarnings++
                            Add-VsRunCause -Causes $causes -Cause 'collection_folder_failed' -Target $deviceName -Collection $missionName
                        }
                    } catch {
                        Write-VsDeviceLog -Level WARN -Context $missionName -Message ("Mission-Collection fehlgeschlagen: {0}" -f $_.Exception.Message)
                        $dataWarnings++
                        Add-VsRunCause -Causes $causes -Cause 'collection_missing' -Target $deviceName -Collection $missionName
                    }
                }

                # --- Identitaet aufloesen (Etappe 14D, ADR-0043) ---------------
                #
                # Eine reine Entscheidung ueber die drei Multimaps, damit sie
                # ohne MECM testbar bleibt. Sie beantwortet genau drei Dinge:
                # dieser Datensatz gehoert uns (use), es gibt noch keinen
                # (import), oder etwas stimmt nicht und die VM bleibt in der
                # Warteschlange (block, mit geschlossenem Code).
                $identity = Resolve-VsDeviceIdentity -Index $mecmIndex -RolloutHostname $rolloutName -Mac $deviceMac `
                    -BoundResourceId $boundResourceId -PreviousResourceId $previousResourceId -KnownMacs $knownMacs
                if ($identity.Action -eq 'block') {
                    # Ein Identitaetsfehler tritt VOR jeder Mitgliedschafts-
                    # mutation ein: eine Collection-Zuweisung an den falschen
                    # ResourceID-Datensatz ist nicht zurueckzunehmen, ohne dass
                    # jemand weiss, dass sie passiert ist.
                    Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("Identitaet nicht aufloesbar ({0}): Rolloutname '{1}', MAC {2}, Portal-MACs '{5}', gebundene ResourceID '{3}', Vorgaenger '{4}' - Device bleibt in der Warteschlange." -f $identity.Cause, $rolloutName, $deviceMac, $boundResourceId, $previousResourceId, ($knownMacs -join ','))
                    $itemFailures++
                    Add-VsRunCause -Causes $causes -Cause $identity.Cause -Target $deviceName
                    continue
                }

                $resourceId = $identity.ResourceId
                if ($identity.Action -eq 'import') {
                    # Importiert wird der ROLLOUTNAME, nicht der ESXi-Name.
                    $importThrew = $false
                    try {
                        Import-CMComputerInformation -ComputerName $rolloutName -MacAddress $deviceMac -CollectionName 'All Systems' -ErrorAction Stop | Out-Null
                        Write-VsDeviceLog -Context $deviceName -Message ("Device als '{0}' importiert (MAC {1})." -f $rolloutName, $deviceMac)
                        $imported++
                        Start-Sleep -Seconds 2
                    } catch {
                        $importThrew = $true
                        # Kein Fehlertext-Parsing (Texte variieren je MECM-Version
                        # und -Sprache) und kein -MergeIfExist: nach dem Import
                        # wird Name UND MAC erneut EINDEUTIG gelesen, und das
                        # Ergebnis entscheidet. Ein Import-Race sieht danach
                        # genauso aus wie ein gelungener Import, was er auch ist.
                        Write-VsDeviceLog -Level DEBUG -Context $deviceName -Message ("Import meldete einen Fehler, Ergebnis wird nachgelesen: {0}" -f $_.Exception.Message)
                    }

                    # Nachlesen ueber dieselbe Entscheidung wie oben, nur gegen
                    # einen frischen, eng gefassten Index. Ein Name-only-Fallback
                    # waere hier genau der Fehlgriff, den der Tombstone verhindern
                    # soll: er wuerde ein fremdes Geraet gleichen Namens adoptieren.
                    Start-Sleep -Seconds 2
                    $confirmed = Get-VsPostImportIdentity -RolloutName $rolloutName -Mac $deviceMac
                    if ($confirmed.Action -ne 'use') {
                        if ($confirmed.Action -eq 'import' -and $importThrew) {
                            # Nichts da UND der Aufruf hat geworfen: das ist ein
                            # echter Importfehlschlag, kein Wartefall. Die beiden
                            # zu vermengen waere der teuerste Fehler von allen -
                            # ein dauerhaft gescheiterter Import haette sich als
                            # "kommt beim naechsten Scan" gemeldet, und die Ampel
                            # waere gelb statt rot geblieben, fuer immer.
                            Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("Import von '{0}' fehlgeschlagen und kein Datensatz vorhanden." -f $rolloutName)
                            $itemFailures++
                            Add-VsRunCause -Causes $causes -Cause 'device_import_failed' -Target $deviceName
                        } elseif ($confirmed.Action -eq 'import') {
                            # Der Aufruf lief durch, MECM hat den Datensatz nur
                            # noch nicht sichtbar gemacht. Kein Konflikt, ein
                            # spaeterer Scan.
                            Write-VsDeviceLog -Level WARN -Context $deviceName -Message ("Import von '{0}' ist noch nicht sichtbar - naechster Scan." -f $rolloutName)
                            $dataWarnings++
                            Add-VsRunCause -Causes $causes -Cause 'resource_id_pending' -Target $deviceName
                        } else {
                            Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("Import von '{0}' nicht eindeutig bestaetigt ({1}) - Device bleibt in der Warteschlange." -f $rolloutName, $confirmed.Cause)
                            $itemFailures++
                            Add-VsRunCause -Causes $causes -Cause $confirmed.Cause -Target $deviceName
                        }
                        continue
                    }
                    $resourceId = $confirmed.ResourceId
                }

                if (-not $resourceId) {
                    Write-VsDeviceLog -Level WARN -Context $deviceName -Message 'Noch keine ResourceID - naechster Scan.'
                    $dataWarnings++
                    Add-VsRunCause -Causes $causes -Cause 'resource_id_pending' -Target $deviceName
                    continue
                }

                # Replay runs before a fresh plan. A confirmed result of the
                # current rollout is reported again idempotently. An entry that
                # is intent, uncertain (crash or failed call) or belongs to
                # another revision or ResourceID is cleared first from the
                # membership actually read (ADR-0034 Amendment 9); clearing
                # never claims ownership and never reports. Only an unreadable
                # membership, or a rule on a still existing old MECM device,
                # keeps the VM blocked.
                # Journalzugriffe ausserhalb der try-Bloecke: ein gesperrtes oder
                # unlesbares Journal endet als journal_blocked, nicht als MECM-Fehler.
                $phase = 'journal'
                $journalEntries = @(Get-VsMembershipJournalEntriesForVm -Path $membershipJournalPath -VmId ([int]$device.id))
                $journalClearance = Clear-VsUncertainJournalEntries -JournalEntries $journalEntries -RolloutRevision $deviceJournalRevision -ResourceId ([string]$resourceId) `
                    -KnownCollectionIds $knownCollectionIds -KnownResourceIds $mecmIndex.ByResourceId -JournalPath $membershipJournalPath -DeviceName $deviceName
                $journalEntries = @($journalClearance.Remaining)
                $journalClearanceCauses = @($journalClearance.BlockedCauses)
                $phase = 'mecm'
                if ($journalEntries.Count -gt 0) {
                    $journalBlocked = $false
                    $journalReplayed = $false
                    $journalFailureCounted = $false
                    $journalReplayUncertain = $false
                    $journalVmUnknown = $false
                    # Upgrade recovery for journals written before D-01: that
                    # sender could persist a confirmed add and a stale-owned
                    # removal for the same exact fenced CollectionID. Replaying
                    # them as separate requests would recreate SC-005 even when
                    # the receiver coalesces one batch. Only a current,
                    # confirmed add suppresses its matching non-remote stale
                    # observation, and both ACK records are removed in ONE
                    # journal replacement after the add report succeeds.
                    $replayAddsByCollectionId = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                    $replaySuppressedRemovals = [System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                    foreach ($candidate in $journalEntries) {
                        if ([int]$candidate.rollout_revision -ne $deviceJournalRevision -or [string]$candidate.resource_id -ne [string]$resourceId -or [string]$candidate.state -ne 'remote_confirmed') { continue }
                        $candidateId = [string]$candidate.collection_id
                        if ([string]$candidate.change -eq 'added') { [void]$replayAddsByCollectionId.Add($candidateId) }
                    }
                    foreach ($candidate in $journalEntries) {
                        if ([int]$candidate.rollout_revision -ne $deviceJournalRevision -or [string]$candidate.resource_id -ne [string]$resourceId -or [string]$candidate.state -ne 'remote_confirmed' -or [string]$candidate.change -ne 'removed') { continue }
                        $candidateId = [string]$candidate.collection_id
                        if (-not $replayAddsByCollectionId.Contains($candidateId)) { continue }
                        if (-not $replaySuppressedRemovals.ContainsKey($candidateId)) { $replaySuppressedRemovals[$candidateId] = New-Object System.Collections.Generic.List[string] }
                        $replaySuppressedRemovals[$candidateId].Add([string]$candidate.operation_id)
                    }
                    foreach ($journalEntry in $journalEntries) {
                        if ([int]$journalEntry.rollout_revision -ne $deviceJournalRevision -or [string]$journalEntry.resource_id -ne [string]$resourceId) {
                            $phase = 'journal'
                            Set-VsMembershipJournalState -Path $membershipJournalPath -OperationId $journalEntry.operation_id -State uncertain -Reason 'rollout_or_resource_changed'
                            $phase = 'mecm'
                            $journalBlocked = $true
                            continue
                        }
                        if ([string]$journalEntry.state -ne 'remote_confirmed') {
                            $journalBlocked = $true
                            continue
                        }
                        if ([string]$journalEntry.change -eq 'removed' -and $replayAddsByCollectionId.Contains([string]$journalEntry.collection_id)) {
                            continue
                        }
                        if ([string]$journalEntry.change -eq 'removed') {
                            # A schema-1 orphan can be either a confirmed remote
                            # remove or the old sender's non-remote stale-owned
                            # observation after its paired add was already ACKed.
                            # Presence therefore cannot authorize a provenance
                            # delete. Only confirmed absence is safe to replay;
                            # present/unknown becomes an uncertain entry that
                            # the next run clears from the read membership.
                            $removeReplayState = Get-VsDirectMembershipState -CollectionId ([string]$journalEntry.collection_id) -ResourceId ([string]$resourceId)
                            if ($removeReplayState.State -ne 'absent') {
                                $removeReplayReason = if ($removeReplayState.State -eq 'present') { 'replay_remove_still_present' } else { 'replay_remove_presence_unknown' }
                                $phase = 'journal'
                                Set-VsMembershipJournalState -Path $membershipJournalPath -OperationId $journalEntry.operation_id -State uncertain -Reason $removeReplayReason
                                $phase = 'mecm'
                                $journalBlocked = $true
                                $journalReplayUncertain = $true
                                Write-VsDeviceLog -Level WARN -Context $deviceName -Message ("Entfernte Membership aus altem Journal ist nicht als abwesend bestaetigt ({0}); Eintrag bleibt ungeklaert, der naechste Lauf klaert ihn aus der gelesenen Mitgliedschaft." -f $journalEntry.collection_id)
                                continue
                            }
                        }
                        try {
                            $replayBody = @{
                                deviceid = [int]$journalEntry.vm_id
                                rollout_revision = [int]$journalEntry.rollout_revision
                                memberships = @(@{
                                    collection_id = [string]$journalEntry.collection_id
                                    collection_name = [string]$journalEntry.collection_name
                                    type = [string]$journalEntry.type
                                    change = [string]$journalEntry.change
                                })
                            }
                            $replayResponse = Invoke-VsApi -Config $config -Path '/mecm_updateid.php?action=reportMembership' -Method POST -Body $replayBody
                            Assert-VsPortalSuccess -Response $replayResponse -Operation 'reportMembership'
                            $acknowledgedOperationIds = @([string]$journalEntry.operation_id)
                            if ([string]$journalEntry.change -eq 'added' -and $replaySuppressedRemovals.ContainsKey([string]$journalEntry.collection_id)) {
                                $acknowledgedOperationIds += @($replaySuppressedRemovals[[string]$journalEntry.collection_id])
                            }
                            Remove-VsMembershipJournalEntries -Path $membershipJournalPath -OperationIds $acknowledgedOperationIds
                            $journalReplayed = $true
                        } catch {
                            # TS1-K7: an unambiguous 404 of the VM (status 404
                            # and the envelope "Unknown VM id", see
                            # Test-VsPortalUnknownVm) means the VM was deleted
                            # in the portal after getDeviceList listed it. All
                            # its journal entries leave the journal with one
                            # log line each, and the VM gets no plan: it would
                            # never be listed again, so an entry left uncertain
                            # here would stay forever.
                            # Any other 404 and every 409: the portal refused
                            # this entry; it becomes uncertain and the next run
                            # clears it from the read membership. Any other
                            # failure (transport, 5xx, no success in the answer)
                            # leaves it confirmed for the next replay and is a
                            # failed report, not an uncertain operation.
                            $replayError = $_
                            if (Test-VsPortalUnknownVm -ErrorRecord $replayError) {
                                $phase = 'journal'
                                [void](Remove-VsUnknownVmJournalEntries -VmId ([int]$journalEntry.vm_id) -JournalPath $membershipJournalPath -Context $deviceName -Trigger 'replay_listed_vm')
                                $phase = 'mecm'
                                $journalVmUnknown = $true
                                break
                            }
                            $statusCode = Get-VsErrorStatusCode -ErrorRecord $replayError
                            $replayCause = 'membership_report_failed'
                            if ($statusCode -in @(404, 409)) {
                                $phase = 'journal'
                                Set-VsMembershipJournalState -Path $membershipJournalPath -OperationId $journalEntry.operation_id -State uncertain -Reason ('portal_http_' + $statusCode)
                                $phase = 'mecm'
                                $replayCause = 'membership_operation_uncertain'
                            }
                            $journalBlocked = $true
                            $journalFailureCounted = $true
                            $itemFailures++
                            Add-VsRunCause -Causes $causes -Cause $replayCause -Target $deviceName
                            Write-VsDeviceLog -Level WARN -Context $deviceName -Message ("Membership-Journal konnte nicht quittiert werden ({0}); VM bleibt blockiert: {1}" -f $replayCause, (Get-VsErrorDetail -ErrorRecord $replayError))
                        }
                    }
                    # The VM is gone from the portal: nothing to plan, nothing
                    # to count against this run; the removal lines name it.
                    if ($journalVmUnknown) { continue }
                    if ($journalBlocked -or $journalReplayed) {
                        if (-not $journalFailureCounted) { $itemFailures++ }
                        # A blocked VM names why: the causes of the entries the
                        # clearance kept (membership unreadable, rule on the old
                        # device) and membership_operation_uncertain for an
                        # entry the replay itself just left uncertain. A failed
                        # replay report already added its own cause above.
                        $journalCauses = New-Object System.Collections.Generic.List[string]
                        foreach ($journalCause in @($journalClearanceCauses | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })) {
                            if (-not $journalCauses.Contains([string]$journalCause)) { $journalCauses.Add([string]$journalCause) }
                        }
                        if ($journalReplayUncertain -or ($journalBlocked -and -not $journalFailureCounted -and $journalCauses.Count -eq 0)) {
                            if (-not $journalCauses.Contains('membership_operation_uncertain')) { $journalCauses.Add('membership_operation_uncertain') }
                        }
                        if (-not $journalBlocked -and -not $journalFailureCounted) { $journalCauses.Add('membership_report_pending') }
                        foreach ($journalCause in $journalCauses) { Add-VsRunCause -Causes $causes -Cause $journalCause -Target $deviceName }
                        continue
                    }
                }

                # Reconciliation (ADR-0034): desired/owned/present -> Plan.
                # desired kommt aus dem Payload (OS, Pakete, Mission), owned aus
                # der mitgelieferten Provenienz (owned_collections), present aus
                # GEZIELTEN Proben: die desired-Namen ueber den Collection-Cache
                # und jede owned-ID. Fremde Regeln betreten den Plan nie und
                # bleiben dadurch unantastbar; ein Vollabzug aller
                # Mitgliedschaften waere teuer und wuerde nichts schuetzen.
                $desired = New-Object System.Collections.Generic.List[object]
                if ($deviceOS) { $desired.Add(@{ name = [string]$deviceOS; type = 'os' }) }
                foreach ($pkg in @($device.packages)) { if ($pkg.package_name) { $desired.Add(@{ name = [string]$pkg.package_name; type = 'package' }) } }
                $desired.Add(@{ name = [string]$missionName; type = 'mission' })

                if (-not (Test-VsDesiredMembershipTargets -Desired $desired)) {
                    Write-VsDeviceLog -Level ERROR -Context $deviceName -Message 'Gewuenschte Collectionnamen sind leer oder demselben exakten Namen sind widerspruechliche Typen zugeordnet; keine Mitgliedschaft geaendert.'
                    $itemFailures++
                    Add-VsRunCause -Causes $causes -Cause 'membership_identity_ambiguous' -Target $deviceName
                    continue
                }

                $ownedRules = @()
                $ownedRulesValid = $true
                foreach ($ownedRule in @($device.owned_collections)) {
                    $ownedId = [string]$ownedRule.collection_id
                    $ownedName = [string]$ownedRule.collection_name
                    $ownedType = [string]$ownedRule.collection_type
                    if ([string]::IsNullOrWhiteSpace($ownedId) -or [string]::IsNullOrWhiteSpace($ownedName) -or $ownedType -notin @('os', 'package', 'mission')) {
                        $ownedRulesValid = $false
                        break
                    }
                    $ownedRules += @{
                        collection_id   = $ownedId
                        collection_name = $ownedName
                        type            = $ownedType
                    }
                }
                if (-not $ownedRulesValid) {
                    Write-VsDeviceLog -Level ERROR -Context $deviceName -Message 'Portal-Provenienz ist unvollstaendig oder ungueltig; keine Mitgliedschaft wird geaendert und die VM bleibt in der Warteschlange.'
                    $itemFailures++
                    Add-VsRunCause -Causes $causes -Cause 'membership_provenance_invalid' -Target $deviceName
                    continue
                }

                # Zaehlt die Zuweisungen, die NICHT gesessen haben. Der Zaehler
                # entscheidet danach, ob die ResourceID gemeldet werden darf.
                $targetsSkipped = 0

                $present = @()
                $probedCollectionIds = New-Object System.Collections.Generic.List[string]
                $membershipReadUnknown = $false
                $membershipReadCause = 'membership_query_failed'
                foreach ($target in $desired) {
                    if ($ambiguousCollectionNames.Contains([string]$target.name)) {
                        Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("Collectionname '{0}' ist im MECM-Bestand mehrfach vorhanden; keine zufaellige ID wird verwendet." -f $target.name)
                        $membershipReadUnknown = $true
                        $membershipReadCause = 'membership_identity_ambiguous'
                        break
                    }
                    if (-not $collectionCache.ContainsKey($target.name)) {
                        Write-VsDeviceLog -Level WARN -Context $deviceName -Message ("Collection '{0}' existiert nicht - uebersprungen." -f $target.name)
                        $dataWarnings++
                        Add-VsRunCause -Causes $causes -Cause 'collection_missing' -Target $deviceName -Collection $target.name
                        $targetsSkipped++
                        continue
                    }
                    $collectionId = [string]$collectionCache[$target.name]
                    $membership = Get-VsDirectMembershipState -CollectionId $collectionId -ResourceId $resourceId
                    if ($membership.State -eq 'unknown') {
                        $membershipReadUnknown = $true
                        Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("Mitgliedschaft in Collection '{0}' ist wegen Providerfehler unbekannt; keine Aenderung ausgefuehrt." -f $target.name)
                        break
                    }
                    $probedCollectionIds.Add($collectionId)
                    if ($membership.State -eq 'present') { $present += @{ collection_id = $collectionId; collection_name = [string]$target.name } }
                }
                if (-not $membershipReadUnknown) { foreach ($ownedRule in $ownedRules) {
                    if (@($present | Where-Object { $_.collection_id -eq $ownedRule.collection_id }).Count -gt 0) { continue }
                    $membership = Get-VsKnownCollectionMembershipState -CollectionId ([string]$ownedRule.collection_id) -ResourceId $resourceId -KnownCollectionIds $knownCollectionIds
                    if ($membership.State -eq 'unknown') {
                        $membershipReadUnknown = $true
                        Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("Eigene Mitgliedschaft in Collection '{0}' ist wegen Providerfehler unbekannt; keine Aenderung und kein Provenienzrueckzug ausgefuehrt." -f $ownedRule.collection_name)
                        break
                    }
                    $probedCollectionIds.Add([string]$ownedRule.collection_id)
                    if ($membership.State -eq 'present') { $present += @{ collection_id = [string]$ownedRule.collection_id; collection_name = [string]$ownedRule.collection_name } }
                } }
                if ($membershipReadUnknown) {
                    $itemFailures++
                    Add-VsRunCause -Causes $causes -Cause $membershipReadCause -Target $deviceName
                    continue
                }

                $plan = Get-VsMembershipPlan -Desired $desired -Owned $ownedRules -Present $present
                # TS1-K8 (ADR-0034 Amendment 11): the complete read of this VM
                # goes to the portal's display, sent once at the end of the run.
                # Present without provenance stays preserve_manual; nothing here
                # claims or changes ownership.
                $unownedObservation = New-VsUnownedObservation -VmId $device.id -RolloutRevision $rolloutRevision -Plan $plan -ProbedIds $probedCollectionIds.ToArray() -Desired $desired.ToArray()
                if ($null -ne $unownedObservation) { $unownedObservations.Add($unownedObservation) }
                # Validate the complete known operation shape before the first
                # remote membership write. The PHP endpoint stays strict; a
                # malformed removal must not discard otherwise valid additions
                # only after MECM was already changed.
                if (-not (Test-VsMembershipPlanOperations -Plan $plan)) {
                    Write-VsDeviceLog -Level ERROR -Context $deviceName -Message 'Mitgliedschaftsplan enthaelt keine vollstaendig meldbare ID-/Name-/Typ-Provenienz; keine Remote-Aenderung ausgefuehrt.'
                    $itemFailures++
                    Add-VsRunCause -Causes $causes -Cause 'membership_provenance_invalid' -Target $deviceName
                    continue
                }
                $membershipReport = New-Object System.Collections.Generic.List[object]
                $appliedMembershipAdds = New-Object System.Collections.Generic.List[object]

                # Nenner der Unvollstaendigkeits-Meldung weiter unten, und der
                # heisst hier mit Absicht, was er ist: ALLE Mitgliedschafts-
                # operationen, die dieser Lauf fuer diese VM vorhat.
                # $desired.Count allein waere falsch, denn $targetsSkipped zaehlt
                # auch fehlgeschlagene ENTFERNUNGEN, und die stehen nicht in
                # $desired: bei einer VM, deren Mission gewechselt hat, meldete
                # die Zeile sonst "4 von 3 Zuweisungen unvollstaendig".
                $targetsPlanned = $desired.Count + @($plan.remove).Count

                foreach ($target in @($plan.add)) {
                    # Ein desired-Ziel ohne Collection wurde oben schon als
                    # collection_missing gezaehlt; der Plan kennt es trotzdem
                    # als add, weil es nicht present ist.
                    if (-not $collectionCache.ContainsKey($target.name)) { continue }
                    $collectionId = [string]$collectionCache[$target.name]
                    $journalEntry = New-VsMembershipJournalEntry -VmId ([int]$device.id) -RolloutRevision $deviceJournalRevision -ResourceId ([string]$resourceId) -CollectionId $collectionId -CollectionName ([string]$target.name) -Type ([string]$target.type) -Change added
                    try {
                        Set-VsMembershipJournalEntry -Path $membershipJournalPath -Entry $journalEntry
                        Add-CMDeviceCollectionDirectMembershipRule -CollectionId $collectionId -ResourceId $resourceId -ErrorAction Stop | Out-Null
                        Set-VsMembershipJournalState -Path $membershipJournalPath -OperationId $journalEntry.operation_id -State remote_confirmed
                        Write-VsDeviceLog -Context $deviceName -Message ("Mitgliedschaft gesetzt: '{0}' ({1})." -f $target.name, $collectionId)
                        $collectionsToUpdate[$collectionId] = [string]$target.name
                        $appliedMembershipAdds.Add(@{ collection_id = $collectionId; collection_name = [string]$target.name })
                        $membershipReport.Add(@{ operation_id = $journalEntry.operation_id; collection_id = $collectionId; collection_name = [string]$target.name; type = [string]$target.type; change = 'added' })
                    } catch {
                        try { Set-VsMembershipJournalState -Path $membershipJournalPath -OperationId $journalEntry.operation_id -State uncertain -Reason 'remote_add_not_confirmed' } catch {
                            $itemFailures++
                            Add-VsRunCause -Causes $causes -Cause 'membership_operation_uncertain' -Target $deviceName
                            Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("Membership-Journal konnte nach unklarem Add nicht aktualisiert werden: {0}" -f $_.Exception.Message)
                        }
                        Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("Zuweisung zu '{0}' fehlgeschlagen: {1}" -f $target.name, $_.Exception.Message)
                        $itemFailures++
                        Add-VsRunCause -Causes $causes -Cause 'collection_assign_failed' -Target $deviceName -Collection $target.name
                        $targetsSkipped++
                    }
                }

                # Entfernen NUR aus $plan.remove: owned UND present UND nicht
                # mehr desired (Entscheidung 2). Ein Fehlschlag laesst das
                # Device in der Warteschlange, der naechste Lauf konvergiert:
                # der Eintrag steht dann als uncertain, der naechste Lauf klaert
                # ihn aus der gelesenen Mitgliedschaft und plant danach neu.
                foreach ($rule in @($plan.remove)) {
                    $journalEntry = New-VsMembershipJournalEntry -VmId ([int]$device.id) -RolloutRevision $deviceJournalRevision -ResourceId ([string]$resourceId) -CollectionId ([string]$rule.collection_id) -CollectionName ([string]$rule.collection_name) -Type ([string]$rule.type) -Change removed
                    try {
                        Set-VsMembershipJournalEntry -Path $membershipJournalPath -Entry $journalEntry
                        Remove-CMDeviceCollectionDirectMembershipRule -CollectionId $rule.collection_id -ResourceId $resourceId -Force -ErrorAction Stop
                        Set-VsMembershipJournalState -Path $membershipJournalPath -OperationId $journalEntry.operation_id -State remote_confirmed
                        $collectionsToUpdate[[string]$rule.collection_id] = [string]$rule.collection_name
                        $membershipReport.Add(@{ operation_id = $journalEntry.operation_id; collection_id = [string]$rule.collection_id; collection_name = [string]$rule.collection_name; type = [string]$rule.type; change = 'removed' })
                        Write-VsDeviceLog -Context $deviceName -Message ("Eigene, nicht mehr zugewiesene Regel entfernt: '{0}' ({1})." -f $rule.collection_name, $rule.collection_id)
                    } catch {
                        try { Set-VsMembershipJournalState -Path $membershipJournalPath -OperationId $journalEntry.operation_id -State uncertain -Reason 'remote_remove_not_confirmed' } catch {
                            $itemFailures++
                            Add-VsRunCause -Causes $causes -Cause 'membership_operation_uncertain' -Target $deviceName
                            Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("Membership-Journal konnte nach unklarem Remove nicht aktualisiert werden: {0}" -f $_.Exception.Message)
                        }
                        Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("Entfernen der eigenen Regel '{0}' fehlgeschlagen: {1}" -f $rule.collection_name, $_.Exception.Message)
                        $itemFailures++
                        Add-VsRunCause -Causes $causes -Cause 'collection_remove_failed' -Target $deviceName -Collection $rule.collection_name
                        $targetsSkipped++
                    }
                }

                # Verfallene Provenienz fuer ein nicht mehr gewuenschtes Ziel
                # wird zurueckgezogen. Ist dasselbe Ziel weiterhin gewuenscht,
                # gilt D-01: der aktuelle Lauf stellt es wieder her. Bei exakt
                # derselben CollectionID bleibt die vorhandene Ownershipzeile
                # erhalten; bei einer ersetzten ID wird nur die alte entfernt.
                # Ein nicht bestaetigtes Add darf die alte Ownership nicht
                # loeschen, denn der naechste Lauf muss den Wunsch weiter sicher
                # rekonstruieren koennen: der Eintrag bleibt zunaechst
                # uncertain, der naechste Lauf klaert ihn aus der gelesenen
                # Mitgliedschaft und plant danach neu.
                foreach ($rule in @($plan.stale_owned)) {
                    # Windows PowerShell 5.1 wirft beim direkten Binden einer
                    # generischen List[object] durch @() eine ArgumentException.
                    # Die Apply-Grenze braucht ein echtes Object-Array.
                    $staleDisposition = Get-VsStaleOwnedDisposition -CollectionId ([string]$rule.collection_id) -CollectionName ([string]$rule.collection_name) -PlannedAdds @($plan.add) -AppliedAdds ($appliedMembershipAdds.ToArray())
                    if ($staleDisposition -eq 'restored_same_id') {
                        Write-VsDeviceLog -Context $deviceName -Message ("Eigene Regel '{0}' ({1}) wurde unter derselben CollectionID wiederhergestellt; Provenienz bleibt erhalten." -f $rule.collection_name, $rule.collection_id)
                        continue
                    }
                    if ($staleDisposition -eq 'defer_until_restored') {
                        Write-VsDeviceLog -Level WARN -Context $deviceName -Message ("Eigene Regel '{0}' ist weiterhin gewuenscht, wurde aber nicht bestaetigt wiederhergestellt; Provenienz bleibt bis zum sicheren Folgelauf erhalten." -f $rule.collection_name)
                        continue
                    }
                    $journalEntry = New-VsMembershipJournalEntry -VmId ([int]$device.id) -RolloutRevision $deviceJournalRevision -ResourceId ([string]$resourceId) -CollectionId ([string]$rule.collection_id) -CollectionName ([string]$rule.collection_name) -Type ([string]$rule.type) -Change removed -State remote_confirmed
                    $phase = 'journal'
                    Set-VsMembershipJournalEntry -Path $membershipJournalPath -Entry $journalEntry
                    $phase = 'mecm'
                    $membershipReport.Add(@{ operation_id = $journalEntry.operation_id; collection_id = [string]$rule.collection_id; collection_name = [string]$rule.collection_name; type = [string]$rule.type; change = 'removed' })
                    Write-VsDeviceLog -Level WARN -Context $deviceName -Message ("Eigene Regel '{0}' wurde in MECM entfernt oder durch eine neue CollectionID ersetzt - alte Provenienz {1} wird zurueckgezogen." -f $rule.collection_name, $rule.collection_id)
                }

                # Angewandte Aenderungen zurueckmelden, BEVOR die ResourceID das
                # Device aus der Warteschlange nimmt.
                #
                # Ein Fehlschlag haelt die VM in der Warteschlange, genau wie
                # eine unvollstaendige Zuweisung zwei Bloecke tiefer. Es gibt
                # keinen "naechsten Lauf", auf den sich die Provenienz vertagen
                # liesse: updateDevice setzt die VM auf `registered`, und
                # getDeviceList liefert sie danach nicht mehr aus. Ohne den
                # Eigentumsnachweis darf das Portal die eigenen Mitgliedschaften
                # nie wieder entfernen (ADR-0034 verlangt owned UND present UND
                # nicht mehr desired), also behaelt die VM nach einem Missions-
                # oder Paketwechsel dauerhaft das alte Image und die alten
                # Pakete, waehrend in MECM alles korrekt aussieht.
                #
                # Der Count-Guard bleibt: ein Lauf, der nichts geaendert hat,
                # betritt den Block nicht und wird nicht aufgehalten. Beide
                # Aufrufe sind idempotent, der Retry kostet nur einen Durchlauf,
                # und eine haengende VM blockiert keine andere (continue, nicht
                # break).
                if ($membershipReport.Count -gt 0) {
                    try {
                        # Die Rolloutrevision faehrt mit (Etappe 14D): eine alte
                        # Scaniteration darf nach einem Reset weder Provenienz
                        # noch ResourceID des NEUEN Rollouts schreiben. Fehlt sie
                        # (Portal vor dem Cutover), laesst der Server sie nur fuer
                        # Revision 1 ohne Tombstone durch.
                        # Die Eintraege sind Hashtabellen. Select-Object liest
                        # unter Windows PowerShell 5.1 keine Schluessel, nur
                        # Eigenschaften, und lieferte vier Nullwerte: der Server
                        # lehnte jeden Bericht mit 400 ab (AU11-B1). Die vier
                        # Wire-Felder werden deshalb ausdruecklich uebernommen;
                        # operation_id bleibt lokal.
                        $membershipBody = @{
                            deviceid    = $device.id
                            memberships = @($membershipReport | ForEach-Object {
                                    [ordered]@{
                                        collection_id   = [string]$_['collection_id']
                                        collection_name = [string]$_['collection_name']
                                        type            = [string]$_['type']
                                        change          = [string]$_['change']
                                    }
                                })
                        }
                        if ($rolloutRevision) { $membershipBody['rollout_revision'] = [int]$rolloutRevision }
                        $membershipResponse = Invoke-VsApi -Config $config -Path '/mecm_updateid.php?action=reportMembership' -Method POST -Body $membershipBody
                        Assert-VsPortalSuccess -Response $membershipResponse -Operation 'reportMembership'
                        Remove-VsMembershipJournalEntries -Path $membershipJournalPath -OperationIds @($membershipReport | ForEach-Object { [string]$_.operation_id })
                    } catch {
                        # 409 heisst: dieser Scan arbeitet mit einem veralteten
                        # Rollout. Kein Transportfehler, keine Handarbeit - der
                        # naechste Scan liest die neue Revision und laeuft durch.
                        # Die bestaetigten Journaleintraege tragen dann die alte
                        # Revision; er klaert sie aus der gelesenen
                        # Mitgliedschaft ohne Nachmeldung, die Provenienz dieses
                        # Scans wird also nicht nachgemeldet (ADR-0034
                        # Amendment 9).
                        # Eigener Code, weil "Meldung fehlgeschlagen" den Operator
                        # sonst einen Netzwerkfehler suchen laesst, den es nicht
                        # gibt.
                        $isStale = ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 409)
                        $cause = if ($isStale) { 'stale_rollout_revision' } else { 'membership_report_failed' }
                        Write-VsDeviceLog -Level WARN -Context $deviceName -Message ("Provenienz-Meldung nicht uebernommen ({0}): {1} - ResourceID wird NICHT gemeldet, Device bleibt in der Warteschlange." -f $cause, (Get-VsErrorDetail -ErrorRecord $_))
                        $itemFailures++
                        Add-VsRunCause -Causes $causes -Cause $cause -Target $deviceName
                        continue
                    }
                }

                # ResourceID NUR melden, wenn jede Zuweisung gesessen hat.
                #
                # mecm_updateid.php ist der einzige Weg aus der Warteschlange: es
                # setzt die VM auf `registered`, und getDeviceList liefert sie
                # danach nicht mehr. Die Meldung lief bisher unbedingt, also fiel
                # eine VM dauerhaft aus der Warteschlange, obwohl ihre OS-, Paket-
                # oder Mission-Collection fehlte. Auf dem Client sah das aus wie
                # ein PXE-Boot ohne Task Sequence oder eine Installation ohne
                # Pakete, und im Portal wie eine fertig registrierte VM. Kein
                # Wire-Change: derselbe Aufruf, nur nicht mehr fuer ein Device,
                # dessen Zuweisung unvollstaendig ist. Es bleibt in getDeviceList
                # und der naechste Scan versucht es erneut.
                if ($targetsSkipped -gt 0) {
                    Write-VsDeviceLog -Level ERROR -Context $deviceName -Message ("{0} von {1} Mitgliedschaftsoperationen unvollstaendig - ResourceID wird NICHT gemeldet, Device bleibt in der Warteschlange." -f $targetsSkipped, $targetsPlanned)
                    $itemFailures++
                    continue
                }

                try {
                    # deviceName bleibt als Wire-Feld unveraendert der ESXi-Name:
                    # das Portal identifiziert die Zeile ueber deviceid, und das
                    # Feld hier zu drehen waere ein Wire-Change ohne Nutzen.
                    $updateBody = @{
                        deviceName       = $deviceName
                        deviceResourceID = "$resourceId"
                        deviceid         = $device.id
                    }
                    if ($rolloutRevision) { $updateBody['rollout_revision'] = [int]$rolloutRevision }
                    # 0 ist ein gueltiger Zaehlerstand; nur ein fehlendes Feld
                    # (Portal vor AV-P0) bleibt weg.
                    if ($null -ne $transferGeneration -and "$transferGeneration" -ne '') { $updateBody['transfer_generation'] = [long]$transferGeneration }
                    $updateResponse = Invoke-VsApi -Config $config -Path '/mecm_updateid.php?action=updateDevice' -Method POST -Body $updateBody
                    Assert-VsPortalSuccess -Response $updateResponse -Operation 'updateDevice'
                } catch {
                    $isStale = ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 409)
                    $cause = if ($isStale) { 'stale_rollout_revision' } else { 'resource_update_failed' }
                    Write-VsDeviceLog -Level WARN -Context $deviceName -Message ("ResourceID-Update nicht uebernommen ({0}): {1}" -f $cause, (Get-VsErrorDetail -ErrorRecord $_))
                    $resourceUpdateFailures++
                    Add-VsRunCause -Causes $causes -Cause $cause -Target $deviceName
                }
            }

            # Die letzte VM des Durchgangs abschliessen (Sperrzustand und Puffer).
            Complete-VsPendingDeviceBlock -Causes $causes -ItemFailures $itemFailures -DataWarnings $dataWarnings -BlockStates $deviceBlockStates -StatePath $deviceBlockStatePath -DeviceCauses $deviceCauses

            # Collection-Updates gesammelt anstossen (einmal je geaenderter
            # Collection). Ueber die exakte CollectionID, nie ueber den
            # Portalnamen (AU14): die ID ist die, an der die Regel gerade
            # gesetzt oder entfernt wurde; der Name dient nur der Meldung.
            foreach ($collectionId in @($collectionsToUpdate.Keys)) {
                $name = [string]$collectionsToUpdate[$collectionId]
                try { Invoke-CMCollectionUpdate -CollectionId $collectionId -ErrorAction Stop | Out-Null } catch {
                    Write-VsLog -Level WARN -Context $name -Message ("Collection-Update fuer {0} nicht angestossen (Mitgliedschaft greift erst beim naechsten MECM-Zyklus): {1}" -f $collectionId, $_.Exception.Message)
                    $dataWarnings++
                    Add-VsRunCause -Causes $causes -Cause 'collection_update_failed' -Collection $name
                }
            }

            if ($imported -gt 0 -or $itemFailures -gt 0) {
                Write-VsLog -Message ("Scan #{0} fertig: {1} importiert, {2} Fehler, {3:N1}s." -f $loop, $imported, $itemFailures, ((Get-Date) - $scanStart).TotalSeconds)
            }
        }

        # Teil-Fehler eines sonst gelungenen Scans -> warning/partial_failure.
        # Das Detail nennt dabei VM und Collection: eine Zahl ohne Ursache ist
        # das, was die Karte vorher zeigte, und der naechste saubere Lauf
        # ueberschreibt sie.
        if ($itemFailures -gt 0 -or $dataWarnings -gt 0 -or $resourceUpdateFailures -gt 0) {
            $outcome = 'warning'
            $category = 'partial_failure'
            $detail = Format-VsRunDetail -Causes $causes
        }
        # Reset only after the complete portal + MECM section returned. A
        # successful API read must not hide a repeatedly broken SMS Provider.
        # Per-item data warnings still prove the provider itself answered.
        $consecutiveErrors = 0
        # Jede VM des getDeviceList-Schnappschusses lief durch (geprueft oder aus
        # dem Sperrzustand uebernommen): erst jetzt darf das Portal ersetzen.
        $deviceCausesComplete = $true
    } catch {
        $consecutiveErrors++
        # Die VM im Durchgang abbrechen: ihre Zeilen werden geschrieben, ihr Sperrzustand
        # bleibt unveraendert.
        Complete-VsPendingDeviceBlock -Abort -Causes $causes -BlockStates $deviceBlockStates -StatePath $deviceBlockStatePath
        $category = Get-VsSyncFailureCategory -Phase $phase -ErrorRecord $_
        # Get-VsErrorDetail statt .Exception.Message: bei einem API-Fehler steht der
        # Grund in der JSON-Envelope der WebApp, die Statuszeile sagt nur "400". Der
        # Rohtext bleibt im lokalen Log; die Portalseite bekommt Kategorie und Kuerzung.
        Write-VsLog -Level ERROR -Message ("Scan-Fehler (Versuch {0}, {1}): {2}" -f $consecutiveErrors, $category, (Get-VsErrorDetail -ErrorRecord $_))
        $detail = Get-VsRunFailureDetail -Category $category -ErrorRecord $_
        $outcome = 'fail'
        if ($consecutiveErrors -ge 3) {
            $siteCode = $null
            $sleepSeconds = 60
        } else {
            $sleepSeconds = 30
        }
    } finally {
        # Genau EINE Abschlussmeldung pro Iteration, auch bei continue/throw.
        $durationMs = Get-VsRunDurationMilliseconds -StartedAt $scanStart
        $summary = @{
            received                 = $received
            imported                 = $imported
            item_failures            = $itemFailures
            data_warnings            = $dataWarnings
            resource_update_failures = $resourceUpdateFailures
        }
        Send-VsRunReport -Config $config -Source 'device-sync' -RunEvent 'completed' -RunId $runId `
            -IntervalSeconds $intervalSeconds -Outcome $outcome -ErrorCategory $category `
            -DurationMs $durationMs -Detail $detail -Summary $summary -ScriptVersion $SCRIPT_VERSION
    }

    # Ursache je VM (MX1): nach der Abschlussmeldung und ausserhalb von finally.
    # Die Funktion wirft nie und aendert weder outcome noch Zaehler; ein altes
    # Portal (400/404/413) laesst den Versand 15 Minuten ruhen.
    [void](Send-VsDeviceCauseReport -Config $config -RunId $runId -Complete $deviceCausesComplete -DeviceCauses $deviceCauses)
    # Rules without provenance (TS1-K8): same place and the same promise, it
    # never throws and changes neither outcome, counters, causes nor journal.
    [void](Send-VsUnownedReport -Config $config -RunId $runId -Entries $unownedObservations.ToArray())
    # Name check before the deployment (AW4): same promise, it never throws and
    # changes neither outcome, counters, causes nor journal of this run.
    [void](Invoke-VsNameCheck -Config $config -Index $mecmIndex -ReadDevices $script:VsNameCheckDeviceReader)

    if ($loop % 100 -eq 0) { [System.GC]::Collect() }
    Start-Sleep -Seconds $sleepSeconds
}
