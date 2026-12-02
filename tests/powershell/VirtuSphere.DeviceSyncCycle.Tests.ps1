# AU11, T-03: mecm_new-device-sync.ps1 laeuft in ganzen Zyklen gegen einen
# MECM-Standort und ein Portal im Speicher. Echt laufen der ganze Skriptrumpf,
# VirtuSphere-Common (Identitaet, Plan, Invoke-VsApi, Laufberichte) und das
# Membership-Journal als Datei in einem temporaeren Ordner. Stellvertreter sind
# die CM-Cmdlets, Invoke-RestMethod, die Konfiguration, das Log und die Pausen.
#
# Nicht wiederholt wird, was schon ausgefuehrt geprueft ist: die einzelnen
# Replay- und Klaerungsbloecke (MembershipApply), Geraetesperren und Blockzustand
# (DeviceSyncBlocks). Hier geht es um das, was nur der ganze Lauf zeigt: Reihen-
# folge Journal vor MECM vor Portal, Stillstand nach einem Fehler, Trennung der
# VMs und Heilung im Folgelauf.
#
# Ein Aufruf von Invoke-SyncRun ist ein Prozessstart: Journal und Portal bleiben,
# der Speicher des Skripts nicht.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.DeviceSyncCycle.Tests.ps1

BeforeDiscovery {
    $script:OnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'VirtuSphere.ScriptExecution.ps1')
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:MecmDir = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm'
    $script:SyncScript = Join-Path $script:MecmDir 'mecm_new-device-sync.ps1'
    $script:Libraries = @((Join-Path $script:MecmDir 'VirtuSphere-Common.ps1'), (Join-Path $script:MecmDir 'VirtuSphere-MembershipJournal.ps1'))

    function New-HttpFailure {
        param([int]$Status = 0)
        $exception = New-Object System.Exception $(if ($Status) { "eingespielt: HTTP $Status" } else { 'eingespielt: keine Verbindung' })
        if ($Status) { $exception | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = $Status }) }
        return $exception
    }
    function Test-CmFault {
        param([string]$Operation, [string]$Target)
        if ($script:CmFault.Op -eq $Operation -and ($script:CmFault.Target -eq '' -or $script:CmFault.Target -eq $Target)) { return $script:CmFault.Kind }
        return ''
    }
    function Get-RuleKey { param($CollectionId, $ResourceId) return ('{0}|{1}' -f $CollectionId, $ResourceId) }
    function Get-Rules { return @($script:Site.Rules.Keys | Sort-Object) }

    $script:StandIns = @{
        'Get-VsConfig' = { $script:Config }
        'Initialize-VsLog' = { param($Component, $LogRoot) }
        'Initialize-VsTls' = { param($Config) }
        'Write-VsLog' = { param([string]$Message, [string]$Level = 'INFO', [string]$Context = '-') [void]$script:SyncLog.Add([pscustomobject]@{ Level = $Level; Message = $Message; Context = $Context }) }
        'Start-Sleep' = { param($Seconds) [void]$script:Sleeps.Add([int]$Seconds) }
        'Initialize-VsCmSite' = { param($Config) Add-VsEvent 'site'; $script:Site.Code }
        # Sperre und Journalschreiber laufen echt; der Test braucht den Griff, um
        # das Prozessende nachzubilden, und die Schreibfehler.
        'Enter-VsMembershipJournalInstance' = { param([string]$Path) $script:JournalLock = & $script:InnerEnterJournal -Path $Path; return $script:JournalLock }
        'Write-VsMembershipJournal' = {
            param([string]$Path, [array]$Entries)
            $line = 'journal ' + ((@($Entries) | ForEach-Object { '{0}:{1}:{2}' -f $_.collection_id, $_.change, $_.state }) -join ',')
            if ($script:JournalFault -ne '' -and $line -like $script:JournalFault) { throw 'eingespielt: Journal nicht schreibbar' }
            & $script:InnerWriteJournal -Path $Path -Entries $Entries
            Add-VsEvent $line.TrimEnd()
        }
        'Invoke-RestMethod' = {
            [CmdletBinding()] param($Uri, $Method, $TimeoutSec, $Headers, $Body, $ContentType)
            $action = ([string]$Uri -split 'action=')[1]
            $data = if ($null -ne $Body) { [Text.Encoding]::UTF8.GetString([byte[]]$Body) | ConvertFrom-Json } else { $null }
            if ($action -eq 'reportRun') { [void]$script:Portal.Runs.Add($data) } elseif ($action -ne 'getDeviceList') { [void]$script:Portal.Posts.Add([pscustomobject]@{ Action = $action; Data = $data }) }
            if ($action -in @('getDeviceList', 'reportMembership', 'updateDevice')) { Add-VsEvent $(if ($null -ne $data) { '{0} {1}' -f $action, $data.deviceid } else { $action }) }
            $fault = if ($script:PortalFault.Action -eq $action) { $script:PortalFault.Kind } else { '' }
            if ($fault -eq 'transport') { throw (New-HttpFailure) }
            if ($fault -match '^\d+$') { throw (New-HttpFailure -Status ([int]$fault)) }
            if ($fault -eq 'stumm') { return [pscustomobject]@{ } }
            if ($action -eq 'getDeviceList') {
                # Wie Invoke-RestMethod unter 5.1: das Array kommt als EIN Objekt.
                $list = @($script:Portal.Queue | ForEach-Object { $_ | ConvertTo-Json -Depth 8 | ConvertFrom-Json })
                return , $list
            }
            if ($action -eq 'reportMembership') {
                # Wie mecm_updateid.php: ein Eintrag ohne alle vier Felder verwirft den ganzen Bericht.
                foreach ($membership in @($data.memberships)) {
                    foreach ($field in @('collection_id', 'collection_name', 'type', 'change')) { if ([string]::IsNullOrEmpty([string]$membership.$field)) { throw (New-HttpFailure -Status 400) } }
                }
                $device = @($script:Portal.Queue | Where-Object { $_.id -eq $data.deviceid })[0]
                foreach ($membership in @($data.memberships)) {
                    $device.owned_collections = @($device.owned_collections | Where-Object { $_.collection_id -ne $membership.collection_id })
                    if ($membership.change -eq 'added') { $device.owned_collections += @([pscustomobject]@{ collection_id = $membership.collection_id; collection_name = $membership.collection_name; collection_type = $membership.type }) }
                }
            }
            if ($action -eq 'updateDevice') { $script:OwnedAtUpdate = @((@($script:Portal.Queue | Where-Object { $_.id -eq $data.deviceid })[0]).owned_collections | ForEach-Object { $_.collection_id } | Sort-Object) }
            if ($action -eq 'updateDevice') { $script:Portal.Queue = @($script:Portal.Queue | Where-Object { $_.id -ne $data.deviceid }) }
            if ($fault -eq 'quittungverloren') { throw (New-HttpFailure) }
            return [pscustomobject]@{ success = 'ok' }
        }
        'Get-CMDevice' = {
            [CmdletBinding()] param([switch]$Fast, $Name)
            $operation = if ($Name) { 'nachlesen' } else { 'inventur' }
            if (Test-CmFault $operation '') { Write-Error "eingespielt: $operation"; return }
            foreach ($device in @($script:Site.Devices)) { if (-not $Name -or $device.Name -eq $Name) { [pscustomobject]$device } }
        }
        'Get-CMTaskSequence' = { [CmdletBinding()] param([switch]$Fast) if (Test-CmFault 'tasksequences' '') { Write-Error 'eingespielt: tasksequences'; return }; foreach ($name in $script:Site.TaskSequences) { [pscustomobject]@{ Name = $name } } }
        'Get-CMDeviceCollection' = {
            [CmdletBinding()] param($Name)
            if (-not $Name -and (Test-CmFault 'collections' '')) { Write-Error 'eingespielt: collections'; return }
            if (-not $Name -and $script:OnCollections) { & $script:OnCollections }
            foreach ($collection in @($script:Site.Collections)) { if (-not $Name -or $collection.Name -eq $Name) { [pscustomobject]$collection } }
        }
        'New-CMDeviceCollection' = {
            [CmdletBinding()] param($Name, $LimitingCollectionName, $Comment)
            Add-VsEvent "newcol $Name"
            if (Test-CmFault 'newcol' $Name) { Write-Error 'eingespielt: newcol'; return }
            $collection = @{ Name = $Name; CollectionID = 'NEU-' + $Name }
            $script:Site.Collections += @($collection)
            [pscustomobject]$collection
        }
        'Move-CMObject' = { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject, $FolderPath) process { Add-VsEvent ('move {0}' -f $InputObject.CollectionID); if (Test-CmFault 'move' '') { Write-Error 'eingespielt: move' } } }
        'Get-CMFolder' = { [CmdletBinding()] param($FolderPath) if ($script:Site.Folders -contains $FolderPath) { [pscustomobject]@{ Path = $FolderPath } } }
        'New-CMFolder' = { [CmdletBinding()] param($Name, $ParentFolderPath) Add-VsEvent "newfolder $Name"; $script:Site.Folders += @("$ParentFolderPath\$Name"); [pscustomobject]@{ Path = $Name } }
        'Import-CMComputerInformation' = {
            [CmdletBinding()] param($ComputerName, $MacAddress, $CollectionName)
            Add-VsEvent "import $ComputerName"
            $fault = Test-CmFault 'import' $ComputerName
            if ($fault -eq 'error') { Write-Error 'eingespielt: import'; return }
            $script:Site.Devices += @(@{ Name = $ComputerName; MACAddress = $MacAddress; ResourceID = '16777301' })
            if ($fault -eq 'wirksam') { Write-Error 'eingespielt: import meldet Fehler, wirkte aber' }
        }
        'Get-CMDeviceCollectionDirectMembershipRule' = {
            [CmdletBinding()] param($CollectionId, $ResourceId)
            if (Test-CmFault 'regellesen' $CollectionId) { Write-Error 'eingespielt: regellesen'; return }
            if ($script:Site.Rules.ContainsKey((Get-RuleKey $CollectionId $ResourceId))) { [pscustomobject]@{ ResourceID = $ResourceId } }
        }
        'Add-CMDeviceCollectionDirectMembershipRule' = {
            [CmdletBinding()] param($CollectionId, $ResourceId)
            Add-VsEvent "add $CollectionId"
            $fault = Test-CmFault 'add' $CollectionId
            if ($fault -eq 'error') { Write-Error 'eingespielt: add'; return }
            $key = Get-RuleKey $CollectionId $ResourceId
            if ($script:Site.Rules.ContainsKey($key)) { Write-Error 'Regel besteht schon'; return }
            $script:Site.Rules[$key] = $true
            if ($fault -eq 'wirksam') { Write-Error 'eingespielt: add meldet Fehler, wirkte aber' }
        }
        'Remove-CMDeviceCollectionDirectMembershipRule' = {
            [CmdletBinding()] param($CollectionId, $ResourceId, [switch]$Force)
            Add-VsEvent "remove $CollectionId"
            if (-not $Force) { throw 'ohne -Force fragt das Cmdlet nach und haengt unter SYSTEM' }
            $fault = Test-CmFault 'remove' $CollectionId
            if ($fault -eq 'error') { Write-Error 'eingespielt: remove'; return }
            $key = Get-RuleKey $CollectionId $ResourceId
            if (-not $script:Site.Rules.ContainsKey($key)) { Write-Error 'Regel fehlt'; return }
            [void]$script:Site.Rules.Remove($key)
            if ($fault -eq 'wirksam') { Write-Error 'eingespielt: remove meldet Fehler, wirkte aber' }
        }
        # Nur ueber die exakte CollectionID (AU14): -Name traegt den Portalnamen.
        'Invoke-CMCollectionUpdate' = {
            [CmdletBinding()] param($Name, $CollectionId)
            if ($PSBoundParameters.ContainsKey('Name')) { throw 'Invoke-CMCollectionUpdate -Name: Portalname statt exakter CollectionID' }
            Add-VsEvent "collupdate $CollectionId"
            if (Test-CmFault 'collupdate' $CollectionId) { Write-Error 'eingespielt: collupdate' }
        }
    }

    $script:OnWindowsRun = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    if ($script:OnWindowsRun) {
        $script:Guards = New-VsGuardFunctions
        $known = @($script:StandIns.Keys) + @($script:Libraries | ForEach-Object { Get-VsScriptFunctionNames -Path $_ }) + @('Get-VsLoggingContractVersion')
        $script:Block = New-VsExecutionBlock -Path $script:SyncScript -Known $known -Replace @{
            'while ($true) {' = @{ With = 'while ($script:VsCyclesLeft-- -gt 0) {'; Count = 1 }
        }
    }

    function New-TestVm {
        param([int]$Id, [string]$Name, [string]$Mac, [string]$MecmId = '', [string]$Previous = '', [string]$Os = 'OS-A', [string[]]$Packages = @('PKG-1'), [string]$Mission = 'Mission1', [object[]]$Owned = @())
        return [pscustomobject]@{
            id = $Id; vm_name = "esxi-$Name"; vm_hostname = $Name; rollout_revision = 3; transfer_generation = 0; mission_id = 1
            mecm_id = $MecmId; previous_resource_id = $Previous; vm_os = $Os
            mission = [pscustomobject]@{ mission_name = $Mission; wds_vlan = 'WDS' }
            interfaces = @([pscustomobject]@{ vlan = 'WDS'; mac = $Mac }, [pscustomobject]@{ vlan = 'LAN'; mac = '00:50:56:AA:BB:F' + $Id })
            packages = @($Packages | ForEach-Object { [pscustomobject]@{ package_name = $_ } })
            owned_collections = @($Owned)
        }
    }
    function New-OwnedRule { param($Id, $Name, $Type) return [pscustomobject]@{ collection_id = $Id; collection_name = $Name; collection_type = $Type } }

    function Initialize-SyncCase {
        $script:Root = Join-Path $TestDrive ('sync-' + [Guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:Root)
        $script:JournalPath = Join-Path $script:Root 'membership-journal.json'
        $script:VsWriteRoots = @($script:Root)
        $script:VsWriteHook = $null
        $script:Config = [pscustomobject]@{ WebApi = 'portal.example:8021'; Scheme = 'http'; ReportToken = ''; DeviceSyncInterval = 10; LogRoot = $script:Root }
        $script:SyncLog = New-Object System.Collections.Generic.List[object]
        $script:Sleeps = New-Object System.Collections.Generic.List[int]
        $script:CmFault = @{ Op = ''; Target = ''; Kind = '' }
        $script:PortalFault = @{ Action = ''; Kind = '' }
        $script:JournalFault = ''
        $script:JournalLock = $null
        $script:OnCollections = $null
        $script:Site = @{
            Code = 'TST'
            Devices = @(@{ Name = 'SRV2'; MACAddress = '00:50:56:AA:BB:02'; ResourceID = '16777202' })
            TaskSequences = @('OS-A')
            Folders = @('DeviceCollection\VirtuSphere_OS', 'DeviceCollection\VirtuSphere_Missions')
            Collections = @(
                @{ Name = 'All Systems'; CollectionID = 'SMS00001' }, @{ Name = 'OS-A'; CollectionID = 'C-OS' }, @{ Name = 'PKG-1'; CollectionID = 'C-P1' }
                @{ Name = 'Mission1'; CollectionID = 'C-M1' }, @{ Name = 'Altpaket'; CollectionID = 'C-ALT' }, @{ Name = 'Fremd'; CollectionID = 'C-FREMD' }
            )
            # VM 2: eigenes Altpaket, eine fremde Regel, OS von Hand gesetzt.
            Rules = @{ 'C-ALT|16777202' = $true; 'C-FREMD|16777202' = $true; 'C-OS|16777202' = $true }
        }
        $script:Vm1 = New-TestVm -Id 1 -Name 'SRV1' -Mac '00:50:56:AA:BB:01'
        $script:Vm2 = New-TestVm -Id 2 -Name 'SRV2' -Mac '00:50:56:AA:BB:02' -MecmId '16777202' -Owned @((New-OwnedRule 'C-ALT' 'Altpaket' 'package'))
        $script:Portal = @{ Queue = @($script:Vm1); Runs = (New-Object System.Collections.Generic.List[object]); Posts = (New-Object System.Collections.Generic.List[object]) }
    }
    function Invoke-SyncRun {
        param([int]$Cycles = 1)
        $script:VsCyclesLeft = $Cycles
        $script:VsEvents.Clear(); $script:Sleeps.Clear(); $script:SyncLog.Clear(); $script:Portal.Runs.Clear(); $script:Portal.Posts.Clear()
        try {
            return Invoke-VsExecutionBlock -VsBlock $script:Block -VsGuards $script:Guards -VsStandIns $script:StandIns -VsLibraries $script:Libraries `
                -VsAfterLibraries {
                    $script:InnerEnterJournal = (Get-Item -LiteralPath 'function:Enter-VsMembershipJournalInstance').ScriptBlock
                    $script:InnerWriteJournal = (Get-Item -LiteralPath 'function:Write-VsMembershipJournal').ScriptBlock
                    # Skriptweite Namen des Produkts; im Testtraeger liegt der Rumpf eine Ebene tiefer.
                    $script:siteCode = $null
                    $script:config = $script:Config
                } -VsVariables @{ VsTestScriptRoot = $script:Root }
        } finally {
            # Prozessende: das Betriebssystem gibt die Sperre frei.
            if ($null -ne $script:JournalLock) { $script:JournalLock.Dispose(); $script:JournalLock = $null }
        }
    }
    # Prozessstarts bis zur Bedingung. Wie viele es braucht, ist nicht der
    # Pruefgegenstand. Bis AU14 kam die Provenienz-Meldung desselben Laufs unter
    # 5.1 mit leeren Feldern an und wurde erst ueber das Journal nachgeholt
    # (Befund AU11-B1); den gesendeten Koerper prueft jetzt ein eigener Fall.
    function Invoke-SyncUntil {
        param([Parameter(Mandatory)][scriptblock]$Condition, [int]$MaxRuns = 6)
        $script:AllEvents = New-Object System.Collections.Generic.List[string]
        for ($run = 1; $run -le $MaxRuns; $run++) {
            (Invoke-SyncRun).Message | Should -Be ''
            foreach ($one in $script:VsEvents) { [void]$script:AllEvents.Add($one) }
            if (& $Condition) { return }
        }
        throw ('Bedingung nach {0} Laeufen nicht erreicht: {1}; letzte Ursache: {2}' -f $MaxRuns, $Condition, (Get-FinalReport).detail)
    }
    function Invoke-SyncUntilEmpty { Invoke-SyncUntil -Condition { @($script:Portal.Queue).Count -eq 0 } }
    function Get-AllRuleChanges { return @($script:AllEvents | Where-Object { $_ -match '^(add|remove) ' }) }
    function Get-Mutations { return @($script:VsEvents | Where-Object { $_ -match '^(import|add|remove|newcol|move|newfolder|collupdate) ' }) }
    function Get-RuleChanges { return @($script:VsEvents | Where-Object { $_ -match '^(add|remove) ' }) }
    function Get-JournalEntries {
        if (-not (Test-Path -LiteralPath $script:JournalPath)) { return @() }
        return @(([System.IO.File]::ReadAllText($script:JournalPath) | ConvertFrom-Json).entries | ForEach-Object { '{0}:{1}:{2}' -f $_.collection_id, $_.change, $_.state })
    }
    function Get-FinalReport {
        $completed = @($script:Portal.Runs | Where-Object { $_.event -eq 'completed' })
        $completed | Should -HaveCount 1 -Because 'jeder Lauf meldet genau einen Abschluss'
        return $completed[0]
    }
    function Get-QueueIds { return @($script:Portal.Queue | ForEach-Object { $_.id }) }
    function Get-OwnedIds { param($Vm) return @($Vm.owned_collections | ForEach-Object { $_.collection_id } | Sort-Object) }
}

Describe 'mecm_new-device-sync im Zyklus (AU11 T-03)' -Skip:(-not $script:OnWindows) {
    BeforeEach { Initialize-SyncCase }

    Context 'Erfolg' {
        It 'importiert, setzt jede Regel erst nach ihrem Journaleintrag und meldet die ResourceID zuletzt' {
            $result = Invoke-SyncRun

            $result.Message | Should -Be ''
            @($script:VsEvents | Select-Object -First 13) | Should -Be @(
                'getDeviceList', 'site', 'import SRV1'
                'journal C-M1:added:intent', 'add C-M1', 'journal C-M1:added:remote_confirmed'
                'journal C-M1:added:remote_confirmed,C-OS:added:intent', 'add C-OS', 'journal C-M1:added:remote_confirmed,C-OS:added:remote_confirmed'
                'journal C-M1:added:remote_confirmed,C-OS:added:remote_confirmed,C-P1:added:intent', 'add C-P1', 'journal C-M1:added:remote_confirmed,C-OS:added:remote_confirmed,C-P1:added:remote_confirmed'
                'reportMembership 1'
            )
            @($script:VsEvents | Where-Object { $_ -like 'collupdate *' } | Sort-Object) | Should -Be @('collupdate C-M1', 'collupdate C-OS', 'collupdate C-P1')
            (Get-FinalReport).summary.imported | Should -Be 1
            if (@($script:Portal.Queue).Count -gt 0) { Invoke-SyncUntilEmpty; Get-AllRuleChanges | Should -Be @() }
            $script:OwnedAtUpdate | Should -Be @('C-M1', 'C-OS', 'C-P1') -Because 'die ResourceID geht erst nach vollstaendig angenommener Provenienz'
            $update = @($script:Portal.Posts | Where-Object { $_.Action -eq 'updateDevice' })[0].Data
            $update.deviceResourceID | Should -Be '16777301'
            $update.rollout_revision | Should -Be 3
            $update.transfer_generation | Should -Be 0 -Because 'null ist ein gueltiger Zaehlerstand'
            Get-OwnedIds $script:Vm1 | Should -Be @('C-M1', 'C-OS', 'C-P1')
            Get-JournalEntries | Should -Be @()
            (Get-FinalReport).outcome | Should -Be 'ok'
        }

        It 'meldet die Provenienz im selben Lauf mit allen vier Feldern und gibt die VM frei (AU14, B1)' {
            # Unter Windows PowerShell 5.1 lieferte Select-Object auf den
            # Hashtabellen des Berichts nur Nullwerte; der Server lehnte mit 400 ab.
            (Invoke-SyncRun).Message | Should -Be ''

            $reports = @($script:Portal.Posts | Where-Object { $_.Action -eq 'reportMembership' })
            $reports | Should -HaveCount 1
            @($reports[0].Data.memberships | ForEach-Object { '{0}|{1}|{2}|{3}' -f $_.collection_id, $_.collection_name, $_.type, $_.change } | Sort-Object) |
                Should -Be @('C-M1|Mission1|mission|added', 'C-OS|OS-A|os|added', 'C-P1|PKG-1|package|added')
            @($reports[0].Data.memberships | ForEach-Object { @($_.PSObject.Properties.Name | Sort-Object) -join ',' } | Select-Object -Unique) |
                Should -Be @('change,collection_id,collection_name,type') -Because 'die Betriebsnummer des Journals bleibt lokal'
            $script:VsEvents | Should -Contain 'updateDevice 1'
            Get-QueueIds | Should -Be @()
            Get-OwnedIds $script:Vm1 | Should -Be @('C-M1', 'C-OS', 'C-P1')
            Get-JournalEntries | Should -Be @()
            (Get-FinalReport).outcome | Should -Be 'ok'
        }

        It 'stoesst das Update je Collection ueber die CollectionID an, auch fuer entfernte Regeln (AU14)' {
            $script:Portal.Queue = @($script:Vm2)
            (Invoke-SyncRun).Message | Should -Be ''
            @($script:VsEvents | Where-Object { $_ -like 'collupdate *' } | Sort-Object) | Should -Be @('collupdate C-ALT', 'collupdate C-M1', 'collupdate C-P1')
        }

        It 'meldet ein gescheitertes Collection-Update mit dem Collectionnamen und gibt die VM trotzdem frei (AU14)' {
            $script:CmFault = @{ Op = 'collupdate'; Target = 'C-OS'; Kind = 'error' }
            (Invoke-SyncRun).Message | Should -Be ''
            @($script:VsEvents | Where-Object { $_ -like 'collupdate *' } | Sort-Object) | Should -Be @('collupdate C-M1', 'collupdate C-OS', 'collupdate C-P1')
            $script:VsEvents | Should -Contain 'updateDevice 1'
            $report = Get-FinalReport
            $report.outcome | Should -Be 'warning'
            $report.summary.data_warnings | Should -Be 1
            $report.detail | Should -BeLike '*collection_update_failed*OS-A*'
            @($script:SyncLog | Where-Object { $_.Level -eq 'WARN' -and $_.Message -like '*Collection-Update fuer C-OS nicht angestossen*eingespielt: collupdate*' }) | Should -HaveCount 1
        }

        It 'entfernt nur die eigene, nicht mehr gewuenschte Regel und laesst fremde und manuelle stehen' {
            $script:Portal.Queue = @($script:Vm2)
            (Invoke-SyncRun).Message | Should -Be ''
            Get-RuleChanges | Should -Be @('add C-M1', 'add C-P1', 'remove C-ALT')
            (@($script:VsEvents) -join '|') | Should -Match ([regex]::Escape('C-ALT:removed:intent|remove C-ALT|'))
            Get-Rules | Should -Be @('C-FREMD|16777202', 'C-M1|16777202', 'C-OS|16777202', 'C-P1|16777202')
            if (@($script:Portal.Queue).Count -gt 0) { Invoke-SyncUntilEmpty; Get-AllRuleChanges | Should -Be @() }
            Get-OwnedIds $script:Vm2 | Should -Be @('C-M1', 'C-P1') -Because 'die von Hand gesetzte OS-Regel wird nicht beansprucht'
            Get-QueueIds | Should -Be @()
            (Get-FinalReport).outcome | Should -Be 'ok'
        }

        It 'fragt MECM bei leerer Warteschlange nicht ab' {
            $script:Portal.Queue = @()
            (Invoke-SyncRun).Message | Should -Be ''
            @($script:VsEvents) | Should -Be @('getDeviceList')
            (Get-FinalReport).outcome | Should -Be 'ok'
        }

        It 'zieht die Provenienz einer in MECM verschwundenen Regel zurueck, ohne MECM anzufassen' {
            $script:Vm2.owned_collections += @((New-OwnedRule 'C-WEG' 'Weg' 'package'))
            $script:Portal.Queue = @($script:Vm2)
            Invoke-SyncUntilEmpty
            Get-AllRuleChanges | Should -Not -Contain 'remove C-WEG'
            Get-OwnedIds $script:Vm2 | Should -Be @('C-M1', 'C-P1')
        }
    }

    Context 'Abbruch mitten in den Mitgliedschaften' {
        It 'haelt die VM nach einem gescheiterten Add fest und setzt im Folgelauf nur die fehlende Regel' {
            $script:CmFault = @{ Op = 'add'; Target = 'C-OS'; Kind = 'error' }

            (Invoke-SyncRun).Message | Should -Be ''

            $script:VsEvents | Should -Not -Contain 'updateDevice 1'
            Get-QueueIds | Should -Be @(1)
            Get-JournalEntries | Should -Contain 'C-OS:added:uncertain'
            Get-OwnedIds $script:Vm1 | Should -Not -Contain 'C-OS' -Because 'nur Bestaetigtes wird gemeldet'
            $report = Get-FinalReport
            $report.outcome | Should -Be 'warning'
            $report.error_category | Should -Be 'partial_failure'
            $report.detail | Should -BeLike '*collection_assign_failed*'
            $report.summary.item_failures | Should -BeGreaterThan 0

            $script:CmFault = @{ Op = ''; Target = ''; Kind = '' }
            Invoke-SyncUntilEmpty
            Get-AllRuleChanges | Should -Be @('add C-OS')
            @($script:AllEvents | Where-Object { $_ -like 'import *' }) | Should -Be @()
            Get-Rules | Where-Object { $_ -like '*16777301' } | Should -Be @('C-M1|16777301', 'C-OS|16777301', 'C-P1|16777301')
            $script:OwnedAtUpdate | Should -Be @('C-M1', 'C-OS', 'C-P1')
            Get-JournalEntries | Should -Be @()
            (Get-FinalReport).outcome | Should -Be 'ok'
        }

        It 'beansprucht ein Add nicht, das einen Fehler meldete und doch wirkte' {
            $script:CmFault = @{ Op = 'add'; Target = 'C-OS'; Kind = 'wirksam' }
            (Invoke-SyncRun).Message | Should -Be ''
            Get-JournalEntries | Should -Contain 'C-OS:added:uncertain'
            Get-QueueIds | Should -Be @(1)

            $script:CmFault = @{ Op = ''; Target = ''; Kind = '' }
            Invoke-SyncUntilEmpty
            Get-AllRuleChanges | Should -Be @()
            Get-OwnedIds $script:Vm1 | Should -Be @('C-M1', 'C-P1')
            Get-JournalEntries | Should -Be @()
        }

        It 'behaelt Regel und Provenienz nach einem gescheiterten Remove und entfernt im Folgelauf genau einmal' {
            $script:Portal.Queue = @($script:Vm2)
            $script:CmFault = @{ Op = 'remove'; Target = 'C-ALT'; Kind = 'error' }
            (Invoke-SyncRun).Message | Should -Be ''
            Get-Rules | Should -Contain 'C-ALT|16777202'
            Get-OwnedIds $script:Vm2 | Should -Contain 'C-ALT'
            Get-JournalEntries | Should -Contain 'C-ALT:removed:uncertain'
            Get-QueueIds | Should -Be @(2)
            (Get-FinalReport).detail | Should -BeLike '*collection_remove_failed*'

            $script:CmFault = @{ Op = ''; Target = ''; Kind = '' }
            Invoke-SyncUntilEmpty
            Get-AllRuleChanges | Should -Be @('remove C-ALT')
            Get-OwnedIds $script:Vm2 | Should -Be @('C-M1', 'C-P1')
        }

        It 'wiederholt ein Remove nicht, das einen Fehler meldete und doch wirkte' {
            $script:Portal.Queue = @($script:Vm2)
            $script:CmFault = @{ Op = 'remove'; Target = 'C-ALT'; Kind = 'wirksam' }
            (Invoke-SyncRun).Message | Should -Be ''
            Get-QueueIds | Should -Be @(2)

            $script:CmFault = @{ Op = ''; Target = ''; Kind = '' }
            Invoke-SyncUntilEmpty
            Get-AllRuleChanges | Should -Be @()
            Get-OwnedIds $script:Vm2 | Should -Be @('C-M1', 'C-P1')
        }

        It 'setzt die Regel nicht, wenn ihr Journaleintrag nicht geschrieben werden kann (<Change>)' -ForEach @(
            @{ Change = 'added'; Fault = '*C-P1:added:intent*'; Forbidden = 'add C-P1' }
            @{ Change = 'removed'; Fault = '*C-ALT:removed:intent*'; Forbidden = 'remove C-ALT' }
        ) {
            $script:Portal.Queue = @($script:Vm2)
            $script:JournalFault = $Fault
            (Invoke-SyncRun).Message | Should -Be ''
            Get-RuleChanges | Should -Not -Contain $Forbidden
            Get-QueueIds | Should -Be @(2)

            $script:JournalFault = ''
            Invoke-SyncUntilEmpty
            Get-AllRuleChanges | Should -Be @($Forbidden)
        }

        It 'meldet eine Regel nicht, deren Bestaetigung nicht ins Journal kam' {
            $script:JournalFault = '*C-OS:added:remote_confirmed*'
            (Invoke-SyncRun).Message | Should -Be ''
            Get-OwnedIds $script:Vm1 | Should -Not -Contain 'C-OS'
            Get-QueueIds | Should -Be @(1)
            Get-JournalEntries | Should -Contain 'C-OS:added:uncertain'
            $reported = @($script:Portal.Posts | Where-Object { $_.Action -eq 'reportMembership' } | ForEach-Object { @($_.Data.memberships).Count })
            $reported | Should -Be @(2)
        }

        It 'meldet die ResourceID nicht, wenn die einzige Operation des Laufs scheitert (<Change>)' -ForEach @(
            @{ Change = 'added'; Rules = @('C-OS|16777202', 'C-M1|16777202'); Fault = @{ Op = 'add'; Target = 'C-P1'; Kind = 'error' }; Owned = $false; Cause = '*collection_assign_failed*' }
            @{ Change = 'removed'; Rules = @('C-OS|16777202', 'C-M1|16777202', 'C-P1|16777202', 'C-ALT|16777202'); Fault = @{ Op = 'remove'; Target = 'C-ALT'; Kind = 'error' }; Owned = $true; Cause = '*collection_remove_failed*' }
        ) {
            $script:Site.Rules = @{}
            foreach ($rule in $Rules) { $script:Site.Rules[$rule] = $true }
            if (-not $Owned) { $script:Vm2.owned_collections = @() }
            $script:Portal.Queue = @($script:Vm2)
            $script:CmFault = $Fault
            (Invoke-SyncRun).Message | Should -Be ''
            @($script:VsEvents | Where-Object { $_ -match '^(reportMembership|updateDevice)' }) | Should -Be @()
            Get-QueueIds | Should -Be @(2)
            (Get-FinalReport).detail | Should -BeLike $Cause
        }

        It 'bleibt stehen, wenn die Provenienz-Meldung scheitert (<Kind>), und holt sie im Folgelauf nach' -ForEach @(
            @{ Kind = 'transport'; Cause = '*membership_report_failed*' }
            @{ Kind = '500'; Cause = '*membership_report_failed*' }
            @{ Kind = '400'; Cause = '*membership_report_failed*' }
            @{ Kind = 'stumm'; Cause = '*membership_report_failed*' }
            @{ Kind = 'quittungverloren'; Cause = '*membership_report_failed*' }
        ) {
            $script:PortalFault = @{ Action = 'reportMembership'; Kind = $Kind }
            (Invoke-SyncRun).Message | Should -Be ''
            $script:VsEvents | Should -Not -Contain 'updateDevice 1'
            Get-JournalEntries | Should -Be @('C-M1:added:remote_confirmed', 'C-OS:added:remote_confirmed', 'C-P1:added:remote_confirmed')
            (Get-FinalReport).detail | Should -BeLike $Cause

            $script:PortalFault = @{ Action = ''; Kind = '' }
            (Invoke-SyncRun).Message | Should -Be ''
            Get-RuleChanges | Should -Be @()
            Get-OwnedIds $script:Vm1 | Should -Be @('C-M1', 'C-OS', 'C-P1')
            Get-JournalEntries | Should -Be @()
            Get-QueueIds | Should -Be @(1) -Because 'der Nachholer plant nicht; erst der naechste Lauf meldet die ResourceID'
            (Invoke-SyncRun).Message | Should -Be ''
            Get-RuleChanges | Should -Be @()
            Get-QueueIds | Should -Be @()
        }

        It 'meldet nach 409 weder ResourceID noch die alte Provenienz nach' {
            $script:PortalFault = @{ Action = 'reportMembership'; Kind = '409' }
            (Invoke-SyncRun).Message | Should -Be ''
            (Get-FinalReport).detail | Should -BeLike '*stale_rollout_revision*'
            $script:VsEvents | Should -Not -Contain 'updateDevice 1'

            # Das Portal hat die VM inzwischen neu ausgerollt.
            $script:PortalFault = @{ Action = ''; Kind = '' }
            $script:Vm1.rollout_revision = 4
            (Invoke-SyncRun).Message | Should -Be ''
            Get-RuleChanges | Should -Be @()
            Get-OwnedIds $script:Vm1 | Should -Be @()
            Get-JournalEntries | Should -Be @()
        }

        It 'aendert nach einer gescheiterten ResourceID-Meldung (<Kind>) im Folgelauf keine Regel mehr' -ForEach @(
            @{ Kind = 'transport'; Cause = '*resource_update_failed*' }
            @{ Kind = '409'; Cause = '*stale_rollout_revision*' }
            @{ Kind = 'stumm'; Cause = '*resource_update_failed*' }
        ) {
            $script:PortalFault = @{ Action = 'updateDevice'; Kind = $Kind }
            Invoke-SyncUntil -Condition { $script:VsEvents -contains 'updateDevice 1' }
            $report = Get-FinalReport
            $report.detail | Should -BeLike $Cause
            $report.outcome | Should -Be 'warning'
            $report.summary.resource_update_failures | Should -Be 1
            Get-QueueIds | Should -Be @(1)

            $script:PortalFault = @{ Action = ''; Kind = '' }
            (Invoke-SyncRun).Message | Should -Be ''
            Get-Mutations | Should -Be @()
            Get-QueueIds | Should -Be @()
        }
    }

    Context 'Abbruch bei Import und Provider' {
        It 'weist nach einem gescheiterten Import nichts zu und bearbeitet die naechste VM' {
            $script:Portal.Queue = @($script:Vm1, $script:Vm2)
            $script:CmFault = @{ Op = 'import'; Target = 'SRV1'; Kind = 'error' }
            (Invoke-SyncRun).Message | Should -Be ''
            (Get-FinalReport).detail | Should -BeLike '*device_import_failed*'
            (Get-FinalReport).summary.imported | Should -Be 0
            @(Get-Rules | Where-Object { $_ -notlike '*16777202' }) | Should -Be @()
            Get-RuleChanges | Should -Contain 'remove C-ALT'
            if (@($script:Portal.Queue).Count -gt 1) { Invoke-SyncUntil -Condition { @($script:Portal.Queue).Count -eq 1 } }
            Get-QueueIds | Should -Be @(1)
        }

        It 'uebernimmt einen Import, der einen Fehler meldete, aber eindeutig da ist' {
            $script:CmFault = @{ Op = 'import'; Target = 'SRV1'; Kind = 'wirksam' }
            Invoke-SyncUntilEmpty
            @($script:AllEvents | Where-Object { $_ -like 'import *' }) | Should -HaveCount 1
            @($script:Portal.Posts | Where-Object { $_.Action -eq 'updateDevice' })[0].Data.deviceResourceID | Should -Be '16777301'
        }

        It 'bricht den Lauf beim gescheiterten Nachlesen ab und importiert im Folgelauf nicht erneut' {
            $script:Portal.Queue = @($script:Vm1, $script:Vm2)
            $script:CmFault = @{ Op = 'nachlesen'; Target = ''; Kind = 'error' }
            (Invoke-SyncRun).Message | Should -Be ''
            $report = Get-FinalReport
            $report.outcome | Should -Be 'fail'
            $report.error_category | Should -Be 'mecm_unavailable'
            Get-RuleChanges | Should -Be @()
            $script:Sleeps[-1] | Should -Be 30
            Get-QueueIds | Should -Be @(1, 2)

            $script:CmFault = @{ Op = ''; Target = ''; Kind = '' }
            Invoke-SyncUntilEmpty
            @($script:AllEvents | Where-Object { $_ -like 'import *' }) | Should -Be @()
        }

        It 'haelt den ganzen Lauf an, wenn das Journal mitten im Lauf unlesbar wird, und startet danach nicht mehr' {
            $script:Portal.Queue = @($script:Vm2)
            $script:OnCollections = { [System.IO.File]::WriteAllText($script:JournalPath, '{kaputt') }
            (Invoke-SyncRun).Message | Should -Be ''
            $report = Get-FinalReport
            $report.outcome | Should -Be 'fail'
            $report.error_category | Should -Be 'journal_blocked'
            Get-Mutations | Should -Be @()

            $script:OnCollections = $null
            $second = Invoke-SyncRun
            $second.Message | Should -BeLike '*Quarantaenedatei*'
            @($script:VsEvents) | Should -Be @()
        }

        It 'faengt sich im selben Prozess: 30 s Pause, ab dem dritten Fehler 60 s und neue Site-Anmeldung' {
            $script:Portal.Queue = @($script:Vm2)
            $script:CmFault = @{ Op = 'inventur'; Target = ''; Kind = 'error' }
            $script:VsCyclesLeft = 0
            $script:HealAfter = 3
            $standIns = $script:StandIns.Clone()
            $standIns['Start-Sleep'] = { param($Seconds) [void]$script:Sleeps.Add([int]$Seconds); if ($script:Sleeps.Count -eq $script:HealAfter) { $script:CmFault = @{ Op = ''; Target = ''; Kind = '' } } }
            $original = $script:StandIns
            $script:StandIns = $standIns
            try { $result = Invoke-SyncRun -Cycles 6 } finally { $script:StandIns = $original }
            $result.Message | Should -Be ''
            @($script:Sleeps) | Should -Be @(30, 30, 60, 10, 10, 10)
            @($script:VsEvents | Where-Object { $_ -eq 'site' }) | Should -HaveCount 2
            @($script:Portal.Runs | Where-Object { $_.event -eq 'completed' } | Select-Object -First 3 | ForEach-Object { $_.outcome }) | Should -Be @('fail', 'fail', 'fail')
            @($script:Portal.Runs | Where-Object { $_.event -eq 'completed' })[-1].outcome | Should -Be 'ok'
            @($script:Portal.Runs | ForEach-Object { $_.run_id } | Select-Object -Unique) | Should -HaveCount 6
            Get-QueueIds | Should -Be @()
        }
    }

    Context 'Verweigerung vor der ersten Aenderung' {
        It 'aendert an der gesperrten VM nichts und bearbeitet die andere: <Cause>' -ForEach @(
            @{ Cause = 'mac_conflict'; Prepare = { $script:Site.Devices += @(@{ Name = 'ANDERS'; MACAddress = '00:50:56:AA:BB:01'; ResourceID = '16777999' }) } }
            @{ Cause = 'device_identity_ambiguous'; Prepare = { $script:Site.Devices += @(@{ Name = 'SRV1'; MACAddress = '00:50:56:AA:BB:01'; ResourceID = '16777998' }, @{ Name = 'SRV1'; MACAddress = '00:50:56:AA:BB:01'; ResourceID = '16777999' }) } }
            @{ Cause = 'previous_resource_present'; Prepare = { $script:Vm1.previous_resource_id = '16777202' } }
            @{ Cause = 'resource_id_missing'; Prepare = { $script:Vm1.mecm_id = '16777777' } }
            @{ Cause = 'resource_mac_conflict'; Prepare = { $script:Vm1.mecm_id = '16777777'; $script:Site.Devices += @(@{ Name = 'SRV1'; MACAddress = '00:50:56:AA:BB:99'; ResourceID = '16777777' }) } }
            @{ Cause = 'device_name_invalid'; Prepare = { $script:Vm1.vm_hostname = 'SRV 1?' } }
            @{ Cause = 'mission_missing'; Prepare = { $script:Vm1.mission = $null } }
            @{ Cause = 'mac_missing'; Prepare = { $script:Vm1.interfaces = @([pscustomobject]@{ vlan = 'LAN'; mac = '00:50:56:AA:BB:01' }) } }
            @{ Cause = 'pxe_nic_ambiguous'; Prepare = { $script:Vm1.interfaces = @([pscustomobject]@{ vlan = 'WDS'; mac = '00:50:56:AA:BB:01' }, [pscustomobject]@{ vlan = 'WDS'; mac = '00:50:56:AA:BB:99' }) } }
        ) {
            $script:Portal.Queue = @($script:Vm1, $script:Vm2)
            & $Prepare
            (Invoke-SyncRun).Message | Should -Be ''
            (Get-FinalReport).detail | Should -BeLike "*$Cause*"
            (Get-FinalReport).outcome | Should -Be 'warning'
            @($script:VsEvents | Where-Object { $_ -match '^(import|reportMembership 1|updateDevice 1)' }) | Should -Be @()
            @(Get-Rules | Where-Object { $_ -notlike '*16777202' }) | Should -Be @()
            Get-Rules | Should -Be @('C-FREMD|16777202', 'C-M1|16777202', 'C-OS|16777202', 'C-P1|16777202')
            if (@($script:Portal.Queue).Count -gt 1) {
                Invoke-SyncUntil -Condition { @($script:Portal.Queue).Count -eq 1 }
                @($script:AllEvents | Where-Object { $_ -match '^(import|reportMembership 1|updateDevice 1)' }) | Should -Be @()
            }
            Get-QueueIds | Should -Be @(1)
        }

        It 'aendert an VM 2 keine Regel und meldet nichts: <Cause>, <Case>' -ForEach @(
            @{ Cause = 'membership_provenance_invalid'; Case = 'Provenienz ohne Typ'; Prepare = { $script:Vm2.owned_collections = @((New-OwnedRule 'C-ALT' 'Altpaket' 'unbekannt')) } }
            @{ Cause = 'membership_provenance_invalid'; Case = 'Provenienz ohne ID'; Prepare = { $script:Vm2.owned_collections = @((New-OwnedRule '' 'Altpaket' 'package')) } }
            @{ Cause = 'membership_identity_ambiguous'; Case = 'Paket und Mission gleich benannt'; Prepare = { $script:Vm2.packages = @([pscustomobject]@{ package_name = 'Mission1' }) } }
            @{ Cause = 'membership_identity_ambiguous'; Case = 'Collectionname mehrfach in MECM'; Prepare = { $script:Site.Collections += @(@{ Name = 'PKG-1'; CollectionID = 'C-P1B' }) } }
            @{ Cause = 'membership_query_failed'; Case = 'gewuenschte Mitgliedschaft nicht lesbar'; Prepare = { $script:CmFault = @{ Op = 'regellesen'; Target = 'C-P1'; Kind = 'error' } } }
            @{ Cause = 'membership_query_failed'; Case = 'eigene Mitgliedschaft nicht lesbar'; Prepare = { $script:CmFault = @{ Op = 'regellesen'; Target = 'C-ALT'; Kind = 'error' } } }
        ) {
            $script:Portal.Queue = @($script:Vm2)
            & $Prepare
            $before = @(Get-Rules)
            (Invoke-SyncRun).Message | Should -Be ''
            (Get-FinalReport).detail | Should -BeLike "*$Cause*"
            Get-Mutations | Should -Be @()
            @($script:VsEvents | Where-Object { $_ -match '^(reportMembership|updateDevice|journal)' }) | Should -Be @()
            Get-Rules | Should -Be $before
            Get-QueueIds | Should -Be @(2)
        }

        It 'fuehrt trotz fehlender Paket-Collection keine ResourceID-Meldung aus' {
            $script:Vm2.packages = @([pscustomobject]@{ package_name = 'Fehlt' })
            $script:Vm2.owned_collections = @()
            $script:Site.Rules = @{ 'C-OS|16777202' = $true; 'C-M1|16777202' = $true }
            $script:Portal.Queue = @($script:Vm2)
            (Invoke-SyncRun).Message | Should -Be ''
            (Get-FinalReport).detail | Should -BeLike '*collection_missing*'
            $script:VsEvents | Should -Not -Contain 'updateDevice 2'
            Get-QueueIds | Should -Be @(2)
        }

        It 'aendert in MECM nichts, wenn <Case>' -ForEach @(
            @{ Case = 'die Geraeteliste nicht erreichbar ist'; Category = 'portal_unreachable'; Prepare = { $script:PortalFault = @{ Action = 'getDeviceList'; Kind = 'transport' } } }
            @{ Case = 'das Portal die Geraeteliste ablehnt'; Category = 'portal_rejected'; Prepare = { $script:PortalFault = @{ Action = 'getDeviceList'; Kind = '500' } } }
            @{ Case = 'die Site nicht erreichbar ist'; Category = 'mecm_unavailable'; Prepare = { $script:Site.Code = $null } }
            @{ Case = 'die Geraeteinventur scheitert'; Category = 'mecm_unavailable'; Prepare = { $script:CmFault = @{ Op = 'inventur'; Target = ''; Kind = 'error' } } }
            @{ Case = 'die Task-Sequence-Abfrage scheitert'; Category = 'mecm_unavailable'; Prepare = { $script:CmFault = @{ Op = 'tasksequences'; Target = ''; Kind = 'error' } } }
            @{ Case = 'die Collection-Abfrage scheitert'; Category = 'mecm_unavailable'; Prepare = { $script:CmFault = @{ Op = 'collections'; Target = ''; Kind = 'error' } } }
        ) {
            $script:Portal.Queue = @($script:Vm1, $script:Vm2)
            & $Prepare
            (Invoke-SyncRun).Message | Should -Be ''
            $report = Get-FinalReport
            $report.outcome | Should -Be 'fail'
            $report.error_category | Should -Be $Category
            Get-Mutations | Should -Be @()
            @($script:VsEvents | Where-Object { $_ -match '^(reportMembership|updateDevice)' }) | Should -Be @()
            Get-QueueIds | Should -Be @(1, 2)
        }

        It 'startet nicht, wenn <Case>' -ForEach @(
            @{ Case = 'eine zweite Instanz die Sperre haelt'; Message = '*nicht sperrbar*'; Prepare = { $script:Held = [System.IO.File]::Open($script:JournalPath + '.lock', 'OpenOrCreate', 'ReadWrite', 'None') } }
            @{ Case = 'das Journal unlesbar ist'; Message = '*unlesbar und wurde quarantiniert*'; Prepare = { [System.IO.File]::WriteAllText($script:JournalPath, '{kaputt') } }
            @{ Case = 'eine Quarantaenedatei offen ist'; Message = '*ungeklaerte Quarantaenedatei*'; Prepare = { [System.IO.File]::WriteAllText($script:JournalPath + '.quarantine.20261201000000.' + ('a' * 32) + '.json', '{}') } }
        ) {
            $script:Portal.Queue = @($script:Vm1, $script:Vm2)
            $script:Held = $null
            & $Prepare
            try { $result = Invoke-SyncRun } finally { if ($null -ne $script:Held) { $script:Held.Dispose() } }
            $result.Message | Should -BeLike $Message
            @($script:VsEvents) | Should -Be @() -Because 'weder Portal noch MECM werden angesprochen'
            $script:Portal.Runs | Should -HaveCount 0
        }
    }
}
