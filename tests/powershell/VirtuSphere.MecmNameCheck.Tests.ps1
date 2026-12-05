# AW4 (ADR-0043 Amendment 4): the name check before the deployment. The device
# sync reads getNameCheckList (the Windows hostnames of the VMs not yet bound to
# MECM), compares them with its device index and reports only the hits through
# reportNameCheck. The portal (Docker/WebAPI/lib/mecm_name_check_constants.php)
# is the SSoT of the wire; these cases pin the PowerShell mirror against it, the
# shared hostname vectors, the pure decision next to Resolve-VsDeviceIdentity,
# the pass with its own error path and the wiring in the device sync.
#
# Common is dot-sourced in a child scope (Invoke-NameCheckScope), so stubs of
# Invoke-VsApi and Write-VsLog live only in that scope.

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:MecmDir = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm'
    $script:CommonPath = Join-Path $script:MecmDir 'VirtuSphere-Common.ps1'
    $script:DeviceSyncPath = Join-Path $script:MecmDir 'mecm_new-device-sync.ps1'
    $script:WebApi = Join-Path (Join-Path $script:RepoRoot 'Docker') 'WebAPI'
    $script:PhpPath = Join-Path (Join-Path $script:WebApi 'lib') 'mecm_name_check_constants.php'
    $script:VectorPath = Join-Path (Join-Path (Join-Path $script:WebApi 'tests') 'fixtures') 'hostname-key-vectors.json'

    function Invoke-NameCheckScope {
        param([scriptblock]$Body, [object[]]$Arguments = @())
        & {
            param($p, $b, $a)
            . $p
            $script:apiCalls = New-Object System.Collections.Generic.List[object]
            $script:apiLog = New-Object System.Collections.Generic.List[string]
            # Replies by path part: 'list' for getNameCheckList, 'report' for reportNameCheck.
            $script:listReply = [pscustomobject]@{ schema_version = 1; truncated = $false; vms = @() }
            $script:reportReply = 'ack'
            function Write-VsLog { param($Message, $Level, $Context, $Color) $script:apiLog.Add(('{0} {1}' -f $Level, $Message)) }
            function New-HttpError {
                param([int]$Status)
                $exception = New-Object System.Exception ('The remote server returned an error: ({0}).' -f $Status)
                $exception | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = $Status }) -Force
                return (New-Object System.Management.Automation.ErrorRecord $exception, 'HttpError', 'InvalidOperation', $null)
            }
            function Invoke-VsApi {
                param($Config, $Path, $Method, $Body, $TimeoutSec)
                $text = if ($null -ne $Body) { [Text.Encoding]::UTF8.GetString($Body) } else { '' }
                $script:apiCalls.Add([pscustomobject]@{ Path = $Path; Method = $Method; Text = $text; Bytes = $(if ($null -ne $Body) { $Body.Length } else { 0 }) })
                if ($Path -like '*getNameCheckList*') {
                    if ($script:listReply -is [int]) { throw (New-HttpError -Status $script:listReply) }
                    return $script:listReply
                }
                $reply = $script:reportReply
                if ($reply -is [int]) { throw (New-HttpError -Status $reply) }
                switch ($reply) {
                    'no-success' { return [pscustomobject]@{ run_id = ($text | ConvertFrom-Json).run_id } }
                    'other-run' { return [pscustomobject]@{ success = $true; run_id = 'ffffffffffffffffffffffffffffffff' } }
                    default {
                        $sent = $text | ConvertFrom-Json
                        return [pscustomobject]@{ success = $true; schema_version = 1; run_id = $sent.run_id; complete = $sent.complete; accepted = @($sent.hits).Count; stale = 0; unknown_vm = 0; deduplicated = $false }
                    }
                }
            }
            function New-TestDevice {
                param([string]$Name, $Mac, $ResourceId)
                return [pscustomobject]@{ Name = $Name; MACAddress = $Mac; ResourceID = $ResourceId }
            }
            function New-ListVm {
                param([int]$Id, [string]$Hostname, [string[]]$Macs = @(), [int]$Revision = 1)
                return [pscustomobject]@{ vm_id = $Id; rollout_revision = $Revision; vm_hostname = $Hostname; macs = @($Macs) }
            }
            & $b @a
        } $script:CommonPath $Body $Arguments
    }

    function Get-NameCheckPhpInt {
        param([string]$Name)
        $text = Get-Content -LiteralPath $script:PhpPath -Raw
        $match = [regex]::Match($text, ('(?m)^const\s+{0}\s*=\s*(\d+)\s*;' -f [regex]::Escape($Name)))
        if (-not $match.Success) { throw "PHP-Konstante fehlt: $Name" }
        return [long]$match.Groups[1].Value
    }
}

Describe 'Mirror of the portal bounds' {
    It 'matches every bound of lib/mecm_name_check_constants.php' {
        $ps = Invoke-NameCheckScope -Body {
            [pscustomobject]@{
                Schema = $script:VsNameCheckSchemaVersion; Entries = $script:VsNameCheckMaxEntries
                Bytes = $script:VsNameCheckMaxBodyBytes; Devices = $script:VsNameCheckMaxDevices
                ResourceIdMax = $script:VsNameCheckResourceIdMax; Interval = $script:VsNameCheckIntervalSeconds
            }
        }
        $ps.Schema | Should -Be (Get-NameCheckPhpInt -Name 'VIRTUSPHERE_MECM_NAME_CHECK_SCHEMA_VERSION')
        $ps.Entries | Should -Be (Get-NameCheckPhpInt -Name 'VIRTUSPHERE_MECM_NAME_CHECK_MAX_ENTRIES')
        $ps.Bytes | Should -Be (Get-NameCheckPhpInt -Name 'VIRTUSPHERE_MECM_NAME_CHECK_MAX_BODY_BYTES')
        $ps.Devices | Should -Be (Get-NameCheckPhpInt -Name 'VIRTUSPHERE_MECM_NAME_CHECK_MAX_DEVICES')
        $ps.ResourceIdMax | Should -Be (Get-NameCheckPhpInt -Name 'VIRTUSPHERE_MECM_NAME_CHECK_RESOURCE_ID_MAX')
        $ps.Interval | Should -Be (Get-NameCheckPhpInt -Name 'VIRTUSPHERE_MECM_NAME_CHECK_INTERVAL_SECONDS')
    }

    It 'reads exactly the list fields the portal pins' {
        $text = Get-Content -LiteralPath $script:PhpPath -Raw
        $match = [regex]::Match($text, "const VIRTUSPHERE_MECM_NAME_CHECK_LIST_FIELDS = \[([^\]]*)\];")
        $match.Success | Should -BeTrue
        $fields = @([regex]::Matches($match.Groups[1].Value, "'([a-z_]+)'") | ForEach-Object { $_.Groups[1].Value })
        $fields | Should -Be @('vm_id', 'rollout_revision', 'vm_hostname', 'macs')
        $common = Get-Content -LiteralPath $script:CommonPath -Raw
        foreach ($field in $fields) { $common | Should -Match ('\$vm\.{0}\b' -f $field) }
    }
}

Describe 'Shared hostname vectors (PHP and PowerShell agree)' {
    It 'ConvertTo-VsHostnameKey and Test-VsRolloutHostname answer every vector' {
        $vectors = (Get-Content -LiteralPath $script:VectorPath -Raw | ConvertFrom-Json).vectors
        @($vectors).Count | Should -BeGreaterThan 15
        $failures = Invoke-NameCheckScope -Body {
            param($cases)
            foreach ($case in $cases) {
                $key = ConvertTo-VsHostnameKey $case.input
                $valid = Test-VsRolloutHostname $case.input
                if ($key -cne [string]$case.key -or $valid -ne [bool]$case.rollout_valid) { '{0}: key={1} valid={2}' -f $case.why, $key, $valid }
            }
        } -Arguments @(, @($vectors))
        @($failures) | Should -BeNullOrEmpty
    }
}

Describe 'Decision per VM (Get-VsNameCheckHit)' {
    It 'answers the decision table' {
        $rows = Invoke-NameCheckScope -Body {
            $index = New-VsMecmDeviceIndex -Devices @(
                (New-TestDevice -Name 'Backup-12345' -Mac $null -ResourceId 16777001),
                (New-TestDevice -Name 'FOREIGN' -Mac 'AA:BB:CC:DD:EE:02' -ResourceId 16777002),
                (New-TestDevice -Name 'DUP' -Mac 'AA:BB:CC:DD:EE:03' -ResourceId 16777004),
                (New-TestDevice -Name 'dup' -Mac 'AA:BB:CC:DD:EE:04' -ResourceId 16777003),
                (New-TestDevice -Name 'OWN' -Mac 'AA-BB-CC-DD-EE-05, AA:BB:CC:DD:EE:06' -ResourceId 16777005),
                (New-TestDevice -Name 'TWICE' -Mac 'AA:BB:CC:DD:EE:07' -ResourceId 16777007),
                (New-TestDevice -Name 'TWICE' -Mac 'AA:BB:CC:DD:EE:07' -ResourceId 16777007),
                (New-TestDevice -Name 'NOID' -Mac 'AA:BB:CC:DD:EE:08' -ResourceId '')
            )
            $describe = {
                param($hit)
                if ($null -eq $hit) { return 'none' }
                return ('{0}:{1}' -f $hit.device_count, ((@($hit.devices) | ForEach-Object { '{0}/{1}' -f $_.resource_id, $_.has_mac.ToString().ToLowerInvariant() }) -join ','))
            }
            [ordered]@{
                free          = & $describe (Get-VsNameCheckHit -Index $index -Hostname 'FREE-1')
                noMac         = & $describe (Get-VsNameCheckHit -Index $index -Hostname 'backup-12345')
                foreignMac    = & $describe (Get-VsNameCheckHit -Index $index -Hostname 'Foreign' -Macs @('AA:BB:CC:DD:EE:99'))
                foreignNoVm   = & $describe (Get-VsNameCheckHit -Index $index -Hostname 'Foreign')
                ownMac        = & $describe (Get-VsNameCheckHit -Index $index -Hostname 'own' -Macs @('aa:bb:cc:dd:ee:06'))
                ownWithoutMac = & $describe (Get-VsNameCheckHit -Index $index -Hostname 'own')
                duplicate     = & $describe (Get-VsNameCheckHit -Index $index -Hostname 'Dup' -Macs @('AA:BB:CC:DD:EE:03'))
                sameRecord    = & $describe (Get-VsNameCheckHit -Index $index -Hostname 'twice' -Macs @('AA:BB:CC:DD:EE:07'))
                noResourceId  = & $describe (Get-VsNameCheckHit -Index $index -Hostname 'noid')
                invalidName   = & $describe (Get-VsNameCheckHit -Index $index -Hostname 'backup-12345.example.test')
            }
        }
        $rows.free | Should -Be 'none'
        $rows.noMac | Should -Be '1:16777001/false'
        $rows.foreignMac | Should -Be '1:16777002/true'
        $rows.foreignNoVm | Should -Be '1:16777002/true'
        # Exactly one device that carries a MAC of this VM: the import would take it.
        $rows.ownMac | Should -Be 'none'
        $rows.ownWithoutMac | Should -Be '1:16777005/true'
        # Two devices are a hit even when one carries the VM's MAC (ambiguous later), sorted by ResourceID.
        $rows.duplicate | Should -Be '2:16777003/true,16777004/true'
        # The same ResourceID twice in the provider answer is one device.
        $rows.sameRecord | Should -Be 'none'
        $rows.noResourceId | Should -Be 'none'
        $rows.invalidName | Should -Be 'none'
    }

    It 'names at most five devices and counts all of them' {
        $hit = Invoke-NameCheckScope -Body {
            $devices = foreach ($n in 7, 3, 9, 1, 5, 2, 8) { New-TestDevice -Name 'Many' -Mac $null -ResourceId (16777000 + $n) }
            Get-VsNameCheckHit -Index (New-VsMecmDeviceIndex -Devices @($devices)) -Hostname 'MANY'
        }
        $hit.device_count | Should -Be 7
        @($hit.devices).Count | Should -Be 5
        @($hit.devices | ForEach-Object { $_.resource_id }) | Should -Be @(16777001, 16777002, 16777003, 16777005, 16777007)
    }

    It 'predicts the block of Resolve-VsDeviceIdentity after the deployment' {
        # For an unbound VM with its DHCP MAC: every hit ends in a block, every
        # non-hit with a device ends in use. The check never warns about a VM the
        # sync would take over, and never stays silent about one it would block.
        $pairs = Invoke-NameCheckScope -Body {
            $index = New-VsMecmDeviceIndex -Devices @(
                (New-TestDevice -Name 'Backup-12345' -Mac $null -ResourceId 16777001),
                (New-TestDevice -Name 'FOREIGN' -Mac 'AA:BB:CC:DD:EE:02' -ResourceId 16777002),
                (New-TestDevice -Name 'DUP' -Mac 'AA:BB:CC:DD:EE:03' -ResourceId 16777003),
                (New-TestDevice -Name 'dup' -Mac 'AA:BB:CC:DD:EE:04' -ResourceId 16777004),
                (New-TestDevice -Name 'OWN' -Mac 'AA:BB:CC:DD:EE:05' -ResourceId 16777005)
            )
            foreach ($case in @(@('Backup-12345', 'AA:BB:CC:DD:EE:41'), @('Foreign', 'AA:BB:CC:DD:EE:42'), @('Dup', 'AA:BB:CC:DD:EE:03'), @('Own', 'AA:BB:CC:DD:EE:05'), @('Free-1', 'AA:BB:CC:DD:EE:43'))) {
                $hit = Get-VsNameCheckHit -Index $index -Hostname $case[0] -Macs @($case[1])
                $identity = Resolve-VsDeviceIdentity -Index $index -RolloutHostname $case[0] -Mac (ConvertTo-VsNormalizedMac $case[1])
                [pscustomobject]@{ Name = $case[0]; Hit = ($null -ne $hit); Action = $identity.Action; Cause = $identity.Cause }
            }
        }
        foreach ($pair in $pairs) {
            if ($pair.Hit) { $pair.Action | Should -Be 'block' -Because $pair.Name } else { $pair.Action | Should -BeIn @('use', 'import') -Because $pair.Name }
        }
        ($pairs | Where-Object Name -eq 'Backup-12345').Cause | Should -Be 'mac_conflict'
        ($pairs | Where-Object Name -eq 'Dup').Cause | Should -Be 'device_identity_ambiguous'
    }
}

Describe 'List from the portal (ConvertFrom-VsNameCheckList)' {
    It 'reads valid rows and drops the ones the portal never sends' {
        $list = Invoke-NameCheckScope -Body {
            ConvertFrom-VsNameCheckList -Response ([pscustomobject]@{
                schema_version = 1; truncated = $true
                vms = @((New-ListVm -Id 12 -Hostname 'Backup-12345' -Macs @('00:50:56:aa:bb:01') -Revision 3),
                    (New-ListVm -Id 0 -Hostname 'Zero'),
                    (New-ListVm -Id 13 -Hostname 'bad.name'),
                    (New-ListVm -Id 14 -Hostname ' Spaced'))
            })
        }
        $list.Ok | Should -BeTrue
        $list.Truncated | Should -BeTrue
        @($list.Vms).Count | Should -Be 1
        $list.Vms[0].VmId | Should -Be 12
        $list.Vms[0].Revision | Should -Be 3
        @($list.Vms[0].Macs) | Should -Be @('00:50:56:aa:bb:01')
    }

    It 'refuses an unknown schema or a missing truncated flag' {
        $results = Invoke-NameCheckScope -Body {
            (ConvertFrom-VsNameCheckList -Response ([pscustomobject]@{ schema_version = 2; truncated = $false; vms = @() })).Ok
            (ConvertFrom-VsNameCheckList -Response ([pscustomobject]@{ schema_version = 1; vms = @() })).Ok
            (ConvertFrom-VsNameCheckList -Response @()).Ok
        }
        @($results) | Should -Be @($false, $false, $false)
    }
}

Describe 'The pass (Invoke-VsNameCheck)' {
    It 'reports only hits, with the list revision and hostname, complete when the list is whole' {
        $result = Invoke-NameCheckScope -Body {
            $script:listReply = [pscustomobject]@{ schema_version = 1; truncated = $false; vms = @(
                    (New-ListVm -Id 12 -Hostname 'Backup-12345' -Revision 3),
                    (New-ListVm -Id 13 -Hostname 'Free-1')) }
            $index = New-VsMecmDeviceIndex -Devices @((New-TestDevice -Name 'BACKUP-12345' -Mac $null -ResourceId 16777001))
            $status = Invoke-VsNameCheck -Config @{} -Index $index -Now ([datetime]'2026-12-06T10:00:00')
            [pscustomobject]@{ Status = $status; Calls = $script:apiCalls.ToArray() }
        }
        $result.Status | Should -Be 'sent'
        @($result.Calls).Count | Should -Be 2
        $body = $result.Calls[1].Text | ConvertFrom-Json
        $result.Calls[1].Path | Should -Be '/mecm_report.php?action=reportNameCheck'
        $body.complete | Should -BeTrue
        @($body.hits).Count | Should -Be 1
        $body.hits[0].vm_id | Should -Be 12
        $body.hits[0].rollout_revision | Should -Be 3
        $body.hits[0].vm_hostname | Should -BeExactly 'Backup-12345'
        $body.hits[0].device_count | Should -Be 1
        $body.hits[0].devices[0].resource_id | Should -Be 16777001
        $body.hits[0].devices[0].has_mac | Should -BeFalse
        # Nothing from MECM beyond ResourceID and the MAC flag leaves the server.
        $result.Calls[1].Text | Should -Not -MatchExactly 'BACKUP-12345'
    }

    It 'sends complete=false for a truncated list, so the portal deletes nothing' {
        $body = Invoke-NameCheckScope -Body {
            $script:listReply = [pscustomobject]@{ schema_version = 1; truncated = $true; vms = @((New-ListVm -Id 12 -Hostname 'Free-1')) }
            [void](Invoke-VsNameCheck -Config @{} -Index (New-VsMecmDeviceIndex -Devices @()) -Now ([datetime]'2026-12-06T10:00:00'))
            $script:apiCalls[1].Text | ConvertFrom-Json
        }
        $body.complete | Should -BeFalse
        @($body.hits).Count | Should -Be 0
    }

    It 'reads MECM only when it checks, and only without the index of this run' {
        $result = Invoke-NameCheckScope -Body {
            $script:reads = 0
            $reader = { $script:reads++; return @((New-TestDevice -Name 'Backup-12345' -Mac $null -ResourceId 16777001)) }
            $script:listReply = [pscustomobject]@{ schema_version = 1; truncated = $false; vms = @((New-ListVm -Id 12 -Hostname 'Backup-12345')) }
            $first = Invoke-VsNameCheck -Config @{} -ReadDevices $reader -Now ([datetime]'2026-12-06T10:00:00')
            # Within the list poll interval: not even the list is read.
            $idle = Invoke-VsNameCheck -Config @{} -ReadDevices $reader -Now ([datetime]'2026-12-06T10:00:30')
            # Same list after the poll interval: no check, no MECM read.
            $unchanged = Invoke-VsNameCheck -Config @{} -ReadDevices $reader -Now ([datetime]'2026-12-06T10:01:30')
            # A changed list checks at once.
            $script:listReply = [pscustomobject]@{ schema_version = 1; truncated = $false; vms = @((New-ListVm -Id 12 -Hostname 'Backup-12346')) }
            $changed = Invoke-VsNameCheck -Config @{} -ReadDevices $reader -Now ([datetime]'2026-12-06T10:03:00')
            # The interval checks again even when nothing changed.
            $interval = Invoke-VsNameCheck -Config @{} -ReadDevices $reader -Now ([datetime]'2026-12-06T10:18:00')
            # An empty list needs no MECM read.
            $script:listReply = [pscustomobject]@{ schema_version = 1; truncated = $false; vms = @() }
            $empty = Invoke-VsNameCheck -Config @{} -ReadDevices $reader -Now ([datetime]'2026-12-06T10:20:00')
            [pscustomobject]@{ First = $first; Idle = $idle; Unchanged = $unchanged; Changed = $changed; Interval = $interval; Empty = $empty; Reads = $script:reads }
        }
        $result.First | Should -Be 'sent'
        $result.Idle | Should -Be 'idle'
        $result.Unchanged | Should -Be 'unchanged'
        $result.Changed | Should -Be 'sent'
        $result.Interval | Should -Be 'sent'
        $result.Empty | Should -Be 'sent'
        $result.Reads | Should -Be 3
    }

    It 'never throws: unreadable MECM sends nothing and waits for the interval' {
        $result = Invoke-NameCheckScope -Body {
            $script:listReply = [pscustomobject]@{ schema_version = 1; truncated = $false; vms = @((New-ListVm -Id 12 -Hostname 'Backup-12345')) }
            $broken = { throw 'SMS Provider nicht erreichbar' }
            $first = Invoke-VsNameCheck -Config @{} -ReadDevices $broken -Now ([datetime]'2026-12-06T10:00:00')
            $again = Invoke-VsNameCheck -Config @{} -ReadDevices $broken -Now ([datetime]'2026-12-06T10:01:30')
            [pscustomobject]@{ First = $first; Again = $again; Reports = @($script:apiCalls | Where-Object { $_.Path -like '*reportNameCheck*' }).Count; Log = $script:apiLog.ToArray() }
        }
        $result.First | Should -Be 'failed'
        $result.Again | Should -Be 'unchanged'
        $result.Reports | Should -Be 0
        ($result.Log -join "`n") | Should -Match 'MECM-Geraete nicht lesbar'
    }

    It 'rests 15 minutes after an old portal refuses the list (400)' {
        $result = Invoke-NameCheckScope -Body {
            $script:listReply = 400
            $first = Invoke-VsNameCheck -Config @{} -Index (New-VsMecmDeviceIndex -Devices @()) -Now ([datetime]'2026-12-06T10:00:00')
            $during = Invoke-VsNameCheck -Config @{} -Index (New-VsMecmDeviceIndex -Devices @()) -Now ([datetime]'2026-12-06T10:14:00')
            $script:listReply = [pscustomobject]@{ schema_version = 1; truncated = $false; vms = @() }
            $after = Invoke-VsNameCheck -Config @{} -Index (New-VsMecmDeviceIndex -Devices @()) -Now ([datetime]'2026-12-06T10:15:01')
            [pscustomobject]@{ First = $first; During = $during; After = $after; Calls = $script:apiCalls.Count }
        }
        $result.First | Should -Be 'failed'
        $result.During | Should -Be 'paused'
        $result.After | Should -Be 'sent'
        $result.Calls | Should -Be 3
    }
}

Describe 'Report (Send-VsNameCheckReport)' {
    It 'cuts at 500 hits and then says complete=false' {
        $result = Invoke-NameCheckScope -Body {
            $entries = foreach ($n in 1..501) { [ordered]@{ vm_id = $n; rollout_revision = 1; vm_hostname = ('VM-{0}' -f $n); device_count = 1; devices = [object[]]@([ordered]@{ resource_id = 16777001; has_mac = $false }) } }
            $status = Send-VsNameCheckReport -Config @{} -RunId '0123456789abcdef0123456789abcdef' -Complete $true -Entries @($entries)
            [pscustomobject]@{ Status = $status; Body = ($script:apiCalls[0].Text | ConvertFrom-Json); Bytes = $script:apiCalls[0].Bytes }
        }
        $result.Status | Should -Be 'sent'
        @($result.Body.hits).Count | Should -Be 500
        $result.Body.complete | Should -BeFalse
        $result.Bytes | Should -BeLessOrEqual 65536
    }

    It 'stays within 64 KiB and says complete=false when the body would be larger' {
        $result = Invoke-NameCheckScope -Body {
            $devices = [object[]]@(foreach ($n in 1..5) { [ordered]@{ resource_id = 4294967290 + $n; has_mac = $true } })
            $entries = foreach ($n in 1..500) { [ordered]@{ vm_id = 2147483000 + $n; rollout_revision = 2147483000; vm_hostname = 'ABCDEFGHIJKLMNO'; device_count = 99999; devices = $devices } }
            $status = Send-VsNameCheckReport -Config @{} -RunId '0123456789abcdef0123456789abcdef' -Complete $true -Entries @($entries)
            [pscustomobject]@{ Status = $status; Body = ($script:apiCalls[0].Text | ConvertFrom-Json); Bytes = $script:apiCalls[0].Bytes }
        }
        $result.Bytes | Should -BeLessOrEqual 65536
        @($result.Body.hits).Count | Should -BeLessThan 500
        $result.Body.complete | Should -BeFalse
    }

    It 'counts as delivered only with success and the echo of its run_id' {
        $result = Invoke-NameCheckScope -Body {
            $script:reportReply = 'no-success'
            $a = Send-VsNameCheckReport -Config @{} -RunId '0123456789abcdef0123456789abcdef' -Complete $true -Entries @()
            $script:reportReply = 'other-run'
            $b = Send-VsNameCheckReport -Config @{} -RunId '0123456789abcdef0123456789abcdef' -Complete $true -Entries @()
            $script:reportReply = 413
            $c = Send-VsNameCheckReport -Config @{} -RunId '0123456789abcdef0123456789abcdef' -Complete $true -Entries @() -Now ([datetime]'2026-12-06T10:00:00')
            [pscustomobject]@{ A = $a; B = $b; C = $c; Paused = $script:VsNameCheckPausedUntil }
        }
        $result.A | Should -Be 'unconfirmed'
        $result.B | Should -Be 'unconfirmed'
        $result.C | Should -Be 'failed'
        $result.Paused | Should -Be ([datetime]'2026-12-06T10:15:00')
    }
}

Describe 'Wiring in the device sync' {
    BeforeAll {
        $script:SyncText = Get-Content -LiteralPath $script:DeviceSyncPath -Raw
    }

    It 'announces device-sync/2.3' {
        $script:SyncText | Should -Match "\`$SCRIPT_VERSION = 'device-sync/2\.3'"
    }

    It 'runs the pass after the run report, outside finally, with the index of this run only' {
        $loopStart = $script:SyncText.IndexOf('while ($true) {')
        $reset = $script:SyncText.IndexOf('$mecmIndex = $null', $loopStart)
        $build = $script:SyncText.IndexOf('$mecmIndex = New-VsMecmDeviceIndex', $loopStart)
        $finally = $script:SyncText.IndexOf('} finally {', $loopStart)
        $unowned = $script:SyncText.IndexOf('Send-VsUnownedReport -Config', $loopStart)
        $call = $script:SyncText.IndexOf('Invoke-VsNameCheck -Config $config -Index $mecmIndex -ReadDevices $script:VsNameCheckDeviceReader', $loopStart)
        $reset | Should -BeGreaterThan $loopStart
        $build | Should -BeGreaterThan $reset
        $call | Should -BeGreaterThan $finally
        $call | Should -BeGreaterThan $unowned
    }

    It 'reads MECM in the pass only through Get-CMDevice -Fast and never writes there' {
        $start = $script:SyncText.IndexOf('$script:VsNameCheckDeviceReader = {')
        $start | Should -BeGreaterThan 0
        $end = $script:SyncText.IndexOf("`n}", $start)
        $reader = $script:SyncText.Substring($start, $end - $start)
        $reader | Should -Match 'Get-CMDevice -Fast -ErrorAction Stop'
        $reader | Should -Not -Match '(Import|Remove|Set|New|Add)-CM'
        $common = Get-Content -LiteralPath $script:CommonPath -Raw
        $blockStart = $common.IndexOf('# Namenspruefung vor der Bereitstellung (AW4')
        $blockEnd = $common.IndexOf('# MECM Site-Health', $blockStart)
        $common.Substring($blockStart, $blockEnd - $blockStart) | Should -Not -Match '(Import|Remove|Set|New|Add|Invoke)-CM'
    }
}
