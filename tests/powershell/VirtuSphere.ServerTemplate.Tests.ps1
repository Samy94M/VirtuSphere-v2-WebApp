BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    # Pester can only mock a command that exists; pwsh on Linux has no
    # ScheduledTasks module, so the task cmdlets the installer calls get stubs.
    foreach ($taskCommand in @('Get-ScheduledTask', 'Export-ScheduledTask', 'Register-ScheduledTask', 'Start-ScheduledTask')) {
        if (-not (Get-Command $taskCommand -ErrorAction SilentlyContinue)) {
            Set-Item -Path "function:script:$taskCommand" -Value { param($TaskName, $TaskPath, $Xml, $ErrorAction) }
        }
    }
    $script:ServerInstaller = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'install-VirtuSphere-MECM.ps1'
    # Die extrahierten Bloecke lesen den Installerschalter -ServerOnly; ohne ihn
    # laeuft der volle Vorlagenpfad. Der ServerOnly-Fall setzt ihn lokal.
    $script:ServerOnly = $false
    $script:reporterSource = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'clients'
    $script:requiredReporterFiles = @(
        'VirtuSphere-Client-Common.ps1',
        'VirtuSphere-Client-Logging.ps1',
        'VirtuSphere-Package-Reporter.ps1',
        'VirtuSphere-Package-ReporterHost.ps1'
    )
    $tokens = $null
    $parseErrors = $null
    $installerAst = [System.Management.Automation.Language.Parser]::ParseFile($script:ServerInstaller, [ref]$tokens, [ref]$parseErrors)
    $script:InstallerParseErrors = @($parseErrors)
    . (Join-Path $PSScriptRoot 'VirtuSphere.SourceBlock.ps1')

    $stageTry = @($installerAst.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.TryStatementAst] -and
            $node.Body.Extent.Text -match '\$templateSources' -and
            $node.Body.Extent.Text -match '\$stagedExpectedVersion'
    }, $true) | Sort-Object { $_.Extent.Text.Length } | Select-Object -First 1)[0]
    $stageStatements = if ($stageTry) { @($stageTry.Body.Statements) } else { @() }
    $stageStart = -1
    $stageEnd = -1
    for ($i = 0; $i -lt $stageStatements.Count; $i++) {
        if ($stageStart -lt 0 -and $stageStatements[$i].Extent.Text -match 'New-Item\s+-ItemType\s+Directory\s+-Path\s+\$templateStage') { $stageStart = $i }
        if ($stageStatements[$i].Extent.Text -match '^\s*\$stagedExpectedVersion\s*=') { $stageEnd = $i; break }
    }
    $stageSource = if ($stageStart -ge 0 -and $stageEnd -gt $stageStart) {
        ($stageStatements[$stageStart..($stageEnd - 1)] | ForEach-Object { $_.Extent.Text }) -join "`n"
    } else { '' }
    $script:TemplateStageBlock = if ($stageSource) { New-VsSourceBlock -Path $script:ServerInstaller -Extent $stageStatements[$stageStart..($stageEnd - 1)] } else { $null }
    $script:TemplateStageSource = $stageSource

    $activationTry = @($installerAst.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.TryStatementAst] -and
            $node.Body.Extent.Text -match 'Move-Item\s+-LiteralPath\s+\$templateStage\s+-Destination\s+\$templateDest' -and
            $node.Body.Extent.Text -match '\$liveTemplateDirectories'
    }, $true) | Sort-Object { $_.Extent.Text.Length } | Select-Object -First 1)[0]
    $activationStatements = if ($activationTry) { @($activationTry.Body.Statements) } else { @() }
    $activationStart = -1
    for ($i = 0; $i -lt $activationStatements.Count; $i++) {
        # Seit -ServerOnly steht die Aktivierung in `if (-not $ServerOnly) { ... }`;
        # die Suche nimmt deshalb die erste Anweisung, die die Zuweisung enthaelt.
        if ($activationStatements[$i].Extent.Text -match '(?m)^\s*\$templateBackup\s*=') { $activationStart = $i; break }
    }
    $activationSource = if ($activationStart -ge 0 -and $activationStatements.Count -gt 0) {
        ($activationStatements[$activationStart..($activationStatements.Count - 1)] | ForEach-Object { $_.Extent.Text }) -join "`n"
    } else { '' }
    $script:TemplateActivationBlock = if ($activationSource) { New-VsSourceBlock -Path $script:ServerInstaller -Extent $activationStatements[$activationStart..($activationStatements.Count - 1)] } else { $null }
    $script:TemplateActivationSource = $activationSource

    $restoreFunction = $installerAst.Find(
        { param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Restore-VsInstallTransaction' },
        $true)
    $script:RestoreFunction = $restoreFunction
    if ($restoreFunction) { . (New-VsSourceBlock -Path $script:ServerInstaller -Extent $restoreFunction) }

    foreach ($functionName in @('Get-VsDeclaredScriptInteger', 'New-VsRegistryRollbackSnapshot', 'Set-VsRegistrySecurityDescriptor', 'New-VsTaskRollbackSnapshots')) {
        $functionAst = $installerAst.Find(
            { param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $functionName },
            $true)
        if ($functionAst) { . (New-VsSourceBlock -Path $script:ServerInstaller -Extent $functionAst) }
    }

    function New-TemplateTree {
        param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Label)
        [void][IO.Directory]::CreateDirectory($Root)
        [void][IO.Directory]::CreateDirectory((Join-Path $Root 'nested\empty'))
        [void][IO.Directory]::CreateDirectory((Join-Path $Root 'nested\payload'))
        [IO.File]::WriteAllText((Join-Path $Root 'install.ps1'), ('install-' + $Label), (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $Root 'config.json'), ('{"label":"' + $Label + '"}'), (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $Root 'extra.txt'), ('extra-' + $Label), (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $Root 'nested\payload\data.bin'), ('nested-' + $Label), (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $Root 'nested\.gitkeep'), 'excluded', (New-Object Text.UTF8Encoding($false)))
    }

    function Get-TemplateTreeSnapshot {
        param([Parameter(Mandatory)][string]$Root)
        if (-not (Test-Path -LiteralPath $Root)) { return @('<missing>') }
        $rootPath = (Get-Item -LiteralPath $Root -Force).FullName.TrimEnd('\')
        return @(Get-ChildItem -LiteralPath $Root -Recurse -Force | Sort-Object FullName | ForEach-Object {
            $relative = $_.FullName.Substring($rootPath.Length).TrimStart('\')
            if ($_.PSIsContainer) {
                'D:' + $relative
            } else {
                'F:' + $relative + ':' + [Convert]::ToBase64String([IO.File]::ReadAllBytes($_.FullName))
            }
        })
    }
}

Describe 'Server installer Package_Vorlage transaction (U09)' {
    It 'materialisiert alle transaktionalen Generic Lists ohne den PowerShell-Binderfehler' {
        $installerText = Get-Content -LiteralPath $script:ServerInstaller -Raw

        $installerText | Should -Match 'Values = \$values\.ToArray\(\)'
        $installerText | Should -Match 'return \$snapshots\.ToArray\(\)'
        $installerText | Should -Match 'foreach \(\$name in \$ActivatedFiles\.ToArray\(\)\)'
        $installerText | Should -Match 'return \$errors\.ToArray\(\)'
        $installerText | Should -Not -Match 'Values = @\(\$values\)'
        $installerText | Should -Not -Match 'return @\(\$(snapshots|errors)\)'
    }

    It 'erstellt Registry- und Task-Snapshots mit echten List-object-Inhalten' {
        $registryKey = New-Object psobject
        $registryKey | Add-Member ScriptMethod GetValueNames { @('Alpha', 'Beta') }
        $registryKey | Add-Member ScriptMethod GetValue { param($name, $default, $options) return ('value-' + $name) }
        $registryKey | Add-Member ScriptMethod GetValueKind { param($name) return [Microsoft.Win32.RegistryValueKind]::String }
        $registryKey | Add-Member ScriptMethod GetAccessControl { return 'acl-snapshot' }
        $registryKey | Add-Member ScriptMethod Close {}

        Mock Test-Path { $true }
        Mock Get-Item { $registryKey }
        Mock Get-ScheduledTask { [pscustomobject]@{ State = 'Running' } }
        Mock Export-ScheduledTask { '<Task />' }

        $registrySnapshot = New-VsRegistryRollbackSnapshot -Path 'HKCU:\Software\VirtuSphere-Test'
        $taskSnapshots = @(New-VsTaskRollbackSnapshots -TaskSpecs @(
            @{ Name = 'VirtuSphere MECM Test'; Script = 'test.ps1' }
        ))

        $registrySnapshot.Values.Count | Should -Be 2
        $registrySnapshot.Values[0].Name | Should -Be 'Alpha'
        $registrySnapshot.Acl | Should -Be 'acl-snapshot'
        $taskSnapshots.Count | Should -Be 1
        $taskSnapshots[0].WasRunning | Should -BeTrue
    }

    It 'umgeht den fehlerhaften Registry-Provider fuer ACL-Lesen und -Schreiben' {
        $installerText = Get-Content -LiteralPath $script:ServerInstaller -Raw

        $installerText | Should -Match '\$acl = \$key\.GetAccessControl\(\)'
        $installerText | Should -Match 'RegistryRights\]::ChangePermissions'
        $installerText | Should -Match '\$key\.SetAccessControl\(\$Acl\)'
        $installerText | Should -Not -Match 'Get-Acl\s+-(Literal)?Path\s+\$registryPath'
        $installerText | Should -Not -Match 'Set-Acl\s+-(Literal)?Path\s+\$registryPath'
    }

    It 'behauptet vor dem Transaktionsbeginn keinen ausgefuehrten Rollback' {
        $installerText = Get-Content -LiteralPath $script:ServerInstaller -Raw

        $installerText | Should -Match 'if \(-not \$transactionStarted\)'
        $installerText | Should -Match 'vor Beginn der Transaktion fehlgeschlagen; bestehender Registry-, Datei- und Aufgabenstand wurde nicht veraendert'
    }

    It 'extracts the actual stage, activation and rollback owners without executing the installer' {
        $script:InstallerParseErrors.Count | Should -Be 0
        $script:TemplateStageBlock | Should -Not -BeNullOrEmpty
        $script:TemplateActivationBlock | Should -Not -BeNullOrEmpty
        $script:RestoreFunction | Should -Not -BeNullOrEmpty
        $script:TemplateStageSource | Should -Match 'Get-FileHash -Algorithm SHA256 -LiteralPath \$source\.FullName'
        $script:TemplateStageSource | Should -Not -Match '\$templateDest|ScheduledTask'
        $script:TemplateActivationSource | Should -Match 'Move-Item -LiteralPath \$templateDest -Destination \$templateBackup'
        $script:TemplateActivationSource | Should -Match 'Move-Item -LiteralPath \$templateStage -Destination \$templateDest'
    }

    It 'leaves the live tree exact and untouched when staging copy or hash verification fails' -TestCases @(
        @{ Fault = 'copy' }
        @{ Fault = 'hash' }
    ) {
        param($Fault)
        $caseRoot = Join-Path $TestDrive ('stage-fault-' + $Fault)
        $templateSource = Join-Path $caseRoot 'source'
        $templateStage = Join-Path $caseRoot 'stage'
        $templateDest = Join-Path $caseRoot 'live'
        New-TemplateTree -Root $templateSource -Label 'new'
        New-TemplateTree -Root $templateDest -Label 'old'
        $before = @(Get-TemplateTreeSnapshot -Root $templateDest)

        if ($Fault -eq 'copy') {
            Mock Copy-Item { throw 'injected template copy fault' }
        } else {
            $script:FaultTemplateStage = $templateStage
            Mock Get-FileHash {
                param($Algorithm, $LiteralPath, $ErrorAction)
                $hash = if ([string]$LiteralPath -like ($script:FaultTemplateStage + '*')) { 'STAGED-MISMATCH' } else { 'SOURCE-HASH' }
                [pscustomobject]@{ Hash = $hash }
            }
        }

        { . $script:TemplateStageBlock } | Should -Throw
        @(Get-TemplateTreeSnapshot -Root $templateDest) | Should -Be $before
        Test-Path -LiteralPath (Join-Path $templateDest 'install.ps1') | Should -BeTrue
    }

    It 'activates the complete verified tree over a fresh empty target including extra and nested files' {
        $caseRoot = Join-Path $TestDrive 'fresh-activation'
        $PackagesRoot = Join-Path $caseRoot 'packages'
        $templateSource = Join-Path $caseRoot 'source'
        $templateStage = Join-Path $PackagesRoot '.template-stage'
        $templateDest = Join-Path $PackagesRoot 'Package_Vorlage'
        [void][IO.Directory]::CreateDirectory($templateDest)
        New-TemplateTree -Root $templateSource -Label 'new'

        . $script:TemplateStageBlock
        $verifiedStage = @(Get-TemplateTreeSnapshot -Root $templateStage)
        . $script:TemplateActivationBlock

        @(Get-TemplateTreeSnapshot -Root $templateDest) | Should -Be $verifiedStage
        Test-Path -LiteralPath (Join-Path $templateDest 'extra.txt') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $templateDest 'nested\payload\data.bin') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $templateDest 'nested\empty') -PathType Container | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $templateDest 'nested\.gitkeep') | Should -BeFalse
        $templateActivationStarted | Should -BeTrue
        Test-Path -LiteralPath $templateBackup -PathType Container | Should -BeTrue
        @(Get-TemplateTreeSnapshot -Root $templateBackup).Count | Should -Be 0
    }

    It 'leaves the live template byte-identical and builds no stage under -ServerOnly' {
        $caseRoot = Join-Path $TestDrive 'server-only'
        $PackagesRoot = Join-Path $caseRoot 'packages'
        $templateSource = Join-Path $caseRoot 'source'
        $templateStage = Join-Path $PackagesRoot '.template-stage'
        $templateDest = Join-Path $PackagesRoot 'Package_Vorlage'
        New-TemplateTree -Root $templateSource -Label 'new'
        New-TemplateTree -Root $templateDest -Label 'frozen'
        $frozenTree = @(Get-TemplateTreeSnapshot -Root $templateDest)
        $ServerOnly = [switch]$true
        $templateActivationStarted = $false
        $templateBackup = $null

        . $script:TemplateStageBlock
        . $script:TemplateActivationBlock

        Test-Path -LiteralPath $templateStage | Should -BeFalse
        @(Get-TemplateTreeSnapshot -Root $templateDest) | Should -Be $frozenTree
        $templateActivationStarted | Should -BeFalse
        $templateBackup | Should -BeNullOrEmpty
    }

    It 'restores the exact old tree after activation before restarting the old task' {
        $caseRoot = Join-Path $TestDrive 'rollback-after-activation'
        $PackagesRoot = Join-Path $caseRoot 'packages'
        $templateSource = Join-Path $caseRoot 'source'
        $templateStage = Join-Path $PackagesRoot '.template-stage'
        $templateDest = Join-Path $PackagesRoot 'Package_Vorlage'
        New-TemplateTree -Root $templateSource -Label 'new'
        New-TemplateTree -Root $templateDest -Label 'old'
        [IO.File]::WriteAllText((Join-Path $templateDest 'old-only.txt'), 'must-return', (New-Object Text.UTF8Encoding($false)))
        $oldTree = @(Get-TemplateTreeSnapshot -Root $templateDest)

        . $script:TemplateStageBlock
        $script:installDir = Join-Path $caseRoot 'server-live'
        $script:registryPath = Join-Path $caseRoot 'registry-does-not-exist'
        [void][IO.Directory]::CreateDirectory($script:installDir)
        $activatedFiles = New-Object System.Collections.Generic.List[string]
        $activatedServerFile = 'new-server-file.ps1'
        [IO.File]::WriteAllText((Join-Path $script:installDir $activatedServerFile), 'new-server-content', (New-Object Text.UTF8Encoding($false)))
        [void]$activatedFiles.Add($activatedServerFile)
        $taskSnapshots = @([pscustomobject]@{
            Name = 'VirtuSphere MECM Devices Sync'
            Script = 'mecm_new-device-sync.ps1'
            Existed = $true
            Xml = '<Task />'
            WasRunning = $true
        })
        $script:RollbackEvents = New-Object System.Collections.Generic.List[string]
        $script:TreeSeenAtTaskStart = @()
        $script:RollbackTemplateDestination = $templateDest
        Mock Get-ScheduledTask { $null }
        Mock Register-ScheduledTask { [void]$script:RollbackEvents.Add('register') }
        Mock Start-ScheduledTask {
            [void]$script:RollbackEvents.Add('start')
            $script:TreeSeenAtTaskStart = @(Get-TemplateTreeSnapshot -Root $script:RollbackTemplateDestination)
        }

        $treeAfterActivation = @()
        $faultMessage = $null
        $rollbackErrors = @()
        try {
            . $script:TemplateActivationBlock
            $treeAfterActivation = @(Get-TemplateTreeSnapshot -Root $templateDest)
            throw 'injected fault after template activation'
        } catch {
            $faultMessage = $_.Exception.Message
            $rollbackErrors = @(Restore-VsInstallTransaction `
                -RegistrySnapshot ([pscustomobject]@{ Existed = $false; Values = @(); Acl = $null }) `
                -TaskSnapshots $taskSnapshots -BackupPath $null -ActivatedFiles $activatedFiles `
                -TemplateBackupPath $templateBackup -TemplateDestination $templateDest -TemplateActivationStarted $templateActivationStarted)
        }

        $faultMessage | Should -Be 'injected fault after template activation'
        $treeAfterActivation | Should -Not -Be $oldTree
        $rollbackErrors.Count | Should -Be 0
        @(Get-TemplateTreeSnapshot -Root $templateDest) | Should -Be $oldTree
        $script:TreeSeenAtTaskStart | Should -Be $oldTree
        @($script:RollbackEvents) | Should -Be @('register', 'start')
        Test-Path -LiteralPath $templateBackup | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:installDir $activatedServerFile) | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $templateDest 'old-only.txt') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $templateDest 'extra.txt') -PathType Leaf | Should -BeTrue
    }
}

# AU1 (E-01, E-03): Der Rollback muss auch laufen, solange noch keine Datei
# getauscht und noch keine Aufgabe stillgelegt ist, und der Fehlerausgang des
# Installers muss die Ursache behalten und im Setup-Log hinterlassen. Beides
# laeuft hier wirklich: die Funktion und der aeussere catch stammen per AST aus
# dem Installer.
Describe 'Server installer rollback before the first activated file (AU1 E-01, E-03)' {
    BeforeAll {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ServerInstaller, [ref]$tokens, [ref]$parseErrors)
        $outerTry = @($ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.TryStatementAst] -and
                $node.CatchClauses.Count -eq 1 -and
                $node.CatchClauses[0].Body.Extent.Text -match '\$installError\s*=\s*\$_'
        }, $true))
        $script:InstallFailureTryCount = $outerTry.Count
        $script:InstallFailureBlock = if ($outerTry.Count -eq 1) {
            New-VsSourceBlock -Path $script:ServerInstaller -Extent @($outerTry[0].CatchClauses[0].Body.Statements)
        } else { $null }

        if (-not (Get-Command Write-VsLog -ErrorAction SilentlyContinue)) {
            function script:Write-VsLog { param([string]$Message, [string]$Level = 'INFO', [string]$Context = '-', [string]$Color) }
        }

        # Stubs for the quiesce path; the cases below mock them.
        foreach ($taskCommand in @('Disable-ScheduledTask', 'Stop-ScheduledTask')) {
            if (-not (Get-Command $taskCommand -ErrorAction SilentlyContinue)) {
                Set-Item -Path "function:script:$taskCommand" -Value { param($TaskName, $ErrorAction) }
            }
        }
        function Wait-VsScheduledScriptStopped { param([string]$ScriptPath, [int]$TimeoutSeconds = 30) }

        # Runs the installer's own catch body on a real error record and returns
        # the message it throws. The caller's variables are the installer state.
        function Invoke-TestInstallFailure {
            param([Parameter(Mandatory)][string]$Cause)
            try {
                try { throw $Cause } catch { . $script:InstallFailureBlock }
            } catch {
                return [string]$_.Exception.Message
            }
            return '<catch body did not throw>'
        }

        function New-TestTaskSnapshot {
            [pscustomobject]@{
                Name = 'VirtuSphere MECM Devices Sync'
                Script = 'mecm_new-device-sync.ps1'
                Existed = $true
                Xml = '<Task />'
                WasRunning = $true
            }
        }
    }

    BeforeEach {
        $script:SetupLog = New-Object System.Collections.Generic.List[object]
        $script:TaskEvents = New-Object System.Collections.Generic.List[string]
        Mock Write-VsLog { [void]$script:SetupLog.Add([pscustomobject]@{ Level = $Level; Context = $Context; Message = $Message }) }
        Mock Get-ScheduledTask { $null }
        Mock Register-ScheduledTask { [void]$script:TaskEvents.Add('register') }
        Mock Start-ScheduledTask { [void]$script:TaskEvents.Add('start') }
        Mock Disable-ScheduledTask { }
        Mock Stop-ScheduledTask { }

        $caseRoot = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N'))
        $script:installDir = Join-Path $caseRoot 'server-live'
        $script:registryPath = Join-Path $caseRoot 'registry-does-not-exist'
        $script:CaseBackup = Join-Path $caseRoot '.virtusphere-backup-test'
        [void][IO.Directory]::CreateDirectory($script:installDir)
        [void][IO.Directory]::CreateDirectory($script:CaseBackup)
        [IO.File]::WriteAllText((Join-Path $script:CaseBackup 'VirtuSphere-Logging.ps1'), 'old-logging', (New-Object Text.UTF8Encoding($false)))
        $script:NoRegistry = [pscustomobject]@{ Existed = $false; Values = @(); Acl = $null }
    }

    It 'finds exactly one outer installer catch to execute' {
        $script:InstallFailureTryCount | Should -Be 1
        $script:InstallFailureBlock | Should -Not -BeNullOrEmpty
    }

    It 'binds <Case> and moves the backed-up file back' -ForEach @(
        @{ Case = 'an empty task array'; Tasks = @() }
        @{ Case = 'a null task value'; Tasks = $null }
    ) {
        $activated = New-Object System.Collections.Generic.List[string]

        $rollbackErrors = @(Restore-VsInstallTransaction -RegistrySnapshot $script:NoRegistry -TaskSnapshots $Tasks `
            -BackupPath $script:CaseBackup -ActivatedFiles $activated)

        $rollbackErrors.Count | Should -Be 0
        [IO.File]::ReadAllText((Join-Path $script:installDir 'VirtuSphere-Logging.ps1')) | Should -Be 'old-logging'
        @($script:TaskEvents) | Should -Be @()
    }

    It 'restarts the stopped task when the fault hits after the stop and before the first activated file' {
        $activated = New-Object System.Collections.Generic.List[string]

        $rollbackErrors = @(Restore-VsInstallTransaction -RegistrySnapshot $script:NoRegistry -TaskSnapshots @(New-TestTaskSnapshot) `
            -BackupPath $script:CaseBackup -ActivatedFiles $activated)

        $rollbackErrors.Count | Should -Be 0
        [IO.File]::ReadAllText((Join-Path $script:installDir 'VirtuSphere-Logging.ps1')) | Should -Be 'old-logging'
        @($script:TaskEvents) | Should -Be @('register', 'start')
    }

    It 'disables, stops and waits for a running task before any file moves back, then starts it again' {
        $live = Join-Path $script:installDir 'VirtuSphere-Logging.ps1'
        Mock Get-ScheduledTask { [pscustomobject]@{ State = 'Running' } }
        Mock Disable-ScheduledTask { [void]$script:TaskEvents.Add('disable') }
        Mock Stop-ScheduledTask { [void]$script:TaskEvents.Add('stop') }
        Mock Wait-VsScheduledScriptStopped { [void]$script:TaskEvents.Add(('wait restored={0}' -f [IO.File]::Exists($live))) }
        Mock Register-ScheduledTask { [void]$script:TaskEvents.Add(('register restored={0}' -f [IO.File]::Exists($live))) }
        $activated = New-Object System.Collections.Generic.List[string]

        $rollbackErrors = @(Restore-VsInstallTransaction -RegistrySnapshot $script:NoRegistry -TaskSnapshots @(New-TestTaskSnapshot) `
            -BackupPath $script:CaseBackup -ActivatedFiles $activated)

        $rollbackErrors.Count | Should -Be 0
        @($script:TaskEvents) | Should -Be @('disable', 'stop', 'wait restored=False', 'register restored=True', 'start')
        Should -Invoke Wait-VsScheduledScriptStopped -Times 1 -Exactly -ParameterFilter { $ScriptPath -eq (Join-Path $script:installDir 'mecm_new-device-sync.ps1') }
    }

    It 'moves no file and starts no task while the old process is not proven stopped' {
        Mock Get-ScheduledTask { [pscustomobject]@{ State = 'Running' } }
        Mock Wait-VsScheduledScriptStopped { throw 'PID 4711 ist noch aktiv' }
        $activated = New-Object System.Collections.Generic.List[string]

        $rollbackErrors = @(Restore-VsInstallTransaction -RegistrySnapshot $script:NoRegistry -TaskSnapshots @(New-TestTaskSnapshot) `
            -BackupPath $script:CaseBackup -ActivatedFiles $activated)

        $rollbackErrors.Count | Should -Be 2
        $rollbackErrors[0] | Should -BeLike '*nicht sicher beenden: PID 4711 ist noch aktiv'
        $rollbackErrors[1] | Should -BeLike 'Aufgaben bleiben deaktiviert,*'
        @($script:TaskEvents) | Should -Be @()
        Test-Path -LiteralPath (Join-Path $script:installDir 'VirtuSphere-Logging.ps1') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:CaseBackup 'VirtuSphere-Logging.ps1') -PathType Leaf | Should -BeTrue
    }

    It 'keeps the cause when the transaction has begun but no task and no file was touched' {
        $transactionStarted = $true
        $taskMutationStarted = $false
        $taskRollbacks = @(New-TestTaskSnapshot)
        $registryRollback = $script:NoRegistry
        $installBackup = $null; $installStage = $null; $templateStage = $null; $templateBackup = $null
        $templateDest = Join-Path $TestDrive 'no-template'
        $templateActivationStarted = $false
        $activatedNames = New-Object System.Collections.Generic.List[string]
        $installMode = 'server-only'; $buildLabel = 'abc1234'

        $thrown = Invoke-TestInstallFailure -Cause 'Serverpaket unvollstaendig'

        $thrown | Should -Be 'Installation fehlgeschlagen; vorheriger Registry-, Datei- und Aufgabenstand wurde wiederhergestellt: Serverpaket unvollstaendig'
        @($script:TaskEvents) | Should -Be @() -Because 'untouched tasks must not be re-registered'
        $errorLines = @($script:SetupLog | Where-Object { $_.Level -eq 'ERROR' })
        $errorLines.Count | Should -Be 1
        $errorLines[0].Context | Should -Be 'setup'
        $errorLines[0].Message | Should -Be 'Installation fehlgeschlagen (Modus server-only, Build abc1234): Serverpaket unvollstaendig'
        @($script:SetupLog | Where-Object { $_.Message -like 'Rollback vollstaendig:*' }).Count | Should -Be 1
    }

    It 'rolls back and restarts the tasks when the fault hits before the first activated file' {
        $transactionStarted = $true
        $taskMutationStarted = $true
        $taskRollbacks = @(New-TestTaskSnapshot)
        $registryRollback = $script:NoRegistry
        $installBackup = $script:CaseBackup
        $installStage = $null; $templateStage = $null; $templateBackup = $null
        $templateDest = Join-Path $TestDrive 'no-template'
        $templateActivationStarted = $false
        $activatedNames = New-Object System.Collections.Generic.List[string]
        $installMode = 'server-only'; $buildLabel = 'abc1234'

        $thrown = Invoke-TestInstallFailure -Cause 'Prozess endet nicht binnen 30 s'

        $thrown | Should -Be 'Installation fehlgeschlagen; vorheriger Registry-, Datei- und Aufgabenstand wurde wiederhergestellt: Prozess endet nicht binnen 30 s'
        @($script:TaskEvents) | Should -Be @('register', 'start')
        [IO.File]::ReadAllText((Join-Path $script:installDir 'VirtuSphere-Logging.ps1')) | Should -Be 'old-logging'
        Test-Path -LiteralPath $script:CaseBackup | Should -BeFalse -Because 'a complete rollback removes the emptied backup'
    }

    It 'never loses the cause when the rollback itself throws, and keeps the backup' {
        Mock Restore-VsInstallTransaction { throw 'rollback exploded' }
        $transactionStarted = $true
        $taskMutationStarted = $true
        $taskRollbacks = @(New-TestTaskSnapshot)
        $registryRollback = $script:NoRegistry
        $installBackup = $script:CaseBackup
        $installStage = $null; $templateStage = $null; $templateBackup = $null
        $templateDest = Join-Path $TestDrive 'no-template'
        $templateActivationStarted = $false
        $activatedNames = New-Object System.Collections.Generic.List[string]
        $installMode = 'server-only'; $buildLabel = 'abc1234'

        $thrown = Invoke-TestInstallFailure -Cause 'Move-Item gesperrt'

        $thrown | Should -Be 'Installation fehlgeschlagen: Move-Item gesperrt Rollback unvollstaendig: Rollback abgebrochen, Aufgaben-, Datei- und Registrystand ungeprueft: rollback exploded'
        Test-Path -LiteralPath (Join-Path $script:CaseBackup 'VirtuSphere-Logging.ps1') -PathType Leaf | Should -BeTrue
        $messages = @($script:SetupLog | Where-Object { $_.Level -eq 'ERROR' } | ForEach-Object { $_.Message })
        $messages | Should -Contain 'Installation fehlgeschlagen (Modus server-only, Build abc1234): Move-Item gesperrt'
        $messages | Should -Contain 'Rollback unvollstaendig [1/1]: Rollback abgebrochen, Aufgaben-, Datei- und Registrystand ungeprueft: rollback exploded'
        @($messages | Where-Object { $_ -like '*keine Aufgabe manuell starten*' }).Count | Should -Be 1
    }

    It 'writes every rollback error line to the setup log before it throws' {
        Mock Restore-VsInstallTransaction { 'Datei-Rollback: Zugriff verweigert'; 'Aufgaben bleiben deaktiviert, weil Prozess-, Datei- oder Registry-Rollback nicht vollstaendig belegt ist.' }
        $transactionStarted = $true
        $taskMutationStarted = $true
        $taskRollbacks = @(New-TestTaskSnapshot)
        $registryRollback = $script:NoRegistry
        $installBackup = $script:CaseBackup
        $installStage = $null; $templateStage = $null; $templateBackup = $null
        $templateDest = Join-Path $TestDrive 'no-template'
        $templateActivationStarted = $false
        $activatedNames = New-Object System.Collections.Generic.List[string]
        $installMode = 'server-only'; $buildLabel = 'unbekannt'

        $thrown = Invoke-TestInstallFailure -Cause 'Pruefsumme weicht ab'

        $thrown | Should -Be 'Installation fehlgeschlagen: Pruefsumme weicht ab Rollback unvollstaendig: Datei-Rollback: Zugriff verweigert | Aufgaben bleiben deaktiviert, weil Prozess-, Datei- oder Registry-Rollback nicht vollstaendig belegt ist.'
        $messages = @($script:SetupLog | Where-Object { $_.Level -eq 'ERROR' -and $_.Context -eq 'setup' } | ForEach-Object { $_.Message })
        $messages | Should -Be @(
            'Installation fehlgeschlagen (Modus server-only, Build unbekannt): Pruefsumme weicht ab'
            'Rollback unvollstaendig [1/2]: Datei-Rollback: Zugriff verweigert'
            'Rollback unvollstaendig [2/2]: Aufgaben bleiben deaktiviert, weil Prozess-, Datei- oder Registry-Rollback nicht vollstaendig belegt ist.'
            'Rollback unvollstaendig: keine Aufgabe manuell starten. Zuerst die genannte Abweichung beheben, dann den Installer erneut ausfuehren.'
        )
    }

    It 'logs the cause without a rollback when the fault hits before the transaction' {
        Mock Restore-VsInstallTransaction { throw 'must not run' }
        $transactionStarted = $false
        $taskMutationStarted = $false
        $taskRollbacks = @()
        $registryRollback = $null
        $installBackup = $null; $installStage = $null; $templateStage = $null; $templateBackup = $null
        $templateDest = Join-Path $TestDrive 'no-template'
        $templateActivationStarted = $false
        $activatedNames = New-Object System.Collections.Generic.List[string]
        $installMode = 'server-only'; $buildLabel = 'abc1234'

        $thrown = Invoke-TestInstallFailure -Cause 'Ein anderer VirtuSphere-MECM-Installer ist bereits aktiv.'

        $thrown | Should -Be 'Installation vor Beginn der Transaktion fehlgeschlagen; bestehender Registry-, Datei- und Aufgabenstand wurde nicht veraendert: Ein anderer VirtuSphere-MECM-Installer ist bereits aktiv.'
        Should -Invoke Restore-VsInstallTransaction -Times 0 -Exactly
        @($script:SetupLog | Where-Object { $_.Level -eq 'ERROR' } | ForEach-Object { $_.Message }) |
            Should -Be @('Installation fehlgeschlagen (Modus server-only, Build abc1234): Ein anderer VirtuSphere-MECM-Installer ist bereits aktiv.')
        @($script:SetupLog | Where-Object { $_.Message -like 'Kein Rollback noetig:*' }).Count | Should -Be 1
    }

    It 'still throws the cause when the setup log itself fails' {
        Mock Write-VsLog { throw 'log sink broken' }
        $transactionStarted = $false
        $taskMutationStarted = $false
        $taskRollbacks = @()
        $registryRollback = $null
        $installBackup = $null; $installStage = $null; $templateStage = $null; $templateBackup = $null
        $templateDest = Join-Path $TestDrive 'no-template'
        $templateActivationStarted = $false
        $activatedNames = New-Object System.Collections.Generic.List[string]
        $installMode = 'server-only'; $buildLabel = 'abc1234'

        Invoke-TestInstallFailure -Cause 'Ursache bleibt' | Should -Match ': Ursache bleibt$'
    }
}

# AU1 (E-03): Token-Ausgang und Laufergebnis stehen im Setup-Log, nicht nur auf
# der Konsole. Beide Anweisungen stammen per AST aus dem Installer und laufen.
Describe 'Server installer outcome lines in the setup log (AU1 E-03)' {
    BeforeAll {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ServerInstaller, [ref]$tokens, [ref]$parseErrors)
        $tokenIf = @($ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.IfStatementAst] -and
                $node.Clauses[0].Item1.Extent.Text -match "^\`$tokenResolution\.Source -eq 'kept'$"
        }, $true))
        $script:TokenIfCount = $tokenIf.Count
        $script:TokenBlock = if ($tokenIf.Count -eq 1) { New-VsSourceBlock -Path $script:ServerInstaller -Extent $tokenIf[0] } else { $null }

        # From the closing level up to the final exit: the last statements of the script.
        $statements = @($ast.EndBlock.Statements)
        $first = -1
        for ($i = 0; $i -lt $statements.Count; $i++) { if ($statements[$i].Extent.Text -match '^\$closingLevel\s*=') { $first = $i } }
        $script:ClosingTail = if ($first -ge 0) { @($statements[$first..($statements.Count - 1)] | ForEach-Object { $_.Extent.Text }) } else { @() }
        $script:ClosingBlock = if ($script:ClosingTail.Count -eq 3) { New-VsSourceBlock -Path $script:ServerInstaller -Extent $statements[$first..($first + 1)] } else { $null }

        if (-not (Get-Command Write-VsLog -ErrorAction SilentlyContinue)) {
            function script:Write-VsLog { param([string]$Message, [string]$Level = 'INFO', [string]$Context = '-', [string]$Color) }
        }
        function Write-Ok { param([string]$Message) }
    }

    BeforeEach {
        $script:SetupLog = New-Object System.Collections.Generic.List[object]
        Mock Write-VsLog { [void]$script:SetupLog.Add([pscustomobject]@{ Level = $Level; Context = $Context; Message = $Message }) }
    }

    It 'finds the token outcome and the closing lines to execute' {
        $script:TokenIfCount | Should -Be 1
        $script:ClosingTail.Count | Should -Be 3
        $script:ClosingTail[2] | Should -Be 'exit $finalExitCode' -Because 'the line must follow the transaction and precede the exit'
    }

    It 'logs the token outcome <Source> as <Level> and never the value' -ForEach @(
        @{ Source = 'kept';        Token = 'NEVER-LEAK'; Level = 'INFO'; Expected = '*Token behalten*' }
        @{ Source = 'parameter';   Token = 'NEVER-LEAK'; Level = 'INFO'; Expected = '*Token gesetzt*' }
        @{ Source = 'interactive'; Token = 'NEVER-LEAK'; Level = 'INFO'; Expected = '*Token gesetzt*' }
        @{ Source = 'cleared';     Token = '';           Level = 'WARN'; Expected = '*Token wird GELOESCHT*' }
    ) {
        $tokenResolution = [pscustomobject]@{ Source = $Source; Value = $Token }
        $tokenExists = $true
        $ReportToken = $Token

        . $script:TokenBlock

        $script:SetupLog.Count | Should -Be 1
        $script:SetupLog[0].Context | Should -Be 'setup'
        $script:SetupLog[0].Level | Should -Be $Level
        $script:SetupLog[0].Message | Should -BeLike $Expected
        $script:SetupLog[0].Message | Should -Not -Match 'NEVER-LEAK'
    }

    It 'logs mode, build and <Blockers> open points with exit code <Exit> as <Level>' -ForEach @(
        @{ Blockers = 0; Exit = 0; Level = 'INFO' }
        @{ Blockers = 2; Exit = 1; Level = 'WARN' }
    ) {
        $script:VsInstallBlockers = $Blockers
        $finalExitCode = $Exit
        $installMode = 'server-only'; $buildLabel = 'abc1234'

        . $script:ClosingBlock

        $script:SetupLog.Count | Should -Be 1
        $script:SetupLog[0].Level | Should -Be $Level
        $script:SetupLog[0].Context | Should -Be 'setup'
        $script:SetupLog[0].Message | Should -Be ('Installerlauf beendet (Modus server-only, Build abc1234): {0} offene(r) Punkt(e), Exit-Code {1}.' -f $Blockers, $Exit)
    }

    It 'a broken setup log does not stop the installer before its exit code' {
        Mock Write-VsLog { throw 'log sink broken' }
        $script:VsInstallBlockers = 0
        $finalExitCode = 0
        $installMode = 'upgrade'; $buildLabel = 'abc1234'

        { . $script:ClosingBlock } | Should -Not -Throw
    }
}
