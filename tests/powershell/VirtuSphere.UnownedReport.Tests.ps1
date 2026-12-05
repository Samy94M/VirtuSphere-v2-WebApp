# TS1-K8 (ADR-0034 Amendment 11): reportUnownedMemberships, the device sync's
# report of the membership rules it found present and desired but without
# provenance. The portal (Docker/WebAPI/lib/mecm_unowned_report.php) is the SSoT
# of the wire; these cases pin the PowerShell mirror against it, the pure
# building blocks in VirtuSphere-Common.ps1 and the wiring in the device sync.
#
# Common is dot-sourced in a child scope (Invoke-UnownedScope), so stubs of
# Invoke-VsApi and Write-VsLog live only in that scope.

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:MecmDir = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm'
    $script:CommonPath = Join-Path $script:MecmDir 'VirtuSphere-Common.ps1'
    $script:DeviceSyncPath = Join-Path $script:MecmDir 'mecm_new-device-sync.ps1'
    $script:PhpPath = Join-Path (Join-Path (Join-Path (Join-Path $script:RepoRoot 'Docker') 'WebAPI') 'lib') 'mecm_unowned_report.php'
    $script:RunId = '0123456789abcdef0123456789abcdef'

    function Invoke-UnownedScope {
        param([scriptblock]$Body, [object[]]$Arguments = @())
        & {
            param($p, $b, $a)
            . $p
            $script:unownedCalls = New-Object System.Collections.Generic.List[object]
            $script:unownedLog = New-Object System.Collections.Generic.List[string]
            $script:unownedReply = 'ack'
            function Write-VsLog { param($Message, $Level, $Context, $Color) $script:unownedLog.Add(('{0} {1}' -f $Level, $Message)) }
            function Invoke-VsApi {
                param($Config, $Path, $Method, $Body, $TimeoutSec)
                $text = [Text.Encoding]::UTF8.GetString($Body)
                $script:unownedCalls.Add([pscustomobject]@{ Path = $Path; Method = $Method; Text = $text; Bytes = $Body.Length; BodyType = $Body.GetType().FullName })
                $reply = $script:unownedReply
                if ($reply -is [int]) {
                    $exception = New-Object System.Exception ('The remote server returned an error: ({0}).' -f $reply)
                    $exception | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = $reply }) -Force
                    throw (New-Object System.Management.Automation.ErrorRecord $exception, 'HttpError', 'InvalidOperation', $null)
                }
                switch ($reply) {
                    'timeout' { throw (New-Object System.Net.WebException 'The operation has timed out') }
                    'no-success' { return [pscustomobject]@{ run_id = '0123456789abcdef0123456789abcdef' } }
                    'other-run' { return [pscustomobject]@{ success = $true; run_id = 'ffffffffffffffffffffffffffffffff' } }
                    default {
                        $sent = $text | ConvertFrom-Json
                        return [pscustomobject]@{ success = $true; schema_version = 1; run_id = $sent.run_id; accepted = @($sent.entries).Count; stale = 0; unknown_vm = 0 }
                    }
                }
            }
            & $b @a
        } $script:CommonPath $Body $Arguments
    }

    function Get-UnownedPhpInt {
        param([string]$Name)
        $text = Get-Content -LiteralPath $script:PhpPath -Raw
        $match = [regex]::Match($text, ('(?m)^const\s+{0}\s*=\s*(\d+)\s*;' -f [regex]::Escape($Name)))
        if (-not $match.Success) { throw "PHP-Konstante fehlt: $Name" }
        return [int]$match.Groups[1].Value
    }

    function New-UnownedPlan {
        param([object[]]$Manual = @())
        return @{ add = @(); preserve = @(); preserve_manual = @($Manual); remove = @(); stale_owned = @(); foreign = @() }
    }
}

Describe 'Mirror of the portal bounds' {
    It 'matches every bound of lib/mecm_unowned_report.php' {
        $ps = Invoke-UnownedScope -Body {
            [pscustomobject]@{
                Schema = $script:VsUnownedReportSchemaVersion; Entries = $script:VsUnownedReportMaxEntries
                Probed = $script:VsUnownedReportMaxProbed; Bytes = $script:VsUnownedReportMaxBodyBytes
            }
        }
        $ps.Schema | Should -Be (Get-UnownedPhpInt -Name 'VIRTUSPHERE_MECM_UNOWNED_REPORT_SCHEMA_VERSION')
        $ps.Entries | Should -Be (Get-UnownedPhpInt -Name 'VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_ENTRIES')
        $ps.Probed | Should -Be (Get-UnownedPhpInt -Name 'VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_PROBED')
        $ps.Bytes | Should -Be (Get-UnownedPhpInt -Name 'VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_BODY_BYTES')
    }

    It 'uses the CollectionID pattern of the portal' {
        $text = Get-Content -LiteralPath $script:PhpPath -Raw
        $text | Should -Match ([regex]::Escape("preg_match('/\A[\x21-\x7E]{1,16}\z/', `$collectionId)"))
        $common = Get-Content -LiteralPath $script:CommonPath -Raw
        $common | Should -Match ([regex]::Escape("-cmatch '\A[\x21-\x7E]{1,16}\z'"))
    }

    It 'accepts <Name> as CollectionID: <Expected>' -ForEach @(
        @{ Name = 'a site ID'; Value = 'ABC00012'; Expected = $true }
        @{ Name = '16 characters'; Value = 'ABCDEFGHIJKLMNOP'; Expected = $true }
        @{ Name = '17 characters'; Value = 'ABCDEFGHIJKLMNOPQ'; Expected = $false }
        @{ Name = 'a blank'; Value = 'ABC 0012'; Expected = $false }
        @{ Name = 'empty'; Value = ''; Expected = $false }
        @{ Name = 'a number'; Value = 12; Expected = $false }
    ) {
        Invoke-UnownedScope -Arguments @(, $Value) -Body { param($v) Test-VsUnownedCollectionId -Value $v } | Should -Be $Expected
    }
}

Describe 'New-VsUnownedObservation' {
    It 'reports the preserve_manual rules with their desired type, and every probed ID' {
        $entry = Invoke-UnownedScope -Arguments @(, (New-UnownedPlan -Manual @(@{ collection_id = 'VS100002'; collection_name = 'Office' }))) -Body {
            param($plan)
            New-VsUnownedObservation -VmId 17 -RolloutRevision '3' -Plan $plan -ProbedIds @('VS100001', 'VS100002', 'VS100001') `
                -Desired @(@{ name = 'Windows 11'; type = 'os' }, @{ name = 'Office'; type = 'package' })
        }
        $entry.vm_id | Should -Be 17
        $entry.rollout_revision | Should -Be 3
        @($entry.probed) | Should -Be @('VS100001', 'VS100002') -Because 'a probed ID is reported once, in reading order'
        @($entry.unowned).Count | Should -Be 1
        $entry.unowned[0].collection_id | Should -BeExactly 'VS100002'
        $entry.unowned[0].collection_name | Should -BeExactly 'Office'
        $entry.unowned[0].type | Should -BeExactly 'package'
    }

    It 'reports only preserve_manual from a real plan that fills every bucket' {
        $entry = Invoke-UnownedScope -Body {
            $desired = @(
                @{ name = 'OS-A'; type = 'os' }
                @{ name = 'Office'; type = 'package' }
                @{ name = 'Mission-1'; type = 'mission' }
            )
            $owned = @(
                @{ collection_id = 'VS100001'; collection_name = 'OS-A'; type = 'os' }
                @{ collection_id = 'VS100004'; collection_name = 'Old'; type = 'package' }
                @{ collection_id = 'VS100005'; collection_name = 'Gone'; type = 'package' }
            )
            $present = @(
                @{ collection_id = 'VS100001'; collection_name = 'OS-A' }
                @{ collection_id = 'VS100002'; collection_name = 'Office' }
                @{ collection_id = 'VS100004'; collection_name = 'Old' }
                @{ collection_id = 'VS100006'; collection_name = 'Foreign' }
            )
            $plan = Get-VsMembershipPlan -Desired $desired -Owned $owned -Present $present
            foreach ($bucket in 'preserve', 'preserve_manual', 'remove', 'add', 'stale_owned', 'foreign') {
                if (@($plan[$bucket]).Count -lt 1) { throw "bucket $bucket is empty; the case would prove nothing" }
            }
            New-VsUnownedObservation -VmId 17 -RolloutRevision 3 -Plan $plan -ProbedIds @('VS100001', 'VS100002', 'VS100004', 'VS100005', 'VS100006') -Desired $desired
        }
        @($entry.unowned | ForEach-Object { $_.collection_id }) | Should -Be @('VS100002') -Because 'an owned rule (preserve, remove) and a foreign one are never reported as without provenance'
    }

    It 'leaves out a rule that was not probed, has no desired type or a name the portal refuses' {
        $manual = @(
            @{ collection_id = 'VS100009'; collection_name = 'Office' }
            @{ collection_id = 'VS100002'; collection_name = 'Unknown' }
            @{ collection_id = 'VS100003'; collection_name = ' Office' }
        )
        $entry = Invoke-UnownedScope -Arguments @(, (New-UnownedPlan -Manual $manual)) -Body {
            param($plan)
            New-VsUnownedObservation -VmId 17 -RolloutRevision 3 -Plan $plan -ProbedIds @('VS100002', 'VS100003') -Desired @(@{ name = 'Office'; type = 'package' }, @{ name = ' Office'; type = 'package' })
        }
        @($entry.unowned).Count | Should -Be 0
        @($entry.probed).Count | Should -Be 2
    }

    It 'gives no entry for <Name>' -ForEach @(
        @{ Name = 'a VM id 0'; Vm = 0; Revision = 3; Probed = 1 }
        @{ Name = 'no revision'; Vm = 17; Revision = $null; Probed = 1 }
        @{ Name = 'more probed IDs than the portal takes'; Vm = 17; Revision = 3; Probed = 201 }
    ) {
        $ids = @(1..$Probed | ForEach-Object { 'VS{0:D6}' -f $_ })
        $entry = Invoke-UnownedScope -Arguments @($Vm, $Revision, $ids, (New-UnownedPlan)) -Body {
            param($vm, $revision, $probed, $plan)
            New-VsUnownedObservation -VmId $vm -RolloutRevision $revision -Plan $plan -ProbedIds $probed
        }
        $entry | Should -BeNullOrEmpty
    }

    It 'serializes one rule and one probed ID as arrays and an empty set as []' {
        $texts = Invoke-UnownedScope -Arguments @(, (New-UnownedPlan -Manual @(@{ collection_id = 'VS100002'; collection_name = 'Office' }))) -Body {
            param($plan)
            $one = New-VsUnownedObservation -VmId 17 -RolloutRevision 3 -Plan $plan -ProbedIds @('VS100002') -Desired @(@{ name = 'Office'; type = 'package' })
            $none = New-VsUnownedObservation -VmId 18 -RolloutRevision 3 -Plan (@{ preserve_manual = @() }) -ProbedIds @()
            @((ConvertTo-VsUnownedEntryJson -Entry $one), (ConvertTo-VsUnownedEntryJson -Entry $none))
        }
        $texts[0] | Should -BeExactly '{"vm_id":17,"rollout_revision":3,"probed":["VS100002"],"unowned":[{"collection_id":"VS100002","collection_name":"Office","type":"package"}]}'
        $texts[1] | Should -BeExactly '{"vm_id":18,"rollout_revision":3,"probed":[],"unowned":[]}'
    }
}

Describe 'Send-VsUnownedReport' {
    It 'sends one closed V1 body as UTF-8 bytes and returns sent' {
        $r = Invoke-UnownedScope -Arguments @(, $script:RunId) -Body {
            param($runId)
            $entry = [ordered]@{ vm_id = 17; rollout_revision = 3; probed = [object[]]@('VS1'); unowned = [object[]]@() }
            $status = Send-VsUnownedReport -Config @{} -RunId $runId -Entries @($entry)
            [pscustomobject]@{ Status = $status; Calls = $script:unownedCalls.ToArray() }
        }
        $r.Status | Should -Be 'sent'
        @($r.Calls).Count | Should -Be 1
        $r.Calls[0].Path | Should -BeExactly '/mecm_report.php?action=reportUnownedMemberships'
        $r.Calls[0].Method | Should -Be 'POST'
        $r.Calls[0].BodyType | Should -Be 'System.Byte[]'
        $r.Calls[0].Text | Should -BeExactly ('{"schema_version":1,"run_id":"' + $script:RunId + '","entries":[{"vm_id":17,"rollout_revision":3,"probed":["VS1"],"unowned":[]}]}')
    }

    It 'sends nothing without an entry' {
        $r = Invoke-UnownedScope -Arguments @(, $script:RunId) -Body {
            param($runId)
            [pscustomobject]@{ Status = (Send-VsUnownedReport -Config @{} -RunId $runId -Entries @()); Calls = $script:unownedCalls.Count }
        }
        $r.Status | Should -Be 'skipped'
        $r.Calls | Should -Be 0
    }

    It 'splits by entry count and by bytes, each request within the portal bounds' {
        $r = Invoke-UnownedScope -Arguments @(, $script:RunId) -Body {
            param($runId)
            $script:VsUnownedReportMaxEntries = 2
            $entries = @(1..5 | ForEach-Object { [ordered]@{ vm_id = $_; rollout_revision = 1; probed = [object[]]@('VS1'); unowned = [object[]]@() } })
            $byCount = Send-VsUnownedReport -Config @{} -RunId $runId -Entries $entries
            $countCalls = @($script:unownedCalls | ForEach-Object { @(($_.Text | ConvertFrom-Json).entries).Count })
            $script:unownedCalls.Clear()
            $script:VsUnownedReportMaxEntries = 500
            $script:VsUnownedReportMaxBodyBytes = 200
            $byBytes = Send-VsUnownedReport -Config @{} -RunId $runId -Entries $entries
            [pscustomobject]@{ ByCount = $byCount; CountCalls = $countCalls; ByBytes = $byBytes; ByteSizes = @($script:unownedCalls | ForEach-Object { $_.Bytes }); ByteCalls = $script:unownedCalls.Count }
        }
        $r.ByCount | Should -Be 'sent'
        $r.CountCalls | Should -Be @(2, 2, 1)
        $r.ByBytes | Should -Be 'sent'
        $r.ByteCalls | Should -BeGreaterThan 1
        foreach ($size in $r.ByteSizes) { $size | Should -BeLessOrEqual 200 }
    }

    It 'pauses after <Status> and names the old portal' -ForEach @(@{ Status = 400 }, @{ Status = 404 }, @{ Status = 413 }) {
        $r = Invoke-UnownedScope -Arguments @($script:RunId, $Status) -Body {
            param($runId, $status)
            $script:unownedReply = $status
            $entry = [ordered]@{ vm_id = 17; rollout_revision = 3; probed = [object[]]@(); unowned = [object[]]@() }
            $now = [datetime]'2026-11-28T12:00:00'
            $first = Send-VsUnownedReport -Config @{} -RunId $runId -Entries @($entry) -Now $now
            $second = Send-VsUnownedReport -Config @{} -RunId $runId -Entries @($entry) -Now $now.AddMinutes(10)
            $third = Send-VsUnownedReport -Config @{} -RunId $runId -Entries @($entry) -Now $now.AddMinutes(16)
            [pscustomobject]@{ First = $first; Second = $second; Third = $third; Calls = $script:unownedCalls.Count; Log = @($script:unownedLog) }
        }
        $r.First | Should -Be 'failed'
        $r.Second | Should -Be 'paused'
        $r.Third | Should -Be 'failed' -Because 'the pause ends after 15 minutes'
        $r.Calls | Should -Be 2
        @($r.Log | Where-Object { $_ -match 'kennt das Portal reportUnownedMemberships noch nicht' }).Count | Should -BeGreaterThan 0
    }

    It 'returns <Expected> for <Name> and never throws' -ForEach @(
        @{ Name = 'a transport failure'; Reply = 'timeout'; Expected = 'failed' }
        @{ Name = 'an answer without success'; Reply = 'no-success'; Expected = 'unconfirmed' }
        @{ Name = 'an echo of another run'; Reply = 'other-run'; Expected = 'unconfirmed' }
        @{ Name = 'a 500'; Reply = 500; Expected = 'failed' }
    ) {
        $r = Invoke-UnownedScope -Arguments @($script:RunId, $Reply) -Body {
            param($runId, $reply)
            $script:unownedReply = $reply
            $entry = [ordered]@{ vm_id = 17; rollout_revision = 3; probed = [object[]]@(); unowned = [object[]]@() }
            [pscustomobject]@{ Status = (Send-VsUnownedReport -Config @{} -RunId $runId -Entries @($entry)); Paused = $script:VsUnownedReportPausedUntil }
        }
        $r.Status | Should -Be $Expected
        $r.Paused | Should -BeNullOrEmpty -Because 'only an answer of an old portal pauses'
    }
}

Describe 'Device-sync wiring (TS1-K8)' {
    BeforeAll {
        $script:Source = Get-Content -LiteralPath $script:DeviceSyncPath -Raw
        $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:DeviceSyncPath, [ref]$null, [ref]$null)
    }

    It 'adds a probed ID only after its read was not unknown, for desired and owned collections' {
        foreach ($pair in @(
            @{ Read = 'Get-VsDirectMembershipState -CollectionId $collectionId -ResourceId $resourceId'; Add = '$probedCollectionIds.Add($collectionId)' }
            @{ Read = 'Get-VsKnownCollectionMembershipState -CollectionId ([string]$ownedRule.collection_id)'; Add = '$probedCollectionIds.Add([string]$ownedRule.collection_id)' }
        )) {
            $read = $script:Source.IndexOf($pair.Read)
            $add = $script:Source.IndexOf($pair.Add, $read)
            $unknown = $script:Source.IndexOf("if (`$membership.State -eq 'unknown')", $read)
            $read | Should -BeGreaterThan -1
            $unknown | Should -BeGreaterThan $read
            $add | Should -BeGreaterThan $unknown
        }
        ([regex]::Matches($script:Source, '\$probedCollectionIds\.Add\(')).Count | Should -Be 2
    }

    It 'builds the observation from the plan after the complete read, and changes nothing else' {
        $guard = $script:Source.IndexOf('if ($membershipReadUnknown)')
        $plan = $script:Source.IndexOf('$plan = Get-VsMembershipPlan -Desired $desired -Owned $ownedRules -Present $present')
        $build = $script:Source.IndexOf('$unownedObservation = New-VsUnownedObservation -VmId $device.id -RolloutRevision $rolloutRevision -Plan $plan')
        $write = $script:Source.IndexOf('Add-CMDeviceCollectionDirectMembershipRule', $plan)
        $plan | Should -BeGreaterThan $guard
        $build | Should -BeGreaterThan $plan
        $write | Should -BeGreaterThan $build
        $line = $script:Source.Substring($build, $script:Source.IndexOf("`n", $script:Source.IndexOf("`n", $build) + 1) - $build)
        $line | Should -Not -Match 'Add-VsRunCause|itemFailures|dataWarnings|Journal'
    }

    It 'sends once per run after the cause report, outside try and finally' {
        $calls = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Send-VsUnownedReport' }, $true))
        $calls.Count | Should -Be 1
        $calls[0].Extent.Text | Should -BeExactly 'Send-VsUnownedReport -Config $config -RunId $runId -Entries $unownedObservations.ToArray()'
        $parent = $calls[0].Parent
        while ($null -ne $parent) {
            $parent | Should -Not -BeOfType ([System.Management.Automation.Language.TryStatementAst])
            $parent = $parent.Parent
        }
        $script:Source.IndexOf('Send-VsUnownedReport -Config') | Should -BeGreaterThan $script:Source.IndexOf('Send-VsDeviceCauseReport -Config $config -RunId $runId')
        $script:Source | Should -Match "\`$SCRIPT_VERSION = 'device-sync/2\.[2-9]'"
    }
}
