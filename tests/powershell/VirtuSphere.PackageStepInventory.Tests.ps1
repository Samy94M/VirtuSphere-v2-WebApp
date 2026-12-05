# Pester-Suite fuer die Teilskript-Inventur der Paketvorlage (AU1, C-07):
# Package_Vorlage/install.ps1 nimmt nur Dateien, deren Endung genau .ps1 ist.
# Die Windows-Suche hinter Get-ChildItem -Filter *.ps1 trifft unter Windows
# PowerShell 5.1 auch laengere Endungen, die mit ps1 beginnen (.ps1_old,
# .ps1xml, .ps1bak); ein so "abgeschaltetes" Teilskript liess das Paket auf
# jedem Client scheitern.
#
# Die Inventurzeile stammt per AST aus der Vorlage und laeuft gegen einen
# echten Ordner. Der Autoimporter kennt keine Teilskripte: sein Manifest
# (Get-VsStampFiles in VirtuSphere-Common.ps1) nimmt jede Datei des Pakets
# ausser .tmp und .partial; der zweite Fall haelt das fest.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.PackageStepInventory.Tests.ps1

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:PsRoot = Join-Path $script:RepoRoot 'Powershell-MECM'
    $script:WrapperPath = Join-Path (Join-Path $script:PsRoot 'Package_Vorlage') 'install.ps1'
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:WrapperPath, [ref]$tokens, [ref]$parseErrors)
    $inventory = @($ast.FindAll({
        param($n)
        $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$dir_script'
    }, $true))
    $script:InventoryCount = $inventory.Count
    . (Join-Path $PSScriptRoot 'VirtuSphere.SourceBlock.ps1')
    $script:InventoryBlock = if ($inventory.Count -eq 1) { New-VsSourceBlock -Path $script:WrapperPath -Extent $inventory[0] } else { $null }

    function New-TestStepFile {
        param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string]$Name)
        [IO.File]::WriteAllText((Join-Path $Directory $Name), "exit 0`n", (New-Object Text.UTF8Encoding($false)))
    }
}

Describe 'Package wrapper step inventory (AU1 C-07)' {
    It 'finds exactly one inventory statement to execute' {
        $script:InventoryCount | Should -Be 1
        $script:InventoryBlock | Should -Not -BeNullOrEmpty
    }

    It 'takes only files whose extension is exactly .ps1, in name order' {
        $scriptDirectory = Join-Path $TestDrive 'powershell-steps'
        [void][IO.Directory]::CreateDirectory($scriptDirectory)
        foreach ($name in @(
            '03.last.ps1', '01.first.ps1',
            '02.disabled.ps1_old', '02.types.ps1xml', '02.backup.ps1bak', '02.copy.ps1.bak', 'notes.txt')) {
            New-TestStepFile -Directory $scriptDirectory -Name $name
        }

        . $script:InventoryBlock

        @($dir_script | ForEach-Object { $_.Name }) | Should -Be @('01.first.ps1', '03.last.ps1')
    }

    It 'reports no step when only disabled scripts are present' {
        $scriptDirectory = Join-Path $TestDrive 'powershell-disabled-only'
        [void][IO.Directory]::CreateDirectory($scriptDirectory)
        New-TestStepFile -Directory $scriptDirectory -Name '01.disabled.ps1_old'
        New-TestStepFile -Directory $scriptDirectory -Name '02.types.ps1xml'

        . $script:InventoryBlock

        $dir_script.Count | Should -Be 0 -Because 'the wrapper then fails the package with its own "no scripts" message'
    }

    It 'leaves the autoimporter manifest untouched: it counts every package file, not step scripts' {
        . (Join-Path (Join-Path $script:PsRoot 'mecm') 'VirtuSphere-Common.ps1')
        $packageRoot = Join-Path $TestDrive 'package-content'
        $steps = Join-Path $packageRoot 'powershell'
        [void][IO.Directory]::CreateDirectory($steps)
        foreach ($name in @('01.first.ps1', '02.disabled.ps1_old', '02.types.ps1xml', 'scratch.tmp')) {
            New-TestStepFile -Directory $steps -Name $name
        }

        $names = @(Get-VsStampFiles -Root $packageRoot -Kind Package | ForEach-Object { $_.Name } | Sort-Object)

        $names | Should -Be @('01.first.ps1', '02.disabled.ps1_old', '02.types.ps1xml')
    }
}
