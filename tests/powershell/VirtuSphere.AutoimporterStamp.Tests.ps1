# Pester-Suite fuer den Autoimporter AUT1 (Release 2026.11.8, 28.11.2026).
#
# Grundlage: Audit qa-artifacts/audit-mecm-2026-11-09/autoimporter.md (F-5 bis
# F-19) und das Versionsmodell AV-R01 bis AV-R04 (Nutzer 28.11.2026):
#  - Dateiauswahl, Sortierung und Lesefehler des Stamps je Paketordner
#    (F-5, F-6, F-17, F-19) auf echten Dateibaeumen unter $TestDrive;
#  - Versionsregeln, Duplikate, Ordnerlage und leise Ursachen als reine
#    Funktionen (AV-R02, AV-R03, F-8, F-14, F-6);
#  - Laufzyklen ueber den originalen Schleifenrumpf mit synthetischem MECM
#    (AV-R01, AV-E13, F-6, F-8, F-10, F-15, F-7).
# Namen sind synthetisch; kein MECM, keine Registry.

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:MecmDir = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm'
    $script:MecmCommon = Join-Path $script:MecmDir 'VirtuSphere-Common.ps1'
    $script:Importer = Join-Path $script:MecmDir 'mecm_autoimporter.ps1'

    function Invoke-InFileScope {
        param([string]$Path, [scriptblock]$Body, [object[]]$Arguments = @())
        & {
            param($p, $b, $a)
            . $p
            function Write-VsLog { param($Level, $Context, $Message) }
            & $b @a
        } $Path $Body $Arguments
    }

    function New-StampTree {
        param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][hashtable]$Files)
        foreach ($relative in $Files.Keys) {
            $full = Join-Path $Root $relative
            New-Item -ItemType Directory -Path (Split-Path $full -Parent) -Force | Out-Null
            [IO.File]::WriteAllText($full, [string]$Files[$relative])
        }
    }

    # Ordnerverknuepfung des Hosts: Junction unter Windows (ohne Sonderrecht),
    # sonst ein symbolischer Link; pwsh auf Linux legt fuer Junction keine
    # Verknuepfung an. Beide tragen ReparsePoint, das prueft der Helfer selbst.
    function New-StampLink {
        param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Target)
        $type = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'Junction' } else { 'SymbolicLink' }
        New-Item -ItemType $type -Path $Path -Target $Target | Out-Null
        if (((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) { throw "Verknuepfung fuer den Testfall fehlt: $Path" }
    }

    # Unabhaengige Nachbildung des Paketstamps von autoimporter/2.4 (Get-ChildItem
    # -Recurse -File -Force, Filter, Sort-Object FullName nach Kultur). Belegt, dass
    # -LegacyOrder fuer einen Baum ohne Verknuepfung bytegleich bleibt.
    function Get-Legacy24Stamp {
        param([Parameter(Mandatory)][string]$Path)
        $root = (Get-Item -LiteralPath $Path -Force).FullName.TrimEnd('\', '/')
        $files = @(Get-ChildItem -LiteralPath $root -Recurse -File -Force |
            Where-Object {
                $_.Name -notmatch '^(\.~|~\$)' -and
                $_.Name -notmatch '^(?i:thumbs\.db|desktop\.ini|\.ds_store)$' -and
                $_.Extension -notin @('.tmp', '.partial')
            } | Sort-Object FullName)
        $parts = foreach ($file in $files) {
            $relative = $file.FullName.Substring($root.Length).TrimStart('\', '/').Replace('\', '/')
            '{0}|{1}|{2}' -f $relative, $file.Length, (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
        $sha = [Security.Cryptography.SHA256]::Create()
        try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($parts -join "`n")))).Replace('-', '')) } finally { $sha.Dispose() }
    }

    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Importer, [ref]$tokens, [ref]$errors)
    $mainLoop = @($ast.FindAll({ param($node)
        $node -is [System.Management.Automation.Language.WhileStatementAst] -and
        $node.Condition.Extent.Text -eq '$true' -and $node.Extent.StartLineNumber -gt 70
    }, $true))
    if ($mainLoop.Count -ne 1) { throw 'Autoimporter-Hauptschleife konnte nicht eindeutig extrahiert werden.' }
    . (Join-Path $PSScriptRoot 'VirtuSphere.SourceBlock.ps1')
    $script:CycleBlock = New-VsSourceBlock -Path $script:Importer -Extent $mainLoop[0].Body.Statements

    # Synthetischer Bestand: Packages (Folder, Product, Version, Own), Apps in MECM
    # mit importiertem Manifest, Dateistand je Ordner.
    function New-VmBox {
        param([object[]]$Packages = @(), [hashtable]$Apps = @{})
        $box = [pscustomobject]@{
            Packages = [System.Collections.Generic.List[object]]@($Packages)
            Apps = (New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::OrdinalIgnoreCase))
            FolderStamps = (New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal))
            Legacy = (New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal))
            Unreadable = (New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal))
            TemplateCurrent = (New-Object 'System.Collections.Generic.Dictionary[string,bool]' ([StringComparer]::Ordinal))
            TemplateStamp = 'template-1'
            Requests = (New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::OrdinalIgnoreCase))
            Collections = (New-Object System.Collections.Generic.List[string])
            Deployments = (New-Object System.Collections.Generic.List[string])
            Calls = (New-Object System.Collections.Generic.List[string])
            Iteration = 0
        }
        foreach ($p in $Packages) { $box.FolderStamps[$p.Folder] = ('{0}' -f $p.Folder.ToUpperInvariant().PadRight(64, 'A')).Substring(0, 64) -replace '[^A-F0-9]', 'A' }
        foreach ($name in $Apps.Keys) {
            $box.Apps[$name] = [string]$Apps[$name]
            $box.Requests[$name] = [pscustomobject]@{
                State = 'requested'; Origin = 'current'; Manifest = [string]$Apps[$name]; RequestKind = 'initial'
                ApplicationModelName = "ScopeId_A/Application_$name"; ApplicationPackageId = 'XYZ00001'; BaselineContentId = 'Content1'
            }
        }
        return $box
    }

    function New-VmPackage {
        param([string]$Folder, [string]$Product, [string]$Version = '1', [bool]$Own = $false)
        return [pscustomobject]@{ Folder = $Folder; Product = $Product; Version = $Version; Own = $Own }
    }

    function Invoke-VmCycles {
        param([Parameter(Mandatory)]$Box, [int]$Iterations = 1, [scriptblock]$Between = {})
        . $script:MecmCommon
        $reports = New-Object System.Collections.Generic.List[object]
        $logs = New-Object System.Collections.Generic.List[object]
        $calls = $Box.Calls

        function Initialize-VsCmSite { param($Config) return 'XYZ' }
        function Get-VsProviderMachine { param($Config, $ProviderMachine) return 'provider.example.test' }
        function Get-CMFolder { param($FolderPath, $ErrorAction) return [pscustomobject]@{ Name = $FolderPath } }
        function Get-VsImporterTreeState {
            param($Path, $TemplatePath)
            $folders = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
            $unreadable = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
            foreach ($p in $Box.Packages) {
                if ($Box.Unreadable.ContainsKey($p.Folder)) { $folders[$p.Folder] = 'unreadable'; $unreadable[$p.Folder] = $Box.Unreadable[$p.Folder] }
                else { $folders[$p.Folder] = $Box.FolderStamps[$p.Folder] }
            }
            $template = New-Object System.Collections.Generic.List[string]
            $template.Add(('template/x|1|{0}' -f $Box.TemplateStamp))
            return [pscustomobject]@{ Folders = $folders; Unreadable = $unreadable; TemplateParts = $template }
        }
        function Get-VsFilesManifestStamp {
            param($Path, $TemplatePath, [switch]$LegacyOrder)
            $leaf = Split-Path $Path -Leaf
            if ($LegacyOrder -and $Box.Legacy.ContainsKey($leaf)) { return $Box.Legacy[$leaf] }
            return $Box.FolderStamps[$leaf]
        }
        function Test-Path { param($Path, $LiteralPath, $PathType) return $true }
        function Get-ChildItem {
            param($Path, $LiteralPath, [switch]$Directory, [switch]$Force)
            return @($Box.Packages | ForEach-Object { [pscustomobject]@{ Name = $_.Folder; FullName = (Join-Path $basePath $_.Folder) } })
        }
        function Read-VsPackageConfig {
            param($Folder)
            $leaf = Split-Path $Folder -Leaf
            $p = @($Box.Packages | Where-Object { $_.Folder -eq $leaf })[0]
            return [pscustomobject]@{
                ProjectName = $p.Product; version = $p.Version; FolderName = $leaf; removeOldVersion = 'false'
                generateOwnDeviceColletion = $(if ($p.Own) { 'true' } else { 'false' }); DeployTo = ''
                InstallationBehaviorType = 'InstallForSystem'; ErrorAction = 'Stop'
            }
        }
        function New-VmApp {
            param([string]$Name)
            return [pscustomobject]@{
                LocalizedDisplayName = $Name; ModelName = "ScopeId_A/Application_$Name"; PackageID = 'XYZ00001'
                LocalizedDescription = $script:VsManagedPackageApplicationMarker; ObjectPath = '/VirtuSphere_Applications'
            }
        }
        function Get-CMApplication {
            param($Name, [switch]$Fast, $ErrorAction)
            if ($Name.EndsWith('-*')) {
                $calls.Add(('{0}|app-inventory|{1}' -f $Box.Iteration, $Name))
                $prefix = $Name.Substring(0, $Name.Length - 1)
                return @($Box.Apps.Keys | Where-Object { $_.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object { New-VmApp -Name $_ })
            }
            if ($Box.Apps.ContainsKey($Name)) { return (New-VmApp -Name $Name) }
            return @()
        }
        function New-CMApplication { param($Name, $Description, $ErrorAction) $calls.Add(('{0}|app-new|{1}' -f $Box.Iteration, $Name)); $Box.Apps[$Name] = '' }
        function New-CMDetectionClauseRegistryKeyValue { return [pscustomobject]@{ Clause = 1 } }
        function Add-CMScriptDeploymentType { $calls.Add(('{0}|dt-new' -f $Box.Iteration)) }
        function Get-CMDeploymentType {
            param($ApplicationName, $ErrorAction)
            return [pscustomobject]@{
                LocalizedDisplayName = "$ApplicationName Deployment"; AppModelName = "ScopeId_A/Application_$ApplicationName"
                ModelName = "ScopeId_A/DeploymentType_$ApplicationName"; CI_UniqueID = "ScopeId_A/DeploymentType_$ApplicationName/Content1"; ContentId = 'Content1'
            }
        }
        function Get-VsPackageContentRequest {
            param($ApplicationName)
            if ($Box.Requests.ContainsKey($ApplicationName)) { return $Box.Requests[$ApplicationName] }
            return (New-VsContentRequestRecord -State none -Origin absent)
        }
        function Set-VsPackageContentRequest {
            param($ApplicationName, $State, $Manifest, $RequestKind, $ApplicationModelName, $ApplicationPackageId, $BaselineContentId)
            $calls.Add(('{0}|request-set|{1}|{2}' -f $Box.Iteration, $ApplicationName, $State))
            $Box.Requests[$ApplicationName] = [pscustomobject]@{
                State = $State; Origin = 'current'; Manifest = $Manifest; RequestKind = $RequestKind
                ApplicationModelName = $ApplicationModelName; ApplicationPackageId = $ApplicationPackageId; BaselineContentId = $BaselineContentId
            }
        }
        function Confirm-VsPackageContentRequest { param($ApplicationName) $Box.Requests[$ApplicationName].State = 'requested' }
        function Get-VsContentDistributionSnapshot {
            param($ApplicationName, $Application)
            $state = if ($Box.Requests.ContainsKey($ApplicationName)) { 'succeeded' } else { 'not_started' }
            return [pscustomobject]@{ State = $state; SourceVersion = 1; TargetCount = 1 }
        }
        function Get-VsDistributionPointGroupState { param($GroupName) return 'has_members' }
        function Start-CMContentDistribution { param($ApplicationName, $DistributionPointGroupName, $ErrorAction) $calls.Add(('{0}|distribute|{1}' -f $Box.Iteration, $ApplicationName)) }
        function Update-CMDistributionPoint { param($ApplicationName, $DeploymentTypeName, $ErrorAction) $calls.Add(('{0}|update|{1}' -f $Box.Iteration, $ApplicationName)) }
        function Test-VsPackageTemplateSetCurrent {
            param($TemplateRoot, $PackageRoot)
            $leaf = Split-Path $PackageRoot -Leaf
            if ($Box.TemplateCurrent.ContainsKey($leaf)) { return $Box.TemplateCurrent[$leaf] }
            return $true
        }
        function Sync-VsPackageTemplateSet {
            param($TemplateRoot, $PackageRoot)
            $leaf = Split-Path $PackageRoot -Leaf
            $calls.Add(('{0}|template-sync|{1}' -f $Box.Iteration, $leaf))
            $Box.TemplateCurrent[$leaf] = $true
            # Der Abgleich schreibt Dateien: der Paketstamp aendert sich.
            $Box.FolderStamps[$leaf] = ('F' * 64)
        }
        function Get-CMSite { param($SiteCode, $ErrorAction) return [pscustomobject]@{ SiteCode = $SiteCode } }
        function Get-CMCollection { param($Name, $ErrorAction) return @() }
        function Get-CMDeviceCollection {
            param($Name, $ErrorAction)
            return @($Box.Collections | Where-Object { $_ -eq $Name } | ForEach-Object { [pscustomobject]@{ Name = $_; ObjectPath = '/VirtuSphere_Applications' } })
        }
        function New-CMDeviceCollection { param($Name, $LimitingCollectionName, $Comment, $ErrorAction) $calls.Add(('{0}|collection-new|{1}' -f $Box.Iteration, $Name)); $Box.Collections.Add($Name) }
        function Move-CMObject { param($FolderPath, $ErrorAction) $calls.Add(('{0}|move' -f $Box.Iteration)) }
        function Get-CMApplicationDeployment {
            param($Name, $CollectionName, $ErrorAction)
            return @($Box.Deployments | Where-Object { $_ -eq ('{0}|{1}' -f $Name, $CollectionName) })
        }
        function New-CMApplicationDeployment {
            param($Name, $CollectionName, $DeployAction, $DeployPurpose, $UserNotification, $ErrorAction)
            $calls.Add(('{0}|deployment-new|{1}' -f $Box.Iteration, $CollectionName))
            $Box.Deployments.Add(('{0}|{1}' -f $Name, $CollectionName))
        }
        function New-VsRunId { return ('{0:D32}' -f $Box.Iteration) }
        function Get-VsRunDurationMilliseconds { param($StartedAt) return 25 }
        if ($Box.PSObject.Properties['OldPortal'] -and $Box.OldPortal) {
            # Ein Portal vor 2026.11.8 kennt die Summary-Schluessel scan und
            # templates_outdated nicht und lehnt jeden Bericht mit 400 ab. Der echte
            # Send-VsRunReport aus Common laeuft, nur der Transport ist ersetzt.
            function Invoke-VsApi {
                param($Config, $Path, $Method, $Body, $TimeoutSec)
                $calls.Add(('{0}|report-rejected|{1}' -f $Box.Iteration, $Body['event']))
                $exception = New-Object System.Exception 'The remote server returned an error: (400) Bad Request.'
                $exception | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = 400 }) -Force
                $record = New-Object System.Management.Automation.ErrorRecord $exception, 'HttpError', 'InvalidOperation', $null
                $record.ErrorDetails = New-Object System.Management.Automation.ErrorDetails('{"error":"Invalid summary"}')
                throw $record
            }
        } else {
            function Send-VsRunReport {
                param($Config, $Source, $RunEvent, $RunId, $IntervalSeconds, $Outcome, $ErrorCategory, $DurationMs, $Detail, $Summary, $ScriptVersion)
                if ($RunEvent -eq 'completed') {
                    [void]$reports.Add([pscustomobject]@{ Iteration = $Box.Iteration; Outcome = $Outcome; Category = $ErrorCategory; Detail = $Detail; Summary = $Summary })
                }
            }
        }
        function Write-VsLog { param($Level, $Context, $Message) [void]$logs.Add([pscustomobject]@{ Iteration = $Box.Iteration; Level = $Level; Context = $Context; Message = $Message }) }
        function Write-Host { param($Object, $ForegroundColor) }
        function Start-Sleep { param($Seconds) }

        $fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) 'fixture-aut1'
        # Join-Path bricht unter pwsh auf Linux an einem UNC-Pfad ab (kein Laufwerk);
        # die Neuanlage fuegt den Share zusammen und erreicht ihn erst dort.
        $packagesShare = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { '\\fileserver.example.test\packages' } else { '/srv/fileserver.example.test/packages' }
        $config = [pscustomobject]@{ PackagesRoot = $fixtureRoot; PackagesShare = $packagesShare }
        $basePath = Join-Path $fixtureRoot 'files'
        $templatePath = Join-Path $fixtureRoot 'Package_Vorlage'
        $networkPath = $config.PackagesShare
        $appFolderName = $script:VsApplicationsFolderName
        $dpGroupName = 'DP-Fixture'
        $intervalSeconds = 60
        $SCRIPT_VERSION = 'autoimporter/fixture'
        $siteCode = $null
        $providerMachine = $null
        $lastFilesStamp = ''
        $loop = 0
        $outdatedTemplateFolders = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $lastQuietLogAt = [datetime]::MinValue
        $rememberedDistributionHints = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
        $lastHintRefresh = Get-Date
        $openPackages = New-VsImporterOpenPackageSet

        for ($i = 1; $i -le $Iterations; $i++) {
            $Box.Iteration = $i
            if ($i -gt 1) { . $Between $i }
            . $script:CycleBlock
        }
        return [pscustomobject]@{
            Reports = $reports.ToArray(); Logs = $logs.ToArray(); Calls = $calls.ToArray(); Open = $openPackages
        }
    }
}

Describe 'AUT1 F-17: eine Dateiauswahl je Baum, Ausschluesse als Daten' {
    It 'Paketordner: versteckte Dateien zaehlen, Verwaltungs-, Sperr- und halb kopierte Dateien nicht' {
        $root = Join-Path $TestDrive 'pkg-filter'
        New-StampTree -Root $root -Files @{
            'install.ps1' = 'a'; 'config.json' = '{}'; 'powershell\Setup.ps1' = 'b'
            'Thumbs.db' = 'x'; 'desktop.ini' = 'x'; '.DS_Store' = 'x'; '~$lock.docx' = 'x'; '.~tmp' = 'x'
            'payload.TMP' = 'x'; 'payload.partial' = 'x'; '.gitkeep' = 'k'
        }
        $hidden = Join-Path $root 'hidden.txt'
        [IO.File]::WriteAllText($hidden, 'h')
        (Get-Item -LiteralPath $hidden).Attributes = 'Hidden'
        $names = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($root) -Body {
            param($r) @(Get-VsStampFiles -Root $r -Kind Package | ForEach-Object { $_.FullName.Substring($r.Length + 1).Replace('\', '/') })
        }
        @($names | Sort-Object) | Should -Be @('.gitkeep', 'config.json', 'hidden.txt', 'install.ps1', 'powershell/Setup.ps1')
    }

    It 'Paketvorlage: nur .gitkeep faellt weg' {
        $root = Join-Path $TestDrive 'tpl-filter'
        New-StampTree -Root $root -Files @{ 'install.ps1' = 'a'; '.gitkeep' = 'k'; 'reporting\x.tmp' = 't' }
        $names = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($root) -Body {
            param($r) @(Get-VsStampFiles -Root $r -Kind Template | ForEach-Object { $_.Name })
        }
        @($names | Sort-Object) | Should -Be @('install.ps1', 'x.tmp')
    }

    It 'die Ausschluesse stehen genau einmal im Quelltext (keine zweite literale Liste)' {
        $common = Get-Content -LiteralPath $script:MecmCommon -Raw
        @([regex]::Matches($common, "'\.tmp', '\.partial'")).Count | Should -Be 1
        @([regex]::Matches($common, "\.gitkeep'")).Count | Should -Be 1
    }
}

Describe 'AUT1 F-19: ordinal sortiert, mit bytegleichem Altwert fuer den Uebergang' {
    It 'LegacyOrder ist bytegleich zum Paketstamp von autoimporter/2.4' {
        $root = Join-Path $TestDrive 'legacy-equal'
        New-StampTree -Root $root -Files @{ 'install.ps1' = 'a'; 'config.json' = '{}'; 'powershell\a-b.ps1' = 'x'; 'powershell\ab.ps1' = 'y'; 'powershell\Zeta.ps1' = 'z'; 'powershell\alpha.ps1' = 'w' }
        $legacy = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($root) -Body { param($r) Get-VsFilesManifestStamp -Path $r -LegacyOrder }
        $legacy | Should -Be (Get-Legacy24Stamp -Path $root)
    }

    It 'die ordinale Reihenfolge haengt nicht an der Kultur des Kontos' {
        $root = Join-Path $TestDrive 'ordinal'
        New-StampTree -Root $root -Files @{ 'b.ps1' = '1'; 'B.ps1x' = '2'; 'a-b.ps1' = '3'; 'ab.ps1' = '4'; '_x.ps1' = '5' }
        $names = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($root) -Body {
            param($r) @(Get-VsStampFiles -Root $r -Kind Package | ForEach-Object { $_.Name })
        }
        $expected = [string[]]@('b.ps1', 'B.ps1x', 'a-b.ps1', 'ab.ps1', '_x.ps1')
        [Array]::Sort($expected, [StringComparer]::Ordinal)
        $names | Should -Be $expected
    }

    It 'gleicher Inhalt ergibt in jeder Kultur denselben Stamp' {
        $root = Join-Path $TestDrive 'culture'
        New-StampTree -Root $root -Files @{ 'a-b.ps1' = '1'; 'ab.ps1' = '2'; 'Zeta.ps1' = '3'; 'alpha.ps1' = '4' }
        $stamps = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($root) -Body {
            param($r)
            $original = [Threading.Thread]::CurrentThread.CurrentCulture
            try {
                foreach ($name in @('de-DE', 'en-US', 'sv-SE', 'tr-TR')) {
                    [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo($name)
                    Get-VsFilesManifestStamp -Path $r
                }
            } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $original }
        }
        @($stamps | Sort-Object -Unique).Count | Should -Be 1
    }
}

Describe 'AUT1 F-5 und F-6: ein unlesbarer Ordner blockiert nur sich selbst' {
    It 'eine Verknuepfung im Paket wird nicht verfolgt und ist ein Lesefehler (Grund link)' {
        $files = Join-Path $TestDrive 'files-link'
        New-StampTree -Root $files -Files @{ 'Good\install.ps1' = 'a'; 'Linked\install.ps1' = 'b'; 'Target\big.bin' = 'c' }
        New-StampLink -Path (Join-Path $files 'Linked\loop') -Target (Join-Path $files 'Target')
        $state = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($files) -Body { param($f) Get-VsImporterTreeState -Path $f }
        $state.Unreadable['Linked'] | Should -Be 'link'
        $state.Folders['Linked'] | Should -Be 'unreadable'
        $state.Folders['Good'] | Should -Match '^[A-F0-9]{64}$'
        $state.Folders['Target'] | Should -Match '^[A-F0-9]{64}$'
    }

    It 'ein Paketordner, der selbst eine Verknuepfung ist, wird nicht gelesen' {
        $files = Join-Path $TestDrive 'files-folderlink'
        New-StampTree -Root $files -Files @{ 'Real\install.ps1' = 'a' }
        New-StampLink -Path (Join-Path $files 'Alias') -Target (Join-Path $files 'Real')
        $state = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($files) -Body { param($f) Get-VsImporterTreeState -Path $f }
        $state.Unreadable['Alias'] | Should -Be 'link'
        $state.Unreadable.ContainsKey('Real') | Should -BeFalse
    }

    It 'eine gesperrte Datei sperrt nur ihr Paket (Grund locked); die uebrigen bekommen ihren Stamp' {
        $files = Join-Path $TestDrive 'files-locked'
        New-StampTree -Root $files -Files @{ 'Alpha\install.ps1' = 'a'; 'Beta\install.ps1' = 'b' }
        $stream = [IO.File]::Open((Join-Path $files 'Beta\install.ps1'), 'Open', 'ReadWrite', 'None')
        try {
            $state = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($files) -Body { param($f) Get-VsImporterTreeState -Path $f }
        } finally { $stream.Dispose() }
        $state.Unreadable['Beta'] | Should -Be 'locked'
        $state.Folders['Alpha'] | Should -Match '^[A-F0-9]{64}$'
    }

    It 'eine gesperrte Vorlagendatei gilt fuer alle Pakete und wirft weiter (source_changing)' {
        $files = Join-Path $TestDrive 'files-tpl'
        $template = Join-Path $TestDrive 'tpl-locked'
        New-StampTree -Root $files -Files @{ 'Alpha\install.ps1' = 'a' }
        New-StampTree -Root $template -Files @{ 'install.ps1' = 't' }
        $stream = [IO.File]::Open((Join-Path $template 'install.ps1'), 'Open', 'ReadWrite', 'None')
        try {
            $category = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($files, $template) -Body {
                param($f, $t)
                try { Get-VsImporterTreeState -Path $f -TemplatePath $t | Out-Null; 'kein Fehler' } catch { Get-VsExceptionRunCategory -ErrorRecord $_ }
            }
        } finally { $stream.Dispose() }
        $category | Should -Be 'source_changing'
    }

    It 'ein MECM-Zugriffsfehler im Paketrahmen ist kein unlesbarer Ordner' {
        $reason = Invoke-InFileScope -Path $script:MecmCommon -Body {
            try { throw (New-Object System.UnauthorizedAccessException 'SMS Provider: Zugriff verweigert') } catch { Get-VsStampUnreadableReason -ErrorRecord $_ }
        }
        $reason | Should -Be ''
    }
}

Describe 'AUT1 F-6: leise Ursache bis zum dritten Versuch' {
    It 'erscheint erst ab dem dritten Versuch in Folge und zaehlt nach einer Heilung neu' {
        $visible = Invoke-InFileScope -Path $script:MecmCommon -Body {
            $set = New-VsImporterOpenPackageSet
            $now = Get-Date '2026-11-28T10:00:00'
            $seen = foreach ($attempt in 1..3) {
                [void](Set-VsImporterOpenPackage -OpenPackages $set -Folder 'Beta' -IntervalSeconds 60 -Causes @('package_source_unreadable target=Beta') -Now $now)
                @(Get-VsImporterOpenCauses -OpenPackages $set).Count
            }
            [void](Set-VsImporterOpenPackage -OpenPackages $set -Folder 'Beta' -IntervalSeconds 60 -Causes @() -Now $now)
            [void](Set-VsImporterOpenPackage -OpenPackages $set -Folder 'Beta' -IntervalSeconds 60 -Causes @('package_source_unreadable target=Beta') -Now $now)
            $seen + @(@(Get-VsImporterOpenCauses -OpenPackages $set).Count)
        }
        $visible | Should -Be @(0, 0, 1, 0)
    }

    It 'wird wie eine voruebergehende Ursache wiederholt (wachsender Abstand)' {
        $delays = Invoke-InFileScope -Path $script:MecmCommon -Body {
            $set = New-VsImporterOpenPackageSet
            foreach ($attempt in 1..3) {
                [void](Set-VsImporterOpenPackage -OpenPackages $set -Folder 'Beta' -IntervalSeconds 60 -Causes @('package_source_unreadable target=Beta'))
                $set['Beta'].DelaySeconds
            }
        }
        $delays | Should -Be @(60, 120, 240)
    }
}

Describe 'AV-R02 und AV-R03: nur eine echt hoehere version aus Zahlen und Punkten' {
    It 'hoechste vorhandene Version von <Product> aus <Names> ist <Expected>' -ForEach @(
        @{ Product = 'Firefox'; Names = @('Firefox-128.0', 'Firefox-128.1', 'Firefox-ESR-115'); Expected = '128.1' },
        @{ Product = 'Firefox'; Names = @('firefox-130', 'Firefox-128.1'); Expected = '130' },
        @{ Product = 'Firefox'; Names = @('Firefox-2.0b', 'Firefox-1.0'); Expected = '1.0' },
        @{ Product = 'Firefox'; Names = @('Firefox-ESR-115'); Expected = '' },
        @{ Product = 'Agent'; Names = @(); Expected = '' }
    ) {
        $highest = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($Product, $Names) -Body {
            param($p, $n) Get-VsHighestPackageVersion -ProductName $p -Names $n
        }
        $highest | Should -Be $Expected
    }

    It 'version <Version> gegen hoechste <Highest> ergibt <Expected>' -ForEach @(
        @{ Version = '1.1'; Highest = '1.0'; Expected = 'create' },
        @{ Version = '1.0'; Highest = ''; Expected = 'create' },
        @{ Version = '1.0.0'; Highest = '1.0'; Expected = 'not_higher' },
        @{ Version = '0.9'; Highest = '1.0'; Expected = 'not_higher' },
        @{ Version = '10.0'; Highest = '9.9'; Expected = 'create' },
        @{ Version = '2.0b'; Highest = ''; Expected = 'invalid' },
        @{ Version = '01.2'; Highest = ''; Expected = 'invalid' }
    ) {
        $decision = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($Version, $Highest) -Body {
            param($v, $h) Get-VsNewVersionDecision -Version $v -HighestVersion $h
        }
        $decision | Should -Be $Expected
    }
}

Describe 'AUT1 F-8: doppelte Quellordner' {
    It 'findet <Name>' -ForEach @(
        @{ Name = 'gleiches Name-Version'; Packages = @(@('a', 'Agent', '1'), @('b', 'Agent', '1'), @('c', 'Agent', '2')); Expected = @('a', 'b') },
        @{ Name = 'Schreibweise der Version'; Packages = @(@('a', 'Agent', '1'), @('b', 'Agent', '1')); Expected = @('a', 'b') },
        @{ Name = 'ProjectName nur in Gross-/Kleinschreibung verschieden'; Packages = @(@('a', 'Firefox', '1'), @('b', 'firefox', '2')); Expected = @('a', 'b') },
        @{ Name = 'nichts bei verschiedenen Versionen'; Packages = @(@('a', 'Agent', '1'), @('b', 'Agent', '2')); Expected = @() }
    ) {
        $configs = @($Packages | ForEach-Object { [pscustomobject]@{ FolderName = $_[0]; ProjectName = $_[1]; version = $_[2] } })
        $found = Invoke-InFileScope -Path $script:MecmCommon -Arguments @(, $configs) -Body {
            param($c) $d = Get-VsPackageSourceDuplicates -Packages $c; @($d.Keys | Sort-Object)
        }
        @($found) | Should -Be $Expected
    }
}

Describe 'AUT1 F-14: Ordnerlage als ganzes Segment' {
    It '<ObjectPath> liegt im Ordner: <Expected>' -ForEach @(
        @{ ObjectPath = '/VirtuSphere_Applications'; Expected = $true },
        @{ ObjectPath = '/virtusphere_applications'; Expected = $true },
        @{ ObjectPath = '/X_VirtuSphere_Applications'; Expected = $false },
        @{ ObjectPath = '/Alt/VirtuSphere_Applications'; Expected = $false },
        @{ ObjectPath = '/'; Expected = $false },
        @{ ObjectPath = ''; Expected = $false }
    ) {
        $inFolder = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($ObjectPath) -Body {
            param($p) Test-VsInOrgFolder -Collection ([pscustomobject]@{ Name = 'Agent-1'; ObjectPath = $p }) -FolderPath 'XYZ:\DeviceCollection\VirtuSphere_Applications'
        }
        $inFolder | Should -Be $Expected
    }
}

Describe 'AUT1 F-7: config.json per LiteralPath, fehlende Datei mit Logzeile' {
    It 'liest einen Ordner mit eckigen Klammern im Namen' {
        $folder = Join-Path $TestDrive 'Agent [x64]'
        New-StampTree -Root $folder -Files @{ 'config.json' = '{"ProjectName":"Agent","version":"1","ErrorAction":"Stop"}' }
        $cfg = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($folder) -Body { param($f) Read-VsPackageConfig -Folder $f }
        $cfg.ProjectName | Should -Be 'Agent'
    }

    It 'nennt eine fehlende config.json im Log' {
        $folder = Join-Path $TestDrive 'Helfer'
        New-StampTree -Root $folder -Files @{ 'notiz.txt' = 'x' }
        $logs = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($folder) -Body {
            param($f)
            $script:aut1Logs = New-Object System.Collections.Generic.List[string]
            function Write-VsLog { param($Level, $Context, $Message) $script:aut1Logs.Add(('{0}|{1}' -f $Level, $Message)) }
            [void](Read-VsPackageConfig -Folder $f)
            $script:aut1Logs.ToArray()
        }
        @($logs | Where-Object { $_ -like 'WARN|config.json fehlt*' }).Count | Should -Be 1
    }
}

Describe 'AUT1 F-9 und F-12: Laufzaehler, Vorlage aus dem Cache' {
    It 'ein zweiter Lauf ohne Aenderung hasht weder Paket noch Vorlage neu' {
        $files = Join-Path $TestDrive 'files-cache'
        $template = Join-Path $TestDrive 'tpl-cache'
        New-StampTree -Root $files -Files @{ 'Alpha\install.ps1' = 'a'; 'Alpha\config.json' = '{}' }
        New-StampTree -Root $template -Files @{ 'install.ps1' = 't'; 'reporting\gen1\Reporter.ps1' = 'r1'; 'reporting\gen2\Reporter.ps1' = 'r2' }
        $stats = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($files, $template) -Body {
            param($f, $t)
            # Ohne NTFS-ChangeTime (pwsh auf Linux) bleibt der Cache laut Vertrag aus;
            # der Fall prueft die Cachelogik dort mit einer festen Aenderungszeit.
            # Unter Windows laeuft die echte.
            if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
                function Get-VsFileChangeTicks { param($Path) [DateTime]::UtcNow.AddDays(-5).Date.Ticks }
            }
            $script:VsStampHashCacheSettleSeconds = 0
            Clear-VsStampHashCache
            Start-VsStampHashRun
            [void](Get-VsImporterTreeState -Path $f -TemplatePath $t)
            $first = [pscustomobject]@{ Files = $script:VsStampRunStats.Files; Hashed = $script:VsStampRunStats.Hashed }
            Start-VsStampHashRun
            [void](Get-VsImporterTreeState -Path $f -TemplatePath $t)
            $second = [pscustomobject]@{ Files = $script:VsStampRunStats.Files; Hashed = $script:VsStampRunStats.Hashed; Hits = $script:VsStampRunStats.CacheHits; Bytes = $script:VsStampRunStats.HashedBytes }
            , @($first, $second)
        }
        $stats[0].Files | Should -Be 5
        $stats[0].Hashed | Should -Be 5
        $stats[1].Hashed | Should -Be 0 -Because 'AL1 deckt Altpakete und alle reporting-Generationen der Vorlage (F-12)'
        $stats[1].Hits | Should -Be 5
        $stats[1].Bytes | Should -Be 0
    }
}

Describe 'AV-R01 im Lauf: nur eine hoehere version wirkt auf MECM' {
    It 'legt eine hoehere Version an, verteilt sie einmal und bleibt danach ruhig (F-10)' {
        $box = New-VmBox -Packages @(New-VmPackage -Folder 'agent' -Product 'Agent' -Version '1.1' -Own $true) -Apps @{ 'Agent-1.0' = ('A' * 64) }
        $box.TemplateCurrent['agent'] = $false
        $r = Invoke-VmCycles -Box $box -Iterations 2
        $r.Calls | Should -Contain '1|app-new|Agent-1.1'
        $r.Calls | Should -Contain '1|template-sync|agent'
        $r.Calls | Should -Contain '1|distribute|Agent-1.1'
        @($r.Calls | Where-Object { $_ -like '*|update|*' }).Count | Should -Be 0
        $r.Reports[1].Summary.unchanged | Should -Be 1 -Because 'der eigene Vorlagenabgleich ist kein neuer Dateistand (F-10)'
        $r.Reports[0].Outcome | Should -Be 'ok'
        $r.Reports[0].Summary.scan | Should -Be 'full' -Because 'SY3-a: nur die Dauer eines Vollscans bemisst die Frist'
        $r.Reports[1].Summary.ContainsKey('scan') | Should -BeFalse -Because 'ein No-op-Lauf sendet keine Scanart'
    }

    It 'eine nicht hoehere oder ungueltige neue Version legt nichts an (<Version>)' -ForEach @(
        @{ Version = '1.0.0'; Cause = 'package_version_not_higher' },
        @{ Version = '0.9'; Cause = 'package_version_not_higher' },
        @{ Version = '2.0b'; Cause = 'package_version_invalid' }
    ) {
        $box = New-VmBox -Packages @(New-VmPackage -Folder 'agent' -Product 'Agent' -Version $Version -Own $true) -Apps @{ 'Agent-1.0' = ('A' * 64) }
        $r = Invoke-VmCycles -Box $box -Iterations 2
        @($r.Calls | Where-Object { $_ -match '\|(app-new|template-sync|collection-new|deployment-new|distribute)\|' }).Count | Should -Be 0
        $r.Reports[0].Outcome | Should -Be 'warning'
        $r.Reports[0].Detail | Should -Be ("{0} target=Agent-{1}" -f $Cause, $Version)
        $r.Reports[1].Summary.unchanged | Should -Be 1 -Because 'nur eine Dateiaenderung behebt das, keine Wiederholung'
        $r.Reports[1].Detail | Should -Be ("{0} target=Agent-{1}" -f $Cause, $Version)
    }

    It 'zwei neue Versionen im selben Scan entstehen beide, unabhaengig von der Ordnerreihenfolge' {
        $box = New-VmBox -Packages @(
            (New-VmPackage -Folder 'agent-a' -Product 'Agent' -Version '1.2'),
            (New-VmPackage -Folder 'agent-b' -Product 'Agent' -Version '1.1')
        ) -Apps @{ 'Agent-1.0' = ('A' * 64) }
        $r = Invoke-VmCycles -Box $box
        $r.Calls | Should -Contain '1|app-new|Agent-1.2'
        $r.Calls | Should -Contain '1|app-new|Agent-1.1'
        @($r.Calls | Where-Object { $_ -like '1|app-inventory|*' }).Count | Should -Be 1 -Because 'die hoechste Version wird einmal je Scan und Produkt gelesen'
    }

    It 'Dateien ohne Anhebung geaendert: kein MECM-Write, Warnung, bis die Aenderung zurueckgenommen ist' {
        $box = New-VmBox -Packages @(New-VmPackage -Folder 'agent' -Product 'Agent' -Version '1.0' -Own $true) -Apps @{ 'Agent-1.0' = ('A' * 64) }
        $box.FolderStamps['agent'] = ('B' * 64)
        $r = Invoke-VmCycles -Box $box -Iterations 3 -Between {
            param($i)
            if ($i -eq 3) { $Box.FolderStamps['agent'] = ('A' * 64) }
        }
        @($r.Calls | Where-Object { $_ -match '^[12]\|(collection-new|deployment-new|move|update|distribute|request-set)' }).Count | Should -Be 0
        $r.Reports[0].Detail | Should -Be 'package_version_not_raised target=Agent-1.0'
        $r.Reports[0].Outcome | Should -Be 'warning'
        $r.Reports[1].Summary.unchanged | Should -Be 1
        $r.Reports[1].Detail | Should -Be 'package_version_not_raised target=Agent-1.0'
        $r.Reports[2].Outcome | Should -Be 'ok' -Because 'zurueckgenommen ist der Punkt behoben'
        $r.Calls | Should -Contain '3|collection-new|Agent-1.0' -Because 'mit dem importierten Stand zieht der Vollscan die Collection nach'
    }

    It 'eine nur anders sortierte Altversion loest weder Warnung noch Neuverteilung aus (N1)' {
        $box = New-VmBox -Packages @(New-VmPackage -Folder 'agent' -Product 'Agent' -Version '1.0') -Apps @{ 'Agent-1.0' = ('A' * 64) }
        $box.FolderStamps['agent'] = ('C' * 64)
        $box.Legacy['agent'] = ('A' * 64)
        $r = Invoke-VmCycles -Box $box -Iterations 2
        $r.Reports[0].Outcome | Should -Be 'ok'
        $r.Reports[0].Detail | Should -BeNullOrEmpty
        $r.Calls | Should -Contain '1|request-set|Agent-1.0|requested'
        @($r.Calls | Where-Object { $_ -match '\|(update|distribute)\|' }).Count | Should -Be 0
        $box.Requests['Agent-1.0'].Manifest | Should -Be ('C' * 64)
        $r.Reports[1].Summary.unchanged | Should -Be 1
    }

    It 'eine neue Vorlage gibt eine Hinweiszeile, keinen Abgleich und keine Warnung je Paket (AV-E13)' {
        $box = New-VmBox -Packages @(
            (New-VmPackage -Folder 'agent' -Product 'Agent' -Version '1.0'),
            (New-VmPackage -Folder 'beta' -Product 'Beta' -Version '2.0')
        ) -Apps @{ 'Agent-1.0' = 'AGENT'.PadRight(64, 'A'); 'Beta-2.0' = 'BETA'.PadRight(64, 'A') }
        $box.FolderStamps['agent'] = 'AGENT'.PadRight(64, 'A')
        $box.FolderStamps['beta'] = 'BETA'.PadRight(64, 'A')
        $r = Invoke-VmCycles -Box $box -Iterations 2 -Between {
            param($i)
            $Box.TemplateStamp = 'template-2'
            $Box.TemplateCurrent['agent'] = $false
            $Box.TemplateCurrent['beta'] = $false
        }
        @($r.Calls | Where-Object { $_ -match '\|(template-sync|update|distribute)\|' }).Count | Should -Be 0
        $r.Reports[1].Outcome | Should -Be 'ok'
        $r.Reports[1].Detail | Should -BeNullOrEmpty
        @($r.Logs | Where-Object { $_.Iteration -eq 2 -and $_.Message -like 'Hinweis: 2 Paket(e) nutzen eine aeltere Paketvorlage*' }).Count | Should -Be 1
        $r.Reports[0].Summary.templates_outdated | Should -Be 0
        $r.Reports[1].Summary.templates_outdated | Should -Be 2
    }
}

Describe 'AUT1 im Lauf: Quellfehler, Duplikate, gleichnamige Collections, leere Ordner' {
    It 'ein unlesbarer Ordner (F-6) ist bis zum dritten Versuch nur im Log, die uebrigen Pakete laufen' {
        $box = New-VmBox -Packages @(
            (New-VmPackage -Folder 'alpha' -Product 'Alpha' -Version '1.0'),
            (New-VmPackage -Folder 'beta' -Product 'Beta' -Version '1.0')
        ) -Apps @{ 'Beta-1.0' = '' }
        $box.Unreadable['alpha'] = 'locked'
        $box.Requests['Beta-1.0'].Manifest = $box.FolderStamps['beta']
        $r = Invoke-VmCycles -Box $box -Iterations 3 -Between {
            param($i)
            foreach ($key in @($openPackages.Keys)) { $openPackages[$key].DueAt = (Get-Date).AddSeconds(-1) }
        }
        $r.Calls | Should -Contain '1|app-inventory|Alpha-*' -Not
        $r.Reports[0].Outcome | Should -Be 'ok'
        $r.Reports[1].Outcome | Should -Be 'ok'
        $r.Reports[2].Outcome | Should -Be 'warning'
        $r.Reports[2].Detail | Should -Be 'package_source_unreadable target=alpha'
        @($r.Logs | Where-Object { $_.Level -eq 'WARN' -and $_.Message -like 'Paketordner nicht vollstaendig lesbar (Grund: locked)*' }).Count | Should -Be 3
        $r.Reports[0].Category | Should -BeNullOrEmpty -Because 'kein mecm_unavailable, keine Verbindungspause'
        $r.Reports[0].Summary.scan | Should -Be 'full'
        $r.Reports[1].Summary.scan | Should -Be 'retry' -Because 'nur der faellige Ordner wird erneut gelesen (SY3-a)'
    }

    It 'doppelte Quellordner (F-8) werden beide nicht bearbeitet' {
        $box = New-VmBox -Packages @(
            (New-VmPackage -Folder 'agent-a' -Product 'Agent' -Version '1.0'),
            (New-VmPackage -Folder 'agent-b' -Product 'agent' -Version '1.0'),
            (New-VmPackage -Folder 'beta' -Product 'Beta' -Version '1.0')
        )
        $r = Invoke-VmCycles -Box $box
        @($r.Calls | Where-Object { $_ -match 'Agent-' -or $_ -match 'agent-' }).Count | Should -Be 0
        $r.Calls | Should -Contain '1|app-new|Beta-1.0'
        # Beta-1.0 ist neu und noch in Verteilung; deren Ursache folgt den Duplikaten.
        $r.Reports[0].Detail | Should -Match '^package_source_duplicate target=agent-a; package_source_duplicate target=agent-b(; |$)'
        $r.Reports[0].Detail | Should -Not -Match '(?i)target=agent-1'
    }

    It 'zwei gleichnamige Device-Collections (F-15) sind Drift, ohne Verschub und ohne Deployment' {
        $box = New-VmBox -Packages @(New-VmPackage -Folder 'agent' -Product 'Agent' -Version '1.0' -Own $true) -Apps @{ 'Agent-1.0' = '' }
        $box.Requests['Agent-1.0'].Manifest = $box.FolderStamps['agent']
        $box.Collections.Add('Agent-1.0'); $box.Collections.Add('Agent-1.0')
        $r = Invoke-VmCycles -Box $box
        @($r.Calls | Where-Object { $_ -match '\|(deployment-new|move|collection-new)' }).Count | Should -Be 0
        $r.Reports[0].Detail | Should -Be 'package_definition_drift target=Agent-1.0 collection=Agent-1.0'
    }

    It 'ein leerer Ordner (F-7) ist kein offener Punkt' {
        $box = New-VmBox -Packages @(New-VmPackage -Folder 'leer' -Product 'Leer' -Version '1.0')
        $box.FolderStamps['leer'] = 'empty'
        $r = Invoke-VmCycles -Box $box
        $r.Reports[0].Outcome | Should -Be 'ok'
        $r.Reports[0].Detail | Should -BeNullOrEmpty
        @($r.Calls | Where-Object { $_ -match 'Leer' }).Count | Should -Be 0
    }

    It 'ein altes Portal (400 auf die neuen Summary-Schluessel) bricht den Scan nicht ab (Portal zuerst)' {
        $box = New-VmBox -Packages @(New-VmPackage -Folder 'agent' -Product 'Agent' -Version '1.1' -Own $true) -Apps @{ 'Agent-1.0' = ('A' * 64) }
        $box | Add-Member -NotePropertyName OldPortal -NotePropertyValue $true
        $r = Invoke-VmCycles -Box $box -Iterations 2
        $r.Calls | Should -Contain '1|app-new|Agent-1.1' -Because 'der abgelehnte Startbericht haelt den Scan nicht auf'
        $r.Calls | Should -Contain '1|distribute|Agent-1.1'
        @($r.Calls | Where-Object { $_ -like '*|report-rejected|*' }).Count | Should -Be 4 -Because 'je Lauf Start und Abschluss, ohne Wiederholung'
        @($r.Logs | Where-Object { $_.Level -eq 'WARN' -and $_.Message -like 'Run-Report nicht zugestellt:*' }).Count | Should -Be 1 -Because 'gedrosselt, eine Zeile'
        @($r.Logs | Where-Object { $_.Level -eq 'ERROR' }).Count | Should -Be 0
        (@($r.Logs | ForEach-Object { $_.Message }) -join "`n") | Should -Match '(?m)^Scan #1 fertig \(Vollscan\)'
    }

    It 'Send-VsRunReport traegt scan und templates_outdated und schluckt das 400 mit einer Logzeile' {
        $result = Invoke-InFileScope -Path $script:MecmCommon -Body {
            $script:aut1Bodies = New-Object System.Collections.Generic.List[object]
            $script:aut1Logs = New-Object System.Collections.Generic.List[string]
            $script:VsReportLastFailureLog = $null
            function Write-VsLog { param($Level, $Context, $Message) $script:aut1Logs.Add(('{0}|{1}' -f $Level, $Message)) }
            function Invoke-VsApi {
                param($Config, $Path, $Method, $Body, $TimeoutSec)
                $script:aut1Bodies.Add($Body)
                $exception = New-Object System.Exception 'The remote server returned an error: (400) Bad Request.'
                $exception | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = 400 }) -Force
                throw (New-Object System.Management.Automation.ErrorRecord $exception, 'HttpError', 'InvalidOperation', $null)
            }
            Send-VsRunReport -Config ([pscustomobject]@{ ReportToken = 'T' }) -Source 'autoimporter' -RunEvent 'completed' -RunId ('0' * 32) `
                -IntervalSeconds 60 -Outcome 'ok' -DurationMs 25 -Summary @{ folders = 1; unchanged = 0; scan = 'full'; templates_outdated = 2 }
            [pscustomobject]@{ Bodies = $script:aut1Bodies.ToArray(); Logs = $script:aut1Logs.ToArray() }
        }
        @($result.Bodies).Count | Should -Be 1
        $result.Bodies[0]['summary']['scan'] | Should -Be 'full'
        $result.Bodies[0]['summary']['templates_outdated'] | Should -Be 2
        @($result.Logs | Where-Object { $_ -like 'WARN|Run-Report nicht zugestellt:*' }).Count | Should -Be 1
    }

    It 'jeder Scan schreibt eine Abschlusszeile mit Zaehlern (F-9)' {
        $box = New-VmBox -Packages @(New-VmPackage -Folder 'agent' -Product 'Agent' -Version '1.0') -Apps @{ 'Agent-1.0' = '' }
        $box.Requests['Agent-1.0'].Manifest = $box.FolderStamps['agent']
        $r = Invoke-VmCycles -Box $box
        (@($r.Logs | ForEach-Object { $_.Message }) -join "`n") | Should -Match '(?m)^Scan #1 fertig \(Vollscan\): 1 Paket\(e\) bearbeitet, 0 neu, 0 alte Versionen entfernt, 0 offene Punkte, 0 aeltere Vorlage; \d+ Datei\(en\) im Stamp'
    }
}
