# AU11, T-04: client_staticip.ps1 laeuft vollstaendig gegen Netzadapter im
# Speicher. Echt laufen der ganze Skriptrumpf mit Rueckweg, der Netzplan und die
# Snapshotfunktionen aus Client-Common sowie Status und Verwaltungsnachweis in
# einem Wegwerfschluessel unter HKCU. Stellvertreter sind die Net-Cmdlets, die
# Phasenmeldung und die Pausen.
#
# Die Stellvertreter melden Fehler wie die echten Cmdlets nicht-terminierend
# (Write-Error). "still" heisst: ohne Fehler zurueck, aber nichts getan. Das
# Modell sagt nichts darueber, was Windows mit DHCP-Werten von sich aus tut;
# Karten mit DHCP starten deshalb ohne DNS-Server.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.ClientStaticIpExecution.Tests.ps1

BeforeDiscovery {
    $script:OnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT

    # Jeder Schritt der Umstellung statisch -> statisch: Fehler oder stille
    # Wirkungslosigkeit. Danach steht der Adapter wie vor dem Lauf.
    $script:StaticFaults = @(
        @{ Step = 'rename';      Kind = 'error'; Message = '*eingespielt: rename*' }
        @{ Step = 'rename';      Kind = 'still'; Message = "*Adapter heisst nach dem Umbenennen 'Ethernet0' statt 'LAN'*" }
        @{ Step = 'removeaddr';  Kind = 'error'; Message = '*eingespielt: removeaddr*' }
        @{ Step = 'removeroute'; Kind = 'error'; Message = '*eingespielt: removeroute*' }
        @{ Step = 'dhcp';        Kind = 'error'; Message = '*eingespielt: dhcp*' }
        @{ Step = 'dhcp';        Kind = 'still'; Message = '*weiterhin auf Dhcp=Enabled*' }
        @{ Step = 'newaddr';     Kind = 'error'; Message = '*eingespielt: newaddr*' }
        @{ Step = 'newaddr';     Kind = 'still'; Message = '*nicht sichtbar*' }
        @{ Step = 'newroute';    Kind = 'error'; Message = '*eingespielt: newroute*' }
        @{ Step = 'newroute';    Kind = 'still'; Message = '*Gateway 192.0.2.129 fehlt*' }
        @{ Step = 'dns';         Kind = 'error'; Message = '*eingespielt: dns*' }
        @{ Step = 'dns';         Kind = 'still'; Message = '*DNS-Server entsprechen*' }
        @{ Step = 'zustand';     Kind = 'Duplicate'; Message = '*im Zustand Duplicate*' }
        @{ Step = 'zustand';     Kind = 'Invalid'; Message = '*im Zustand Invalid*' }
        @{ Step = 'zustand';     Kind = 'Tentative'; Message = '*blieb 15 Sekunden Tentative*' }
        @{ Step = 'nachweis';    Kind = 'error'; Message = '*eingespielt: Registry gesperrt*' }
    )
    $script:DhcpFaults = @(
        @{ Step = 'rename';      Kind = 'error'; Message = '*eingespielt: rename*' }
        @{ Step = 'rename';      Kind = 'still'; Message = "*Adapter heisst nach dem Umbenennen 'Ethernet0' statt 'LAN'*" }
        @{ Step = 'removeaddr';  Kind = 'error'; Message = '*eingespielt: removeaddr*' }
        @{ Step = 'removeroute'; Kind = 'error'; Message = '*eingespielt: removeroute*' }
        @{ Step = 'dhcp';        Kind = 'error'; Message = '*eingespielt: dhcp*' }
        @{ Step = 'dhcp';        Kind = 'still'; Message = '*weiterhin auf Dhcp=Disabled*' }
        @{ Step = 'dnsreset';    Kind = 'error'; Message = '*eingespielt: dnsreset*' }
        @{ Step = 'nachweis';    Kind = 'error'; Message = '*eingespielt: Registry gesperrt*' }
    )
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'VirtuSphere.ScriptExecution.ps1')
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:ClientsDir = Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'clients'
    $script:StaticScript = Join-Path $script:ClientsDir 'client_staticip.ps1'
    $script:Libraries = @((Join-Path $script:ClientsDir 'VirtuSphere-Client-Common.ps1'))
    $script:Mac1 = '00:50:56:AA:BB:01'
    $script:Mac2 = '00:50:56:AA:BB:02'

    function New-TestAdapter {
        param([int]$Index, [string]$Name, [string]$Mac, [string]$Dhcp = 'Enabled', [string[]]$Dns = @(), [object[]]$Addresses = @(), [string[]]$Gateways = @(), [string]$Status = 'Up', [string]$Media = '802.3')
        return @{ Index = $Index; Name = $Name; Mac = $Mac; Dhcp = $Dhcp; Dns = @($Dns); Addresses = @($Addresses); Gateways = @($Gateways); Status = $Status; Media = $Media }
    }
    function New-TestAddress { param([string]$Ip, [int]$Prefix = 24, [string]$State = 'Preferred') return @{ Ip = $Ip; Prefix = $Prefix; State = $State } }
    function Find-Net { param([int]$Index) return @($script:Net | Where-Object { $_.Index -eq $Index })[0] }
    function Get-NetSnapshot {
        param([int]$Index)
        $net = Find-Net $Index
        return ('name={0} dhcp={1} dns={2} addr={3} gw={4}' -f $net.Name, $net.Dhcp, ($net.Dns -join ','), ((@($net.Addresses) | ForEach-Object { '{0}/{1}' -f $_.Ip, $_.Prefix } | Sort-Object) -join ','), ((@($net.Gateways) | Sort-Object) -join ','))
    }
    # Ein Schritt am Adapter: Ereignis, eingespielter Fehler, Haken danach.
    function Test-NetStep {
        param([string]$Step, [int]$Index, [string]$Text = '')
        Add-VsEvent ('{0} {1} {2}' -f $Step, $Index, $Text).TrimEnd()
        if ($script:Fault.Step -eq $Step -and $script:Fault.Index -eq $Index -and ($script:Fault.Text -eq '' -or $script:Fault.Text -eq $Text)) { return $script:Fault.Kind }
        return ''
    }
    function Invoke-NetHook {
        param([string]$Step, [int]$Index)
        if ($script:Hook.Step -eq $Step -and $script:Hook.Index -eq $Index) {
            # Einmal: der Rueckweg ruft dieselben Cmdlets.
            $script:Hook.Step = ''
            & $script:Hook.Run (Find-Net $Index)
        }
    }

    $script:StandIns = @{
        'Write-VsClientLog' = { param([Parameter(Position = 0)][string]$Message, [string]$Level = 'INFO', [string]$Context = '-') [void]$script:ClientLog.Add([pscustomobject]@{ Level = $Level; Message = $Message }) }
        'Initialize-VsClientLog' = { param($Component) }
        'Send-VsPhase' = { param($Mac, $Phase, $PhaseEvent, $Detail) [void]$script:Phases.Add(('{0} {1}' -f $Phase, $PhaseEvent)); $script:PhaseDetail = [string]$Detail; Add-VsEvent ('phase {0}' -f $PhaseEvent) }
        'Start-Sleep' = { param($Seconds) $script:Slept += $Seconds; if ($script:OnSleep) { & $script:OnSleep } }
        'Get-NetAdapter' = {
            [CmdletBinding()] param([int]$InterfaceIndex = -1)
            if ($script:Fault.Step -eq 'adapterliste') { Write-Error 'eingespielt: adapterliste'; return }
            foreach ($net in $script:Net) { if ($InterfaceIndex -lt 0 -or $net.Index -eq $InterfaceIndex) { [pscustomobject]@{ Name = $net.Name; MacAddress = $net.Mac -replace ':', '-'; ifIndex = $net.Index; Status = $net.Status; PhysicalMediaType = $net.Media } } }
        }
        'Rename-NetAdapter' = {
            [CmdletBinding()] param($InputObject, $NewName, [bool]$Confirm = $true)
            if ($Confirm) { throw 'Rename-NetAdapter ohne -Confirm:$false haengt unter SYSTEM' }
            $fault = Test-NetStep 'rename' $InputObject.ifIndex $NewName
            if ($fault -eq 'error') { Write-Error 'eingespielt: rename'; return }
            # 'still': ohne Fehler zurueck, der Name bleibt (AW1, Befund AU11-B5).
            if ($fault -ne 'still') { (Find-Net $InputObject.ifIndex).Name = $NewName }
        }
        'Get-NetIPInterface' = { [CmdletBinding()] param($InterfaceIndex, $AddressFamily) [pscustomobject]@{ Dhcp = (Find-Net $InterfaceIndex).Dhcp } }
        'Set-NetIPInterface' = {
            [CmdletBinding()] param($InterfaceIndex, $AddressFamily, $Dhcp)
            $fault = Test-NetStep 'dhcp' $InterfaceIndex $Dhcp
            if ($fault -eq 'error') { Write-Error 'eingespielt: dhcp'; return }
            if ($fault -ne 'still') { (Find-Net $InterfaceIndex).Dhcp = $Dhcp }
            Invoke-NetHook 'dhcp' $InterfaceIndex
        }
        'Get-DnsClientServerAddress' = { [CmdletBinding()] param($InterfaceIndex, $AddressFamily) [pscustomobject]@{ ServerAddresses = @((Find-Net $InterfaceIndex).Dns) } }
        'Set-DnsClientServerAddress' = {
            [CmdletBinding()] param($InterfaceIndex, $ServerAddresses, [switch]$ResetServerAddresses)
            $step = if ($ResetServerAddresses) { 'dnsreset' } else { 'dns' }
            $fault = Test-NetStep $step $InterfaceIndex ((@($ServerAddresses) | Where-Object { $_ }) -join ',')
            if ($fault -eq 'error') { Write-Error "eingespielt: $step"; return }
            if ($fault -ne 'still') { (Find-Net $InterfaceIndex).Dns = $(if ($ResetServerAddresses) { @() } else { @($ServerAddresses) }) }
            Invoke-NetHook $step $InterfaceIndex
        }
        'Get-NetIPAddress' = {
            [CmdletBinding()] param($InterfaceIndex, $AddressFamily, $IPAddress)
            $hits = @((Find-Net $InterfaceIndex).Addresses | Where-Object { $_.Ip -eq $IPAddress })
            if ($hits.Count -eq 0) { Write-Error 'Adresse nicht gefunden'; return }
            foreach ($hit in $hits) { [pscustomobject]@{ IPAddress = $hit.Ip; PrefixLength = $hit.Prefix; AddressState = $hit.State } }
        }
        'New-NetIPAddress' = {
            [CmdletBinding()] param($InterfaceIndex, $IPAddress, $PrefixLength, [bool]$Confirm = $true)
            if ($Confirm) { throw 'New-NetIPAddress ohne -Confirm:$false' }
            $fault = Test-NetStep 'newaddr' $InterfaceIndex "$IPAddress/$PrefixLength"
            if ($fault -eq 'error') { Write-Error 'eingespielt: newaddr'; return }
            if ($fault -eq 'still') { return }
            $net = Find-Net $InterfaceIndex
            if (@($net.Addresses | Where-Object { $_.Ip -eq $IPAddress }).Count -gt 0) { Write-Error 'Adresse besteht schon'; return }
            $state = if ($script:Fault.Step -eq 'zustand' -and $script:Fault.Index -eq $InterfaceIndex) { $script:Fault.Kind } else { $script:NewAddressState }
            $net.Addresses += @((New-TestAddress -Ip $IPAddress -Prefix $PrefixLength -State $state))
            Invoke-NetHook 'newaddr' $InterfaceIndex
        }
        'Remove-NetIPAddress' = {
            [CmdletBinding()] param($InterfaceIndex, $AddressFamily, $IPAddress, [bool]$Confirm = $true)
            if ($Confirm) { throw 'Remove-NetIPAddress ohne -Confirm:$false haengt unter SYSTEM' }
            if (-not $IPAddress) { throw 'ohne -IPAddress entfernt das Cmdlet jede Adresse der Karte' }
            if (Test-NetStep 'removeaddr' $InterfaceIndex $IPAddress) { Write-Error 'eingespielt: removeaddr'; return }
            $net = Find-Net $InterfaceIndex
            $net.Addresses = @($net.Addresses | Where-Object { $_.Ip -ne $IPAddress })
        }
        'Get-NetRoute' = {
            [CmdletBinding()] param($InterfaceIndex, $AddressFamily, $DestinationPrefix, $NextHop)
            if ($DestinationPrefix -ne '0.0.0.0/0') { throw "unerwartete Route $DestinationPrefix" }
            $hits = @((Find-Net $InterfaceIndex).Gateways | Where-Object { $_ -eq $NextHop })
            if ($hits.Count -eq 0) { Write-Error 'Route nicht gefunden'; return }
            foreach ($hit in $hits) { [pscustomobject]@{ NextHop = $hit } }
        }
        'New-NetRoute' = {
            [CmdletBinding()] param($InterfaceIndex, $AddressFamily, $DestinationPrefix, $NextHop)
            $fault = Test-NetStep 'newroute' $InterfaceIndex $NextHop
            if ($fault -eq 'error') { Write-Error 'eingespielt: newroute'; return }
            if ($fault -ne 'still') { (Find-Net $InterfaceIndex).Gateways += @($NextHop) }
            Invoke-NetHook 'newroute' $InterfaceIndex
        }
        'Remove-NetRoute' = {
            [CmdletBinding()] param($InterfaceIndex, $AddressFamily, $DestinationPrefix, $NextHop, [bool]$Confirm = $true)
            if ($Confirm) { throw 'Remove-NetRoute ohne -Confirm:$false haengt unter SYSTEM' }
            if (-not $NextHop) { throw 'ohne -NextHop entfernt das Cmdlet jede Standardroute der Karte' }
            if (Test-NetStep 'removeroute' $InterfaceIndex $NextHop) { Write-Error 'eingespielt: removeroute'; return }
            $net = Find-Net $InterfaceIndex
            $net.Gateways = @($net.Gateways | Where-Object { $_ -ne $NextHop })
        }
    }

    $script:OnWindowsRun = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    if ($script:OnWindowsRun) {
        $script:SuiteKey = New-VsTestRegistryRoot
        $script:Guards = New-VsGuardFunctions
        $known = @($script:StandIns.Keys) + @($script:Libraries | ForEach-Object { Get-VsScriptFunctionNames -Path $_ })
        $script:Block = New-VsExecutionBlock -Path $script:StaticScript -Known $known -Replace @{
            "'HKLM:\SOFTWARE\VirtuSphere'" = @{ With = '$VsTestRegistryPath'; Count = 1 }
        }
    }

    function New-Target {
        param([string]$Mac, [string]$Name, [string]$Mode = 'static', [string]$Ip = '', [string]$Subnet = '', [string]$Gateway = '', [string]$Dns1 = '', [string]$Dns2 = '')
        return @{ mac = $Mac; vlan = $Name; mode = $Mode; ip = $Ip; subnet = $Subnet; gateway = $Gateway; dns1 = $Dns1; dns2 = $Dns2 }
    }
    function Set-Targets {
        param([object[]]$Targets)
        $interfaces = Join-Path $script:TestKey ('Snapshots\{0}\Interfaces' -f ('a' * 32))
        if (Test-Path -LiteralPath $interfaces) { Remove-Item -LiteralPath $interfaces -Recurse -Force }
        New-Item -Path $interfaces -Force | Out-Null
        for ($i = 0; $i -lt $Targets.Count; $i++) {
            $key = Join-Path $interfaces "Interface$i"
            New-Item -Path $key -Force | Out-Null
            foreach ($name in $Targets[$i].Keys) { New-ItemProperty -Path $key -Name $name -Value $Targets[$i][$name] | Out-Null }
        }
        New-ItemProperty -Path (Split-Path $interfaces -Parent) -Name 'InterfaceCount' -Value $Targets.Count -Force | Out-Null
    }
    function Set-Managed {
        param([string]$Mac, [string]$Mode, [string]$Ip = '', [int]$Prefix = 0, [string]$Gateway = '', [string]$Dns = '')
        $key = Join-Path $script:TestKey ('staticip\Managed\' + ($Mac -replace ':', ''))
        New-Item -Path $key -Force | Out-Null
        foreach ($pair in @(@('Mode', $Mode), @('Ip', $Ip), @('Prefix', [string]$Prefix), @('Gateway', $Gateway), @('Dns', $Dns))) { New-ItemProperty -Path $key -Name $pair[0] -Value $pair[1] | Out-Null }
    }
    function Get-Managed {
        param([string]$Mac)
        $key = Join-Path $script:TestKey ('staticip\Managed\' + ($Mac -replace ':', ''))
        if (-not (Test-Path -LiteralPath $key)) { return '' }
        $value = Get-ItemProperty -LiteralPath $key
        return ('{0} {1}/{2} gw={3} dns={4}' -f $value.Mode, $value.Ip, $value.Prefix, $value.Gateway, $value.Dns)
    }
    function Initialize-NetCase {
        $script:TestKey = Join-Path $script:SuiteKey ([Guid]::NewGuid().ToString('N'))
        $root = Join-Path $script:TestKey ('Snapshots\' + ('a' * 32))
        New-Item -Path $root -Force | Out-Null
        foreach ($pair in @(@('SnapshotSchema', 1), @('SnapshotState', 'published'), @('rollout_revision', 7))) { New-ItemProperty -Path $root -Name $pair[0] -Value $pair[1] | Out-Null }
        New-ItemProperty -Path $script:TestKey -Name 'ActiveSnapshot' -Value ('a' * 32) | Out-Null
        New-ItemProperty -Path $script:TestKey -Name 'SetupState' -Value 'complete' | Out-Null
        $script:ClientLog = New-Object System.Collections.Generic.List[object]
        $script:Phases = New-Object System.Collections.Generic.List[string]
        $script:PhaseDetail = ''
        $script:Fault = @{ Step = ''; Index = -1; Kind = ''; Text = '' }
        $script:Hook = @{ Step = ''; Index = -1; Run = $null }
        $script:OnSleep = $null
        $script:Slept = 0
        $script:NewAddressState = 'Preferred'
        $script:VsEvents.Clear()
        $script:VsWriteRoots = @($script:TestKey)
        $script:VsWriteHook = {
            param($Name, $Targets, $Named)
            # Einmal: der Rueckweg schreibt den alten Nachweis ueber dasselbe
            # Cmdlet. Kind 'dauerhaft' trifft auch den Rueckweg.
            if ($script:Fault.Step -eq 'nachweis' -and ($script:Fault.Kind -eq 'dauerhaft' -or -not $script:NachweisFired) -and $Name -eq 'New-ItemProperty' -and [string]$Targets[0] -like ('*\Managed\' + $script:FaultMac) -and [string]$Named['Name'] -eq 'Ip') { $script:NachweisFired = $true; throw 'eingespielt: Registry gesperrt' }
        }
        $script:NachweisFired = $false
        $script:FaultMac = $script:Mac1 -replace ':', ''
        # Karte 1: bisher verwaltet statisch, jemand hat DHCP wieder eingeschaltet
        # und eine fremde Adresse ergaenzt. Karte 2: DHCP.
        $script:Net = @(
            (New-TestAdapter -Index 11 -Name 'Ethernet0' -Mac $script:Mac1 -Dhcp 'Enabled' -Dns @('192.0.2.53') -Addresses @((New-TestAddress '192.0.2.10'), (New-TestAddress '192.0.2.200')) -Gateways @('192.0.2.1')),
            (New-TestAdapter -Index 12 -Name 'Ethernet1' -Mac $script:Mac2)
        )
        Set-Managed -Mac $script:Mac1 -Mode 'static' -Ip '192.0.2.10' -Prefix 24 -Gateway '192.0.2.1' -Dns '192.0.2.53'
        $script:Target1 = New-Target -Mac $script:Mac1 -Name 'LAN' -Ip '192.0.2.130' -Subnet '255.255.255.128' -Gateway '192.0.2.129' -Dns1 '192.0.2.151' -Dns2 '192.0.2.152'
        $script:Target2 = New-Target -Mac $script:Mac2 -Name 'Backup' -Ip '192.0.2.230' -Subnet '255.255.255.240'
        Set-Targets @($script:Target1, $script:Target2)
    }
    function Clear-NetCase {
        $script:VsWriteHook = $null
        Remove-VsTestRegistryKey -Path $script:TestKey
    }
    function Invoke-StaticIp {
        $script:VsEvents.Clear(); $script:Phases.Clear(); $script:ClientLog.Clear()
        $result = Invoke-VsExecutionBlock -VsBlock $script:Block -VsGuards $script:Guards -VsStandIns $script:StandIns -VsLibraries $script:Libraries `
            -VsAfterLibraries { $script:VsRegistryBase = $script:TestKey } `
            -VsVariables @{ VsTestRegistryPath = $script:TestKey; VsTestScriptRoot = $TestDrive }
        $result.Message | Should -Be ''
        return $result
    }
    function Get-NetSteps { param([int]$Index = 0) return @($script:VsEvents | Where-Object { $_ -match '^(rename|removeaddr|removeroute|dhcp|newaddr|newroute|dns|dnsreset) (\d+)' -and ($Index -eq 0 -or [int]$Matches[2] -eq $Index) }) }
    function Get-Status { param([string]$Name) return (Get-ItemProperty -LiteralPath (Join-Path $script:TestKey 'staticip')).$Name }
    function Get-ErrorLog { return ((@($script:ClientLog | Where-Object { $_.Level -eq 'ERROR' }) | ForEach-Object { $_.Message }) -join ' || ') }
    function Assert-Failed {
        param($Result, [string]$Message, [string]$Detail)
        $Result.ExitCode | Should -Be 1
        @($script:Phases) | Should -Be @('staticip started', 'staticip failed')
        Get-Status 'installed' | Should -Be 0
        Get-ErrorLog | Should -BeLike $Message
        if ($Detail) { $script:PhaseDetail | Should -Be $Detail }
    }
}

AfterAll {
    if ($script:OnWindowsRun) { Remove-VsTestRegistryKey -Path $script:SuiteKey }
}

Describe 'client_staticip im Lauf (AU11 T-04)' -Skip:(-not $script:OnWindows) {
    BeforeEach { Initialize-NetCase }
    AfterEach { Clear-NetCase }

    Context 'Erfolg' {
        It 'ersetzt genau die verwalteten Werte, laesst Fremdes stehen und meldet vorher' {
            $result = Invoke-StaticIp

            $result.ExitCode | Should -Be 0
            @($script:VsEvents) | Should -Be @(
                'phase started'
                'rename 11 LAN', 'removeaddr 11 192.0.2.10', 'removeroute 11 192.0.2.1', 'dhcp 11 Disabled', 'newaddr 11 192.0.2.130/25', 'newroute 11 192.0.2.129', 'dns 11 192.0.2.151,192.0.2.152'
                'rename 12 Backup', 'dhcp 12 Disabled', 'newaddr 12 192.0.2.230/28'
                'phase finished'
            )
            Get-NetSnapshot 11 | Should -Be 'name=LAN dhcp=Disabled dns=192.0.2.151,192.0.2.152 addr=192.0.2.130/25,192.0.2.200/24 gw=192.0.2.129'
            Get-NetSnapshot 12 | Should -Be 'name=Backup dhcp=Disabled dns= addr=192.0.2.230/28 gw='
            Get-Managed $script:Mac1 | Should -Be 'static 192.0.2.130/25 gw=192.0.2.129 dns=192.0.2.151,192.0.2.152'
            Get-Managed $script:Mac2 | Should -Be 'static 192.0.2.230/28 gw= dns='
            Get-Status 'installed' | Should -Be 1
            $script:PhaseDetail | Should -Be 'applied=2 (static=2 dhcp=0) failed=0 targets=2'
        }

        It 'aendert im zweiten Lauf nichts mehr' {
            (Invoke-StaticIp).ExitCode | Should -Be 0
            $before = @((Get-NetSnapshot 11), (Get-NetSnapshot 12))
            (Invoke-StaticIp).ExitCode | Should -Be 0
            Get-NetSteps | Should -Be @()
            @((Get-NetSnapshot 11), (Get-NetSnapshot 12)) | Should -Be $before
        }

        It 'stellt eine verwaltete statische Karte auf DHCP zurueck und nimmt nur ihre eigenen Werte weg' {
            (Find-Net 11).Dhcp = 'Disabled'
            Set-Targets @((New-Target -Mac $script:Mac1 -Name 'Ethernet0' -Mode 'dhcp'))
            (Invoke-StaticIp).ExitCode | Should -Be 0
            Get-NetSteps | Should -Be @('removeaddr 11 192.0.2.10', 'removeroute 11 192.0.2.1', 'dhcp 11 Enabled', 'dnsreset 11')
            Get-NetSnapshot 11 | Should -Be 'name=Ethernet0 dhcp=Enabled dns= addr=192.0.2.200/24 gw='
            Get-Managed $script:Mac1 | Should -Be 'dhcp /0 gw= dns='
            $script:PhaseDetail | Should -Be 'applied=1 (static=0 dhcp=1) failed=0 targets=1'
        }

        It 'laesst ohne Verwaltungsnachweis jede vorhandene Adresse und Route stehen' {
            Remove-Item -LiteralPath (Join-Path $script:TestKey 'staticip') -Recurse -Force
            (Invoke-StaticIp).ExitCode | Should -Be 0
            @(Get-NetSteps | Where-Object { $_ -like 'remove*' }) | Should -Be @()
            Get-NetSnapshot 11 | Should -Be 'name=LAN dhcp=Disabled dns=192.0.2.151,192.0.2.152 addr=192.0.2.10/24,192.0.2.130/25,192.0.2.200/24 gw=192.0.2.1,192.0.2.129'
        }

        It 'wartet auf eine Adresse, die erst nach der Konfliktpruefung nutzbar wird' {
            Set-Targets @($script:Target1)
            $script:NewAddressState = 'Tentative'
            $script:OnSleep = { if ($script:Slept -ge 3) { foreach ($net in $script:Net) { foreach ($address in $net.Addresses) { $address.State = 'Preferred' } } } }
            (Invoke-StaticIp).ExitCode | Should -Be 0
            $script:Slept | Should -Be 3
        }

        It 'behaelt bei leerem DNS-Soll den vorhandenen DNS-Stand' {
            $script:Target1.dns1 = ''; $script:Target1.dns2 = ''
            Set-Targets @($script:Target1)
            (Invoke-StaticIp).ExitCode | Should -Be 0
            (Find-Net 11).Dns | Should -Be @('192.0.2.53')
        }
    }

    Context 'Abbruch auf dem Weg zu statisch' {
        It 'stellt Karte 1 nach <Step> (<Kind>) vollstaendig zurueck und konfiguriert Karte 2' -ForEach $script:StaticFaults {
            $before = Get-NetSnapshot 11
            $managed = Get-Managed $script:Mac1
            $script:Fault = @{ Step = $Step; Index = 11; Kind = $Kind; Text = '' }
            # Der Rueckweg benutzt dieselben Cmdlets: der Fehler gilt nur dem Hinweg.
            if ($Step -eq 'dhcp') { $script:Fault.Text = 'Disabled' }
            if ($Step -eq 'rename') { $script:Fault.Text = 'LAN' }
            if ($Step -eq 'removeaddr') { $script:Fault.Text = '192.0.2.10' }
            if ($Step -eq 'removeroute') { $script:Fault.Text = '192.0.2.1' }
            if ($Step -eq 'newaddr') { $script:Fault.Text = '192.0.2.130/25' }
            if ($Step -eq 'newroute') { $script:Fault.Text = '192.0.2.129' }
            if ($Step -eq 'dns') { $script:Fault.Text = '192.0.2.151,192.0.2.152' }

            $result = Invoke-StaticIp

            Assert-Failed -Result $result -Message $Message -Detail 'applied=1 (static=1 dhcp=0) failed=1 targets=2'
            Get-NetSnapshot 11 | Should -Be $before
            @($script:ClientLog | Where-Object { $_.Message -like '*Rueckfall*' }) | Should -Be @()
            # Auch wenn der Nachweis selbst scheitert, steht danach der alte
            # (AU14, Befund AU11-B3).
            Get-Managed $script:Mac1 | Should -Be $managed
            Get-NetSnapshot 12 | Should -Be 'name=Backup dhcp=Disabled dns= addr=192.0.2.230/28 gw='

            # Ohne den Fehler kommt der naechste Lauf ans Ziel und nimmt die
            # alte eigene Adresse weg: keine zwei Adressen, keine zwei Gateways.
            $script:Fault = @{ Step = ''; Index = -1; Kind = ''; Text = '' }
            (Invoke-StaticIp).ExitCode | Should -Be 0
            Get-NetSnapshot 11 | Should -Be 'name=LAN dhcp=Disabled dns=192.0.2.151,192.0.2.152 addr=192.0.2.130/25,192.0.2.200/24 gw=192.0.2.129'
            Get-NetSteps -Index 12 | Should -Be @()
        }

        It 'legt nach gescheitertem Nachweis ohne frueheren Nachweis keinen halben an (AU14, B3)' {
            Remove-Item -LiteralPath (Join-Path $script:TestKey ('staticip\Managed\' + $script:FaultMac)) -Recurse -Force
            $script:Fault = @{ Step = 'nachweis'; Index = 11; Kind = 'error'; Text = '' }
            $result = Invoke-StaticIp
            Assert-Failed -Result $result -Message '*eingespielt: Registry gesperrt*' -Detail 'applied=1 (static=1 dhcp=0) failed=1 targets=2'
            Get-Managed $script:Mac1 | Should -Be '' -Because 'ein nicht erreichter Zielstand wird nie als verwaltet festgeschrieben'
            @($script:ClientLog | Where-Object { $_.Message -like '*Rueckfall*' }) | Should -Be @()
        }

        It 'leert den alten Nachweis nicht, auch wenn die Registry auch im Rueckweg gesperrt bleibt (AU14, B3)' {
            $before = Get-NetSnapshot 11
            $managed = Get-Managed $script:Mac1
            $script:Fault = @{ Step = 'nachweis'; Index = 11; Kind = 'dauerhaft'; Text = '' }
            Assert-Failed -Result (Invoke-StaticIp) -Message '*eingespielt: Registry gesperrt*' -Detail 'applied=1 (static=1 dhcp=0) failed=1 targets=2'
            Get-Managed $script:Mac1 | Should -Be $managed -Because 'ein vorhandener Nachweis wird nie vorab geleert'
            Get-NetSnapshot 11 | Should -Be $before
            $warn = @($script:ClientLog | Where-Object { $_.Level -eq 'WARN' -and $_.Message -like '*Rueckfall*' })
            $warn | Should -HaveCount 1
            $warn[0].Message | Should -BeLike '*(1 Schritt(e) gescheitert): Nachweis: eingespielt: Registry gesperrt'
        }

        It 'stellt nach gescheitertem Nachweis den alten wieder her, auch wenn der Rueckweg sonst scheitert (AU14, B3/B6)' {
            # Hinweg scheitert am Nachweis, im Rueckweg scheitern Route und Name.
            $standIns = $script:StandIns.Clone()
            $standIns['Remove-NetRoute'] = { [CmdletBinding()] param($InterfaceIndex, $AddressFamily, $DestinationPrefix, $NextHop, [bool]$Confirm = $true) if ($NextHop -eq '192.0.2.129') { Write-Error 'eingespielt: Rueckweg Route'; return }; (Find-Net $InterfaceIndex).Gateways = @((Find-Net $InterfaceIndex).Gateways | Where-Object { $_ -ne $NextHop }) }
            $script:Fault = @{ Step = 'nachweis'; Index = 11; Kind = 'error'; Text = '' }
            $standIns['Rename-NetAdapter'] = { [CmdletBinding()] param($InputObject, $NewName, [bool]$Confirm = $true) if ($NewName -eq 'Ethernet0') { Write-Error 'eingespielt: Rueckweg Name'; return }; Add-VsEvent ('rename {0} {1}' -f $InputObject.ifIndex, $NewName); (Find-Net $InputObject.ifIndex).Name = $NewName }
            $original = $script:StandIns
            $script:StandIns = $standIns
            try { $result = Invoke-StaticIp } finally { $script:StandIns = $original }
            Assert-Failed -Result $result -Message '*eingespielt: Registry gesperrt*' -Detail 'applied=1 (static=1 dhcp=0) failed=1 targets=2'
            Get-Managed $script:Mac1 | Should -Be 'static 192.0.2.10/24 gw=192.0.2.1 dns=192.0.2.53'
            Get-NetSnapshot 11 | Should -Be 'name=LAN dhcp=Enabled dns=192.0.2.53 addr=192.0.2.10/24,192.0.2.200/24 gw=192.0.2.1,192.0.2.129'
            $warn = @($script:ClientLog | Where-Object { $_.Level -eq 'WARN' -and $_.Message -like '*Rueckfall*' })
            $warn | Should -HaveCount 1
            $warn[0].Message | Should -BeLike '*(2 Schritt(e) gescheitert)*neue Route*eingespielt: Rueckweg Route*Name*eingespielt: Rueckweg Name*'
        }

        It 'stellt beim reinen Praefixwechsel die alte Adresse mit ihrem Praefix wieder her' {
            Set-Targets @((New-Target -Mac $script:Mac1 -Name 'Ethernet0' -Ip '192.0.2.10' -Subnet '255.255.255.128' -Gateway '192.0.2.1' -Dns1 '192.0.2.53'))
            $before = Get-NetSnapshot 11
            $script:Fault = @{ Step = 'zustand'; Index = 11; Kind = 'Duplicate'; Text = '' }
            Assert-Failed -Result (Invoke-StaticIp) -Message '*im Zustand Duplicate*'
            Get-NetSnapshot 11 | Should -Be $before
        }

        It 'ueberschreibt eine fremde Adresse mit anderem Praefix nicht und stellt zurueck' {
            (Find-Net 11).Addresses += @((New-TestAddress '192.0.2.130' 24))
            $before = Get-NetSnapshot 11
            Assert-Failed -Result (Invoke-StaticIp) -Message '*bereits mit einem anderen Praefix vorhanden*'
            Get-NetSnapshot 11 | Should -Be $before
            Get-NetSteps -Index 11 | Should -Not -Contain 'removeaddr 11 192.0.2.130'
        }

        It 'nimmt beim Rueckweg nur eigene Werte zurueck, nicht <Case>' -ForEach @(
            @{ Case = 'einen inzwischen fremd gesetzten DNS-Server'; Step = 'dns'; Run = { param($net) $net.Dns = @('192.0.2.99') }; Field = 'dns=192.0.2.99 ' }
            @{ Case = 'einen inzwischen fremd gesetzten DHCP-Schalter'; Step = 'dhcp'; Run = { param($net) $net.Dhcp = 'Fremd' }; Field = 'dhcp=Fremd ' }
            @{ Case = 'einen inzwischen fremden Namen'; Step = 'newaddr'; Run = { param($net) $net.Name = 'Fremd'; $net.Addresses[-1].State = 'Duplicate' }; Field = 'name=Fremd ' }
        ) {
            $script:Hook = @{ Step = $Step; Index = 11; Run = $Run }
            (Invoke-StaticIp).ExitCode | Should -Be 1
            $snapshot = Get-NetSnapshot 11
            $snapshot | Should -BeLike "*$Field*"
            $snapshot | Should -BeLike '*addr=192.0.2.10/24,192.0.2.200/24 gw=192.0.2.1'
        }

        It 'meldet einen unvollstaendigen Rueckweg und bleibt rot, ohne Karte 2 aufzuhalten' {
            # Der DNS-Schritt scheitert, danach laesst sich die neue Route nicht mehr entfernen.
            $standIns = $script:StandIns.Clone()
            $standIns['Remove-NetRoute'] = { [CmdletBinding()] param($InterfaceIndex, $AddressFamily, $DestinationPrefix, $NextHop, [bool]$Confirm = $true) if ($NextHop -eq '192.0.2.129') { Write-Error 'eingespielt: Rueckweg'; return }; (Find-Net $InterfaceIndex).Gateways = @((Find-Net $InterfaceIndex).Gateways | Where-Object { $_ -ne $NextHop }) }
            $script:Fault = @{ Step = 'dns'; Index = 11; Kind = 'error'; Text = '192.0.2.151,192.0.2.152' }
            $original = $script:StandIns
            $script:StandIns = $standIns
            try { $result = Invoke-StaticIp } finally { $script:StandIns = $original }
            Assert-Failed -Result $result -Message '*eingespielt: dns*' -Detail 'applied=1 (static=1 dhcp=0) failed=1 targets=2'
            @($script:ClientLog | Where-Object { $_.Level -eq 'WARN' -and $_.Message -like '*Rueckfall*unvollstaendig*eingespielt: Rueckweg*' }) | Should -HaveCount 1
            Get-Managed $script:Mac1 | Should -BeLike 'static 192.0.2.10/24*' -Because 'ein nicht erreichter Zielstand wird nie als verwaltet festgeschrieben'
            (Find-Net 11).Dns | Should -Be @('192.0.2.53')
        }
    }

    Context 'Abbruch auf dem Weg zu DHCP' {
        It 'stellt die statische Karte nach <Step> (<Kind>) vollstaendig zurueck' -ForEach $script:DhcpFaults {
            (Find-Net 11).Dhcp = 'Disabled'
            Set-Targets @((New-Target -Mac $script:Mac1 -Name 'LAN' -Mode 'dhcp'), $script:Target2)
            $before = Get-NetSnapshot 11
            $managed = Get-Managed $script:Mac1
            $script:Fault = @{ Step = $Step; Index = 11; Kind = $Kind; Text = '' }
            if ($Step -eq 'dhcp') { $script:Fault.Text = 'Enabled' }
            if ($Step -eq 'rename') { $script:Fault.Text = 'LAN' }

            $result = Invoke-StaticIp

            Assert-Failed -Result $result -Message $Message -Detail 'applied=1 (static=1 dhcp=0) failed=1 targets=2'
            Get-NetSnapshot 11 | Should -Be $before
            Get-Managed $script:Mac1 | Should -Be $managed
            (Find-Net 12).Name | Should -Be 'Backup'
        }
    }

    Context 'Verweigerung vor der ersten Aenderung' {
        It 'fasst keine Karte an: <Case>' -ForEach @(
            @{ Case = 'eine Soll-MAC fehlt'; Prepare = { $script:Target2.mac = '00:50:56:AA:BB:99' }; Message = '*fehlt auf diesem Client*' }
            @{ Case = 'eine Soll-MAC ist doppelt'; Prepare = { $script:Target2.mac = $script:Mac1 }; Message = '*mehrfach vorhanden*' }
            @{ Case = 'zwei Karten tragen dieselbe MAC'; Prepare = { $script:Net += @((New-TestAdapter -Index 13 -Name 'Doppelt' -Mac $script:Mac2)) }; Message = '*mehrdeutig*' }
            @{ Case = 'eine Adresse ist ungueltig'; Prepare = { $script:Target2.ip = '192.0.2.999' }; Message = '*keine gueltige statische IPv4-Adresse*' }
            @{ Case = 'eine Maske ist ungueltig'; Prepare = { $script:Target2.subnet = '255.0.255.0' }; Message = '*keine gueltige Subnetzmaske*' }
            @{ Case = 'ein Gateway ist ungueltig'; Prepare = { $script:Target2.gateway = 'gw' }; Message = '*kein gueltiges IPv4-Gateway*' }
            @{ Case = 'ein DNS-Server ist ungueltig'; Prepare = { $script:Target2.dns1 = 'dns' }; Message = '*ungueltigen IPv4-DNS-Server*' }
            @{ Case = 'zwei Karten sollen ein Gateway bekommen'; Prepare = { $script:Target2.gateway = '192.0.2.225' }; Message = '*definieren ein Default-Gateway*' }
            @{ Case = 'ein Modus ist unbekannt'; Prepare = { $script:Target2.mode = 'auto' }; Message = '*unbekannten Modus*' }
            @{ Case = 'eine Karte ist nicht verbunden'; Prepare = { (Find-Net 12).Status = 'Disconnected' }; Message = '*nicht nutzbar*' }
            @{ Case = 'eine Karte ist WLAN'; Prepare = { (Find-Net 12).Media = 'Wireless' }; Message = '*Wireless-Adapter*' }
            @{ Case = 'ein Sollname gehoert einer anderen Karte'; Prepare = { $script:Net += @((New-TestAdapter -Index 13 -Name 'Backup' -Mac '00:50:56:AA:BB:77')) }; Message = '*bereits einer anderen Schnittstelle zugeordnet*' }
            @{ Case = 'zwei Sollnamen sind gleich'; Prepare = { $script:Target2.vlan = 'LAN' }; Message = '*fuer mehrere Sollschnittstellen vorgesehen*' }
            @{ Case = 'die Adapterliste ist nicht lesbar'; Prepare = { $script:Fault = @{ Step = 'adapterliste'; Index = -1; Kind = 'error'; Text = '' } }; Message = '*eingespielt: adapterliste*' }
        ) {
            $managed = Get-Managed $script:Mac1
            & $Prepare
            Set-Targets @($script:Target1, $script:Target2)
            $before = @($script:Net | ForEach-Object { Get-NetSnapshot $_.Index })

            $result = Invoke-StaticIp

            Assert-Failed -Result $result -Message $Message
            $script:PhaseDetail | Should -BeLike 'validation failed: *'
            Get-NetSteps | Should -Be @()
            @($script:Net | ForEach-Object { Get-NetSnapshot $_.Index }) | Should -Be $before
            Get-Managed $script:Mac1 | Should -Be $managed
        }

        It 'fasst ohne publizierten Snapshot nichts an' {
            Remove-ItemProperty -LiteralPath $script:TestKey -Name 'ActiveSnapshot'
            # Die Absender-MAC kommt dann aus der ersten aktiven Karte.
            $standIns = $script:StandIns.Clone()
            $standIns['Get-CimInstance'] = { param($ClassName, $Filter) [pscustomobject]@{ MACAddress = $script:Mac1 } }
            $original = $script:StandIns
            $script:StandIns = $standIns
            try { $result = Invoke-StaticIp } finally { $script:StandIns = $original }
            $result.ExitCode | Should -Be 1
            Get-NetSteps | Should -Be @()
            Get-Status 'installed' | Should -Be 0
            Get-Status 'lastDetail' | Should -Be 'no interface registry'
        }
    }
}
