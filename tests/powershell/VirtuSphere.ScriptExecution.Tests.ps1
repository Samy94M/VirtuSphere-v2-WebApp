# Gegenproben zum Testtraeger der ausfuehrenden Tests (AU11): jede der drei
# Sperren muss einen ungeplanten echten Aufruf hart scheitern lassen, auch wenn
# der Produktcode die Ausnahme faengt. Die Probeskripte sind kurze Texte, kein
# Produktcode; keiner der verbotenen Befehle wird dabei ausgefuehrt.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.ScriptExecution.Tests.ps1

BeforeDiscovery {
    $script:OnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'VirtuSphere.ScriptExecution.ps1')
    $script:Guards = New-VsGuardFunctions

    function New-ProbeBlock {
        param([Parameter(Mandatory)][string]$Text, [string[]]$Known = @(), [hashtable]$Replace = @{}, [hashtable]$ReplaceFunction = @{})
        $path = Join-Path $TestDrive ('probe-' + [Guid]::NewGuid().ToString('N') + '.ps1')
        [System.IO.File]::WriteAllText($path, $Text)
        return (New-VsExecutionBlock -Path $path -Known $Known -Replace $Replace -ReplaceFunction $ReplaceFunction)
    }
}

Describe 'Sperre 1: vor dem Lauf' {
    It 'lehnt <Case> ab, bevor ein Block entsteht' -ForEach @(
        @{ Case = 'einen Befehl ohne Stellvertreter'; Text = 'Clear-Disk -Number 1 -RemoveData'; Expected = '*Befehl ohne Stellvertreter Clear-Disk*' }
        @{ Case = 'ein fremdes Programm'; Text = 'diskpart /s plan.txt'; Expected = '*Befehl ohne Stellvertreter diskpart*' }
        @{ Case = 'einen unbekannten Befehl'; Text = 'Remove-CMDevice -Name x'; Expected = '*Befehl ohne Stellvertreter Remove-CMDevice*' }
        @{ Case = 'einen modulqualifizierten Aufruf'; Text = 'Storage\Format-Volume -DriveLetter D'; Expected = '*modulqualifizierter Aufruf*' }
        @{ Case = 'einen berechneten Befehlsnamen'; Text = "& ('Format' + '-Volume') -DriveLetter D"; Expected = '*berechneter Befehlsname*' }
        @{ Case = 'einen Befehl tief in einer Funktion'; Text = 'function A { if ($true) { Stop-Computer -Force } }'; Expected = '*Befehl ohne Stellvertreter Stop-Computer*' }
    ) {
        { New-ProbeBlock -Text $Text } | Should -Throw $Expected
    }

    It 'nimmt denselben Befehl an, sobald ein Stellvertreter genannt ist' {
        New-ProbeBlock -Text 'Clear-Disk -Number 1' -Known @('Clear-Disk') | Should -BeOfType [scriptblock]
    }

    It 'lehnt einen Ersatztext ab, der nicht so oft vorkommt wie angegeben' {
        { New-ProbeBlock -Text "`$a = 'HKLM:\X'; `$b = 'HKLM:\X'" -Replace @{ "'HKLM:\X'" = @{ With = '$root'; Count = 1 } } } |
            Should -Throw '*kommt 2 Mal vor, erwartet 1*'
    }

    It 'lehnt exit in einer Funktion ab, statt es falsch abzubilden' {
        { New-ProbeBlock -Text 'function A { exit 3 }' } | Should -Throw '*exit in einer Funktion*'
    }
}

Describe 'Sperre 2: im Lauf' {
    It 'macht den Lauf rot, auch wenn der Code die Ausnahme von <Name> faengt' -ForEach @(
        @{ Name = 'Format-Volume' }, @{ Name = 'Clear-Disk' }, @{ Name = 'Remove-NetIPAddress' }, @{ Name = 'Unregister-ScheduledTask' }
        @{ Name = 'Stop-Service' }, @{ Name = 'Restart-Computer' }, @{ Name = 'Start-Process' }, @{ Name = 'Invoke-RestMethod' }, @{ Name = 'netsh.exe' }
    ) {
        $block = New-ProbeBlock -Text "try { $Name x } catch { `$null = `$_ }" -Known @($Name)
        { Invoke-VsExecutionBlock -VsBlock $block -VsGuards $script:Guards } | Should -Throw "*UNGEPLANTER ECHTER AUFRUF im Produktlauf: $Name*"
    }

    It 'sperrt jeden Befehl der Systemmodule, die dieser Rechner hat' -Skip:(-not $script:OnWindows) {
        # Abgeleitet: ein Befehl, den niemand aufgezaehlt hat, ist trotzdem gesperrt.
        foreach ($module in @('Storage', 'NetTCPIP', 'NetAdapter', 'DnsClient', 'ScheduledTasks')) {
            $commands = @((Get-Module -ListAvailable -Name $module | Select-Object -First 1).ExportedCommands.Keys)
            $commands.Count | Should -BeGreaterThan 0 -Because "$module gehoert zu Windows; ohne Befehle prueft dieser Test nichts"
            @($commands | Where-Object { -not $script:Guards.ContainsKey([string]$_) }) | Should -Be @() -Because "$module ist vollstaendig gesperrt"
        }
    }

    It 'laesst den genannten Stellvertreter anstelle des Waechters laufen' {
        $block = New-ProbeBlock -Text 'Format-Volume -DriveLetter Z' -Known @('Format-Volume')
        $script:VsEvents.Clear()
        Invoke-VsExecutionBlock -VsBlock $block -VsGuards $script:Guards -VsStandIns @{ 'Format-Volume' = { param($DriveLetter) Add-VsEvent "format $DriveLetter" } } | Out-Null
        @($script:VsEvents) | Should -Be @('format Z')
    }
}

Describe 'Sperre 3: Ziele schreibender Grundbefehle' -Skip:(-not $script:OnWindows) {
    BeforeEach {
        $script:Allowed = Join-Path $TestDrive ('allowed-' + [Guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:Allowed)
        $script:VsWriteRoots = @($script:Allowed)
        $script:VsWriteHook = $null
        $script:Outside = Join-Path $TestDrive ('outside-' + [Guid]::NewGuid().ToString('N'))
    }

    It 'haelt <Case> an und macht den Lauf rot' -ForEach @(
        @{ Case = 'New-Item ausserhalb'; Text = 'New-Item -ItemType Directory -Path $outside -Force' }
        @{ Case = 'eine Positionsangabe ausserhalb'; Text = 'New-Item $outside -ItemType Directory' }
        @{ Case = 'Copy-Item mit fremdem Ziel'; Text = 'Copy-Item -LiteralPath $inside -Destination $outside' }
        @{ Case = 'Move-Item mit fremdem Ziel'; Text = 'Move-Item -LiteralPath $inside -Destination $outside' }
        @{ Case = 'Move-Item mit fremder Quelle'; Text = 'Move-Item -LiteralPath $outside -Destination $inside' }
        @{ Case = 'Remove-Item ueber einen Punktpfad'; Text = 'Remove-Item -LiteralPath ($inside + "\..\..\" + "x") -Recurse' }
        @{ Case = 'einen Wurzelnamen als Praefix'; Text = 'New-Item -ItemType Directory -Path ($inside + "-nachbar")' }
        @{ Case = 'die echte Registry'; Text = "New-Item -Path 'HKLM:\SOFTWARE\VirtuSphere\AU11-Probe'" }
        @{ Case = 'die echte Registry ueber den Providerpfad'; Text = "Set-ItemProperty -Path 'Microsoft.PowerShell.Core\Registry::HKEY_LOCAL_MACHINE\SOFTWARE\VirtuSphere' -Name x -Value 1" }
        @{ Case = 'ein Schreiben ohne erkennbares Ziel'; Text = "'x' | Set-Content" }
    ) {
        $block = New-ProbeBlock -Text "try { $Text } catch { `$null = `$_ }"
        { Invoke-VsExecutionBlock -VsBlock $block -VsGuards $script:Guards -VsVariables @{ outside = $script:Outside; inside = $script:Allowed } } |
            Should -Throw '*UNGEPLANTER ECHTER AUFRUF im Produktlauf*'
        Test-Path -LiteralPath $script:Outside | Should -BeFalse
        Test-Path -LiteralPath ($script:Allowed + '-nachbar') | Should -BeFalse
        Test-Path -LiteralPath 'HKLM:\SOFTWARE\VirtuSphere\AU11-Probe' | Should -BeFalse
    }

    It 'laesst unter der freigegebenen Wurzel mit Schaltern und -Confirm:$false echt schreiben' {
        [System.IO.File]::WriteAllText((Join-Path $script:Allowed 'c.txt'), 'alt')
        $block = New-ProbeBlock -Text '$f = Join-Path $inside "a"; New-Item -ItemType Directory -Path $f -Force -Confirm:$false | Out-Null; Set-Content -LiteralPath (Join-Path $f "b.txt") -Value "x" -ErrorAction Stop; Move-Item -LiteralPath (Join-Path $f "b.txt") -Destination (Join-Path $inside "c.txt") -Force'
        Invoke-VsExecutionBlock -VsBlock $block -VsGuards $script:Guards -VsVariables @{ inside = $script:Allowed } | Out-Null
        (Get-Content -LiteralPath (Join-Path $script:Allowed 'c.txt')) | Should -Be 'x'
        @(Get-ChildItem -LiteralPath (Join-Path $script:Allowed 'a')).Count | Should -Be 0
    }
}

Describe 'Abbildung des Produkttexts' {
    It 'merkt den Exitcode, beendet nur den Block und laesst finally laufen' {
        $block = New-ProbeBlock -Text "try { if (`$true) { exit 4 }; Add-VsEvent 'nach exit' } finally { Add-VsEvent 'finally' }`nAdd-VsEvent 'ende'" -Known @('Add-VsEvent')
        $script:VsEvents.Clear()
        (Invoke-VsExecutionBlock -VsBlock $block -VsGuards $script:Guards).ExitCode | Should -Be 4
        @($script:VsEvents) | Should -Be @('finally')
    }

    It 'laedt keine Bibliothek ueber den Produkttext und behaelt Zeilennummer und Datei' {
        $block = New-ProbeBlock -Text ". `"`$PSScriptRoot\fehlt.ps1`"`n`nfunction Get-Ersetzt {`n    'alt'`n}`nthrow ('Wert ' + (Get-Ersetzt))" -ReplaceFunction @{ 'Get-Ersetzt' = "{ 'neu' }" }
        $result = Invoke-VsExecutionBlock -VsBlock $block -VsGuards $script:Guards
        $result.Message | Should -Be 'Wert neu'
        $result.Error.InvocationInfo.ScriptLineNumber | Should -Be 6
        $result.Error.InvocationInfo.ScriptName | Should -BeLike '*probe-*.ps1'
    }

    It 'laeuft ohne -ErrorAction Stop nach einem Fehler weiter wie ein SYSTEM-Prozess' {
        $standIn = @{ 'Set-Disk' = { [CmdletBinding()] param($Number) Write-Error 'nicht terminierend' -ErrorAction $ErrorActionPreference; } }
        $block = New-ProbeBlock -Text "Set-Disk -Number 1 2>`$null`nAdd-VsEvent 'weiter'`nSet-Disk -Number 1 -ErrorAction Stop`nAdd-VsEvent 'nie'" -Known @('Set-Disk', 'Add-VsEvent')
        $script:VsEvents.Clear()
        (Invoke-VsExecutionBlock -VsBlock $block -VsGuards $script:Guards -VsStandIns $standIn).Message | Should -Be 'nicht terminierend'
        @($script:VsEvents) | Should -Be @('weiter')
    }
}
