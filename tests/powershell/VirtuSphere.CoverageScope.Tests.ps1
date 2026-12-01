# Pester-Suite fuer den Umfang der Coverage-Messung (AU6). scripts/run-pester.ps1
# misst jede Datei VirtuSphere-*.ps1 unter Powershell-MECM. Der Name traegt damit
# eine Aussage: eine Bibliothek unter anderem Namen waere still ungemessen.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.CoverageScope.Tests.ps1

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:PsRoot = Join-Path $script:RepoRoot 'Powershell-MECM'
    $script:Runner = Get-Content -Raw -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'run-pester.ps1')
    $script:Pattern = 'VirtuSphere-*.ps1'

    # Dateinamen, die ein Skript per Dot-Source laedt: Literale im Aufruf selbst
    # und in der Zuweisung einer dort benutzten Variablen. Geliefert je Fundstelle,
    # damit eine unaufgeloeste Stelle nicht still herausfaellt.
    function Get-DotSourceTargets {
        param([string]$Path)
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
        $isPs1 = { param($n)
            ($n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
             $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) -and $n.Value -match '\.ps1$' }
        foreach ($command in @($ast.FindAll({ param($n)
            $n -is [System.Management.Automation.Language.CommandAst] -and
            $n.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot
        }, $true))) {
            $element = $command.CommandElements[0]
            $names = @($element.FindAll($isPs1, $true) | ForEach-Object { @($_.Value -split '[\\/]')[-1] })
            if ($names.Count -eq 0 -and $element -is [System.Management.Automation.Language.VariableExpressionAst]) {
                $variable = $element.VariablePath.UserPath
                $names = @($ast.FindAll({ param($n)
                    $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq ('$' + $variable)
                }, $true) | ForEach-Object { $_.Right.FindAll($isPs1, $true) } | ForEach-Object { @($_.Value -split '[\\/]')[-1] })
            }
            [pscustomobject]@{ Site = ('{0}:{1}' -f (Split-Path $Path -Leaf), $command.Extent.StartLineNumber); Names = $names }
        }
    }
}

Describe 'Coverage: gemessen wird jede Bibliothek unter Powershell-MECM (AU6)' {
    It 'leitet die Messliste im Runner aus dem Namensmuster ab' {
        ([regex]::Matches($script:Runner, [regex]::Escape("-Recurse -File -Filter '" + $script:Pattern + "'"))).Count | Should -Be 1
        $script:Runner | Should -Not -Match "'VirtuSphere-Common\.ps1'" -Because 'eine Namensliste veraltet still'
    }

    It 'jede Datei, die ein ausgeliefertes Skript per Dot-Source laedt, faellt unter das Muster und existiert' {
        $measured = @(Get-ChildItem -LiteralPath $script:PsRoot -Recurse -File -Filter $script:Pattern | ForEach-Object { $_.Name })
        $measured.Count | Should -BeGreaterThan 0
        $sites = @(Get-ChildItem -LiteralPath $script:PsRoot -Recurse -File -Filter '*.ps1' | ForEach-Object { Get-DotSourceTargets -Path $_.FullName })
        $sites.Count | Should -BeGreaterThan 0 -Because 'ohne Fundstellen prueft dieser Test nichts'
        $offenders = @(foreach ($site in $sites) {
                if (@($site.Names).Count -eq 0) { '{0}: Ziel nicht aufloesbar' -f $site.Site }
                foreach ($name in @($site.Names)) {
                    if ($measured -notcontains $name) { '{0}: {1} wird geladen, aber nicht gemessen' -f $site.Site, $name }
                }
            })
        $offenders -join ' | ' | Should -BeNullOrEmpty
    }
}
