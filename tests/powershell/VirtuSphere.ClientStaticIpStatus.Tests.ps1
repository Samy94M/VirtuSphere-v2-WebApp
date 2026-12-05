# Pester-Suite fuer den Status-Schreiber von client_staticip.ps1 (AU1, C-02):
# Set-StaticIpStatus darf den Verwaltungsnachweis staticip\Managed nicht
# loeschen, den derselbe Lauf je Netzwerkkarte geschrieben hat. New-Item -Force
# auf einem vorhandenen Registry-Schluessel loescht dessen Werte und
# Unterschluessel.
#
# Die drei Funktionen stammen per AST aus dem Skript und laufen gegen einen
# Wegwerfschluessel unter HKCU. Die Registry gibt es nur unter Windows.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.ClientStaticIpStatus.Tests.ps1

BeforeDiscovery {
    $script:OnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'VirtuSphere.SourceBlock.ps1')
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:StaticIpPath = Join-Path (Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'clients') 'client_staticip.ps1'
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:StaticIpPath, [ref]$tokens, [ref]$parseErrors)
    foreach ($name in @('Set-StaticIpStatus', 'Get-ManagedNetworkState', 'Set-ManagedNetworkState')) {
        $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
        if (-not $fn) { throw "Funktion fehlt in client_staticip.ps1: $name" }
        . (New-VsSourceBlock -Path $script:StaticIpPath -Extent $fn)
    }

    $script:ClientLog = New-Object System.Collections.Generic.List[object]
    function Write-VsClientLog {
        param([Parameter(Position = 0)][string]$Message, [string]$Level = 'INFO')
        [void]$script:ClientLog.Add([pscustomobject]@{ Level = $Level; Message = $Message })
    }
}

Describe 'client_staticip status registry (AU1 C-02)' {
    BeforeEach {
        $script:ClientLog.Clear()
        # Set-StaticIpStatus und die Managed-Funktionen lesen $statusBase aus dem
        # Skript; hier zeigt es auf einen Wegwerfschluessel.
        $script:statusBase = 'HKCU:\Software\VirtuSphere-Test-AU1-' + [Guid]::NewGuid().ToString('N')
    }

    AfterEach {
        if ($script:statusBase -like 'HKCU:\Software\VirtuSphere-Test-AU1-*' -and (Test-Path -LiteralPath $script:statusBase)) {
            Remove-Item -LiteralPath $script:statusBase -Recurse -Force
        }
    }

    It 'keeps the managed record of the same run when the status is written afterwards' -Skip:(-not $script:OnWindows) {
        $statusBase = $script:statusBase
        Set-ManagedNetworkState -Mac '00:50:56:AA:BB:01' -Mode 'static' -Ip '192.0.2.40' -Prefix 24 -Gateway '192.0.2.1' -Dns @('192.0.2.2', '192.0.2.3')

        Set-StaticIpStatus -Success $true -Detail 'applied=1'

        $managed = Get-ManagedNetworkState -Mac '00:50:56:AA:BB:01'
        $managed | Should -Not -BeNullOrEmpty -Because 'the next run needs it to remove its own old address'
        $managed.Mode | Should -Be 'static'
        $managed.Ip | Should -Be '192.0.2.40'
        $managed.Prefix | Should -Be '24'
        $managed.Gateway | Should -Be '192.0.2.1'
        $managed.Dns | Should -Be '192.0.2.2,192.0.2.3'
        $status = Get-ItemProperty -LiteralPath (Join-Path $statusBase 'staticip')
        $status.installed | Should -Be 1
        $status.lastDetail | Should -Be 'applied=1'
        @($script:ClientLog | Where-Object { $_.Level -eq 'WARN' }).Count | Should -Be 0
    }

    It 'keeps the managed record and the failure history across two status writes' -Skip:(-not $script:OnWindows) {
        $statusBase = $script:statusBase
        Set-StaticIpStatus -Success $false -Detail 'first attempt'
        Set-ManagedNetworkState -Mac '00:50:56:AA:BB:02' -Mode 'dhcp'

        Set-StaticIpStatus -Success $false -Detail 'second attempt'

        (Get-ManagedNetworkState -Mac '00:50:56:AA:BB:02').Mode | Should -Be 'dhcp'
        $statusKey = Get-Item -LiteralPath (Join-Path $statusBase 'staticip')
        @($statusKey.Property | Where-Object { $_ -match '^installfaildate' } | Sort-Object) |
            Should -Be @('installfaildate[1]', 'installfaildate[2]')
        $statusKey.GetValue('installed') | Should -Be 0
        $statusKey.GetValue('lastDetail') | Should -Be 'second attempt'
    }

    It 'creates the status key when it does not exist yet' -Skip:(-not $script:OnWindows) {
        $statusBase = $script:statusBase
        Test-Path -LiteralPath $statusBase | Should -BeFalse

        Set-StaticIpStatus -Success $false -Detail 'no interface registry'

        $status = Get-ItemProperty -LiteralPath (Join-Path $statusBase 'staticip')
        $status.installed | Should -Be 0
        $status.lastDetail | Should -Be 'no interface registry'
        @($script:ClientLog | Where-Object { $_.Level -eq 'WARN' }).Count | Should -Be 0
    }
}
