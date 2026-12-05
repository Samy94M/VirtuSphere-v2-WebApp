# Golden and negative contracts for the modular canonical runner (Etappe 11).

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:RunnerPath = Join-Path (Join-Path $script:RepoRoot 'scripts') 'check.ps1'
    $script:ModuleDir = Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib') 'check'
    $script:Golden = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fixtures/check-runner-golden.json') -Raw | ConvertFrom-Json
    # The runner under test starts on the same engine as this suite: Windows
    # PowerShell 5.1 in its CI job, pwsh on the Linux Fast lane (no 'powershell').
    $script:EngineExe = (Get-Process -Id $PID).Path

    function Invoke-CheckRunnerCase {
        param([string[]]$Arguments)
        $output = @(& $script:EngineExe -NoProfile -ExecutionPolicy Bypass -File $script:RunnerPath @Arguments 2>&1 | ForEach-Object { "$_" })
        return @{ ExitCode = $LASTEXITCODE; Output = $output }
    }

    function Get-ListedGateNames {
        param([string]$Lane)
        $result = Invoke-CheckRunnerCase @('-Lane', $Lane, '-List')
        if ($result.ExitCode -ne 0) { throw "runner list failed for $Lane" }
        return @($result.Output | ForEach-Object { if ($_ -match '^  (\S+)\s+') { $Matches[1] } })
    }
}

Describe 'check.ps1 golden surface' {
    It 'keeps the public parameter surface and comment help complete' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:RunnerPath, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        @($ast.ParamBlock.Parameters.Name.VariablePath.UserPath) | Should -Be @($script:Golden.parameters)

        $help = @(& $script:EngineExe -NoProfile -Command "Get-Help '$script:RunnerPath' -Full | Out-String -Width 240" 2>&1) -join "`n"
        $help | Should -Match 'check\.ps1'
        foreach ($parameter in $script:Golden.parameters) { $help | Should -Match ([regex]::Escape('-' + $parameter)) }
    }

    It 'keeps every lane catalog in exact order' {
        foreach ($lane in @('Fast', 'Integration', 'Release')) {
            Get-ListedGateNames $lane | Should -Be @($script:Golden.lanes.$lane)
        }
    }

    It 'keeps invalid lane and gate calls on exit 3 with stable diagnostics' {
        $lane = Invoke-CheckRunnerCase @('-Lane', 'Bogus')
        $lane.ExitCode | Should -Be 3
        ($lane.Output -join "`n") | Should -Be $script:Golden.invalidLane

        $gate = Invoke-CheckRunnerCase @('-Gate', 'does-not-exist')
        $gate.ExitCode | Should -Be 3
        ($gate.Output -join "`n") | Should -Be $script:Golden.invalidGate
    }

    It 'refuses -NoNetwork in the Release lane with exit 3, whatever else is selected (AU9, W-04)' {
        # Every call stays cheap when the refusal is missing: a bare Release lane
        # would start all its gates from inside this test.
        foreach ($arguments in @(@('-Lane', 'Release', '-List'), @('-Lane', 'release', '-Advisory', '-List'), @('-Lane', 'Release', '-Gate', 'npm-audit'))) {
            $result = Invoke-CheckRunnerCase ($arguments + @('-NoNetwork'))
            $result.ExitCode | Should -Be 3
            ($result.Output -join "`n") | Should -Be $script:Golden.invalidReleaseNoNetwork
        }
        # The other lanes keep it: the network gate is not applicable there.
        $fast = Invoke-CheckRunnerCase @('-Lane', 'Fast', '-Gate', 'npm-audit', '-NoNetwork')
        $fast.ExitCode | Should -Be 0
        ($fast.Output -join "`n") | Should -Match 'not_applicable npm-audit'
    }

    It 'keeps Fast selection independent of comma or array spelling' {
        $comma = Invoke-CheckRunnerCase @('-Lane', 'Fast', '-Gate', 'js-syntax,powershell-syntax', '-List')
        $comma.ExitCode | Should -Be 0
        @($comma.Output | ForEach-Object { if ($_ -match '^  (\S+)\s+') { $Matches[1] } }) | Should -Be @('js-syntax', 'powershell-syntax')
    }

    It 'keeps the JSON schema while running through the modular entry point' {
        $json = Join-Path ([System.IO.Path]::GetTempPath()) ('virtusphere-check-golden-' + [guid]::NewGuid().ToString('N') + '.json')
        try {
            $result = Invoke-CheckRunnerCase @('-Lane', 'Fast', '-Gate', 'js-syntax', '-Json', $json)
            $result.ExitCode | Should -Be 0
            $artifact = Get-Content -LiteralPath $json -Raw | ConvertFrom-Json
            @($artifact.PSObject.Properties.Name | Sort-Object) | Should -Be @($script:Golden.jsonTopLevel)
            @($artifact.results[0].PSObject.Properties.Name | Sort-Object) | Should -Be @($script:Golden.jsonResult)
            @($artifact.summary.PSObject.Properties.Name | Sort-Object) | Should -Be @($script:Golden.jsonSummary)
            $artifact.results[0].name | Should -Be 'js-syntax'
        } finally {
            Remove-Item -LiteralPath $json -Force -ErrorAction SilentlyContinue
        }
    }

    # QL3 A5: the nightly CI job runs only the gates whose result can change
    # without a commit. The selection comes from the registry flag; the
    # workflow names no gate.
    It 'selects the advisory gates of a lane from the registry flag and refuses -Gate next to it' {
        foreach ($lane in @('Fast', 'Release')) {
            $result = Invoke-CheckRunnerCase @('-Lane', $lane, '-Advisory', '-List')
            $result.ExitCode | Should -Be 0
            @($result.Output | ForEach-Object { if ($_ -match '^  (\S+)\s+') { $Matches[1] } }) | Should -Be @($script:Golden.advisory.$lane)
            @($result.Output | Where-Object { $_ -match '^  \S+' -and $_ -notmatch '\[advisory\]' }) | Should -BeNullOrEmpty
        }
        $full = Invoke-CheckRunnerCase @('-Lane', 'Release', '-List')
        @($full.Output | Where-Object { $_ -match '\[advisory\]' } | ForEach-Object { if ($_ -match '^  (\S+)\s+') { $Matches[1] } }) |
            Should -Be @($script:Golden.advisory.Release)

        $both = Invoke-CheckRunnerCase @('-Lane', 'Release', '-Advisory', '-Gate', 'npm-audit', '-List')
        $both.ExitCode | Should -Be 3
        ($both.Output -join "`n") | Should -Be $script:Golden.invalidAdvisoryGate
    }

    It 'makes a catalog mutation observably fail the golden comparison' {
        $mutant = @($script:Golden.lanes.Fast | Select-Object -Skip 1)
        (Compare-Object -ReferenceObject @($script:Golden.lanes.Fast) -DifferenceObject $mutant) | Should -Not -BeNullOrEmpty
    }
}

# The gate tables in docs/QUALITY-GATES.md and the -NoNetwork sentence in
# docs/QA.md mirror the registry. Both are derived from `check.ps1 -List` of the
# Release lane (every gate and its [netz] flag), never from a list in this file:
# dependency-osv and portal-assets-vendor-free (DG1) were the first gates added
# after the mirror existed only as prose.
Describe 'gate registry mirrors in the QA documents' {
    BeforeAll {
        $listing = Invoke-CheckRunnerCase @('-Lane', 'Release', '-List')
        if ($listing.ExitCode -ne 0) { throw 'runner list failed for Release' }
        $script:RegistryGates = @($listing.Output | ForEach-Object {
                if ($_ -match '^  (\S+)\s+\S+\s+lanes=\S+(\s+\[netz\])?(\s+\[advisory\])?') {
                    [pscustomobject]@{ Name = $Matches[1]; Network = [bool]$Matches[2]; Advisory = [bool]$Matches[3] }
                }
            })
        $script:QualityGatesDoc = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'docs') 'QUALITY-GATES.md') -Raw
        $script:QaDoc = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'docs') 'QA.md') -Raw

        function Get-GatesWithoutTableRow {
            param($Gates, [string]$Document)
            return @($Gates | Where-Object { $Document -notmatch ('(?m)^\|[^|\r\n]*`' + [regex]::Escape($_.Name) + '`') } | ForEach-Object { $_.Name })
        }
        function Get-NetworkGatesNotNamed {
            param($Gates, [string]$Document)
            $sentence = @($Document -split "`n" | Where-Object { $_ -match '`-NoNetwork` marks every gate' })
            if ($sentence.Count -ne 1) { return @('<-NoNetwork sentence not found exactly once>') }
            return @($Gates | Where-Object { $_.Network -and ($sentence[0] -notmatch ('`' + [regex]::Escape($_.Name) + '`')) } | ForEach-Object { $_.Name })
        }
        function Get-AdvisoryGatesNotNamed {
            param($Gates, [string]$Document)
            $sentence = @($Document -split "`n" | Where-Object { $_ -match '`-Advisory` selects' })
            if ($sentence.Count -ne 1) { return @('<-Advisory sentence not found exactly once>') }
            return @($Gates | Where-Object { $_.Advisory -and ($sentence[0] -notmatch ('`' + [regex]::Escape($_.Name) + '`')) } | ForEach-Object { $_.Name })
        }
    }

    It 'names every advisory gate in the -Advisory sentence of docs/QA.md (QL3 A5)' {
        @($script:RegistryGates | Where-Object { $_.Advisory }).Count | Should -BeGreaterThan 0
        Get-AdvisoryGatesNotNamed $script:RegistryGates $script:QaDoc | Should -BeNullOrEmpty
        $gate = @($script:RegistryGates | Where-Object { $_.Name -eq 'image-cve' })
        $withoutName = [regex]::Replace($script:QaDoc, '(?m)^(.*`-Advisory` selects.*?)`image-cve`', '$1`removed`')
        $withoutName | Should -Not -Be $script:QaDoc
        Get-AdvisoryGatesNotNamed $gate $withoutName | Should -Be @('image-cve')
    }

    It 'derives a non-empty registry with network gates' {
        $script:RegistryGates.Count | Should -Be @($script:Golden.lanes.Release).Count
        @($script:RegistryGates | Where-Object { $_.Network }).Count | Should -BeGreaterThan 0
    }

    It 'gives every registered gate a row in docs/QUALITY-GATES.md' {
        Get-GatesWithoutTableRow $script:RegistryGates $script:QualityGatesDoc | Should -BeNullOrEmpty
    }

    It 'names every network gate in the -NoNetwork sentence of docs/QA.md' {
        Get-NetworkGatesNotNamed $script:RegistryGates $script:QaDoc | Should -BeNullOrEmpty
    }

    It 'detects a removed table row and a removed network gate name' {
        $gate = @($script:RegistryGates | Where-Object { $_.Name -eq 'dependency-osv' })
        $gate.Count | Should -Be 1
        $withoutRow = [regex]::Replace($script:QualityGatesDoc, '(?m)^\|\s*`dependency-osv`[^\r\n]*\r?\n', '')
        $withoutRow | Should -Not -Be $script:QualityGatesDoc
        Get-GatesWithoutTableRow $gate $withoutRow | Should -Be @('dependency-osv')
        $withoutName = $script:QaDoc.Replace(', `dependency-osv`', '')
        $withoutName | Should -Not -Be $script:QaDoc
        Get-NetworkGatesNotNamed $gate $withoutName | Should -Be @('dependency-osv')
    }
}

Describe 'dot-sourced runner modules' {
    It 'contain only function definitions at import scope and resolve no caller working directory' {
        $modules = @(Get-ChildItem -LiteralPath $script:ModuleDir -Filter '*.ps1' -File)
        $modules.Count | Should -BeGreaterThan 0
        foreach ($module in $modules) {
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($module.FullName, [ref]$tokens, [ref]$errors)
            $errors | Should -BeNullOrEmpty
            @($ast.EndBlock.Statements | Where-Object { $_ -isnot [System.Management.Automation.Language.FunctionDefinitionAst] }) | Should -BeNullOrEmpty
            $source = Get-Content -LiteralPath $module.FullName -Raw
            $source | Should -Not -Match 'Get-Location|\[Environment\]::CurrentDirectory|C:\\Users\\'
        }
    }

    It 'emit no output and mutate neither environment nor working directory on import' {
        foreach ($module in (Get-ChildItem -LiteralPath $script:ModuleDir -Filter '*.ps1' -File)) {
            $beforeLocation = (Get-Location).Path
            $beforeEnvironment = [Environment]::GetEnvironmentVariables().Count
            $output = @(& { . $module.FullName })
            $output | Should -BeNullOrEmpty
            (Get-Location).Path | Should -Be $beforeLocation
            [Environment]::GetEnvironmentVariables().Count | Should -Be $beforeEnvironment
        }
    }

    It 'Get-CheckFiles schneidet QA-Artefakte frueh ab und behaelt neue echte Quellen' {
        $runtime = Join-Path $script:ModuleDir 'runtime.ps1'
        $fixture = Join-Path $TestDrive 'scan-root'
        $sourceDir = Join-Path $fixture 'source'
        $artifactDir = Join-Path $fixture 'qa-artifacts\copy'
        New-Item -ItemType Directory -Path $sourceDir -Force | Out-Null
        New-Item -ItemType Directory -Path $artifactDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sourceDir 'new-untracked.ps1') -Value 'function Test-NewSource { return 1 }'
        Set-Content -LiteralPath (Join-Path $artifactDir 'broken-copy.ps1') -Value 'this is { broken'

        $files = & {
            param($module, $root)
            . $module
            $repoRoot = $root
            Get-CheckFiles @('*.ps1')
        } $runtime $fixture

        @($files).Count | Should -Be 1
        @($files)[0] | Should -Be (Join-Path $sourceDir 'new-untracked.ps1')
    }

    It 'Get-CheckFiles ueberspringt verschachtelte Arbeitsbaeume, nicht aber die eigene Wurzel (RH1)' {
        # Release-Lane 2026.11.2: .claude/worktrees/* brachte 692 statt 35 YAML-Dateien.
        $runtime = Join-Path $script:ModuleDir 'runtime.ps1'
        $fixture = Join-Path $TestDrive 'nested-root'
        $own = Join-Path $fixture 'Ansible'
        $worktree = Join-Path $fixture '.claude\worktrees\paket-a'
        $clone = Join-Path $fixture 'tools\eingebetteter-klon'
        foreach ($dir in @((Join-Path $fixture '.git'), $own, $worktree, (Join-Path $clone '.git'), (Join-Path $fixture '.claude\settings'))) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        # git worktree legt eine .git-DATEI an, ein Klon einen .git-ORDNER.
        Set-Content -LiteralPath (Join-Path $worktree '.git') -Value 'gitdir: C:/repo/.git/worktrees/paket-a'
        Set-Content -LiteralPath (Join-Path $own 'site.yml') -Value 'a: 1'
        Set-Content -LiteralPath (Join-Path $fixture '.claude\settings\eigen.yml') -Value 'b: 1'
        Set-Content -LiteralPath (Join-Path $worktree 'fremd.yml') -Value 'c: 1'
        Set-Content -LiteralPath (Join-Path $clone 'fremd.yml') -Value 'd: 1'

        $files = & {
            param($module, $root)
            . $module
            $repoRoot = $root
            Get-CheckFiles @('*.yml')
        } $runtime $fixture

        @($files | ForEach-Object { $_.Substring($fixture.Length + 1) -replace '\\', '/' } | Sort-Object) |
            Should -Be @(@('.claude/settings/eigen.yml', 'Ansible/site.yml') | Sort-Object)
    }
}

Describe 'Werkzeugstart gegen Werkzeugurteil (RH1)' {
    BeforeDiscovery {
        $script:OnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    }
    BeforeAll {
        . (Join-Path $script:ModuleDir 'runtime.ps1')
    }

    It 'meldet ein nicht startbares Werkzeug als infrastructure_error, nicht als Befund' {
        $r = Invoke-Tool 'virtusphere-rh1-kein-solches-werkzeug' @('--version')
        $r.StartFailed | Should -BeTrue
        $r.ExitCode | Should -Be 127
        $outcome = Format-ToolResult $r 'sauber' 'yamllint meldet Befunde'
        $outcome.class | Should -Be 'infrastructure_error'
        $outcome.detail | Should -Match 'Werkzeug nicht gestartet'
        $outcome.detail | Should -Not -Match 'meldet Befunde'
    }

    It 'laesst einen echten Exit 127 des gestarteten Werkzeugs ein fail bleiben' {
        $r = Invoke-Tool (Get-Process -Id $PID).Path @('-NoProfile', '-Command', 'exit 127')
        $r.StartFailed | Should -BeFalse
        $r.ExitCode | Should -Be 127
        (Format-ToolResult $r 'sauber' 'yamllint meldet Befunde').class | Should -Be 'fail'
    }

    It 'meldet eine Kommandozeile ueber der Windows-Grenze als infrastructure_error' -Skip:(-not $script:OnWindows) {
        # CreateProcess nimmt hoechstens 32767 Zeichen; dahinter laeuft das Werkzeug nie.
        $r = Invoke-Tool (Get-Process -Id $PID).Path @('-NoProfile', '-Command', 'exit 0', ('x' * 33000))
        $r.StartFailed | Should -BeTrue
        (Format-ToolResult $r 'sauber' 'shellcheck meldet Befunde').class | Should -Be 'infrastructure_error'
    }
}

Describe 'run artifact directory' {
    BeforeAll {
        # Calls New-CheckArtifactDirectory from the module in a child scope, the
        # same way the Get-CheckFiles case above dot-sources runtime.ps1.
        function Invoke-ArtifactDirectoryCase {
            param([string]$Root, [string]$Stamp)
            return @(& {
                param($module, $root, $stamp)
                . $module
                New-CheckArtifactDirectory -Root $root -Stamp $stamp
            } (Join-Path $script:ModuleDir 'artifact-dir.ps1') $Root $Stamp)
        }
    }

    It 'does not reuse an existing directory with the same stamp' {
        Test-Path -LiteralPath (Join-Path $script:ModuleDir 'artifact-dir.ps1') -PathType Leaf | Should -BeTrue
        $root = Join-Path $TestDrive 'collision-root'
        $stamp = '20261012-120000'
        $occupied = Join-Path $root ('virtusphere-qa-' + $stamp)
        New-Item -ItemType Directory -Path $occupied -Force | Out-Null
        $marker = Join-Path $occupied 'marker.txt'
        Set-Content -LiteralPath $marker -Value 'occupied by another run' -Encoding ascii

        $created = @(Invoke-ArtifactDirectoryCase -Root $root -Stamp $stamp)

        @($created).Count | Should -Be 1
        $created[0] | Should -Not -Be $occupied
        (Split-Path -Leaf $created[0]) | Should -BeLike ('virtusphere-qa-' + $stamp + '-*')
        Test-Path -LiteralPath $created[0] -PathType Container | Should -BeTrue
        @(Get-ChildItem -LiteralPath $created[0] -Force).Count | Should -Be 0
        Get-Content -LiteralPath $marker -Raw | Should -Match 'occupied by another run'
    }

    It 'gives two runs in the same second distinct, existing directories' {
        Test-Path -LiteralPath (Join-Path $script:ModuleDir 'artifact-dir.ps1') -PathType Leaf | Should -BeTrue
        $root = Join-Path $TestDrive 'same-second-root'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $stamp = '20261012-120000'

        $first = @(Invoke-ArtifactDirectoryCase -Root $root -Stamp $stamp)
        $second = @(Invoke-ArtifactDirectoryCase -Root $root -Stamp $stamp)

        @($first).Count | Should -Be 1
        @($second).Count | Should -Be 1
        $second[0] | Should -Not -Be $first[0]
        foreach ($dir in @($first[0], $second[0])) {
            Test-Path -LiteralPath $dir -PathType Container | Should -BeTrue
            (Split-Path -Leaf $dir) | Should -BeLike ('virtusphere-qa-' + $stamp + '-*')
            Split-Path -Parent $dir | Should -Be $root
        }
    }

    It 'has check.ps1 delegate the directory name to the module instead of forming it' {
        $lines = @(Get-Content -LiteralPath $script:RunnerPath)
        @($lines | Where-Object { $_ -match "'virtusphere-qa-'\s*\+" }) | Should -BeNullOrEmpty
        @($lines | Where-Object { $_ -match 'New-Item.*-Force.*\$artifactDir' }) | Should -BeNullOrEmpty
        @($lines | Where-Object { $_ -match "'artifact-dir\.ps1'" }).Count | Should -BeGreaterThan 0
        @($lines | Where-Object { $_ -match '\$artifactDir\s*=\s*New-CheckArtifactDirectory\b.*-Stamp\s+\$runStamp' }).Count | Should -BeGreaterThan 0
        Test-Path -LiteralPath (Join-Path $script:ModuleDir 'artifact-dir.ps1') -PathType Leaf | Should -BeTrue
    }
}

Describe 'artifact directory prefixes for the other runners' {
    BeforeAll {
        function Invoke-PrefixedArtifactDirectoryCase {
            param([string]$Root, [string]$Stamp, [string]$Prefix)
            return @(& {
                param($module, $root, $stamp, $prefix)
                . $module
                if ($prefix) { New-CheckArtifactDirectory -Root $root -Stamp $stamp -Prefix $prefix }
                else { New-CheckArtifactDirectory -Root $root -Stamp $stamp }
            } (Join-Path $script:ModuleDir 'artifact-dir.ps1') $Root $Stamp $Prefix)
        }
    }

    It 'gives two guard runs with the same stamp distinct, existing, empty directories under their prefix' {
        $root = Join-Path $TestDrive 'guards-same-second'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $stamp = '20261012-120000'
        $prefix = 'virtusphere-guards-'

        $first = @(Invoke-PrefixedArtifactDirectoryCase -Root $root -Stamp $stamp -Prefix $prefix)
        $second = @(Invoke-PrefixedArtifactDirectoryCase -Root $root -Stamp $stamp -Prefix $prefix)

        @($first).Count | Should -Be 1
        @($second).Count | Should -Be 1
        $second[0] | Should -Not -Be $first[0]
        foreach ($dir in @($first[0], $second[0])) {
            Test-Path -LiteralPath $dir -PathType Container | Should -BeTrue
            @(Get-ChildItem -LiteralPath $dir -Force).Count | Should -Be 0
            (Split-Path -Leaf $dir) | Should -BeLike ($prefix + $stamp + '-*')
            Split-Path -Parent $dir | Should -Be $root
        }
    }

    It 'keeps the virtusphere-qa- name when no prefix is given' {
        $root = Join-Path $TestDrive 'qa-default-prefix'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $stamp = '20261012-120000'

        $created = @(Invoke-PrefixedArtifactDirectoryCase -Root $root -Stamp $stamp -Prefix '')

        @($created).Count | Should -Be 1
        (Split-Path -Leaf $created[0]) | Should -BeLike ('virtusphere-qa-' + $stamp + '-*')
        Test-Path -LiteralPath $created[0] -PathType Container | Should -BeTrue
    }
}

Describe 'schema convergence from a foreign working directory' {
    BeforeAll {
        # Same host-sh lookup as the restore-root regression: a missing sh fails here.
        $script:ConvergenceShExe = & { param($module) . $module; Find-Sh } (Join-Path $script:ModuleDir 'runtime.ps1')
        if (-not $script:ConvergenceShExe) { throw 'sh is required for the schema-convergence cwd regression' }
    }

    It 'loads struktur.sql from the repo root when started from a foreign working directory' {
        $scriptPath = (Join-Path $script:RepoRoot 'scripts/check-schema-convergence.sh') -replace '\\', '/'
        $structure = Join-Path $script:RepoRoot 'Docker/mysql/mysql-init/struktur.sql'
        $stubDir = Join-Path $TestDrive 'convergence-bin'
        $foreignCwd = Join-Path $TestDrive 'foreign-cwd'
        $stdinLog = Join-Path $TestDrive 'convergence-struktur-stdin.bin'
        New-Item -ItemType Directory -Path $stubDir, $foreignCwd -Force | Out-Null

        # Test double for the docker CLI: records the stdin of the fresh-schema
        # import (mysql ... vs_conv_struktur without -e) and answers every call
        # with 0. It never reaches a Docker engine.
        $stubLines = @(
            '#!/bin/sh',
            'for arg in "$@"; do',
            '  if [ "$arg" = "-e" ]; then exit 0; fi',
            'done',
            'case "$*" in',
            '  *" mysql "*" vs_conv_struktur") cat > "$VS_STUB_STDIN_LOG" ;;',
            'esac',
            'exit 0'
        )
        $stub = Join-Path $stubDir 'docker'
        [IO.File]::WriteAllText($stub, (($stubLines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
        if ($env:OS -ne 'Windows_NT') {
            & chmod '+x' $stub
            if ($LASTEXITCODE -ne 0) { throw 'convergence docker stub could not be made executable' }
        }

        $oldPath = $env:PATH
        $oldPassword = $env:MYSQL_ROOT_PASSWORD
        $oldStubLog = $env:VS_STUB_STDIN_LOG
        $oldLocation = (Get-Location).Path
        # The script reports its BLOCK lines on stderr. Under a caller that uses
        # ErrorActionPreference Stop, each native stderr line would become a
        # RemoteException before the assertions run, so the call is wrapped like
        # Invoke-Tool does: Continue locally, every line collected as a string,
        # the preference restored in finally. No exit-code assertion: the stub
        # answers no PHP call, so the run ends in a later, expected BLOCK.
        $oldErrorAction = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $env:PATH = $stubDir + [IO.Path]::PathSeparator + (Split-Path $script:ConvergenceShExe -Parent) + [IO.Path]::PathSeparator + $oldPath
            $env:MYSQL_ROOT_PASSWORD = 'convergence-test-only'
            $env:VS_STUB_STDIN_LOG = $stdinLog -replace '\\', '/'
            Set-Location -LiteralPath $foreignCwd
            $output = @(& $script:ConvergenceShExe $scriptPath 2>&1 | ForEach-Object { "$_" })
        } finally {
            Set-Location -LiteralPath $oldLocation
            $env:PATH = $oldPath
            $env:MYSQL_ROOT_PASSWORD = $oldPassword
            $env:VS_STUB_STDIN_LOG = $oldStubLog
            $ErrorActionPreference = $oldErrorAction
        }

        ($output -join "`n") | Should -Not -Match '\[schema-convergence\.fresh-load\]'
        Test-Path -LiteralPath $stdinLog -PathType Leaf | Should -BeTrue
        $expected = [IO.File]::ReadAllBytes($structure)
        $actual = [IO.File]::ReadAllBytes($stdinLog)
        $head = [Math]::Min(200, $expected.Length)
        $actual.Length | Should -BeGreaterOrEqual $head
        [Convert]::ToBase64String($actual, 0, $head) | Should -Be ([Convert]::ToBase64String($expected, 0, $head))
    }
}

Describe 'stamp naming and encoding guards over scripts/' {
    BeforeAll {
        # A directory name built from a text prefix and a second-precision stamp
        # collides when two runs start in the same second. Only artifact-dir.ps1
        # may form such a name (New-CheckArtifactDirectory).
        $script:StampNamePattern = '[''"][^''"]*-[''"]\s*\+\s*(?:\(\s*Get-Date\s+-Format\s+[''"]yyyyMMdd-HHmmss[''"]\s*\)|\$runStamp\b)|[''"][^''"]*-\$(?:runStamp\b|\(\s*Get-Date\s+-Format\s+[''"]yyyyMMdd-HHmmss[''"]\s*\))'
        $script:ScriptFiles = @(Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'scripts') -Filter '*.ps1' -File -Recurse)
    }

    It 'matches the stamp naming pattern on known cases and not on the stamp itself' {
        $positive = @(
            '$d = Join-Path $root (''virtusphere-guards-'' + (Get-Date -Format ''yyyyMMdd-HHmmss''))',
            '$d = Join-Path $root (''visual-baselines-'' + $runStamp)',
            '$d = "visual-baseline-review-$(Get-Date -Format ''yyyyMMdd-HHmmss'')"'
        )
        $negative = @(
            '$runStamp = Get-Date -Format ''yyyyMMdd-HHmmss''',
            '$artifactDir = New-CheckArtifactDirectory -Root ([System.IO.Path]::GetTempPath()) -Stamp $runStamp'
        )
        foreach ($line in $positive) { $line | Should -Match $script:StampNamePattern }
        foreach ($line in $negative) { $line | Should -Not -Match $script:StampNamePattern }
    }

    It 'keeps prefix-plus-stamp directory names out of scripts/ except in artifact-dir.ps1' {
        $own = Join-Path $script:ModuleDir 'artifact-dir.ps1'
        $files = @($script:ScriptFiles | Where-Object { $_.FullName -ne $own })
        $files.Count | Should -BeGreaterThan 0
        $hits = @()
        foreach ($file in $files) {
            $relative = $file.FullName.Substring($script:RepoRoot.Length).TrimStart('\', '/')
            $lineNumber = 0
            foreach ($text in @(Get-Content -LiteralPath $file.FullName)) {
                $lineNumber++
                if ($text -match $script:StampNamePattern) { $hits += ('{0}:{1}: {2}' -f $relative, $lineNumber, $text.Trim()) }
            }
        }
        if ($hits.Count -gt 0) {
            throw ('Verzeichnisname aus Praefix und Sekundenstempel ausserhalb von artifact-dir.ps1 (New-CheckArtifactDirectory verwenden): ' + ($hits -join ' | '))
        }
    }

    It 'keeps non-ASCII bytes in scripts/ and tests/powershell only behind a UTF-8 BOM' {
        $hits = @()
        $latin1 = [Text.Encoding]::GetEncoding(28591)
        foreach ($root in @('scripts', (Join-Path 'tests' 'powershell'))) {
            $files = @(Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot $root) -Recurse -File |
                Where-Object { $_.Extension -in '.ps1', '.psm1', '.psd1' })
            $files.Count | Should -BeGreaterThan 0
            foreach ($file in $files) {
                $bytes = [IO.File]::ReadAllBytes($file.FullName)
                if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { continue }
                # Latin-1 maps each byte to exactly one char, so the first char >= 0x80 is the first byte >= 0x80.
                $text = $latin1.GetString($bytes)
                $match = [regex]::Match($text, '[\x80-\xFF]')
                if ($match.Success) {
                    $relative = $file.FullName.Substring($script:RepoRoot.Length).TrimStart('\', '/')
                    $lineNumber = 1 + [regex]::Matches($text.Substring(0, $match.Index), '\n').Count
                    $hits += ('{0}:{1}: Nicht-ASCII-Byte ohne UTF-8-BOM' -f $relative, $lineNumber)
                }
            }
        }
        if ($hits.Count -gt 0) {
            throw ('Nicht-ASCII in BOM-losen Skripten (PS 5.1 liest sie als ANSI): ' + ($hits -join ' | '))
        }
    }
}

Describe 'JavaScript visual contracts' {
    It 'makes runner and Playwright consume the same browser resolver' {
        $runtime = Get-Content -LiteralPath (Join-Path $script:ModuleDir 'runtime.ps1') -Raw
        $config = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'tests/e2e') 'playwright.config.js') -Raw
        $runtime | Should -Match "tests'.*'e2e'.*'lib/browser-resolver\.js"
        $config | Should -Match "require\('./lib/browser-resolver'\)"
        $runtime | Should -Not -Match 'Get-ChildItem.*ms-playwright|chromium-\d+|C:\\Users\\'
        $config | Should -Not -Match 'chromium-\d+|C:\\Users\\'
    }

    It 'run their resolver, metadata, pixel and seed cases in the Integration gate visual-contract' {
        # The suite needs playwright-core and the lockfile Chromium, and the Fast
        # lane stays browser-free (docs/QA.md). It runs only as the Integration and
        # Release gate visual-contract; this case pins that it really covers the file.
        Test-Path -LiteralPath (Join-Path $script:RepoRoot 'tests/e2e/tests/visual-contract.test.js') -PathType Leaf | Should -BeTrue
        $integration = Get-Content -LiteralPath (Join-Path $script:ModuleDir 'gates-integration.ps1') -Raw
        $integration | Should -Match "Add-Gate -Name 'visual-contract'[^\n]*\n(?:.*\n){0,15}?.*@\('--test', 'tests/\*\.test\.js'\)"
        @($script:Golden.lanes.Integration) | Should -Contain 'visual-contract'
        @($script:Golden.lanes.Fast) | Should -Not -Contain 'visual-contract'
    }
}

Describe 'QA stack teardown carries the tools profile (BK-N5)' {
    BeforeAll {
        . (Join-Path $script:ModuleDir 'qa-identity.ps1')
        . (Join-Path $script:ModuleDir 'runtime.ps1')

        # The teardown branch is taken from the shipped runner, not re-typed here:
        # the if-statement in check.ps1's finally block that tests $script:qaStackStarted.
        $tokens = $null
        $errors = $null
        $runnerAst = [System.Management.Automation.Language.Parser]::ParseFile($script:RunnerPath, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $finallyBlocks = @($runnerAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.TryStatementAst] -and
                $null -ne $node.Finally -and $node.Finally.Extent.Text -match 'QA-Stack bleibt stehen'
        }, $true))
        $finallyBlocks.Count | Should -Be 1
        $teardownIf = @($finallyBlocks[0].Finally.Statements | Where-Object {
            $_ -is [System.Management.Automation.Language.IfStatementAst] -and
                $_.Clauses[0].Item1.Extent.Text -eq '$script:qaStackStarted'
        })
        $teardownIf.Count | Should -Be 1
        . (Join-Path $PSScriptRoot 'VirtuSphere.SourceBlock.ps1')
        $script:TeardownBranch = New-VsSourceBlock -Path $script:RunnerPath -Extent $teardownIf[0]

        function Invoke-QaTeardownCase {
            param([bool]$KeepArtifacts)
            # Synthetic root: only the identity values matter, no Docker is touched.
            $repoRoot = (Join-Path $TestDrive 'synthetic/qa-root')
            $identity = Get-QaStackIdentity $repoRoot
            $qaProject = $identity.Project
            $qaEnvFile = $identity.EnvFile
            $qaComposeOverride = $identity.ComposeOverride
            $script:qaStackStarted = $true

            # Everything Invoke-QaCompose puts in front of a subcommand (runtime.ps1).
            $script:DockerArguments = @()
            $null = Invoke-QaCompose @()
            $base = @($script:DockerArguments)

            $script:DockerArguments = @()
            $output = @(& $script:TeardownBranch 6>&1 | ForEach-Object { "$_" })
            return @{ Base = $base; Output = $output; Docker = @($script:DockerArguments) }
        }
    }

    BeforeEach {
        Mock Invoke-Tool {
            param($Exe, $Arguments)
            $script:DockerArguments = @($Arguments)
            return @{ ExitCode = 0; Output = @() }
        }
    }

    It 'tears the QA project down with the tools profile before the subcommand' {
        $case = Invoke-QaTeardownCase -KeepArtifacts $false
        $case.Docker | Should -Be (@($case.Base) + @('--profile', 'tools', 'down', '-v', '--remove-orphans'))
    }

    It 'prints the -KeepArtifacts teardown command with the same project, env file, compose files and tools profile' {
        $case = Invoke-QaTeardownCase -KeepArtifacts $true
        $case.Docker.Count | Should -Be 0
        $expected = 'docker ' + ((@($case.Base) + @('--profile', 'tools', 'down', '-v', '--remove-orphans')) -join ' ')
        ($case.Output -join "`n") | Should -Match ([regex]::Escape($expected))
    }
}

# QA1 (28.11.2026): -Gate qa-stack over a standing stack refilled qa-repo under
# running containers; compose up kept them, their subpath mounts pointed at
# deleted directories, and the first docker exec failed with "OCI runtime exec
# failed ... current working directory is outside of container mount namespace
# root", reported as fail. The gate now starts from an empty project, and an
# exec that never starts its process is an infrastructure error. The qa-stack
# body is taken from the shipped registration, not re-typed here.
Describe 'qa-stack over a standing QA stack (QA1)' {
    BeforeAll {
        . (Join-Path $script:ModuleDir 'qa-identity.ps1')
        . (Join-Path $script:ModuleDir 'runtime.ps1')
        . (Join-Path $script:ModuleDir 'registry.ps1')
        . (Join-Path $script:ModuleDir 'gates-integration.ps1')
        $script:OciExec = 'OCI runtime exec failed: exec failed: unable to start container process: current working directory is outside of container mount namespace root -- possible malicious path: unknown'

        function Get-QaStackBody {
            $gates = New-Object System.Collections.ArrayList
            $intRel = @('Integration', 'Release')
            Register-IntegrationCheckGates
            return @($gates | Where-Object { $_.Name -eq 'qa-stack' })[0].Body
        }
    }

    BeforeEach {
        $repoRoot = Join-Path $TestDrive ('qa-root-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $repoRoot 'Docker/qa') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $repoRoot '.env'), 'X=1')
        [System.IO.File]::WriteAllText((Join-Path $repoRoot 'Docker/qa/qa.env'), 'X=1')
        $identity = Get-QaStackIdentity $repoRoot
        $qaProject = $identity.Project
        $qaEnvFile = $identity.EnvFile
        $qaComposeOverride = $identity.ComposeOverride
        $qaPhpContainer = $identity.PhpContainer
        $qaMysqlContainer = $identity.MysqlContainer
        $qaServices = $identity.Services
        $qaPortalBase = $identity.PortalBase
        $script:qaStackStarted = $false
        $script:Standing = @('virtusphere-qa-php-1', 'virtusphere-qa-mysql-1')
        $script:StandingVolumes = @('virtusphere-qa_qa-repo', 'virtusphere-qa_mysql-data', 'virtusphere-qa_ssl')
        $script:DownExit = 0
        $script:LeftAfterDown = @()
        $script:PsExit = 0
        $script:MigResult = @{ ExitCode = 0; Output = @('pending=0'); StartFailed = $false }
        $script:Calls = @()
        Mock Invoke-Tool {
            param($Exe, $Arguments)
            $joined = @($Arguments) -join ' '
            $script:Calls += $joined
            if ($joined -match '^ps -a --filter label=com\.docker\.compose\.project=virtusphere-qa ') {
                return @{ ExitCode = $script:PsExit; Output = @($script:Standing); StartFailed = $false }
            }
            if ($joined -match '^volume ls --filter label=com\.docker\.compose\.project=virtusphere-qa ') {
                return @{ ExitCode = 0; Output = @($script:StandingVolumes); StartFailed = $false }
            }
            if ($joined -match ' --profile tools down -v --remove-orphans$') {
                $script:Standing = @($script:LeftAfterDown)
                return @{ ExitCode = $script:DownExit; Output = @(); StartFailed = $false }
            }
            if ($joined -match 'lib/migrate\.php$') { return $script:MigResult }
            return @{ ExitCode = 0; Output = @(); StartFailed = $false }
        }
        Mock Sync-QaSourceVolume { $script:Calls += 'SYNC'; return New-PassResult 'Pruefstand x' }
        Mock Invoke-WebRequest { return @{ StatusCode = 200 } }
    }

    It 'tears a standing stack down with the tools profile before the copy and names it in the pass detail' {
        $result = & (Get-QaStackBody)
        $result.class | Should -Be 'pass'
        $result.detail | Should -Match 'stehenden QA-Stack abgebaut \(2 Container, 3 Volumes\)$'
        $down = [array]::IndexOf($script:Calls, @($script:Calls | Where-Object { $_ -match ' --profile tools down -v --remove-orphans$' })[0])
        $down | Should -BeGreaterThan -1
        $down | Should -BeLessThan ([array]::IndexOf($script:Calls, 'SYNC'))
        $script:qaStackStarted | Should -BeTrue
    }

    It 'does not call down on an empty project' {
        $script:Standing = @()
        $script:StandingVolumes = @()
        $result = & (Get-QaStackBody)
        $result.class | Should -Be 'pass'
        $result.detail | Should -Not -Match 'abgebaut'
        @($script:Calls | Where-Object { $_ -match ' down ' }).Count | Should -Be 0
    }

    It 'still tears down leftover project volumes without containers, so the schema is fresh' {
        $script:Standing = @()
        $result = & (Get-QaStackBody)
        $result.detail | Should -Match '\(0 Container, 3 Volumes\)'
        @($script:Calls | Where-Object { $_ -match ' --profile tools down -v --remove-orphans$' }).Count | Should -Be 1
    }

    It 'is an infrastructure error, never a copy under running containers, when the teardown fails or leaves containers' {
        $script:DownExit = 1
        (& (Get-QaStackBody)).class | Should -Be 'infrastructure_error'
        $script:Calls | Should -Not -Contain 'SYNC'

        $script:Calls = @()
        $script:DownExit = 0
        $script:Standing = @('virtusphere-qa-php-1')
        $script:LeftAfterDown = @('virtusphere-qa-php-1')
        $left = & (Get-QaStackBody)
        $left.class | Should -Be 'infrastructure_error'
        $left.detail | Should -Match 'nach dem Abbau nicht leer'
        $script:Calls | Should -Not -Contain 'SYNC'

        $script:Calls = @()
        $script:PsExit = 1
        (& (Get-QaStackBody)).class | Should -Be 'infrastructure_error'
        $script:Calls | Should -Not -Contain 'SYNC'
    }

    It 'classifies an exec that cannot start in the PHP container as infrastructure_error, a real migration failure as fail' {
        $script:MigResult = @{ ExitCode = 126; Output = @($script:OciExec); StartFailed = $false }
        $broken = & (Get-QaStackBody)
        $broken.class | Should -Be 'infrastructure_error'
        $broken.detail | Should -Match 'docker exec in virtusphere-qa-php-1 startet nicht'
        @($broken.output) | Should -Contain $script:OciExec

        $script:MigResult = @{ ExitCode = 1; Output = @('Migration 0074 failed: Duplicate column'); StartFailed = $false }
        $real = & (Get-QaStackBody)
        $real.class | Should -Be 'fail'
        $real.detail | Should -Match 'Migrationen laufen auf dem frischen QA-Schema nicht durch'
    }

    It 'recognises only daemon-side exec start failures' {
        Test-DockerExecStartFailure @{ ExitCode = 126; Output = @($script:OciExec); StartFailed = $false } | Should -BeTrue
        Test-DockerExecStartFailure @{ ExitCode = 1; Output = @('Error response from daemon: No such container: virtusphere-qa-php-1'); StartFailed = $false } | Should -BeTrue
        Test-DockerExecStartFailure @{ ExitCode = 1; Output = @('Error response from daemon: container 0123abcd is not running'); StartFailed = $false } | Should -BeTrue
        Test-DockerExecStartFailure @{ ExitCode = 127; Output = @('docker nicht gefunden'); StartFailed = $true } | Should -BeTrue
        Test-DockerExecStartFailure @{ ExitCode = 0; Output = @($script:OciExec); StartFailed = $false } | Should -BeFalse
        Test-DockerExecStartFailure @{ ExitCode = 126; Output = @('sh: permission denied'); StartFailed = $false } | Should -BeFalse
        Test-DockerExecStartFailure @{ ExitCode = 1; Output = @('PHP Fatal error: x'); StartFailed = $false } | Should -BeFalse
        Test-DockerExecStartFailure $null | Should -BeFalse
    }
}

# C1: PHPStan keeps its result cache between Fast runs, in one volume per
# checkout and config, serialised by flock; the Release lane runs cold. Whether a cached
# result is still valid is PHPStan's own decision (config, lock files, versions,
# file hashes); these cases pin where the cache lives and that the gate can
# neither share it unlocked nor carry it into a release proof.
Describe 'PHPStan result cache (C1)' {
    BeforeAll {
        . (Join-Path $script:ModuleDir 'qa-identity.ps1')
        . (Join-Path $script:ModuleDir 'runtime.ps1')
        $script:FastSource = (Get-Content -LiteralPath (Join-Path $script:ModuleDir 'gates-fast.ps1') -Raw) -replace "`r`n", "`n"
    }

    BeforeEach {
        $repoRoot = 'C:/synthetic/checkout-a'
        $script:DockerCalls = @()
        $script:CreateExit = 0
        Mock Invoke-Tool -ParameterFilter { $Exe -eq 'docker' } {
            $script:DockerCalls += , @($Arguments)
            if (($Arguments -join ' ') -match '^volume create ') { return @{ ExitCode = $script:CreateExit; Output = @(); StartFailed = $false } }
            return @{ ExitCode = 0; Output = @(); StartFailed = $false }
        }
    }

    It 'derives one stable key per checkout path' {
        $a = Get-CheckoutCacheKey 'C:/synthetic/checkout-a'
        $a | Should -Match '^[0-9a-f]{16}$'
        Get-CheckoutCacheKey 'C:/synthetic/checkout-a/' | Should -Be $a
        Get-CheckoutCacheKey 'C:\synthetic\checkout-a' | Should -Be $a
        Get-CheckoutCacheKey 'C:/synthetic/checkout-b' | Should -Not -Be $a
        if ($env:OS -eq 'Windows_NT') { Get-CheckoutCacheKey 'c:/SYNTHETIC/checkout-a' | Should -Be $a }
    }

    It 'mounts the volume of checkout and config at the PHPStan tmpDir and runs PHPStan under flock outside the Release lane' {
        foreach ($lane in @('Fast', 'Integration')) {
            foreach ($config in Get-PhpStanConfigs) {
                $script:DockerCalls = @()
                $setup = Get-PhpStanCacheSetup -Lane $lane -Config $config.Name
                $setup.Outcome | Should -BeNullOrEmpty
                $volume = 'virtusphere-phpstan-cache-' + (Get-CheckoutCacheKey $repoRoot) + $config.CacheSuffix
                ($script:DockerCalls[0] -join ' ') | Should -Be ('volume create --label virtusphere.check=phpstan-cache ' + $volume)
                $setup.Mounts | Should -Be @('--mount', ('type=volume,source={0},target=/tmp/phpstan' -f $volume))
                $setup.Command | Should -Be @('flock', '/tmp/phpstan/.lock', 'composer')
            }
        }
    }

    It 'gives two checkouts and two configs four cache volumes' {
        $modes = @()
        foreach ($root in @('C:/synthetic/checkout-a', 'C:/synthetic/checkout-b')) {
            $repoRoot = $root
            foreach ($config in Get-PhpStanConfigs) { $modes += (Get-PhpStanCacheSetup -Lane 'Fast' -Config $config.Name).Mode }
        }
        @($modes | Select-Object -Unique).Count | Should -Be 4
        { Get-PhpStanCacheSetup -Lane 'Fast' -Config 'other' } | Should -Throw
        { Get-PhpStanCacheSetup -Lane 'Release' } | Should -Throw
    }

    It 'runs the Release lane cold, without any cache volume' {
        foreach ($config in Get-PhpStanConfigs) {
            $setup = Get-PhpStanCacheSetup -Lane 'Release' -Config $config.Name
            $setup.Mounts.Count | Should -Be 0
            $setup.Command | Should -Be @('composer')
            $setup.Mode | Should -Be 'kalt'
        }
        $script:DockerCalls.Count | Should -Be 0
        Get-PhpStanCacheState -Output @('Result cache restored. 0 files will be reanalysed.') -Mode 'kalt' | Should -Be 'Ergebniscache aus (Release-Lane, kalt)'
    }

    It 'reports an uncreatable cache volume as an infrastructure error' {
        $script:CreateExit = 1
        (Get-PhpStanCacheSetup -Lane 'Fast' -Config 'app').Outcome.class | Should -Be 'infrastructure_error'
    }

    It 'is red when either config is red and names both' {
        $configs = @(Get-PhpStanConfigs)
        $green = @{ ExitCode = 0; Output = @('[OK] No errors'); StartFailed = $false }
        $red = @{ ExitCode = 1; Output = @('Found 1 error'); StartFailed = $false }
        $missing = @{ ExitCode = 127; Output = @('docker nicht gefunden'); StartFailed = $true }
        $both = Merge-PhpStanRuns @(@{ Config = $configs[0]; Result = $green; State = 'a' }, @{ Config = $configs[1]; Result = $green; State = 'b' })
        $both.Result.ExitCode | Should -Be 0
        $both.Detail | Should -Be 'lib/portal gruen, a; tests/Machine-API gruen, b'
        $first = Merge-PhpStanRuns @(@{ Config = $configs[0]; Result = $red; State = 'a' }, @{ Config = $configs[1]; Result = $green; State = 'b' })
        $first.Result.ExitCode | Should -Be 1
        $first.Detail | Should -Be 'lib/portal rot, a; tests/Machine-API gruen, b'
        $second = Merge-PhpStanRuns @(@{ Config = $configs[0]; Result = $green; State = 'a' }, @{ Config = $configs[1]; Result = $red; State = 'b' })
        $second.Result.ExitCode | Should -Be 1
        $second.Detail | Should -Be 'lib/portal gruen, a; tests/Machine-API rot, b'
        $second.Result.Output | Should -Contain 'Found 1 error'
        (Merge-PhpStanRuns @(@{ Config = $configs[0]; Result = $green; State = 'a' }, @{ Config = $configs[1]; Result = $missing; State = 'b' })).Result.StartFailed | Should -BeTrue
    }

    It 'names what PHPStan said about its cache' {
        Get-PhpStanCacheState -Output @('x', 'Result cache restored. 0 files will be reanalysed.') -Mode 'v' | Should -Be 'Ergebniscache genutzt, 0 Datei(en) neu analysiert'
        Get-PhpStanCacheState -Output @('Result cache restored in 6.1 seconds. 1 file will be reanalysed.') -Mode 'v' | Should -Be 'Ergebniscache genutzt, 1 Datei(en) neu analysiert'
        Get-PhpStanCacheState -Output @('Result cache not used because the metadata do not match: projectConfig') -Mode 'v' | Should -Be 'Ergebniscache nicht genutzt: the metadata do not match: projectConfig'
        Get-PhpStanCacheState -Output @('Result cache not used because the cache file does not exist.') -Mode 'v' | Should -Be 'Ergebniscache nicht genutzt: the cache file does not exist'
        Get-PhpStanCacheState -Output @('[OK] No errors') -Mode 'v' | Should -Be 'Ergebniscache-Zustand nicht gemeldet'
    }

    It 'relies on the default tmpDir, so the volume target is where PHPStan keeps its cache' {
        # The mount target /tmp/phpstan is sys_get_temp_dir() . '/phpstan'. A
        # tmpDir or resultCachePath in the project config would move the cache
        # off the volume (every run cold) or, worse, into the checkout. The
        # composer scripts are the only place that names the two config files.
        $composer = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Docker/WebAPI/composer.json') -Raw | ConvertFrom-Json
        $files = @(Get-PhpStanConfigs | ForEach-Object {
            $composer.scripts.($_.Script) | Should -Match '^phpstan analyse -c \S+ '
            ($composer.scripts.($_.Script) -split ' ')[3]
        })
        $files | Should -Be @('phpstan.neon.dist', 'phpstan-tests.neon.dist')
        foreach ($file in $files) {
            $config = Get-Content -LiteralPath (Join-Path $script:RepoRoot ('Docker/WebAPI/' + $file)) -Raw
            $config | Should -Not -Match '(?m)^\s*(tmpDir|resultCachePath)\s*:'
        }
    }

    It 'runs the phpstan gate on the read-only copy with -vv and the lane-dependent cache' {
        $start = $script:FastSource.IndexOf("Add-Gate -Name 'phpstan'")
        $block = $script:FastSource.Substring($start, $script:FastSource.IndexOf('Add-Gate -Name', $start + 10) - $start)
        $block | Should -Match ([regex]::Escape('foreach ($config in Get-PhpStanConfigs)'))
        $block | Should -Match ([regex]::Escape('$cache = Get-PhpStanCacheSetup -Lane $Lane -Config $config.Name'))
        $block | Should -Match ([regex]::Escape("Invoke-AppComposer @('run', `$config.Script, '--', '-vv') -Mounts ((Get-FastSourceMountArgs `$source '/repo') + `$cache.Mounts) -Command `$cache.Command"))
        $block | Should -Match 'Get-PhpStanCacheState -Output \$r\.Output -Mode \$cache\.Mode'
        $block | Should -Match ([regex]::Escape('Merge-PhpStanRuns $runs'))
    }

    It 'keeps the default composer mounts and takes the caller''s mounts and command prefix when given' {
        $artifactDir = Join-Path $TestDrive ('run-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $artifactDir | Out-Null
        $qaEnvFile = Join-Path $script:RepoRoot 'Docker/qa/qa.env'
        $toolImages = @{ php = 'virtusphere-php:8.4-tooling' }
        Mock Test-DockerImage { return $true }

        $null = Invoke-AppComposer @('validate')
        $plain = @($script:DockerCalls[-1])
        ($plain -join ' ') | Should -Match ([regex]::Escape('-v C:/synthetic/checkout-a:/repo --tmpfs /repo/Docker/WebAPI/var:mode=1777'))
        ($plain -join ' ') | Should -Match ([regex]::Escape(':/repo/Docker/WebAPI/.env:ro'))
        @($plain[-2..-1]) | Should -Be @('composer', 'validate')

        $null = Invoke-AppComposer @('run', 'stan') -Mounts @('--mount', 'type=volume,source=s,target=/repo,readonly') -Command @('flock', '/tmp/phpstan/.lock', 'composer')
        $custom = @($script:DockerCalls[-1])
        ($custom -join ' ') | Should -Not -Match 'tmpfs|\.env'
        ($custom -join ' ') | Should -Match '^run --rm --mount type=volume,source=s,target=/repo,readonly -w /repo/Docker/WebAPI '
        @($custom[-5..-1]) | Should -Be @('flock', '/tmp/phpstan/.lock', 'composer', 'run', 'stan')
    }
}
