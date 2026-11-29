# Backup evidence for the System status page: scripts/backup-scrub.sh runs
# against a synthetic checkout in TestDrive. The drill record that
# scripts/restore_test.sh writes itself (N1b) is covered by RestoreRoot and the
# restore-drill gate; here only its file name is pinned to the portal reader.

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:ScrubScript = Join-Path (Join-Path $script:RepoRoot 'scripts') 'backup-scrub.sh'
    $script:DrillScript = Join-Path (Join-Path $script:RepoRoot 'scripts') 'restore_test.sh'
    $script:EvidenceReader = Join-Path (Join-Path (Join-Path (Join-Path $script:RepoRoot 'Docker') 'WebAPI') 'lib') 'backup_evidence.php'
    $script:CheckRuntime = Join-Path (Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib') 'check') 'runtime.ps1'
    . $script:CheckRuntime
    $script:ShExe = Find-Sh

    function Write-LfFile {
        param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyString()][string]$Content)
        New-Item -ItemType Directory -Path (Split-Path $Path -Parent) -Force | Out-Null
        [IO.File]::WriteAllText($Path, $Content.Replace("`r`n", "`n"), [Text.UTF8Encoding]::new($false))
    }

    function Get-Sha256Hex {
        param([Parameter(Mandatory)][string]$Path)
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    # A checkout with the two scripts and $Stamps complete backup sets.
    function New-EvidenceRoot {
        param([string[]]$Stamps = @('20261101-060000', '20261102-060000'))
        $root = Join-Path $TestDrive ('root-' + [guid]::NewGuid().ToString('N'))
        $scripts = Join-Path $root 'scripts'
        $backups = Join-Path (Join-Path $root 'Docker') 'backups'
        New-Item -ItemType Directory -Path $scripts, $backups -Force | Out-Null
        Copy-Item -LiteralPath $script:ScrubScript -Destination $scripts
        foreach ($stamp in $Stamps) {
            $db = "db-$stamp.sql.gz"
            $config = "config-$stamp.tar.gz.cms"
            Write-LfFile -Path (Join-Path $backups $db) -Content ("synthetic dump $stamp`n")
            Write-LfFile -Path (Join-Path $backups $config) -Content ("synthetic config $stamp`n")
            $manifest = '{0}  {1}{4}{2}  {3}{4}' -f (Get-Sha256Hex (Join-Path $backups $db)), $db, (Get-Sha256Hex (Join-Path $backups $config)), $config, "`n"
            Write-LfFile -Path (Join-Path $backups "manifest-$stamp.sha256") -Content $manifest
        }
        return $root
    }

    function Invoke-Sh {
        # -FirstPath wins over the directory of sh: on Linux that is /usr/bin, which
        # also holds the real docker of a CI runner.
        param([Parameter(Mandatory)][string]$Script, [string[]]$Arguments = @(), [string]$FirstPath = '')
        $oldPath = $env:PATH
        # run-pester.ps1 runs with Stop; under Windows PowerShell 5.1 every
        # stderr line of a native command would then end the test early.
        $ErrorActionPreference = 'Continue'
        try {
            $env:PATH = (@($FirstPath, (Split-Path $script:ShExe -Parent), $oldPath) | Where-Object { $_ -ne '' }) -join [IO.Path]::PathSeparator
            $output = @(& $script:ShExe ($Script -replace '\\', '/') @Arguments 2>&1 | ForEach-Object { [string]$_ })
            return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
        } finally {
            $env:PATH = $oldPath
        }
    }

    function Get-BackupFingerprint {
        param([Parameter(Mandatory)][string]$Root)
        $backups = Join-Path (Join-Path $Root 'Docker') 'backups'
        return @(Get-ChildItem -LiteralPath $backups -File | Sort-Object Name | ForEach-Object { $_.Name + '=' + (Get-Sha256Hex $_.FullName) }) -join ';'
    }

    function Get-ScrubStatusPath {
        param([Parameter(Mandatory)][string]$Root)
        return Join-Path (Join-Path (Join-Path (Join-Path $Root 'Docker') 'backups') 'status') 'backup-scrub.json'
    }

    function Get-ScrubStatus {
        param([Parameter(Mandatory)][string]$Root)
        return Get-Content -LiteralPath (Get-ScrubStatusPath $Root) -Raw | ConvertFrom-Json
    }

    # N2-A: the checked stamp of each result entry (<stamp>:<epoch>:<ok|failed>).
    function Get-ResultMap {
        param([Parameter(Mandatory)]$Status)
        $map = @{}
        foreach ($entry in @($Status.results)) {
            $parts = ([string]$entry).Split(':')
            $map[$parts[0]] = [pscustomobject]@{ At = [long]$parts[1]; Result = $parts[2] }
        }
        return $map
    }

    # N2-A: adds what backup.sh needs to the evidence root and runs it with a
    # fake docker. -FailDump makes mysqldump fail, so the run ends as failed.
    function Invoke-BackupRun {
        param([Parameter(Mandatory)][string]$Root, [switch]$FailDump)
        $scripts = Join-Path $Root 'scripts'
        $lib = Join-Path $scripts 'lib'
        New-Item -ItemType Directory -Path $lib -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'backup.sh') -Destination $scripts
        foreach ($name in 'env_file.sh', 'backup_crypto.sh') {
            Copy-Item -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib') $name) -Destination $lib
        }
        Write-LfFile -Path (Join-Path $Root 'docker-compose.yml') -Content "services: {}`n"
        Write-LfFile -Path (Join-Path $Root '.env') -Content "APP_KEY=n2a-fixture-app-key`n"
        $fakeBin = Join-Path $TestDrive ('bin-' + [guid]::NewGuid().ToString('N'))
        # The dump is random bytes, so its gzip stays above the 10 KiB floor;
        # the certificate query answers nothing, so the run stays unencrypted.
        $dump = if ($FailDump) { 'exit 1' } else { 'head -c 40000 /dev/urandom; exit 0' }
        Write-LfFile -Path (Join-Path $fakeBin 'docker') -Content ("#!/bin/sh`ncase `"`$*`" in`n  *mysqldump*) $dump ;;`nesac`nexit 0`n")
        if ($env:OS -ne 'Windows_NT') {
            & chmod '+x' (Join-Path $fakeBin 'docker')
            if ($LASTEXITCODE -ne 0) { throw 'fake docker could not be made executable' }
        }
        $saved = @{ SCHEDULE = $env:VIRTUSPHERE_BACKUP_SCHEDULE; CONTAINER = $env:VIRTUSPHERE_MYSQL_CONTAINER }
        try {
            $env:VIRTUSPHERE_BACKUP_SCHEDULE = '0 6 * * *'
            $env:VIRTUSPHERE_MYSQL_CONTAINER = 'fixture-n2a-mysql-never-real'
            return Invoke-Sh (Join-Path $scripts 'backup.sh') -FirstPath $fakeBin
        } finally {
            if ($null -eq $saved.SCHEDULE) { Remove-Item Env:VIRTUSPHERE_BACKUP_SCHEDULE -ErrorAction SilentlyContinue } else { $env:VIRTUSPHERE_BACKUP_SCHEDULE = $saved.SCHEDULE }
            if ($null -eq $saved.CONTAINER) { Remove-Item Env:VIRTUSPHERE_MYSQL_CONTAINER -ErrorAction SilentlyContinue } else { $env:VIRTUSPHERE_MYSQL_CONTAINER = $saved.CONTAINER }
        }
    }

    function Get-PhpConstant {
        param([Parameter(Mandatory)][string]$Name)
        $source = Get-Content -LiteralPath $script:EvidenceReader -Raw
        $match = [regex]::Match($source, "const $Name = '([^']+)';")
        if (-not $match.Success) { throw "constant $Name not found in backup_evidence.php" }
        return $match.Groups[1].Value
    }
}

Describe 'backup-scrub.sh' {
    BeforeAll {
        if (-not $script:ShExe) { throw 'sh is required for the backup evidence tests' }
    }

    It 'passes intact sets, reports progress and changes no backup' {
        $root = New-EvidenceRoot
        $before = Get-BackupFingerprint $root
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh')

        $run.ExitCode | Should -Be 0
        $run.Output | Should -Contain '[1/2] RUN 20261101-060000'
        $run.Output | Should -Contain '[1/2] pass 20261101-060000'
        $run.Output | Should -Contain '[2/2] pass 20261102-060000'
        $statusFile = Join-Path (Join-Path (Join-Path (Join-Path $root 'Docker') 'backups') 'status') (Get-PhpConstant 'VIRTUSPHERE_BACKUP_SCRUB_STATUS_FILE')
        $status = Get-Content -LiteralPath $statusFile -Raw | ConvertFrom-Json
        $status.status | Should -Be 'ok'
        $status.sets_checked | Should -Be 2
        $status.sets_failed | Should -Be 0
        @($status.failed_sets).Count | Should -Be 0
        ($status.ts -gt 0) | Should -BeTrue
        $status.mode | Should -Be 'all'
        $results = Get-ResultMap $status
        @($results.Keys | Sort-Object) | Should -Be @('20261101-060000', '20261102-060000')
        $results['20261101-060000'].Result | Should -Be 'ok'
        $before | Should -Be (Get-BackupFingerprint $root)
        @(Get-ChildItem -LiteralPath (Split-Path $statusFile -Parent) -Force | Where-Object { $_.Name -like '.*' }).Count | Should -Be 0
    }

    It 'fails a set whose archive no longer matches its manifest' {
        $root = New-EvidenceRoot
        Write-LfFile -Path (Join-Path (Join-Path (Join-Path $root 'Docker') 'backups') 'db-20261102-060000.sql.gz') -Content "bit rot`n"
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh')

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Contain '[2/2] fail 20261102-060000'
        $status = Get-Content -LiteralPath (Join-Path $root 'Docker/backups/status/backup-scrub.json') -Raw | ConvertFrom-Json
        $status.status | Should -Be 'failed'
        $status.sets_failed | Should -Be 1
        @($status.failed_sets) | Should -Be @('20261102-060000')
    }

    It 'fails a manifest that does not name exactly the dump and config of its own stamp' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000')
        $backups = Join-Path (Join-Path $root 'Docker') 'backups'
        $db = Join-Path $backups 'db-20261101-060000.sql.gz'
        Write-LfFile -Path (Join-Path $backups 'manifest-20261101-060000.sha256') -Content ((Get-Sha256Hex $db) + "  db-20261101-060000.sql.gz`n")
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh')

        $run.ExitCode | Should -Be 1
        (Get-Content -LiteralPath (Join-Path $backups 'status/backup-scrub.json') -Raw | ConvertFrom-Json).status | Should -Be 'failed'
    }

    It 'fails a set whose listed archive is missing while its manifest remains' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000')
        Remove-Item -LiteralPath (Join-Path $root 'Docker/backups/config-20261101-060000.tar.gz.cms')
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh')

        $run.ExitCode | Should -Be 1
    }

    It 'ends as a missing prerequisite without a set and keeps the previous result' {
        $root = New-EvidenceRoot -Stamps @()
        $statusFile = Join-Path $root 'Docker/backups/status/backup-scrub.json'
        Write-LfFile -Path $statusFile -Content "previous`n"
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh')

        $run.ExitCode | Should -Be 2
        ($run.Output -join "`n") | Should -Match '\[scrub\.no-backup\]'
        Get-Content -LiteralPath $statusFile -Raw | Should -Be "previous`n"
    }
}

Describe 'backup-scrub.sh --next (N2-A)' {
    BeforeAll {
        if (-not $script:ShExe) { throw 'sh is required for the backup evidence tests' }
    }

    It 'checks the set checked longest ago, never the newest, and changes no backup' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000', '20261102-060000', '20261103-060000')
        Write-LfFile -Path (Get-ScrubStatusPath $root) -Content '{"ts":1764000000,"status":"ok","mode":"next","sets_checked":2,"sets_failed":0,"failed_sets":[],"results":["20261101-060000:1764000000:ok","20261103-060000:1763000000:ok","20261102-060000:1763500000:ok"],"duration_s":0}'
        $before = Get-BackupFingerprint $root
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh') -Arguments @('--next')

        $run.ExitCode | Should -Be 0
        $run.Output | Should -Contain '[1/1] RUN 20261102-060000'
        $run.Output | Should -Contain '[1/1] pass 20261102-060000'
        ($run.Output -join "`n") | Should -Not -Match 'RUN 20261103-060000'
        $status = Get-ScrubStatus $root
        $status.mode | Should -Be 'next'
        $status.status | Should -Be 'ok'
        $status.sets_checked | Should -Be 3
        $results = Get-ResultMap $status
        ($results['20261102-060000'].At -gt 1763500000) | Should -BeTrue
        $results['20261101-060000'].At | Should -Be 1764000000
        $results['20261103-060000'].At | Should -Be 1763000000
        $before | Should -Be (Get-BackupFingerprint $root)
    }

    It 'checks a set without a result first, the oldest of them first' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000', '20261102-060000', '20261103-060000', '20261104-060000')
        Write-LfFile -Path (Get-ScrubStatusPath $root) -Content '{"ts":1764000000,"status":"ok","mode":"next","sets_checked":1,"sets_failed":0,"failed_sets":[],"results":["20261101-060000:1700000000:ok"],"duration_s":0}'
        $first = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh') -Arguments @('--next')
        $second = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh') -Arguments @('--next')

        $first.Output | Should -Contain '[1/1] pass 20261102-060000'
        $second.Output | Should -Contain '[1/1] pass 20261103-060000'
        (Get-ScrubStatus $root).sets_checked | Should -Be 3
    }

    It 'keeps an earlier finding while its set exists and drops sets that rotated away' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000', '20261102-060000', '20261103-060000')
        Write-LfFile -Path (Get-ScrubStatusPath $root) -Content '{"ts":1764000000,"status":"failed","mode":"next","sets_checked":3,"sets_failed":1,"failed_sets":["20261101-060000"],"results":["20261001-060000:1700000000:ok","20261101-060000:1764000000:failed","20261102-060000:1763000000:ok"],"duration_s":0}'
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh') -Arguments @('--next')

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Contain '[1/1] pass 20261102-060000'
        $status = Get-ScrubStatus $root
        $status.status | Should -Be 'failed'
        $status.sets_checked | Should -Be 2
        $status.sets_failed | Should -Be 1
        @($status.failed_sets) | Should -Be @('20261101-060000')
        (Get-ResultMap $status).ContainsKey('20261001-060000') | Should -BeFalse
    }

    It 'records a mismatch of the checked set' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000', '20261102-060000')
        Write-LfFile -Path (Join-Path $root 'Docker/backups/config-20261101-060000.tar.gz.cms') -Content "bit rot`n"
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh') -Arguments @('--next')

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Contain '[1/1] fail 20261101-060000'
        @((Get-ScrubStatus $root).failed_sets) | Should -Be @('20261101-060000')
    }

    It 'keeps the findings of a result written before N2-A' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000', '20261102-060000', '20261103-060000')
        Write-LfFile -Path (Get-ScrubStatusPath $root) -Content '{"ts":1764000000,"status":"failed","sets_checked":3,"sets_failed":1,"failed_sets":["20261101-060000"],"duration_s":4}'
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh') -Arguments @('--next')

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Contain '[1/1] pass 20261102-060000'
        $status = Get-ScrubStatus $root
        @($status.failed_sets) | Should -Be @('20261101-060000')
        (Get-ResultMap $status)['20261101-060000'].At | Should -Be 1764000000
    }

    It 'ends as a missing prerequisite without an older set and keeps the previous result' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000')
        Write-LfFile -Path (Get-ScrubStatusPath $root) -Content "previous`n"
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh') -Arguments @('--next')

        $run.ExitCode | Should -Be 2
        ($run.Output -join "`n") | Should -Match '\[scrub\.no-old-set\]'
        Get-Content -LiteralPath (Get-ScrubStatusPath $root) -Raw | Should -Be "previous`n"
    }

    It 'refuses an unknown argument before reading any set' {
        $root = New-EvidenceRoot
        $run = Invoke-Sh (Join-Path (Join-Path $root 'scripts') 'backup-scrub.sh') -Arguments @('--all')

        $run.ExitCode | Should -Be 2
        ($run.Output -join "`n") | Should -Match '\[scrub\.usage\]'
        Test-Path -LiteralPath (Get-ScrubStatusPath $root) | Should -BeFalse
    }
}

Describe 'backup.sh starts the scrub (N2-A)' {
    BeforeAll {
        if (-not $script:ShExe) { throw 'sh is required for the backup evidence tests' }
    }

    It 'checks an older set after a successful run, once its own status line is written' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000')
        $run = Invoke-BackupRun -Root $root

        $run.ExitCode | Should -Be 0
        $okLine = [array]::FindIndex([string[]]$run.Output, [Predicate[string]] { param($l) $l -like 'Backup OK:*' })
        $scrubLine = [array]::IndexOf([string[]]$run.Output, '[1/1] RUN 20261101-060000')
        ($okLine -ge 0) | Should -BeTrue
        ($scrubLine -gt $okLine) | Should -BeTrue
        $run.Output | Should -Contain '[1/1] pass 20261101-060000'
        $status = Get-ScrubStatus $root
        $status.mode | Should -Be 'next'
        (Get-ResultMap $status)['20261101-060000'].Result | Should -Be 'ok'
        $backupLines = @(Get-Content -LiteralPath (Join-Path $root 'Docker/backups/status/backup-status.jsonl'))
        $backupLines.Count | Should -Be 1
        ($backupLines[0] | ConvertFrom-Json).status | Should -Be 'ok'
    }

    It 'keeps the backup result when the scrub finds a mismatch' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000')
        Write-LfFile -Path (Join-Path $root 'Docker/backups/db-20261101-060000.sql.gz') -Content "bit rot`n"
        $run = Invoke-BackupRun -Root $root

        $run.ExitCode | Should -Be 0
        (Get-ScrubStatus $root).status | Should -Be 'failed'
        ((Get-Content -LiteralPath (Join-Path $root 'Docker/backups/status/backup-status.jsonl') | Select-Object -Last 1) | ConvertFrom-Json).status | Should -Be 'ok'
    }

    It 'starts no scrub after a failed run' {
        $root = New-EvidenceRoot -Stamps @('20261101-060000')
        $run = Invoke-BackupRun -Root $root -FailDump

        $run.ExitCode | Should -Be 1
        ($run.Output -join "`n") | Should -Not -Match 'Pruefsummen-Scrub'
        Test-Path -LiteralPath (Get-ScrubStatusPath $root) | Should -BeFalse
        ((Get-Content -LiteralPath (Join-Path $root 'Docker/backups/status/backup-status.jsonl') | Select-Object -Last 1) | ConvertFrom-Json).status | Should -Be 'failed'
    }
}

Describe 'evidence names' {
    It 'the scripts write the files the portal reader reads' {
        (Get-Content -LiteralPath $script:ScrubScript -Raw) | Should -Match ([regex]::Escape('STATUS_FILE="$STATUS_DIR/' + (Get-PhpConstant 'VIRTUSPHERE_BACKUP_SCRUB_STATUS_FILE') + '"'))
        (Get-Content -LiteralPath $script:DrillScript -Raw) | Should -Match ([regex]::Escape('DRILL_STATUS_FILE="$DRILL_STATUS_DIR/' + (Get-PhpConstant 'VIRTUSPHERE_RESTORE_DRILL_STATUS_FILE') + '"'))
        (Get-PhpConstant 'VIRTUSPHERE_RESTORE_DRILL_RECORD_COMMAND') | Should -Be 'sudo sh scripts/restore_test.sh'
        Test-Path -LiteralPath $script:DrillScript | Should -BeTrue -Because 'the portal hint names the drill that writes the record'
    }
}
