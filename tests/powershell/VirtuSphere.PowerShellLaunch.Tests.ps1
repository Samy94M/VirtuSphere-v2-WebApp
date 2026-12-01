# Pester-Suite fuer die Startstellen von PowerShell-Prozessen unter Powershell-MECM.
# Alles, was VirtuSphere startet, laeuft als SYSTEM: ein maschinenweites Profil ist
# Fremdcode, und eine Rueckfrage haengt die Bereitstellung. Geprueft wird am
# Syntaxbaum, damit auch die Reihenfolge (Schalter vor -File) und mehrzeilige
# Aufrufe zaehlen. Bis AU6 (01.12.2026) Befunde E7 des Haertungsregisters.
#
# Ausfuehren:  Invoke-Pester tests/powershell/VirtuSphere.PowerShellLaunch.Tests.ps1

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:PsRoot = Join-Path $script:RepoRoot 'Powershell-MECM'
    $script:MecmCommon = Join-Path (Join-Path $script:PsRoot 'mecm') 'VirtuSphere-Common.ps1'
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

    function Get-CommandParameterArgument {
        param(
            [Parameter(Mandatory)]$Command,
            [Parameter(Mandatory)][string]$ParameterName
        )
        for ($i = 0; $i -lt $Command.CommandElements.Count; $i++) {
            $element = $Command.CommandElements[$i]
            if ($element -isnot [System.Management.Automation.Language.CommandParameterAst] -or
                $element.ParameterName -ine $ParameterName) { continue }
            if ($i + 1 -lt $Command.CommandElements.Count) {
                return $Command.CommandElements[$i + 1]
            }
        }
        return $null
    }

    function Get-CommandArgumentText {
        param($Argument)
        if ($null -eq $Argument) { return '' }
        if ($Argument -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
            $Argument -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
            return [string]$Argument.Value
        }
        return [string]$Argument.Extent.Text
    }

    function Test-IsPowerShellExecutableText {
        param([string]$Text)
        return $Text -match '(?i)(^|[\\/''"])powershell(?:\.exe)?([''"]|$)' -or
            $Text -match '(?i)(^|[\\/''"])pwsh(?:\.exe)?([''"]|$)'
    }

    function Test-PowerShellSwitchPrecedesPayload {
        param(
            [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
            [Parameter(Mandatory)][string]$SwitchPattern
        )
        $switch = [regex]::Match($Text, $SwitchPattern)
        if (-not $switch.Success) { return $false }
        $payload = [regex]::Match($Text, '(?i)(^|[\s''"])-(?:File|Command)(?=$|[\s''"])')
        return (-not $payload.Success -or $switch.Index -lt $payload.Index)
    }

    function Test-AstUsesVsPowerShellArgs {
        param($Ast)
        if ($null -eq $Ast) { return $false }
        $variables = $Ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.VariableExpressionAst] -and
                $node.VariablePath.UserPath -ieq 'script:VsPowerShellArgs'
        }, $true)
        return @($variables).Count -gt 0
    }

    # Findet nur Stellen, die einen PowerShell-Prozess starten oder dessen
    # MECM-Kommandozeile erzeugen. Beliebige Stringliterale und die lesende
    # Win32_Process-Inventur sind bewusst keine Fundstellen.
    function Get-VsPowerShellLaunchSites {
        param([Parameter(Mandatory)][string]$Path)
        $sites = @()
        $commands = Find-Ast -Ast (Get-PsAst -Path $Path) `
            -Type ([System.Management.Automation.Language.CommandAst])
        foreach ($command in $commands) {
            $name = [string]$command.GetCommandName()
            $kind = $null
            $argumentText = ''
            $argumentAst = $null
            if (Test-IsPowerShellExecutableText $name) {
                $kind = 'native'
                $argumentAst = $command
                $argumentText = (($command.CommandElements | Select-Object -Skip 1 |
                    ForEach-Object { $_.Extent.Text }) -join ' ')
            } elseif ($name -ieq 'Start-Process') {
                $filePath = Get-CommandArgumentText (Get-CommandParameterArgument -Command $command -ParameterName 'FilePath')
                if (Test-IsPowerShellExecutableText $filePath) { $kind = 'start-process' }
                $argumentAst = Get-CommandParameterArgument -Command $command -ParameterName 'ArgumentList'
                $argumentText = Get-CommandArgumentText $argumentAst
            } elseif ($name -ieq 'New-ScheduledTaskAction') {
                $execute = Get-CommandArgumentText (Get-CommandParameterArgument -Command $command -ParameterName 'Execute')
                if (Test-IsPowerShellExecutableText $execute) { $kind = 'scheduled-task' }
                $argumentAst = Get-CommandParameterArgument -Command $command -ParameterName 'Argument'
                $argumentText = Get-CommandArgumentText $argumentAst
            } elseif ($name -ieq 'Get-VsPowerShellCommandLine') {
                $kind = 'mecm-command-line'
            }
            if (-not $kind) { continue }
            $literalNoProfile = Test-PowerShellSwitchPrecedesPayload -Text $argumentText `
                -SwitchPattern '(?i)(^|[\s''"])-NoProfile(?=$|[\s''"])'
            $usesSharedArgs = Test-AstUsesVsPowerShellArgs $argumentAst
            $formatBindsSharedArgsFirst = $argumentText -match '(?is)-f\s*\$script:VsPowerShellArgs(?:\s*,|\s*\))'
            $formatPlaceholderBeforePayload = Test-PowerShellSwitchPrecedesPayload -Text $argumentText `
                -SwitchPattern '(?i)\{0\}'
            $sharedArgsBeforePayload = $usesSharedArgs -and (
                (Test-PowerShellSwitchPrecedesPayload -Text $argumentText `
                    -SwitchPattern '(?i)\$script:VsPowerShellArgs') -or
                ($formatBindsSharedArgsFirst -and $formatPlaceholderBeforePayload)
            )
            $sites += [pscustomobject]@{
                Kind = $kind
                Path = $Path
                Text = [string]$command.Extent.Text
                ArgumentText = $argumentText
                HasNoProfile = ($kind -eq 'mecm-command-line' -or $literalNoProfile -or $sharedArgsBeforePayload)
            }
        }
        return @($sites)
    }
}

Describe 'PowerShell-Prozessstarts laufen ohne Profil' {

    It 'der Finder unterscheidet echte Starts von blossen Prozessnamen' {
        $positive = Get-VsPowerShellLaunchSites -Path (Join-Path $script:FixtureDir 'e7-positive.ps1')
        $negative = Get-VsPowerShellLaunchSites -Path (Join-Path $script:FixtureDir 'e7-negative.ps1')
        $zero = Get-VsPowerShellLaunchSites -Path (Join-Path $script:FixtureDir 'e7-zero.ps1')

        @($positive).Count | Should -Be 4 -Because 'die Positivfixture enthaelt alle vier unterstuetzten Startformen'
        @($positive | Where-Object { -not $_.HasNoProfile }).Count | Should -Be 0
        @($negative).Count | Should -Be 4 -Because 'die Negativfixture enthaelt vier echte Starts ohne wirksames -NoProfile'
        @($negative | Where-Object { -not $_.HasNoProfile }).Count | Should -Be 4
        @($zero).Count | Should -Be 0 -Because 'Strings und die lesende Win32_Process-Abfrage duerfen nicht als Start gelten'
    }

    It 'jeder tatsaechliche PowerShell-Startpfad traegt -NoProfile' {
        # Ein maschinenweites Profil ist Fremdcode im Installationsprozess, und
        # alles hier laeuft als SYSTEM. Geprueft werden native Starts,
        # Start-Process, geplante Aufgaben und die MECM-Commandline-Erzeuger.
        # Der lesende Win32_Process-Filter ist keine Aufrufstelle.
        $sites = @()
        foreach ($file in (Get-ChildItem -Path $script:PsRoot -Filter '*.ps1' -Recurse)) {
            $sites += @(Get-VsPowerShellLaunchSites -Path $file.FullName)
        }
        @($sites).Count | Should -BeGreaterThan 0 -Because 'ohne Fundstellen prueft dieser Test nichts'
        @($sites | Where-Object { $_.Kind -eq 'native' }).Count | Should -BeGreaterThan 0
        @($sites | Where-Object { $_.Kind -eq 'scheduled-task' }).Count | Should -BeGreaterThan 0
        @($sites | Where-Object { $_.Kind -eq 'mecm-command-line' }).Count | Should -BeGreaterThan 0
        @($sites | Where-Object { $_.Text -match 'Get-CimInstance|Win32_Process' }).Count | Should -Be 0
        $offenders = @($sites | Where-Object { -not $_.HasNoProfile } |
            ForEach-Object { '{0} [{1}]: {2}' -f ([IO.Path]::GetFileName($_.Path)), $_.Kind, $_.Text.Trim() })
        $offenders -join ' | ' | Should -BeNullOrEmpty
    }

    It 'Common erzeugt die wirkliche MECM-Kommandozeile mit den Schutzschaltern' {
        $commandLine = Invoke-InFileScope -Path $script:MecmCommon -Body {
            Get-VsPowerShellCommandLine -ScriptPath 'install.ps1'
        }
        [string]$commandLine | Should -Match '(?i)^powershell\.exe\s+'
        [string]$commandLine | Should -Match '(?i)(^|\s)-NoProfile(?:\s|$)'
        [string]$commandLine | Should -Match '(?i)(^|\s)-NonInteractive(?:\s|$)'
        [string]$commandLine | Should -Match '(?i)-File\s+"install\.ps1"$'
    }
}
