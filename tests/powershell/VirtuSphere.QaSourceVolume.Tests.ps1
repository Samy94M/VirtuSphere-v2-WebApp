# Contracts for the QA source volume qa-repo (OV1, 03.11.2026): the QA stack and
# phpunit-full read a verified copy of the checkout instead of the Docker Desktop
# 9p share. Selection, hash format, comparison, the stale-stack guard and the
# Compose override are pinned here; the copy itself is proven by qa-stack.

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:ModuleDir = Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib') 'check'
    . (Join-Path $script:ModuleDir 'qa-identity.ps1')
    . (Join-Path $script:ModuleDir 'runtime.ps1')

    function Invoke-Git {
        param([string]$Root, [string[]]$Arguments)
        $output = @(& git -C $Root @Arguments 2>&1)
        if ($LASTEXITCODE -ne 0) { throw ('git ' + ($Arguments -join ' ') + ': ' + ($output -join ' ')) }
    }

    function New-SourceFixture {
        $root = Join-Path $TestDrive ('src-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $root | Out-Null
        Invoke-Git $root @('init', '--quiet')
        Invoke-Git $root @('config', 'user.email', 'qa@example.invalid')
        Invoke-Git $root @('config', 'user.name', 'qa')
        Invoke-Git $root @('config', 'core.autocrlf', 'false')
        $files = @{
            '.gitignore'                            = "bin/`n.env`nqa-artifacts/`nnode_modules/`nDocker/WebAPI/var/`n"
            'Docker/WebAPI/lib/app.php'             = '<?php echo 1;'
            'Docker/WebAPI/lib/gone.php'            = '<?php echo 2;'
            'Docker/WebAPI/vendor/autoload.php'     = '<?php // tracked'
            'Ansible/site.yml'                      = '---'
        }
        foreach ($relative in $files.Keys) {
            $path = Join-Path $root $relative
            New-Item -ItemType Directory -Force -Path (Split-Path $path -Parent) | Out-Null
            [System.IO.File]::WriteAllText($path, $files[$relative])
        }
        Invoke-Git $root @('add', '-A')
        Invoke-Git $root @('commit', '--quiet', '-m', 'fixture')
        # Working-tree state after the commit: one change, one deletion, one new
        # file, ignored noise, the ignored Composer bin and a nested worktree.
        [System.IO.File]::WriteAllText((Join-Path $root 'Docker/WebAPI/lib/app.php'), '<?php echo 3;')
        Remove-Item -LiteralPath (Join-Path $root 'Docker/WebAPI/lib/gone.php')
        [System.IO.File]::WriteAllText((Join-Path $root 'Docker/WebAPI/lib/new.php'), '<?php')
        foreach ($noise in @('.env', 'Docker/WebAPI/.env', 'qa-artifacts/run/log.txt', 'tests/e2e/node_modules/x/index.js',
                'Docker/WebAPI/var/cache.bin', 'Docker/WebAPI/vendor/bin/phpunit', 'nested/inner.php')) {
            $path = Join-Path $root $noise
            New-Item -ItemType Directory -Force -Path (Split-Path $path -Parent) | Out-Null
            [System.IO.File]::WriteAllText($path, 'x')
        }
        # Another working tree inside this one (like .claude/worktrees): git
        # reports it as 'nested/' and it must not be copied.
        Invoke-Git (Join-Path $root 'nested') @('init', '--quiet')
        return $root
    }
}

Describe 'QA source selection (qa-repo)' {
    It 'takes tracked, changed and new files plus the Composer tree, and nothing ignored, deleted or nested' {
        $root = New-SourceFixture
        $selection = Get-QaSourceSelection $root
        $selection.Ok | Should -BeTrue
        @($selection.Files) | Should -Be @(
            '.gitignore', 'Ansible/site.yml', 'Docker/WebAPI/lib/app.php', 'Docker/WebAPI/lib/new.php',
            'Docker/WebAPI/vendor/autoload.php', 'Docker/WebAPI/vendor/bin/phpunit')
        @($selection.Directories) | Should -Be @(
            'Ansible', 'Docker', 'Docker/WebAPI', 'Docker/WebAPI/lib', 'Docker/WebAPI/vendor', 'Docker/WebAPI/vendor/bin')
    }

    It 'is an infrastructure failure outside a git checkout, not an empty copy' {
        $plain = Join-Path $TestDrive 'not-a-repo'
        New-Item -ItemType Directory -Force -Path $plain | Out-Null
        (Get-QaSourceSelection $plain).Ok | Should -BeFalse
    }
}

Describe 'QA source hashes' {
    It 'writes the sha256sum line format' {
        $root = Join-Path $TestDrive 'hash'
        New-Item -ItemType Directory -Force -Path (Join-Path $root 'a') | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $root 'a/b.txt'), 'abc')
        ((Get-QaSourceHashLines $root @('a/b.txt')) -join '|') | Should -Be @('ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  a/b.txt')
    }

    It 'accepts only an identical file set and names every difference' {
        $a = 'a' * 64
        $b = 'b' * 64
        $expected = @("$a  x.php", "$b  y/z.php")
        # The functions return one array object; compare its elements, not a wrapper.
        $same = Compare-QaSourceHashes $expected @("$b  ./y/z.php", ' Container probe Created', "$a  ./x.php")
        $same.Count | Should -Be 0
        $diff = Compare-QaSourceHashes $expected @("$a  ./x.php", "$a  ./y/z.php", "$a  ./extra.php")
        ($diff -join '|') | Should -Be 'Inhalt weicht ab: y/z.php|nur im Volume: extra.php'
        $missing = Compare-QaSourceHashes $expected @("$a  ./x.php")
        ($missing -join '|') | Should -Be 'fehlt im Volume: y/z.php'
        $empty = Compare-QaSourceHashes @() @()
        ($empty -join '|') | Should -Be 'Checkout-Liste leer'
    }

    It 'gives one digest per content set, independent of line order' {
        $x = ('a' * 64) + '  x'
        $y = ('b' * 64) + '  y'
        $one = Get-QaSourceDigest @($x, $y)
        Get-QaSourceDigest @($y, $x) | Should -Be $one
        Get-QaSourceDigest @($x, (('c' * 64) + '  y')) | Should -Not -Be $one
    }
}

Describe 'QA source copy and stale-stack guard' {
    BeforeEach {
        $script:FixtureRoot = New-SourceFixture
        $repoRoot = $script:FixtureRoot
        $identity = Get-QaStackIdentity $repoRoot
        $qaProject = 'ov1-pester'
        $qaEnvFile = $identity.EnvFile
        $qaComposeOverride = $identity.ComposeOverride
        $artifactDir = Join-Path $TestDrive ('run-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $artifactDir | Out-Null
        $script:artifactDir = $artifactDir
        $script:DockerCalls = @()
        $script:VolumeLines = $null
        Remove-Variable -Name qaSourceManifest -Scope Script -ErrorAction SilentlyContinue
        Mock Invoke-Tool -ParameterFilter { $Exe -eq 'docker' } {
            $script:DockerCalls += , @($Arguments)
            $joined = $Arguments -join ' '
            if ($joined -match ' run .* qa-source$') {
                # What the container would report: by default the exact checkout.
                $lines = if ($null -ne $script:VolumeLines) { $script:VolumeLines } else {
                    @(Get-Content -LiteralPath (Join-Path $script:artifactDir 'qa-source.checkout.sha256') | ForEach-Object { $_ -replace '  ', '  ./' })
                }
                [System.IO.File]::WriteAllLines((Join-Path $script:artifactDir 'qa-source.volume.sha256'), [string[]]$lines)
            }
            if ($joined -match '--entrypoint cat qa-source') { return @{ ExitCode = 0; Output = $script:VolumeLines; StartFailed = $false } }
            return @{ ExitCode = 0; Output = @(); StartFailed = $false }
        }
    }

    It 'builds the runtime image, copies the NUL-separated list and passes on an identical volume' {
        $result = Sync-QaSourceVolume
        $result.class | Should -Be 'pass'
        $result.detail | Should -Match '6 Dateien'
        $result.detail | Should -Match 'Datei fuer Datei identisch'
        ($script:DockerCalls[0] -join ' ') | Should -Match ' build php$'
        ($script:DockerCalls[1] -join ' ') | Should -Match ' run --rm --no-deps -T -v .+:/qa-evidence qa-source$'
        ($script:DockerCalls[1] -join ' ') | Should -Match '-p ov1-pester '
        $list = [System.IO.File]::ReadAllText((Join-Path $script:artifactDir 'qa-source.files'))
        $entries = @($list.TrimEnd([char]0).Split([char]0))
        $entries[0] | Should -Be 'Ansible'
        $entries | Should -Contain 'Docker/WebAPI/vendor/bin/phpunit'
        $entries | Should -Not -Contain '.env'
        $origin = Get-Content -LiteralPath (Join-Path $script:artifactDir 'qa-source.origin.json') -Raw | ConvertFrom-Json
        $origin.commit | Should -Match '^[0-9a-f]{40}$'
        @($origin.changed) | Should -Contain ' M Docker/WebAPI/lib/app.php'
        @($origin.changed) | Should -Contain ' D Docker/WebAPI/lib/gone.php'
        $origin.files | Should -Be 6
    }

    It 'refuses a volume that differs from the checkout' {
        $script:VolumeLines = @(('0' * 64) + '  ./Docker/WebAPI/lib/app.php')
        $result = Sync-QaSourceVolume
        $result.class | Should -Be 'infrastructure_error'
        $result.detail | Should -Match 'qa-repo weicht vom Checkout ab'
        @($result.output) | Should -Contain 'Inhalt weicht ab: Docker/WebAPI/lib/app.php'
    }

    It 'skips the guard after this run proved the copy and refuses a stale standing stack otherwise' {
        $sync = Sync-QaSourceVolume
        $sync.class | Should -Be 'pass'
        $calls = $script:DockerCalls.Count
        Confirm-QaSourceCurrent | Should -BeNullOrEmpty
        $script:DockerCalls.Count | Should -Be $calls

        Remove-Variable -Name qaSourceManifest -Scope Script -ErrorAction SilentlyContinue
        $script:VolumeLines = @(Get-Content -LiteralPath (Join-Path $script:artifactDir 'qa-source.volume.sha256'))
        Confirm-QaSourceCurrent | Should -BeNullOrEmpty
        ($script:DockerCalls[-1] -join ' ') | Should -Match ' run --rm --no-deps -T --entrypoint cat qa-source /qa-repo/meta/qa-source.sha256$'

        Remove-Variable -Name qaSourceManifest -Scope Script -ErrorAction SilentlyContinue
        [System.IO.File]::WriteAllText((Join-Path $script:FixtureRoot 'Docker/WebAPI/lib/app.php'), '<?php echo 4;')
        $stale = Confirm-QaSourceCurrent
        $stale.class | Should -Be 'infrastructure_error'
        $stale.detail | Should -Match 'zuerst -Gate qa-stack'
        @($stale.output) | Should -Be @('Inhalt weicht ab: Docker/WebAPI/lib/app.php')
    }
}

# NB-D (29.11.2026): the stale-stack guard compares file names, and PowerShell
# decodes native output with the code page of the starting console. With code page
# 850 the names with an umlaut never matched and every gate against a standing
# stack ended as infrastructure_error. Each probe is a child with a console of its
# own (CreateNoWindow), so the console of this run is never switched.
Describe 'QA source comparison does not depend on the console code page' {
    BeforeAll {
        $script:EngineExe = (Get-Process -Id $PID).Path
        # ASCII source: Windows PowerShell 5.1 reads this file as ANSI.
        $script:UmlautFile = 'Screenshots/Oberfl' + [char]0xE4 + 'che.jpg'
        $script:ProbeDir = Join-Path $TestDrive 'codepage'
        New-Item -ItemType Directory -Path $script:ProbeDir | Out-Null
        $script:ProbeScript = Join-Path $script:ProbeDir 'probe.ps1'
        [System.IO.File]::WriteAllText($script:ProbeScript, @'
param([int]$CodePage, [string]$ModuleDir, [string]$Root, [string]$Result)
[Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding($CodePage)
$before = [Console]::OutputEncoding.CodePage
. (Join-Path $ModuleDir 'runtime.ps1')
$repoRoot = $Root
$qaProject = 'nbd-pester'
$qaEnvFile = 'qa.env'
$qaComposeOverride = 'qa.yml'
$selection = Get-QaSourceSelection $repoRoot
$stale = Confirm-QaSourceCurrent
$report = @{ before = $before; after = [Console]::OutputEncoding.CodePage; files = @($selection.Files); class = 'current'; output = @() }
if ($null -ne $stale) { $report.class = $stale.class; $report.output = @($stale.output) }
[System.IO.File]::WriteAllText($Result, (ConvertTo-Json -InputObject $report), (New-Object System.Text.UTF8Encoding($false)))
'@)

        # A docker in front of the PATH that prints the stored list byte for byte,
        # like the real one prints what cat writes in the container.
        function Set-StoredList {
            param([string[]]$Lines)
            [System.IO.File]::WriteAllText((Join-Path $script:ProbeDir 'stored.sha256'), (($Lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
            if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
                [System.IO.File]::WriteAllText((Join-Path $script:ProbeDir 'docker.cmd'), "@type `"%~dp0stored.sha256`"`r`n")
            } else {
                $fake = Join-Path $script:ProbeDir 'docker'
                [System.IO.File]::WriteAllText($fake, "#!/bin/sh`ncat `"`$(dirname `"`$0`")/stored.sha256`"`n")
                & chmod '+x' $fake
            }
        }

        function Invoke-CodePageProbe {
            param([int]$CodePage, [string]$Root)
            $result = Join-Path $script:ProbeDir ('result-' + [guid]::NewGuid().ToString('N') + '.json')
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $script:EngineExe
            $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -CodePage {1} -ModuleDir "{2}" -Root "{3}" -Result "{4}"' -f $script:ProbeScript, $CodePage, $script:ModuleDir, $Root, $result
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.EnvironmentVariables['PATH'] = $script:ProbeDir + [System.IO.Path]::PathSeparator + $env:PATH
            $process = [System.Diagnostics.Process]::Start($psi)
            $stdoutTask = $process.StandardOutput.ReadToEndAsync()
            $stderrText = $process.StandardError.ReadToEnd()
            $process.WaitForExit()
            $process.Dispose()
            if (-not (Test-Path -LiteralPath $result)) { throw ('probe wrote no result: ' + $stdoutTask.Result + $stderrText) }
            return ([System.IO.File]::ReadAllText($result) | ConvertFrom-Json)
        }
    }

    BeforeEach {
        $script:CodePageRoot = New-SourceFixture
        $path = Join-Path $script:CodePageRoot $script:UmlautFile
        New-Item -ItemType Directory -Force -Path (Split-Path $path -Parent) | Out-Null
        [System.IO.File]::WriteAllText($path, 'jpg')
        $files = @('.gitignore', 'Ansible/site.yml', 'Docker/WebAPI/lib/app.php', 'Docker/WebAPI/lib/new.php',
            'Docker/WebAPI/vendor/autoload.php', 'Docker/WebAPI/vendor/bin/phpunit', $script:UmlautFile)
        $script:StoredLines = Get-QaSourceHashLines $script:CodePageRoot $files
    }

    It 'code page <codePage>: the umlaut name is selected, the standing stack counts as current, the console stays as it was' -ForEach @(
        @{ codePage = 850 }
        @{ codePage = 65001 }
    ) {
        Set-StoredList $script:StoredLines
        $probe = Invoke-CodePageProbe -CodePage $codePage -Root $script:CodePageRoot
        $probe.before | Should -Be $codePage
        $probe.after | Should -Be $codePage
        @($probe.files) | Should -Contain $script:UmlautFile
        (@($probe.output) -join '|') | Should -Be ''
        $probe.class | Should -Be 'current'
    }

    It 'code page <codePage>: a changed file with an umlaut is still refused under its real name' -ForEach @(
        @{ codePage = 850 }
        @{ codePage = 65001 }
    ) {
        Set-StoredList $script:StoredLines
        [System.IO.File]::WriteAllText((Join-Path $script:CodePageRoot $script:UmlautFile), 'other')
        $probe = Invoke-CodePageProbe -CodePage $codePage -Root $script:CodePageRoot
        $probe.class | Should -Be 'infrastructure_error'
        @($probe.output) | Should -Be @('Inhalt weicht ab: ' + $script:UmlautFile)
    }

    It 'no runner module switches the encoding of the user''s console' {
        $scripts = Join-Path $script:RepoRoot 'scripts'
        $modules = @(Get-ChildItem -LiteralPath $script:ModuleDir -Filter '*.ps1' -File | ForEach-Object { $_.FullName }) + (Join-Path $scripts 'check.ps1')
        $modules.Count | Should -BeGreaterThan 5
        $assignments = foreach ($module in $modules) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($module, [ref]$null, [ref]$null)
            $ast.FindAll({ param($n)
                $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -match '^\[(System\.)?Console\]::(Output|Input)Encoding$'
            }, $true) | ForEach-Object { '{0}:{1}' -f (Split-Path -Leaf $module), $_.Extent.StartLineNumber }
        }
        (@($assignments) -join '|') | Should -Be ''
    }
}

Describe 'Fast-gate source volume of one run (C1)' {
    BeforeAll {
        function Get-QaSourceServiceBlock {
            $override = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Docker/qa/docker-compose.qa.yml') -Raw) -replace "`r`n", "`n"
            return [regex]::Match($override, '(?ms)^  qa-source:\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|^\S|\z)').Groups[1].Value
        }
    }

    BeforeEach {
        $script:FixtureRoot = New-SourceFixture
        $repoRoot = $script:FixtureRoot
        $toolImages = @{ php = 'virtusphere-php:8.4-tooling' }
        $artifactDir = Join-Path $TestDrive ('virtusphere-qa-20261108-101500-4242-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory -Path $artifactDir | Out-Null
        $script:artifactDir = $artifactDir
        $script:DockerCalls = @()
        $script:VolumeLines = $null
        $script:CreateExit = 0
        $script:SeedCreateExit = 0
        $Lane = 'Fast'
        Remove-Variable -Name qaSourceManifest, fastSource, fastSourceVolume -Scope Script -ErrorAction SilentlyContinue
        Mock Invoke-Tool -ParameterFilter { $Exe -eq 'docker' } {
            $script:DockerCalls += , @($Arguments)
            $joined = $Arguments -join ' '
            if ($joined -match '^volume create --label virtusphere\.check=fast-source-seed ') {
                return @{ ExitCode = $script:SeedCreateExit; Output = @('created'); StartFailed = $false }
            }
            if ($joined -match '^volume create ') { return @{ ExitCode = $script:CreateExit; Output = @('created'); StartFailed = $false } }
            if ($joined -match '(qa-source-sync|fast-source-seed)\.sh$') {
                $evidence = ($joined | Select-String -Pattern '-v (\S+):/qa-evidence').Matches[0].Groups[1].Value
                $lines = if ($null -ne $script:VolumeLines) { $script:VolumeLines } else {
                    @(Get-Content -LiteralPath (Join-Path $evidence 'qa-source.checkout.sha256') | ForEach-Object { $_ -replace '  ', '  ./' })
                }
                [System.IO.File]::WriteAllLines((Join-Path $evidence 'qa-source.volume.sha256'), [string[]]$lines)
                if ($joined -match 'fast-source-seed\.sh$') {
                    return @{ ExitCode = 0; Output = @('fast-source-seed: 2 aus dem Checkout gelesen, 1 entfernt, 6 Dateien in qa-repo/tree'); StartFailed = $false }
                }
            }
            return @{ ExitCode = 0; Output = @(); StartFailed = $false }
        }
    }

    It 'fills the given volume through qa-source-sync.sh with the qa-stack selection and comparison, without touching qa-repo' {
        $result = Sync-QaSourceVolume -Volume 'run-src'
        $result.class | Should -Be 'pass'
        $result.detail | Should -Match '6 Dateien'
        $result.detail | Should -Match 'run-src Datei fuer Datei identisch'
        $script:DockerCalls.Count | Should -Be 1
        $copy = $script:DockerCalls[0] -join ' '
        $copy | Should -Not -Match 'compose'
        $copy | Should -Match ([regex]::Escape('type=volume,source=run-src,target=/qa-repo,volume-nocopy=true'))
        $copy | Should -Match ([regex]::Escape($script:FixtureRoot + ':/qa-source:ro'))
        $copy | Should -Match '--entrypoint sh virtusphere-php:8\.4-tooling /qa-source/Docker/qa/qa-source-sync\.sh$'
        # Nachweise im eigenen Unterordner; qa-stack desselben Laufs schreibt
        # seine Listen weiter direkt ins Laufverzeichnis.
        Test-Path -LiteralPath (Join-Path $script:artifactDir 'fast-source/qa-source.files') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:artifactDir 'qa-source.files') | Should -BeFalse
        # Das Merkmal "qa-repo in diesem Lauf geprueft" bleibt unberuehrt.
        Test-Path variable:script:qaSourceManifest | Should -BeFalse
    }

    It 'refuses a run volume that differs from the checkout' {
        $script:VolumeLines = @(('0' * 64) + '  ./Docker/WebAPI/lib/app.php')
        $result = Sync-QaSourceVolume -Volume 'run-src'
        $result.class | Should -Be 'infrastructure_error'
        $result.detail | Should -Match 'run-src weicht vom Checkout ab'
        @($result.output) | Should -Contain 'Inhalt weicht ab: Docker/WebAPI/lib/app.php'
    }

    It 'starts the copy container with the isolation of the qa-source Compose service' {
        # Nur die Kommandozeile zaehlt hier; ohne Checkout-Liste meldet der Mock eine Zeile.
        $script:VolumeLines = @('container output')
        $null = Invoke-FastSourceCopy -Volume 'run-src' -EvidenceDir $script:artifactDir
        $copy = @($script:DockerCalls[0])
        $block = Get-QaSourceServiceBlock
        $block | Should -Match 'network_mode: none'
        @($copy[[array]::IndexOf($copy, '--network') + 1]) | Should -Be 'none'
        $block | Should -Match '(?m)^    read_only: true$'
        $copy | Should -Contain '--read-only'
        $tmpfsList = @([regex]::Matches(([regex]::Match($block, '(?m)^    tmpfs:\n((?:      - [^\n]+\n)+)').Groups[1].Value), '- (\S+)') | ForEach-Object { $_.Groups[1].Value })
        $tmpfsList | Should -Be @('/tmp')
        foreach ($tmpfs in $tmpfsList) { ($copy -join ' ') | Should -Match ('--tmpfs ' + [regex]::Escape($tmpfs)) }
        $block | Should -Match '(?m)^    cap_drop:\n      - ALL$'
        ($copy -join ' ') | Should -Match '--cap-drop ALL'
        $capAdd = @([regex]::Matches(([regex]::Match($block, '(?m)^    cap_add:\n((?:      - [^\n]+\n)+)').Groups[1].Value), '- (\S+)') | ForEach-Object { $_.Groups[1].Value })
        $capAdd.Count | Should -BeGreaterThan 0
        $granted = @(for ($i = 0; $i -lt $copy.Count - 1; $i++) { if ($copy[$i] -eq '--cap-add') { $copy[$i + 1] } })
        ($granted | Sort-Object) | Should -Be ($capAdd | Sort-Object)
        $block | Should -Match 'no-new-privileges:true'
        ($copy -join ' ') | Should -Match '--security-opt no-new-privileges:true'
        $block | Should -Match ([regex]::Escape('entrypoint: ["sh", "/qa-source/Docker/qa/qa-source-sync.sh"]'))
        $copy[-1] | Should -Be '/qa-source/Docker/qa/qa-source-sync.sh'
    }

    It 'creates one volume named after the run directory, copies once and names the copy only at the first gate' {
        $first = Get-FastGateSource
        $first.Outcome | Should -BeNullOrEmpty
        $expected = (Split-Path -Leaf $script:artifactDir) + '-src'
        $first.Volume | Should -Be $expected
        $first.Note | Should -Match '^Pruefstand kopiert in [0-9.]+s \(Seed virtusphere-fast-seed-[0-9a-f]{16}, 2 aus dem Checkout gelesen, 1 entfernt\): .*Datei fuer Datei identisch'
        ($script:DockerCalls[0] -join ' ') | Should -Be ('volume create --label virtusphere.check=fast-source ' + $expected)
        $calls = $script:DockerCalls.Count
        $second = Get-FastGateSource
        $second.Volume | Should -Be $expected
        $second.Note | Should -Be ''
        $script:DockerCalls.Count | Should -Be $calls

        Remove-FastGateSource
        ($script:DockerCalls[-1] -join ' ') | Should -Be ('volume rm --force ' + $expected)
        $after = $script:DockerCalls.Count
        Remove-FastGateSource
        $script:DockerCalls.Count | Should -Be $after
    }

    It 'gives every later gate the same infrastructure error when the copy fails, and still removes the volume' {
        $script:VolumeLines = @(('0' * 64) + '  ./Docker/WebAPI/lib/app.php')
        $first = Get-FastGateSource
        $first.Outcome.class | Should -Be 'infrastructure_error'
        $calls = $script:DockerCalls.Count
        (Get-FastGateSource).Outcome.detail | Should -Be $first.Outcome.detail
        $script:DockerCalls.Count | Should -Be $calls
        Remove-FastGateSource
        ($script:DockerCalls[-1] -join ' ') | Should -Match '^volume rm --force .+-src$'
    }

    It 'reports an uncreatable volume as an infrastructure error' {
        $script:CreateExit = 1
        $result = Get-FastGateSource
        $result.Outcome.class | Should -Be 'infrastructure_error'
        $result.Outcome.detail | Should -Match 'nicht anlegbar'
        @($script:DockerCalls | Where-Object { ($_ -join ' ') -match 'qa-source-sync' }).Count | Should -Be 0
    }

    It 'keeps the read-only bind for a check root outside git (guard fixtures) and fails without git' {
        $plain = Join-Path $TestDrive ('plain-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $plain | Out-Null
        $repoRoot = $plain
        $fallback = Get-FastGateSource
        $fallback.Outcome | Should -BeNullOrEmpty
        $fallback.Volume | Should -Be ''
        $fallback.Note | Should -Be 'Pruef-Root ohne Git: Bind-Mount'
        $script:DockerCalls.Count | Should -Be 0
        (Get-FastSourceMountArgs $fallback '/repo') | Should -Be @('-v', ($plain + ':/repo:ro'))
        Remove-FastGateSource
        $script:DockerCalls.Count | Should -Be 0

        Remove-Variable -Name fastSource -Scope Script -ErrorAction SilentlyContinue
        Mock Invoke-Tool -ParameterFilter { $Exe -eq 'git' } { return @{ ExitCode = 127; Output = @('git fehlt'); StartFailed = $true } }
        (Get-FastGateSource).Outcome.class | Should -Be 'infrastructure_error'
    }

    It 'mounts tree/ of the run volume read-only unless the gate asks for a writable copy' {
        $source = @{ Volume = 'run-src' }
        (Get-FastSourceMountArgs $source '/repo') | Should -Be @('--mount', 'type=volume,source=run-src,target=/repo,volume-subpath=tree,volume-nocopy=true,readonly')
        (Get-FastSourceMountArgs $source '/repo' -Writable) | Should -Be @('--mount', 'type=volume,source=run-src,target=/repo,volume-subpath=tree,volume-nocopy=true')
        (Get-FastSourceMountArgs @{ Volume = '' } '/checkroot' -Writable) | Should -Be @('-v', ($repoRoot + ':/checkroot'))
    }

    It 'reads the checkout through one seed volume per checkout, kept after the run (VOLKOPIE)' {
        $key = Get-CheckoutCacheKey $script:FixtureRoot
        $seed = 'virtusphere-fast-seed-' + $key
        $first = Get-FastGateSource
        $first.Outcome | Should -BeNullOrEmpty
        ($script:DockerCalls[1] -join ' ') | Should -Be ('volume create --label virtusphere.check=fast-source-seed ' + $seed)
        $copy = @($script:DockerCalls | Where-Object { ($_ -join ' ') -match 'fast-source-seed\.sh$' })
        $copy.Count | Should -Be 1
        $line = $copy[0] -join ' '
        $line | Should -Match ([regex]::Escape(('type=volume,source={0},target=/qa-repo,volume-nocopy=true' -f $first.Volume)))
        $line | Should -Match ([regex]::Escape(('type=volume,source={0},target=/qa-seed,volume-nocopy=true' -f $seed)))
        $line | Should -Match ([regex]::Escape($script:FixtureRoot + ':/qa-source:ro'))
        $copy[0][-1] | Should -Be '/qa-source/scripts/lib/check/fast-source-seed.sh'
        @($script:DockerCalls | Where-Object { ($_ -join ' ') -match 'qa-source-sync' }).Count | Should -Be 0
        # Der Seed ist der Cache des Checkouts: der Lauf entfernt nur sein Volume.
        Remove-FastGateSource
        @($script:DockerCalls | Where-Object { ($_ -join ' ') -match '^volume rm ' } | ForEach-Object { $_[-1] }) | Should -Be @($first.Volume)
        # Ein anderer Checkout bekommt einen anderen Seed.
        Get-CheckoutCacheKey (Join-Path $TestDrive 'other') | Should -Not -Be $key
    }

    It 'still proves the run volume file by file when the seed path delivers a stale copy' {
        $script:VolumeLines = @(('0' * 64) + '  ./Docker/WebAPI/lib/app.php')
        $result = Get-FastGateSource
        $result.Outcome.class | Should -Be 'infrastructure_error'
        $result.Outcome.detail | Should -Match 'weicht vom Checkout ab'
        @($script:DockerCalls | Where-Object { ($_ -join ' ') -match 'fast-source-seed\.sh$' }).Count | Should -Be 1
    }

    It 'runs the Release lane cold through qa-source-sync.sh without any seed volume' {
        $Lane = 'Release'
        $first = Get-FastGateSource
        $first.Outcome | Should -BeNullOrEmpty
        $first.Note | Should -Match '^Pruefstand kopiert in [0-9.]+s \(kalt ohne Seed \(Release\)\): '
        @($script:DockerCalls | Where-Object { ($_ -join ' ') -match 'fast-source-seed|/qa-seed' }).Count | Should -Be 0
        @($script:DockerCalls | Where-Object { ($_ -join ' ') -match 'qa-source-sync\.sh$' }).Count | Should -Be 1
    }

    It 'reports an uncreatable seed volume as an infrastructure error before any copy' {
        $script:SeedCreateExit = 1
        $result = Get-FastGateSource
        $result.Outcome.class | Should -Be 'infrastructure_error'
        $result.Outcome.detail | Should -Match '^Seed-Volume virtusphere-fast-seed-[0-9a-f]{16} fuer den Pruefstand nicht anlegbar'
        @($script:DockerCalls | Where-Object { ($_ -join ' ') -match '(qa-source-sync|fast-source-seed)\.sh$' }).Count | Should -Be 0
        Remove-FastGateSource
        ($script:DockerCalls[-1] -join ' ') | Should -Match '^volume rm --force .+-src$'
    }

    It 'starts the seed copy with the same isolation as the plain copy and only adds the seed mount' {
        $script:VolumeLines = @('container output')
        $null = Invoke-FastSourceCopy -Volume 'run-src' -EvidenceDir $script:artifactDir
        $plain = @($script:DockerCalls[-1])
        $null = Invoke-FastSourceCopy -Volume 'run-src' -EvidenceDir $script:artifactDir -Seed 'seed-x'
        $seeded = @($script:DockerCalls[-1])
        $at = [array]::IndexOf($seeded, 'type=volume,source=seed-x,target=/qa-seed,volume-nocopy=true')
        $at | Should -BeGreaterThan 0
        $seeded[$at - 1] | Should -Be '--mount'
        $without = @($seeded[0..($at - 2)]) + @($seeded[($at + 1)..($seeded.Count - 2)])
        $without | Should -Be @($plain[0..($plain.Count - 2)])
        $seeded[-1] | Should -Be '/qa-source/scripts/lib/check/fast-source-seed.sh'
    }

    It 'compares the seed against the runner list and copies only what differs, under one lock (script contract)' {
        $script = (Get-Content -LiteralPath (Join-Path $script:ModuleDir 'fast-source-seed.sh') -Raw) -replace "`r`n", "`n"
        $script | Should -Match '(?m)^set -eu$'
        $script | Should -Match '(?m)^exec 9>/qa-seed/\.lock$'
        $script | Should -Match '(?m)^flock 9$'
        # Die Kopie in den Lauf geschieht unter dem Lock, die Pruefsummen des
        # Laufvolumes werden danach aus dem Volume selbst gerechnet.
        $script.IndexOf('cp -a /qa-seed/tree/. /qa-repo/tree/') | Should -BeLessThan $script.IndexOf('exec 9>&-')
        $script.IndexOf('exec 9>&-') | Should -BeLessThan $script.IndexOf('cd /qa-repo/tree')
        $script | Should -Match ([regex]::Escape('find . -type f -print0 | sort -z | xargs -0 -r sha256sum > /qa-repo/meta/qa-source.sha256'))
        $script | Should -Match ([regex]::Escape('find /qa-repo -mindepth 1 -delete'))
        $script | Should -Match ([regex]::Escape('--files-from=/tmp/copy'))
        # Der Inhalts-Hash traegt keinen Modus (Q2): Modi aus Checkout und Seed,
        # Modus-Unterschied liest neu, Schlussvergleich der Modi mit Exit 3.
        $script | Should -Match ([regex]::Escape("xargs -0 -r -P 8 -n 256 sh -c 'stat -c `"%a %n`" `"`$@`" > `"`$(mktemp /tmp/modes/part.XXXXXX)`"' stat-part < `"`$list`""))
        $script | Should -Match ([regex]::Escape('cat /tmp/modes/part.* > /tmp/source.modes'))
        $script | Should -Match ([regex]::Escape('else if (smode[p] != dmode[p]) print "M " p'))
        $script | Should -Match ([regex]::Escape("grep '^[CM] ' /tmp/delta | cut -c3-"))
        $script.IndexOf('cmp -s /tmp/source.modes.sorted /tmp/run.modes') | Should -BeGreaterThan $script.IndexOf('cp -a /qa-seed/tree/. /qa-repo/tree/')
        $script.IndexOf('exit 3') | Should -BeLessThan $script.IndexOf('mv "$out.tmp" "$out"')
    }

    It 'reports a failing seed script, such as a mode mismatch, as an infrastructure error naming the script' {
        Mock Invoke-FastSourceCopy { return @{ ExitCode = 3; Output = @('fast-source-seed: Modi in qa-repo/tree weichen vom Checkout ab:'); StartFailed = $false } }
        $result = Get-FastGateSource
        $result.Outcome.class | Should -Be 'infrastructure_error'
        $result.Outcome.detail | Should -Match '^fast-source-seed\.sh hat .+-src nicht gefuellt \(Exit 3\)$'
    }

    It 'adds the copy note only to the gate that paid for the copy' {
        $outcome = New-PassResult 'gruen'
        (Add-FastSourceNote $outcome @{ Note = 'Pruefstand kopiert in 1s: x' }).detail | Should -Be 'gruen [Pruefstand kopiert in 1s: x]'
        (Add-FastSourceNote (New-PassResult 'gruen') @{ Note = '' }).detail | Should -Be 'gruen'
    }
}

Describe 'Fast gates read the run copy instead of the working tree (C1)' {
    BeforeAll {
        $script:FastSource = (Get-Content -LiteralPath (Join-Path $script:ModuleDir 'gates-fast.ps1') -Raw) -replace "`r`n", "`n"
        function Get-GateBlock {
            param([string]$Name)
            $start = $script:FastSource.IndexOf("Add-Gate -Name '$Name'")
            if ($start -lt 0) { return '' }
            $next = $script:FastSource.IndexOf('Add-Gate -Name', $start + 10)
            if ($next -lt 0) { $next = $script:FastSource.Length }
            return $script:FastSource.Substring($start, $next - $start)
        }
    }

    It 'routes php-lint, phpunit-unit, phpstan and every ansible-* gate through Get-FastGateSource' {
        # Abgeleitet aus der Registrierung: ein neues ansible-*-Gate faellt hier auf.
        $ansible = @([regex]::Matches($script:FastSource, "Add-Gate -Name '(ansible-[a-z-]+)'") | ForEach-Object { $_.Groups[1].Value })
        # 6 seit C2: ansible-syntax entfiel (R2, Nutzerentscheid 08.11.2026).
        $ansible.Count | Should -BeGreaterOrEqual 6
        foreach ($name in (@('php-lint', 'phpunit-unit', 'phpstan') + $ansible)) {
            $block = Get-GateBlock $name
            $block | Should -Not -BeNullOrEmpty -Because $name
            $block | Should -Match '\$source = Get-FastGateSource\s+if \(\$source\.Outcome\) \{ return \$source\.Outcome \}' -Because $name
            $block | Should -Match 'Get-FastSourceMountArgs \$source' -Because $name
            $block | Should -Match 'Add-FastSourceNote' -Because $name
            $block | Should -Not -Match ([regex]::Escape("(`$repoRoot + ':/repo")) -Because $name
            $block | Should -Not -Match ([regex]::Escape("(`$repoRoot + ':/checkroot")) -Because $name
        }
    }

    It 'gives only phpunit-unit a writable copy' {
        foreach ($match in [regex]::Matches($script:FastSource, "Add-Gate -Name '([a-z-]+)'")) {
            $name = $match.Groups[1].Value
            $block = Get-GateBlock $name
            if ($name -eq 'phpunit-unit') { $block | Should -Match "Get-FastSourceMountArgs \`$source '/repo' -Writable" }
            else { $block | Should -Not -Match '-Writable' -Because $name }
        }
    }

    It 'removes the run volume in the finally block of check.ps1' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path (Join-Path $script:RepoRoot 'scripts') 'check.ps1'), [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $finally = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $node.Finally -and $node.Finally.Extent.Text -match 'QA-Stack bleibt stehen' }, $true))
        $finally.Count | Should -Be 1
        $finally[0].Finally.Extent.Text | Should -Match '(?m)^\s*Remove-FastGateSource\s*$'
    }
}

Describe 'QA stack reads only the verified copy' {
    BeforeAll {
        $composeBase = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'docker-compose.yml') -Raw) -replace "`r`n", "`n"
        $composeOverride = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Docker/qa/docker-compose.qa.yml') -Raw) -replace "`r`n", "`n"

        function Get-ServiceBlocks {
            param([string]$Compose)
            $blocks = @{}
            foreach ($match in [regex]::Matches($Compose, '(?ms)^  ([a-z][a-z0-9-]*):\n(.*?)(?=^  [a-z][a-z0-9-]*:\n|^[a-z]|\z)')) {
                $blocks[$match.Groups[1].Value] = $match.Groups[2].Value
            }
            return $blocks
        }
    }

    It 'replaces every working-tree bind of a QA service with a qa-repo or project volume on the same target' {
        # Derived from the base file: a new bind there must be answered here.
        $anchors = @{}
        foreach ($match in [regex]::Matches($composeOverride, '(?ms)^x-[a-z-]+: &([a-z-]+)\n(.*?)(?=^\S)')) {
            if ($match.Groups[2].Value -match '(?m)^  target: (\S+)$') { $anchors[$match.Groups[1].Value] = $Matches[1] }
        }
        $baseServices = Get-ServiceBlocks $composeBase
        $qaServices = Get-ServiceBlocks $composeOverride
        $checked = 0
        foreach ($service in (Get-QaStackIdentity (Join-Path $TestDrive 'synthetic')).Services) {
            if (-not $baseServices.ContainsKey($service)) { continue }
            $qaTargets = @()
            if ($qaServices.ContainsKey($service)) {
                foreach ($line in ($qaServices[$service] -split "`n")) {
                    # An anchor may be used as-is or merged with extra keys
                    # ("- <<: *qa-code" plus "read_only: true" on the webserver).
                    if ($line -match '^      - (?:<<: )?\*([a-z-]+)\s*$') { $qaTargets += $anchors[$Matches[1]] }
                    elseif ($line -match '^      - [a-z][a-z0-9-]*:(/[^:\s]+)') { $qaTargets += $Matches[1] }
                    elseif ($line -match '^        target: (\S+)$') { $qaTargets += $Matches[1] }
                }
            }
            foreach ($bind in [regex]::Matches($baseServices[$service], '(?m)^      - \./[^:\s]+:(/[^:\s]+)')) {
                $qaTargets | Should -Contain $bind.Groups[1].Value -Because ("{0} binds {1} from the working tree" -f $service, $bind.Groups[1].Value)
                $checked++
            }
        }
        $checked | Should -BeGreaterThan 5
        $composeOverride | Should -Not -Match '(?m)^      - \./'
    }

    It 'mounts code, playbooks, fixture and init schema from qa-repo/tree and keeps qa-source out of up' {
        foreach ($subpath in @('tree/Docker/WebAPI', 'tree/Ansible', 'tree/Docker/WebAPI/tests/fixtures/ldap', 'tree/Docker/mysql/mysql-init')) {
            $composeOverride | Should -Match ("(?m)^    subpath: " + [regex]::Escape($subpath) + '$')
        }
        $qaServices = Get-ServiceBlocks $composeOverride
        $qaServices['qa-source'] | Should -Match 'profiles: \["qa-source"\]'
        $qaServices['qa-source'] | Should -Match 'network_mode: none'
        $qaServices['qa-source'] | Should -Match '(?ms)target: /qa-source\n\s+read_only: true'
        (Get-QaStackIdentity (Join-Path $TestDrive 'synthetic')).Services | Should -Not -Contain 'qa-source'
        $composeOverride | Should -Match '(?m)^  qa-repo:$'
    }

    It 'fills the volume first in qa-stack and runs phpunit-full from it' {
        $integration = (Get-Content -LiteralPath (Join-Path $script:ModuleDir 'gates-integration.ps1') -Raw) -replace "`r`n", "`n"
        $integration.IndexOf('$source = Sync-QaSourceVolume') | Should -BeGreaterThan 0
        $integration.IndexOf('$source = Sync-QaSourceVolume') | Should -BeLessThan $integration.IndexOf('$logInit =')
        $integration | Should -Match ([regex]::Escape("'type=volume,source={0},target=/repo,volume-subpath=tree,volume-nocopy=true' -f `$qaIdentity.SourceVolume"))
        $phpunitFull = $integration.Substring($integration.IndexOf("Add-Gate -Name 'phpunit-full'"))
        $phpunitFull = $phpunitFull.Substring(0, $phpunitFull.IndexOf("Add-Gate -Name 'schema-convergence'"))
        $phpunitFull | Should -Not -Match ([regex]::Escape("(`$repoRoot + ':/repo')"))
        $phpunitFull.IndexOf('Confirm-QaSourceCurrent') | Should -BeLessThan $phpunitFull.IndexOf("'stop'")
        (Get-QaStackIdentity (Join-Path $TestDrive 'synthetic')).SourceVolume | Should -Be 'virtusphere-qa_qa-repo'
    }

    It 'attaches the phpunit-full container to every network of the stack before it starts (C-07)' {
        # Abgeleitet aus der Basis-Compose: jedes dort deklarierte Netz ausser
        # default muss die QA-Identitaet als <Projekt>_<Netz> kennen, sonst
        # erreicht der Testcontainer webserver:8080 nicht.
        $compose = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'docker-compose.yml') -Raw) -replace "`r`n", "`n"
        $block = [regex]::Match($compose, '(?ms)^networks:\n(.*?)(?=^\S|\z)').Groups[1].Value
        $declared = @([regex]::Matches($block, '(?m)^  ([A-Za-z0-9_.-]+):') | ForEach-Object { $_.Groups[1].Value })
        $declared | Should -Contain 'front'
        $identity = Get-QaStackIdentity (Join-Path $TestDrive 'synthetic')
        foreach ($net in @($declared | Where-Object { $_ -ne 'default' })) {
            $identity.FrontNetwork | Should -Be ('{0}_{1}' -f $identity.Project, $net)
        }
        $integration = (Get-Content -LiteralPath (Join-Path $script:ModuleDir 'gates-integration.ps1') -Raw) -replace "`r`n", "`n"
        $phpunitFull = $integration.Substring($integration.IndexOf("Add-Gate -Name 'phpunit-full'"))
        $phpunitFull = $phpunitFull.Substring(0, $phpunitFull.IndexOf("Add-Gate -Name 'schema-convergence'"))
        $phpunitFull | Should -Match "'create', '--rm'"
        $phpunitFull | Should -Match "'--network', \`$qaNetwork"
        $connect = $phpunitFull.IndexOf("'network', 'connect', `$qaIdentity.FrontNetwork")
        $connect | Should -BeGreaterThan 0
        $connect | Should -BeLessThan $phpunitFull.IndexOf("'start', '--attach'")
        $phpunitFull | Should -Not -Match "Invoke-Tool 'docker' @\('run'"
    }

    It 'checks the copy before any Playwright run or worker pause' {
        $integration = (Get-Content -LiteralPath (Join-Path $script:ModuleDir 'gates-integration.ps1') -Raw) -replace "`r`n", "`n"
        $suite = $integration.Substring($integration.IndexOf('function Invoke-PlaywrightSuite'))
        $suite.IndexOf('Confirm-QaSourceCurrent') | Should -BeGreaterThan 0
        $suite.IndexOf('Confirm-QaSourceCurrent') | Should -BeLessThan $suite.IndexOf("'stop'")
        $runtime = (Get-Content -LiteralPath (Join-Path $script:ModuleDir 'runtime.ps1') -Raw) -replace "`r`n", "`n"
        $pause = $runtime.Substring($runtime.IndexOf('function Invoke-WithPausedQaWorkers'))
        $pause.IndexOf('Confirm-QaSourceCurrent') | Should -BeGreaterThan 0
        $pause.IndexOf('Confirm-QaSourceCurrent') | Should -BeLessThan $pause.IndexOf('Get-QaWorkerSnapshot')
    }
}
