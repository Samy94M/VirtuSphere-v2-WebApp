# Pester-Suite fuer den Autoimporter und den MECM-Installer.
#
# Beide melden Zustaende, die niemand nachpruefen kann: der Autoimporter laeuft
# als SYSTEM in einer Endlosschleife auf dem MECM-Server, der Installer laeuft
# einmal und hinterlaesst vier geplante Aufgaben. Was hier gepinnt wird, ist
# nicht "der Code tut X", sondern "ein Lauf, der etwas nicht geschafft hat, sagt
# das auch" - der Stamp, die Ursachenliste und die Trigger-Definition sind die
# drei Stellen, an denen ein Fehlschlag bisher als gelungener Lauf endete.
#
# Statisch ueber den AST sowie mit extrahierten Controllerbloecken und lokalen
# Fixtures, weil kein MECM-Server im Test steht: die echten Provider-, Registry-
# und MECM-Grenzen bleiben ersetzt, die produktive Verzweigung wird ausgefuehrt.

BeforeAll {
    . (Join-Path $PSScriptRoot 'VirtuSphere.SourceBlock.ps1')
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:PsRoot = Join-Path $script:RepoRoot 'Powershell-MECM'
    $script:MecmDir = Join-Path $script:PsRoot 'mecm'
    $script:MecmCommon = Join-Path $script:MecmDir 'VirtuSphere-Common.ps1'
    $script:Importer = Join-Path $script:MecmDir 'mecm_autoimporter.ps1'
    $script:Installer = Join-Path $script:PsRoot 'install-VirtuSphere-MECM.ps1'

    function Invoke-InFileScope {
        param([string]$Path, [scriptblock]$Body, [object[]]$Arguments = @())
        & {
            param($p, $b, $a)
            . $p
            & $b @a
        } $Path $Body $Arguments
    }

    function Get-Ast {
        param([string]$Path)
        $tokens = $null; $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    }

    # Die if-Anweisung, deren Bedingung den gesuchten Text traegt. Ueber den AST
    # statt per Regex, weil die Frage "liegt diese Zuweisung im then- oder im
    # else-Zweig" genau die Frage des Defekts ist und Textsuche sie nicht stellt.
    function Get-IfByCondition {
        param([string]$Path, [string]$ConditionText)
        (Get-Ast -Path $Path).FindAll({ param($n)
            $n -is [System.Management.Automation.Language.IfStatementAst] -and
            $n.Clauses[0].Item1.Extent.Text -like ('*' + $ConditionText + '*')
        }, $true) | Select-Object -First 1
    }

    # Alle Vorkommen von '$<Name>++' als AST-Knoten, samt dem Statement-Block,
    # in dem sie stehen.
    function Get-IncrementBlocks {
        param([string]$Path, [string]$VariableName)
        $ast = Get-Ast -Path $Path
        $ast.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.UnaryExpressionAst] -and
            $n.TokenKind -eq [System.Management.Automation.Language.TokenKind]::PostfixPlusPlus -and
            $n.Child -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $n.Child.VariablePath.UserPath -eq $VariableName
        }, $true) | ForEach-Object {
            $parent = $_.Parent
            while ($null -ne $parent -and -not ($parent -is [System.Management.Automation.Language.StatementBlockAst])) {
                $parent = $parent.Parent
            }
            [pscustomobject]@{ Line = $_.Extent.StartLineNumber; Block = $parent }
        }
    }

    # Fuehrt den originalen Content-Controllerblock (AV2) fuer genau einen Scan
    # aus. Die Schleifenhuelle macht seine `continue`-Grenzen ausfuehrbar,
    # waehrend Provider, Registry und MECM-Aufrufe als kleine In-Memory-Fixture
    # dienen. Der Block wird dot-gesourct, damit $scanWarnings lesbar bleibt.
    $controllerSource = Get-Content -LiteralPath $script:Importer -Raw
    $controllerStart = $controllerSource.IndexOf('$packageManifest = Get-VsFilesManifestStamp -Path $pkgFolder')
    $controllerEnd = if ($controllerStart -ge 0) {
        $controllerSource.IndexOf('# --- Collection + Deployments idempotent nachziehen', $controllerStart)
    } else { -1 }
    if ($controllerStart -lt 0 -or $controllerEnd -le $controllerStart) {
        throw 'Content-Controllerblock konnte nicht aus dem Autoimporter extrahiert werden.'
    }
    $script:ContentControllerBlock = New-VsSourceBlock -Path $script:Importer -Source $controllerSource -Start $controllerStart -End $controllerEnd -Prefix 'do {' -Suffix "`n`$Fixture.ReconciliationReached = `$true`n} while (`$false)"

    # Eine vollstaendige Iteration der produktiven Endlosschleife. Nur die
    # aeussere while-Huelle wird entfernt; Paket-Inventar, Contentarbeit,
    # Ergebnisbildung und finally-Abschluss bleiben der originale Quelltext.
    $mainLoop = @((Get-Ast -Path $script:Importer).FindAll({ param($node)
        $node -is [System.Management.Automation.Language.WhileStatementAst] -and
        $node.Condition.Extent.Text -eq '$true' -and $node.Extent.StartLineNumber -gt 70
    }, $true))
    if ($mainLoop.Count -ne 1) { throw 'Autoimporter-Hauptschleife konnte nicht eindeutig extrahiert werden.' }
    $script:AutoimporterCycleBlock = New-VsSourceBlock -Path $script:Importer -Extent $mainLoop[0].Body.Statements

    # Gespeicherter Auftrag (Schema 3 oder aus ContentTracking uebernommen), mit
    # synthetischen Werten.
    function New-RequestRecord {
        param(
            [string]$State = 'requested', [string]$Origin = 'current', [string]$Manifest = ('A' * 64),
            [string]$RequestKind = 'update', [string]$ModelName = 'ScopeId_A/Application_A',
            [string]$PackageId = 'XYZ00001', [string]$BaselineContentId = 'ContentA'
        )
        return [pscustomobject]@{
            State = $State; Origin = $Origin; Manifest = $Manifest; RequestKind = $RequestKind
            ApplicationModelName = $ModelName; ApplicationPackageId = $PackageId; BaselineContentId = $BaselineContentId
        }
    }

    # Synthetischer MECM-Zustand eines Pakets. Ownership: marker (Beschreibung),
    # folder (ObjectPath im VirtuSphere-Ordner) oder none (fremd).
    function New-ContentFixture {
        param(
            $RequestRecord = $null,
            [string]$Manifest = ('A' * 64),
            [string]$ModelName = 'ScopeId_A/Application_A',
            [string]$PackageId = 'XYZ00001',
            [string]$ContentId = 'ContentA',
            [ValidateSet('not_started', 'succeeded', 'failed', 'in_progress', 'unknown')][string]$DistributionState = 'succeeded',
            [int]$TargetCount = 8,
            [ValidateSet('marker', 'folder', 'none')][string]$Ownership = 'marker',
            [AllowEmptyString()][string]$DpGroupName = 'DP-Fixture',
            [ValidateSet('has_members', 'empty', 'unknown')][string]$DpGroupState = 'has_members',
            [ValidateSet('none', 'initial', 'update', 'confirm')][string]$RequestFailure = 'none',
            [switch]$IdentityUnreadable
        )
        return [pscustomobject]@{
            RequestRecord = $RequestRecord; Manifest = $Manifest; ModelName = $ModelName; PackageId = $PackageId
            ContentId = $ContentId; DistributionState = $DistributionState; TargetCount = $TargetCount
            Ownership = $Ownership; DpGroupName = $DpGroupName; DpGroupState = $DpGroupState
            RequestFailure = $RequestFailure; IdentityUnreadable = [bool]$IdentityUnreadable
            Initial = 0; Update = 0; ReconciliationReached = $false; ScanWarnings = 0
            Causes = @(); HintCauses = @(); Hints = $null
            Logs = (New-Object System.Collections.Generic.List[object])
        }
    }

    function Invoke-ContentControllerScan {
        param([Parameter(Mandatory)]$Fixture)
        . $script:MecmCommon

        function Get-VsFilesManifestStamp {
            param($Path, [switch]$LegacyOrder)
            if ($LegacyOrder -and $Fixture.PSObject.Properties['LegacyManifest']) { return $Fixture.LegacyManifest }
            return $Fixture.Manifest
        }
        function Get-VsPackageContentRequest {
            param($ApplicationName)
            if ($null -eq $Fixture.RequestRecord) { return (New-VsContentRequestRecord -State none -Origin absent) }
            return $Fixture.RequestRecord
        }
        function Set-VsPackageContentRequest {
            param($ApplicationName, $State, $Manifest, $RequestKind, $ApplicationModelName, $ApplicationPackageId, $BaselineContentId)
            $Fixture.RequestRecord = New-VsContentRequestRecord -State $State -Origin current -Manifest $Manifest `
                -RequestKind $RequestKind -ApplicationModelName $ApplicationModelName `
                -ApplicationPackageId $ApplicationPackageId -BaselineContentId $BaselineContentId
        }
        function Confirm-VsPackageContentRequest {
            param($ApplicationName)
            if ($Fixture.RequestFailure -eq 'confirm') { throw 'simulierter Registryfehler nach angenommenem Aufruf' }
            $Fixture.RequestRecord.State = 'requested'
        }
        function Get-VsContentDistributionSnapshot {
            param($ApplicationName, $Application)
            return [pscustomobject]@{ State = $Fixture.DistributionState; SourceVersion = 1; TargetCount = $Fixture.TargetCount }
        }
        function Get-VsDistributionPointGroupState { param($GroupName) return $Fixture.DpGroupState }
        function Update-CMDistributionPoint {
            param($ApplicationName, $DeploymentTypeName, $ErrorAction)
            $Fixture.Update++
            if ($Fixture.RequestFailure -eq 'update') { throw 'simulierter Updatefehler' }
        }
        function Start-CMContentDistribution {
            param($ApplicationName, $DistributionPointGroupName, $ErrorAction)
            $Fixture.Initial++
            if ($Fixture.RequestFailure -eq 'initial') { throw 'simulierter Erstverteilungsfehler' }
        }
        function Write-VsLog { param($Level, $Context, $Message) [void]$Fixture.Logs.Add([pscustomobject]@{ Level = $Level; Message = $Message }) }

        $pkgFolder = 'fixture-package'
        # Dateistand des Laufs (AUT1, F-10): der Block traegt den Paketstamp ein.
        $dir = [pscustomobject]@{ Name = 'fixture-package' }
        $treeState = [pscustomobject]@{
            Folders = (New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal))
            Unreadable = (New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal))
            TemplateParts = (New-Object System.Collections.Generic.List[string])
        }
        $fullName = 'Agent-1'
        $deploymentTypeName = 'Agent-1 Deployment'
        $appFolderName = $script:VsApplicationsFolderName
        $dpGroupName = $Fixture.DpGroupName
        $scanWarnings = 0
        $causes = New-VsRunCauseList
        $hintCauses = New-VsRunCauseList
        $distributionHints = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
        $app = [pscustomobject]@{
            LocalizedDisplayName = $fullName; ModelName = $Fixture.ModelName; PackageID = $Fixture.PackageId
            LocalizedDescription = $(if ($Fixture.Ownership -eq 'marker') { $script:VsManagedPackageApplicationMarker } else { 'Von Hand angelegt' })
            ObjectPath = $(if ($Fixture.Ownership -eq 'folder') { '/' + $script:VsApplicationsFolderName } else { '/' })
        }
        if ($Fixture.IdentityUnreadable) { $app.PSObject.Properties.Remove('ModelName') }
        $deploymentTypes = @([pscustomobject]@{
            LocalizedDisplayName = $deploymentTypeName; AppModelName = $Fixture.ModelName
            ModelName = 'ScopeId_A/DeploymentType_A'; CI_UniqueID = ('ScopeId_A/DeploymentType_A/{0}' -f $Fixture.ContentId)
            ContentId = $Fixture.ContentId
        })

        $Fixture.ReconciliationReached = $false
        . $script:ContentControllerBlock
        $Fixture.ScanWarnings = $scanWarnings
        $Fixture.Causes = @($causes)
        $Fixture.HintCauses = @($hintCauses)
        $Fixture.Hints = $distributionHints
        return $Fixture
    }

    function Invoke-AutoimporterCycleFixture {
        param([Parameter(Mandatory)][ValidateSet('collection', 'application')][string]$CleanupFailureSource)
        . $script:MecmCommon

        $reports = New-Object System.Collections.Generic.List[object]
        $logs = New-Object System.Collections.Generic.List[object]
        $contentReads = [pscustomobject]@{ Agent = 0; Beta = 0 }
        $cleanupErrorActions = New-Object System.Collections.Generic.List[string]

        function Initialize-VsCmSite { param($Config) return 'ABC' }
        function Get-VsProviderMachine { param($Config, $ProviderMachine) return 'provider.fixture' }
        function Get-CMFolder { param($FolderPath, $ErrorAction) return [pscustomobject]@{ Name = $FolderPath } }
        function Get-VsFilesManifestStamp {
            param($Path, $TemplatePath, [switch]$LegacyOrder)
            if ($Path -match 'agent') { return ('A' * 64) }
            return ('B' * 64)
        }
        # Dateistand je Paketordner (AUT1): fest, damit der Lauf ein Vollscan ist.
        function Get-VsImporterTreeState {
            param($Path, $TemplatePath)
            return [pscustomobject]@{
                Folders = (New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal))
                Unreadable = (New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal))
                TemplateParts = (New-Object System.Collections.Generic.List[string])
            }
        }
        function Get-VsImporterTreeStamp { param($TreeState) return 'fixture-scan-stamp' }
        function Test-Path { param($Path, $LiteralPath, $PathType) return $true }
        function Get-ChildItem {
            param($Path, $LiteralPath, [switch]$Directory, [switch]$Force)
            return @(
                [pscustomobject]@{ Name = 'broken'; FullName = (Join-Path $basePath 'broken') },
                [pscustomobject]@{ Name = 'agent'; FullName = (Join-Path $basePath 'agent') },
                [pscustomobject]@{ Name = 'beta'; FullName = (Join-Path $basePath 'beta') }
            )
        }
        function Read-VsPackageConfig {
            param($Folder)
            if ($Folder -match 'broken') { return $null }
            $product = if ($Folder -match 'agent') { 'Agent' } else { 'Beta' }
            return [pscustomobject]@{
                ProjectName = $product; version = '1'; FolderName = $product.ToLowerInvariant()
                removeOldVersion = 'true'; generateOwnDeviceColletion = 'false'; DeployTo = ''
            }
        }
        function Get-CMDeviceCollection {
            param($Name, $ErrorAction)
            if ($Name -eq 'Agent-*') {
                [void]$cleanupErrorActions.Add([string]$ErrorAction)
                if ($CleanupFailureSource -eq 'collection') { throw 'collection inventory denied' }
                return [pscustomobject]@{ Name = 'Agent-0.9' }
            }
            if ($Name -like '*-*') { [void]$cleanupErrorActions.Add([string]$ErrorAction) }
            return @()
        }
        function Get-CMApplication {
            param($Name, [switch]$Fast, $ErrorAction)
            if ($Name.EndsWith('-*', [StringComparison]::Ordinal)) {
                [void]$cleanupErrorActions.Add([string]$ErrorAction)
                if ($Name -eq 'Agent-*' -and $CleanupFailureSource -eq 'application') { throw 'application inventory denied' }
                if ($Name -eq 'Agent-*') { return [pscustomobject]@{ LocalizedDisplayName = 'Agent-0.9' } }
                return @()
            }
            $product = $Name.Substring(0, $Name.LastIndexOf('-'))
            $contentReads.$product = [int]$contentReads.$product + 1
            return [pscustomobject]@{
                LocalizedDisplayName = $Name; ModelName = ("ScopeId_A/Application_{0}" -f $product)
                PackageID = if ($product -eq 'Agent') { 'ABC00001' } else { 'ABC00002' }
            }
        }
        function Get-CMDeploymentType {
            param($ApplicationName, $ErrorAction)
            $product = $ApplicationName.Substring(0, $ApplicationName.LastIndexOf('-'))
            $appModel = "ScopeId_A/Application_$product"
            return [pscustomobject]@{
                LocalizedDisplayName = "$ApplicationName Deployment"; AppModelName = $appModel
                ModelName = "ScopeId_A/DeploymentType_$product"
                CI_UniqueID = "ScopeId_A/DeploymentType_$product/Content1"; ContentId = 'Content1'
            }
        }
        function Get-VsPackageContentRequest {
            param($ApplicationName)
            $product = $ApplicationName.Substring(0, $ApplicationName.LastIndexOf('-'))
            return [pscustomobject]@{
                State = 'requested'; Origin = 'current'; Manifest = $(if ($product -eq 'Agent') { 'A' * 64 } else { 'B' * 64 })
                RequestKind = 'update'; ApplicationModelName = "ScopeId_A/Application_$product"
                ApplicationPackageId = $(if ($product -eq 'Agent') { 'ABC00001' } else { 'ABC00002' })
                BaselineContentId = 'Content1'
            }
        }
        function Get-VsContentDistributionSnapshot {
            param($ApplicationName, $Application)
            $product = $ApplicationName.Substring(0, $ApplicationName.LastIndexOf('-'))
            $contentReads.$product = [int]$contentReads.$product + 1
            return [pscustomobject]@{ State = 'succeeded'; SourceVersion = 1; TargetCount = 1 }
        }
        function Test-VsPackageTemplateSetCurrent { param($TemplateRoot, $PackageRoot) return $true }
        function Sync-VsPackageTemplateSet { param($TemplateRoot, $PackageRoot) }
        function New-VsRunId { return 'fixture-run-id' }
        function Get-VsRunDurationMilliseconds { param($StartedAt) return 25 }
        function Send-VsRunReport {
            param($Config, $Source, $RunEvent, $RunId, $IntervalSeconds, $Outcome, $ErrorCategory, $DurationMs, $Detail, $Summary, $ScriptVersion)
            [void]$reports.Add([pscustomobject]@{
                Event = $RunEvent; Outcome = $Outcome; Category = $ErrorCategory; Detail = $Detail; Summary = $Summary
            })
        }
        function Write-VsLog {
            param($Level, $Context, $Message)
            [void]$logs.Add([pscustomobject]@{ Level = $Level; Context = $Context; Message = $Message })
        }
        function Write-Host { param($Object, $ForegroundColor) }
        function Start-Sleep { param($Seconds) }

        # A root Join-Path accepts on every engine: pwsh on Linux has no C: drive.
        # Nothing below touches it; Test-Path and Get-ChildItem are stubbed.
        $fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) 'fixture'
        $config = [pscustomobject]@{ PackagesRoot = $fixtureRoot; PackagesShare = '\\fixture\packages' }
        $basePath = Join-Path $fixtureRoot 'files'
        $templatePath = Join-Path $fixtureRoot 'Package_Vorlage'
        $networkPath = $config.PackagesShare
        $appFolderName = $script:VsApplicationsFolderName
        $dpGroupName = 'DP-Fixture'
        $intervalSeconds = 300
        $SCRIPT_VERSION = 'autoimporter/fixture'
        $siteCode = $null
        $providerMachine = $null
        $lastFilesStamp = ''
        $loop = 0
        # Prozessweiter Zustand wie im Skriptkopf (AV2, AR1, AUT1).
        $outdatedTemplateFolders = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $lastQuietLogAt = [datetime]::MinValue
        $rememberedDistributionHints = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
        $lastHintRefresh = Get-Date
        $openPackages = New-VsImporterOpenPackageSet

        & $script:AutoimporterCycleBlock
        return [pscustomobject]@{
            Reports = $reports.ToArray(); Logs = $logs.ToArray(); ContentReads = $contentReads
            CleanupErrorActions = $cleanupErrorActions.ToArray()
        }
    }
}

Describe 'M03-F02: optionale Altobjektinventare isolieren ihren Lesefehler' {
    It 'meldet einen <source>-Lesefehler lokal, verarbeitet beide Pakete und schliesst den Lauf genau einmal ab' -ForEach @(
        @{ source = 'collection' },
        @{ source = 'application' }
    ) {
        $result = Invoke-AutoimporterCycleFixture -CleanupFailureSource $source
        @($result.Reports | Where-Object Event -eq 'started').Count | Should -Be 1
        $completed = @($result.Reports | Where-Object Event -eq 'completed')
        $completed.Count | Should -Be 1
        $completed[0].Outcome | Should -Be 'warning'
        $completed[0].Category | Should -Be 'partial_failure'
        $completed[0].Summary.folders | Should -Be 2
        $completed[0].Summary.open_points | Should -Be 2
        $completed[0].Detail | Should -Match 'package_config_invalid target=broken' -Because 'ein frueherer Befund darf durch den lokalen Lesefehler nicht verloren gehen'
        $completed[0].Detail | Should -Match 'package_cleanup_failed target=Agent'
        $completed[0].Detail | Should -Not -Match 'Agent-0\.9' -Because 'Teilbestand aus nur einer Quelle ist keine Cleanupentscheidung'
        $result.ContentReads.Agent | Should -BeGreaterThan 0 -Because 'Contentarbeit des betroffenen Pakets laeuft weiter'
        $result.ContentReads.Beta | Should -BeGreaterThan 0 -Because 'das unabhaengige Folgepaket wird weiter bearbeitet'
        $result.CleanupErrorActions | Should -Not -Contain 'SilentlyContinue'
        $result.CleanupErrorActions | Should -Contain 'Stop'
        @($result.Logs | Where-Object Message -match 'Automatische Altversionsbereinigung konnte nicht sicher geplant/revalidiert werden').Count | Should -Be 1
    }

    It 'haelt beide optionalen Abfragen auf ErrorAction Stop und unter lokaler Fehlerbehandlung' {
        $text = Get-Content -LiteralPath $script:Importer -Raw
        $text | Should -Match 'Get-CMDeviceCollection -Name \("\{0\}-\*" -f \$appName\) -ErrorAction Stop'
        $text | Should -Match 'Get-CMApplication -Name \("\{0\}-\*" -f \$appName\) -ErrorAction Stop'
        $text | Should -Not -Match 'Get-CMApplication -Name \("\{0\}-\*" -f \$appName\) -Fast' -Because 'die Referenzzaehler der Altanwendungen sind Lazy Properties und muessen vollstaendig gelesen werden'
        $text | Should -Not -Match 'Get-CM(?:DeviceCollection|Application) -Name \("\{0\}-\*" -f \$appName\).*ErrorAction SilentlyContinue'
    }
}

Describe 'Autoimporter AV2: Generation und Vertrag' {
    It 'meldet die Generation mit Versionsmodell und Quellfehlern je Paket (AUT1, nach AR1)' {
        (Get-Content -LiteralPath $script:Importer -Raw) | Should -Match "\`$SCRIPT_VERSION\s*=\s*'autoimporter/2\.5'"
    }

    It 'verlangt denselben MECM-Serververtrag wie Common und der Installer prueft Staging und Livebestand' {
        $importerText = Get-Content -LiteralPath $script:Importer -Raw
        $commonText = Get-Content -LiteralPath $script:MecmCommon -Raw
        $installerText = Get-Content -LiteralPath $script:Installer -Raw

        # 5 seit AUT1: der Autoimporter braucht Dateistand je Paketordner,
        # Versionsmodell, Duplikat- und leise Ursachen aus Common (4 seit AR1).
        $commonText | Should -Match '\$script:VsMecmServerContractVersion\s*=\s*5'
        $importerText | Should -Match '\$script:VsRequiredMecmServerContractVersion\s*=\s*5'
        $importerText | Should -Match 'Get-Variable -Name VsMecmServerContractVersion -Scope Script'
        $importerText | Should -Match 'MECM-Serverpaket inkompatibel'
        $importerText | Should -Match 'install-VirtuSphere-MECM\.ps1 -Upgrade'
        foreach ($needle in @(
            'stagedMecmServerVersion', 'stagedAutoimporterRequiredVersion',
            'installedMecmServerVersion', 'installedAutoimporterRequiredVersion'
        )) {
            $installerText | Should -Match ([regex]::Escape($needle))
        }
    }

    It 'kennt keinen DP-Kopiernachweis mehr' {
        $importerText = Get-Content -LiteralPath $script:Importer -Raw
        $commonText = Get-Content -LiteralPath $script:MecmCommon -Raw
        foreach ($gone in @('Get-VsDistributionCopySnapshot', 'Test-VsDistributionCopyEvidence', 'Test-VsDistributionCopyBaselineReady',
            'Test-VsDistributionCopyAdvanced', 'ConvertTo-VsDistributionBaselineJson', 'SMS_PackageStatusDistPointsSummarizer',
            'DistributionEvidenceSafe')) {
            $importerText | Should -Not -Match ([regex]::Escape($gone))
            $commonText | Should -Not -Match ([regex]::Escape($gone))
        }
    }
}

Describe 'Autoimporter AV2: gemessene Prod-Lagen als Regression (synthetische Werte)' {
    It 'L1: ein ersetzter DP sperrt nichts, wenn das Manifest unveraendert ist' {
        # Der alte Stand nannte einen DP, den die Site nicht mehr kennt. Nur
        # Manifest und Identitaet wurden uebernommen; MECM meldet failed.
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord -Origin migrated) -DistributionState failed
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null

        $fixture.Update | Should -Be 0 -Because 'derselbe Inhalt wird nicht noch einmal angefordert'
        $fixture.Initial | Should -Be 0
        $fixture.ReconciliationReached | Should -BeTrue
        $fixture.ScanWarnings | Should -Be 0
        $fixture.Causes.Count | Should -Be 0
        $fixture.HintCauses | Should -Be @('package_content_failed target=Agent-1')
    }

    It 'L1b (AV-R01): neuer Inhalt nach DP-Ersatz unter derselben version friert das Paket ein, ohne Auftrag' {
        # Bis autoimporter/2.4 forderte ein neues Manifest genau einen
        # Updateauftrag an (Nutzerentscheid 09.11.2026). Seit dem Nutzerentscheid
        # vom 28.11.2026 (AV-R01) bezeichnet eine version genau einen Inhalt.
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord -Origin migrated -Manifest ('B' * 64)) -DistributionState failed
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null

        $fixture.Update | Should -Be 0
        $fixture.Initial | Should -Be 0
        $fixture.RequestRecord.Manifest | Should -Be ('B' * 64) -Because 'der angenommene Stand bleibt gespeichert'
        $fixture.ReconciliationReached | Should -BeFalse -Because 'kein MECM-Write fuer dieses Paket'
        $fixture.ScanWarnings | Should -Be 1
        $fixture.Causes | Should -Be @('package_version_not_raised target=Agent-1')

        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Update | Should -Be 0 -Because 'auch der naechste Lauf verteilt nicht neu'
    }

    It 'L2: eine neu angelegte VirtuSphere-Application (<Ownership>) wird ohne Auftrag uebernommen' -ForEach @(
        @{ Ownership = 'marker' },
        @{ Ownership = 'folder' }
    ) {
        $old = New-RequestRecord -Origin migrated -ModelName 'ScopeId_A/Application_Old' -PackageId 'XYZ00009'
        $fixture = New-ContentFixture -RequestRecord $old -Ownership $Ownership -DistributionState succeeded
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null

        $fixture.Update | Should -Be 0
        $fixture.Initial | Should -Be 0
        $fixture.RequestRecord.ApplicationModelName | Should -Be 'ScopeId_A/Application_A'
        $fixture.RequestRecord.ApplicationPackageId | Should -Be 'XYZ00001'
        $fixture.RequestRecord.State | Should -Be 'requested'
        $fixture.ReconciliationReached | Should -BeTrue
        $fixture.ScanWarnings | Should -Be 0
    }

    It 'L2: eine neu angelegte, noch nie verteilte VirtuSphere-Application bekommt genau eine Erstverteilung' {
        $old = New-RequestRecord -Origin migrated -ModelName 'ScopeId_A/Application_Old' -PackageId 'XYZ00009'
        $fixture = New-ContentFixture -RequestRecord $old -DistributionState not_started
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null

        $fixture.Initial | Should -Be 1
        $fixture.Update | Should -Be 0
        $fixture.ReconciliationReached | Should -BeTrue
        $fixture.ScanWarnings | Should -Be 0
    }

    It 'L2: eine namensgleiche fremde Application wird nicht uebernommen' {
        $old = New-RequestRecord -Origin migrated -ModelName 'ScopeId_A/Application_Old' -PackageId 'XYZ00009'
        $fixture = New-ContentFixture -RequestRecord $old -Ownership none
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null

        $fixture.Update | Should -Be 0
        $fixture.Initial | Should -Be 0
        $fixture.ReconciliationReached | Should -BeFalse -Because 'kein Deployment auf ein fremdes Objekt'
        $fixture.ScanWarnings | Should -Be 1
        $fixture.Causes | Should -Be @('package_definition_drift target=Agent-1')
        $fixture.RequestRecord.ApplicationModelName | Should -Be 'ScopeId_A/Application_Old'
    }

    It 'L3: offline DPs (<State>) sind ein Hinweis, kein offener Punkt' -ForEach @(
        @{ State = 'failed'; Hint = 'package_content_failed' },
        @{ State = 'in_progress'; Hint = 'package_content_in_progress' }
    ) {
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord) -DistributionState $State
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null

        $fixture.ReconciliationReached | Should -BeTrue
        $fixture.ScanWarnings | Should -Be 0
        $fixture.Update | Should -Be 0
        $fixture.HintCauses | Should -Be @("$Hint target=Agent-1")
        $fixture.Hints['Agent-1'] | Should -Be $Hint
    }

    It 'ein vollstaendig verteiltes Paket meldet weder offenen Punkt noch Hinweis' {
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord) -DistributionState succeeded
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.ScanWarnings | Should -Be 0
        $fixture.HintCauses.Count | Should -Be 0
        $fixture.Hints.Count | Should -Be 0
    }
}

Describe 'Autoimporter AV2: hoechstens ein angenommener Auftrag je Manifest' {
    It 'fordert ein neues Paket einmal an die DP-Gruppe an und wiederholt eine angenommene Erstverteilung nicht' {
        $fixture = New-ContentFixture -DistributionState not_started
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Initial | Should -Be 1
        $fixture.RequestRecord.State | Should -Be 'requested'
        $fixture.RequestRecord.RequestKind | Should -Be 'initial'
        $fixture.ReconciliationReached | Should -BeTrue
        $fixture.ScanWarnings | Should -Be 0

        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Initial | Should -Be 1 -Because 'MECM hat den Auftrag angenommen, auch wenn noch kein Ziel sichtbar ist'
    }

    It 'stellt unter derselben version nie einen Updateauftrag, auch nicht nach einem frueheren (AV-R01)' {
        # Ersetzt "wiederholt einen abgelehnten Updateaufruf": den Updateaufruf
        # gibt es seit AV-R01 nicht mehr.
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord -Manifest ('B' * 64))
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Update | Should -Be 0
        $fixture.Causes | Should -Be @('package_version_not_raised target=Agent-1')
        $fixture.RequestRecord.State | Should -Be 'requested'
        $fixture.RequestRecord.Manifest | Should -Be ('B' * 64)
    }

    It 'hebt ein Manifest der alten Sortierung ohne Neuverteilung und ohne Warnung (F-19, N1)' {
        # Der Paketstamp sortiert seit AUT1 ordinal. Ein unter autoimporter/2.4
        # gespeichertes Manifest weicht dann ab, obwohl der Inhalt gleich ist:
        # das darf weder neu verteilen noch "Dateien geaendert" melden.
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord -Manifest ('B' * 64))
        $fixture | Add-Member -NotePropertyName LegacyManifest -NotePropertyValue ('B' * 64)
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Update + $fixture.Initial | Should -Be 0
        $fixture.ScanWarnings | Should -Be 0
        $fixture.Causes.Count | Should -Be 0
        $fixture.RequestRecord.State | Should -Be 'requested'
        $fixture.RequestRecord.Manifest | Should -Be ('A' * 64) -Because 'der neue Wert ersetzt den alten'
        $fixture.ReconciliationReached | Should -BeTrue
        @($fixture.Logs | Where-Object { $_.Message -match 'ordinale Sortierung' }).Count | Should -Be 1

        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Causes.Count | Should -Be 0 -Because 'der Folgelauf vergleicht mit dem gehobenen Wert'
    }

    It 'ein anderer Inhalt bleibt auch mit Legacy-Vergleich eingefroren (F-19, N1)' {
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord -Manifest ('B' * 64))
        $fixture | Add-Member -NotePropertyName LegacyManifest -NotePropertyValue ('C' * 64)
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Causes | Should -Be @('package_version_not_raised target=Agent-1')
        $fixture.RequestRecord.Manifest | Should -Be ('B' * 64)
    }

    It 'uebernimmt einen unter autoimporter/2.4 gestellten, angenommenen Updateauftrag; ohne Annahme friert er ein' {
        # Ersetzt "uebernimmt einen trotz Fehlermeldung angenommenen Aufruf": ein
        # Intent aus der Zeit vor AV-R01 wird nur noch abgeschlossen, nie neu
        # gestellt.
        $accepted = New-ContentFixture -RequestRecord (New-RequestRecord -State intent -RequestKind update) -ContentId 'ContentB'
        Invoke-ContentControllerScan -Fixture $accepted | Out-Null
        $accepted.Update | Should -Be 0
        $accepted.RequestRecord.State | Should -Be 'requested'
        $accepted.RequestRecord.BaselineContentId | Should -Be 'ContentA'
        $accepted.ScanWarnings | Should -Be 0

        $open = New-ContentFixture -RequestRecord (New-RequestRecord -State intent -RequestKind update)
        Invoke-ContentControllerScan -Fixture $open | Out-Null
        $open.Update | Should -Be 0
        $open.Causes | Should -Be @('package_version_not_raised target=Agent-1')
        $open.RequestRecord.State | Should -Be 'intent'
    }

    It 'abgebrochene Erstverteilung: sichtbares Ziel gilt als angenommen, ohne Ziel genau ein neuer Aufruf (<DistributionState>)' -ForEach @(
        @{ DistributionState = 'in_progress'; Calls = 0 },
        @{ DistributionState = 'failed'; Calls = 0 },
        @{ DistributionState = 'not_started'; Calls = 1 }
    ) {
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord -State intent -RequestKind initial) -DistributionState $DistributionState
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Initial | Should -Be $Calls
        $fixture.Update | Should -Be 0
        $fixture.RequestRecord.State | Should -Be 'requested'
        $fixture.ScanWarnings | Should -Be 0
        $fixture.ReconciliationReached | Should -BeTrue
    }

    It 'Schema-1-Altstand ohne Identitaet: eigene Application ohne Auftrag uebernommen, fremde nie (<Ownership>)' -ForEach @(
        @{ Ownership = 'marker'; Owned = $true },
        @{ Ownership = 'folder'; Owned = $true },
        @{ Ownership = 'none'; Owned = $false }
    ) {
        $legacy = New-RequestRecord -Origin migrated -ModelName '' -PackageId '' -BaselineContentId ''
        $fixture = New-ContentFixture -RequestRecord $legacy -Ownership $Ownership -DistributionState failed
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        ($fixture.Initial + $fixture.Update) | Should -Be 0
        if ($Owned) {
            $fixture.RequestRecord.State | Should -Be 'requested'
            $fixture.RequestRecord.ApplicationModelName | Should -Be 'ScopeId_A/Application_A'
            $fixture.ScanWarnings | Should -Be 0
            $fixture.ReconciliationReached | Should -BeTrue
        } else {
            $fixture.Causes | Should -Be @('package_definition_drift target=Agent-1')
            $fixture.ReconciliationReached | Should -BeFalse
        }
    }

    It 'ein von Hand angestossenes Contentupdate in MECM ist kein offener Punkt' {
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord) -ContentId 'ContentManual'
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Update | Should -Be 0
        $fixture.ScanWarnings | Should -Be 0
        $fixture.ReconciliationReached | Should -BeTrue
    }

    It 'leere oder fehlende DP-Gruppe ist ein offener Punkt ohne Auftrag, aber ohne Deployment-Veto (<Name>)' -ForEach @(
        @{ Name = 'leer'; Group = 'DP-Fixture'; GroupState = 'empty'; Cause = 'package_content_group_empty' },
        @{ Name = 'fehlt'; Group = ''; GroupState = 'unknown'; Cause = 'package_content_request_failed' }
    ) {
        $fixture = New-ContentFixture -DistributionState not_started -DpGroupName $Group -DpGroupState $GroupState
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Initial | Should -Be 0
        $fixture.ScanWarnings | Should -Be 1
        $fixture.Causes | Should -Be @("$Cause target=Agent-1")
        $fixture.ReconciliationReached | Should -BeTrue
    }

    It 'nennt eine leere DP-Gruppe auch nach angenommener Erstverteilung, ohne neuen Aufruf' {
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord -RequestKind initial) -DistributionState not_started -DpGroupState empty
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Initial | Should -Be 0
        $fixture.Causes | Should -Be @('package_content_group_empty target=Agent-1')
        $fixture.ReconciliationReached | Should -BeTrue
    }

    It 'unlesbare eigene Identitaet stellt keinen Auftrag, gleicht Deployments aber weiter ab' {
        $fixture = New-ContentFixture -IdentityUnreadable -DistributionState not_started
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Initial | Should -Be 0
        $fixture.Update | Should -Be 0
        $fixture.Causes | Should -Be @('package_content_unknown target=Agent-1')
        $fixture.ReconciliationReached | Should -BeTrue
    }

    It 'unlesbarer Verteilstand: ohne bisherigen Auftrag kein Raten, mit bisherigem Auftrag und neuem Inhalt eingefroren' {
        $fresh = New-ContentFixture -DistributionState unknown
        Invoke-ContentControllerScan -Fixture $fresh | Out-Null
        $fresh.Initial + $fresh.Update | Should -Be 0
        $fresh.Causes | Should -Be @('package_content_unknown target=Agent-1')
        $fresh.ReconciliationReached | Should -BeTrue

        # Bis autoimporter/2.4 ein Update; seit AV-R01 kein Auftrag.
        $known = New-ContentFixture -RequestRecord (New-RequestRecord -Manifest ('B' * 64)) -DistributionState unknown
        Invoke-ContentControllerScan -Fixture $known | Out-Null
        $known.Update | Should -Be 0
        $known.Causes | Should -Be @('package_version_not_raised target=Agent-1')
    }

    It 'unlesbare Registry stellt keinen Auftrag' {
        $fixture = New-ContentFixture -RequestRecord (New-RequestRecord -State none -Origin unreadable -Manifest '')
        Invoke-ContentControllerScan -Fixture $fixture | Out-Null
        $fixture.Update + $fixture.Initial | Should -Be 0
        $fixture.Causes | Should -Be @('package_content_unknown target=Agent-1')
        $fixture.ReconciliationReached | Should -BeTrue
    }
}

Describe 'Autoimporter AV2: Verteilhinweise im Lauf' {
    BeforeAll {
        function Invoke-HintCycleFixture {
            param([Parameter(Mandatory)]$StateBox, [int]$Iterations = 1, [switch]$SourceMissing)
            . $script:MecmCommon
            $reports = New-Object System.Collections.Generic.List[object]
            function Initialize-VsCmSite { param($Config) return 'XYZ' }
            function Get-VsProviderMachine { param($Config, $ProviderMachine) return 'provider.example.test' }
            function Get-CMFolder { param($FolderPath, $ErrorAction) return [pscustomobject]@{ Name = $FolderPath } }
            function Get-VsFilesManifestStamp { param($Path, $TemplatePath, [switch]$LegacyOrder) return ('A' * 64) }
            function Get-VsImporterTreeState {
                param($Path, $TemplatePath)
                return [pscustomobject]@{
                    Folders = (New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal))
                    Unreadable = (New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal))
                    TemplateParts = (New-Object System.Collections.Generic.List[string])
                }
            }
            function Get-VsImporterTreeStamp { param($TreeState) return 'fixture-scan-stamp' }
            function Test-Path { param($Path, $LiteralPath, $PathType) return (-not $SourceMissing) }
            function Get-ChildItem { param($Path, $LiteralPath, [switch]$Directory, [switch]$Force) return @([pscustomobject]@{ Name = 'agent'; FullName = (Join-Path $basePath 'agent') }) }
            function Read-VsPackageConfig {
                param($Folder)
                return [pscustomobject]@{ ProjectName = 'Agent'; version = '1'; FolderName = 'agent'; removeOldVersion = 'false'; generateOwnDeviceColletion = 'false'; DeployTo = '' }
            }
            function Get-CMApplication {
                param($Name, [switch]$Fast, $ErrorAction)
                return [pscustomobject]@{ LocalizedDisplayName = $Name; ModelName = 'ScopeId_A/Application_Agent'; PackageID = 'XYZ00001'; LocalizedDescription = $script:VsManagedPackageApplicationMarker }
            }
            function Get-CMDeploymentType {
                param($ApplicationName, $ErrorAction)
                return [pscustomobject]@{ LocalizedDisplayName = "$ApplicationName Deployment"; AppModelName = 'ScopeId_A/Application_Agent'; ModelName = 'ScopeId_A/DeploymentType_Agent'; CI_UniqueID = 'ScopeId_A/DeploymentType_Agent/Content1'; ContentId = 'Content1' }
            }
            function Get-VsPackageContentRequest {
                param($ApplicationName)
                return [pscustomobject]@{ State = 'requested'; Origin = 'current'; Manifest = ('A' * 64); RequestKind = 'update'; ApplicationModelName = 'ScopeId_A/Application_Agent'; ApplicationPackageId = 'XYZ00001'; BaselineContentId = 'Content1' }
            }
            function Get-VsContentDistributionSnapshot { param($ApplicationName, $Application) $StateBox.Reads++; return [pscustomobject]@{ State = $StateBox.State; SourceVersion = 1; TargetCount = 8 } }
            function Test-VsPackageTemplateSetCurrent { param($TemplateRoot, $PackageRoot) return $true }
            function New-VsRunId { return 'fixture-run-id' }
            function Get-VsRunDurationMilliseconds { param($StartedAt) return 25 }
            function Send-VsRunReport {
                param($Config, $Source, $RunEvent, $RunId, $IntervalSeconds, $Outcome, $ErrorCategory, $DurationMs, $Detail, $Summary, $ScriptVersion)
                if ($RunEvent -eq 'completed') { [void]$reports.Add([pscustomobject]@{ Outcome = $Outcome; Category = $ErrorCategory; Detail = $Detail; Summary = $Summary }) }
            }
            function Write-VsLog { param($Level, $Context, $Message) }
            function Write-Host { param($Object, $ForegroundColor) }
            function Start-Sleep { param($Seconds) }

            $fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) 'fixture'
            $config = [pscustomobject]@{ PackagesRoot = $fixtureRoot; PackagesShare = '\\fileserver.example.test\packages' }
            $basePath = Join-Path $fixtureRoot 'files'
            $templatePath = Join-Path $fixtureRoot 'Package_Vorlage'
            $networkPath = $config.PackagesShare
            $appFolderName = $script:VsApplicationsFolderName
            $dpGroupName = 'DP-Fixture'
            $intervalSeconds = 300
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

            for ($i = 0; $i -lt $Iterations; $i++) {
                if ($i -gt 0) {
                    $StateBox.State = $StateBox.NextState
                    if ($StateBox.RefreshDue) { $lastHintRefresh = (Get-Date).AddHours(-1) }
                }
                . $script:AutoimporterCycleBlock
            }
            return $reports.ToArray()
        }
    }

    It 'ein Scan mit offline DP meldet ok, merkt den Dateistand und nennt den Hinweis' {
        $box = [pscustomobject]@{ State = 'failed'; NextState = 'failed'; RefreshDue = $false; Reads = 0 }
        $reports = @(Invoke-HintCycleFixture -StateBox $box -Iterations 2)

        $reports.Count | Should -Be 2
        $reports[0].Outcome | Should -Be 'ok'
        $reports[0].Summary.open_points | Should -Be 0
        $reports[0].Detail | Should -Be 'package_content_failed target=Agent-1'
        $reports[1].Summary.unchanged | Should -Be 1 -Because 'ein Verteilhinweis erzwingt keinen Vollscan'
        $reports[1].Outcome | Should -Be 'ok'
        $reports[1].Detail | Should -Be 'package_content_failed target=Agent-1' -Because 'ruhige Laeufe melden den Hinweis weiter'
        $box.Reads | Should -Be 1 -Because 'vor Ablauf der Frist wird der Verteilstand nicht neu gelesen'
    }

    It 'ein ruhiger Lauf nach Ablauf der Frist liest nur den Verteilstand und streicht erledigte Hinweise' {
        $box = [pscustomobject]@{ State = 'in_progress'; NextState = 'succeeded'; RefreshDue = $true; Reads = 0 }
        $reports = @(Invoke-HintCycleFixture -StateBox $box -Iterations 2)

        $reports[0].Detail | Should -Be 'package_content_in_progress target=Agent-1'
        $reports[1].Summary.unchanged | Should -Be 1
        $reports[1].Outcome | Should -Be 'ok'
        $reports[1].Detail | Should -BeNullOrEmpty
        $box.Reads | Should -Be 2
    }

    It 'ein fehlender files-Ordner meldet in jedem Lauf Code und Pfad im Detail (AU1 HS-01)' {
        # Der Zweig schrieb die Ursache nur in die lokale Liste; das Portal bekam
        # die Kategorie ohne Detail und zeigte weder Code noch Pfad.
        $box = [pscustomobject]@{ State = 'succeeded'; NextState = 'succeeded'; RefreshDue = $false; Reads = 0 }
        $reports = @(Invoke-HintCycleFixture -StateBox $box -Iterations 2 -SourceMissing)
        $expectedPath = Join-Path (Join-Path ([IO.Path]::GetTempPath()) 'fixture') 'files'

        $reports.Count | Should -Be 2
        foreach ($report in $reports) {
            $report.Outcome | Should -Be 'warning'
            $report.Category | Should -Be 'source_missing'
            $report.Detail | Should -Be ('package_source_missing target={0}' -f $expectedPath)
            $report.Summary.open_points | Should -Be 0 -Because 'kein Paket wurde bewertet'
            $report.Summary.unchanged | Should -Be 0
            $report.Summary.ContainsKey('scan') | Should -BeFalse -Because 'es lief kein Scan'
        }
        $box.Reads | Should -Be 0
    }
}
Describe 'Autoimporter: offene Punkte bleiben sichtbar, auch wenn der Stamp gemerkt wird (AR1, F-1)' {
    It 'der Stamp wird nach dem Paketdurchlauf gemerkt, und jeder vollstaendige Lauf meldet die Wiederholliste' {
        # Bis AR1 hielt jeder offene Punkt den Stamp zurueck, damit ein nie
        # entstandenes Paket nicht ab dem zweiten Lauf als "unveraendert ok"
        # verschwand. Der Preis: elf dauerhaft fehlende DeployTo-Collections
        # erzwangen jede Minute einen Vollscan. Seit AR1 traegt die Wiederholliste
        # diese Pflicht: der Stamp wird gemerkt, und das Ergebnis jedes Laufs
        # (auch des ruhigen) liest die offenen Punkte aus ihr. Verhalten:
        # VirtuSphere.AutoimporterRobustness.Tests.ps1.
        $text = Get-Content -LiteralPath $script:Importer -Raw
        # Seit AUT1 (F-10) ist es der Dateistand nach der Bearbeitung.
        $text | Should -Match '(?s)Set-VsImporterOpenPackage -OpenPackages \$openPackages.*?\$lastFilesStamp = Get-VsImporterTreeStamp -TreeState \$treeState'
        $report = Get-IfByCondition -Path $script:Importer -ConditionText '$reportOpenPoints'
        $report | Should -Not -BeNullOrEmpty
        $report.Clauses[0].Item2.Extent.Text | Should -Match 'Get-VsImporterOpenCauses -OpenPackages \$openPackages'
        $report.Clauses[0].Item2.Extent.Text | Should -Match "\`$outcome = 'warning'"
        $text | Should -Match 'open_points = \$openPointCount'
    }

    It 'merkt den Stamp genau an einer Stelle im Erfolgsfall' {
        # Eine zweite Zuweisung irgendwo im Scan waere der Defekt zurueck, ohne
        # dass der Test oben es merkt. Der Reset auf '' bei einem Fehler zaehlt
        # nicht mit: er verwirft den Stamp, er merkt ihn nicht.
        $assignments = (Get-Ast -Path $script:Importer).FindAll({ param($n)
            $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $n.Left.Extent.Text -eq '$lastFilesStamp' -and
            $n.Right.Extent.Text -ne "''"
        }, $true)

        @($assignments).Count | Should -Be 1
    }

    It 'der Zweig fuer den fehlenden Paket-Pfad merkt den Stamp nicht' {
        $if = Get-IfByCondition -Path $script:Importer -ConditionText '$stamp -eq $lastFilesStamp'
        $if | Should -Not -BeNullOrEmpty

        # Der elseif-Zweig (Paket-Pfad fehlt) ist Clauses[1].
        @($if.Clauses).Count | Should -BeGreaterThan 1
        $missing = $if.Clauses[1].Item2.Extent.Text
        $missing | Should -Match 'package_source_missing'
        $missing | Should -Not -Match 'lastFilesStamp\s*='
    }
}

Describe 'Autoimporter: jeder offene Punkt nennt seine Ursache' {
    It 'jedes $scanWarnings++ steht im selben Block wie ein Add-VsRunCause' {
        # Ein Zaehler ohne Ursache meldet "N offene Punkte" ohne zu sagen, welche:
        # der Operator sieht eine gelbe Karte und hat nichts, wonach er suchen
        # kann. Die Blockgleichheit ist die Pruefung, weil eine Ursache im
        # Nachbarzweig die falsche Zeile beschreibt.
        $increments = @(Get-IncrementBlocks -Path $script:Importer -VariableName 'scanWarnings')
        $increments.Count | Should -BeGreaterThan 5

        foreach ($increment in $increments) {
            $increment.Block | Should -Not -BeNullOrEmpty
            $increment.Block.Extent.Text |
                Should -Match 'Add-VsRunCause' -Because ("das \$scanWarnings++ in Zeile {0} nennt keine Ursache" -f $increment.Line)
        }
    }

    It 'ein unlesbares config.json ist ein offener Punkt' {
        # Vorher: WARN, kein Zaehler, Stamp gemerkt - der Ordner wurde nie wieder
        # gescannt, obwohl kein Paket entstanden war.
        $if = Get-IfByCondition -Path $script:Importer -ConditionText '-not $cfg'
        $if | Should -Not -BeNullOrEmpty

        $body = $if.Clauses[0].Item2.Extent.Text
        $body | Should -Match '\$scanWarnings\+\+'
        $body | Should -Match 'package_config_invalid'
    }

    It 'Content-Verteilung und Ordner-Verschieben haengen nicht an $isNew' {
        # Beide liefen nur beim ersten Anlegen. Schlug es dort fehl, existierte
        # die Application danach, der naechste Durchlauf war nicht mehr "neu",
        # und die Verteilung wurde nie wiederholt: das Paket schlaegt auf jedem
        # Client fehl, waehrend die Karte gruen ist. Seit B7 ist die Frage
        # mehrwertig (Get-VsContentDistributionSnapshot), und nur `succeeded`
        # laesst den Stamp zu.
        $source = Get-Content -Path $script:Importer -Raw
        $source | Should -Match 'Get-VsContentDistributionSnapshot'
        $source | Should -Not -Match 'Test-VsContentDistributed'
        $source | Should -Match 'Test-VsInOrgFolder'
        $source | Should -Match 'Test-VsPackageTemplateSetCurrent'
    }

    It 'Verteilhinweise halten den Stamp nicht zurueck, echte Contentfehler schon (AV2)' {
        # B7 machte jeden Nicht-succeeded-Zustand zum offenen Punkt; ein offline
        # DP hielt damit Stamp und Ampel fuer immer. Seit AV2 stehen failed und
        # in_progress nur noch als Hinweis in $hintCauses. Ein nicht moeglicher
        # oder abgelehnter Auftrag und eine unlesbare eigene Identitaet bleiben
        # offene Punkte.
        $source = Get-Content -Path $script:Importer -Raw
        foreach ($needle in @('package_content_unknown', 'package_content_request_failed', 'Add-VsRunCause -Causes \$hintCauses')) {
            $source | Should -Match $needle
        }
        # Der Stamp umfasst den ganzen verwalteten Vorlagenbaum: auch eine nur
        # in Common/Logging/Adapter geaenderte Generation loest den Scan aus.
        # Seit AUT1 ueber den Dateistand je Paketordner.
        $source | Should -Match 'Get-VsImporterTreeState -Path \$basePath -TemplatePath \$templatePath'
    }

    It 'die Vorlage kommt nur bei der Neuanlage ins Paket, eine bestehende Version prueft nur fuer den Hinweis (AV-R04, AV-E13)' {
        # Bis autoimporter/2.4 lief der Abgleich bewusst ausserhalb des
        # $isNew-Zweigs bei jedem Scan. Unter AV-R01 haette jede Byteaenderung der
        # Vorlage alle Pakete neu geschrieben und neu verteilt (Nutzer 28.11.2026).
        $if = Get-IfByCondition -Path $script:Importer -ConditionText '-not $isNew'
        $if | Should -Not -BeNullOrEmpty
        $if.Clauses[0].Item2.Extent.Text | Should -Not -Match 'Sync-VsPackageTemplateSet'
        $if.Clauses[0].Item2.Extent.Text | Should -Match 'outdatedTemplateFolders'
        $if.ElseClause.Extent.Text | Should -Match 'Sync-VsPackageTemplateSet'
        @([regex]::Matches((Get-Content -LiteralPath $script:Importer -Raw), 'Sync-VsPackageTemplateSet -TemplateRoot')).Count | Should -Be 1
    }
}

Describe 'Autoimporter AV2: Intent, Auftrag und Controllergrenzen' {
    BeforeAll {
        $script:AvSource = Get-Content -Path $script:Importer -Raw
        $script:AvCommon = Get-Content -Path $script:MecmCommon -Raw
    }

    It 'speichert den Intent vor dem MECM-Aufruf und bestaetigt ihn erst nach dessen Rueckkehr' {
        $intent = $script:AvSource.IndexOf('Set-VsPackageContentRequest -ApplicationName $fullName -State intent')
        $initial = $script:AvSource.IndexOf('Start-CMContentDistribution -ApplicationName $fullName')
        $confirm = $script:AvSource.IndexOf('Confirm-VsPackageContentRequest -ApplicationName $fullName')
        $intent | Should -BeGreaterOrEqual 0
        $initial | Should -BeGreaterThan $intent
        $confirm | Should -BeGreaterThan $initial
    }

    It 'verteilt unabhaengig von der optionalen eigenen Collection und fordert nie eine neue Contentversion an (AV-R01)' {
        $ownCollectionIf = Get-IfByCondition -Path $script:Importer -ConditionText '"$($cfg.generateOwnDeviceColletion)" -eq ''true'''
        $ownCollectionIf | Should -Not -BeNullOrEmpty
        $body = $ownCollectionIf.Clauses[0].Item2.Extent.Text
        $body | Should -Not -Match 'Start-CMContentDistribution|Update-CMDistributionPoint|Get-VsContentDistributionSnapshot'
        $script:AvSource | Should -Match 'Start-CMContentDistribution'
        # Bis autoimporter/2.4 stand hier ein Update-CMDistributionPoint je neuem Manifest.
        $script:AvSource | Should -Not -Match 'Update-CMDistributionPoint -ApplicationName'
    }

    It 'zaehlt Verteilhinweise nie als offenen Punkt' {
        # Ein Hinweis steht in $hintCauses; ein $scanWarnings++ darf nie im
        # selben Block stehen, sonst hielte ein offline DP wieder Stamp und Ampel.
        $hintBlocks = @((Get-Ast -Path $script:Importer).FindAll({ param($n)
            $n -is [System.Management.Automation.Language.CommandAst] -and
            $n.Extent.Text -match '^Add-VsRunCause -Causes \$hintCauses'
        }, $true))
        $hintBlocks.Count | Should -BeGreaterThan 1
        foreach ($hint in $hintBlocks) {
            $parent = $hint.Parent
            while ($null -ne $parent -and -not ($parent -is [System.Management.Automation.Language.StatementBlockAst])) { $parent = $parent.Parent }
            $parent.Extent.Text | Should -Not -Match '\$scanWarnings\+\+'
        }
    }

    It 'schreibt den Auftrags-State als letzten Commit-Marker und bestaetigt nur den State' {
        $functionText = [regex]::Match($script:AvCommon, '(?s)function Set-VsPackageContentRequest \{.*?^\}', [Text.RegularExpressions.RegexOptions]::Multiline).Value
        $confirmText = [regex]::Match($script:AvCommon, '(?s)function Confirm-VsPackageContentRequest \{.*?^\}', [Text.RegularExpressions.RegexOptions]::Multiline).Value
        $functionText | Should -Match "ValidateSet\('intent', 'requested'\)"
        $writes = @([regex]::Matches($functionText, 'New-ItemProperty[^\r\n]+-Name State[^\r\n]+'))
        $writes.Count | Should -Be 2
        $writes[0].Value | Should -Match "-Value 'invalid'"
        $writes[1].Value | Should -Match '-Value \$State'
        @([regex]::Matches($confirmText, 'New-ItemProperty')).Count | Should -Be 1
        $confirmText | Should -Match "-Name State -Value 'requested'"
        $functionText | Should -Match "'ContentRequests'|Get-VsPackageContentRequestKey"
    }

    It 'aendert den alten ContentTracking-Schluessel nur beim Entfernen einer Application' {
        # Rueckweg auf eine aeltere Serverversion: sie findet ihren Bestand
        # unveraendert vor. Nur der Leser und das Entfernen einer bereinigten
        # Application kennen den alten Schluessel.
        $trackingKeyUse = @([regex]::Matches($script:AvCommon, 'Get-VsPackageContentTrackingKey -ApplicationName'))
        $trackingKeyUse.Count | Should -Be 2
        $readerText = [regex]::Match($script:AvCommon, '(?s)function Get-VsPackageContentRequest \{.*?^\}', [Text.RegularExpressions.RegexOptions]::Multiline).Value
        $removeText = [regex]::Match($script:AvCommon, '(?s)function Remove-VsPackageContentTracking \{.*?^\}', [Text.RegularExpressions.RegexOptions]::Multiline).Value
        $readerText | Should -Match 'Get-VsPackageContentTrackingKey'
        $removeText | Should -Match 'Get-VsPackageContentTrackingKey'
    }

    It 'blockiert mehrdeutige Applications und Deployment Types vor Contentwrites' {
        $script:AvSource | Should -Match '\$appMatches\.Count -gt 1'
        $script:AvSource | Should -Match '\$deploymentTypes\.Count -ne 1'
        $script:AvSource | Should -Match 'package_definition_drift'
    }
}

Describe 'AV2 Contentidentitaet, Uebernahme und Entscheidung (Common)' {
    It 'liest nur eine vollstaendige Application-/DT-Bindung als bekannt' {
        $result = Invoke-InFileScope -Path $script:MecmCommon -Body {
            $app = [pscustomobject]@{ LocalizedDisplayName = 'Agent-1'; ModelName = 'ScopeId_A/Application_A'; PackageID = 'XYZ00001' }
            $dt = [pscustomobject]@{
                LocalizedDisplayName = 'Agent-1 Deployment'; AppModelName = 'ScopeId_A/Application_A'
                ModelName = 'ScopeId_A/DeploymentType_A'; CI_UniqueID = 'ScopeId_A/DeploymentType_A/1'; ContentId = 'Content_A'
            }
            [pscustomobject]@{
                App = Get-VsApplicationContentIdentity -Application $app -ExpectedName 'Agent-1'
                Dt = Get-VsDeploymentTypeContentIdentity -DeploymentType $dt -ExpectedName 'Agent-1 Deployment' -ExpectedApplicationModelName 'ScopeId_A/Application_A'
                Foreign = Get-VsDeploymentTypeContentIdentity -DeploymentType $dt -ExpectedName 'Agent-1 Deployment' -ExpectedApplicationModelName 'ScopeId_B/Application_B'
            }
        }
        $result.App.State | Should -Be 'known'
        $result.App.PackageId | Should -Be 'XYZ00001'
        $result.Dt.State | Should -Be 'known'
        $result.Dt.ContentId | Should -Be 'Content_A'
        $result.Foreign.State | Should -Be 'unknown'
    }

    It 'uebernimmt aus Schema 2 nur Manifest und Identitaet, nie die alte DP-Baseline (<Name>)' -ForEach @(
        @{ Name = 'complete'; State = 'complete'; Confirmed = 1; Expected = 'requested' },
        @{ Name = 'pending'; State = 'pending'; Confirmed = 1; Expected = 'requested' },
        @{ Name = 'bestaetigter intent'; State = 'intent'; Confirmed = 1; Expected = 'requested' },
        @{ Name = 'unbestaetigter intent'; State = 'intent'; Confirmed = 0; Expected = 'intent' }
    ) {
        $raw = [pscustomobject]@{
            ApplicationName = 'Agent-1'; Schema = 2; State = $State; Manifest = ('C' * 64); RequestKind = 'update'
            ApplicationModelName = 'ScopeId_A/Application_A'; ApplicationPackageId = 'XYZ00001'
            DeploymentTypeModelName = 'ScopeId_A/DeploymentType_A'; DeploymentTypeId = 'ScopeId_A/DeploymentType_A/1'
            BaselineContentId = 'ContentOld'; ContentId = 'ContentA'; RequestConfirmed = $Confirmed
            # Ein DP, den die Site nicht mehr kennt (synthetisch).
            DistributionBaseline = '[{"site_code":"XYZ","server_nal_path":"[\"Display=\\\\DP99.example.test\\\"]MSWNET:","last_copied_ticks":100}]'
        }
        $record = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($raw) -Body {
            param($r) ConvertFrom-VsLegacyContentTracking -ApplicationName 'Agent-1' -Raw $r
        }
        $record.State | Should -Be $Expected
        $record.Origin | Should -Be 'migrated'
        $record.Manifest | Should -Be ('C' * 64)
        $record.ApplicationModelName | Should -Be 'ScopeId_A/Application_A'
        $record.BaselineContentId | Should -Be 'ContentOld'
        $record.PSObject.Properties['DistributionBaseline'] | Should -BeNullOrEmpty
    }

    It 'uebernimmt Schema 1 ohne Identitaet und verwirft unvollstaendige Altstaende' {
        $result = Invoke-InFileScope -Path $script:MecmCommon -Body {
            [pscustomobject]@{
                Legacy = ConvertFrom-VsLegacyContentTracking -ApplicationName 'Agent-1' -Raw ([pscustomobject]@{ ApplicationName = 'Agent-1'; State = 'complete'; Manifest = ('D' * 64) })
                LegacyIntent = ConvertFrom-VsLegacyContentTracking -ApplicationName 'Agent-1' -Raw ([pscustomobject]@{ ApplicationName = 'Agent-1'; State = 'intent'; Manifest = ('D' * 64) })
                WrongName = ConvertFrom-VsLegacyContentTracking -ApplicationName 'Agent-1' -Raw ([pscustomobject]@{ ApplicationName = 'Agent-2'; State = 'complete'; Manifest = ('D' * 64) })
                NoIdentity = ConvertFrom-VsLegacyContentTracking -ApplicationName 'Agent-1' -Raw ([pscustomobject]@{ ApplicationName = 'Agent-1'; Schema = 2; State = 'complete'; Manifest = ('D' * 64); RequestKind = 'update'; RequestConfirmed = 1 })
            }
        }
        $result.Legacy.State | Should -Be 'requested'
        $result.Legacy.ApplicationModelName | Should -Be ''
        $result.LegacyIntent.State | Should -Be 'none'
        $result.WrongName.Origin | Should -Be 'invalid'
        $result.NoIdentity.Origin | Should -Be 'invalid'
    }

    It 'liest Schema 3 nur vollstaendig und bevorzugt den neuen Schluessel' {
        $result = Invoke-InFileScope -Path $script:MecmCommon -Body {
            $valid = [pscustomobject]@{
                ApplicationName = 'Agent-1'; Schema = 3; State = 'requested'; Manifest = ('E' * 64); RequestKind = 'initial'
                ApplicationModelName = 'ScopeId_A/Application_A'; ApplicationPackageId = 'XYZ00001'; BaselineContentId = 'ContentA'
            }
            $script:RegistryFixture = @{ ContentRequests = $valid; ContentTracking = [pscustomobject]@{ ApplicationName = 'Agent-1'; State = 'complete'; Manifest = ('F' * 64) } }
            if (-not (Get-PSDrive -Name HKLM -ErrorAction SilentlyContinue)) {
                # pwsh on Linux has no registry drive, so Join-Path on HKLM: throws
                # before the fixture reader runs. Windows keeps the real key builders.
                function Get-VsPackageContentRequestKey { param($ApplicationName) "HKLM:\SOFTWARE\VirtuSphere\ContentRequests\$ApplicationName" }
                function Get-VsPackageContentTrackingKey { param($ApplicationName) "HKLM:\SOFTWARE\VirtuSphere\ContentTracking\$ApplicationName" }
            }
            function Read-VsRegistryKeyProperties {
                param($Key)
                if ($Key -match '\\ContentRequests\\') { return $script:RegistryFixture.ContentRequests }
                return $script:RegistryFixture.ContentTracking
            }
            $preferNew = Get-VsPackageContentRequest -ApplicationName 'Agent-1'
            $script:RegistryFixture.ContentRequests = $null
            $fallback = Get-VsPackageContentRequest -ApplicationName 'Agent-1'
            $script:RegistryFixture.ContentTracking = $null
            $absent = Get-VsPackageContentRequest -ApplicationName 'Agent-1'
            function Read-VsRegistryKeyProperties { param($Key) throw 'Registry nicht lesbar' }
            $unreadable = Get-VsPackageContentRequest -ApplicationName 'Agent-1'
            $broken = $valid.PSObject.Copy()
            $broken.BaselineContentId = ''
            [pscustomobject]@{
                PreferNew = $preferNew; Fallback = $fallback; Absent = $absent; Unreadable = $unreadable
                Broken = ConvertFrom-VsContentRequestRecord -ApplicationName 'Agent-1' -Raw $broken
            }
        }
        $result.PreferNew.Origin | Should -Be 'current'
        $result.PreferNew.Manifest | Should -Be ('E' * 64)
        $result.Fallback.Origin | Should -Be 'migrated'
        $result.Fallback.Manifest | Should -Be ('F' * 64)
        $result.Absent.Origin | Should -Be 'absent'
        $result.Unreadable.Origin | Should -Be 'unreadable'
        $result.Broken.Origin | Should -Be 'invalid'
    }

    It 'erkennt VirtuSphere-eigene Applications an Marker oder Ordner, sonst nie' {
        $result = Invoke-InFileScope -Path $script:MecmCommon -Body {
            [pscustomobject]@{
                Marker = Test-VsManagedPackageApplication -Application ([pscustomobject]@{ LocalizedDescription = $script:VsManagedPackageApplicationMarker; ObjectPath = '/' })
                Folder = Test-VsManagedPackageApplication -Application ([pscustomobject]@{ LocalizedDescription = ''; ObjectPath = '/VirtuSphere_Applications' })
                FolderBackslash = Test-VsManagedPackageApplication -Application ([pscustomobject]@{ ObjectPath = '\VirtuSphere_Applications\' })
                OtherFolder = Test-VsManagedPackageApplication -Application ([pscustomobject]@{ LocalizedDescription = 'Hand'; ObjectPath = '/VirtuSphere_Applications/Archiv' })
                Root = Test-VsManagedPackageApplication -Application ([pscustomobject]@{ LocalizedDescription = 'Hand'; ObjectPath = '/' })
                NoFields = Test-VsManagedPackageApplication -Application ([pscustomobject]@{ LocalizedDisplayName = 'Agent-1' })
            }
        }
        $result.Marker | Should -BeTrue
        $result.Folder | Should -BeTrue
        $result.FolderBackslash | Should -BeTrue
        $result.OtherFolder | Should -BeFalse
        $result.Root | Should -BeFalse
        $result.NoFields | Should -BeFalse
    }

    It 'entscheidet je Lage genau eine Aktion (<Name>)' -ForEach @(
        @{ Name = 'gleiches Manifest, offline DP'; State = 'requested'; Manifest = 'A'; Model = 'A'; Owned = $true; Dist = 'failed'; Action = 'none'; Kind = '' },
        # Seit AV-R01 (Nutzer 28.11.2026) gibt es unter derselben version keinen
        # Updateauftrag mehr: 'neues Manifest' und 'Intent ohne Annahme' frieren ein
        # (bis autoimporter/2.4: request update), 'kein Auftrag, verteilt' wird
        # als Baseline uebernommen, eine fremde Application nie (bis 2.4: request).
        @{ Name = 'neues Manifest'; State = 'requested'; Manifest = 'B'; Model = 'A'; Owned = $true; Dist = 'failed'; Action = 'frozen'; Kind = '' },
        @{ Name = 'kein Auftrag, nie verteilt'; State = 'none'; Manifest = ''; Model = ''; Owned = $true; Dist = 'not_started'; Action = 'request'; Kind = 'initial' },
        @{ Name = 'kein Auftrag, verteilt, eigen'; State = 'none'; Manifest = ''; Model = ''; Owned = $true; Dist = 'succeeded'; Action = 'adopt'; Kind = 'update' },
        @{ Name = 'kein Auftrag, verteilt'; State = 'none'; Manifest = ''; Model = ''; Owned = $false; Dist = 'succeeded'; Action = 'foreign'; Kind = '' },
        @{ Name = 'neue eigene Application'; State = 'requested'; Manifest = 'A'; Model = 'Old'; Owned = $true; Dist = 'succeeded'; Action = 'adopt'; Kind = 'update' },
        @{ Name = 'neue eigene Application, anderer Inhalt'; State = 'requested'; Manifest = 'B'; Model = 'Old'; Owned = $true; Dist = 'succeeded'; Action = 'adopt'; Kind = 'update' },
        @{ Name = 'neue fremde Application'; State = 'requested'; Manifest = 'A'; Model = 'Old'; Owned = $false; Dist = 'succeeded'; Action = 'foreign'; Kind = '' },
        @{ Name = 'Intent ohne Annahme'; State = 'intent'; Manifest = 'A'; Model = 'A'; Owned = $true; Dist = 'succeeded'; Action = 'frozen'; Kind = '' }
    ) {
        $request = [pscustomobject]@{
            State = $State; Origin = 'current'; Manifest = $(if ($Manifest) { $Manifest * 64 } else { '' }); RequestKind = 'update'
            ApplicationModelName = $(if ($Model) { "ScopeId_A/Application_$Model" } else { '' }); ApplicationPackageId = $(if ($Model -eq 'A') { 'XYZ00001' } elseif ($Model) { 'XYZ00009' } else { '' })
            BaselineContentId = 'ContentA'
        }
        $decision = Invoke-InFileScope -Path $script:MecmCommon -Arguments @($request, $Owned, $Dist) -Body {
            param($r, $o, $d)
            function Get-VsDistributionPointGroupState { param($GroupName) return 'has_members' }
            Get-VsContentRequestDecision -Request $r -Manifest ('A' * 64) -ApplicationModelName 'ScopeId_A/Application_A' `
                -ApplicationPackageId 'XYZ00001' -DeploymentTypeContentId 'ContentA' -ApplicationOwned $o -DistributionState $d -DpGroupName 'DP-Fixture'
        }
        $decision.Action | Should -Be $Action
        if ($Kind) { $decision.RequestKind | Should -Be $Kind }
    }

    It 'frischt Verteilhinweise nur lesend auf und behaelt sie bei Lesefehlern' {
        $result = Invoke-InFileScope -Path $script:MecmCommon -Body {
            function Get-CMApplication {
                param($Name, $ErrorAction)
                if ($Name -eq 'Broken-1') { throw 'Provider nicht erreichbar' }
                return [pscustomobject]@{ LocalizedDisplayName = $Name }
            }
            function Get-VsContentDistributionSnapshot {
                param($ApplicationName, $Application)
                $state = @{ 'Done-1' = 'succeeded'; 'Offline-1' = 'failed'; 'Busy-1' = 'in_progress'; 'Odd-1' = 'unknown' }[$ApplicationName]
                return [pscustomobject]@{ State = $state }
            }
            $hints = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
            foreach ($name in @('Done-1', 'Offline-1', 'Busy-1', 'Odd-1', 'Broken-1')) { $hints[$name] = 'package_content_in_progress' }
            , (Update-VsDistributionHints -Hints $hints)
        }
        $result.ContainsKey('Done-1') | Should -BeFalse
        $result['Offline-1'] | Should -Be 'package_content_failed'
        $result['Busy-1'] | Should -Be 'package_content_in_progress'
        $result['Odd-1'] | Should -Be 'package_content_in_progress'
        $result['Broken-1'] | Should -Be 'package_content_in_progress'
    }
}

Describe 'Ursachenvokabular: kein Code ohne Aufrufer, kein Aufruf ohne Code' {
    It 'jeder Code des Vokabulars wird von mindestens einem Skript benutzt' {
        # Ein Code, den niemand setzt, ist eine Zeile Doku ohne Wirkung: der Fall,
        # den er beschreiben soll, laeuft weiter still durch.
        #
        # Seit Etappe 14D gibt es drei Formen, in denen ein Code entsteht: direkt
        # am Aufruf (`-Cause 'x'`), als Rueckgabe der reinen Identitaets-
        # aufloesung in VirtuSphere-Common.ps1, die der Device-Sync als
        # `-Cause $identity.Cause` durchreicht, und als Zweigauswahl vor dem
        # Aufruf (`$cause = if (...) { 'x' } else { 'y' }`). Alle drei sind echte
        # Produzenten, also wird auf das Vorkommen des LITERALS geprueft.
        #
        # Damit das etwas prueft, muessen vorher BEIDE Selbstnennungen des Codes
        # herausgeschnitten werden: die Vokabelliste und der spiegelgleiche
        # ValidateSet in Add-VsRunCause. Ohne diese Schnitte erfuellte sich die
        # Liste selbst, und der Test waere dauerhaft und unsichtbar gruen -
        # genau die Sorte Waechter, die aussieht wie ein sauberes Repo. Beide
        # Schnitte werden deshalb ueberprueft, bevor irgendetwas gesucht wird.
        $vocabulary = Invoke-InFileScope -Path $script:MecmCommon -Body { $script:VsRunCauseVocabulary }
        $commonText = Get-Content -Path $script:MecmCommon -Raw
        $withoutSelfReference = [regex]::Replace($commonText, '(?s)\$script:VsRunCauseVocabulary\s*=\s*@\(.*?\r?\n\)', '<vokabular entfernt>')
        # Das innere `(?:(?!\[ValidateSet\().)*?` ist notwendig, nicht schmueckend:
        # ein schlichtes `.*?` beginnt beim ERSTEN ValidateSet der Datei (dem von
        # Invoke-VsApi) und frisst alles bis zu diesem hier - samt der
        # Identitaetsaufloesung dazwischen. Der Schnitt loeschte damit genau die
        # Produzenten, die er finden lassen sollte, und der Test wurde rot fuer
        # einen Code, den es sehr wohl gibt.
        $withoutSelfReference = [regex]::Replace($withoutSelfReference, '(?s)\[ValidateSet\((?:(?!\[ValidateSet\().)*?\)\]\s*\r?\n\s*\[string\]\$Cause', '<validateset entfernt>')
        $withoutSelfReference | Should -Not -Match 'VsRunCauseVocabulary\s*=\s*@\(' -Because 'ohne diesen Schnitt erfuellt die Liste sich selbst'
        $withoutSelfReference | Should -Not -Match "ValidateSet\('mission_missing'" -Because 'ohne diesen Schnitt erfuellt der ValidateSet die Liste'
        $withoutSelfReference | Should -Match 'Resolve-VsDeviceIdentity' -Because 'der Schnitt darf die Aufloesung nicht mitnehmen, sonst prueft der Test das Gegenteil'

        $sources = ((Get-ChildItem -Path $script:MecmDir -Filter 'mecm_*.ps1' |
            ForEach-Object { Get-Content -Path $_.FullName -Raw }) + @($withoutSelfReference)) -join "`n"

        foreach ($code in $vocabulary) {
            $sources | Should -Match ("'{0}'" -f [regex]::Escape($code)) -Because ("'{0}' setzt niemand" -f $code)
        }
    }

    It 'jeder gesetzte Code steht im Vokabular' {
        # Das ValidateSet faellt erst beim Aufruf auf dem MECM-Server auf; ein
        # Tippfehler in einem Zweig, den nur ein Fehlschlag betritt, wuerde dort
        # den Lauf abbrechen statt ihn zu melden.
        $vocabulary = @(Invoke-InFileScope -Path $script:MecmCommon -Body { $script:VsRunCauseVocabulary })
        foreach ($file in (Get-ChildItem -Path $script:MecmDir -Filter 'mecm_*.ps1')) {
            $text = Get-Content -Path $file.FullName -Raw
            foreach ($match in [regex]::Matches($text, "-Cause\s+'([a-z_]+)'")) {
                $vocabulary | Should -Contain $match.Groups[1].Value -Because ("{0} setzt einen unbekannten Code" -f $file.Name)
            }
        }
    }
}

Describe 'Test-VsTemplateScriptCurrent (Inhalt, nicht Zeitstempel)' {
    BeforeAll {
        $script:Sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ('vs-tpl-' + [guid]::NewGuid().ToString('N'))
        New-Item -Path $script:Sandbox -ItemType Directory -Force | Out-Null
        $script:TemplateFile = Join-Path $script:Sandbox 'template.ps1'
        $script:PackageFile = Join-Path $script:Sandbox 'package.ps1'
    }
    AfterAll {
        Remove-Item -Path $script:Sandbox -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'gleicher Inhalt bei verschiedenem Zeitstempel gilt als aktuell' {
        # Copy-Item -Force setzt die Zeitstempel neu. Ein Datumsvergleich haette
        # deshalb bei jedem Scan erneut kopiert.
        Set-Content -Path $script:TemplateFile -Value 'exit 0' -Encoding UTF8
        Set-Content -Path $script:PackageFile -Value 'exit 0' -Encoding UTF8
        (Get-Item $script:PackageFile).LastWriteTime = (Get-Item $script:TemplateFile).LastWriteTime.AddDays(-30)

        Invoke-InFileScope -Path $script:MecmCommon -Arguments @($script:TemplateFile, $script:PackageFile) -Body {
            param($t, $p)
            Test-VsTemplateScriptCurrent -TemplateFile $t -PackageFile $p
        } | Should -BeTrue
    }

    It 'abweichender Inhalt verlangt einen neuen Versuch' {
        Set-Content -Path $script:TemplateFile -Value 'exit 0' -Encoding UTF8
        Set-Content -Path $script:PackageFile -Value 'exit 1' -Encoding UTF8

        Invoke-InFileScope -Path $script:MecmCommon -Arguments @($script:TemplateFile, $script:PackageFile) -Body {
            param($t, $p)
            Test-VsTemplateScriptCurrent -TemplateFile $t -PackageFile $p
        } | Should -BeFalse
    }

    It 'ein Paket ohne erwartete install.ps1 verlangt einen neuen Versuch' {
        Set-Content -Path $script:TemplateFile -Value 'exit 0' -Encoding UTF8
        $absent = Join-Path $script:Sandbox 'fehlt.ps1'

        Invoke-InFileScope -Path $script:MecmCommon -Arguments @($script:TemplateFile, $absent) -Body {
            param($t, $p)
            Test-VsTemplateScriptCurrent -TemplateFile $t -PackageFile $p
        } | Should -BeFalse
    }

    It 'fehlende Vorlage und fehlende Paket-install.ps1 gelten nicht als aktuell' {
        $absentTemplate = Join-Path $script:Sandbox 'keine-vorlage.ps1'
        $absentPackage = Join-Path $script:Sandbox 'kein-paket.ps1'
        Invoke-InFileScope -Path $script:MecmCommon -Arguments @($absentTemplate, $absentPackage) -Body {
            param($t, $p) Test-VsTemplateScriptCurrent -TemplateFile $t -PackageFile $p
        } | Should -BeFalse
    }

    It 'vorhandene Paket-install.ps1 bleibt ohne zentrale Vorlage ein gueltiges Bestandspaket' {
        $absentTemplate = Join-Path $script:Sandbox 'keine-vorlage.ps1'
        Set-Content -Path $script:PackageFile -Value 'exit 0' -Encoding UTF8
        Invoke-InFileScope -Path $script:MecmCommon -Arguments @($absentTemplate, $script:PackageFile) -Body {
            param($t, $p) Test-VsTemplateScriptCurrent -TemplateFile $t -PackageFile $p
        } | Should -BeTrue
    }

    It 'ein Verzeichnis namens install.ps1 gilt nicht als lesbares Skript' {
        $absentTemplate = Join-Path $script:Sandbox 'keine-vorlage.ps1'
        $directoryScript = Join-Path $script:Sandbox 'ordner-install.ps1'
        New-Item -Path $directoryScript -ItemType Directory -Force | Out-Null
        Invoke-InFileScope -Path $script:MecmCommon -Arguments @($absentTemplate, $directoryScript) -Body {
            param($t, $p) Test-VsTemplateScriptCurrent -TemplateFile $t -PackageFile $p
        } | Should -BeFalse
    }
}

Describe 'Get-VsFilesManifestStamp (Inhalt statt mtime)' {
    BeforeAll {
        function script:Get-ManifestStampForTest {
            Invoke-InFileScope -Path $script:MecmCommon -Arguments @($script:ManifestRoot, $script:Template) -Body {
                param($root, $template) Get-VsFilesManifestStamp -Path $root -TemplateScript $template
            }
        }
    }

    BeforeEach {
        $script:ManifestRoot = Join-Path $TestDrive 'files'
        New-Item -Path (Join-Path $script:ManifestRoot 'Pkg') -ItemType Directory -Force | Out-Null
        $script:Payload = Join-Path (Join-Path $script:ManifestRoot 'Pkg') 'payload.bin'
        $script:Template = Join-Path $TestDrive 'template.ps1'
        Set-Content -Path $script:Payload -Value 'eins' -Encoding UTF8
        Set-Content -Path $script:Template -Value 'exit 0' -Encoding UTF8
    }

    It 'bleibt bei rein geaenderter mtime stabil' {
        $before = Get-ManifestStampForTest
        (Get-Item $script:Payload).LastWriteTimeUtc = (Get-Item $script:Payload).LastWriteTimeUtc.AddDays(-1)
        Get-ManifestStampForTest | Should -Be $before
    }

    It 'erkennt Payloadinhalt auch bei wiederhergestellter mtime' {
        $before = Get-ManifestStampForTest
        $stamp = (Get-Item $script:Payload).LastWriteTimeUtc
        Set-Content -Path $script:Payload -Value 'zwei' -Encoding UTF8
        (Get-Item $script:Payload).LastWriteTimeUtc = $stamp
        Get-ManifestStampForTest | Should -Not -Be $before
    }

    It 'erkennt geloeschte und neu hinzugefuegte Dateien sowie die Vorlage' {
        $before = Get-ManifestStampForTest
        Set-Content -Path (Join-Path (Split-Path $script:Payload -Parent) 'neu.txt') -Value 'neu' -Encoding UTF8
        $withNew = Get-ManifestStampForTest
        $withNew | Should -Not -Be $before
        Remove-Item -LiteralPath $script:Payload -Force
        Get-ManifestStampForTest | Should -Not -Be $withNew
        Set-Content -Path $script:Template -Value 'exit 2' -Encoding UTF8
        Get-ManifestStampForTest | Should -Not -Be $withNew
    }

    It 'zaehlt versteckte Dateien mit: eine Aenderung nur an einer versteckten Datei loest den Stamp aus (AV-F26)' {
        # MECM verteilt versteckte Dateien mit. Ohne -Force sah der Stamp sie nicht,
        # und ein Paket mit geaenderter versteckter Datei blieb unverteilt.
        $hidden = Join-Path (Split-Path $script:Payload -Parent) '.hidden-setting.ini'
        try {
            Set-Content -Path $hidden -Value 'a=1' -Encoding UTF8
            (Get-Item -LiteralPath $hidden -Force).Attributes = 'Hidden'
            $before = Get-ManifestStampForTest
            Set-Content -Path $hidden -Value 'a=2' -Encoding UTF8
            (Get-Item -LiteralPath $hidden -Force).Attributes = 'Hidden'
            Get-ManifestStampForTest | Should -Not -Be $before
        } finally {
            Remove-Item -LiteralPath $hidden -Force -ErrorAction SilentlyContinue
        }
    }

    It 'ignoriert Verwaltungsdateien von Explorer und Finder: Thumbs.db und desktop.ini loesen keine Neuverteilung aus (AV-F26)' {
        # Sie aendern sich ohne Paketaenderung; zaehlten sie mit, verteilte schon das
        # Oeffnen des Ordners im Explorer das Paket neu.
        $folder = Split-Path $script:Payload -Parent
        $before = Get-ManifestStampForTest
        $junk = @((Join-Path $folder 'Thumbs.db'), (Join-Path $folder 'desktop.ini'), (Join-Path $folder '.DS_Store'))
        try {
            foreach ($path in $junk) {
                Set-Content -Path $path -Value 'x' -Encoding UTF8
                (Get-Item -LiteralPath $path -Force).Attributes = 'Hidden'
            }
            Get-ManifestStampForTest | Should -Be $before
        } finally {
            foreach ($path in $junk) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
        }
    }
}

# Der Cache merkt eine Datei nur mit lesbarer NTFS-ChangeTime (FILE_BASIC_INFO
# ueber kernel32). Unter pwsh auf Linux liefert Get-VsFileChangeTicks laut
# Vertrag 0, der Cache bleibt aus; die Faelle, die einen gefuellten Cache
# voraussetzen, laufen deshalb nur unter Windows (5.1-Job bei jedem Push, lokal).
# Nutzerwort 15.11.2026 (QL3 A5). Der Fall "merkt nichts, wenn die ChangeTime
# nicht lesbar ist" laeuft ueberall.
$NtfsChangeTimeHost = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT

Describe 'Get-VsFilesManifestStamp: Hash-Cache je Datei (AV-F13, AL1)' {
    # Der Autoimporter bildet den Stamp jede Minute. Ohne Cache las er dafuer
    # jedesmal jeden Installer ganz (am Standort 20 Minuten je Lauf). Der Cache
    # darf nur Lesearbeit sparen: gleicher Inhalt gibt denselben Stamp wie ohne
    # Cache, und jede Aenderung an Laenge, Zeitstempel oder Dateiliste wird
    # weiter erkannt. Alle Aufrufe eines Falls laufen in EINEM Ladevorgang von
    # Common, weil der Cache wie im Autoimporter im Prozess lebt.
    BeforeAll {
        # Fuehrt $Body nach dem Laden von Common aus. $calls sammelt die relativen
        # Pfade, die wirklich gehasht wurden (Cache-Fehlgriffe). Ein Test kann
        # die ChangeTime einer Datei nicht in die Vergangenheit legen (jedes
        # Setzen der mtime schreibt sie fort); deshalb laufen die Faelle mit
        # Ruhezeit 0, und nur die Ruhezeit-Faelle nennen den Standardwert.
        function script:Invoke-StampCacheCase {
            param([scriptblock]$Body, [object[]]$Arguments = @(), [object]$SettleSeconds = 0)
            Invoke-InFileScope -Path $script:MecmCommon -Arguments (@($Body, $SettleSeconds) + $Arguments) -Body {
                param($caseBody, $settle)
                $caseArgs = @($args)
                if ($null -ne $settle) { $script:VsStampHashCacheSettleSeconds = [int]$settle }
                $originalHash = ${function:Get-VsStampFileHash}
                $calls = New-Object System.Collections.Generic.List[string]
                function Get-VsStampFileHash {
                    param($Path, $Relative)
                    $calls.Add([string]$Relative)
                    & $originalHash -Path $Path -Relative $Relative
                }
                . $caseBody @caseArgs
            }
        }

        function script:Set-OldTime {
            param([string]$Path, [int]$Days = 2, [int]$Minutes = 0)
            (Get-Item -LiteralPath $Path -Force).LastWriteTimeUtc = [DateTime]::UtcNow.Date.AddDays(-$Days).AddMinutes($Minutes)
        }

        # Referenz ohne Cache und ohne Common: genau das Stampformat vor AL1.
        function script:Get-ReferenceStamp {
            param([string]$Root)
            $rootFull = (Get-Item -LiteralPath $Root).FullName.TrimEnd('\', '/')
            $parts = @(Get-ChildItem -LiteralPath $rootFull -Recurse -File -Force | Sort-Object FullName | ForEach-Object {
                    '{0}|{1}|{2}' -f $_.FullName.Substring($rootFull.Length).TrimStart('\', '/').Replace('\', '/'), $_.Length,
                        (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
                })
            $sha = [Security.Cryptography.SHA256]::Create()
            try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($parts -join "`n"))).Replace('-', '')) } finally { $sha.Dispose() }
        }
    }

    BeforeEach {
        $script:CacheRoot = Join-Path $TestDrive ('files-' + [guid]::NewGuid().ToString('N'))
        $script:PkgA = Join-Path $script:CacheRoot 'PkgA'
        $script:PkgB = Join-Path $script:CacheRoot 'PkgB'
        New-Item -ItemType Directory -Force -Path (Join-Path $script:PkgA 'powershell'), $script:PkgB | Out-Null
        $script:Big = Join-Path (Join-Path $script:PkgA 'powershell') 'setup.bin'
        $script:Small = Join-Path $script:PkgB 'config.json'
        [IO.File]::WriteAllText($script:Big, 'AAAAAAAAAAAAAAAA')
        [IO.File]::WriteAllText($script:Small, '{"name":"b"}')
        Set-OldTime $script:Big
        Set-OldTime $script:Small
    }

    It 'hasht im Folgelauf keine unveraenderte Datei und liefert denselben Stamp wie ohne Cache' -Skip:(-not $NtfsChangeTimeHost) {
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot) -Body {
            param($root)
            $cold = Get-VsFilesManifestStamp -Path $root
            $coldCalls = $calls.Count
            $calls.Clear()
            $warm = Get-VsFilesManifestStamp -Path $root
            [pscustomobject]@{ Cold = $cold; Warm = $warm; ColdCalls = $coldCalls; WarmCalls = $calls.Count }
        }
        $result.ColdCalls | Should -Be 2
        $result.WarmCalls | Should -Be 0
        $result.Warm | Should -Be $result.Cold
        $result.Cold | Should -Be (Get-ReferenceStamp -Root $script:CacheRoot)
    }

    It 'nutzt die Eintraege des Gesamtstamps auch fuer die Paketstamps des Aenderungsscans' -Skip:(-not $NtfsChangeTimeHost) {
        # Der Scan bildet nach dem Gesamtstamp je Paket einen eigenen Stamp
        # (Content-Manifest); bisher las das jede Datei ein zweites Mal.
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot, $script:PkgA) -Body {
            param($root, $pkg)
            [void](Get-VsFilesManifestStamp -Path $root)
            $calls.Clear()
            $packageStamp = Get-VsFilesManifestStamp -Path $pkg
            [pscustomobject]@{ Stamp = $packageStamp; Calls = $calls.Count }
        }
        $result.Calls | Should -Be 0
        $result.Stamp | Should -Be (Get-ReferenceStamp -Root $script:PkgA)
    }

    It 'erkennt neuen Inhalt bei gleicher Laenge und neuem Zeitstempel' -Skip:(-not $NtfsChangeTimeHost) {
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot, $script:Big) -Body {
            param($root, $big)
            $before = Get-VsFilesManifestStamp -Path $root
            [IO.File]::WriteAllText($big, 'BBBBBBBBBBBBBBBB')
            Set-OldTime $big -Minutes 5
            $calls.Clear()
            $after = Get-VsFilesManifestStamp -Path $root
            [pscustomobject]@{ Before = $before; After = $after; Calls = @($calls) }
        }
        $result.After | Should -Not -Be $result.Before
        $result.Calls | Should -Be @('PkgA/powershell/setup.bin')
        $result.After | Should -Be (Get-ReferenceStamp -Root $script:CacheRoot)
    }

    It 'erkennt neuen Inhalt mit anderer Laenge bei wiederhergestelltem Zeitstempel' {
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot, $script:Big) -Body {
            param($root, $big)
            $before = Get-VsFilesManifestStamp -Path $root
            $time = (Get-Item -LiteralPath $big).LastWriteTimeUtc
            [IO.File]::WriteAllText($big, 'CCCCCCCCCCCCCCCCCCCC')
            (Get-Item -LiteralPath $big).LastWriteTimeUtc = $time
            [pscustomobject]@{ Before = $before; After = (Get-VsFilesManifestStamp -Path $root) }
        }
        $result.After | Should -Not -Be $result.Before
        $result.After | Should -Be (Get-ReferenceStamp -Root $script:CacheRoot)
    }

    It 'erkennt neue und entfernte Dateien und vergisst den Eintrag einer entfernten Datei' -Skip:(-not $NtfsChangeTimeHost) {
        $extra = Join-Path $script:PkgB 'neu.txt'
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot, $extra, $script:Small) -Body {
            param($root, $extra, $small)
            $first = Get-VsFilesManifestStamp -Path $root
            [IO.File]::WriteAllText($extra, 'neu')
            Set-OldTime $extra
            $withNew = Get-VsFilesManifestStamp -Path $root
            $smallItem = Get-Item -LiteralPath $small
            $smallChange = Get-VsFileChangeTicks -Path $small
            $smallCachedBefore = [bool](Get-VsStampHashCacheEntry -FullName $smallItem.FullName -Length $smallItem.Length -Ticks $smallItem.LastWriteTimeUtc.Ticks -ChangeTicks $smallChange)
            Remove-Item -LiteralPath $small -Force
            $withoutSmall = Get-VsFilesManifestStamp -Path $root
            [pscustomobject]@{
                First = $first; WithNew = $withNew; WithoutSmall = $withoutSmall
                SmallCachedBefore = $smallCachedBefore
                SmallCachedAfter = [bool](Get-VsStampHashCacheEntry -FullName $smallItem.FullName -Length $smallItem.Length -Ticks $smallItem.LastWriteTimeUtc.Ticks -ChangeTicks $smallChange)
            }
        }
        $result.WithNew | Should -Not -Be $result.First
        $result.WithoutSmall | Should -Not -Be $result.WithNew
        $result.WithoutSmall | Should -Be (Get-ReferenceStamp -Root $script:CacheRoot)
        $result.SmallCachedBefore | Should -BeTrue
        $result.SmallCachedAfter | Should -BeFalse
    }

    It 'merkt eine Datei mit juengerer LastWriteTime nicht, sondern hasht sie jeden Lauf neu' {
        # Eine gerade geschriebene Datei darf nicht mit einem Zwischenstand im
        # Cache landen ("racy" wie bei git). Die ChangeTime ist hier alt
        # vorgegeben, damit nur die LastWriteTime den Ausschlag gibt.
        $result = Invoke-StampCacheCase -SettleSeconds $null -Arguments @($script:CacheRoot, $script:Big) -Body {
            param($root, $big)
            function Get-VsFileChangeTicks { param($Path) [DateTime]::UtcNow.AddDays(-5).Date.Ticks }
            (Get-Item -LiteralPath $big).LastWriteTimeUtc = [DateTime]::UtcNow
            [void](Get-VsFilesManifestStamp -Path $root)
            $calls.Clear()
            [void](Get-VsFilesManifestStamp -Path $root)
            [pscustomobject]@{ Calls = @($calls); Settle = $script:VsStampHashCacheSettleSeconds }
        }
        $result.Settle | Should -BeGreaterThan 0
        $result.Calls | Should -Be @('PkgA/powershell/setup.bin')
    }

    It 'merkt eine Datei mit juengerer ChangeTime nicht, auch wenn ihre LastWriteTime alt ist' {
        # Kopierwerkzeuge setzen die alte LastWriteTime; die ChangeTime zeigt,
        # dass die Datei gerade erst geschrieben wurde. Set-OldTime im BeforeEach
        # hat sie eben fortgeschrieben.
        $result = Invoke-StampCacheCase -SettleSeconds $null -Arguments @($script:CacheRoot) -Body {
            param($root)
            [void](Get-VsFilesManifestStamp -Path $root)
            $calls.Clear()
            [void](Get-VsFilesManifestStamp -Path $root)
            @($calls | Sort-Object)
        }
        $result | Should -Be @('PkgA/powershell/setup.bin', 'PkgB/config.json')
    }

    It 'belegt die ChangeTime auf NTFS: Inhalt und SetFileTime schreiben sie fort, Lesen und Sperren nicht' -Skip:(-not $NtfsChangeTimeHost) {
        # Grundlage des Schluessels, gemessen statt angenommen.
        $file = Join-Path $script:PkgB 'ctime.bin'
        [IO.File]::WriteAllText($file, 'AAAA')
        Set-OldTime $file
        $result = Invoke-StampCacheCase -Arguments @($file) -Body {
            param($file)
            $old = (Get-Item -LiteralPath $file).LastWriteTimeUtc
            $c0 = Get-VsFileChangeTicks -Path $file
            Start-Sleep -Milliseconds 30
            [IO.File]::WriteAllText($file, 'BBBB')
            (Get-Item -LiteralPath $file).LastWriteTimeUtc = $old
            $c1 = Get-VsFileChangeTicks -Path $file
            Start-Sleep -Milliseconds 30
            (Get-Item -LiteralPath $file).LastWriteTimeUtc = $old.AddMinutes(1)
            $c2 = Get-VsFileChangeTicks -Path $file
            [void](Get-FileHash -LiteralPath $file -Algorithm SHA256)
            $c3 = Get-VsFileChangeTicks -Path $file
            $stream = [IO.File]::Open($file, 'Open', 'ReadWrite', 'None')
            try { $c4 = Get-VsFileChangeTicks -Path $file } finally { $stream.Dispose() }
            [pscustomobject]@{ C0 = $c0; C1 = $c1; C2 = $c2; C3 = $c3; C4 = $c4 }
        }
        $result.C0 | Should -BeGreaterThan 0
        $result.C1 | Should -BeGreaterThan $result.C0
        $result.C2 | Should -BeGreaterThan $result.C1
        $result.C3 | Should -Be $result.C2
        $result.C4 | Should -Be $result.C2
    }

    It 'erkennt neuen Inhalt gleicher Laenge mit zurueckgesetzter LastWriteTime auch im warmen Cache' -Skip:(-not $NtfsChangeTimeHost) {
        # Derselbe Fall wie "erkennt Payloadinhalt auch bei wiederhergestellter
        # mtime", aber mit gemerktem Eintrag: nur die ChangeTime verraet ihn.
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot, $script:Big) -Body {
            param($root, $big)
            $before = Get-VsFilesManifestStamp -Path $root
            $time = (Get-Item -LiteralPath $big).LastWriteTimeUtc
            [IO.File]::WriteAllText($big, 'DDDDDDDDDDDDDDDD')
            (Get-Item -LiteralPath $big).LastWriteTimeUtc = $time
            $calls.Clear()
            $after = Get-VsFilesManifestStamp -Path $root
            [pscustomobject]@{ Before = $before; After = $after; Calls = @($calls) }
        }
        $result.Calls | Should -Be @('PkgA/powershell/setup.bin')
        $result.After | Should -Not -Be $result.Before
        $result.After | Should -Be (Get-ReferenceStamp -Root $script:CacheRoot)
    }

    It 'erkennt eine neue LastWriteTime auch, wenn die ChangeTime stehen bliebe' {
        # Die LastWriteTime bleibt Teil des Schluessels, falls ein Dateisystem
        # oder eine Freigabe die ChangeTime nicht fortschreibt.
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot, $script:Big) -Body {
            param($root, $big)
            function Get-VsFileChangeTicks { param($Path) [DateTime]::UtcNow.AddDays(-5).Date.Ticks }
            $before = Get-VsFilesManifestStamp -Path $root
            [IO.File]::WriteAllText($big, 'EEEEEEEEEEEEEEEE')
            Set-OldTime $big -Minutes 9
            [pscustomobject]@{ Before = $before; After = (Get-VsFilesManifestStamp -Path $root) }
        }
        $result.After | Should -Not -Be $result.Before
        $result.After | Should -Be (Get-ReferenceStamp -Root $script:CacheRoot)
    }

    It 'merkt nichts, wenn die ChangeTime nicht lesbar ist, und hasht dann wie vor AL1 jeden Lauf' {
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot) -Body {
            param($root)
            function Get-VsFileChangeTicks { param($Path) 0L }
            $first = Get-VsFilesManifestStamp -Path $root
            $calls.Clear()
            $second = Get-VsFilesManifestStamp -Path $root
            [pscustomobject]@{ First = $first; Second = $second; Calls = $calls.Count; Entries = $script:VsStampHashCache.Count }
        }
        $result.Calls | Should -Be 2
        $result.Entries | Should -Be 0
        $result.Second | Should -Be $result.First
    }

    It 'meldet eine waehrend des Hashens geaenderte Datei weiter als source_changing und findet danach den neuen Stand' {
        # Kopierwerkzeuge setzen den alten Zeitstempel zurueck; die Laenge verraet
        # die Aenderung trotzdem, und der Lauf danach hasht den neuen Inhalt.
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot, $script:Big) -Body {
            param($root, $big)
            $originalInner = ${function:Get-VsStampFileHash}
            $grown = New-Object System.Collections.Generic.List[string]
            function Get-VsStampFileHash {
                param($Path, $Relative)
                $hash = & $originalInner -Path $Path -Relative $Relative
                if ($Relative -eq 'PkgA/powershell/setup.bin' -and $grown.Count -eq 0) {
                    $time = (Get-Item -LiteralPath $Path).LastWriteTimeUtc
                    [IO.File]::AppendAllText($Path, 'X')
                    (Get-Item -LiteralPath $Path).LastWriteTimeUtc = $time
                    $grown.Add($Relative)
                }
                $hash
            }
            $thrown = $null
            try { [void](Get-VsFilesManifestStamp -Path $root) } catch { $thrown = $_ }
            $calls.Clear()
            $next = Get-VsFilesManifestStamp -Path $root
            [pscustomobject]@{
                Category = if ($thrown) { Get-VsExceptionRunCategory -ErrorRecord $thrown } else { '' }
                Next = $next
                NextCalls = @($calls)
            }
        }
        $result.Category | Should -Be 'source_changing'
        $result.NextCalls | Should -Contain 'PkgA/powershell/setup.bin'
        $result.Next | Should -Be (Get-ReferenceStamp -Root $script:CacheRoot)
    }

    It 'meldet eine neue Datei waehrend des Scans auch bei warmem Cache als source_changing' {
        $late = Join-Path $script:PkgB 'spaet.txt'
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot, $late) -Body {
            param($root, $late)
            [void](Get-VsFilesManifestStamp -Path $root)
            $originalGet = ${function:Get-VsStampHashCacheEntry}
            function Get-VsStampHashCacheEntry {
                param($FullName, $Length, $Ticks, $ChangeTicks)
                if (-not (Test-Path -LiteralPath $late)) { [IO.File]::WriteAllText($late, 'spaet') }
                & $originalGet -FullName $FullName -Length $Length -Ticks $Ticks -ChangeTicks $ChangeTicks
            }
            $thrown = $null
            try { [void](Get-VsFilesManifestStamp -Path $root) } catch { $thrown = $_ }
            if ($thrown) { Get-VsExceptionRunCategory -ErrorRecord $thrown } else { '' }
        }
        $result | Should -Be 'source_changing'
    }

    It 'hasht einen Eintrag nach Ablauf der Hoechstdauer voll neu' -Skip:(-not $NtfsChangeTimeHost) {
        # Letzte Grenze gegen einen Inhaltswechsel, den weder Laenge noch beide
        # Zeitstempel zeigen (ChangeTime gezielt gesetzt): spaetestens nach
        # Ablauf wird die Datei wieder gelesen.
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot, $script:Big) -Body {
            param($root, $big)
            [void](Get-VsFilesManifestStamp -Path $root)
            $item = Get-Item -LiteralPath $big
            $entry = $script:VsStampHashCache[$item.FullName]
            $lifetimeSeconds = ($entry.ExpiresTicks - [DateTime]::UtcNow.Ticks) / [TimeSpan]::TicksPerSecond
            $calls.Clear()
            [void](Get-VsFilesManifestStamp -Path $root)
            $warmCalls = $calls.Count
            $entry.ExpiresTicks = [DateTime]::UtcNow.AddSeconds(-1).Ticks
            $calls.Clear()
            [void](Get-VsFilesManifestStamp -Path $root)
            [pscustomobject]@{
                WarmCalls = $warmCalls; ExpiredCalls = @($calls)
                MaxAge = $script:VsStampHashCacheMaxAgeSeconds; Lifetime = $lifetimeSeconds
            }
        }
        $result.WarmCalls | Should -Be 0
        $result.ExpiredCalls | Should -Be @('PkgA/powershell/setup.bin')
        $result.MaxAge | Should -BeGreaterThan 0
        # Verteilter Ablauf: zwischen der Haelfte und dem Ganzen der Hoechstdauer.
        $result.Lifetime | Should -BeGreaterThan ($result.MaxAge / 2 - 60)
        $result.Lifetime | Should -BeLessOrEqual $result.MaxAge
    }

    It 'verteilt den Ablauf der Eintraege, damit kein einzelner Lauf alles neu hasht' -Skip:(-not $NtfsChangeTimeHost) {
        # Verfielen alle Eintraege gleichzeitig, dauerte dieser eine Lauf so lange
        # wie frueher jeder und laege hinter der Meldefrist des Portals, die sich
        # nach dem kurzen letzten Lauf richtet. Bei gleichverteiltem Ablauf in
        # [0,5; 1] liegt mit 20 Dateien praktisch sicher einer unter 0,9.
        $many = Join-Path $script:CacheRoot 'PkgC'
        New-Item -ItemType Directory -Force -Path $many | Out-Null
        foreach ($k in 1..20) {
            $path = Join-Path $many ('f{0:D2}.txt' -f $k)
            [IO.File]::WriteAllText($path, ('x' * $k))
            Set-OldTime $path
        }
        $result = Invoke-StampCacheCase -Arguments @($many) -Body {
            param($root)
            [void](Get-VsFilesManifestStamp -Path $root)
            $now = [DateTime]::UtcNow.Ticks
            [pscustomobject]@{
                MaxAge = $script:VsStampHashCacheMaxAgeSeconds
                Lifetimes = @($script:VsStampHashCache.Values | ForEach-Object { ($_.ExpiresTicks - $now) / [TimeSpan]::TicksPerSecond })
            }
        }
        $result.Lifetimes.Count | Should -Be 20
        ($result.Lifetimes | Measure-Object -Minimum).Minimum | Should -BeLessThan ($result.MaxAge * 0.9)
        ($result.Lifetimes | Measure-Object -Maximum).Maximum | Should -BeLessOrEqual $result.MaxAge
    }

    It 'nutzt den Cache auch fuer den Vorlagenbaum und erkennt dort Aenderungen' -Skip:(-not $NtfsChangeTimeHost) {
        $template = Join-Path $TestDrive ('tpl-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path (Join-Path $template 'reporting') | Out-Null
        $wrapper = Join-Path $template 'install.ps1'
        [IO.File]::WriteAllText($wrapper, 'exit 0')
        Set-OldTime $wrapper
        $result = Invoke-StampCacheCase -Arguments @($script:CacheRoot, $template, $wrapper) -Body {
            param($root, $template, $wrapper)
            $cold = Get-VsFilesManifestStamp -Path $root -TemplatePath $template
            $calls.Clear()
            $warm = Get-VsFilesManifestStamp -Path $root -TemplatePath $template
            $warmCalls = $calls.Count
            [IO.File]::WriteAllText($wrapper, 'exit 2')
            Set-OldTime $wrapper -Minutes 7
            $changed = Get-VsFilesManifestStamp -Path $root -TemplatePath $template
            Clear-VsStampHashCache
            $recold = Get-VsFilesManifestStamp -Path $root -TemplatePath $template
            [pscustomobject]@{ Cold = $cold; Warm = $warm; WarmCalls = $warmCalls; Changed = $changed; Recold = $recold }
        }
        $result.WarmCalls | Should -Be 0
        $result.Warm | Should -Be $result.Cold
        $result.Changed | Should -Not -Be $result.Cold
        $result.Recold | Should -Be $result.Changed
    }
}

Describe 'Installer: die vier Aufgaben ueberleben ihren eigenen Neustartzaehler' {
    BeforeAll {
        $script:InstallerText = Get-Content -Path $script:Installer -Raw
    }

    It 'die Aufgaben starten ohne Profil' {
        # SYSTEM kann ein AllUsersAllHosts-Profil haben: Fremdcode im Sync-Prozess,
        # der Kodierung, PSModulePath oder $ErrorActionPreference verstellt.
        #
        # Die Schalter selbst stehen seit E7 in $script:VsPowerShellArgs
        # (VirtuSphere-Common.ps1), weil drei weitere Aufrufstellen sie nicht
        # setzten. Was in der Konstante steht und dass JEDE powershell.exe-Zeile
        # im Baum sie traegt, pinnt die Describe
        # "Jede powershell.exe-Aufrufstelle laeuft ohne Profil und nicht
        # interaktiv" in ErrorPaths; hier bleibt die Frage, ob die Aufgabe ihre
        # Kommandozeile von dort bezieht.
        $script:InstallerText | Should -Match "New-ScheduledTaskAction[^\r\n]*(-NoProfile|VsPowerShellArgs)"
    }

    It 'jede Aufgabe hat zwei Trigger: Systemstart und Wiederholung' {
        # -AtStartup allein hiess: nach -RestartCount 3 ist die Aufgabe bis zum
        # naechsten Reboot tot, und ein MECM-Server bootet selten. Der Ausfall
        # sieht dann aus wie eine stille Integration.
        $ast = Get-Ast -Path $script:Installer
        $triggers = $ast.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $n.Left.Extent.Text -eq '$triggers'
        }, $true) | Select-Object -First 1
        $triggers | Should -Not -BeNullOrEmpty

        $definition = $triggers.Right.Extent.Text
        $definition | Should -Match '-AtStartup'
        $definition | Should -Match '-RepetitionInterval'

        # Und die Definition benutzt sie auch, nicht nur einen davon.
        $script:InstallerText | Should -Match 'New-ScheduledTask[^\r\n]*-Trigger \$triggers'
    }

    It 'IgnoreNew bleibt, weil der zweite Trigger sonst doppelt startet' {
        $script:InstallerText | Should -Match '-MultipleInstances IgnoreNew'
    }

    It 'Trigger werden deaktiviert und laufende Aufgaben vor dem Live-Austausch beendet' {
        # Ein Re-Run, der die .ps1 unter einer laufenden Instanz austauscht, laesst
        # diese mit dem alten dot-gesourcten Common weiterlaufen, waehrend die
        # neue Registry-Konfiguration schon da ist. Der stuendliche Trigger muss
        # vor dem Stop deaktiviert sein, damit im Stop/Move-Fenster kein neuer
        # Lauf startet. Das vorbereitende Staging darf vorher stattfinden; erst
        # der Move ins Live-Verzeichnis muss nach Disable und Stop kommen.
        $lines = Get-Content -Path $script:Installer
        $disableLine = ($lines | Select-String -Pattern 'Disable-ScheduledTask' | Select-Object -First 1).LineNumber
        $stopLine = ($lines | Select-String -Pattern 'Stop-ScheduledTask' | Select-Object -First 1).LineNumber
        $moveLine = ($lines | Select-String -Pattern 'Move-Item -Path \(Join-Path \$installStage' | Select-Object -First 1).LineNumber

        $disableLine | Should -Not -BeNullOrEmpty
        $stopLine | Should -Not -BeNullOrEmpty
        $moveLine | Should -Not -BeNullOrEmpty
        $disableLine | Should -BeLessThan $stopLine
        $stopLine | Should -BeLessThan $moveLine
        ($lines -join "`n") | Should -Match 'konnte vor dem sicheren Skriptaustausch nicht deaktiviert und beendet werden'
    }
}

Describe 'Installer A11: gemeinsame Aktivierungs- und Rollbackgrenze' {
    BeforeAll {
        $script:A11Text = Get-Content -Path $script:Installer -Raw
        $script:A11Lines = Get-Content -Path $script:Installer
    }

    It 'serialisiert konkurrierende Installer und akzeptiert nur den festen lokalen Installationspfad' {
        $script:A11Text | Should -Match "Global\\VirtuSphere\.MECMInstaller"
        $script:A11Text | Should -Match 'Assert-VsOwnedInstallDirectory'
        $script:A11Text | Should -Match "StringComparison\]::OrdinalIgnoreCase"
        $script:A11Text | Should -Match 'FileAttributes\]::ReparsePoint'
    }

    It 'sichert Registrywerte mit Typ und ACL sowie Task-XML und Laufzustand vor dem ersten Write' {
        $registrySnapshot = ($script:A11Lines | Select-String -SimpleMatch '$registryRollback = New-VsRegistryRollbackSnapshot').LineNumber
        $taskSnapshot = ($script:A11Lines | Select-String -SimpleMatch '$taskRollbacks = @(New-VsTaskRollbackSnapshots').LineNumber
        $registryWrite = ($script:A11Lines | Select-String -SimpleMatch "Write-Step 'Lege Registry-Schluessel").LineNumber
        $registrySnapshot | Should -BeLessThan $registryWrite
        $taskSnapshot | Should -BeLessThan $registryWrite
        $script:A11Text | Should -Match 'GetValueKind'
        $script:A11Text | Should -Match '\$acl = \$key\.GetAccessControl\(\)'
        $script:A11Text | Should -Match 'Export-ScheduledTask'
        $script:A11Text | Should -Match 'WasRunning'
    }

    It 'haelt den Alt-Dateisatz bis nach Registrymarker und Aufgabenstart rollbackfaehig' {
        $backupCreate = ($script:A11Lines | Select-String -SimpleMatch "New-Item -ItemType Directory -Path `$installBackup").LineNumber
        $marker = ($script:A11Lines | Select-String -SimpleMatch "New-ItemProperty -Path `$registryPath -Name 'SetupCompleted'").LineNumber
        $successCleanup = ($script:A11Lines | Select-String -SimpleMatch "Remove-Item -LiteralPath `$installBackup -Recurse -Force -ErrorAction Stop").LineNumber | Select-Object -First 1
        $backupCreate | Should -BeLessThan $marker
        $successCleanup | Should -BeGreaterThan $marker
        $script:A11Text | Should -Match 'ActivatedFiles'
    }

    It 'stoppt neue Prozesse vor dem Datei-Rollback und startet alte Tasks nur nach vollstaendigem Rueckfall' {
        $restore = [regex]::Match($script:A11Text, '(?s)function Restore-VsInstallTransaction \{.*?^\}', [Text.RegularExpressions.RegexOptions]::Multiline).Value
        $disable = $restore.IndexOf('Disable-ScheduledTask')
        $wait = $restore.IndexOf('Wait-VsScheduledScriptStopped')
        $fileRestore = $restore.IndexOf('foreach ($name in $ActivatedFiles.ToArray())')
        $taskStart = $restore.IndexOf('Start-ScheduledTask')
        $disable | Should -BeGreaterThan -1
        $wait | Should -BeGreaterThan $disable
        $fileRestore | Should -BeGreaterThan $wait
        $taskStart | Should -BeGreaterThan $fileRestore
        $restore | Should -Match '\$quiesced -and \$filesRestored -and \$registryRestored'
        $restore | Should -Match 'Aufgaben bleiben deaktiviert'
    }

    It 'stellt exakte Registrywerte und alte Aufgaben wieder her und entfernt nur neu angelegte eigene Tasks' {
        $script:A11Text | Should -Match 'Remove-ItemProperty -LiteralPath \$registryPath'
        $script:A11Text | Should -Match 'New-ItemProperty -Path \$registryPath -Name \$value\.Name.*-PropertyType \$value\.Kind.*-ErrorAction Stop'
        $script:A11Text | Should -Match 'Set-VsRegistrySecurityDescriptor -Path \$registryPath -Acl \$RegistrySnapshot\.Acl'
        $script:A11Text | Should -Match 'Register-ScheduledTask -TaskName \$snapshot\.Name -Xml \$snapshot\.Xml -Force -ErrorAction Stop'
        $script:A11Text | Should -Match 'Unregister-ScheduledTask -TaskName \$snapshot\.Name -Confirm:\$false -ErrorAction Stop'
    }
}

Describe 'Installer U09: Package_Vorlage teilt Stage-, Hash- und Rollbackgrenze' {
    BeforeAll {
        $script:U09InstallerText = Get-Content -Path $script:Installer -Raw
        $script:U09InstallerLines = Get-Content -Path $script:Installer
    }

    It 'verlangt install.ps1 und config.json vor der ersten Taskmutation' {
        $required = ($script:U09InstallerLines | Select-String -SimpleMatch '$requiredTemplateFiles = @(''install.ps1'', ''config.json'')').LineNumber
        $disable = ($script:U09InstallerLines | Select-String -SimpleMatch '$taskMutationStarted = $true').LineNumber
        $required | Should -Not -BeNullOrEmpty
        $required | Should -BeLessThan $disable
    }

    It 'staged die Vorlage als eindeutigen Geschwisterpfad auf dem PackagesRoot-Volume und prueft jeden Dateiinhalt' {
        $script:U09InstallerText | Should -Match "Join-Path \`$PackagesRoot \('\.virtusphere-template-stage-'"
        $script:U09InstallerText | Should -Not -Match "Join-Path \`$installStage 'Package_Vorlage'"
        $script:U09InstallerText | Should -Match 'Get-FileHash -Algorithm SHA256 -LiteralPath \$source\.FullName'
        $script:U09InstallerText | Should -Match 'Get-FileHash -Algorithm SHA256 -LiteralPath \$staged'
        $script:U09InstallerText | Should -Match 'templateDirectoryManifest'
    }

    It 'aktiviert die Vorlage ueber Backup und verifiziert den vollstaendigen Live-Datei- und Verzeichnissatz' {
        $backup = $script:U09InstallerText.IndexOf('Move-Item -LiteralPath $templateDest -Destination $templateBackup')
        $activate = $script:U09InstallerText.IndexOf('Move-Item -LiteralPath $templateStage -Destination $templateDest')
        $verify = $script:U09InstallerText.IndexOf("throw 'Aktivierte Paketvorlage enthaelt nicht den vollstaendigen geprueften Dateisatz.'")
        $backup | Should -BeGreaterThan -1
        $activate | Should -BeGreaterThan $backup
        $verify | Should -BeGreaterThan $activate
        $script:U09InstallerText | Should -Not -Match "Copy-Item -Path \(Join-Path \`$templateSource '\*'\)"
    }

    It 'stellt das alte Template vor einem Aufgabenrestart wieder her und behaelt unvollstaendigen Rollback sichtbar' {
        $restore = [regex]::Match($script:U09InstallerText, '(?s)function Restore-VsInstallTransaction \{.*?^\}', [Text.RegularExpressions.RegexOptions]::Multiline).Value
        $removeNew = $restore.IndexOf('Remove-Item -LiteralPath $TemplateDestination -Recurse')
        $restoreOld = $restore.IndexOf('Move-Item -LiteralPath $TemplateBackupPath -Destination $TemplateDestination')
        $taskStart = $restore.IndexOf('Start-ScheduledTask')
        $removeNew | Should -BeGreaterThan -1
        $restoreOld | Should -BeGreaterThan $removeNew
        $taskStart | Should -BeGreaterThan $restoreOld
        $restore | Should -Match '\$quiesced -and \$filesRestored -and \$registryRestored'
    }
}

Describe 'Installer: ein Re-Run ohne Parameter aendert keinen eingestellten Wert' {
    It 'bietet einen parameterfreien und nichtinteraktiven Upgrade-Modus fuer eine bestehende Konfiguration' {
        $script:InstallerText | Should -Match 'CmdletBinding\(DefaultParameterSetName = ''Install''\)'
        $script:InstallerText | Should -Match 'Parameter\(Mandatory, ParameterSetName = ''Upgrade''\)\]\[switch\]\$Upgrade'
        $script:InstallerText | Should -Match 'Parameter\(Mandatory, ParameterSetName = ''Install''\)\]\[string\]\$WebApi'
        $script:InstallerText | Should -Match 'Parameter\(Mandatory, ParameterSetName = ''Install''\)\]\[string\]\$PackagesShare'
        $script:InstallerText | Should -Match 'if \(\$Upgrade\) \{'
        $script:InstallerText | Should -Match '} elseif \(-not \$PSBoundParameters\.ContainsKey\(''ReportToken''\)\) \{'
        $script:InstallerText | Should -Match 'WebApi\s*=\s*''VirtuSphere_WebAPI'''
        $script:InstallerText | Should -Match 'PackagesShare\s*=\s*''PackagesShare'''
        $script:InstallerText | Should -Match 'Upgrade verwendet die vorhandene Registry-Konfiguration ohne interaktive Eingabe'
    }

    It 'trennt Upgrade und Konfigurationsparameter in den echten PowerShell-Parametersaetzen' {
        $command = Get-Command -Name $script:Installer -ErrorAction Stop
        $installSet = @($command.ParameterSets | Where-Object Name -eq 'Install')
        $upgradeSet = @($command.ParameterSets | Where-Object Name -eq 'Upgrade')

        $installSet.Count | Should -Be 1
        $upgradeSet.Count | Should -Be 1
        $installSet[0].IsDefault | Should -BeTrue
        @($installSet[0].Parameters.Name) | Should -Contain 'WebApi'
        @($installSet[0].Parameters.Name) | Should -Contain 'PackagesShare'
        @($upgradeSet[0].Parameters.Name) | Should -Contain 'Upgrade'
        @($upgradeSet[0].Parameters.Name) | Should -Not -Contain 'WebApi'
        @($upgradeSet[0].Parameters.Name) | Should -Not -Contain 'PackagesShare'
        @($upgradeSet[0].Parameters.Name) | Should -Not -Contain 'ReportToken'
    }

    BeforeAll {
        $script:InstallerAst = Get-Ast -Path $script:Installer

        # Die Schluessel der $settings-Hashtable, also alles, was der Installer in
        # die Registry schreibt.
        function Get-SettingsKeys {
            $assignment = $script:InstallerAst.FindAll({ param($n)
                $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                $n.Left.Extent.Text -eq '$settings' -and
                $n.Right.Expression -is [System.Management.Automation.Language.HashtableAst]
            }, $true) | Select-Object -First 1
            $assignment.Right.Expression.KeyValuePairs | ForEach-Object { $_.Item1.Extent.Text }
        }

        # Die Schluessel des zentralen Resolver-Aufrufs: Parameter -> Setting.
        function Get-PreservedMap {
            $assignment = $script:InstallerAst.FindAll({ param($n)
                $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                $n.Left.Extent.Text -eq '$textSettingMap'
            }, $true) | Select-Object -First 1
            $map = @{}
            foreach ($pair in $assignment.Right.Expression.KeyValuePairs) {
                $parameterName = $pair.Item1.Extent.Text
                if ($parameterName -eq 'ProviderMachine') { continue } # eigene Clear-/Omit-Semantik
                $map[$parameterName] = $pair.Item2.Extent.Text.Trim("'")
            }
            $map['ReportToken'] = 'ReportToken' # interaktive Quelle, derselbe Resolver
            $map
        }

        function Get-InstallerParameterNames {
            $script:InstallerAst.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }
        }

        # Werte, die einen Re-Run bewusst NICHT ueberleben muessen, jeder mit dem
        # Grund. Zwei Tests lesen diese Liste, in beide Richtungen.
        $script:ReRunExempt = @{
            'LogRoot'              = 'aus PackagesRoot abgeleitet, kein eigener Parameter'
            'MECM_SiteCode'        = 'wird erkannt, nicht eingestellt'
            'MECM_ProviderMachine' = 'hat seine eigene Erhaltung vor der Tabelle'
            'InstalledBuild'       = 'Build des gerade installierten Pakets, gehoert zu jedem Lauf neu'
            'InstalledBuildDate'   = 'Commitdatum des gerade installierten Pakets, gehoert zu jedem Lauf neu'
        }
    }

    It 'ein ausdruecklich leerer ReportToken loescht ihn' {
        # Der zentrale Resolver erhaelt die Herkunft explizit. Dadurch kann eine
        # interaktive Eingabe nicht mehr von einer spaeteren Erhaltungsschleife
        # ueberschrieben werden und ein gebundenes Leer bleibt "cleared".
        $resolution = @($script:InstallerAst.FindAll({
            param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                      $n.Left.Extent.Text -eq '$tokenResolution'
        }, $true))
        $resolution.Count | Should -Be 1
        $resolution[0].Extent.Text | Should -Match 'Resolve-VsInstallerSetting'
        $resolution[0].Extent.Text | Should -Match 'PSBoundParameters'
        $resolution[0].Extent.Text | Should -Match 'ExplicitEmptyClears'
        $resolution[0].Extent.Text | Should -Match 'InteractiveEmptyKeepsExisting'

        # Dieselbe Frage an der interaktiven Abfrage: -ReportToken '' fiel dort
        # in den Read-Host, obwohl der Aufrufer den Parameter genannt hat.
        # Hier die Bedingung selbst filtern: das innerste if um den Read-Host
        # ist [Environment]::UserInteractive und beantwortet eine andere Frage.
        $promptConditions = @($script:InstallerAst.FindAll({
            param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and
                      $n.Extent.Text -match 'Read-Host' -and
                      @($n.Clauses | Where-Object {
                          $_.Item1.Extent.Text -match 'PSBoundParameters' -and
                          $_.Item1.Extent.Text -match 'ReportToken'
                      }).Count -gt 0
        }, $true) | ForEach-Object {
            $_.Clauses | Where-Object {
                $_.Item1.Extent.Text -match 'PSBoundParameters' -and
                $_.Item1.Extent.Text -match 'ReportToken'
            } | ForEach-Object { $_.Item1.Extent.Text }
        })
        $promptConditions.Count | Should -BeGreaterThan 0 -Because 'sonst prueft dieser Test die falsche Stelle'
        $promptConditions[0] | Should -Match 'PSBoundParameters'
    }

    It 'der Kommentar zum ReportToken behauptet nichts, was der Code nicht haelt' {
        # AU6 (E8): dort stand, ein leeres '' leere den Token, als es nicht
        # stimmte. Der Satz lief ueber zwei Kommentarzeilen, deshalb zusammengezogen.
        $tokens = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($script:InstallerAst.Extent.Text, [ref]$tokens, [ref]$null)
        $comments = @($tokens | Where-Object { [string]$_.Kind -eq 'Comment' } | ForEach-Object { $_.Text -replace '^\s*#\s?', '' })
        $flat = (($comments -join ' ') -replace '\s+', ' ')
        $flat | Should -Match 'ReportToken' -Because 'ohne Fundstelle prueft dieser Test nichts'
        $flat | Should -Not -Match "Ausdruecklich '' uebergeben leert ihn weiterhin"
    }

    It 'die Loeschung des Tokens steht im Log' {
        # Ein still verschwindender Rueckkanal ist der Fehler, den die
        # Erhaltungslogik urspruenglich behoben hat: auch die GEWOLLTE Loeschung
        # muss sichtbar sein. Kein Blocker, weil sie eine Bedienhandlung ist.
        $text = Get-Content -Path $script:Installer -Raw
        $text | Should -Match "(?i)Rueckkanal-Token wird GELOESCHT"
        $text | Should -Match "(?s)Rueckkanal-Token wird GELOESCHT[^\r\n]*"
        # Nie der Wert selbst.
        $text | Should -Not -Match '(?i)Token[^\r\n]{0,40}\{0\}[^\r\n]{0,40}-f \$ReportToken'
    }

    It 'der Autoimporter verspricht keine Deinstallation, die es nicht gibt' {
        # 'cmd.exe /s' als UninstallCommand: /s wirkt nur hinter /c oder /k,
        # beides fehlte. Uebrig blieb eine Shell, die nichts liest und mit 0
        # endet, also eine erfolgreich gemeldete Deinstallation, die nichts
        # entfernt hat. Ausgeloest wurde sie von nichts, aber ein Feld, das eine
        # Zusage macht, die das System nicht haelt, gehoert nicht in einen
        # Deployment-Type. Eine echte Deinstallation waere eine Funktion mit
        # eigener Vorlage und eigenem Vertrag.
        $text = Get-Content -Path $script:Importer -Raw
        $text | Should -Not -Match '(?i)UninstallCommand\s*='
        # Der Test darf nicht daran haengen, dass die Datei irgendwo 'cmd.exe'
        # nennt: geprueft wird die Zuweisung, und dass $dtParams noch da ist.
        $text | Should -Match '\$dtParams\s*=\s*@\{'
    }

    It 'A14a fuehrt removeOldVersion nur ueber den revalidierten Plan und in sicherer Reihenfolge aus' {
        $text = Get-Content -Path $script:Importer -Raw
        $text | Should -Match 'cleanupRequestedProducts\.Add'
        $text | Should -Match 'Get-VsPackageRetirementPlan'
        $text | Should -Match 'Invoke-VsPackageRetirementPlan -ApprovedPlan \$approvedPlan -CurrentPlan \$currentPlan'
        $text | Should -Match 'Remove-CMApplicationDeployment -DeploymentId'
        $text | Should -Match 'Remove-CMApplication -Id'
        $text | Should -Match 'Remove-CMCollection -Id'
        $text | Should -Match 'Remove-VsPackageContentTracking -ApplicationName \$item\.Name; Remove-CMApplication' -Because 'ein Fehler beim Tracking-Cleanup darf nicht erst nach bereits geloeschter Application sichtbar werden'
        $text | Should -Match 'SMS_CollectionDependencies'
        $text | Should -Match 'NumberOfDependentTS'
        $text | Should -Match 'ContentState = \$\(if \(\$effectiveRequestConfirmed\) \{ ''requested'' \}'
        $text | Should -Not -Match 'DistributionEvidenceSafe'
        $text | Should -Match 'DeploymentReady = \$replacementDeploymentReady'
        (Get-Content -Path $script:MecmCommon -Raw) | Should -Match "replacementDistributionState -notin @\('failed', 'in_progress', 'succeeded'\)"
    }

    It 'jeder erhaltene Settingname ist ein echter Installer-Parameter' {
        $parameters = @(Get-InstallerParameterNames)
        foreach ($entry in (Get-PreservedMap).GetEnumerator()) {
            $parameters | Should -Contain $entry.Key
        }
    }

    It 'jeder erhaltene Settingname wird auch geschrieben' {
        # Sonst liest die Erhaltungsschleife einen Registry-Wert, den niemand
        # anlegt, und behaelt still nichts.
        $keys = @(Get-SettingsKeys)
        foreach ($entry in (Get-PreservedMap).GetEnumerator()) {
            $keys | Should -Contain $entry.Value
        }
    }

    It 'jeder erhaltene Settingname kommt bei Get-VsConfig zurueck' {
        # Die Schleife liest ihn per $existingConfig.$settingName; ein Name, den
        # Get-VsConfig nicht kennt, wuerde einen leeren Wert behalten.
        $commonText = Get-Content -Path $script:MecmCommon -Raw
        foreach ($entry in (Get-PreservedMap).GetEnumerator()) {
            $commonText | Should -Match ([regex]::Escape($entry.Value)) -Because ("Get-VsConfig kennt '{0}' nicht" -f $entry.Value)
        }
    }

    It 'jeder geschriebene Wert ist entweder erhalten oder begruendet ausgenommen' {
        # Der Walk ueber die Tabelle statt einer festen Liste: ein kuenftiger
        # fuenfter Textwert faellt hier auf, statt still bei jedem Skript-Update
        # auf seinen Standard zurueckzufallen.
        $preserved = (Get-PreservedMap).Values

        foreach ($key in (Get-SettingsKeys)) {
            if ($key -like '*IntervalSeconds') { continue }   # eigene Schleife, eigener Test
            if ($preserved -contains $key) { continue }
            $script:ReRunExempt.ContainsKey($key) |
                Should -BeTrue -Because ("'{0}' ueberlebt einen Re-Run nicht und steht auch nicht mit Grund in der Ausnahmeliste" -f $key)
        }
    }

    It 'die Ausnahmeliste nennt keinen Wert, den der Installer nicht mehr schreibt' {
        # Andersrum gelesen: eine Ausnahme, die ins Leere zeigt, deckt kuenftig
        # den falschen Schluessel. Zwei der fuenf werden bedingt geschrieben und
        # stehen deshalb nicht in der Hashtable-Literalform.
        $keys = @(Get-SettingsKeys)
        $text = Get-Content -Path $script:Installer -Raw

        foreach ($name in $script:ReRunExempt.Keys) {
            $written = ($keys -contains $name) -or
                ($text -match ("\`$settings\['{0}'\]\s*=" -f [regex]::Escape($name)))
            $written | Should -BeTrue -Because ("'{0}' wird nicht mehr geschrieben, die Ausnahme zeigt ins Leere" -f $name)
        }
    }
}


# Die Paketvorlage ist der Zwilling von Read-VsPackageConfig auf der Clientseite:
# sie wird einzeln in den Paketordner kopiert und sieht VirtuSphere-Common.ps1
# nie (ADR-0029). Genau deshalb muss ein Test die beiden Pflichtfeldlisten
# gegeneinander halten, statt sie zu einer Datei zusammenzuziehen.
Describe 'Package_Vorlage: config.json wird vor der ersten Skriptausfuehrung geprueft' {

    BeforeAll {
        $script:Template = Join-Path (Join-Path $script:PsRoot 'Package_Vorlage') 'install.ps1'
        $script:TemplateAst = Get-Ast -Path $script:Template
        $script:TemplateText = Get-Content -Raw -Path $script:Template

        # Pflichtfelder des Wrappers: jede if-Anweisung mit exit, deren Bedingung
        # ein Feld von $config liest oder eine Variable prueft, der ein Feld von
        # $config zugewiesen wurde ($ErrorAction = $config.ErrorAction).
        function Get-WrapperConfigFields {
            param([string]$Path)
            $ast = Get-Ast -Path $Path
            $fields = New-Object System.Collections.Generic.List[string]
            $guardNames = New-Object System.Collections.Generic.List[string]
            $guards = @($ast.FindAll({ param($n)
                $n -is [System.Management.Automation.Language.IfStatementAst] -and
                @($n.Clauses[0].Item2.FindAll({ param($m) $m -is [System.Management.Automation.Language.ExitStatementAst] }, $true)).Count -gt 0
            }, $true))
            foreach ($guard in $guards) {
                $condition = $guard.Clauses[0].Item1
                foreach ($member in @($condition.FindAll({ param($m)
                    $m -is [System.Management.Automation.Language.MemberExpressionAst] -and
                    $m.Expression -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $m.Expression.VariablePath.UserPath -eq 'config'
                }, $true))) { $fields.Add([string]$member.Member.Value) }
                foreach ($variable in @($condition.FindAll({ param($m) $m -is [System.Management.Automation.Language.VariableExpressionAst] }, $true))) {
                    $guardNames.Add([string]$variable.VariablePath.UserPath)
                }
            }
            foreach ($assignment in @($ast.FindAll({ param($n)
                $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
                $guardNames.Contains([string]$n.Left.VariablePath.UserPath)
            }, $true))) {
                foreach ($member in @($assignment.Right.FindAll({ param($m)
                    $m -is [System.Management.Automation.Language.MemberExpressionAst] -and
                    $m.Expression -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $m.Expression.VariablePath.UserPath -eq 'config'
                }, $true))) { $fields.Add([string]$member.Member.Value) }
            }
            return @($fields | Sort-Object -Unique)
        }

        # Pflichtfelder von Read-VsPackageConfig: jede if-Anweisung in der Funktion,
        # die $null zurueckgibt, und die cfg-Felder in ihrer Bedingung.
        function Get-ServerConfigFields {
            param([string]$Path, [string]$FunctionName)
            $ast = Get-Ast -Path $Path
            $function = @($ast.FindAll({ param($n)
                $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $FunctionName
            }, $true))
            if ($function.Count -ne 1) { throw "Funktion $FunctionName ist nicht eindeutig." }
            $fields = New-Object System.Collections.Generic.List[string]
            $guardNames = New-Object System.Collections.Generic.List[string]
            $cfgMembers = { param($node) @($node.FindAll({ param($m)
                $m -is [System.Management.Automation.Language.MemberExpressionAst] -and
                $m.Expression -is [System.Management.Automation.Language.VariableExpressionAst] -and
                $m.Expression.VariablePath.UserPath -eq 'cfg'
            }, $true)) | ForEach-Object { [string]$_.Member.Value } }
            $variables = { param($node) @($node.FindAll({ param($m)
                $m -is [System.Management.Automation.Language.VariableExpressionAst] -and
                $m.VariablePath.UserPath -notin @('cfg', '_', 'null', 'true', 'false')
            }, $true)) | ForEach-Object { [string]$_.VariablePath.UserPath } }
            foreach ($guard in @($function[0].Body.FindAll({ param($n)
                $n -is [System.Management.Automation.Language.IfStatementAst] -and
                $n.Clauses[0].Item2.Extent.Text -match '(?m)^\s*return \$null\s*$'
            }, $true))) {
                foreach ($field in @(& $cfgMembers $guard.Clauses[0].Item1)) { $fields.Add($field) }
                foreach ($name in @(& $variables $guard.Clauses[0].Item1)) { if (-not $guardNames.Contains($name)) { $guardNames.Add($name) } }
            }
            # Wie beim Wrapper zaehlt auch ein Feld, das ueber Hilfsvariablen in
            # die Bedingung kommt ($canonical <- $behavior <- $cfg.X, H01-3).
            # Bis zum Fixpunkt, weil der Server zwei Stufen braucht.
            $assignments = @($function[0].Body.FindAll({ param($n)
                $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                $n.Left -is [System.Management.Automation.Language.VariableExpressionAst]
            }, $true))
            do {
                $before = $guardNames.Count
                foreach ($assignment in $assignments) {
                    if (-not $guardNames.Contains([string]$assignment.Left.VariablePath.UserPath)) { continue }
                    foreach ($field in @(& $cfgMembers $assignment.Right)) { $fields.Add($field) }
                    foreach ($name in @(& $variables $assignment.Right)) { if (-not $guardNames.Contains($name)) { $guardNames.Add($name) } }
                }
            } while ($guardNames.Count -gt $before)
            return @($fields | Sort-Object -Unique)
        }
    }

    It 'bricht ab, bevor das erste Teilskript laeuft' {
        # Ohne Guard lief das Skript mit $config = $null weiter: der
        # Registry-Pfad wurde zu "...\Packages\-", und alle Teilskripte liefen
        # trotzdem als SYSTEM. MECM faengt das erst ueber die nicht erfuellte
        # Detection ab, also nach der Ausfuehrung.
        $payloadLoops = @($script:TemplateAst.FindAll({
            param($n)
            $n -is [System.Management.Automation.Language.ForEachStatementAst] -and
                $n.Extent.Text -match '^foreach\s*\(\s*\$scriptFile\s+in\s+\$dir_script\s*\)'
        }, $true))
        $payloadLoops.Count | Should -Be 1 -Because 'nur die Teilskript-Schleife ist die fachliche Ausfuehrungsgrenze'
        $firstLoop = $payloadLoops[0].Extent.StartOffset

        $exitsBefore = @($script:TemplateAst.FindAll({
            param($n) $n -is [System.Management.Automation.Language.ExitStatementAst]
        }, $true) | Where-Object { $_.Extent.StartOffset -lt $firstLoop })
        $exitsBefore.Count | Should -BeGreaterThan 0
    }

    It 'jede Ablehnung von config.json beendet das Skript in ihrem eigenen Block' {
        # AU6 (E5): die Zaehlung oben bleibt gruen, solange irgendeine Ablehnung
        # beendet. Hier zaehlt jede Meldung "Installation abgebrochen" einzeln.
        $refusals = @($script:TemplateAst.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.CommandAst] -and
            $n.GetCommandName() -eq 'Write-Host' -and $n.Extent.Text -match 'Installation abgebrochen\.'
        }, $true))
        $refusals.Count | Should -BeGreaterThan 3 -Because 'fehlende Datei, kaputtes JSON, Pflichtfelder, ErrorAction und InstallationBehaviorType'
        foreach ($refusal in $refusals) {
            $block = $refusal.Parent
            while ($block -and $block -isnot [System.Management.Automation.Language.StatementBlockAst]) { $block = $block.Parent }
            $last = @($block.Statements)[-1]
            ($last -is [System.Management.Automation.Language.ExitStatementAst] -and $last.Extent.Text -match '^exit\s+1$') |
                Should -BeTrue -Because ('Zeile {0}: {1}' -f $refusal.Extent.StartLineNumber, $refusal.Extent.Text)
        }
    }

    It 'laeuft unter Set-StrictMode' {
        # Als einzige Datei im Baum lief sie ohne. Sie startet fremde Skripte
        # als SYSTEM; ein stilles $null entscheidet hier ueber Registry-Zweig
        # und Detection-Wert.
        $script:TemplateText | Should -Match 'Set-StrictMode -Version 1\.0'
    }

    It 'liest die Datei erst nach einem Test-Path und faengt kaputtes JSON ab' {
        $script:TemplateText | Should -Match 'Test-Path \$configPath'
        $script:TemplateText | Should -Match '(?s)try\s*\{[^}]*ConvertFrom-Json.*?\}\s*catch'
    }

    It 'fuehrt die Erfolgscodeliste genau einmal' {
        # Sie stand doppelt: einmal als Kommentar, einmal als vierfache
        # -eq-Kette. Ueber den AST gezaehlt, damit der erklaerende Kommentar
        # nicht mitzaehlt.
        $literals = @($script:TemplateAst.FindAll({
            param($n) $n -is [System.Management.Automation.Language.ConstantExpressionAst] -and
                      $n.Value -is [int] -and $n.Value -eq 1707
        }, $true))
        $literals.Count | Should -Be 1 -Because '1707 kommt nur in der Erfolgscodeliste vor'
        $script:TemplateText | Should -Match '\$successExitCodes\s+-contains\s+\$childExitCode'
    }

    It 'kann einen Neustartcode an MECM weiterreichen' {
        # 3010 und 1641 wurden auf "Erfolg" eingeebnet und der Wrapper endete
        # mit 0, obwohl der Deployment-Type auf BasedOnExitCode steht: das
        # Neustartverhalten war konfiguriert und unerreichbar gemacht.
        $exits = @($script:TemplateAst.FindAll({
            param($n) $n -is [System.Management.Automation.Language.ExitStatementAst]
        }, $true) | Where-Object { $_.Extent.Text -match 'rebootCode' })
        $exits.Count | Should -BeGreaterThan 0

        # Rangfolge: der Fehlschlag wird VOR dem Neustartcode geprueft, sonst
        # meldet ein Paket "bitte neu starten" statt "hat nicht funktioniert".
        $script:TemplateText | Should -Match '(?s)-not \$Fullsuccess.*?exit 1.*?\$rebootCode -ne 0.*?exit \$rebootCode'
        # 1641 vor 3010: dort ist der Neustart bereits eingeleitet, und MECM
        # darf keinen zweiten planen.
        $script:TemplateText | Should -Match '\$rebootExitCodes\s*=\s*@\(1641,\s*3010\)'
    }

    It 'merkt keinen Neustartcode fuer ein uebersprungenes Teilskript' {
        # Sonst forderte ein Paket, das beim ersten Lauf 3010 lieferte und beim
        # zweiten den Skip-Zweig nimmt, bei jedem Lauf erneut einen Neustart.
        $ifs = @($script:TemplateAst.FindAll({
            param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and
                      $n.Extent.Text -match 'bereits erfolgreich ausgefuehrt'
        }, $true) | Sort-Object { $_.Extent.Text.Length })
        $ifs.Count | Should -BeGreaterThan 0 -Because 'sonst prueft dieser Test die falsche Stelle'
        $ifs[0].ElseClause.Extent.Text | Should -Not -Match 'rebootCode'
    }

    It 'prueft dieselben Pflichtfelder wie Read-VsPackageConfig' {
        # Zwillingsbeziehung, keine gemeinsame Datei: die Vorlage sieht Common
        # nie. Driftet eine der beiden Seiten, akzeptiert sie ein Paket, das die
        # andere ablehnt. Beide Mengen kommen aus dem AST, keine Liste wird hier
        # gepflegt: sonst prueft der Test nur, was er selbst schon weiss (PS-10).
        $wrapperRequired = @(Get-WrapperConfigFields -Path $script:Template)
        $serverChecked = @(Get-ServerConfigFields -Path $script:MecmCommon -FunctionName 'Read-VsPackageConfig')
        $wrapperRequired.Count | Should -BeGreaterThan 0 -Because 'sonst prueft dieser Test die falsche Stelle'
        $serverChecked.Count | Should -BeGreaterThan 0 -Because 'sonst prueft dieser Test die falsche Stelle'
        $wrapperRequired | Should -Contain 'ErrorAction' -Because 'der ErrorAction-Guard des Wrappers muss gefunden werden'
        foreach ($field in $wrapperRequired) {
            $serverChecked | Should -Contain $field -Because ("der Wrapper bricht ohne {0} ab, Read-VsPackageConfig prueft es nicht" -f $field)
        }
    }

    It 'erlaubt im Wrapper und im Server dieselben ErrorAction-Werte' {
        # Der Wrapper prueft mit -notin, der Server mit $script:VsPackageErrorActions.
        # Driften beide Listen, nimmt eine Seite ein Paket an, das die andere
        # abweist, und das Paket scheitert auf den Clients.
        $wrapperValues = @($script:TemplateAst.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.BinaryExpressionAst] -and
            "$($n.Operator)" -match '(?i)notin' -and
            $n.Left.Extent.Text -match 'ErrorAction'
        }, $true) | ForEach-Object {
            @($_.Right.FindAll({ param($m)
                $m -is [System.Management.Automation.Language.ConstantExpressionAst] -and $m.Value -is [string]
            }, $true)) | ForEach-Object { [string]$_.Value }
        })
        $wrapperValues.Count | Should -BeGreaterThan 0 -Because 'der -notin-Vergleich des Wrappers ist nicht gefunden'
        $serverValues = @(Invoke-InFileScope -Path $script:MecmCommon -Body { $script:VsPackageErrorActions })
        (($wrapperValues | Sort-Object) -join ',') | Should -Be (($serverValues | Sort-Object) -join ',')
    }

    It 'H01-3: erlaubt im Wrapper und im Server dieselben InstallationBehaviorType-Werte mit demselben Standard' {
        # Gegenstueck zum ErrorAction-Zwilling: der Wrapper prueft mit -notin
        # gegen ein Literal, der Server gegen $script:VsInstallationBehaviorTypes.
        $guards = @($script:TemplateAst.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.BinaryExpressionAst] -and
            "$($n.Operator)" -match '(?i)notin' -and
            $n.Left.Extent.Text -match '(?i)installationBehavior'
        }, $true))
        $guards.Count | Should -Be 1 -Because 'genau ein -notin-Vergleich prueft den InstallationBehaviorType'
        $wrapperValues = @($guards[0].Right.FindAll({ param($m)
            $m -is [System.Management.Automation.Language.ConstantExpressionAst] -and $m.Value -is [string]
        }, $true) | ForEach-Object { [string]$_.Value })
        $serverValues = @(Invoke-InFileScope -Path $script:MecmCommon -Body { $script:VsInstallationBehaviorTypes })
        $serverValues.Count | Should -BeGreaterThan 0
        (($wrapperValues | Sort-Object) -join ',') | Should -Be (($serverValues | Sort-Object) -join ',')

        # Der Standard fuer ein leeres Feld: die Zuweisung im then-Zweig der
        # IsNullOrWhiteSpace-Pruefung, beim Server der erste Listeneintrag.
        $default = Get-IfByCondition -Path $script:Template -ConditionText 'IsNullOrWhiteSpace($installationBehavior)'
        $default | Should -Not -BeNullOrEmpty -Because 'der Wrapper muss ein leeres Feld auf den Standard setzen'
        $defaultValue = @($default.Clauses[0].Item2.FindAll({ param($m)
            $m -is [System.Management.Automation.Language.StringConstantExpressionAst]
        }, $true) | ForEach-Object { [string]$_.Value })
        $defaultValue | Should -Be @($serverValues[0])
    }

    It 'H01-3: bricht bei einem unbekannten InstallationBehaviorType ab, bevor Registry oder Log etwas tun' {
        # Statisch, ohne Prozesslauf: ein echter Lauf der Vorlage schriebe nach
        # ProgramData und HKLM.
        $exits = @($script:TemplateAst.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.IfStatementAst] -and
            $n.Clauses[0].Item1.Extent.Text -match '(?i)\$installationBehavior\s+-notin' -and
            @($n.Clauses[0].Item2.FindAll({ param($m)
                $m -is [System.Management.Automation.Language.ExitStatementAst] -and $m.Pipeline.Extent.Text -eq '1'
            }, $true)).Count -eq 1
        }, $true))
        $exits.Count | Should -Be 1 -Because 'der Guard endet mit exit 1'
        $guardEnd = $exits[0].Extent.EndOffset

        $effects = @($script:TemplateAst.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $n.Left.VariablePath.UserPath -in @('registryPath', 'logDirectory')
        }, $true))
        $effects.Count | Should -BeGreaterThan 1 -Because 'sonst prueft dieser Test die falsche Stelle'
        foreach ($effect in $effects) {
            $effect.Extent.StartOffset | Should -BeGreaterThan $guardEnd -Because ('{0} entsteht erst nach dem Guard' -f $effect.Left.Extent.Text)
        }
        $payloadLoop = @($script:TemplateAst.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.ForEachStatementAst] -and
            $n.Extent.Text -match '^foreach\s*\(\s*\$scriptFile\s+in\s+\$dir_script\s*\)'
        }, $true))
        $payloadLoop.Count | Should -Be 1
        $payloadLoop[0].Extent.StartOffset | Should -BeGreaterThan $guardEnd
    }
}

Describe 'Autoimporter PS-22: Collection-Abfrage und -Anlage melden den MECM-Fehler' {
    BeforeAll {
        # Der Collection-Block des Scans, ohne die Endlosschleife. Er endet vor dem
        # Zusatz-Deployment, und die Stubs ersetzen nur MECM und Logging.
        $controller = Get-Content -LiteralPath $script:Importer -Raw
        $blockStart = $controller.IndexOf('if ("$($cfg.generateOwnDeviceColletion)" -eq ''true'') {')
        $blockEnd = $controller.IndexOf('# --- Zusatz-Deployment (Available)', [Math]::Max($blockStart, 0))
        if ($blockStart -lt 0 -or $blockEnd -le $blockStart) { throw 'Collection-Block konnte nicht aus dem Autoimporter extrahiert werden.' }
        $script:CollectionBlock = New-VsSourceBlock -Path $script:Importer -Source $controller -Start $blockStart -End $blockEnd

        function Invoke-CollectionBlockFixture {
            param([Parameter(Mandatory)][ValidateSet('query-throws', 'create-throws', 'created')][string]$Scenario)
            $fullName = 'Agent-1'
            $cfg = [pscustomobject]@{ generateOwnDeviceColletion = 'true' }
            $collectionOrgFolder = 'VirtuSphere_Collections'
            $scanWarnings = 0
            $causes = New-Object System.Collections.Generic.List[object]
            $logs = New-Object System.Collections.Generic.List[string]
            $calls = New-Object System.Collections.Generic.List[string]
            $state = [pscustomobject]@{ Created = $false }

            function Write-VsLog { param($Level, $Context, $Message) [void]$logs.Add([string]$Message) }
            function Add-VsRunCause { param($Causes, $Cause, $Target, $Collection) [void]$Causes.Add([string]$Cause) }
            function Start-Sleep { param($Seconds) }
            function Get-CMDeviceCollection {
                param($Name,$ErrorAction)
                [void]$calls.Add('get|' + [string]$ErrorAction)
                if ($Scenario -eq 'query-throws') { throw 'SMS Provider: Zugriff verweigert' }
                if ($state.Created) { return [pscustomobject]@{ Name = $Name } }
                return $null
            }
            function New-CMDeviceCollection {
                param($Name,$LimitingCollectionName, $Comment, $ErrorAction)
                [void]$calls.Add('new|' + [string]$ErrorAction)
                if ($Scenario -eq 'create-throws') { throw 'SMS Provider: Collection-Name ist bereits reserviert' }
                $state.Created = $true
            }
            function Test-VsInOrgFolder { param($Collection, $FolderPath) return $true }
            function Move-CMObject { param($FolderPath, $ErrorAction) }
            function Get-CMApplicationDeployment {
                param($Name,$CollectionName, $ErrorAction)
                [void]$calls.Add('deployment-get')
                return @()
            }
            function New-CMApplicationDeployment {
                param($Name,$CollectionName, $DeployAction, $DeployPurpose, $UserNotification, $ErrorAction)
                [void]$calls.Add('deployment-new')
            }

            $thrown = $null
            try {
                & $script:CollectionBlock
            } catch {
                $thrown = $_
            }
            [pscustomobject]@{ Thrown = $thrown; Causes = $causes.ToArray(); Logs = $logs.ToArray(); Calls = $calls.ToArray() }
        }
    }

    It 'eine fehlgeschlagene Abfrage legt nichts an und geht als Fehler in den Scan-Catch' {
        $r = Invoke-CollectionBlockFixture -Scenario 'query-throws'
        $r.Thrown | Should -Not -BeNullOrEmpty -Because 'ein Providerfehler darf nicht als "keine Collection" durchrutschen'
        $r.Thrown.Exception.Message | Should -Match 'Zugriff verweigert'
        $r.Calls | Should -Contain 'get|Stop'
        $r.Calls | Should -Not -Contain 'new|Stop' -Because 'nach einem Abfragefehler darf keine Anlage versucht werden'
        $r.Causes.Count | Should -Be 0 -Because 'die Ursache ist mecm_unavailable, keine collection_missing'
        # Der Scan-Catch klassifiziert den Fehler als mecm_unavailable.
        $category = Invoke-InFileScope -Path $script:MecmCommon -Arguments @(, $r.Thrown) -Body {
            param($e) Get-VsSyncFailureCategory -Phase 'scan' -ErrorRecord $e
        }
        $category | Should -Be 'mecm_unavailable'
    }

    It 'eine fehlgeschlagene Anlage nennt den MECM-Fehlertext in der WARN-Zeile und die Ursache collection_missing' {
        $r = Invoke-CollectionBlockFixture -Scenario 'create-throws'
        $r.Thrown | Should -BeNullOrEmpty
        $r.Calls | Should -Contain 'new|Stop'
        ($r.Logs -join "`n") | Should -Match 'Collection-Name ist bereits reserviert'
        ($r.Causes -join ',') | Should -Be 'collection_missing'
        $r.Calls | Should -Not -Contain 'deployment-new' -Because 'ohne Collection gibt es kein Deployment'
    }

    It 'eine gelungene Anlage bleibt ohne Ursache und deployt mit -ErrorAction Stop' {
        $r = Invoke-CollectionBlockFixture -Scenario 'created'
        $r.Thrown | Should -BeNullOrEmpty
        $r.Calls | Should -Contain 'new|Stop'
        $r.Calls | Should -Contain 'deployment-new'
        $r.Causes.Count | Should -Be 0
    }

    It 'Abfrage und Anlage der Collection laufen ohne SilentlyContinue' {
        # Nur diese beiden Aufrufe. Die Existenzpruefung des Deployments bleibt
        # bewusst tolerant und ist nicht Gegenstand dieses Punkts.
        $script:CollectionBlock.ToString() | Should -Not -Match 'CMDeviceCollection[^\r\n]*SilentlyContinue' -Because 'SilentlyContinue hat die Ursache verschluckt'
        $script:CollectionBlock.ToString() | Should -Match 'Get-CMDeviceCollection -Name \$fullName -ErrorAction Stop'
    }
}

Describe 'Autoimporter PS-33: das Entfernen einer unvollstaendigen Application meldet seinen Fehlschlag' {
    BeforeAll {
        # Der try/catch um Add-CMScriptDeploymentType, ueber den AST gesucht.
        # Der innerste try: sein Rumpf ist genau der eine Aufruf. Der aeussere Scan-try
        # enthaelt denselben Aufruf, aber auch den ganzen Lauf.
        $tryAst = (Get-Ast -Path $script:Importer).FindAll({ param($n)
            $n -is [System.Management.Automation.Language.TryStatementAst] -and
            $n.Body.Statements.Count -eq 1 -and
            $n.Body.Extent.Text -match 'Add-CMScriptDeploymentType @dtParams'
        }, $true) | Select-Object -First 1
        if ($null -eq $tryAst) { throw 'Deployment-Type-try konnte nicht gefunden werden.' }
        $script:DtTryText = $tryAst.Extent.Text
        $script:DtTryBlock = New-VsSourceBlock -Path $script:Importer -Extent $tryAst

        function Invoke-DtTryFixture {
            param([Parameter(Mandatory)][ValidateSet('remove-fails', 'remove-ok')][string]$Mode)
            $fullName = 'Agent-1'
            $dtParams = @{}
            $logs = New-Object System.Collections.Generic.List[string]
            $state = [pscustomobject]@{ Removed = $false }
            $scanWarnings = 0
            $causes = New-Object System.Collections.Generic.List[object]

            function Write-VsLog { param($Level, $Context, $Message) [void]$logs.Add([string]$Message) }
            function Add-VsRunCause { param($Causes, $Cause, $Target, $Collection) [void]$Causes.Add([string]$Cause) }
            function Add-CMScriptDeploymentType {
                [CmdletBinding()] param()
                throw 'Deployment-Type-Fehler: Name bereits vergeben'
            }
            function Remove-CMApplication {
                [CmdletBinding()] param([string]$Name, [switch]$Force)
                if ($Mode -eq 'remove-fails') { throw 'Remove-Fehler: Zugriff verweigert' }
                $state.Removed = $true
            }

            $thrown = $null
            # Dot-Source: der Block zaehlt in den Scope des Fixtures, nicht in eine Kopie.
            try {
                . $script:DtTryBlock
            } catch {
                $thrown = $_
            }
            [pscustomobject]@{ Thrown = $thrown; Logs = $logs.ToArray(); Removed = $state.Removed; Causes = $causes.ToArray(); Warnings = $scanWarnings }
        }
    }

    It 'das Entfernen laeuft mit -ErrorAction Stop und ohne SilentlyContinue' {
        $script:DtTryText | Should -Match 'Remove-CMApplication -Name \$fullName -Force -ErrorAction Stop'
        $script:DtTryText | Should -Not -Match 'Remove-CMApplication[^\r\n]*SilentlyContinue'
    }

    It 'ein fehlgeschlagenes Entfernen steht als eigene WARN-Zeile mit dem MECM-Text' {
        $r = Invoke-DtTryFixture -Mode 'remove-fails'
        $r.Thrown | Should -Not -BeNullOrEmpty
        $r.Thrown.Exception.Message | Should -Match 'Name bereits vergeben' -Because 'der Originalfehler darf nicht vom Entfernen ueberschrieben werden'
        @($r.Logs | Where-Object { $_ -match 'Entfernen der unvollstaendigen Application fehlgeschlagen' -and $_ -match 'Zugriff verweigert' }).Count | Should -Be 1
        $r.Removed | Should -BeFalse
        # Der Fehlschlag zaehlt und hat eine Ursache, damit er nicht nur im Log steht.
        $r.Warnings | Should -Be 1
        ($r.Causes -join ',') | Should -Be 'package_cleanup_failed'
    }

    It 'ein gelungenes Entfernen schreibt keine zweite WARN-Zeile und reicht den Originalfehler durch' {
        $r = Invoke-DtTryFixture -Mode 'remove-ok'
        $r.Thrown.Exception.Message | Should -Match 'Name bereits vergeben'
        $r.Removed | Should -BeTrue
        @($r.Logs | Where-Object { $_ -match 'Entfernen der unvollstaendigen' }).Count | Should -Be 0
        $r.Warnings | Should -Be 0
        $r.Causes.Count | Should -Be 0
    }
}

Describe 'Autoimporter PS-09, AV-F28 und AUT1 F-13: die Ordnerlage einer Application wird in jedem Lauf geprueft' {
    BeforeAll {
        # Der Verschub-Block: das if, dessen Bedingung die Ordnerlage der
        # Application prueft. Ueber den AST gesucht, damit ein Umbau am Text nicht
        # still am falschen Stueck prueft. Bis autoimporter/2.4 hing er an einer
        # prozessinternen Liste ($pendingAppFolderMoves), die ein Neustart verwarf.
        $ifAst = @((Get-Ast -Path $script:Importer).FindAll({ param($n)
            $n -is [System.Management.Automation.Language.IfStatementAst] -and
            $n.Clauses[0].Item1.Extent.Text -match 'Test-VsInOrgFolder -Object \$app'
        }, $true))
        if ($ifAst.Count -ne 1) { throw 'Verschub-Block konnte nicht eindeutig gefunden werden.' }
        $script:MoveBlock = New-VsSourceBlock -Path $script:Importer -Extent $ifAst[0]
        $script:ImporterText = Get-Content -LiteralPath $script:Importer -Raw

        function Invoke-MoveBlockFixture {
            param(
                [Parameter(Mandatory)][ValidateSet('move-fails', 'move-ok')][string]$Mode,
                [string]$ObjectPath = '/',
                [bool]$Owned = $true,
                [switch]$NoObjectPath
            )
            . $script:MecmCommon
            $fullName = 'Agent-1.0'
            $appOrgFolder = 'PS1:\Application\VirtuSphere_Applications'
            $app = [pscustomobject]@{
                LocalizedDisplayName = $fullName
                LocalizedDescription = $(if ($Owned) { $script:VsManagedPackageApplicationMarker } else { 'Von Hand angelegt' })
                ObjectPath = $ObjectPath
            }
            if ($NoObjectPath) { $app.PSObject.Properties.Remove('ObjectPath') }
            $scanWarnings = 0
            $causes = New-Object System.Collections.Generic.List[object]
            $logs = New-Object System.Collections.Generic.List[string]
            $calls = New-Object System.Collections.Generic.List[string]

            function Write-VsLog { param($Level, $Context, $Message) [void]$logs.Add([string]$Message) }
            function Add-VsRunCause { param($Causes, $Cause, $Target, $Collection) [void]$Causes.Add([string]$Cause) }
            function Move-CMObject {
                param($FolderPath, $ErrorAction)
                [void]$calls.Add(('move|{0}|{1}' -f $ErrorAction, $FolderPath))
                if ($Mode -eq 'move-fails') { throw 'SMS Provider: Ordner gesperrt' }
            }

            $thrown = $null
            try {
                . $script:MoveBlock
            } catch {
                $thrown = $_
            }
            [pscustomobject]@{
                Thrown = $thrown; Logs = $logs.ToArray(); Causes = $causes.ToArray(); Calls = $calls.ToArray()
                Warnings = $scanWarnings
            }
        }
    }

    It 'eine eigene Application ausserhalb des Ordners wird verschoben und zaehlt nichts' {
        $r = Invoke-MoveBlockFixture -Mode 'move-ok'
        $r.Thrown | Should -BeNullOrEmpty
        $r.Calls | Should -Contain ('move|Stop|PS1:\Application\VirtuSphere_Applications') -Because 'der Verschub laeuft mit -ErrorAction Stop'
        $r.Warnings | Should -Be 0
        $r.Causes.Count | Should -Be 0
    }

    It 'ein fehlgeschlagener Verschub zaehlt mit eigener Ursache und nennt den MECM-Text' {
        $r = Invoke-MoveBlockFixture -Mode 'move-fails'
        $r.Thrown | Should -BeNullOrEmpty -Because 'ein Verschubfehler darf den Scan nicht abbrechen'
        $r.Warnings | Should -Be 1
        ($r.Causes -join ',') | Should -Be 'package_folder_failed'
        ($r.Logs -join "`n") | Should -Match 'SMS Provider: Ordner gesperrt'
    }

    It 'verschiebt nicht, wenn <Name>' -ForEach @(
        @{ Name = 'die Application schon im Ordner liegt'; ObjectPath = '/VirtuSphere_Applications'; Owned = $true; NoPath = $false },
        @{ Name = 'die Application fremd ist'; ObjectPath = '/'; Owned = $false; NoPath = $false },
        @{ Name = 'die Ordnerlage unbekannt ist'; ObjectPath = '/'; Owned = $true; NoPath = $true }
    ) {
        $r = Invoke-MoveBlockFixture -Mode 'move-ok' -ObjectPath $ObjectPath -Owned $Owned -NoObjectPath:$NoPath
        $r.Calls.Count | Should -Be 0
        $r.Warnings | Should -Be 0
    }

    It 'eine eigene Application im gleichnamigen Unterordner wird an den richtigen Ort verschoben (F-14)' {
        $r = Invoke-MoveBlockFixture -Mode 'move-ok' -ObjectPath '/Alt/VirtuSphere_Applications'
        $r.Calls.Count | Should -Be 1
    }

    It 'der Anlagezweig und der Scan verschlucken keinen Verschubfehler mehr, und keine prozessinterne Liste entscheidet' {
        $script:ImporterText | Should -Not -Match 'Move-CMObject[^\r\n]*SilentlyContinue' -Because 'SilentlyContinue hat den Fehler ohne Zaehler verschluckt'
        $script:ImporterText | Should -Not -Match 'pendingAppFolderMoves' -Because 'ein Neustart verwarf die Liste und damit den Verschub (F-13)'
    }
}

Describe 'Autoimporter AV-F27: eine DP-Gruppe ohne Mitglieder wird als eigene Ursache genannt' {
    # Verhalten: 'Autoimporter AV2: hoechstens ein angenommener Auftrag je
    # Manifest' prueft leere und fehlende Gruppe samt angenommenem Erstauftrag.
    It 'prueft die Gruppe in der Entscheidung vor jeder Erstanforderung' {
        $common = Get-Content -LiteralPath $script:MecmCommon -Raw
        $decision = [regex]::Match($common, '(?s)function Get-VsContentRequestDecision \{.*?^\}', [Text.RegularExpressions.RegexOptions]::Multiline).Value
        $decision | Should -Not -BeNullOrEmpty
        $check = $decision.LastIndexOf('Get-VsDistributionPointGroupState -GroupName $DpGroupName')
        $cause = $decision.LastIndexOf("'package_content_group_empty'")
        $request = $decision.IndexOf("'request' 'initial' 'initial'")
        $check | Should -BeGreaterThan -1
        $cause | Should -BeGreaterThan $check
        $request | Should -BeGreaterThan $cause -Because 'die Anforderung darf nicht vor der Gruppenpruefung stehen'
    }
}

# AV4 (15.12.2026, ADR-0034 Amendment 13): the reference scan of the old
# version cleanup ($readRetirementPlan) runs here as written, with MECM
# replaced by small fixtures. Supersedence in either direction, membership in
# an application group and an incomplete group scan block the candidate; a
# candidate without such a relation stays removable.
Describe 'Autoimporter AV4: der Referenzscan der Altversionsbereinigung prueft Ersetzung und Application-Gruppen' {
    BeforeAll {
        . $script:MecmCommon
        $assignment = @((Get-Ast -Path $script:Importer).FindAll({ param($n)
            $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $n.Left.Extent.Text -eq '$readRetirementPlan'
        }, $true))
        if ($assignment.Count -ne 1) { throw 'Referenzscan $readRetirementPlan konnte nicht eindeutig extrahiert werden.' }
        $scanBody = $assignment[0].Right.Expression.ScriptBlock.EndBlock.Statements
        $script:Av4ScanBlock = New-VsSourceBlock -Path $script:Importer -Extent @($scanBody)
        $script:Av4ModelName = 'ScopeId_11111111-2222-3333-4444-555555555555/Application_aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        $script:Av4LogicalName = 'Application_aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'

        function New-Av4Application {
            param([object]$IsSuperseded = $false, [object]$IsSuperseding = $false, [string]$ModelName = $script:Av4ModelName)
            return [pscustomobject]@{
                LocalizedDisplayName = 'Firefox-127'; CI_ID = '201'; ModelName = $ModelName
                LocalizedDescription = $script:VsManagedPackageApplicationMarker
                NumberOfDeployments = 0; NumberOfDependentDTs = 0; NumberOfDependentTS = 0; NumberOfVirtualEnvironments = 0
                IsSuperseded = $IsSuperseded; IsSuperseding = $IsSuperseding
            }
        }

        # Runs the scan once. $Groups are the application groups MECM returns;
        # -GroupsThrow lets the group read fail like a provider error.
        function Invoke-Av4Scan {
            param([object[]]$Applications, [object[]]$Groups = @(), [switch]$GroupsThrow)
            . $script:MecmCommon
            $groupReads = New-Object System.Collections.Generic.List[string]
            $appName = 'Firefox'
            $selection = @(Get-VsPackageSourceSelections -Packages @([pscustomobject]@{ ProjectName = 'Firefox'; version = '128' }))
            $replacement = [pscustomobject]@{ Name = 'Firefox-128'; Owned = $true; DeploymentTypeCount = 1; RequestConfirmed = $true; ContentState = 'requested'; DistributionState = 'succeeded'; DeploymentReady = $true }
            $siteCode = 'XYZ'
            $providerMachine = ''
            function Get-CMApplication { param($Name, [switch]$Fast, $ErrorAction) return $Applications }
            function Get-CMDeviceCollection { param($Name, $ErrorAction) return @() }
            function Get-CMApplicationDeployment { param($Name, $CollectionName, $ErrorAction) return @() }
            function Get-CMDeployment { param($CollectionName, $ErrorAction) return @() }
            function Get-CMApplicationGroup {
                param([switch]$ShowHidden, $ErrorAction)
                $groupReads.Add('read')
                if ($GroupsThrow) { throw 'provider timeout' }
                return $Groups
            }
            $plan = . $script:Av4ScanBlock
            return [pscustomobject]@{ Plan = $plan; GroupReads = $groupReads.Count }
        }
    }

    It 'entfernt einen Kandidaten ohne Ersetzung und ohne Gruppe weiter' {
        $result = Invoke-Av4Scan -Applications @(New-Av4Application) -Groups @(
            [pscustomobject]@{ LocalizedDisplayName = 'Other'; ModelName = 'group/1'; CI_ID = '900'; SDMPackageXML = '<AppGroup><Application LogicalName="Application_00000000-0000-0000-0000-000000000000"/></AppGroup>' }
        )
        $result.Plan.State | Should -Be 'ready'
        @($result.Plan.Items | ForEach-Object { '{0}:{1}' -f $_.Kind, $_.Id }) | Should -Be @('application:201')
        $result.GroupReads | Should -Be 1
    }

    It 'sperrt eine Application, die <Case>' -ForEach @(
        @{ Case = 'von einer anderen ersetzt wird'; Superseded = $true; Superseding = $false },
        @{ Case = 'eine andere ersetzt'; Superseded = $false; Superseding = $true }
    ) {
        $result = Invoke-Av4Scan -Applications @(New-Av4Application -IsSuperseded $Superseded -IsSuperseding $Superseding)
        $result.Plan.State | Should -Be 'blocked'
        @($result.Plan.Blockers) | Should -Be @('application_supersedence_present:Firefox-127')
        @($result.Plan.Items).Count | Should -Be 0
    }

    It 'sperrt ein Mitglied einer Application-Gruppe' {
        $result = Invoke-Av4Scan -Applications @(New-Av4Application) -Groups @(
            [pscustomobject]@{ LocalizedDisplayName = 'Browsers'; ModelName = 'group/2'; CI_ID = '901'; SDMPackageXML = ('<AppGroup><Application LogicalName="{0}"/></AppGroup>' -f $script:Av4LogicalName) }
        )
        @($result.Plan.Blockers) | Should -Be @('application_group_member:Firefox-127')
        @($result.Plan.Items).Count | Should -Be 0
    }

    It 'sperrt, wenn die Gruppen nicht vollstaendig lesbar sind: <Case>' -ForEach @(
        @{ Case = 'Providerfehler'; Throw = $true; Groups = @(); ModelName = '' },
        @{ Case = 'Gruppendefinition leer'; Throw = $false; Groups = @([pscustomobject]@{ LocalizedDisplayName = 'Broken'; ModelName = 'group/3'; CI_ID = '902'; SDMPackageXML = '' }); ModelName = '' },
        @{ Case = 'Identitaet der Application unlesbar'; Throw = $false; Groups = @(); ModelName = 'ScopeId_x/NotAnApplication' }
    ) {
        $application = if ($ModelName) { New-Av4Application -ModelName $ModelName } else { New-Av4Application }
        $result = Invoke-Av4Scan -Applications @($application) -Groups $Groups -GroupsThrow:$Throw
        @($result.Plan.Blockers) | Should -Be @('application_group_scan_unknown:Firefox-127')
        @($result.Plan.Items).Count | Should -Be 0
    }

    It 'bricht ab, wenn ein Ersetzungsfeld fehlt oder keinen Wahrheitswert traegt' {
        $missing = New-Av4Application
        $missing.PSObject.Properties.Remove('IsSuperseding')
        { Invoke-Av4Scan -Applications @($missing) } | Should -Throw '*Application-Referenzfeld fehlt: Firefox-127.IsSuperseding*'
        { Invoke-Av4Scan -Applications @(New-Av4Application -IsSuperseded '') } | Should -Throw '*Ersetzungsfeld ist unlesbar*'
        { Invoke-Av4Scan -Applications @(New-Av4Application -IsSuperseded 'yes') } | Should -Throw '*Ersetzungsfeld ist unlesbar*'
    }

    It 'liest keine Gruppen ohne Kandidaten' {
        $result = Invoke-Av4Scan -Applications @() -Groups @()
        $result.GroupReads | Should -Be 0
        @($result.Plan.Items).Count | Should -Be 0
    }
}
