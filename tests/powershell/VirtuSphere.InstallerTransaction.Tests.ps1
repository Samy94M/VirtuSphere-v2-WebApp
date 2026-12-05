# AU11, T-01: der vollstaendige Lauf von install-VirtuSphere-MECM.ps1
# (-Upgrade -ServerOnly) und sein Rollback, ausgefuehrt statt gelesen.
#
# Echt laufen: Skriptrumpf, Staging, Dateitausch, Manifest, Registrywerte samt
# Typ, Rollback, Fehlerausgang und das Setup-Log. Stellvertreter sind die
# Aufgabenplanung (samt Prozessen), CIM, Portal, SMS-Provider und der
# ACL-Schreiber; Dateien liegen in TestDrive, die Registry in einem
# Wegwerfschluessel unter HKCU (wie ClientStaticIpStatus; das Pester-Laufwerk
# schaltet run-pester wegen paralleler Laeufe nur bei Bedarf ein).
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.InstallerTransaction.Tests.ps1

BeforeDiscovery {
    $script:OnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT

    # Jede Stelle, an der der Lauf nach Beginn der Transaktion abbricht. Fault
    # ist die Operation, At ihre laufende Nummer (1-basiert).
    $script:AbortPoints = @(
        @{ Case = 'beim Haerten der Registry-Rechte'; Fault = 'acl'; At = 1; TasksTouched = $false }
        @{ Case = 'beim Schreiben eines Registrywerts'; Fault = 'New-ItemProperty:InstalledBuild'; At = 1; TasksTouched = $false }
        @{ Case = 'beim Kopieren ins Staging'; Fault = 'Copy-Item'; At = 3; TasksTouched = $false }
        @{ Case = 'beim Deaktivieren der zweiten Aufgabe'; Fault = 'disable'; At = 2; TasksTouched = $true }
        @{ Case = 'beim Beenden der ersten Aufgabe'; Fault = 'stop'; At = 1; TasksTouched = $true }
        @{ Case = 'beim ersten Verschieben in das Backup'; Fault = 'Move-Item'; At = 1; TasksTouched = $true }
        @{ Case = 'beim ersten Einsetzen einer neuen Datei'; Fault = 'Move-Item'; At = 2; TasksTouched = $true }
        @{ Case = 'mitten im Dateitausch'; Fault = 'Move-Item'; At = 11; TasksTouched = $true }
        @{ Case = 'beim Einsetzen mitten im Dateitausch'; Fault = 'Move-Item'; At = 12; TasksTouched = $true }
        @{ Case = 'beim letzten Schritt des Dateitauschs'; Fault = 'Move-Item:manifest'; At = 2; TasksTouched = $true }
        @{ Case = 'weil der aktivierte Satz vom Manifest abweicht'; Fault = 'corrupt'; At = 1; TasksTouched = $true }
        @{ Case = 'beim Registrieren der ersten neuen Aufgabe'; Fault = 'register-new'; At = 1; TasksTouched = $true }
        @{ Case = 'beim Registrieren der dritten neuen Aufgabe'; Fault = 'register-new'; At = 3; TasksTouched = $true }
        @{ Case = 'beim Starten der zweiten neuen Aufgabe'; Fault = 'start'; At = 2; TasksTouched = $true }
        @{ Case = 'beim Abschlussmarker'; Fault = 'New-ItemProperty:SetupCompleted'; At = 1; TasksTouched = $true }
    )
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'VirtuSphere.ScriptExecution.ps1')
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:PsRoot = Join-Path $script:RepoRoot 'Powershell-MECM'
    $script:MecmDir = Join-Path $script:PsRoot 'mecm'
    $script:Installer = Join-Path $script:PsRoot 'install-VirtuSphere-MECM.ps1'
    $script:Libraries = @((Join-Path $script:MecmDir 'VirtuSphere-Common.ps1'), (Join-Path $script:MecmDir 'VirtuSphere-ClientPackaging.ps1'))
    $script:OnWindowsRun = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    $script:Utf8 = New-Object Text.UTF8Encoding($false)

    # --- Aufgabenplanung im Speicher ---------------------------------------
    function Invoke-InstallerFault {
        param([Parameter(Mandatory)][string]$Operation, [string]$Subject = '')
        if ($null -eq $script:Fault) { return }
        $matchesFault = ($script:Fault.Name -eq $Operation) -or ($script:Fault.Name -eq ('{0}:{1}' -f $Operation, $Subject))
        if (-not $matchesFault) { return }
        $script:FaultCount++
        if ($script:FaultCount -eq $script:Fault.At) {
            Add-VsEvent ('FAULT {0}' -f $script:Fault.Name)
            throw ('eingespielter Fehler: {0}' -f $script:Fault.Name)
        }
    }
    function Get-ServerFileGeneration {
        # Welche Generation liegt live? Grundlage der Aussage "nie ein gemischter Satz".
        $old = 0; $new = 0
        foreach ($name in $script:ServerFiles) {
            $path = Join-Path $script:InstallDir $name
            if (-not [IO.File]::Exists($path)) { continue }
            if ([IO.File]::ReadAllText($path) -eq ('old-' + $name)) { $old++ } else { $new++ }
        }
        if ($old -eq $script:ServerFiles.Count) { return 'alt' }
        if ($new -eq $script:ServerFiles.Count) { return 'neu' }
        return ('gemischt({0} alt, {1} neu von {2})' -f $old, $new, $script:ServerFiles.Count)
    }
    function Set-TaskRunning {
        param([string]$Name, [bool]$Running)
        $script:Tasks[$Name].Running = $Running
    }
    function Get-TaskState {
        param($Task)
        if ($Task.Running) { return 'Running' }
        if ($Task.Enabled) { return 'Ready' }
        return 'Disabled'
    }
    function Get-TaskPicture {
        # Vergleichbares Bild aller Aufgaben: Definition und Zustand.
        return @($script:Tasks.Keys | Sort-Object | ForEach-Object { '{0}|{1}|{2}' -f $_, $script:Tasks[$_].Xml, (Get-TaskState $script:Tasks[$_]) })
    }

    $script:StandIns = @{
        'Write-VsLog' = { param([string]$Message, [string]$Level = 'INFO', [string]$Context = '-', [string]$Color) [void]$script:SetupLog.Add([pscustomobject]@{ Level = $Level; Context = $Context; Message = $Message }) }
        'Initialize-VsLog' = { param($Component, $LogRoot) }
        'Initialize-VsTls' = { param($Config) }
        'Write-Host' = { param($Object, $ForegroundColor) }
        'Start-Sleep' = { param($Seconds, $Milliseconds) }
        'Get-Acl' = { param($Path) [pscustomobject]@{ Access = @() } }
        'Get-VsMecmSiteHealth' = { param($Config, $ProviderMachine) [pscustomobject]@{ Outcome = 'ok'; Provider = 'provider.fixture'; SiteCode = 'XYZ'; RawStatus = 0; ErrorCategory = '' } }
        'Invoke-RestMethod' = { param($Uri, $TimeoutSec) [pscustomobject]@{ status = 'ok' } }
        'Get-CimInstance' = {
            [CmdletBinding()] param($Namespace, $ClassName, $Filter)
            if ($ClassName -eq 'Win32_Process') {
                $number = 4000
                foreach ($name in @($script:Tasks.Keys | Sort-Object)) {
                    $number++
                    if ($script:Tasks[$name].Running -or $script:StuckTask -eq $name) {
                        [pscustomobject]@{ ProcessId = $number; CommandLine = ('powershell.exe -NoProfile -File "{0}"' -f (Join-Path $script:InstallDir $script:Tasks[$name].Script)) }
                    }
                }
            }
        }
        'Get-ScheduledTask' = {
            [CmdletBinding()] param([string]$TaskName)
            if (-not $script:Tasks.ContainsKey($TaskName)) { Write-Error ('Aufgabe {0} fehlt' -f $TaskName); return }
            [pscustomobject]@{ TaskName = $TaskName; State = (Get-TaskState $script:Tasks[$TaskName]) }
        }
        'Export-ScheduledTask' = { [CmdletBinding()] param([string]$TaskName) $script:Tasks[$TaskName].Xml }
        'Disable-ScheduledTask' = {
            [CmdletBinding()] param([string]$TaskName)
            Invoke-InstallerFault -Operation 'disable'
            Add-VsEvent ('disable {0}' -f $TaskName)
            $script:Tasks[$TaskName].Enabled = $false
        }
        'Stop-ScheduledTask' = {
            [CmdletBinding()] param([string]$TaskName)
            Invoke-InstallerFault -Operation 'stop'
            Add-VsEvent ('stop {0}' -f $TaskName)
            Set-TaskRunning -Name $TaskName -Running $false
        }
        'Start-ScheduledTask' = {
            [CmdletBinding()] param([string]$TaskName)
            Invoke-InstallerFault -Operation 'start'
            $task = $script:Tasks[$TaskName]
            Add-VsEvent ('start {0} {1} Dateien={2}' -f $TaskName, $task.Xml, (Get-ServerFileGeneration))
            $task.Running = $true
        }
        'Register-ScheduledTask' = {
            [CmdletBinding()] param([string]$TaskName, $InputObject, [string]$Xml, [switch]$Force)
            $kind = if ($PSBoundParameters.ContainsKey('Xml')) { 'old' } else { 'new' }
            Invoke-InstallerFault -Operation ('register-' + $kind) -Subject $TaskName
            Add-VsEvent ('register-{0} {1}' -f $kind, $TaskName)
            $scriptName = $script:TaskScripts[$TaskName]
            $definition = if ($kind -eq 'old') { $Xml } else { '<neu ' + $TaskName + '/>' }
            $running = $script:Tasks.ContainsKey($TaskName) -and $script:Tasks[$TaskName].Running
            $script:Tasks[$TaskName] = @{ Script = $scriptName; Xml = $definition; Enabled = $true; Running = $running }
        }
        'Unregister-ScheduledTask' = {
            [CmdletBinding()] param([string]$TaskName, [bool]$Confirm = $true)
            if ($Confirm) { throw 'Unregister-ScheduledTask ohne -Confirm:$false haengt unter SYSTEM' }
            Invoke-InstallerFault -Operation 'unregister' -Subject $TaskName
            Add-VsEvent ('unregister {0}' -f $TaskName)
            $script:Tasks.Remove($TaskName)
        }
        'New-ScheduledTaskPrincipal' = { param($UserId, $RunLevel) 'principal' }
        'New-ScheduledTaskAction' = { param($Execute, $Argument) 'action' }
        'New-ScheduledTaskTrigger' = { param([switch]$AtStartup, [switch]$Once, $At, $RepetitionInterval) 'trigger' }
        'New-ScheduledTaskSettingsSet' = { param([switch]$AllowStartIfOnBatteries, [switch]$DontStopIfGoingOnBatteries, [switch]$StartWhenAvailable, $RestartCount, $RestartInterval, $MultipleInstances) [pscustomobject]@{ ExecutionTimeLimit = '' } }
        'New-ScheduledTask' = { param($Action, $Trigger, $Principal, $Settings, $Description) 'definition' }
        'Write-AclStandIn' = {
            param($Path, $Acl)
            Invoke-InstallerFault -Operation 'acl'
            Add-VsEvent 'acl'
        }
    }

    $libraryFunctions = @($script:Libraries | ForEach-Object { Get-VsScriptFunctionNames -Path $_ }) +
        @(Get-VsScriptFunctionNames -Path (Join-Path $script:MecmDir 'VirtuSphere-Logging.ps1'))
    # Read-Host steht nur im Zweig der Erstinstallation; im Lauf bleibt der Waechter
    # aktiv und macht jede Rueckfrage rot.
    $script:Known = @($script:StandIns.Keys) + $libraryFunctions + @('Read-Host')
    $script:CommonReplace = @{
        "'HKLM:\SOFTWARE\VirtuSphere\MECM'"    = @{ With = '$VsTestRegistryPath'; Count = 1 }
        '$env:ProgramFiles'                    = @{ With = '$VsTestProgramFiles'; Count = 3 }
        '$env:SMS_ADMIN_UI_PATH'               = @{ With = '$VsTestAdminUi'; Count = 1 }
        "'Global\VirtuSphere.MECMInstaller'"   = @{ With = '$VsTestMutexName'; Count = 1 }
        # Das Skript laeuft hier dot-gesourct: sein Skriptscope ist der Aufrufer.
        '-Scope Script'                        = @{ With = '-Scope 0'; Count = 2 }
        '[int]$TimeoutSeconds = 30'            = @{ With = '[int]$TimeoutSeconds = 0'; Count = 1 }
    }
    $script:SourceText = @{}
    foreach ($file in @(Get-ChildItem -LiteralPath $script:MecmDir -Filter '*.ps1' -File)) {
        $declared = @([regex]::Matches([IO.File]::ReadAllText($file.FullName),
                '(?m)^\$script:(VsExpectedLoggingContractVersion|VsLoggingContractVersion|VsMecmServerContractVersion|VsRequiredMecmServerContractVersion) = \d+') | ForEach-Object { $_.Value })
        $script:SourceText[$file.Name] = ((@('# neu ' + $file.Name) + $declared) -join "`n") + "`n"
    }
    @($script:SourceText.Values | Where-Object { $_ -match 'ContractVersion' }).Count | Should -Be 3 -Because 'Common, Logging und Autoimporter tragen die Vertragskonstanten'
    if ($script:OnWindowsRun) {
        $script:SuiteKey = New-VsTestRegistryRoot
        $script:Guards = New-VsGuardFunctions
        $script:Block = New-VsExecutionBlock -Path $script:Installer -Known $script:Known -Replace $script:CommonReplace `
            -ReplaceFunction @{ 'Set-VsRegistrySecurityDescriptor' = '{ param($Path, $Acl) Write-AclStandIn -Path $Path -Acl $Acl }' }
    }

    function Get-TreeSnapshot {
        param([Parameter(Mandatory)][string]$Root)
        if (-not (Test-Path -LiteralPath $Root)) { return @('<fehlt>') }
        $prefix = (Get-Item -LiteralPath $Root -Force).FullName.TrimEnd('\')
        return @(Get-ChildItem -LiteralPath $Root -Recurse -Force | Sort-Object FullName | ForEach-Object {
                $relative = $_.FullName.Substring($prefix.Length).TrimStart('\')
                if ($_.PSIsContainer) { 'D:' + $relative } else { 'F:' + $relative + ':' + [Convert]::ToBase64String([Security.Cryptography.SHA256]::Create().ComputeHash([IO.File]::ReadAllBytes($_.FullName))) }
            })
    }
    function Get-RegistrySnapshot {
        param([Parameter(Mandatory)][string]$Path)
        if (-not (Test-Path -LiteralPath $Path)) { return @('<fehlt>') }
        $key = Get-Item -LiteralPath $Path
        try {
            return @($key.GetValueNames() | Sort-Object | ForEach-Object {
                    $value = $key.GetValue($_, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    '{0}|{1}|{2}' -f $_, $key.GetValueKind($_), (@($value) -join ',')
                })
        } finally { $key.Close() }
    }

    function Initialize-InstallerCase {
        $script:CaseRoot = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N'))
        $script:ProgramFiles = Join-Path $script:CaseRoot 'pf'
        $script:InstallDir = Join-Path (Join-Path $script:ProgramFiles 'VirtuSphere') 'mecm'
        $script:PackagesRoot = Join-Path $script:CaseRoot 'packages'
        $script:PackageSource = Join-Path $script:CaseRoot 'source'
        $script:RegistryPath = Join-Path $script:SuiteKey ([Guid]::NewGuid().ToString('N'))
        foreach ($dir in @($script:InstallDir, (Join-Path $script:PackagesRoot 'files'), (Join-Path $script:PackagesRoot 'Package_Vorlage'), (Join-Path $script:PackageSource 'mecm'))) {
            [void][IO.Directory]::CreateDirectory($dir)
        }
        # Quelle: dieselben Dateinamen wie der echte Satz, als Inhalt aber nur die
        # vier Vertragskonstanten mit ihren echten Werten. Der Installer liest
        # sonst nichts daraus, und das mehrfache Parsen des echten Common kostet
        # je Fall rund zwei Sekunden.
        $script:ServerFiles = @(Get-ChildItem -LiteralPath $script:MecmDir -Filter '*.ps1' -File | ForEach-Object { $_.Name })
        foreach ($name in $script:ServerFiles) { [IO.File]::WriteAllText((Join-Path (Join-Path $script:PackageSource 'mecm') $name), $script:SourceText[$name], $script:Utf8) }
        [IO.File]::WriteAllText((Join-Path $script:PackageSource 'BUILD.json'), ('{"commit":"' + ('a' * 40) + '","date":"2026-12-01"}'), $script:Utf8)
        [IO.File]::WriteAllText((Join-Path $script:PackageSource 'VERSION'), '2026.12.1', $script:Utf8)
        # Live: der alte Satz, dazu Dateien, die dem Installer nicht gehoeren.
        foreach ($name in $script:ServerFiles) { [IO.File]::WriteAllText((Join-Path $script:InstallDir $name), ('old-' + $name), $script:Utf8) }
        [IO.File]::WriteAllText((Join-Path $script:InstallDir 'manifest.json'), '{"old":true}', $script:Utf8)
        [IO.File]::WriteAllText((Join-Path $script:InstallDir 'membership-journal.json'), '{"schema":1,"entries":[]}', $script:Utf8)
        [IO.File]::WriteAllText((Join-Path (Join-Path $script:PackagesRoot 'Package_Vorlage') 'install.ps1'), '# Altvorlage', $script:Utf8)
        [IO.File]::WriteAllText((Join-Path (Join-Path $script:PackagesRoot 'files') 'paket.txt'), 'Paket', $script:Utf8)

        # Registry: alle Wertarten, die ein Administrator dort ablegen kann.
        New-Item -Path $script:RegistryPath -Force | Out-Null
        $values = @(
            @('VirtuSphere_WebAPI', '192.0.2.5:8021', 'String'), @('Scheme', 'http', 'String'), @('CertThumbprint', '', 'String'),
            @('PackagesRoot', $script:PackagesRoot, 'String'), @('PackagesShare', (Join-Path $script:PackagesRoot 'files'), 'String'),
            @('ReportToken', 'alter-token', 'String'), @('DpGroupName', 'DP Gruppe', 'String'), @('LogRoot', 'C:\alt\logs', 'ExpandString'),
            @('MECM_SiteCode', 'XYZ', 'String'), @('DeviceSyncIntervalSeconds', 15, 'DWord'), @('PackagesSyncIntervalSeconds', 60, 'DWord'),
            @('ImporterIntervalSeconds', 60, 'DWord'), @('SiteHealthIntervalSeconds', 300, 'DWord'), @('InstalledBuild', 'alter-build', 'String'),
            @('Eigen_Expand', '%TEMP%\x', 'ExpandString'), @('Eigen_Multi', @('a', 'b'), 'MultiString'),
            @('Eigen_Binaer', ([byte[]](1, 2, 255)), 'Binary'), @('Eigen_QWord', 8589934592, 'QWord')
        )
        foreach ($value in $values) { New-ItemProperty -Path $script:RegistryPath -Name $value[0] -Value $value[1] -PropertyType $value[2] -Force | Out-Null }

        $script:TaskScripts = [ordered]@{
            'VirtuSphere MECM Devices Sync'   = 'mecm_new-device-sync.ps1'
            'VirtuSphere MECM Packages Sync'  = 'mecm_Packages-TaskSeq-sync.ps1'
            'VirtuSphere MECM Package Import' = 'mecm_autoimporter.ps1'
            'VirtuSphere MECM Site Health'    = 'mecm_site-health.ps1'
        }
        # Drei laufen, die vierte ist vorhanden, aber angehalten.
        $script:Tasks = @{}
        foreach ($name in @($script:TaskScripts.Keys)) {
            $script:Tasks[$name] = @{ Script = $script:TaskScripts[$name]; Xml = ('<alt {0}/>' -f $name); Enabled = $true; Running = ($name -ne 'VirtuSphere MECM Site Health') }
        }
        $script:Tasks['Fremde Aufgabe'] = @{ Script = 'fremd.ps1'; Xml = '<fremd/>'; Enabled = $true; Running = $true }
        $script:TaskScripts['Fremde Aufgabe'] = 'fremd.ps1'

        $script:SetupLog = New-Object System.Collections.Generic.List[object]
        $script:VsEvents.Clear()
        $script:StuckTask = ''
        $script:Fault = $null
        $script:FaultCount = 0
        $script:RollbackFault = ''
        $script:MutexName = 'Local\VirtuSphere-Test-AU11-' + [Guid]::NewGuid().ToString('N')
        $script:AdminUi = 'C:\fixture'
        $script:VsWriteRoots = @($script:CaseRoot, $script:RegistryPath)
        $script:VsWriteHook = {
            param($Name, $Targets, $Named)
            $subject = ''
            if ($Name -in @('New-ItemProperty', 'Remove-ItemProperty') -and $Named.ContainsKey('Name')) { $subject = [string]$Named['Name'] }
            if ($Name -in @('Move-Item', 'Copy-Item') -and $Targets.Count -gt 0) { $subject = if ($Targets[0] -match 'manifest\.json$') { 'manifest' } else { 'datei' } }
            Invoke-InstallerFault -Operation $Name -Subject $subject
            if ($Name -eq 'Move-Item' -and $null -ne $script:Fault -and $script:Fault.Name -eq 'corrupt' -and $Targets[0] -like '*.virtusphere-stage-*manifest.json') {
                Add-VsEvent 'FAULT corrupt'
                [IO.File]::AppendAllText((Join-Path $script:InstallDir 'mecm_site-health.ps1'), '# verfaelscht')
            }
            if ($script:RollbackFault -ne '' -and @($script:VsEvents | Where-Object { $_ -like 'FAULT *' }).Count -gt 0) {
                if ($script:RollbackFault -eq 'Move-Item' -and $Name -eq 'Move-Item' -and $Targets[0] -like '*.virtusphere-backup-*mecm_autoimporter.ps1') { throw 'Datei im Rollback gesperrt' }
                if ($script:RollbackFault -eq 'registry' -and $Name -eq 'New-ItemProperty' -and $Named['Name'] -eq 'ReportToken') { throw 'Registry im Rollback gesperrt' }
            }
        }
        $script:Before = @{
            Install  = @(Get-TreeSnapshot -Root $script:InstallDir)
            Packages = @(Get-TreeSnapshot -Root $script:PackagesRoot)
            Registry = @(Get-RegistrySnapshot -Path $script:RegistryPath)
            Tasks    = @(Get-TaskPicture)
        }
    }

    function Invoke-Installer {
        param([hashtable]$Arguments = @{ Upgrade = $true; ServerOnly = $true })
        return Invoke-VsExecutionBlock -VsBlock $script:Block -VsGuards $script:Guards -VsStandIns $script:StandIns -VsLibraries $script:Libraries `
            -VsVariables @{
                VsTestRegistryPath = $script:RegistryPath; VsTestProgramFiles = $script:ProgramFiles; VsTestAdminUi = $script:AdminUi
                VsTestMutexName = $script:MutexName; VsTestScriptRoot = $script:PackageSource
            } -VsArguments $Arguments
    }

    function Assert-StateUnchanged {
        Get-TreeSnapshot -Root $script:InstallDir | Should -Be $script:Before.Install -Because 'der Dateisatz muss byte-gleich sein'
        Get-TreeSnapshot -Root $script:PackagesRoot | Should -Be $script:Before.Packages -Because 'Pakete und Vorlage gehoeren nicht zu diesem Lauf'
        Get-RegistrySnapshot -Path $script:RegistryPath | Should -Be $script:Before.Registry -Because 'jeder Wert samt Typ muss zurueck sein'
        Get-TaskPicture | Should -Be $script:Before.Tasks -Because 'Definition und Laufzustand jeder Aufgabe muessen zurueck sein'
    }
    function Get-TaskEvents { return @($script:VsEvents | Where-Object { $_ -match '^(disable|stop|start|register|unregister)' }) }
    function Get-SetupErrors { return @($script:SetupLog | Where-Object { $_.Level -eq 'ERROR' } | ForEach-Object { $_.Message }) }
}

AfterAll {
    if ($script:OnWindowsRun) { Remove-VsTestRegistryKey -Path $script:SuiteKey }
}

Describe 'Vollstaendiger Installerlauf (AU11 T-01)' -Skip:(-not $script:OnWindows) {
    BeforeEach { Initialize-InstallerCase }
    AfterEach {
        $script:VsWriteHook = $null
        Remove-VsTestRegistryKey -Path $script:RegistryPath
    }

    Context 'Erfolg' {
        It 'tauscht den ganzen Satz erst nach dem Stillstand aller Aufgaben und startet nur die neue Generation' {
            $result = Invoke-Installer

            $result.Message | Should -Be ''
            $result.ExitCode | Should -Be 0
            foreach ($name in $script:ServerFiles) {
                [IO.File]::ReadAllText((Join-Path $script:InstallDir $name)) | Should -BeExactly $script:SourceText[$name]
            }
            $manifest = Get-Content -LiteralPath (Join-Path $script:InstallDir 'manifest.json') -Raw | ConvertFrom-Json
            $manifest.mode | Should -Be 'server-only'
            @($manifest.files).Count | Should -Be $script:ServerFiles.Count
            [IO.File]::ReadAllText((Join-Path $script:InstallDir 'membership-journal.json')) | Should -Be '{"schema":1,"entries":[]}' -Because 'fremde Dateien bleiben'
            @(Get-ChildItem -LiteralPath $script:InstallDir -Force | Where-Object { $_.Name -like '.virtusphere-*' }).Count | Should -Be 0
            Get-TreeSnapshot -Root $script:PackagesRoot | Should -Be $script:Before.Packages

            $expected = @()
            foreach ($name in @($script:TaskScripts.Keys | Where-Object { $_ -ne 'Fremde Aufgabe' })) {
                $expected += ('disable {0}' -f $name)
                if ($name -ne 'VirtuSphere MECM Site Health') { $expected += ('stop {0}' -f $name) }
            }
            foreach ($name in @($script:TaskScripts.Keys | Where-Object { $_ -ne 'Fremde Aufgabe' })) {
                $expected += ('register-new {0}' -f $name)
                $expected += ('start {0} <neu {0}/> Dateien=neu' -f $name)
            }
            Get-TaskEvents | Should -Be $expected
            $script:Tasks['Fremde Aufgabe'].Xml | Should -Be '<fremd/>'
            $script:Tasks['Fremde Aufgabe'].Running | Should -BeTrue

            $registry = @(Get-RegistrySnapshot -Path $script:RegistryPath)
            foreach ($kept in @('ReportToken|String|alter-token', 'DeviceSyncIntervalSeconds|DWord|15', 'Eigen_Multi|MultiString|a,b', 'Eigen_QWord|QWord|8589934592')) { $registry | Should -Contain $kept }
            $registry | Should -Contain ('InstalledBuild|String|' + ('a' * 40))
            @($registry | Where-Object { $_ -like 'SetupCompleted|String|*' }).Count | Should -Be 1
            Get-SetupErrors | Should -Be @()
        }
    }

    Context 'Abbruch mitten in der Transaktion' {
        It 'stellt Dateien, Registry und Aufgaben exakt wieder her: <Case>' -ForEach $script:AbortPoints {
            $script:Fault = @{ Name = $Fault; At = $At }

            $result = Invoke-Installer

            @($script:VsEvents | Where-Object { $_ -like 'FAULT *' }).Count | Should -Be 1 -Because 'ohne eingespielten Fehler prueft der Fall nichts'
            $result.ExitCode | Should -BeNullOrEmpty
            $result.Message | Should -BeLike 'Installation fehlgeschlagen; vorheriger Registry-, Datei- und Aufgabenstand wurde wiederhergestellt:*'
            Assert-StateUnchanged
            if (-not $TasksTouched) { Get-TaskEvents | Should -Be @() -Because 'vor dem Stilllegen gibt es keine Aufgabe zurueckzusetzen' }
            # Keine alte Aufgabe startet ueber einem gemischten Satz.
            foreach ($start in @($script:VsEvents | Where-Object { $_ -like 'start * <alt *' })) { $start | Should -BeLike '* Dateien=alt' }
            Get-SetupErrors | Should -HaveCount 1
            @($script:SetupLog | Where-Object { $_.Message -like 'Rollback vollstaendig:*' }) | Should -HaveCount 1
        }

        It 'nimmt eine vorher nicht vorhandene Aufgabe wieder weg' {
            $script:Tasks.Remove('VirtuSphere MECM Site Health')
            $script:Before.Tasks = @(Get-TaskPicture)
            $script:Fault = @{ Name = 'New-ItemProperty:SetupCompleted'; At = 1 }

            $result = Invoke-Installer

            $result.Message | Should -BeLike '*wurde wiederhergestellt:*'
            Assert-StateUnchanged
            @($script:VsEvents) | Should -Contain 'unregister VirtuSphere MECM Site Health'
        }

        It 'entfernt eine Datei wieder, die es vor dem Lauf nicht gab' {
            [IO.File]::Delete((Join-Path $script:InstallDir 'VirtuSphere-SiteSurvey.ps1'))
            [IO.File]::Delete((Join-Path $script:InstallDir 'manifest.json'))
            $script:Before.Install = @(Get-TreeSnapshot -Root $script:InstallDir)
            $script:Fault = @{ Name = 'register-new'; At = 4 }

            $result = Invoke-Installer

            $result.Message | Should -BeLike '*wurde wiederhergestellt:*'
            Assert-StateUnchanged
        }

        It 'entfernt beim Rollback Werte, die erst dieser Lauf angelegt hat' {
            Remove-ItemProperty -Path $script:RegistryPath -Name 'InstalledBuild'
            $script:Before.Registry = @(Get-RegistrySnapshot -Path $script:RegistryPath)
            $script:Fault = @{ Name = 'disable'; At = 1 }

            Invoke-Installer | Out-Null

            Assert-StateUnchanged
        }
    }

    Context 'Rollback, der nicht vollstaendig gelingt' {
        It 'bewegt keine Datei und startet nichts, solange ein neuer Prozess nicht belegt beendet ist' {
            # Aufgabe 1 laeuft schon mit der neuen Generation, Aufgabe 2 laesst
            # sich nicht starten, und der Prozess von Aufgabe 1 endet nicht.
            $script:Fault = @{ Name = 'start'; At = 2 }
            $standIns = $script:StandIns.Clone()
            $standIns['Stop-ScheduledTask'] = {
                [CmdletBinding()] param([string]$TaskName)
                Add-VsEvent ('stop {0}' -f $TaskName)
                Set-TaskRunning -Name $TaskName -Running $false
                if (@($script:VsEvents | Where-Object { $_ -like 'FAULT *' }).Count -gt 0) { $script:StuckTask = 'VirtuSphere MECM Devices Sync' }
            }
            $original = $script:StandIns
            $script:StandIns = $standIns
            try { $result = Invoke-Installer } finally { $script:StandIns = $original }

            $result.Message | Should -BeLike "Installation fehlgeschlagen: eingespielter Fehler: start Rollback unvollstaendig: Rollback konnte Task 'VirtuSphere MECM Devices Sync' nicht sicher beenden:*"
            $result.Message | Should -BeLike '*Aufgaben bleiben deaktiviert*'
            Get-ServerFileGeneration | Should -Be 'neu' -Because 'unter einem lebenden Prozess wird nichts getauscht'
            $fault = $script:VsEvents.IndexOf('FAULT start')
            @($script:VsEvents | Select-Object -Skip ($fault + 1) | Where-Object { $_ -match '^(start|register)' }) | Should -Be @()
            foreach ($name in @($script:TaskScripts.Keys | Where-Object { $_ -ne 'Fremde Aufgabe' })) { $script:Tasks[$name].Enabled | Should -BeFalse -Because $name }
            $backups = @(Get-ChildItem -LiteralPath $script:InstallDir -Directory -Force | Where-Object { $_.Name -like '.virtusphere-backup-*' })
            $backups | Should -HaveCount 1 -Because 'ohne vollstaendigen Rollback bleibt das Backup'
            @(Get-ChildItem -LiteralPath $backups[0].FullName -File).Count | Should -Be ($script:ServerFiles.Count + 1)
            @(Get-SetupErrors | Where-Object { $_ -like '*keine Aufgabe manuell starten*' }) | Should -HaveCount 1
        }

        It 'laesst die Aufgaben stillgelegt und behaelt das Backup, wenn eine alte Datei nicht zurueckkommt' {
            $script:Fault = @{ Name = 'register-new'; At = 1 }
            $script:RollbackFault = 'Move-Item'

            $result = Invoke-Installer

            $result.Message | Should -BeLike '*Rollback unvollstaendig: Datei-Rollback: Datei im Rollback gesperrt*Aufgaben bleiben deaktiviert*'
            @($script:VsEvents | Where-Object { $_ -match '^(start|register)' }) | Should -Be @()
            foreach ($name in @($script:TaskScripts.Keys | Where-Object { $_ -ne 'Fremde Aufgabe' })) { $script:Tasks[$name].Enabled | Should -BeFalse -Because $name }
            $backup = @(Get-ChildItem -LiteralPath $script:InstallDir -Directory -Force | Where-Object { $_.Name -like '.virtusphere-backup-*' })
            $backup | Should -HaveCount 1
            [IO.File]::ReadAllText((Join-Path $backup[0].FullName 'mecm_autoimporter.ps1')) | Should -Be 'old-mecm_autoimporter.ps1' -Because 'die einzige Altfassung darf nicht verloren gehen'
            Get-RegistrySnapshot -Path $script:RegistryPath | Should -Be $script:Before.Registry -Because 'die Registry wird unabhaengig davon zurueckgesetzt'
        }

        It 'stellt die Dateien zurueck, startet aber nichts, wenn die Registry nicht zurueckkommt' {
            $script:Fault = @{ Name = 'register-new'; At = 2 }
            $script:RollbackFault = 'registry'

            $result = Invoke-Installer

            $result.Message | Should -BeLike '*Rollback unvollstaendig: Registry-Rollback: Registry im Rollback gesperrt*Aufgaben bleiben deaktiviert*'
            Get-ServerFileGeneration | Should -Be 'alt'
            $fault = $script:VsEvents.IndexOf('FAULT register-new')
            @($script:VsEvents | Select-Object -Skip ($fault + 1) | Where-Object { $_ -match '^(start|register)' }) | Should -Be @()
        }

        It 'nennt die eine Aufgabe, die sich nicht wiederherstellen laesst, und stellt die uebrigen her' {
            $script:Fault = @{ Name = 'start'; At = 1 }
            $standIns = $script:StandIns.Clone()
            $inner = $script:StandIns['Register-ScheduledTask']
            $standIns['Register-ScheduledTask'] = {
                [CmdletBinding()] param([string]$TaskName, $InputObject, [string]$Xml, [switch]$Force)
                if ($PSBoundParameters.ContainsKey('Xml') -and $TaskName -eq 'VirtuSphere MECM Packages Sync') { throw 'XML abgelehnt' }
                & $script:RegisterInner @PSBoundParameters
            }
            $script:RegisterInner = $inner
            $original = $script:StandIns
            $script:StandIns = $standIns
            try { $result = Invoke-Installer } finally { $script:StandIns = $original }

            $result.Message | Should -BeLike "*Rollback unvollstaendig: Task-Rollback 'VirtuSphere MECM Packages Sync': XML abgelehnt"
            Get-ServerFileGeneration | Should -Be 'alt'
            foreach ($name in @('VirtuSphere MECM Devices Sync', 'VirtuSphere MECM Package Import')) {
                $script:Tasks[$name].Xml | Should -Be ('<alt {0}/>' -f $name)
                $script:Tasks[$name].Running | Should -BeTrue -Because $name
            }
            $script:Tasks['VirtuSphere MECM Site Health'].Running | Should -BeFalse -Because 'sie lief vorher nicht'
        }
    }

    Context 'Verweigerung vor der ersten Aenderung' {
        It 'aendert nichts: <Case>' -ForEach @(
            @{ Case = 'ohne -ServerOnly (MC01)'; Arguments = @{ Upgrade = $true }; Prepare = {}; Expected = 'MC01: MECM-Serverinstaller ist bis zum gemeinsamen*' }
            @{ Case = 'Erstinstallation (MC01)'; Arguments = @{ WebApi = '192.0.2.5:8021'; PackagesShare = 'x' }; Prepare = {}; Expected = 'MC01: MECM-Serverinstaller ist bis zum gemeinsamen*' }
            # Kein Parameterattribut wirft mehr vor dem Skript (AW1, B8).
            @{ Case = 'Erstinstallation mit ungueltigem Scheme (MC01)'; Arguments = @{ WebApi = '192.0.2.5:8021'; PackagesShare = 'x'; Scheme = 'ftp'; CertThumbprint = 'kurz' }; Prepare = {}; Expected = 'MC01: MECM-Serverinstaller ist bis zum gemeinsamen*' }
            @{ Case = 'ungueltiges Intervall in der Registry'; Prepare = { New-ItemProperty -Path $script:RegistryPath -Name 'SiteHealthIntervalSeconds' -Value 5 -PropertyType DWord -Force | Out-Null }; Expected = '*SiteHealthIntervalSeconds liegt ausserhalb 60..3600; es wurde nichts geschrieben.' }
            # Die eigene Meldung, nicht die lokalisierte des Parameterattributs
            # (AW1, Befund AU11-B8): genau eine Pruefstelle nach dem Aufloesen.
            @{ Case = 'ungueltiges Scheme'; Prepare = { New-ItemProperty -Path $script:RegistryPath -Name 'Scheme' -Value 'ftp' -Force | Out-Null }; Expected = "*Angegebener oder vorhandener Wert fuer Scheme ('ftp') muss http oder https sein; es wurde nichts geschrieben." }
            @{ Case = 'ungueltiger Fingerabdruck'; Prepare = { New-ItemProperty -Path $script:RegistryPath -Name 'CertThumbprint' -Value 'kurz' -Force | Out-Null }; Expected = "*Angegebener oder vorhandener Wert fuer CertThumbprint ('kurz') ist kein SHA-1-Fingerabdruck aus 40 Hexzeichen; es wurde nichts geschrieben." }
            @{ Case = 'fehlende PackagesShare'; Prepare = { Remove-ItemProperty -Path $script:RegistryPath -Name 'PackagesShare' }; Expected = 'PackagesShare fehlt:*' }
            @{ Case = 'keine MECM-Konsole'; Prepare = { $script:AdminUi = '' }; Expected = 'SMS_ADMIN_UI_PATH nicht gesetzt*' }
            @{ Case = 'fehlende Paketvorlage'; Prepare = { [IO.Directory]::Delete((Join-Path $script:PackagesRoot 'Package_Vorlage'), $true) }; Expected = 'ServerOnly: Paketvorlage*es wurde nichts geschrieben.' }
            @{ Case = 'halber Reporter-Satz in der Vorlage'; Prepare = { [void][IO.Directory]::CreateDirectory((Join-Path $script:PackagesRoot 'Package_Vorlage\reporting')) }; Expected = 'ServerOnly: Paketvorlage*es wurde nichts geschrieben.' }
            @{ Case = 'Installationspfad ist eine Verzweigung'; Prepare = { [IO.Directory]::Move($script:InstallDir, ($script:InstallDir + '-ziel')); New-Item -ItemType Junction -Path $script:InstallDir -Value ($script:InstallDir + '-ziel') | Out-Null }; Expected = 'Installation vor Beginn der Transaktion fehlgeschlagen;*kein echtes lokales Verzeichnis*' }
        ) {
            & $Prepare
            $script:Before.Install = @(Get-TreeSnapshot -Root $script:InstallDir)
            $script:Before.Packages = @(Get-TreeSnapshot -Root $script:PackagesRoot)
            $script:Before.Registry = @(Get-RegistrySnapshot -Path $script:RegistryPath)
            $writes = New-Object System.Collections.Generic.List[string]
            $script:VsWriteHook = { param($Name, $Targets, $Named) [void]$writes.Add(('{0} {1}' -f $Name, ($Targets -join ','))) }.GetNewClosure()
            $installArguments = if ($_.ContainsKey('Arguments')) { $Arguments } else { @{ Upgrade = $true; ServerOnly = $true } }

            $result = Invoke-Installer -Arguments $installArguments

            $result.Message | Should -BeLike $Expected
            $result.ExitCode | Should -BeNullOrEmpty
            @($writes) | Should -Be @()
            @($script:VsEvents) | Should -Be @()
            Assert-StateUnchanged
        }

        It 'aendert nichts ohne vorhandene Installation' {
            Remove-Item -LiteralPath $script:RegistryPath -Recurse -Force
            $result = Invoke-Installer
            $result.Message | Should -BeLike 'Upgrade nicht moeglich:*'
            Test-Path -LiteralPath $script:RegistryPath | Should -BeFalse
            Get-TreeSnapshot -Root $script:InstallDir | Should -Be $script:Before.Install
            @($script:VsEvents) | Should -Be @()
        }

        It 'aendert nichts, solange ein zweiter Installer den Mutex haelt' {
            # Ein Mutex ist je Thread wiedereintretend; der Halter braucht einen eigenen.
            $release = New-Object System.Threading.ManualResetEvent($false)
            $held = New-Object System.Threading.ManualResetEvent($false)
            $holder = [powershell]::Create()
            [void]$holder.AddScript({ param($name, $heldEvent, $releaseEvent) $m = New-Object System.Threading.Mutex($false, $name); [void]$m.WaitOne(); [void]$heldEvent.Set(); [void]$releaseEvent.WaitOne(30000); $m.ReleaseMutex(); $m.Dispose() })
            [void]$holder.AddArgument($script:MutexName); [void]$holder.AddArgument($held); [void]$holder.AddArgument($release)
            $handle = $holder.BeginInvoke()
            try {
                $held.WaitOne(15000) | Should -BeTrue
                $result = Invoke-Installer
            } finally {
                [void]$release.Set()
                [void]$holder.EndInvoke($handle)
                $holder.Dispose()
            }
            $result.Message | Should -BeLike 'Installation vor Beginn der Transaktion fehlgeschlagen;*Ein anderer VirtuSphere-MECM-Installer ist bereits aktiv.'
            @($script:VsEvents) | Should -Be @()
            Assert-StateUnchanged
            # Der abgewiesene Lauf darf den fremden Mutex nicht freigeben.
            @($script:SetupLog | Where-Object { $_.Message -like 'Kein Rollback noetig:*' }) | Should -HaveCount 1
        }
    }

    Context 'Verweigerung vor dem Stilllegen der Aufgaben' {
        It 'haelt keine Aufgabe an und stellt die Registry zurueck: <Case>' -ForEach @(
            @{ Case = 'eine Pflichtdatei fehlt im Paket'; Prepare = { [IO.File]::Delete((Join-Path $script:PackageSource 'mecm\VirtuSphere-MembershipJournal.ps1')) }; Expected = '*MECM-Serverpaket unvollstaendig:*VirtuSphere-MembershipJournal.ps1 fehlt.' }
            @{ Case = 'der Logging-Vertrag des Pakets passt nicht'; Prepare = {
                    $path = Join-Path $script:PackageSource 'mecm\VirtuSphere-Logging.ps1'
                    $text = [IO.File]::ReadAllText($path)
                    $changed = [regex]::Replace($text, '(?m)^(\$script:VsLoggingContractVersion = )\d+', '${1}99')
                    $changed | Should -Not -Be $text
                    [IO.File]::WriteAllText($path, $changed, $script:Utf8)
                }; Expected = '*Logging-Vertrag des Stagings hat Version 99*' }
            @{ Case = 'der Serververtrag des Pakets passt nicht'; Prepare = {
                    $path = Join-Path $script:PackageSource 'mecm\VirtuSphere-Common.ps1'
                    $text = [IO.File]::ReadAllText($path)
                    $changed = [regex]::Replace($text, '(?m)^(\$script:VsMecmServerContractVersion = )\d+', '${1}99')
                    $changed | Should -Not -Be $text
                    [IO.File]::WriteAllText($path, $changed, $script:Utf8)
                }; Expected = '*MECM-Serververtrag des Stagings hat Version 99*' }
        ) {
            & $Prepare

            $result = Invoke-Installer

            $result.Message | Should -BeLike $Expected
            Get-TaskEvents | Should -Be @()
            Assert-StateUnchanged
        }
    }
}

# Die Pfade, die -ServerOnly nicht erreicht, laufen ueber die Funktion selbst.
Describe 'Restore-VsInstallTransaction: Vorlage und Registry (AU11 T-01)' -Skip:(-not $script:OnWindows) {
    BeforeAll {
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Installer, [ref]$tokens, [ref]$errors)
        $script:FunctionAst = @{}
        foreach ($name in @('Restore-VsInstallTransaction', 'New-VsRegistryRollbackSnapshot', 'Set-VsRegistrySecurityDescriptor')) {
            $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
            if (-not $fn) { throw "Funktion fehlt im Installer: $name" }
            $script:FunctionAst[$name] = $fn
        }
        . (New-VsSourceBlock -Path $script:Installer -Extent $script:FunctionAst['Restore-VsInstallTransaction'])
        . (New-VsSourceBlock -Path $script:Installer -Extent $script:FunctionAst['New-VsRegistryRollbackSnapshot'])
        # Die echte Funktion; nur der Hive ist HKCU statt HKLM. Jedes Literal muss vorkommen.
        $script:HkcuSecurityDescriptor = @{ "'HKLM:\'" = "'HKCU:\'"; 'RegistryHive]::LocalMachine' = 'RegistryHive]::CurrentUser' }
        foreach ($name in @('Get-ScheduledTask', 'Disable-ScheduledTask', 'Stop-ScheduledTask', 'Start-ScheduledTask', 'Register-ScheduledTask', 'Unregister-ScheduledTask')) {
            Set-Item -Path ('function:' + $name) -Value $script:StandIns[$name]
        }
        function Wait-VsScheduledScriptStopped { param($ScriptPath, $TimeoutSeconds) }
        function Set-VsRegistrySecurityDescriptor { param($Path, $Acl) Add-VsEvent 'acl' }
    }
    BeforeEach {
        Initialize-InstallerCase
        $script:VsWriteHook = $null
        $script:installDir = $script:InstallDir
        $script:registryPath = $script:RegistryPath
        $script:Snapshots = @(New-Object psobject -Property @{ Name = 'VirtuSphere MECM Devices Sync'; Script = 'mecm_new-device-sync.ps1'; Existed = $true; Xml = '<alt/>'; WasRunning = $true })
        $script:Activated = New-Object System.Collections.Generic.List[string]
    }
    AfterEach {
        Remove-VsTestRegistryKey -Path $script:RegistryPath
    }

    It 'bringt die alte Vorlage zurueck, wenn der Lauf zwischen den beiden Verschiebungen abbrach' {
        $live = Join-Path $script:PackagesRoot 'Package_Vorlage'
        $backup = Join-Path $script:PackagesRoot '.virtusphere-template-backup-x'
        $before = @(Get-TreeSnapshot -Root $live)
        [IO.Directory]::Move($live, $backup)

        $errors = @(Restore-VsInstallTransaction -RegistrySnapshot (New-VsRegistryRollbackSnapshot -Path $script:RegistryPath) -TaskSnapshots $script:Snapshots `
                -BackupPath $null -ActivatedFiles $script:Activated -TemplateBackupPath $backup -TemplateDestination $live -TemplateActivationStarted $true)

        $errors | Should -Be @()
        Get-TreeSnapshot -Root $live | Should -Be $before
        Test-Path -LiteralPath $backup | Should -BeFalse
        @($script:VsEvents) | Should -Contain 'start VirtuSphere MECM Devices Sync <alt/> Dateien=alt'
    }

    It 'startet keine Aufgabe, wenn das Vorlagen-Backup fehlt' {
        $errors = @(Restore-VsInstallTransaction -RegistrySnapshot (New-VsRegistryRollbackSnapshot -Path $script:RegistryPath) -TaskSnapshots $script:Snapshots `
                -BackupPath $null -ActivatedFiles $script:Activated -TemplateBackupPath (Join-Path $script:PackagesRoot 'weg') `
                -TemplateDestination (Join-Path $script:PackagesRoot 'Package_Vorlage') -TemplateActivationStarted $true)

        $errors[0] | Should -BeLike 'Datei-Rollback: Paketvorlagen-Backup fehlt:*'
        $errors[1] | Should -BeLike 'Aufgaben bleiben deaktiviert,*'
        @($script:VsEvents | Where-Object { $_ -match '^(start|register)' }) | Should -Be @()
        $script:Tasks['VirtuSphere MECM Devices Sync'].Enabled | Should -BeFalse
    }

    It 'verweigert einen Vorlagen-Rollback ohne vollstaendige Pfade und laesst die Live-Vorlage stehen' {
        $live = Join-Path $script:PackagesRoot 'Package_Vorlage'
        $before = @(Get-TreeSnapshot -Root $live)
        $errors = @(Restore-VsInstallTransaction -RegistrySnapshot (New-VsRegistryRollbackSnapshot -Path $script:RegistryPath) -TaskSnapshots $script:Snapshots `
                -BackupPath $null -ActivatedFiles $script:Activated -TemplateBackupPath '' -TemplateDestination $live -TemplateActivationStarted $true)

        $errors[0] | Should -BeLike 'Datei-Rollback: Paketvorlagen-Rollback besitzt keine vollstaendigen Pfade.'
        Get-TreeSnapshot -Root $live | Should -Be $before
        @($script:VsEvents | Where-Object { $_ -match '^(start|register)' }) | Should -Be @()
    }

    It 'legt einen inzwischen geloeschten Schluessel samt Werten und Typen neu an' {
        $snapshot = New-VsRegistryRollbackSnapshot -Path $script:RegistryPath
        Remove-Item -LiteralPath $script:RegistryPath -Recurse -Force

        $errors = @(Restore-VsInstallTransaction -RegistrySnapshot $snapshot -TaskSnapshots @() -BackupPath $null -ActivatedFiles $script:Activated)

        $errors | Should -Be @()
        Get-RegistrySnapshot -Path $script:RegistryPath | Should -Be $script:Before.Registry
        @($script:VsEvents) | Should -Be @('acl') -Because 'die Rechte gehoeren zum Rollback'
    }

    It 'entfernt einen Schluessel, den es vor dem Lauf nicht gab' {
        $errors = @(Restore-VsInstallTransaction -RegistrySnapshot ([pscustomobject]@{ Existed = $false; Values = @(); Acl = $null }) -TaskSnapshots @() -BackupPath $null -ActivatedFiles $script:Activated)

        $errors | Should -Be @()
        Test-Path -LiteralPath $script:RegistryPath | Should -BeFalse
    }

    It 'setzt geaenderte Rechte wirklich auf dem Schluessel und verweigert fremde Wurzeln' {
        # Die echte Funktion; nur der Hive ist HKCU statt HKLM.
        $adapted = New-VsSourceBlock -Path $script:Installer -Extent $script:FunctionAst['Set-VsRegistrySecurityDescriptor'] -Replace $script:HkcuSecurityDescriptor
        $adapted.ToString() | Should -Not -Match 'HKLM:\\''|LocalMachine'
        . $adapted
        $acl = (Get-Item -LiteralPath $script:RegistryPath).GetAccessControl()
        $world = New-Object System.Security.Principal.SecurityIdentifier('S-1-1-0')
        $acl.AddAccessRule((New-Object System.Security.AccessControl.RegistryAccessRule($world, 'ReadKey', 'Allow')))

        Set-VsRegistrySecurityDescriptor -Path $script:RegistryPath -Acl $acl

        $rules = (Get-Item -LiteralPath $script:RegistryPath).GetAccessControl().GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])
        @($rules | Where-Object { $_.IdentityReference.Value -eq 'S-1-1-0' }) | Should -HaveCount 1
        { Set-VsRegistrySecurityDescriptor -Path 'HKU:\Software\X' -Acl $acl } | Should -Throw '*liegt nicht unter HKLM*'
        { Set-VsRegistrySecurityDescriptor -Path 'HKCU:\' -Acl $acl } | Should -Throw '*Wurzelknoten*'
    }

    It 'laesst die Live-Vorlage stehen, wenn das Vorlagen-Backup fehlt (AW1, B7)' {
        $live = Join-Path $script:PackagesRoot 'Package_Vorlage'
        $before = @(Get-TreeSnapshot -Root $live)
        $errors = @(Restore-VsInstallTransaction -RegistrySnapshot (New-VsRegistryRollbackSnapshot -Path $script:RegistryPath) -TaskSnapshots $script:Snapshots `
                -BackupPath $null -ActivatedFiles $script:Activated -TemplateBackupPath (Join-Path $script:PackagesRoot 'weg') -TemplateDestination $live -TemplateActivationStarted $true)

        $errors[0] | Should -BeLike 'Datei-Rollback: Paketvorlagen-Backup fehlt:*'
        Get-TreeSnapshot -Root $live | Should -Be $before -Because 'ohne Backup gibt es nichts, das die Vorlage ersetzen koennte'
    }

    It 'stellt die Rechte von vorher wieder her, auch Vererbung und Schutz (AW1, B2)' {
        # Die echte Funktion; nur der Hive ist HKCU statt HKLM.
        . (New-VsSourceBlock -Path $script:Installer -Extent $script:FunctionAst['Set-VsRegistrySecurityDescriptor'] -Replace $script:HkcuSecurityDescriptor)
        # Verglichen werden die Regeln und der Schutz der DACL. Das Steuerbit AI
        # (SE_DACL_AUTO_INHERITED) setzt Windows bei jedem Schreiben einer
        # ungeschuetzten DACL selbst; es aendert kein Recht.
        $sddl = {
            $text = (Get-Item -LiteralPath $script:RegistryPath).GetAccessControl().GetSecurityDescriptorSddlForm('Access')
            if ($text -notmatch '^D:([A-Z]*)(\(.*)$') { throw "Unerwartete SDDL: $text" }
            'D:' + ($Matches[1] -replace 'AI', '') + $Matches[2]
        }
        $before = & $sddl
        $snapshot = New-VsRegistryRollbackSnapshot -Path $script:RegistryPath
        # Wie die Haertung des Laufs: Vererbung abschalten, eine Regel dazu. Die
        # geerbten Regeln bleiben als eigene stehen, damit der Testlauf ohne
        # Adminrechte weiter lesen und schreiben darf.
        $acl = (Get-Item -LiteralPath $script:RegistryPath).GetAccessControl()
        $acl.SetAccessRuleProtection($true, $true)
        $acl.AddAccessRule((New-Object System.Security.AccessControl.RegistryAccessRule((New-Object System.Security.Principal.SecurityIdentifier('S-1-1-0')), 'ReadKey', 'Allow')))
        Set-VsRegistrySecurityDescriptor -Path $script:RegistryPath -Acl $acl
        & $sddl | Should -Not -Be $before -Because 'die Haertung muss gewirkt haben, sonst beweist der Rueckweg nichts'

        $errors = @(Restore-VsInstallTransaction -RegistrySnapshot $snapshot -TaskSnapshots @() -BackupPath $null -ActivatedFiles $script:Activated)

        $errors | Should -Be @()
        & $sddl | Should -Be $before
    }

    It 'sichert den (Standard)-Wert und schreibt ihn mit Typ zurueck (AW1, B4)' -ForEach @(
        @{ Case = 'Zeichenfolge, danach geaendert'; Kind = 'String'; Value = 'Vorgabe'; Change = { New-ItemProperty -Path $script:RegistryPath -Name '(default)' -Value 'neu' -PropertyType String -Force | Out-Null } }
        @{ Case = 'Zahl, danach entfernt'; Kind = 'DWord'; Value = 7; Change = { Clear-Item -LiteralPath $script:RegistryPath } }
    ) {
        New-ItemProperty -Path $script:RegistryPath -Name '(default)' -Value $Value -PropertyType $Kind -Force | Out-Null
        $before = @(Get-RegistrySnapshot -Path $script:RegistryPath)
        $before | Should -Contain ('|{0}|{1}' -f $Kind, $Value)
        $snapshot = New-VsRegistryRollbackSnapshot -Path $script:RegistryPath
        & $Change

        $errors = @(Restore-VsInstallTransaction -RegistrySnapshot $snapshot -TaskSnapshots @() -BackupPath $null -ActivatedFiles $script:Activated)

        $errors | Should -Be @()
        Get-RegistrySnapshot -Path $script:RegistryPath | Should -Be $before
    }

    It 'entfernt einen (Standard)-Wert, den es vor dem Lauf nicht gab, und behaelt die uebrigen (AW1, B4)' {
        $snapshot = New-VsRegistryRollbackSnapshot -Path $script:RegistryPath
        New-ItemProperty -Path $script:RegistryPath -Name '(default)' -Value 'neu' -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $script:RegistryPath -Name 'ReportToken' -Value 'neuer-token' -PropertyType String -Force | Out-Null

        $errors = @(Restore-VsInstallTransaction -RegistrySnapshot $snapshot -TaskSnapshots @() -BackupPath $null -ActivatedFiles $script:Activated)

        $errors | Should -Be @()
        Get-RegistrySnapshot -Path $script:RegistryPath | Should -Be $script:Before.Registry
    }
}
