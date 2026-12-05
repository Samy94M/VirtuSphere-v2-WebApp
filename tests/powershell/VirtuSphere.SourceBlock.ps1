# Laedt einen Ausschnitt einer Skriptdatei so, dass der Profiler-Tracer von
# Pester jeden seiner Befehle der Originaldatei und -zeile zuordnet (AW3, AU6).
#
# Pester zaehlt einen Treffer unter Datei, Zeile und Spalte des Befehls. Ein
# Block aus [scriptblock]::Create hat keine Datei und Zeile 1: seine Befehle
# zaehlen nie, auch wenn der Test sie ausfuehrt (AU6: die 13 direkt laufenden
# Skripte standen deshalb auf 0). Dieser Helfer setzt jeden Ausschnitt in einen
# sonst leeren Text an seine Originalzeile und -spalte und parst ihn mit dem
# Pfad der Datei. Ausgefuehrt wird genau der Ausschnitt, wie vorher.
#
# Der Ausschnitt muss in der Datei an seiner Stelle stehen; sonst bricht der
# Helfer ab, statt einer falschen Datei Treffer zuzuordnen.
#
# Einbinden:  . (Join-Path $PSScriptRoot 'VirtuSphere.SourceBlock.ps1')

# Position (Zeile, Spalte, beide ab 1) eines Offsets in einem Text.
function Get-VsSourcePosition {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [Parameter(Mandatory)][int]$Offset)
    if ($Offset -lt 0 -or $Offset -gt $Text.Length) { throw ('Offset {0} liegt ausserhalb des Texts (Laenge {1}).' -f $Offset, $Text.Length) }
    $line = 1
    $lineStart = 0
    $index = $Text.IndexOf("`n")
    while ($index -ge 0 -and $index -lt $Offset) {
        $line++
        $lineStart = $index + 1
        $index = $Text.IndexOf("`n", $lineStart)
    }
    return [pscustomobject]@{ Line = $line; Column = $Offset - $lineStart + 1 }
}

# Baut den Block.
#   -Extent   ein oder mehrere AST-Knoten oder IScriptExtent, in Quellreihenfolge;
#             mehrere Anweisungen laufen wie vorher hintereinander
#   -Source/-Start/-End   ein Ausschnitt per Offset in einem gelesenen Text der Datei
#   -Prefix   Text vor dem ersten Ausschnitt (eigene Zeilen davor, z. B. 'do {')
#   -Suffix   Text nach dem letzten Ausschnitt
#   -Replace  Literal => Ersatz im Ausschnitt; jedes Literal muss vorkommen
#   -AdaptedText   die ganze Datei, zeilengleich angepasst (Traeger in
#             VirtuSphere.ScriptExecution.ps1); Zeilenzahl muss der Datei gleichen
function New-VsSourceBlock {
    [CmdletBinding(DefaultParameterSetName = 'Extent')]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Extent')][object[]]$Extent,
        [Parameter(Mandatory, ParameterSetName = 'Range')][string]$Source,
        [Parameter(Mandatory, ParameterSetName = 'Range')][int]$Start,
        [Parameter(Mandatory, ParameterSetName = 'Range')][int]$End,
        [Parameter(Mandatory, ParameterSetName = 'File')][string]$AdaptedText,
        [string]$Prefix = '',
        [string]$Suffix = '',
        [System.Collections.IDictionary]$Replace = @{}
    )
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    if (-not [System.IO.File]::Exists($fullPath)) { throw ('Skriptdatei fehlt: {0}' -f $fullPath) }

    if ($PSCmdlet.ParameterSetName -eq 'File') {
        $original = [System.IO.File]::ReadAllText($fullPath)
        $originalLines = ([regex]::Matches($original, "`n")).Count
        $adaptedLines = ([regex]::Matches($AdaptedText, "`n")).Count
        if ($adaptedLines -ne $originalLines) {
            throw ('Angepasster Text hat {0} Zeilenumbrueche, die Datei {1}: {2}' -f $adaptedLines, $originalLines, $fullPath)
        }
        $tokens = $null
        $errors = $null
        $fileAst = [System.Management.Automation.Language.Parser]::ParseInput($AdaptedText, $fullPath, [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) { throw ('Angepasster Text ist ungueltig ({0}): {1}' -f $fullPath, $errors[0].Message) }
        return $fileAst.GetScriptBlock()
    }

    $pieces = New-Object System.Collections.Generic.List[object]
    if ($PSCmdlet.ParameterSetName -eq 'Range') {
        if ($End -le $Start) { throw ('Leerer Ausschnitt ({0} bis {1}): {2}' -f $Start, $End, $fullPath) }
        $position = Get-VsSourcePosition -Text $Source -Offset $Start
        [void]$pieces.Add([pscustomobject]@{ Line = $position.Line; Column = $position.Column; Text = $Source.Substring($Start, $End - $Start) })
    } else {
        foreach ($item in @($Extent)) {
            if ($null -eq $item) { throw ('Ausschnitt fehlt (null): {0}' -f $fullPath) }
            $scriptExtent = if ($item -is [System.Management.Automation.Language.Ast]) { $item.Extent } else { $item }
            if (-not ($scriptExtent -is [System.Management.Automation.Language.IScriptExtent])) {
                throw ('Kein AST-Knoten und kein Extent: {0}' -f $item.GetType().FullName)
            }
            [void]$pieces.Add([pscustomobject]@{ Line = $scriptExtent.StartLineNumber; Column = $scriptExtent.StartColumnNumber; Text = $scriptExtent.Text })
        }
    }
    if ($pieces.Count -eq 0) { throw ('Kein Ausschnitt angegeben: {0}' -f $fullPath) }

    # Jeder Ausschnitt steht in der Datei an seiner Stelle.
    $fileText = [System.IO.File]::ReadAllText($fullPath)
    $lineStarts = New-Object System.Collections.Generic.List[int]
    $lineStarts.Add(0)
    $index = $fileText.IndexOf("`n")
    while ($index -ge 0) { $lineStarts.Add($index + 1); $index = $fileText.IndexOf("`n", $index + 1) }
    foreach ($piece in $pieces) {
        $found = $false
        if ($piece.Line -ge 1 -and $piece.Line -le $lineStarts.Count) {
            $offset = $lineStarts[$piece.Line - 1] + $piece.Column - 1
            $found = ($offset + $piece.Text.Length -le $fileText.Length) -and
                [string]::CompareOrdinal($fileText, $offset, $piece.Text, 0, $piece.Text.Length) -eq 0
        }
        if (-not $found) { throw ('Ausschnitt steht nicht an Zeile {0}, Spalte {1} von {2}.' -f $piece.Line, $piece.Column, $fullPath) }
    }

    foreach ($literal in @($Replace.Keys)) {
        $hits = 0
        foreach ($piece in $pieces) {
            if ($piece.Text.Contains([string]$literal)) {
                $hits++
                $piece.Text = $piece.Text.Replace([string]$literal, [string]$Replace[$literal])
            }
        }
        if ($hits -eq 0) { throw ("Ersatztext '{0}' kommt im Ausschnitt nicht vor: {1}" -f $literal, $fullPath) }
    }

    # Text aufbauen: vor jedem Ausschnitt nur Zeilenumbrueche und Leerzeichen.
    $builder = New-Object System.Text.StringBuilder
    $line = 1
    $column = 1
    $first = $pieces[0]
    $prefixText = $Prefix.TrimEnd("`r", "`n")
    if ($prefixText -ne '') {
        $prefixLines = ([regex]::Matches($prefixText, "`n")).Count + 1
        $prefixStart = $first.Line - $prefixLines
        if ($prefixStart -lt 1) { throw ('Kein Platz fuer {0} Vorspannzeile(n) vor Zeile {1}: {2}' -f $prefixLines, $first.Line, $fullPath) }
        [void]$builder.Append("`n" * ($prefixStart - 1)).Append($prefixText).Append("`n")
        $line = $first.Line
    }
    foreach ($piece in $pieces) {
        if ($piece.Line -gt $line) {
            [void]$builder.Append("`n" * ($piece.Line - $line))
            $line = $piece.Line
            $column = 1
            [void]$builder.Append(' ' * ($piece.Column - 1))
        } elseif ($piece.Line -eq $line -and $column -eq 1) {
            # Auf dieser Zeile steht noch nichts.
            [void]$builder.Append(' ' * ($piece.Column - 1))
        } elseif ($piece.Line -eq $line -and $piece.Column -gt $column) {
            # Hinter einem Ausschnitt auf derselben Zeile trennt ein Semikolon, wie im Original.
            [void]$builder.Append(';').Append(' ' * ($piece.Column - $column - 1))
        } else {
            throw ('Ausschnitte ueberlappen oder stehen nicht in Quellreihenfolge (Zeile {0}, Spalte {1}): {2}' -f $piece.Line, $piece.Column, $fullPath)
        }
        [void]$builder.Append($piece.Text)
        $breaks = ([regex]::Matches($piece.Text, "`n")).Count
        if ($breaks -gt 0) {
            $line += $breaks
            $column = $piece.Text.Length - $piece.Text.LastIndexOf("`n")
        } else {
            $column = $piece.Column + $piece.Text.Length
        }
    }
    [void]$builder.Append($Suffix)

    $tokens = $null
    $errors = $null
    $sliceAst = [System.Management.Automation.Language.Parser]::ParseInput($builder.ToString(), $fullPath, [ref]$tokens, [ref]$errors)
    if (@($errors).Count -gt 0) {
        throw ('Ausschnitt aus {0} ist nicht parsebar: {1} (Zeile {2})' -f $fullPath, $errors[0].Message, $errors[0].Extent.StartLineNumber)
    }
    return $sliceAst.GetScriptBlock()
}
