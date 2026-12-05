# Pester-Suite fuer den Extraktionshelfer der Skript-Tests (AW3, AU6).
#
# Ein Test, der eine Funktion oder einen Block aus einer Skriptdatei schneidet,
# laedt ihn ueber New-VsSourceBlock (VirtuSphere.SourceBlock.ps1). Nur dann
# zaehlt der Profiler-Tracer seine Befehle fuer die Datei; ein Block aus
# [scriptblock]::Create hat keine Datei und bliebe still bei 0.
#
# Der Waechter leitet aus allen Dateien unter tests/powershell ab, wo Text zu
# Code wird ([scriptblock]::Create, NewScriptBlock, Invoke-Expression,
# GetScriptBlock), und verlangt dort: kein AST-Ausschnitt, kein aus gelesenem
# Quelltext geschnittener Text. Woher ein Argument kommt, verfolgt er ueber
# Zuweisungen, foreach-Variablen und Parameter eines direkt aufgerufenen Blocks
# derselben Datei. Parameter einer benannten Funktion verfolgt er nicht.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.SourceBlock.Tests.ps1

BeforeAll {
    . (Join-Path $PSScriptRoot 'VirtuSphere.SourceBlock.ps1')
    $script:TestRoot = $PSScriptRoot
    $script:HelperName = 'VirtuSphere.SourceBlock.ps1'

    # Bis AW3b gehoeren diese Suiten dem Paket AW4 (Dateibesitz Block AW); ihre
    # Stellen zieht AW3b nach und streicht dann diese Liste. Jede Datei hier
    # muss noch eine Stelle haben, sonst veraltet die Ausnahme still.
    $script:PendingUntilAW3b = @('VirtuSphere.DeviceSyncBlocks.Tests.ps1', 'VirtuSphere.RolloutIdentity.Tests.ps1')

    function Get-VsRootVariableName {
        param($Ast)
        $node = $Ast
        while ($null -ne $node) {
            if ($node -is [System.Management.Automation.Language.VariableExpressionAst]) {
                return ($node.VariablePath.UserPath -replace '^(?i)(script|global|local|private):', '')
            }
            if ($node -is [System.Management.Automation.Language.IndexExpressionAst]) { $node = $node.Target; continue }
            if ($node -is [System.Management.Automation.Language.MemberExpressionAst]) { $node = $node.Expression; continue }
            if ($node -is [System.Management.Automation.Language.ConvertExpressionAst]) { $node = $node.Child; continue }
            if ($node -is [System.Management.Automation.Language.AttributedExpressionAst]) { $node = $node.Child; continue }
            return $null
        }
        return $null
    }

    # Alle Ausdruecke, aus denen eine Variable dieser Datei ihren Wert bekommt.
    function Get-VsVariableSources {
        param($FileAst)
        $sources = @{}
        $add = { param($name, $value) if ($null -eq $name -or $null -eq $value) { return }; if (-not $sources.ContainsKey($name)) { $sources[$name] = New-Object System.Collections.Generic.List[object] }; [void]$sources[$name].Add($value) }
        foreach ($assignment in @($FileAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true))) {
            & $add (Get-VsRootVariableName $assignment.Left) $assignment.Right
        }
        foreach ($loop in @($FileAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.ForEachStatementAst] }, $true))) {
            & $add (Get-VsRootVariableName $loop.Variable) $loop.Condition
        }
        # Parameter eines Blocks, der als Argument eines Befehls steht (& { param(...) } a b
        # oder Invoke-X -Body { param(...) } -Arguments ...): jedes andere Argument dieses
        # Befehls kann den Wert liefern.
        foreach ($block in @($FileAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }, $true))) {
            $command = $block.Parent
            if ($command -is [System.Management.Automation.Language.CommandParameterAst]) { $command = $command.Parent }
            if (-not ($command -is [System.Management.Automation.Language.CommandAst])) { continue }
            $parameters = @()
            if ($null -ne $block.ScriptBlock.ParamBlock) { $parameters = @($block.ScriptBlock.ParamBlock.Parameters) }
            foreach ($parameter in $parameters) {
                foreach ($element in @($command.CommandElements)) {
                    if ([object]::ReferenceEquals($element, $block)) { continue }
                    & $add ($parameter.Name.VariablePath.UserPath) $element
                }
            }
        }
        return $sources
    }

    # Traegt der Ausdruck (transitiv) Quelltext einer Datei: ein AST-Extent oder
    # ein per Substring geschnittener Text?
    function Test-VsSourceDerived {
        param($Expression, [hashtable]$Sources, [System.Collections.Generic.HashSet[string]]$Seen)
        if ($null -eq $Expression) { return $false }
        $marker = @($Expression.FindAll({ param($n)
                    ($n -is [System.Management.Automation.Language.MemberExpressionAst] -and
                     $n.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                     $n.Member.Value -in @('Extent', 'Substring'))
                }, $true))
        if ($marker.Count -gt 0) { return $true }
        foreach ($variable in @($Expression.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true))) {
            $name = $variable.VariablePath.UserPath -replace '^(?i)(script|global|local|private):', ''
            if (-not $Sources.ContainsKey($name) -or -not $Seen.Add($name)) { continue }
            foreach ($value in $Sources[$name]) {
                if (Test-VsSourceDerived -Expression $value -Sources $Sources -Seen $Seen) { return $true }
            }
        }
        return $false
    }

    # Jede Stelle, an der in dieser Datei Text zu Code wird, mit Urteil.
    function Get-VsDynamicCodeSites {
        param([Parameter(Mandatory)][string]$Path)
        $fileAst = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
        $sources = Get-VsVariableSources $fileAst
        $leaf = Split-Path $Path -Leaf
        foreach ($node in @($fileAst.FindAll({ param($n)
                    $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -or
                    $n -is [System.Management.Automation.Language.CommandAst] }, $true))) {
            $kind = $null
            $arguments = @()
            if ($node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) {
                $member = [string]$node.Member.Extent.Text
                if ($member -eq 'Create' -and $node.Static -and $node.Expression -is [System.Management.Automation.Language.TypeExpressionAst] -and
                    $node.Expression.TypeName.FullName -match '^(?i)(System\.Management\.Automation\.)?scriptblock$') { $kind = 'ScriptBlock.Create' }
                elseif ($member -eq 'NewScriptBlock') { $kind = 'NewScriptBlock' }
                elseif ($member -eq 'GetScriptBlock') { $kind = 'GetScriptBlock' }
                $arguments = @($node.Arguments | Where-Object { $null -ne $_ })
            } else {
                if ($node.GetCommandName() -in @('Invoke-Expression', 'iex')) { $kind = 'Invoke-Expression' }
                $arguments = @($node.CommandElements | Select-Object -Skip 1)
            }
            if ($null -eq $kind) { continue }
            $derived = $false
            foreach ($argument in $arguments) {
                if (Test-VsSourceDerived -Expression $argument -Sources $sources -Seen (New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase))) { $derived = $true }
            }
            [pscustomobject]@{
                Site    = '{0}:{1}' -f $leaf, $node.Extent.StartLineNumber
                File    = $leaf
                Kind    = $kind
                # Aus einem AST wird ein Block nur im Helfer; Text aus der Quelle nie direkt.
                Invalid = ($leaf -ne $script:HelperName) -and ($kind -eq 'GetScriptBlock' -or $derived)
            }
        }
    }

    $script:Sites = @(Get-ChildItem -LiteralPath $script:TestRoot -Recurse -File -Filter '*.ps1' | Sort-Object FullName | ForEach-Object { Get-VsDynamicCodeSites -Path $_.FullName })

    $script:ProductFile = Join-Path $TestDrive 'produkt.ps1'
    [System.IO.File]::WriteAllText($script:ProductFile, ((@(
                    '# Probe',
                    '$first = 1; $second = 2',
                    'while ($true) {',
                    '    function Get-VsProbe {',
                    '        param([int]$Value)',
                    "        if (`$Value -gt 2) { return 'gross' }",
                    '        return "klein $($Value + 1)"',
                    '    }',
                    "    `$inner = 'a' + 'b'",
                    '    break',
                    '}') -join "`r`n") + "`r`n"))
    $script:ProductAst = [System.Management.Automation.Language.Parser]::ParseFile($script:ProductFile, [ref]$null, [ref]$null)
    $script:ProbeFunction = $script:ProductAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
}

Describe 'New-VsSourceBlock: der Tracer sieht Datei, Zeile und Spalte des Originals (AW3)' {
    It 'jeder Befehl des Blocks steht an seiner Stelle in der Datei' {
        $block = New-VsSourceBlock -Path $script:ProductFile -Extent $script:ProbeFunction
        $original = @($script:ProbeFunction.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandBaseAst] }, $true))
        $loaded = @($block.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandBaseAst] }, $true))
        $loaded.Count | Should -Be $original.Count
        $loaded.Count | Should -BeGreaterThan 2
        for ($i = 0; $i -lt $loaded.Count; $i++) {
            $loaded[$i].Extent.File | Should -Be ([System.IO.Path]::GetFullPath($script:ProductFile))
            $loaded[$i].Extent.StartLineNumber | Should -Be $original[$i].Extent.StartLineNumber
            $loaded[$i].Extent.StartColumnNumber | Should -Be $original[$i].Extent.StartColumnNumber
            $loaded[$i].Extent.Text | Should -Be $original[$i].Extent.Text
        }
    }

    It 'fuehrt genau den Ausschnitt aus' {
        . (New-VsSourceBlock -Path $script:ProductFile -Extent $script:ProbeFunction)
        Get-VsProbe -Value 1 | Should -Be 'klein 2'
        Get-VsProbe -Value 3 | Should -Be 'gross'
        Get-Variable -Name inner -Scope 0 -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'trennt zwei Anweisungen derselben Zeile wie das Original' {
        . (New-VsSourceBlock -Path $script:ProductFile -Extent @($script:ProductAst.EndBlock.Statements[0], $script:ProductAst.EndBlock.Statements[1]))
        $first + $second | Should -Be 3
    }

    It 'nimmt einen Offset-Ausschnitt mit Vorspann und Nachspann' {
        $text = [System.IO.File]::ReadAllText($script:ProductFile)
        $body = $script:ProductAst.Find({ param($n) $n -is [System.Management.Automation.Language.WhileStatementAst] }, $true).Body.Extent
        $block = New-VsSourceBlock -Path $script:ProductFile -Source $text -Start ($body.StartOffset + 1) -End ($body.EndOffset - 1) -Prefix "do {`n" -Suffix "`n`$reached = `$true`n} while (`$false)"
        # Vorbelegt: andere Suiten im selben Prozess lassen Set-StrictMode stehen.
        $reached = $null
        . $block
        $inner | Should -Be 'ab'
        $reached | Should -BeNullOrEmpty -Because 'break verlaesst die do-Huelle wie die Schleife'
        @($block.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandBaseAst] -and $n.Extent.Text -eq "'a' + 'b'" }, $true))[0].Extent.StartLineNumber | Should -Be 9
    }

    It 'ersetzt Literale im Ausschnitt und verlangt jedes' {
        . (New-VsSourceBlock -Path $script:ProductFile -Extent $script:ProbeFunction -Replace @{ "'gross'" = "'riesig'" })
        Get-VsProbe -Value 3 | Should -Be 'riesig'
        { New-VsSourceBlock -Path $script:ProductFile -Extent $script:ProbeFunction -Replace @{ 'fehlt' = 'x' } } | Should -Throw '*nicht vor*'
    }

    It 'bricht ab, wenn der Ausschnitt nicht aus dieser Datei stammt' {
        $other = Join-Path $TestDrive 'andere.ps1'
        [System.IO.File]::WriteAllText($other, "`r`n`r`n`r`n# nichts`r`n")
        { New-VsSourceBlock -Path $other -Extent $script:ProbeFunction } | Should -Throw '*steht nicht*'
    }

    It 'bricht ab bei Ausschnitten ausser Reihenfolge und ohne Platz fuer den Vorspann' {
        { New-VsSourceBlock -Path $script:ProductFile -Extent @($script:ProductAst.EndBlock.Statements[1], $script:ProductAst.EndBlock.Statements[0]) } | Should -Throw '*Reihenfolge*'
        { New-VsSourceBlock -Path $script:ProductFile -Extent $script:ProductAst.EndBlock.Statements[0] -Prefix "a`nb`nc" } | Should -Throw '*Platz*'
    }

    It 'nimmt eine zeilengleich angepasste ganze Datei und verlangt gleiche Zeilenzahl' {
        $text = [System.IO.File]::ReadAllText($script:ProductFile).Replace("'gross'", "'riesig'")
        $block = New-VsSourceBlock -Path $script:ProductFile -AdaptedText $text
        $block.Ast.Extent.File | Should -Be ([System.IO.Path]::GetFullPath($script:ProductFile))
        @($block.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandBaseAst] -and $n.Extent.Text -eq "'a' + 'b'" }, $true))[0].Extent.StartLineNumber | Should -Be 9
        { New-VsSourceBlock -Path $script:ProductFile -AdaptedText ($text + "`n") } | Should -Throw '*Zeilenumbrueche*'
        { New-VsSourceBlock -Path $script:ProductFile -AdaptedText $text.Replace('while ($true) {', 'while ($true) ') } | Should -Throw '*ungueltig*'
    }
}

Describe 'Waechter: Skript-Tests laden Ausschnitte nur ueber New-VsSourceBlock (AW3)' {
    It 'findet die Stellen, an denen Text zu Code wird' {
        $script:Sites.Count | Should -BeGreaterThan 0 -Because 'ohne Fundstellen prueft dieser Waechter nichts'
        @($script:Sites | Where-Object { $_.File -eq $script:HelperName -and $_.Kind -eq 'GetScriptBlock' }).Count | Should -BeGreaterThan 0
    }

    It 'keine Stelle macht aus einem AST-Ausschnitt oder geschnittenem Quelltext direkt einen Block' {
        $offenders = @($script:Sites | Where-Object { $_.Invalid -and $script:PendingUntilAW3b -notcontains $_.File } | ForEach-Object { '{0} ({1})' -f $_.Site, $_.Kind })
        $offenders -join ' | ' | Should -BeNullOrEmpty
    }

    It 'jede bis AW3b ausgenommene Suite hat noch eine Stelle' {
        foreach ($file in $script:PendingUntilAW3b) {
            @($script:Sites | Where-Object { $_.File -eq $file -and $_.Invalid }).Count | Should -BeGreaterThan 0 -Because "$file ist nachgezogen; die Ausnahme gehoert gestrichen"
        }
    }
}
