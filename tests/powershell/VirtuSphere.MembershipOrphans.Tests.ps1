BeforeAll {
    # TS1-K7: journal entries of deleted VMs (unambiguous 404 of the VM) and the
    # shared journal revision helper. The production functions are taken from
    # the production files; only portal and log are replaced.
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:MecmDir = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm'
    $script:JournalModule = Join-Path $script:MecmDir 'VirtuSphere-MembershipJournal.ps1'
    $script:DeviceSyncPath = Join-Path $script:MecmDir 'mecm_new-device-sync.ps1'
    $script:CommonPath = Join-Path $script:MecmDir 'VirtuSphere-Common.ps1'
    $script:UpdateIdPath = Join-Path (Join-Path (Join-Path $script:RepoRoot 'Docker') 'WebAPI') 'mecm_updateid.php'
    . $script:JournalModule
    . (Join-Path $PSScriptRoot 'VirtuSphere.SourceBlock.ps1')

    $tokens = $null
    $parseErrors = $null
    $script:DeviceSyncAst = [System.Management.Automation.Language.Parser]::ParseFile($script:DeviceSyncPath, [ref]$tokens, [ref]$parseErrors)
    $script:DeviceSyncSource = Get-Content -LiteralPath $script:DeviceSyncPath -Raw
    $commonAst = [System.Management.Automation.Language.Parser]::ParseFile($script:CommonPath, [ref]$tokens, [ref]$parseErrors)
    function Get-K7Function {
        param($Ast, [string]$Name)
        $Ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $Name }, $true)
    }
    foreach ($name in @('Assert-VsPortalSuccess', 'Get-VsErrorStatusCode', 'Get-VsErrorDetail', 'Get-VsTruncatedUtf8')) {
        . (New-VsSourceBlock -Path $script:CommonPath -Extent (Get-K7Function -Ast $commonAst -Name $name))
    }
    $script:UnknownVmRemoveFunction = Get-K7Function -Ast $script:DeviceSyncAst -Name 'Remove-VsUnknownVmJournalEntries'
    $script:OrphanReplayFunction = Get-K7Function -Ast $script:DeviceSyncAst -Name 'Invoke-VsOrphanJournalReplay'
    $script:OrphanReadFunction = Get-K7Function -Ast $script:DeviceSyncAst -Name 'Read-VsOrphanMembershipState'
    $script:OrphanClearFunction = Get-K7Function -Ast $script:DeviceSyncAst -Name 'Clear-VsOrphanJournalEntriesFromMecm'
    foreach ($function in @($script:UnknownVmRemoveFunction, $script:OrphanReplayFunction, $script:OrphanReadFunction, $script:OrphanClearFunction)) {
        if ($function) { . (New-VsSourceBlock -Path $script:DeviceSyncPath -Extent $function) }
    }

    function New-K7PortalError {
        param([int]$Status, [string]$Body)
        $exception = New-Object System.Exception ('The remote server returned an error: ({0}).' -f $Status)
        $exception | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = $Status }) -Force
        $record = New-Object System.Management.Automation.ErrorRecord $exception, 'HttpError', 'InvalidOperation', $null
        if ($Body) { $record.ErrorDetails = New-Object System.Management.Automation.ErrorDetails($Body) }
        return $record
    }
    function New-K7TransportError {
        New-Object System.Management.Automation.ErrorRecord (New-Object System.Net.WebException 'Unable to connect to the remote server'), 'WebException', 'ConnectionError', $null
    }
    function New-K7JournalPath {
        Join-Path $TestDrive ('membership-journal-{0}.json' -f [guid]::NewGuid().ToString('N'))
    }
    function Add-K7Entry {
        param([string]$Path, [int]$VmId, [string]$CollectionId = 'VS100001', [string]$Change = 'added', [string]$State = 'remote_confirmed',
            [int]$Revision = 3, [string]$ResourceId = '9001', [string]$Reason = '')
        $entry = New-VsMembershipJournalEntry -VmId $VmId -RolloutRevision $Revision -ResourceId $ResourceId -CollectionId $CollectionId `
            -CollectionName ('Collection ' + $CollectionId) -Type package -Change $Change -State $State
        $entry.reason = $Reason
        Set-VsMembershipJournalEntry -Path $Path -Entry $entry
        return $entry
    }

    # Runs the production orphan pass against a real journal on TestDrive.
    # Answers: VM id -> object (returned) or ErrorRecord (thrown). Every API call
    # is recorded with its body; every log line with its level.
    # Membership: $null runs the pass without a MECM reader (TS1-K7 behaviour);
    # a hashtable '<collection>|<resource>' -> present|absent|unknown|throw runs
    # it with one (TS1-K8). Every read is recorded.
    function Invoke-K7OrphanPass {
        param([string]$Path, [hashtable]$Answers = @{}, [string[]]$Queued = @(), [int]$MaxVms = 5, [int]$AfterVmId = 0, [hashtable]$Membership = $null)
        & {
            param($k7Path, $k7Answers, $k7Queued, $k7Max, $k7After, $k7Membership)
            $k7Reads = New-Object System.Collections.Generic.List[string]
            $k7Reader = $null
            if ($null -ne $k7Membership) {
                $k7Reader = {
                    param([string]$CollectionId, [string]$ResourceId)
                    $key = '{0}|{1}' -f $CollectionId, $ResourceId
                    [void]$k7Reads.Add($key)
                    $state = $k7Membership[$key]
                    if ($state -eq 'throw') { throw 'provider down' }
                    if ($null -eq $state) { return 'absent' }
                    return $state
                }.GetNewClosure()
            }
            $k7Calls = New-Object System.Collections.Generic.List[object]
            $k7Logs = New-Object System.Collections.Generic.List[object]
            function Invoke-VsApi {
                param($Config, $Path, $Method, $Body, $TimeoutSec)
                [void]$k7Calls.Add([pscustomobject]@{ path = $Path; method = $Method; body = $Body })
                $answer = $k7Answers[[string]$Body.deviceid]
                if ($answer -is [System.Management.Automation.ErrorRecord]) { throw $answer }
                if ($null -eq $answer) { return [pscustomobject]@{ success = 'Data updated successfully' } }
                return $answer
            }
            function Write-VsLog { param($Level = 'INFO', $Context, $Message) [void]$k7Logs.Add([pscustomobject]@{ Level = $Level; Context = $Context; Message = $Message }) }
            $queuedIds = @{}
            foreach ($id in @($k7Queued)) { $queuedIds[[string]$id] = $true }
            $k7Result = Invoke-VsOrphanJournalReplay -Config @{} -QueuedVmIds $queuedIds -JournalPath $k7Path -MaxVms $k7Max -AfterVmId $k7After -ReadMembership $k7Reader
            [pscustomobject]@{ result = $k7Result; calls = $k7Calls.ToArray(); logs = $k7Logs.ToArray(); reads = $k7Reads.ToArray() }
        } $Path $Answers $Queued $MaxVms $AfterVmId $Membership
    }
}

Describe 'Journal revision of this device (TS1-K7 helper)' {
    It 'returns <Expected> for <Name>' -ForEach @(
        @{ Name = 'integer 3'; Value = 3; Expected = 3 }
        @{ Name = 'string 7'; Value = '7'; Expected = 7 }
        @{ Name = 'int64 from JSON'; Value = [long]12; Expected = 12 }
        @{ Name = 'null'; Value = $null; Expected = 1 }
        @{ Name = 'empty string'; Value = ''; Expected = 1 }
        @{ Name = 'zero'; Value = 0; Expected = 1 }
        @{ Name = 'negative'; Value = -2; Expected = 1 }
        @{ Name = 'text'; Value = 'abc'; Expected = 1 }
    ) {
        $revision = Get-VsJournalRevision -RolloutRevision $Value
        $revision | Should -Be $Expected
        $revision | Should -BeOfType [int]
    }

    It 'always yields a revision the journal accepts' {
        foreach ($value in @($null, '', 0, -1, 'x', 1, 5)) {
            $entry = New-VsMembershipJournalEntry -VmId 17 -RolloutRevision (Get-VsJournalRevision -RolloutRevision $value) -ResourceId '9001' -CollectionId 'VS100001' -CollectionName 'A' -Type package -Change added
            Test-VsMembershipJournalEntry -Entry $entry | Should -BeTrue
        }
    }

    It 'is the one revision for create, replay and clearance in the device sync (derived)' {
        $assign = [regex]::Matches($script:DeviceSyncSource, '\$deviceJournalRevision\s*=\s*Get-VsJournalRevision\s+-RolloutRevision\s+\$rolloutRevision')
        $assign.Count | Should -Be 1
        $script:DeviceSyncSource | Should -Not -Match 'journalRevision\s*=\s*if' -Because 'the local fallback copies are gone'
        $script:DeviceSyncSource | Should -Not -Match 'rollout_revision\s+-ne\s+\[int\]\$rolloutRevision' -Because 'the replay compares with the helper value'

        $creates = @($script:DeviceSyncAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'New-VsMembershipJournalEntry' }, $true))
        $creates.Count | Should -BeGreaterOrEqual 3
        foreach ($create in $creates) {
            $create.Extent.Text | Should -Match '-RolloutRevision\s+\$deviceJournalRevision\s' -Because 'every journal entry is created with the helper value'
            $create.Extent.StartOffset | Should -BeGreaterThan $assign[0].Index
        }
        $compares = [regex]::Matches($script:DeviceSyncSource, '\[int\]\$(candidate|journalEntry)\.rollout_revision\s+-ne\s+(\S+)')
        $compares.Count | Should -BeGreaterOrEqual 3
        foreach ($compare in $compares) { $compare.Groups[2].Value | Should -BeExactly '$deviceJournalRevision' }
        $clearances = @($script:DeviceSyncAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Clear-VsUncertainJournalEntries' }, $true))
        $clearances.Count | Should -Be 1
        $clearances[0].Extent.Text | Should -Match '-RolloutRevision\s+\$deviceJournalRevision\s'
    }
}

Describe 'Unambiguous 404 of the VM (TS1-K7)' {
    It 'recognises exactly status 404 with the envelope {"error":"Unknown VM id"}' {
        Test-VsPortalUnknownVm -ErrorRecord (New-K7PortalError -Status 404 -Body '{"error":"Unknown VM id"}') | Should -BeTrue
        Test-VsPortalUnknownVm -ErrorRecord (New-K7PortalError -Status 404 -Body ' { "error" : "Unknown VM id" } ') | Should -BeTrue
    }

    It 'never calls <Name> unambiguous' -ForEach @(
        @{ Name = '404 with an HTML page'; Status = 404; Body = '<html><body>Not Found</body></html>' }
        @{ Name = '404 without a body'; Status = 404; Body = '' }
        @{ Name = '404 with another error'; Status = 404; Body = '{"error":"Not found"}' }
        @{ Name = '404 with different case'; Status = 404; Body = '{"error":"unknown vm id"}' }
        @{ Name = '404 with a message field'; Status = 404; Body = '{"message":"Unknown VM id"}' }
        @{ Name = '404 with an extra field'; Status = 404; Body = '{"error":"Unknown VM id","detail":"x"}' }
        @{ Name = '404 with a JSON string'; Status = 404; Body = '"Unknown VM id"' }
        @{ Name = '404 with a JSON array'; Status = 404; Body = '[{"error":"Unknown VM id"}]' }
        @{ Name = '409 with the text'; Status = 409; Body = '{"error":"Unknown VM id"}' }
        @{ Name = '400 with the text'; Status = 400; Body = '{"error":"Unknown VM id"}' }
        @{ Name = '500 with the text'; Status = 500; Body = '{"error":"Unknown VM id"}' }
        @{ Name = '503'; Status = 503; Body = '' }
    ) {
        Test-VsPortalUnknownVm -ErrorRecord (New-K7PortalError -Status $Status -Body $Body) | Should -BeFalse
    }

    It 'never calls a transport failure, a thrown text or nothing unambiguous' {
        Test-VsPortalUnknownVm -ErrorRecord (New-K7TransportError) | Should -BeFalse
        $thrown = $null
        try { throw 'Portal hat reportMembership nicht bestaetigt: Antwort ohne success-Feld.' } catch { $thrown = $_ }
        Test-VsPortalUnknownVm -ErrorRecord $thrown | Should -BeFalse
        Test-VsPortalUnknownVm -ErrorRecord $null | Should -BeFalse
    }

    It 'mirrors the refusal of mecm_updateid.php for both actions' {
        $php = Get-Content -LiteralPath $script:UpdateIdPath -Raw
        $refusals = [regex]::Matches($php, "machine_api_json\(\['error' => 'Unknown VM id'\], 404\)")
        $refusals.Count | Should -Be 2 -Because 'reportMembership and updateDevice refuse an unknown VM with the same envelope'
        $reportBranch = $php.IndexOf("if (`$action === 'reportMembership')")
        $reportBranch | Should -BeGreaterThan -1
        $refusals[0].Index | Should -BeGreaterThan $reportBranch
        (Get-Content -LiteralPath $script:JournalModule -Raw) | Should -Match ([regex]::Escape("[string]`$parsed.error, 'Unknown VM id', [StringComparison]::Ordinal"))
    }
}

Describe 'Removal of a deleted VM''s journal entries (Remove-VsUnknownVmJournalEntries)' {
    BeforeEach {
        $script:Path = New-K7JournalPath
        $script:A = Add-K7Entry -Path $script:Path -VmId 17 -CollectionId 'VS100001'
        $script:B = Add-K7Entry -Path $script:Path -VmId 17 -CollectionId 'VS100002' -State 'uncertain' -Reason 'portal_http_404'
        $script:C = Add-K7Entry -Path $script:Path -VmId 17 -CollectionId 'VS100003' -Change 'removed' -State 'intent'
        $script:Other = Add-K7Entry -Path $script:Path -VmId 18 -CollectionId 'VS100001'
    }

    It 'removes every entry of that VM in ONE replacement and keeps other VMs' {
        $result = & {
            param($path)
            $replacements = New-Object System.Collections.Generic.List[object]
            $logs = New-Object System.Collections.Generic.List[object]
            function Remove-VsMembershipJournalEntries {
                param($Path, $OperationIds)
                [void]$replacements.Add(@($OperationIds))
                $journal = Read-VsMembershipJournal -Path $Path
                $set = @($OperationIds)
                Write-VsMembershipJournal -Path $Path -Entries @($journal.entries | Where-Object { $set -notcontains [string]$_.operation_id })
            }
            function Write-VsLog { param($Level = 'INFO', $Context, $Message) [void]$logs.Add([pscustomobject]@{ Level = $Level; Message = $Message }) }
            $count = Remove-VsUnknownVmJournalEntries -VmId 17 -JournalPath $path -Context 'VM-A' -Trigger 'replay_listed_vm'
            [pscustomobject]@{ count = $count; replacements = $replacements.ToArray(); logs = $logs.ToArray() }
        } $script:Path

        $result.count | Should -Be 3
        @($result.replacements).Count | Should -Be 1
        @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 17).Count | Should -Be 0
        @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 18)[0].operation_id | Should -Be $script:Other.operation_id
        @($result.logs).Count | Should -Be 3 -Because 'every removal is one line with its reason'
        foreach ($line in $result.logs) {
            $line.Message | Should -Match '^Journaleintrag entfernt, VM im Portal geloescht \(404 Unknown VM id, replay_listed_vm\): vm=17 '
        }
        ($result.logs.Message -join "`n") | Should -Match 'zustand=uncertain grund=portal_http_404'
        ($result.logs.Message -join "`n") | Should -Match 'aktion=removed collection=Collection VS100003 \(VS100003\) zustand=intent'
    }

    It 'writes no removal line when the journal replacement fails' {
        $result = & {
            param($path)
            $logs = New-Object System.Collections.Generic.List[object]
            function Remove-VsMembershipJournalEntries { param($Path, $OperationIds) throw 'Membership-Journal ist voll.' }
            function Write-VsLog { param($Level = 'INFO', $Context, $Message) [void]$logs.Add($Message) }
            $thrown = $null
            try { [void](Remove-VsUnknownVmJournalEntries -VmId 17 -JournalPath $path -Trigger 'replay_listed_vm') } catch { $thrown = $_.Exception.Message }
            [pscustomobject]@{ thrown = $thrown; logs = $logs.ToArray() }
        } $script:Path
        $result.thrown | Should -BeExactly 'Membership-Journal ist voll.'
        @($result.logs).Count | Should -Be 0
        @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 17).Count | Should -Be 3
    }

    It 'does nothing for a VM without entries' {
        $result = & {
            param($path)
            function Write-VsLog { param($Level, $Context, $Message) throw 'no line expected' }
            Remove-VsUnknownVmJournalEntries -VmId 99 -JournalPath $path -Trigger 'replay_unlisted_vm'
        } $script:Path
        $result | Should -Be 0
        @((Read-VsMembershipJournal -Path $script:Path).entries).Count | Should -Be 4
    }

    It 'only removes journal entries: no portal report, no MECM rule, one removal (AST)' {
        $script:UnknownVmRemoveFunction | Should -Not -BeNullOrEmpty
        $names = @($script:UnknownVmRemoveFunction.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
        foreach ($forbidden in @('Invoke-VsApi', 'Add-CMDeviceCollectionDirectMembershipRule', 'Remove-CMDeviceCollectionDirectMembershipRule', 'Set-VsMembershipJournalEntry', 'Set-VsMembershipJournalState')) {
            $names | Should -Not -Contain $forbidden
        }
        @($names | Where-Object { $_ -eq 'Remove-VsMembershipJournalEntries' }).Count | Should -Be 1
    }

    It 'is called only where Test-VsPortalUnknownVm decided (derived)' {
        $calls = @($script:DeviceSyncAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Remove-VsUnknownVmJournalEntries' }, $true))
        $calls.Count | Should -Be 2 -Because 'the listed replay and the orphan pass'
        foreach ($call in $calls) {
            $guard = $call.Parent
            while ($null -ne $guard -and -not ($guard -is [System.Management.Automation.Language.IfStatementAst])) { $guard = $guard.Parent }
            $guard | Should -Not -BeNullOrEmpty
            $guard.Clauses[0].Item1.Extent.Text | Should -Match '^Test-VsPortalUnknownVm -ErrorRecord \$replayError$'
            $catch = $guard.Parent
            while ($null -ne $catch -and -not ($catch -is [System.Management.Automation.Language.CatchClauseAst])) { $catch = $catch.Parent }
            $catch | Should -Not -BeNullOrEmpty -Because 'only a refused reportMembership reaches it'
        }
    }
}

Describe 'Journal entries of VMs outside getDeviceList (Invoke-VsOrphanJournalReplay)' {
    BeforeEach {
        $script:Path = New-K7JournalPath
    }

    It 'removes all entries of a VM whose replay the portal answers with an unambiguous 404' {
        $add = Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001'
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100002' -State 'uncertain' -Reason 'remote_add_not_confirmed')
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100003' -Change 'removed' -State 'intent')
        $pass = Invoke-K7OrphanPass -Path $script:Path -Answers @{ '21' = (New-K7PortalError -Status 404 -Body '{"error":"Unknown VM id"}') }

        @($pass.calls).Count | Should -Be 1
        $pass.calls[0].path | Should -BeExactly '/mecm_updateid.php?action=reportMembership'
        $pass.calls[0].body.deviceid | Should -Be 21
        $pass.calls[0].body.rollout_revision | Should -Be 3
        @($pass.calls[0].body.memberships).Count | Should -Be 1
        $pass.calls[0].body.memberships[0].collection_id | Should -BeExactly $add.collection_id
        $pass.calls[0].body.memberships[0].change | Should -BeExactly 'added'
        $pass.result.Removed | Should -Be 3
        @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 21).Count | Should -Be 0
        @($pass.logs | Where-Object { $_.Message -match '^Journaleintrag entfernt, VM im Portal geloescht \(404 Unknown VM id, replay_unlisted_vm\): vm=21 ' }).Count | Should -Be 3
    }

    It 'keeps every entry for <Name>' -ForEach @(
        @{ Name = '409'; MakeError = { New-K7PortalError -Status 409 -Body '{"error":"Veraltete Rolloutrevision"}' } }
        @{ Name = '404 with an HTML body'; MakeError = { New-K7PortalError -Status 404 -Body '<html>Not Found</html>' } }
        @{ Name = '404 without a body'; MakeError = { New-K7PortalError -Status 404 -Body '' } }
        @{ Name = '500'; MakeError = { New-K7PortalError -Status 500 -Body '{"error":"Interner Serverfehler"}' } }
        @{ Name = 'a transport failure'; MakeError = { New-K7TransportError } }
    ) {
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001')
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100002' -State 'uncertain')
        $before = [IO.File]::ReadAllBytes($script:Path)
        $pass = Invoke-K7OrphanPass -Path $script:Path -Answers @{ '21' = (& $MakeError) }

        $pass.result.Removed | Should -Be 0
        $pass.result.Acknowledged | Should -Be 0
        $pass.result.Kept | Should -Be 1
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:Path)) | Should -BeExactly ([Convert]::ToBase64String($before)) -Because 'the journal is not even rewritten'
        @($pass.logs | Where-Object { $_.Level -eq 'WARN' -and $_.Message -match 'nicht quittiert; Eintraege bleiben' }).Count | Should -Be 1
    }

    It 'acknowledges a confirmed add of a VM that still exists, with its paired confirmed remove, and keeps the rest' {
        $add = Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001'
        $pair = Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001' -Change 'removed'
        $otherRevision = Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001' -Change 'removed' -Revision 2
        $uncertain = Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100002' -State 'uncertain'
        $pass = Invoke-K7OrphanPass -Path $script:Path

        $pass.result.Acknowledged | Should -Be 2
        $left = @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 21 | ForEach-Object { $_.operation_id })
        $left | Should -Not -Contain $add.operation_id
        $left | Should -Not -Contain $pair.operation_id
        $left | Should -Contain $otherRevision.operation_id
        $left | Should -Contain $uncertain.operation_id
    }

    It 'never reports an intent, uncertain or removed entry and names a VM it cannot ask about' {
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001' -State 'uncertain' -Reason 'portal_http_404')
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100002' -State 'intent')
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100003' -Change 'removed')
        $before = [IO.File]::ReadAllBytes($script:Path)
        $pass = Invoke-K7OrphanPass -Path $script:Path -Answers @{ '21' = (New-K7PortalError -Status 404 -Body '{"error":"Unknown VM id"}') }

        @($pass.calls).Count | Should -Be 0
        $pass.result.Kept | Should -Be 1
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:Path)) | Should -BeExactly ([Convert]::ToBase64String($before))
        @($pass.logs | Where-Object { $_.Level -eq 'WARN' -and $_.Message -match 'ohne bestaetigtes Add; kein Replay moeglich' }).Count | Should -Be 1
    }

    It 'leaves VMs of the current device list to the per-VM replay' {
        [void](Add-K7Entry -Path $script:Path -VmId 17 -CollectionId 'VS100001')
        $pass = Invoke-K7OrphanPass -Path $script:Path -Queued @('17') -Answers @{ '17' = (New-K7PortalError -Status 404 -Body '{"error":"Unknown VM id"}') }
        @($pass.calls).Count | Should -Be 0
        @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 17).Count | Should -Be 1
    }

    It 'asks about at most MaxVms VMs per pass and continues after the last one' {
        foreach ($vm in 31, 32, 33) { [void](Add-K7Entry -Path $script:Path -VmId $vm -CollectionId 'VS100001') }
        $refuse = @{ '31' = (New-K7PortalError -Status 409 -Body '{}'); '32' = (New-K7PortalError -Status 409 -Body '{}'); '33' = (New-K7PortalError -Status 409 -Body '{}') }

        $first = Invoke-K7OrphanPass -Path $script:Path -Answers $refuse -MaxVms 2
        @($first.calls | ForEach-Object { [int]$_.body.deviceid }) | Should -Be @(31, 32)
        $first.result.LastVmId | Should -Be 32

        $second = Invoke-K7OrphanPass -Path $script:Path -Answers $refuse -MaxVms 2 -AfterVmId $first.result.LastVmId
        @($second.calls | ForEach-Object { [int]$_.body.deviceid }) | Should -Be @(33, 31) -Because 'a VM that always refuses cannot starve the others'
    }

    It 'ends the pass at a failure without an HTTP status' {
        foreach ($vm in 41, 42) { [void](Add-K7Entry -Path $script:Path -VmId $vm -CollectionId 'VS100001') }
        $pass = Invoke-K7OrphanPass -Path $script:Path -Answers @{ '41' = (New-K7TransportError); '42' = (New-K7PortalError -Status 404 -Body '{"error":"Unknown VM id"}') }
        @($pass.calls).Count | Should -Be 1
        @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 42).Count | Should -Be 1
    }

    It 'returns an empty result for an empty journal' {
        $pass = Invoke-K7OrphanPass -Path $script:Path
        @($pass.calls).Count | Should -Be 0
        $pass.result.Probed | Should -Be 0
        $pass.result.LastVmId | Should -Be 0
    }

    It 'writes no membership and never adopts (AST)' {
        $script:OrphanReplayFunction | Should -Not -BeNullOrEmpty
        $names = @($script:OrphanReplayFunction.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
        foreach ($forbidden in @('Add-CMDeviceCollectionDirectMembershipRule', 'Remove-CMDeviceCollectionDirectMembershipRule', 'Get-CMDeviceCollectionDirectMembershipRule', 'Set-VsMembershipJournalEntry', 'Set-VsMembershipJournalState')) {
            $names | Should -Not -Contain $forbidden
        }
        $script:OrphanReplayFunction.Extent.Text | Should -Not -Match 'explicitly_adopted|updateDevice'
    }

    It 'is wired after the complete device list, throttled, and a failed pass is a data warning that never ends the run' {
        $list = $script:DeviceSyncSource.IndexOf("Invoke-VsApi -Config `$config -Path '/mecm-api.php?action=getDeviceList'")
        $queued = $script:DeviceSyncSource.IndexOf('$queuedDeviceIds[$queuedKey] = $true')
        $call = $script:DeviceSyncSource.IndexOf('Invoke-VsOrphanJournalReplay -Config $config -QueuedVmIds $queuedDeviceIds')
        $empty = $script:DeviceSyncSource.IndexOf('if ($devices.Count -eq 0)')
        $list | Should -BeGreaterThan -1
        $queued | Should -BeGreaterThan $list
        $call | Should -BeGreaterThan $queued
        $call | Should -BeLessThan $empty -Because 'an idle run also asks about deleted VMs'

        $invocation = @($script:DeviceSyncAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Invoke-VsOrphanJournalReplay' }, $true))
        $invocation.Count | Should -Be 1
        $try = $invocation[0].Parent
        while ($null -ne $try -and -not ($try -is [System.Management.Automation.Language.TryStatementAst])) { $try = $try.Parent }
        $try | Should -Not -BeNullOrEmpty
        $try.Body.Extent.Text | Should -Match 'Invoke-VsOrphanJournalReplay'
        @($try.CatchClauses).Count | Should -Be 1
        $catchText = $try.CatchClauses[0].Body.Extent.Text
        $catchText | Should -Match '\$dataWarnings\+\+' -Because 'a pass that failed on the journal reaches the run report'
        $catchText | Should -Not -Match '\bthrow\b|\$outcome|\$itemFailures|Add-VsRunCause' -Because 'it never ends the run and needs no new cause code'
        $throttle = $try.Parent
        while ($null -ne $throttle -and -not ($throttle -is [System.Management.Automation.Language.IfStatementAst])) { $throttle = $throttle.Parent }
        $throttle.Clauses[0].Item1.Extent.Text | Should -BeExactly '$scanStart -ge $script:VsOrphanJournalSweepDue'
        $throttle.Clauses[0].Item2.Extent.Text | Should -Match '\$script:VsOrphanJournalSweepDue = \$scanStart\.AddSeconds\(\$script:VsOrphanJournalSweepSeconds\)[\s\S]*try'
        $script:DeviceSyncSource | Should -Match '\$script:VsOrphanJournalSweepSeconds = 3600'
        $script:DeviceSyncSource | Should -Match '\$script:VsOrphanJournalSweepMaxVms = 5'
    }
}

# TS1-K8 (ADR-0034 Amendment 11, user decision 28.11.2026 "Aus MECM lesen"): the
# orphan pass with a MECM reader clears from the membership actually read and
# never removes a rule. Same production functions, same real journal.
Describe 'Orphan pass reads MECM (TS1-K8)' {
    BeforeEach {
        $script:Path = New-K7JournalPath
    }

    It 'clears every entry without a rule of a VM without a confirmed add, in ONE replacement, and asks the portal nothing' {
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001' -State 'uncertain' -Reason 'remote_add_not_confirmed')
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100002' -State 'intent')
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100003' -Change 'removed')
        $pass = Invoke-K7OrphanPass -Path $script:Path -Membership @{}

        @($pass.calls).Count | Should -Be 0
        @($pass.reads) | Should -Be @('VS100001|9001', 'VS100002|9001', 'VS100003|9001') -Because 'the entry''s own CollectionID and ResourceID are read'
        $pass.result.Cleared | Should -Be 3
        $pass.result.Kept | Should -Be 0
        @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 21).Count | Should -Be 0
        @($pass.logs | Where-Object { $_.Level -eq 'INFO' -and $_.Message -match '^Journaleintrag einer VM ausserhalb der Geraeteliste aus MECM geklaert, keine Regel vorhanden: vm=21 .* anlass=no_confirmed_add$' }).Count | Should -Be 3
    }

    It 'keeps an entry whose rule exists, names the manual step, and never removes the rule' {
        $kept = Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001' -State 'uncertain'
        $gone = Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100002' -State 'intent'
        $pass = Invoke-K7OrphanPass -Path $script:Path -Membership @{ 'VS100001|9001' = 'present' }

        $left = @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 21 | ForEach-Object { $_.operation_id })
        $left | Should -Contain $kept.operation_id
        $left | Should -Not -Contain $gone.operation_id
        $pass.result.Kept | Should -Be 1
        $warn = @($pass.logs | Where-Object { $_.Level -eq 'WARN' -and $_.Message -match 'bleibt, Regel in MECM vorhanden' })
        $warn.Count | Should -Be 1
        $warn[0].Message | Should -Match 'VirtuSphere entfernt die Regel nie selbst\. Handgriff: '
    }

    It 'changes nothing and ends the pass when the membership cannot be read (<Name>)' -ForEach @(
        @{ Name = 'unknown'; State = 'unknown' }
        @{ Name = 'reader throws'; State = 'throw' }
    ) {
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001' -State 'uncertain')
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100002' -State 'intent')
        [void](Add-K7Entry -Path $script:Path -VmId 22 -CollectionId 'VS100001' -State 'intent')
        $before = [IO.File]::ReadAllBytes($script:Path)
        $pass = Invoke-K7OrphanPass -Path $script:Path -Membership @{ 'VS100001|9001' = $State }

        [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:Path)) | Should -BeExactly ([Convert]::ToBase64String($before))
        @($pass.reads) | Should -Be @('VS100001|9001') -Because 'nothing after an unreadable state is read, VM 22 waits for the next pass'
        $pass.result.Cleared | Should -Be 0
    }

    It 'reports a confirmed add only after its rule was read present on the entry''s ResourceID' {
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001' -ResourceId '9001')
        $pass = Invoke-K7OrphanPass -Path $script:Path -Membership @{ 'VS100001|9001' = 'present' }
        @($pass.reads) | Should -Be @('VS100001|9001')
        @($pass.calls).Count | Should -Be 1
        $pass.result.Acknowledged | Should -Be 1
    }

    It 'never reports a confirmed add whose rule is gone, and clears it from MECM (ResourceID check)' {
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001')
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100002' -State 'uncertain')
        $pass = Invoke-K7OrphanPass -Path $script:Path -Membership @{ 'VS100002|9001' = 'present' }

        @($pass.calls).Count | Should -Be 0
        $pass.result.Cleared | Should -Be 1
        $pass.result.Kept | Should -Be 1
        @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 21 | ForEach-Object { $_.collection_id }) | Should -Be @('VS100002')
        @($pass.logs | Where-Object { $_.Message -match 'anlass=resource_check' }).Count | Should -Be 2
    }

    It 'does not report and ends the pass when the confirmed add cannot be read' {
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001')
        [void](Add-K7Entry -Path $script:Path -VmId 22 -CollectionId 'VS100001' -ResourceId '9002')
        $pass = Invoke-K7OrphanPass -Path $script:Path -Membership @{ 'VS100001|9001' = 'unknown' }
        @($pass.calls).Count | Should -Be 0
        @($pass.reads) | Should -Be @('VS100001|9001')
        @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 21).Count | Should -Be 1
    }

    It 'clears from MECM after a lasting 409 instead of asking again forever' {
        $add = Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001' -Revision 2
        $stale = Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100002' -Revision 2 -State 'uncertain'
        $answers = @{ '21' = (New-K7PortalError -Status 409 -Body '{"error":"Veraltete Rolloutrevision"}') }
        $pass = Invoke-K7OrphanPass -Path $script:Path -Answers $answers -Membership @{ 'VS100001|9001' = 'present' }

        @($pass.calls).Count | Should -Be 1
        $left = @(Get-VsMembershipJournalEntriesForVm -Path $script:Path -VmId 21 | ForEach-Object { $_.operation_id })
        $left | Should -Contain $add.operation_id -Because 'its rule exists; VirtuSphere never removes it'
        $left | Should -Not -Contain $stale.operation_id
        @($pass.logs | Where-Object { $_.Message -match 'mit 409 abgelehnt' }).Count | Should -Be 1
        @($pass.logs | Where-Object { $_.Message -match 'anlass=portal_409' }).Count | Should -Be 2
    }

    It 'still removes every entry after an unambiguous 404, without reading the other entries' {
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001')
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100002' -State 'uncertain')
        $pass = Invoke-K7OrphanPass -Path $script:Path -Answers @{ '21' = (New-K7PortalError -Status 404 -Body '{"error":"Unknown VM id"}') } -Membership @{ 'VS100001|9001' = 'present' }
        $pass.result.Removed | Should -Be 2
        @($pass.reads) | Should -Be @('VS100001|9001')
    }

    It 'keeps every entry for a non-409 refusal with a reader as without one' {
        [void](Add-K7Entry -Path $script:Path -VmId 21 -CollectionId 'VS100001')
        $before = [IO.File]::ReadAllBytes($script:Path)
        $pass = Invoke-K7OrphanPass -Path $script:Path -Answers @{ '21' = (New-K7PortalError -Status 500 -Body '{}') } -Membership @{ 'VS100001|9001' = 'present' }
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:Path)) | Should -BeExactly ([Convert]::ToBase64String($before))
        $pass.result.Kept | Should -Be 1
    }

    It 'only reads and removes journal entries: no report, no MECM write (AST)' {
        foreach ($function in @($script:OrphanClearFunction, $script:OrphanReadFunction)) {
            $function | Should -Not -BeNullOrEmpty
            $names = @($function.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
            foreach ($forbidden in @('Invoke-VsApi', 'Add-CMDeviceCollectionDirectMembershipRule', 'Remove-CMDeviceCollectionDirectMembershipRule', 'Get-CMDeviceCollectionDirectMembershipRule', 'Set-VsMembershipJournalEntry', 'Set-VsMembershipJournalState')) {
                $names | Should -Not -Contain $forbidden
            }
        }
        @($script:OrphanClearFunction.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Remove-VsMembershipJournalEntries' }, $true)).Count | Should -Be 1
    }

    It 'is wired with the lazy MECM reader of the device sync' {
        $script:DeviceSyncSource | Should -Match ([regex]::Escape('-AfterVmId $script:VsOrphanJournalSweepCursor -ReadMembership $script:VsOrphanMembershipReader'))
        $reader = [regex]::Match($script:DeviceSyncSource, '(?s)\$script:VsOrphanMembershipReader = \{(.*?)\n\}')
        $reader.Success | Should -BeTrue
        $reader.Groups[1].Value | Should -Match 'Initialize-VsCmSite -Config \$script:config'
        $reader.Groups[1].Value | Should -Match "return 'unknown'"
        $reader.Groups[1].Value | Should -Match 'Get-VsDirectMembershipState -CollectionId \$CollectionId -ResourceId \$ResourceId'
    }
}
