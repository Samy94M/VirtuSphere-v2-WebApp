# AU11, T-02: client_VMDisksOnline.ps1 laeuft vollstaendig gegen Platten im
# Speicher. Echt laufen der ganze Skriptrumpf, das Registry-Journal (in einem
# Wegwerfschluessel unter HKCU), die Identitaets- und Snapshotfunktionen aus
# Client-Common. Stellvertreter sind die Storage-Cmdlets, CIM, Portal und
# Phasenmeldung.
#
# Die Stellvertreter melden Fehler wie die echten Cmdlets nicht-terminierend
# (Write-Error): fehlt im Skript ein -ErrorAction Stop, laeuft der Fall weiter
# und wird rot. "still" heisst: das Cmdlet kommt ohne Fehler zurueck, hat aber
# nichts getan.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.ClientDiskExecution.Tests.ps1

BeforeDiscovery {
    $script:OnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT

    # Jeder Schritt an einer neuen RAW-Platte: Fehler oder stille Wirkungslosigkeit,
    # der Journalstand danach und die zerstoerenden Schritte, die schon liefen.
    $script:RawFaults = @(
        @{ Step = 'readonly';   Kind = 'error'; State = 'intent';      Done = @();                             Message = '*eingespielt: readonly*' }
        @{ Step = 'readonly';   Kind = 'still'; State = 'intent';      Done = @();                             Message = '*nach Set-Disk weiterhin schreibgeschuetzt*' }
        @{ Step = 'online';     Kind = 'error'; State = 'intent';      Done = @();                             Message = '*eingespielt: online*' }
        @{ Step = 'online';     Kind = 'still'; State = 'intent';      Done = @();                             Message = '*nach Set-Disk weiterhin offline*' }
        @{ Step = 'initialize'; Kind = 'error'; State = 'online';      Done = @();                             Message = '*eingespielt: initialize*' }
        @{ Step = 'initialize'; Kind = 'still'; State = 'online';      Done = @();                             Message = "*erwartet RAW/GPT, fand aber 'RAW'*" }
        @{ Step = 'partition';  Kind = 'error'; State = 'initialized'; Done = @('initialize');                 Message = '*eingespielt: partition*' }
        @{ Step = 'letter';     Kind = 'error'; State = 'partitioned'; Done = @('initialize', 'partition');    Message = '*eingespielt: letter*' }
        @{ Step = 'letter';     Kind = 'still'; State = 'partitioned'; Done = @('initialize', 'partition');    Message = '*hat keinen Laufwerksbuchstaben*' }
        @{ Step = 'format';     Kind = 'error'; State = 'partitioned'; Done = @('initialize', 'partition');    Message = '*eingespielt: format*' }
        @{ Step = 'format';     Kind = 'still'; State = 'partitioned'; Done = @('initialize', 'partition');    Message = '*Formatierung unvollstaendig oder fremd*' }
    )
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'VirtuSphere.ScriptExecution.ps1')
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:ClientsDir = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'clients'
    $script:DiskScript = Join-Path $script:ClientsDir 'client_VMDisksOnline.ps1'
    $script:Libraries = @((Join-Path $script:ClientsDir 'VirtuSphere-Client-Common.ps1'))
    $script:Gb = 1073741824L
    $script:BasicData = '{EBD0A0A2-B9E5-4433-87C0-68B6B72699C7}'

    function New-TestDisk {
        param([int]$Number, [long]$SizeGb, [string]$UniqueId = '', [string]$Status = 'Offline', [bool]$ReadOnly = $false, [string]$Style = 'RAW',
            [bool]$Boot = $false, [bool]$Clustered = $false, [object[]]$Partitions = @())
        return @{
            Number = $Number; Size = $SizeGb * $script:Gb; UniqueId = $UniqueId; Status = $Status; ReadOnly = $ReadOnly; Style = $Style
            Boot = $Boot; Clustered = $Clustered; Partitions = (New-Object System.Collections.ArrayList (, $Partitions))
        }
    }
    function New-TestPartition {
        param([int]$Number = 1, [string]$GptType = $script:BasicData, [string]$Type = 'Basic', [string]$Letter = '', [string]$FileSystem = '', [string]$Label = '', [bool]$Boot = $false)
        return @{ Number = $Number; GptType = $GptType; Type = $Type; Letter = $Letter; FileSystem = $FileSystem; Label = $Label; Boot = $Boot; Offset = 1048576L * $Number }
    }
    function Get-DiskView {
        # Eine Kopie: das Skript haelt Objekte, die nach einem Schritt veraltet sind.
        param($Disk)
        return [pscustomobject]@{
            Number = $Disk.Number; Size = $Disk.Size; UniqueId = $Disk.UniqueId; SerialNumber = ''; LocationPath = ''
            OperationalStatus = $Disk.Status; IsReadOnly = $Disk.ReadOnly; PartitionStyle = $Disk.Style
            IsBoot = $Disk.Boot; IsSystem = $Disk.Boot; IsClustered = $Disk.Clustered
        }
    }
    function Get-PartitionView {
        param($Disk, $Partition)
        return [pscustomobject]@{
            DiskNumber = $Disk.Number; PartitionNumber = $Partition.Number; GptType = $Partition.GptType; Type = $Partition.Type
            DriveLetter = $(if ($Partition.Letter) { [char]$Partition.Letter } else { $null }); Offset = $Partition.Offset; IsBoot = $Partition.Boot
        }
    }
    function Find-TestDisk { param([int]$Number) return @($script:Disks | Where-Object { $_.Number -eq $Number })[0] }
    function Find-TestPartition {
        param([int]$DiskNumber, [int]$Number)
        return @((Find-TestDisk $DiskNumber).Partitions | Where-Object { $_.Number -eq $Number })[0]
    }
    # Ein Schritt am Datentraeger: Ereignis, Schutz der Systemplatte, eingespielter Fehler.
    function Test-DiskStep {
        param([Parameter(Mandatory)][string]$Step, [int]$DiskNumber)
        if ((Find-TestDisk $DiskNumber).Boot) { $script:SystemDiskTouched = $true; throw ('Systemplatte veraendert: {0}' -f $Step) }
        Add-VsEvent ('{0} {1}' -f $Step, $DiskNumber)
        if ($script:Fault.Step -eq $Step -and $script:Fault.Disk -eq $DiskNumber) { return $script:Fault.Kind }
        return ''
    }

    $script:StandIns = @{
        'Write-VsClientLog' = { param([Parameter(Position = 0)][string]$Message, [string]$Level = 'INFO', [string]$Context = '-') [void]$script:ClientLog.Add([pscustomobject]@{ Level = $Level; Message = $Message }) }
        'Initialize-VsClientLog' = { param($Component) }
        'Send-VsPhase' = { param($Mac, $Phase, $PhaseEvent, $Detail) [void]$script:Phases.Add(('{0} {1}' -f $Phase, $PhaseEvent)); $script:PhaseDetail = [string]$Detail; Add-VsEvent ('phase {0}' -f $PhaseEvent) }
        'Start-Sleep' = { param($Seconds) }
        'Resolve-VsApi' = { $script:Portal.Api }
        'Get-VsApiScheme' = { 'http' }
        'Invoke-RestMethod' = { [CmdletBinding()] param($Uri, $TimeoutSec) Add-VsEvent 'portal'; $script:Portal.Answer }
        'Get-CimInstance' = {
            [CmdletBinding()] param($ClassName, $Filter)
            if ($ClassName -ne 'Win32_DiskDrive') { throw "unerwartete CIM-Klasse $ClassName" }
            foreach ($disk in $script:Disks) { [pscustomobject]@{ Index = $disk.Number; SCSIPort = 2; SCSIBus = 0; SCSITargetId = $disk.Number; SCSILogicalUnit = 0 } }
        }
        'Get-Disk' = {
            [CmdletBinding()] param([int]$Number = -1)
            if ($script:Fault.Step -eq 'get-disk') { Write-Error 'eingespielt: get-disk'; return }
            foreach ($disk in $script:Disks) { if ($Number -lt 0 -or $disk.Number -eq $Number) { Get-DiskView $disk } }
        }
        'Set-Disk' = {
            [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject, [int]$Number = -1, $IsReadOnly, $IsOffline)
            process {
                $target = if ($null -ne $InputObject) { [int]$InputObject.Number } else { $Number }
                if ($PSBoundParameters.ContainsKey('IsReadOnly') -and $PSBoundParameters.ContainsKey('IsOffline')) { throw 'IsReadOnly und IsOffline liegen in getrennten Parametersaetzen' }
                $step = if ($PSBoundParameters.ContainsKey('IsReadOnly')) { 'readonly' } else { 'online' }
                if ($PSBoundParameters[$(if ($step -eq 'readonly') { 'IsReadOnly' } else { 'IsOffline' })]) { throw 'nur die Richtung online/beschreibbar ist erlaubt' }
                $fault = Test-DiskStep -Step $step -DiskNumber $target
                if ($fault -eq 'error') { Write-Error "eingespielt: $step"; return }
                if ($fault -eq 'still') { return }
                $disk = Find-TestDisk $target
                if ($step -eq 'readonly') { $disk.ReadOnly = $false } else { $disk.Status = 'Online' }
            }
        }
        'Initialize-Disk' = {
            [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject, $PartitionStyle, [bool]$Confirm = $true)
            process {
                if ($Confirm) { throw 'Initialize-Disk ohne -Confirm:$false haengt unter SYSTEM' }
                $fault = Test-DiskStep -Step 'initialize' -DiskNumber $InputObject.Number
                if ($fault -eq 'error') { Write-Error 'eingespielt: initialize'; return }
                if ($fault -eq 'still') { return }
                $disk = Find-TestDisk $InputObject.Number
                if ($disk.Style -ne 'RAW' -or $disk.Status -ne 'Online' -or $disk.ReadOnly) { Write-Error 'Initialize-Disk: Platte nicht RAW, online und beschreibbar'; return }
                $disk.Style = $PartitionStyle
            }
        }
        'New-Partition' = {
            [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject, [switch]$AssignDriveLetter, [switch]$UseMaximumSize)
            process {
                $fault = Test-DiskStep -Step 'partition' -DiskNumber $InputObject.Number
                if ($fault -eq 'error') { Write-Error 'eingespielt: partition'; return }
                $disk = Find-TestDisk $InputObject.Number
                $partition = New-TestPartition -Number 2 -Letter $(if ($script:NoDriveLetter) { '' } else { [string][char](67 + $disk.Number) })
                [void]$disk.Partitions.Add($partition)
                Get-PartitionView $disk $partition
            }
        }
        'Get-Partition' = {
            [CmdletBinding()] param([int]$DiskNumber = -1, [int]$PartitionNumber = -1, $DriveLetter)
            foreach ($disk in $script:Disks) {
                foreach ($partition in @($disk.Partitions)) {
                    if ($DiskNumber -ge 0 -and $disk.Number -ne $DiskNumber) { continue }
                    if ($PartitionNumber -ge 0 -and $partition.Number -ne $PartitionNumber) { continue }
                    if ($null -ne $DriveLetter -and [string]$partition.Letter -ne [string]$DriveLetter) { continue }
                    Get-PartitionView $disk $partition
                }
            }
        }
        'Add-PartitionAccessPath' = {
            [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject, [switch]$AssignDriveLetter)
            process {
                $fault = Test-DiskStep -Step 'letter' -DiskNumber $InputObject.DiskNumber
                if ($fault -eq 'error') { Write-Error 'eingespielt: letter'; return }
                if ($fault -eq 'still') { return }
                (Find-TestPartition $InputObject.DiskNumber $InputObject.PartitionNumber).Letter = [string][char](67 + $InputObject.DiskNumber)
            }
        }
        'Get-Volume' = {
            [CmdletBinding()] param($Partition, $DriveLetter)
            $hit = $null
            if ($null -ne $Partition) { $hit = Find-TestPartition $Partition.DiskNumber $Partition.PartitionNumber }
            else { foreach ($disk in $script:Disks) { foreach ($one in @($disk.Partitions)) { if ([string]$one.Letter -eq [string]$DriveLetter) { $hit = $one } } } }
            if ($null -eq $hit) { Write-Error 'Volume fehlt'; return }
            [pscustomobject]@{ FileSystem = $hit.FileSystem; FileSystemLabel = $hit.Label }
        }
        'Format-Volume' = {
            [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject, $FileSystem, [bool]$Confirm = $true, [switch]$Force, $NewFileSystemLabel)
            process {
                if ($Confirm) { throw 'Format-Volume ohne -Confirm:$false haengt unter SYSTEM' }
                $fault = Test-DiskStep -Step 'format' -DiskNumber $InputObject.DiskNumber
                if ($fault -eq 'error') { Write-Error 'eingespielt: format'; return }
                if ($fault -eq 'still') { return }
                $partition = Find-TestPartition $InputObject.DiskNumber $InputObject.PartitionNumber
                if ($partition.FileSystem -notin @('', 'RAW')) { $script:DataDestroyed = $true }
                $partition.FileSystem = $FileSystem
                $partition.Label = [string]$NewFileSystemLabel
                if ($script:AfterFormat) { & $script:AfterFormat $InputObject.DiskNumber }
                [pscustomobject]@{ FileSystem = $FileSystem }
            }
        }
        'Set-Volume' = {
            [CmdletBinding()] param($DriveLetter, $NewFileSystemLabel)
            Add-VsEvent ('label {0}' -f $DriveLetter)
            foreach ($disk in $script:Disks) { foreach ($one in @($disk.Partitions)) { if ([string]$one.Letter -eq [string]$DriveLetter) { $one.Label = [string]$NewFileSystemLabel } } }
        }
    }

    $script:OnWindowsRun = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    if ($script:OnWindowsRun) {
        $script:SuiteKey = New-VsTestRegistryRoot
        $script:Guards = New-VsGuardFunctions
        $known = @($script:StandIns.Keys) + @($script:Libraries | ForEach-Object { Get-VsScriptFunctionNames -Path $_ })
        $script:Block = New-VsExecutionBlock -Path $script:DiskScript -Known $known -Replace @{
            "'HKLM:\SOFTWARE\VirtuSphere\VMDiskManagement'" = @{ With = '$VsTestRegistryPath'; Count = 1 }
            "'Global\VirtuSphere.VMDiskManagement'"         = @{ With = '$VsTestMutexName'; Count = 1 }
        }
    }

    function Initialize-DiskCase {
        $script:TestKey = Join-Path $script:SuiteKey ([Guid]::NewGuid().ToString('N'))
        $script:DiskKey = Join-Path $script:TestKey 'VMDiskManagement'
        $script:OperationsKey = Join-Path $script:DiskKey 'Operations'
        # Publizierter Client-Snapshot wie ihn client_getInfos hinterlaesst.
        $snapshotId = 'a' * 32
        $interface = Join-Path $script:TestKey ('Snapshots\{0}\Interfaces\Interface0' -f $snapshotId)
        New-Item -Path $interface -Force | Out-Null
        New-ItemProperty -Path $interface -Name 'mac' -Value '00:50:56:AA:BB:01' | Out-Null
        $root = Join-Path $script:TestKey ('Snapshots\{0}' -f $snapshotId)
        foreach ($pair in @(@('SnapshotSchema', 1), @('SnapshotState', 'published'), @('InterfaceCount', 1), @('rollout_revision', 7))) { New-ItemProperty -Path $root -Name $pair[0] -Value $pair[1] | Out-Null }
        New-ItemProperty -Path $script:TestKey -Name 'ActiveSnapshot' -Value $snapshotId | Out-Null
        New-ItemProperty -Path $script:TestKey -Name 'SetupState' -Value 'complete' | Out-Null

        $script:ClientLog = New-Object System.Collections.Generic.List[object]
        $script:Phases = New-Object System.Collections.Generic.List[string]
        $script:PhaseDetail = ''
        $script:VsEvents.Clear()
        $script:Fault = @{ Step = ''; Disk = -1; Kind = '' }
        $script:RegistryFault = ''
        $script:NoDriveLetter = $false
        $script:AfterFormat = $null
        $script:SystemDiskTouched = $false
        $script:DataDestroyed = $false
        $script:MutexName = 'Local\VirtuSphere-Test-AU11-' + [Guid]::NewGuid().ToString('N')
        $script:Portal = @{
            Api    = 'portal.example:8021'
            Answer = [pscustomobject]@{ rollout_revision = 7; disks = @(
                    [pscustomobject]@{ scsi_unit = 0; size_gb = 60; volume_label = 'System'; label_custom = $false }
                    [pscustomobject]@{ scsi_unit = 1; size_gb = 50; volume_label = 'Daten'; label_custom = $true }
                    [pscustomobject]@{ scsi_unit = 2; size_gb = 80; volume_label = 'Archiv'; label_custom = $true }
                )
            }
        }
        $script:Disks = @((New-TestDisk -Number 0 -SizeGb 60 -UniqueId 'BOOT' -Status 'Online' -Style 'GPT' -Boot $true -Partitions @((New-TestPartition -Number 3 -Letter 'C' -FileSystem 'NTFS' -Label 'Windows' -Boot $true))))
        $script:VsWriteRoots = @($script:TestKey)
        $script:VsWriteHook = {
            param($Name, $Targets, $Named)
            $property = if ($Named.ContainsKey('Name')) { [string]$Named['Name'] } else { '' }
            $inJournal = [string]$Targets[0] -like '*\Operations\*'
            if ($script:RegistryFault -ne '' -and $script:RegistryFault -eq ('{0}={1}' -f $property, $Named['Value'])) { throw 'eingespielt: Registry gesperrt' }
            if ($Name -eq 'Set-ItemProperty' -and $property -eq 'State' -and $inJournal) { Add-VsEvent ('journal {0}' -f $Named['Value']) }
            if ($Name -eq 'Set-ItemProperty' -and $property -eq 'VMDisksOnlineStatus') { Add-VsEvent ('status {0}' -f $Named['Value']) }
        }
    }
    function Clear-DiskCase {
        $script:VsWriteHook = $null
        Remove-VsTestRegistryKey -Path $script:TestKey
    }
    function Invoke-DiskPhase {
        $script:VsEvents.Clear()
        $script:Phases.Clear()
        return Invoke-VsExecutionBlock -VsBlock $script:Block -VsGuards $script:Guards -VsStandIns $script:StandIns -VsLibraries $script:Libraries `
            -VsAfterLibraries { $script:VsRegistryBase = $script:TestKey } `
            -VsVariables @{ VsTestRegistryPath = $script:DiskKey; VsTestMutexName = $script:MutexName; VsTestScriptRoot = $TestDrive }
    }
    function Get-DiskSteps { return @($script:VsEvents | Where-Object { $_ -match '^(readonly|online|initialize|partition|letter|format|label) ' }) }
    function Get-Destructive { return @($script:VsEvents | Where-Object { $_ -match '^(initialize|partition|format) ' } | ForEach-Object { ($_ -split ' ')[0] }) }
    function Get-Journal {
        if (-not (Test-Path -LiteralPath $script:OperationsKey)) { return @() }
        return @(Get-ChildItem -LiteralPath $script:OperationsKey | ForEach-Object { Get-ItemProperty -LiteralPath $_.PSPath })
    }
    function Get-DiskStatusValue { param([string]$Name) return (Get-ItemProperty -LiteralPath $script:DiskKey).$Name }
    function New-JournalEntry {
        param([string]$Identity, [long]$SizeGb, [string]$State, [string]$Label = 'Daten', [int]$Schema = 1)
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $key = (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Identity)) | ForEach-Object { $_.ToString('x2') }) -join '')
        $path = Join-Path $script:OperationsKey $key
        New-Item -Path $path -Force | Out-Null
        foreach ($pair in @(@('SchemaVersion', $Schema), @('Identity', $Identity), @('ExpectedSize', [string]($SizeGb * $script:Gb)), @('State', $State), @('Label', $Label), @('PartitionNumber', '0'), @('PartitionOffset', '0'))) {
            New-ItemProperty -Path $path -Name $pair[0] -Value $pair[1] | Out-Null
        }
    }
    function Assert-FailedPhase {
        param($Result, [string]$Message)
        $Result.ExitCode | Should -Be 1
        Get-DiskStatusValue 'VMDisksOnlineStatus' | Should -Be 'Error'
        Get-DiskStatusValue 'LastError' | Should -BeLike $Message
        @($script:Phases) | Should -Be @('disks started', 'disks failed')
        $script:PhaseDetail | Should -BeLike $Message
        $script:SystemDiskTouched | Should -BeFalse
        $script:DataDestroyed | Should -BeFalse
    }
}

AfterAll {
    if ($script:OnWindowsRun) { Remove-VsTestRegistryKey -Path $script:SuiteKey }
}

Describe 'client_VMDisksOnline im Lauf (AU11 T-02)' -Skip:(-not $script:OnWindows) {
    BeforeEach { Initialize-DiskCase }
    AfterEach { Clear-DiskCase }

    Context 'Erfolg' {
        It 'richtet eine neue RAW-Platte ein und schreibt jeden Journalstand vor dem naechsten Schritt' {
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU' -ReadOnly $true)

            $result = Invoke-DiskPhase

            $result.Message | Should -Be ''
            $result.ExitCode | Should -Be 0
            @($script:VsEvents) | Should -Be @(
                'phase started', 'status Running', 'portal', 'journal intent', 'readonly 1', 'online 1', 'journal online',
                'initialize 1', 'journal initialized', 'partition 1', 'journal partitioned', 'format 1', 'journal formatted',
                'journal complete', 'status Success', 'phase finished'
            )
            $partition = (Find-TestDisk 1).Partitions[0]
            $partition.FileSystem | Should -Be 'NTFS'
            $partition.Label | Should -Be 'Daten'
            $journal = @(Get-Journal)
            $journal | Should -HaveCount 1
            $journal[0].State | Should -Be 'complete'
            $journal[0].Identity | Should -Be 'unique:NEU'
            $journal[0].PartitionNumber | Should -Be '2'
            $script:PhaseDetail | Should -Be 'resumed=0 new=1 existing=0 system=kept named=1'
            $script:SystemDiskTouched | Should -BeFalse
        }

        It 'vergibt einen fehlenden Laufwerksbuchstaben vor dem Formatieren' {
            $script:NoDriveLetter = $true
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU')
            (Invoke-DiskPhase).ExitCode | Should -Be 0
            Get-DiskSteps | Should -Be @('online 1', 'initialize 1', 'partition 1', 'letter 1', 'format 1')
        }

        It 'schaltet eine vorhandene Datenplatte nur beschreibbar und online und formatiert nie' {
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'ALT' -ReadOnly $true -Style 'GPT' -Partitions @((New-TestPartition -Letter 'E' -FileSystem 'NTFS' -Label 'Bestand')))

            (Invoke-DiskPhase).ExitCode | Should -Be 0

            Get-DiskSteps | Should -Be @('readonly 1', 'online 1')
            (Find-TestDisk 1).Partitions[0].Label | Should -Be 'Bestand'
            Get-Journal | Should -HaveCount 0
            $script:PhaseDetail | Should -Be 'resumed=0 new=0 existing=1 system=kept'
        }

        It 'bleibt ohne jede Plattenarbeit erfolgreich und aendert nichts' {
            (Invoke-DiskPhase).ExitCode | Should -Be 0
            Get-DiskSteps | Should -Be @()
            $script:PhaseDetail | Should -Be 'optional: no disk work required system=kept'
        }

        It 'fasst eine abgeschlossene Platte im zweiten Lauf nicht wieder an' {
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU')
            (Invoke-DiskPhase).ExitCode | Should -Be 0

            (Invoke-DiskPhase).ExitCode | Should -Be 0

            Get-DiskSteps | Should -Be @()
            (Get-Journal)[0].State | Should -Be 'complete'
        }
    }

    Context 'Abbruch mitten in einer neuen RAW-Platte' {
        It 'steht nach <Step> (<Kind>) bei <State> still und setzt danach genau dort fort' -ForEach $script:RawFaults {
            $script:NoDriveLetter = ($Step -eq 'letter')
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU' -ReadOnly $true)
            $script:Disks += (New-TestDisk -Number 2 -SizeGb 80 -UniqueId 'ZWEITE')
            $script:Fault = @{ Step = $Step; Disk = 1; Kind = $Kind }

            $first = Invoke-DiskPhase

            Assert-FailedPhase -Result $first -Message $Message
            $journal = @(Get-Journal)
            $journal | Should -HaveCount 1 -Because 'die zweite Platte bekommt keinen Eintrag'
            $journal[0].State | Should -Be $State
            @($script:VsEvents | Where-Object { $_ -match ' 2$' }) | Should -Be @() -Because 'nach einem Fehler wird keine weitere Platte angefasst'
            $firstDestructive = @(Get-Destructive | Where-Object { $_ -ne $Step })
            $firstDestructive | Should -Be $Done
            (@($script:VsEvents) -join '|') | Should -Not -Match ('{0} 1\|(initialize|partition|format)' -f $Step) -Because 'kein weiterer Schritt nach dem Fehler'

            # Rueckweg: derselbe Lauf ohne Fehler schliesst ab, ohne einen
            # bestaetigten zerstoerenden Schritt zu wiederholen.
            $script:Fault = @{ Step = ''; Disk = -1; Kind = '' }
            $second = Invoke-DiskPhase

            $second.ExitCode | Should -Be 0
            @($script:VsEvents | Where-Object { $_ -match '^(initialize|partition|format) 1$' } | ForEach-Object { ($_ -split ' ')[0] }) |
                Should -Be @(@('initialize', 'partition', 'format') | Where-Object { $_ -notin $Done })
            @(Get-Journal | ForEach-Object { $_.State }) | Should -Be @('complete', 'complete')
            (Find-TestDisk 1).Partitions | Should -HaveCount 1
            (Find-TestDisk 1).Partitions[0].Label | Should -Be 'Daten'
            (Find-TestDisk 2).Partitions[0].Label | Should -Be 'Archiv'
            $script:PhaseDetail | Should -BeLike 'resumed=1 new=1 existing=0*'
            $script:DataDestroyed | Should -BeFalse
        }

        It 'haelt nach dem Formatieren an, wenn <Case>, und formatiert danach nicht erneut' -ForEach @(
            @{ Case = 'die Abschlusspruefung scheitert'; After = { param($number) (Find-TestDisk $number).ReadOnly = $true }; Message = '*Abschlusspruefung von Datentraeger 1 ist fehlgeschlagen*' }
            @{ Case = 'die Platte danach eine andere Identitaet meldet'; After = { param($number) (Find-TestDisk $number).UniqueId = 'FREMD' }; Message = '*konnte Datentraeger 1 nicht stabil bestaetigen*' }
            @{ Case = 'die Groesse danach abweicht'; After = { param($number) (Find-TestDisk $number).Size = 1 }; Message = '*Groesse von Datentraeger 1 weicht vom Disk-Journal ab*' }
        ) {
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU')
            $script:AfterFormat = $After

            $result = Invoke-DiskPhase

            Assert-FailedPhase -Result $result -Message $Message
            (Get-Journal)[0].State | Should -Be 'formatted'
            $script:AfterFormat = $null
            (Find-TestDisk 1).UniqueId = 'NEU'; (Find-TestDisk 1).Size = 50 * $script:Gb
            (Invoke-DiskPhase).ExitCode | Should -Be 0
            Get-Destructive | Should -Be @()
            (Get-Journal)[0].State | Should -Be 'complete'
        }

        It 'steht beim Wiederaufnehmen still, wenn <Case>' -ForEach @(
            @{ Case = 'die Partition fremd ist'; Style = 'GPT'; Partitions = { @(New-TestPartition -GptType '{DE94BBA4-06D1-4D40-A16A-BFD50179D6AC}' -Type 'Unknown') }; Message = '*mehrdeutige oder fremde Partitionierung*' }
            @{ Case = 'zwei Datenpartitionen da sind'; Style = 'GPT'; Partitions = { @((New-TestPartition -Number 1), (New-TestPartition -Number 2)) }; Message = '*mehrdeutige oder fremde Partitionierung*' }
            @{ Case = 'das Volume ein fremdes Dateisystem traegt'; Style = 'GPT'; Partitions = { @(New-TestPartition -Number 2 -Letter 'F' -FileSystem 'ReFS' -Label 'Fremd') }; Message = '*Formatierung unvollstaendig oder fremd*' }
            @{ Case = 'das Volume ein fremdes Label traegt'; Style = 'GPT'; Partitions = { @(New-TestPartition -Number 2 -Letter 'F' -FileSystem 'NTFS' -Label 'DATEN') }; Message = '*Formatierung unvollstaendig oder fremd*' }
            @{ Case = 'die Platte MBR statt GPT traegt'; Style = 'MBR'; Partitions = { @() }; Message = "*erwartet RAW/GPT, fand aber 'MBR'*" }
        ) {
            New-JournalEntry -Identity 'unique:NEU' -SizeGb 50 -State 'initialized'
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU' -Status 'Online' -Style $Style -Partitions @(& $Partitions))

            $result = Invoke-DiskPhase

            Assert-FailedPhase -Result $result -Message $Message
            Get-Destructive | Should -Be @()
        }

        It 'hebt den Schreibschutz wieder auf, den der Treiber erst nach dem Onlineschalten meldet' {
            $standIns = $script:StandIns.Clone()
            $script:SetDiskInner = $script:StandIns['Set-Disk']
            $script:RearmReadOnly = $true
            $standIns['Set-Disk'] = {
                [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject, [int]$Number = -1, $IsReadOnly, $IsOffline)
                process {
                    & $script:SetDiskInner @PSBoundParameters
                    if ($PSBoundParameters.ContainsKey('IsOffline') -and $script:RearmReadOnly) { $script:RearmReadOnly = $false; (Find-TestDisk $InputObject.Number).ReadOnly = $true }
                }
            }
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU')
            $original = $script:StandIns
            $script:StandIns = $standIns
            try { $result = Invoke-DiskPhase } finally { $script:StandIns = $original }
            $result.ExitCode | Should -Be 0
            Get-DiskSteps | Should -Be @('online 1', 'readonly 1', 'initialize 1', 'partition 1', 'format 1')
        }

        It 'haelt bei einer vorhandenen Platte an, wenn <Case>, und meldet keinen Erfolg' -ForEach @(
            @{ Case = 'das Onlineschalten scheitert'; Step = 'online'; Kind = 'error'; Message = '*eingespielt: online*' }
            @{ Case = 'das Onlineschalten wirkungslos bleibt'; Step = 'online'; Kind = 'still'; Message = '*nach Set-Disk weiterhin offline*' }
            @{ Case = 'der Schreibschutz bleibt'; Step = 'readonly'; Kind = 'still'; Message = '*weiterhin schreibgeschuetzt*' }
        ) {
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'ALT' -ReadOnly $true -Style 'GPT' -Partitions @((New-TestPartition -Letter 'E' -FileSystem 'NTFS' -Label 'Bestand')))
            $script:Disks += (New-TestDisk -Number 2 -SizeGb 80 -UniqueId 'ZWEITE')
            $script:Fault = @{ Step = $Step; Disk = 1; Kind = $Kind }

            $result = Invoke-DiskPhase

            Assert-FailedPhase -Result $result -Message $Message
            @($script:VsEvents | Where-Object { $_ -match ' 2$' }) | Should -Be @()
            Get-Destructive | Should -Be @()
        }
    }

    Context 'Journal und Status vor dem ersten Schritt' {
        It 'schreibt auf keine Platte, wenn <Case>' -ForEach @(
            @{ Case = 'der Status Running nicht gesetzt werden kann'; RegistryFault = 'VMDisksOnlineStatus=Running' }
            @{ Case = 'der Journalstand intent nicht gesetzt werden kann'; RegistryFault = 'State=intent' }
            @{ Case = 'ein Nebenwert des Journaleintrags nicht gesetzt werden kann'; RegistryFault = 'PartitionNumber=0' }
        ) {
            $script:RegistryFault = $RegistryFault
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU' -ReadOnly $true)

            $result = Invoke-DiskPhase

            $result.ExitCode | Should -Be 1
            Get-DiskSteps | Should -Be @()
            @($script:Phases) | Should -Be @('disks started', 'disks failed')
        }

        It 'haelt an, wenn ein Journalstand nach einem Schritt nicht geschrieben werden kann, und fuehrt danach fort' {
            $script:RegistryFault = 'State=initialized'
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU')

            $first = Invoke-DiskPhase

            Assert-FailedPhase -Result $first -Message '*Registry gesperrt*'
            Get-Destructive | Should -Be @('initialize')
            (Get-Journal)[0].State | Should -Be 'online'
            $script:RegistryFault = ''
            (Invoke-DiskPhase).ExitCode | Should -Be 0
            Get-Destructive | Should -Be @('partition', 'format')
        }

        It 'bleibt nach einem halb geschriebenen Journaleintrag gesperrt, statt ihn zu erraten' {
            $script:RegistryFault = 'State=intent'
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU')
            Invoke-DiskPhase | Out-Null
            $script:RegistryFault = ''

            $second = Invoke-DiskPhase

            Assert-FailedPhase -Result $second -Message '*Ungueltiger Disk-Journaleintrag*'
            Get-DiskSteps | Should -Be @()
        }

        It 'ueberschreibt keinen vorhandenen Journaleintrag derselben Platte' {
            # Abgeschlossen, aber die Platte ist wieder RAW und offline: das ist
            # nicht die eingerichtete Platte, also keine zweite Einrichtung.
            New-JournalEntry -Identity 'unique:NEU' -SizeGb 50 -State 'complete'
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU')

            $result = Invoke-DiskPhase

            Assert-FailedPhase -Result $result -Message '*existiert bereits und darf nicht ueberschrieben werden*'
            Get-DiskSteps | Should -Be @()
        }
    }

    Context 'Verweigerung vor der ersten Aenderung' {
        It 'fasst keine Platte an: <Case>' -ForEach @(
            @{ Case = 'eine offline gemeldete Bootplatte'; Prepare = { $script:Disks[0].Status = 'Offline' }; Message = '*Datentraeger 0 ist Boot/System-Datentraeger*' }
            @{ Case = 'eine Clusterplatte'; Prepare = { $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'C' -Clustered $true) }; Message = '*als gemeinsam/Cluster-Datentraeger markiert*' }
            @{ Case = 'eine Platte ohne Groesse'; Prepare = { $script:Disks += (New-TestDisk -Number 1 -SizeGb 0 -UniqueId 'N') }; Message = '*meldet Groesse 0*' }
            @{ Case = 'eine RAW-Platte ohne stabile Identitaet'; Prepare = { $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId '') }; Message = '*besitzt keine stabile Identitaet*' }
            @{ Case = 'eine fremde online-RAW-Platte'; Prepare = { $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'F' -Status 'Online') }; Message = '*keiner VirtuSphere-Operation zugeordnet und wird nicht formatiert*' }
            @{ Case = 'zwei Platten mit derselben Identitaet'; Prepare = { $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'D'); $script:Disks += (New-TestDisk -Number 2 -SizeGb 50 -UniqueId 'D') }; Message = '*ist nicht eindeutig*' }
            @{ Case = 'eine offene Operation ohne Platte'; Prepare = { New-JournalEntry -Identity 'unique:WEG' -SizeGb 50 -State 'partitioned' }; Message = "*Offene Disk-Operation 'unique:WEG' trifft 0 Datentraeger*" }
            @{ Case = 'eine offene Operation, auf die zwei Platten passen'; Prepare = { New-JournalEntry -Identity 'unique:D' -SizeGb 50 -State 'online'; $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'D'); $script:Disks += (New-TestDisk -Number 2 -SizeGb 50 -UniqueId 'D') }; Message = '*trifft 2 Datentraeger*' }
            @{ Case = 'eine offene Operation mit anderer Groesse'; Prepare = { New-JournalEntry -Identity 'unique:G' -SizeGb 40 -State 'online'; $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'G' -Status 'Online') }; Message = '*hat eine abweichende Groesse*' }
            @{ Case = 'eine offene Operation auf der Bootplatte'; Prepare = { New-JournalEntry -Identity 'unique:BOOT' -SizeGb 60 -State 'online' }; Message = '*ist Boot/System-Datentraeger*' }
            @{ Case = 'ein Journaleintrag mit unbekanntem Status'; Prepare = { New-JournalEntry -Identity 'unique:U' -SizeGb 50 -State 'irgendwas' }; Message = '*Unbekannter Disk-Journalstatus*' }
            @{ Case = 'ein Journaleintrag mit fremdem Schema'; Prepare = { New-JournalEntry -Identity 'unique:S' -SizeGb 50 -State 'online' -Schema 2 }; Message = '*Ungueltiger Disk-Journaleintrag*' }
            @{ Case = 'eine gescheiterte Plattenabfrage'; Prepare = { $script:Fault = @{ Step = 'get-disk'; Disk = -1; Kind = 'error' } }; Message = '*eingespielt: get-disk*' }
        ) {
            # Neben dem Blocker liegt immer eine einrichtbare Platte: auch sie
            # bleibt unberuehrt, weil der Lauf als Ganzes verweigert.
            $script:Disks += (New-TestDisk -Number 5 -SizeGb 50 -UniqueId 'SAUBER')
            & $Prepare
            $journalBefore = @(Get-Journal).Count

            $result = Invoke-DiskPhase

            Assert-FailedPhase -Result $result -Message $Message
            Get-DiskSteps | Should -Be @()
            @(Get-Journal).Count | Should -Be $journalBefore
        }

        It 'fasst nichts an, solange eine andere Disk-Phase den Mutex haelt' {
            $release = New-Object System.Threading.ManualResetEvent($false)
            $held = New-Object System.Threading.ManualResetEvent($false)
            $holder = [powershell]::Create()
            [void]$holder.AddScript({ param($name, $heldEvent, $releaseEvent) $m = New-Object System.Threading.Mutex($false, $name); [void]$m.WaitOne(); [void]$heldEvent.Set(); [void]$releaseEvent.WaitOne(30000); $m.ReleaseMutex(); $m.Dispose() })
            [void]$holder.AddArgument($script:MutexName); [void]$holder.AddArgument($held); [void]$holder.AddArgument($release)
            $script:Disks += (New-TestDisk -Number 1 -SizeGb 50 -UniqueId 'NEU')
            $handle = $holder.BeginInvoke()
            try {
                $held.WaitOne(15000) | Should -BeTrue
                $result = Invoke-DiskPhase
            } finally {
                [void]$release.Set()
                [void]$holder.EndInvoke($handle)
                $holder.Dispose()
            }
            $result.ExitCode | Should -Be 1
            Get-DiskSteps | Should -Be @()
            @($script:Phases) | Should -Be @('disks failed')
            $script:PhaseDetail | Should -Be 'disk operation already running'
            Test-Path -LiteralPath $script:DiskKey | Should -BeFalse -Because 'der Status gehoert der laufenden Phase'
        }
    }
}
