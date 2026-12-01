# Testtraeger fuer ausfuehrende Tests an Skripten, die beim Laden sofort
# loslaufen (AU11). Er macht aus einer Produktdatei einen Skriptblock, der den
# echten Code gegen Stellvertreter faehrt, ohne den Testrechner zu aendern.
#
# Was am Text angepasst wird, jede Stelle zeilengleich und mit Dateipfad geparst
# (Parser.ParseInput), damit Zeilennummern und der Abdeckungs-Tracer stimmen:
#   - Dot-Source einer Bibliothek   -> der Traeger laedt sie vorher selbst
#   - exit N auf oberster Ebene     -> Exitcode merken und return
#   - $PSScriptRoot                 -> Wegwerfordner
#   - die im Test genannten Literale (Registrywurzel, Mutexname, Schleifenkopf);
#     jedes muss genau so oft vorkommen, wie der Test es angibt.
# Alles andere laeuft unveraendert.
#
# Drei Sperren gegen einen ungeplanten echten Aufruf, jede mit Gegenprobe in
# VirtuSphere.ScriptExecution.Tests.ps1:
#   1. Vor dem Lauf: Jeder Befehl der Datei muss eine eigene Funktion, ein
#      Stellvertreter oder ein lesender Grundbefehl sein, sonst entsteht kein
#      Block. Modulqualifizierte und berechnete Befehlsnamen werden abgelehnt.
#   2. Im Lauf: Jeder Befehl der Systemmodule (Datentraeger, Netz, Aufgaben) und
#      jeder Befehl der Verbotsliste ohne Stellvertreter wirft. Der Aufruf wird
#      ausserdem gemerkt, damit ein catch im Produktcode ihn nicht verschluckt.
#   3. Schreibende Befehle auf Dateien und Registry laufen nur unterhalb der
#      Wurzeln, die der Test freigibt.
# Nicht abgefangen: .NET-Aufrufe ([IO.File] und aehnliche) im Produktcode und ein
# Programm, das ueber eine Variable mit vollem Pfad gestartet wird. Die ersten
# arbeiten in den hier getesteten Skripten nur mit Pfaden, die der Test vorgibt;
# das zweite kommt dort nicht vor.

$script:VsGuardedModules = @('Storage', 'NetAdapter', 'NetTCPIP', 'DnsClient', 'ScheduledTasks')
$script:VsGuardedNames = @(
    # Ohne Modul auf diesem Rechner (Linux, Server Core, fehlende MECM-Konsole)
    # gaebe es nichts abzuleiten; die Befehle der getesteten Skripte stehen hier.
    'Get-Disk', 'Set-Disk', 'Initialize-Disk', 'Clear-Disk', 'New-Partition', 'Remove-Partition', 'Resize-Partition',
    'Set-Partition', 'Get-Partition', 'Add-PartitionAccessPath', 'Format-Volume', 'Get-Volume', 'Set-Volume',
    'Get-NetAdapter', 'Rename-NetAdapter', 'Disable-NetAdapter', 'Enable-NetAdapter', 'Set-NetAdapter',
    'Get-NetIPAddress', 'New-NetIPAddress', 'Set-NetIPAddress', 'Remove-NetIPAddress', 'Get-NetRoute', 'New-NetRoute',
    'Set-NetRoute', 'Remove-NetRoute', 'Get-NetIPInterface', 'Set-NetIPInterface', 'Get-DnsClientServerAddress',
    'Set-DnsClientServerAddress', 'Get-ScheduledTask', 'New-ScheduledTask', 'Register-ScheduledTask',
    'Unregister-ScheduledTask', 'Start-ScheduledTask', 'Stop-ScheduledTask', 'Enable-ScheduledTask',
    'Disable-ScheduledTask', 'Set-ScheduledTask', 'Export-ScheduledTask', 'New-ScheduledTaskAction',
    'New-ScheduledTaskTrigger', 'New-ScheduledTaskPrincipal', 'New-ScheduledTaskSettingsSet',
    'Restart-Computer', 'Stop-Computer', 'Rename-Computer', 'Add-Computer', 'Remove-Computer', 'Checkpoint-Computer',
    'Start-Process', 'Stop-Process', 'New-Service', 'Set-Service', 'Start-Service', 'Stop-Service', 'Restart-Service',
    'Suspend-Service', 'Get-CimInstance', 'New-CimInstance', 'Set-CimInstance', 'Remove-CimInstance', 'Invoke-CimMethod',
    'Get-WmiObject', 'Invoke-WmiMethod', 'Set-WmiInstance', 'Remove-WmiObject', 'Invoke-RestMethod', 'Invoke-WebRequest',
    'Invoke-Command', 'Invoke-Expression', 'Start-Job', 'Start-Sleep', 'Read-Host', 'Set-Acl', 'Get-Acl',
    'Set-ExecutionPolicy', 'Send-MailMessage', 'Clear-RecycleBin', 'Set-Date', 'Set-TimeZone', 'Clear-EventLog',
    'diskpart', 'diskpart.exe', 'netsh', 'netsh.exe', 'schtasks', 'schtasks.exe', 'reg', 'reg.exe', 'sc.exe',
    'shutdown', 'shutdown.exe', 'bcdedit', 'bcdedit.exe', 'ipconfig', 'ipconfig.exe', 'route', 'route.exe', 'msiexec',
    'msiexec.exe', 'robocopy', 'robocopy.exe', 'icacls', 'icacls.exe', 'takeown', 'takeown.exe', 'cmd', 'cmd.exe',
    'powershell', 'powershell.exe', 'pwsh', 'pwsh.exe', 'wmic', 'wmic.exe', 'mountvol', 'mountvol.exe', 'fsutil', 'fsutil.exe'
)
# Schreibende Grundbefehle: laufen echt, aber nur unter den freigegebenen Wurzeln.
$script:VsGuardedWrites = @(
    'New-Item', 'Remove-Item', 'Set-Item', 'Clear-Item', 'Rename-Item', 'Copy-Item', 'Move-Item',
    'New-ItemProperty', 'Set-ItemProperty', 'Remove-ItemProperty', 'Clear-ItemProperty', 'Rename-ItemProperty',
    'Copy-ItemProperty', 'Move-ItemProperty', 'Set-Content', 'Add-Content', 'Clear-Content', 'Out-File'
)
$script:VsUnplannedCalls = New-Object System.Collections.Generic.List[string]
$script:VsEvents = New-Object System.Collections.Generic.List[string]
$script:VsWriteRoots = @()
$script:VsWriteHook = $null
$script:VsGuardSource = $null
$script:VsGuardBlock = {}
$script:VsExitCode = $null

function Add-VsEvent {
    param([Parameter(Mandatory)][string]$Text)
    [void]$script:VsEvents.Add($Text)
}

# Alle Befehlsnamen, die ohne Stellvertreter werfen.
function Get-VsForbiddenCommandNames {
    $names = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $script:VsGuardedNames) { [void]$names.Add($name) }
    # Aus den Manifesten, in einem Aufruf: Get-Command kann ein nie geladenes
    # CDXML-Modul auslassen und kostet je Modul rund eine Sekunde.
    foreach ($manifest in @(Get-Module -ListAvailable -Name $script:VsGuardedModules -ErrorAction SilentlyContinue)) {
        foreach ($exported in @($manifest.ExportedCommands.Keys)) { [void]$names.Add([string]$exported) }
    }
    return @($names | Sort-Object)
}

# Grundbefehle ohne Wirkung auf den Rechner: lesende und rechnende Verben der
# Grundmodule abgeleitet, dazu wenige Namen. Die Verbotsliste geht immer vor.
$script:VsHarmlessNames = $null
function Get-VsHarmlessCommandNames {
    if ($null -ne $script:VsHarmlessNames) { return , $script:VsHarmlessNames }
    $names = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $verbs = @{
        'Microsoft.PowerShell.Utility'    = @('Get', 'Write', 'Select', 'Sort', 'Group', 'Measure', 'Compare', 'ConvertFrom', 'ConvertTo', 'Format')
        'Microsoft.PowerShell.Management' = @('Get', 'Test', 'Join', 'Split', 'Resolve', 'Convert')
    }
    foreach ($module in @($verbs.Keys)) {
        foreach ($command in @(Get-Command -Module $module -Verb $verbs[$module] -ErrorAction SilentlyContinue)) { [void]$names.Add([string]$command.Name) }
    }
    foreach ($name in @('Where-Object', 'ForEach-Object', 'Out-Null', 'Out-String', 'Set-StrictMode', 'Get-Command', 'New-Object',
            'New-Guid', 'New-TimeSpan', 'Add-Member', 'Add-Type', 'Set-Variable')) { [void]$names.Add($name) }
    # Aliasse, die die Skripte fuer Pipelines benutzen duerfen.
    foreach ($alias in @('%', '?', 'where', 'foreach', 'select', 'sort')) { [void]$names.Add($alias) }
    foreach ($forbidden in $script:VsGuardedNames) { [void]$names.Remove($forbidden) }
    # Get-FileHash liegt je nach Ausgabe als Funktion im Modul Utility.
    [void]$names.Add('Get-FileHash')
    $script:VsHarmlessNames = $names
    return , $names
}

# Funktionsnamen, die eine Bibliothek definiert (ohne sie auszufuehren).
function Get-VsScriptFunctionNames {
    param([Parameter(Mandatory)][string]$Path)
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    return @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
}

function New-VsTextEdit {
    param([int]$Start, [int]$End, [AllowEmptyString()][string]$Text)
    return [pscustomobject]@{ Start = $Start; End = $End; Text = $Text }
}

# Baut aus einer Produktdatei den ausfuehrbaren Block.
#   -Replace          @{ 'Literal' = @{ With = '$Ersatz'; Count = 1 } }
#   -ReplaceFunction  @{ 'Funktionsname' = '{ param(...) ... }' } ersetzt nur den Rumpf
#   -Known            Namen der Stellvertreter und der geladenen Bibliotheksfunktionen
function New-VsExecutionBlock {
    param(
        [Parameter(Mandatory)][string]$Path,
        [hashtable]$Replace = @{},
        [hashtable]$ReplaceFunction = @{},
        [string[]]$Known = @()
    )
    $source = [System.IO.File]::ReadAllText($Path)
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, $Path, [ref]$tokens, [ref]$errors)
    if (@($errors).Count -gt 0) { throw ('Produktdatei ist syntaktisch ungueltig: {0}' -f $Path) }

    $edits = New-Object System.Collections.Generic.List[object]
    $replacedFunctions = New-Object System.Collections.Generic.List[object]
    foreach ($name in @($ReplaceFunction.Keys)) {
        $found = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true))
        if ($found.Count -ne 1) { throw ("Funktion '{0}' kommt {1} Mal vor, erwartet 1: {2}" -f $name, $found.Count, $Path) }
        $body = $found[0].Body.Extent
        $padding = "`n" * ([regex]::Matches($body.Text, "`n").Count - [regex]::Matches([string]$ReplaceFunction[$name], "`n").Count)
        [void]$edits.Add((New-VsTextEdit -Start $body.StartOffset -End $body.EndOffset -Text ([string]$ReplaceFunction[$name] + $padding)))
        [void]$replacedFunctions.Add($body)
    }
    $inReplaced = {
        param($extent)
        foreach ($body in $replacedFunctions) { if ($extent.StartOffset -ge $body.StartOffset -and $extent.EndOffset -le $body.EndOffset) { return $true } }
        return $false
    }

    foreach ($token in @($tokens | Where-Object { $_.Kind -eq [System.Management.Automation.Language.TokenKind]::Comment -and $_.Text -match '^#requires\b' })) {
        [void]$edits.Add((New-VsTextEdit -Start $token.Extent.StartOffset -End $token.Extent.EndOffset -Text ('# ' + $token.Text.Substring(1))))
    }
    foreach ($command in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot }, $true))) {
        [void]$edits.Add((New-VsTextEdit -Start $command.Extent.StartOffset -End $command.Extent.EndOffset -Text '[void]0'))
    }
    foreach ($variable in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.UserPath -eq 'PSScriptRoot' }, $true))) {
        $covered = @($edits | Where-Object { $variable.Extent.StartOffset -ge $_.Start -and $variable.Extent.EndOffset -le $_.End }).Count -gt 0
        if (-not $covered) { [void]$edits.Add((New-VsTextEdit -Start $variable.Extent.StartOffset -End $variable.Extent.EndOffset -Text '${VsTestScriptRoot}')) }
    }
    foreach ($exitStatement in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.ExitStatementAst] }, $true))) {
        if (& $inReplaced $exitStatement.Extent) { continue }
        $parent = $exitStatement.Parent
        while ($null -ne $parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst] -or
                ($parent -is [System.Management.Automation.Language.ScriptBlockAst] -and $null -ne $parent.Parent)) {
                throw ('exit in einer Funktion oder einem inneren Block ist nicht abbildbar: {0}:{1}' -f $Path, $exitStatement.Extent.StartLineNumber)
            }
            $parent = $parent.Parent
        }
        $code = if ($exitStatement.Pipeline) { $exitStatement.Pipeline.Extent.Text } else { '0' }
        [void]$edits.Add((New-VsTextEdit -Start $exitStatement.Extent.StartOffset -End $exitStatement.Extent.EndOffset -Text ('$script:VsExitCode = ' + $code + '; return')))
    }
    foreach ($literal in @($Replace.Keys)) {
        $spec = $Replace[$literal]
        $position = 0; $hits = 0
        while (($position = $source.IndexOf([string]$literal, $position, [StringComparison]::Ordinal)) -ge 0) {
            $hits++
            [void]$edits.Add((New-VsTextEdit -Start $position -End ($position + ([string]$literal).Length) -Text ([string]$spec.With)))
            $position += ([string]$literal).Length
        }
        if ($hits -ne [int]$spec.Count) { throw ("Ersatztext '{0}' kommt {1} Mal vor, erwartet {2}: {3}" -f $literal, $hits, $spec.Count, $Path) }
    }

    $ordered = @($edits | Sort-Object Start -Descending)
    for ($i = 1; $i -lt $ordered.Count; $i++) {
        if ($ordered[$i].End -gt $ordered[$i - 1].Start) { throw ('Zwei Ersetzungen ueberlappen bei Offset {0}: {1}' -f $ordered[$i - 1].Start, $Path) }
    }
    $text = $source
    foreach ($edit in $ordered) { $text = $text.Substring(0, $edit.Start) + $edit.Text + $text.Substring($edit.End) }

    $tokens = $null; $errors = $null
    $adapted = [System.Management.Automation.Language.Parser]::ParseInput($text, $Path, [ref]$tokens, [ref]$errors)
    if (@($errors).Count -gt 0) { throw ('Angepasster Text ist ungueltig ({0}): {1}' -f $Path, $errors[0].Message) }
    Assert-VsKnownCommands -Ast $adapted -Known $Known -Path $Path
    return $adapted.GetScriptBlock()
}

# Sperre 1: vor dem Lauf.
function Assert-VsKnownCommands {
    param([Parameter(Mandatory)]$Ast, [string[]]$Known = @(), [string]$Path = '-')
    $allowed = New-Object 'System.Collections.Generic.HashSet[string]' ((Get-VsHarmlessCommandNames), [StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $Known) { [void]$allowed.Add($name) }
    foreach ($name in $script:VsGuardedWrites) { [void]$allowed.Add($name) }
    foreach ($function in @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))) { [void]$allowed.Add($function.Name) }
    $problems = New-Object System.Collections.Generic.List[string]
    foreach ($command in @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))) {
        $name = $command.GetCommandName()
        $first = $command.CommandElements[0]
        if ([string]::IsNullOrEmpty($name)) {
            # Ein Skriptblock an Ort und Stelle oder in einer Variable ist selbst
            # wieder Produkttext; ein berechneter Name waere unpruefbar.
            if ($first -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -or $first -is [System.Management.Automation.Language.VariableExpressionAst]) { continue }
            [void]$problems.Add(('{0}: berechneter Befehlsname {1}' -f $command.Extent.StartLineNumber, $first.Extent.Text))
        } elseif ($name -match '\\') {
            [void]$problems.Add(('{0}: modulqualifizierter Aufruf {1}' -f $command.Extent.StartLineNumber, $name))
        } elseif (-not $allowed.Contains($name)) {
            [void]$problems.Add(('{0}: Befehl ohne Stellvertreter {1}' -f $command.Extent.StartLineNumber, $name))
        }
    }
    if ($problems.Count -gt 0) { throw ('Ungeplante Befehle in {0}: {1}' -f $Path, (@($problems | Select-Object -Unique) -join '; ')) }
}

# Sperre 3: Ziel eines schreibenden Grundbefehls.
function ConvertTo-VsComparablePath {
    param([string]$Path)
    $value = $Path -replace '^(Microsoft\.PowerShell\.Core\\)?(Registry|FileSystem)::', ''
    $value = $value -replace '^HKEY_CURRENT_USER(?=\\|$)', 'HKCU:' -replace '^HKEY_LOCAL_MACHINE(?=\\|$)', 'HKLM:'
    if ($value -match '^[A-Za-z]:\\' -or $value -match '^\\\\') { $value = [System.IO.Path]::GetFullPath($value) }
    return $value.TrimEnd('\')
}

# Zerlegt $args eines Waechters in benannte und positionale Werte. Das blosse
# Weiterreichen per @args verliert unter Windows PowerShell 5.1 die Schreibweise
# -Confirm:$false.
$script:VsSwitchParameters = @('Force', 'Recurse', 'PassThru', 'WhatIf', 'Confirm', 'NoNewline', 'Append', 'NoClobber', 'Verbose', 'Debug', 'Container')
function Split-VsArguments {
    param([object[]]$Arguments = @())
    $named = @{}
    $positional = New-Object System.Collections.Generic.List[object]
    $pending = ''
    foreach ($argument in $Arguments) {
        $marker = if ($argument -is [string]) { ([psobject]$argument).PSObject.Properties['<CommandParameterName>'] } else { $null }
        if ($null -ne $marker) {
            $name = ([string]$marker.Value).TrimEnd(':')
            if ($script:VsSwitchParameters -contains $name) { $named[$name] = $true }
            $pending = if (([string]$argument).EndsWith(':') -or $script:VsSwitchParameters -notcontains $name) { $name } else { '' }
            continue
        }
        if ($pending -ne '') { $named[$pending] = $argument } else { [void]$positional.Add($argument) }
        $pending = ''
    }
    return [pscustomobject]@{ Named = $named; Positional = $positional.ToArray() }
}

function Assert-VsWriteAllowed {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Call)
    $targets = New-Object System.Collections.Generic.List[string]
    $sourceIsTarget = $Name -notin @('Copy-Item', 'Copy-ItemProperty')
    foreach ($parameter in @('Path', 'LiteralPath', 'FilePath')) {
        if ($sourceIsTarget -and $Call.Named.ContainsKey($parameter)) { foreach ($one in @($Call.Named[$parameter])) { [void]$targets.Add([string]$one) } }
    }
    if ($Call.Named.ContainsKey('Destination')) { foreach ($one in @($Call.Named['Destination'])) { [void]$targets.Add([string]$one) } }
    $positional = @($Call.Positional | ForEach-Object { [string]$_ })
    if (-not $sourceIsTarget -and $targets.Count -eq 0) { $positional = @($positional | Select-Object -Skip 1) }
    if ($targets.Count -eq 0 -and $positional.Count -gt 0) { [void]$targets.Add($positional[0]) }
    $blocked = ($targets.Count -eq 0)
    foreach ($target in $targets) {
        $comparable = ConvertTo-VsComparablePath $target
        $inside = $false
        foreach ($root in $script:VsWriteRoots) {
            $rootPath = ConvertTo-VsComparablePath $root
            if ($comparable.Equals($rootPath, [StringComparison]::OrdinalIgnoreCase) -or
                $comparable.StartsWith($rootPath + '\', [StringComparison]::OrdinalIgnoreCase)) { $inside = $true; break }
        }
        if (-not $inside) { $blocked = $true }
    }
    if ($blocked) {
        [void]$script:VsUnplannedCalls.Add(('{0} {1}' -f $Name, ($targets -join ' -> ')))
        throw ('UNGEPLANTER ECHTER AUFRUF: {0} schreibt ausserhalb der Testwurzeln: {1}' -f $Name, ($targets -join ' -> '))
    }
    if ($null -ne $script:VsWriteHook) { & $script:VsWriteHook $Name $targets.ToArray() $Call.Named }
}

# Sperre 2 und 3 als Funktionen, die Vorrang vor Cmdlets haben.
function New-VsGuardFunctions {
    $map = @{}
    foreach ($name in (Get-VsForbiddenCommandNames)) {
        $map[$name] = [scriptblock]::Create("[void]`$script:VsUnplannedCalls.Add('$name'); throw 'UNGEPLANTER ECHTER AUFRUF: $name'")
    }
    foreach ($name in $script:VsGuardedWrites) {
        $module = if ($name -eq 'Out-File') { 'Microsoft.PowerShell.Utility' } else { 'Microsoft.PowerShell.Management' }
        $map[$name] = [scriptblock]::Create("`$VsCall = Split-VsArguments `$args`nAssert-VsWriteAllowed -Name '$name' -Call `$VsCall`n`$VsNamed = `$VsCall.Named; `$VsPositional = @(`$VsCall.Positional)`n$module\$name @VsPositional @VsNamed")
    }
    return $map
}

# Wegwerfschluessel je Suite direkt unter HKCU, darunter einer je Fall. Nicht unter
# HKCU:\Software: der Registry-Provider zaehlt bei New-Item die Geschwister jeder
# Pfadstufe auf. Das kostet dort je Aufruf rund das Zwanzigfache und bricht mit
# "keine Daten mehr" ab, wenn ein paralleler Lauf Schluessel anlegt oder loescht.
function New-VsTestRegistryRoot {
    $root = 'HKCU:\VirtuSphere-Test-AU11-' + [Guid]::NewGuid().ToString('N')
    [void][Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($root.Substring(6))
    return $root
}
function Remove-VsTestRegistryKey {
    param([string]$Path)
    if ($Path -notlike 'HKCU:\VirtuSphere-Test-AU11-*') { return }
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($Path.Substring(6), $false)
}

# Faehrt den Block in einem eigenen Scope: Bibliotheken, Waechter, Stellvertreter,
# Variablen, Produktcode. Ein ungeplanter Aufruf macht den Lauf immer rot, auch
# wenn der Produktcode die Ausnahme faengt.
function Invoke-VsExecutionBlock {
    param(
        [Parameter(Mandatory)][scriptblock]$VsBlock,
        [Parameter(Mandatory)][hashtable]$VsGuards,
        [hashtable]$VsStandIns = @{},
        [string[]]$VsLibraries = @(),
        [scriptblock]$VsAfterLibraries = {},
        [hashtable]$VsVariables = @{},
        [hashtable]$VsArguments = @{}
    )
    # Wie ein SYSTEM-Prozess: ohne -ErrorAction Stop laeuft ein Fehler weiter.
    $ErrorActionPreference = 'Continue'
    $script:VsExitCode = $null
    $script:VsUnplannedCalls.Clear()
    foreach ($VsItem in $VsLibraries) { . $VsItem }
    . $VsAfterLibraries
    # Ein gemeinsamer Block statt ueber 400 einzelner Set-Item: rund ein Zehntel der Zeit je Lauf.
    if (-not [object]::ReferenceEquals($script:VsGuardSource, $VsGuards)) {
        $script:VsGuardBlock = [scriptblock]::Create((@($VsGuards.Keys | ForEach-Object { 'function {0} {{ {1} }}' -f $_, $VsGuards[$_] }) -join "`n"))
        $script:VsGuardSource = $VsGuards
    }
    . $script:VsGuardBlock
    foreach ($VsItem in @($VsStandIns.Keys)) { Microsoft.PowerShell.Management\Set-Item -Path ('function:' + $VsItem) -Value $VsStandIns[$VsItem] }
    foreach ($VsItem in @($VsVariables.Keys)) { Set-Variable -Name $VsItem -Value $VsVariables[$VsItem] }
    $VsThrown = $null
    try {
        . $VsBlock @VsArguments | Out-Null
    } catch {
        $VsThrown = $_
    }
    if ($script:VsUnplannedCalls.Count -gt 0) {
        throw ('UNGEPLANTER ECHTER AUFRUF im Produktlauf: {0}' -f (@($script:VsUnplannedCalls | Select-Object -Unique) -join ', '))
    }
    return [pscustomobject]@{
        ExitCode = $script:VsExitCode
        Error    = $VsThrown
        Message  = $(if ($null -ne $VsThrown) { [string]$VsThrown.Exception.Message } else { '' })
    }
}
