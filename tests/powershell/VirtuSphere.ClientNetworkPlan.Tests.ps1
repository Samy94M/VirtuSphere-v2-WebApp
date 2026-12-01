# Pester-Suite fuer den Soll-Netzplan der Client-Phase "Statische IP": der Plan
# lehnt einen unbekannten Modus ab, und client_staticip beendet einen ungueltigen
# Plan vor der ersten Netzaenderung. Bis AU6 (01.12.2026) Befunde E9 des
# Haertungsregisters.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.ClientNetworkPlan.Tests.ps1

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:ClientsDir = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'clients'
    $script:ClientCommon = Join-Path $script:ClientsDir 'VirtuSphere-Client-Common.ps1'
    $script:StaticIp = Join-Path $script:ClientsDir 'client_staticip.ps1'
    $script:FixtureDir = Join-Path (Join-Path $PSScriptRoot 'fixtures') 'script-fences'

    # Dot-Source im Kindscope, damit Stubs nur im jeweiligen Testscope leben
    # (gleiche Technik wie in den bestehenden Suites).
    function Invoke-InFileScope {
        param([string]$Path, [scriptblock]$Body, [object[]]$Arguments = @())
        & {
            param($p, $b, $a)
            . $p
            & $b @a
        } $Path $Body $Arguments
    }

    function Get-PsAst {
        param([string]$Path)
        $tokens = $null; $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    }
    function Find-Ast {
        param($Ast, [type]$Type, [scriptblock]$Where)
        $found = $Ast.FindAll({ param($n) $n -is $Type }.GetNewClosure(), $true)
        if ($Where) { $found = @($found | Where-Object $Where) }
        @($found)
    }

    function Get-VsStaticIpFenceEvidence {
        param([Parameter(Mandatory)][string]$Path)
        $ast = Get-PsAst -Path $Path
        $planCalls = Find-Ast -Ast $ast -Type ([System.Management.Automation.Language.CommandAst]) `
            -Where { $_.GetCommandName() -eq 'New-VsClientNetworkPlan' }
        $invalidFences = Find-Ast -Ast $ast -Type ([System.Management.Automation.Language.IfStatementAst]) `
            -Where {
                $condition = ($_.Clauses[0].Item1.Extent.Text -replace '\s+', '').Trim('(', ')')
                $condition -in @('-not$plan.Valid', '!$plan.Valid')
            }
        $mutatingNames = @(
            'Rename-NetAdapter', 'Set-NetIPInterface', 'New-NetIPAddress',
            'Remove-NetIPAddress', 'New-NetRoute', 'Remove-NetRoute',
            'Set-DnsClientServerAddress'
        )
        $mutations = Find-Ast -Ast $ast -Type ([System.Management.Automation.Language.CommandAst]) `
            -Where { $_.GetCommandName() -in $mutatingNames }
        $fencesWithExit = @($invalidFences | Where-Object {
            $topLevelExitOne = @($_.Clauses[0].Item2.Statements | Where-Object {
                $_ -is [System.Management.Automation.Language.ExitStatementAst] -and
                ($_.Pipeline.Extent.Text -replace '\s+', '') -eq '1'
            })
            $topLevelExitOne.Count -eq 1
        })
        $firstPlan = @($planCalls | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1)
        $firstFence = @($fencesWithExit | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1)
        $firstMutation = @($mutations | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1)
        $protected = $firstPlan.Count -eq 1 -and $firstFence.Count -eq 1 -and $firstMutation.Count -eq 1 -and
            $firstPlan[0].Extent.EndOffset -le $firstFence[0].Extent.StartOffset -and
            $firstFence[0].Extent.EndOffset -le $firstMutation[0].Extent.StartOffset
        return [pscustomobject]@{
            PlanCallCount = @($planCalls).Count
            InvalidFenceCount = @($invalidFences).Count
            FenceWithExitCount = $fencesWithExit.Count
            MutationCount = @($mutations).Count
            Protected = $protected
        }
    }
}

Describe 'client_staticip: ein ungueltiger Netzplan aendert nichts' {

    It 'der Plan-Owner verwirft einen unbekannten Modus' {
        $plans = Invoke-InFileScope -Path $script:ClientCommon -Body {
            $adapter = [pscustomobject]@{
                MacAddress = '00-11-22-33-44-55'
                PhysicalMediaType = '802.3'
                Status = 'Up'
                ifIndex = 7
                Name = 'Ethernet'
            }
            $base = @{
                Mac = '00:11:22:33:44:55'
                Name = 'Ethernet'
                Ip = ''
                Subnet = ''
                Gateway = ''
                Dns1 = ''
                Dns2 = ''
            }
            $known = [pscustomobject]($base + @{ Mode = 'DHCP' })
            $unknown = [pscustomobject]($base + @{ Mode = 'future-mode' })
            [pscustomobject]@{
                Known = New-VsClientNetworkPlan -Targets @($known) -Adapters @($adapter)
                Unknown = New-VsClientNetworkPlan -Targets @($unknown) -Adapters @($adapter)
            }
        }

        $plans.Known.Valid | Should -BeTrue -Because 'die Kontrolle muss einen ansonsten gueltigen Adapterplan herstellen'
        @($plans.Known.Errors).Count | Should -Be 0
        $plans.Unknown.Valid | Should -BeFalse
        @($plans.Unknown.Errors).Count | Should -BeGreaterThan 0 -Because 'der Owner muss den unbekannten Modus selbst ablehnen'
    }

    It 'client_staticip beendet einen ungueltigen Plan vor der ersten Netzmutation' {
        $positive = Get-VsStaticIpFenceEvidence -Path (Join-Path $script:FixtureDir 'e9-positive.ps1')
        $negative = Get-VsStaticIpFenceEvidence -Path (Join-Path $script:FixtureDir 'e9-negative.ps1')
        $inverted = Get-VsStaticIpFenceEvidence -Path (Join-Path $script:FixtureDir 'e9-inverted.ps1')
        $conditionalExit = Get-VsStaticIpFenceEvidence -Path (Join-Path $script:FixtureDir 'e9-conditional-exit.ps1')
        $zero = Get-VsStaticIpFenceEvidence -Path (Join-Path $script:FixtureDir 'e9-zero.ps1')
        $actual = Get-VsStaticIpFenceEvidence -Path $script:StaticIp

        $positive.PlanCallCount | Should -Be 1
        $positive.FenceWithExitCount | Should -Be 1
        $positive.MutationCount | Should -BeGreaterThan 0
        $positive.Protected | Should -BeTrue
        $negative.Protected | Should -BeFalse -Because 'eine Mutation vor dem Abbruch muss die Probe rot machen'
        $inverted.InvalidFenceCount | Should -Be 0
        $inverted.Protected | Should -BeFalse -Because 'ein Abbruch des gueltigen Plans ist kein Fail-closed-Schutz'
        $conditionalExit.FenceWithExitCount | Should -Be 0
        $conditionalExit.Protected | Should -BeFalse -Because 'ein nur bedingter Exit laesst den ungueltigen Plan zur Mutation durch'
        $zero.PlanCallCount | Should -Be 0
        $zero.FenceWithExitCount | Should -Be 0
        $zero.MutationCount | Should -Be 0
        $zero.Protected | Should -BeFalse -Because 'ohne alle drei Belege darf der Test nicht bestehen'

        $actual.PlanCallCount | Should -BeGreaterThan 0 -Because 'der Caller muss den echten Plan-Owner verwenden'
        $actual.InvalidFenceCount | Should -BeGreaterThan 0 -Because 'der Caller muss gerade den ungueltigen Plan abfangen'
        $actual.FenceWithExitCount | Should -BeGreaterThan 0 -Because 'der ungueltige Plan braucht einen terminalen Abbruch'
        $actual.MutationCount | Should -BeGreaterThan 0 -Because 'ohne reale Netzmutation prueft die Reihenfolge nichts'
        $actual.Protected | Should -BeTrue
    }
}
