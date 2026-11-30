# Advisory gates (NF2): a network failure is infrastructure_error, a real finding
# stays fail, also when both happen at once, and nothing of it is ever green.
#
# fixtures/advisory-results holds real outputs, stdout before stderr as Invoke-Tool
# -Utf8 returns them: Composer 2.10.2 (project image), npm 11.11.0, trivy 0.72.0,
# captured on 2026-11-30. "offline" ran in a container without network; "both" has
# a vulnerable lock and a second, unreachable repository; "-ign" is the same run
# with --ignore-unreachable; s503 and html answer with HTTP 503 and a login page.
# The mirror host in the trivy output is replaced by a synthetic name.

BeforeAll {
    # As check.ps1 runs the gates; a run of this file alone would be laxer than the lane.
    Set-StrictMode -Version 1.0
    $allLanes = @('Fast', 'Integration', 'Release')
    $artifactDir = [string]$TestDrive
    $phpContainer = 'qa-php'
    $toolImages = @{ php = 'qa-php-image' }
    $null = $allLanes, $artifactDir, $phpContainer, $toolImages
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $checkDir = Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib/check'
    foreach ($module in @('runtime.ps1', 'advisory-results.ps1', 'gates-fast.ps1', 'gates-release.ps1')) {
        . (Join-Path $checkDir $module)
    }
    $script:Fixtures = Join-Path (Join-Path $PSScriptRoot 'fixtures') 'advisory-results'

    function Get-FixtureResult {
        param([string]$Name, [int]$ExitCode)
        $path = Join-Path $script:Fixtures ($Name + '.txt')
        return @{ ExitCode = $ExitCode; Output = @([System.IO.File]::ReadAllLines($path, [System.Text.Encoding]::UTF8)); StartFailed = $false }
    }

    # Registers the real gates and keeps their bodies; only the tool calls are stubbed.
    $script:GateBodies = @{}
    function Add-Gate {
        param([string]$Name, [string[]]$Lanes, [string]$Kind, [bool]$Network, [bool]$Advisory, [scriptblock]$Body)
        $null = $Lanes, $Kind, $Network, $Advisory
        $script:GateBodies[$Name] = $Body
    }
    Register-FastCheckGates
    Register-ReleaseCheckGates
}

Describe 'Get-JsonReport' {
    It 'reads the report out of a mixed output' {
        (Get-JsonReport @('npm warn x', '{', '  "a": 1', '}', 'npm error y')).a | Should -Be 1
    }

    It 'is null without a report, with a broken one and for an empty output' {
        Get-JsonReport @('no report') | Should -BeNullOrEmpty
        Get-JsonReport @('{', '  "a":', '}') | Should -BeNullOrEmpty
        Get-JsonReport @() | Should -BeNullOrEmpty
        Get-JsonReport @('}', '{') | Should -BeNullOrEmpty
    }
}

Describe 'composer-audit gate on real Composer outputs' {
    BeforeEach {
        $script:ComposerCalls = @()
        $script:ComposerAnswers = @()
        function Invoke-AppComposer {
            param([string[]]$Arguments, [switch]$Utf8)
            $null = $Utf8
            $script:ComposerCalls += , $Arguments
            return $script:ComposerAnswers[$script:ComposerCalls.Count - 1]
        }
    }

    It 'passes on a clean report' {
        $script:ComposerAnswers = @((Get-FixtureResult 'composer-online-clean-json' 0))
        $outcome = & $script:GateBodies['composer-audit']
        $outcome.class | Should -Be 'pass'
        $script:ComposerCalls.Count | Should -Be 1
        $script:ComposerCalls[0] | Should -Be @('audit', '--locked', '--format=json')
    }

    It 'fails on a finding and names the package' {
        $script:ComposerAnswers = @((Get-FixtureResult 'composer-online-vuln-json' 1))
        $outcome = & $script:GateBodies['composer-audit']
        $outcome.class | Should -Be 'fail'
        $outcome.detail | Should -Match 'meldet Funde: phpseclib/phpseclib \(Pakete je Art: advisories 1, abandoned 0, filter 0\)'
        $script:ComposerCalls.Count | Should -Be 1
    }

    It 'is infrastructure_error without network, although the second run alone ends with exit 0' {
        $script:ComposerAnswers = @((Get-FixtureResult 'composer-offline-clean-json' 100), (Get-FixtureResult 'composer-offline-clean-ign' 0))
        $outcome = & $script:GateBodies['composer-audit']
        $outcome.class | Should -Be 'infrastructure_error'
        $outcome.detail | Should -Be 'Advisory-Quelle nicht erreichbar (composer, exit 100): curl error 6 while downloading https://repo.packagist.org/packages.json: Could not resolve host: repo.packagist.org'
        $script:ComposerCalls.Count | Should -Be 2
        $script:ComposerCalls[1] | Should -Be @('audit', '--locked', '--format=json', '--ignore-unreachable')
    }

    It 'fails when a finding and an unreachable source come together' {
        $script:ComposerAnswers = @((Get-FixtureResult 'composer-online-both-json' 100), (Get-FixtureResult 'composer-online-both-ign' 1))
        $outcome = & $script:GateBodies['composer-audit']
        $outcome.class | Should -Be 'fail'
        $outcome.detail | Should -Match 'meldet Funde, obwohl eine Advisory-Quelle nicht erreichbar war: phpseclib/phpseclib'
    }

    It 'stays infrastructure_error when the second run brings no report' {
        $script:ComposerAnswers = @((Get-FixtureResult 'composer-online-both-json' 100), @{ ExitCode = 1; Output = @('docker: gone'); StartFailed = $false })
        (& $script:GateBodies['composer-audit']).class | Should -Be 'infrastructure_error'
        # A clean second report without the list of unreachable sources is no pass either.
        $script:ComposerCalls = @()
        $script:ComposerAnswers = @((Get-FixtureResult 'composer-online-both-json' 100), (Get-FixtureResult 'composer-online-clean-json' 0))
        (& $script:GateBodies['composer-audit']).class | Should -Be 'infrastructure_error'
    }

    It 'is infrastructure_error on HTTP 503' {
        $script:ComposerAnswers = @((Get-FixtureResult 'composer-online-s503-json' 100), (Get-FixtureResult 'composer-offline-clean-ign' 0))
        $outcome = & $script:GateBodies['composer-audit']
        $outcome.class | Should -Be 'infrastructure_error'
        $outcome.detail | Should -Match 'HTTP/1\.1 503 Service Unavailable'
    }

    It 'is infrastructure_error when the answer is no JSON or the lock is missing (exit 1 without a report)' {
        $script:ComposerAnswers = @((Get-FixtureResult 'composer-online-html-json' 1))
        $outcome = & $script:GateBodies['composer-audit']
        $outcome.class | Should -Be 'infrastructure_error'
        $outcome.detail | Should -Match 'ohne Bericht \(exit 1\): .*does not contain valid JSON'
        $script:ComposerCalls = @()
        $script:ComposerAnswers = @((Get-FixtureResult 'composer-online-nolock-json' 1))
        (& $script:GateBodies['composer-audit']).class | Should -Be 'infrastructure_error'
    }

    It 'never passes on exit 0 without a report or with an unreachable source in it' {
        foreach ($answer in @(
                (Get-FixtureResult 'composer-offline-clean-ign' 0),
                @{ ExitCode = 0; Output = @(); StartFailed = $false },
                @{ ExitCode = 0; Output = @('{', '  "other": []', '}'); StartFailed = $false })) {
            $script:ComposerCalls = @()
            $script:ComposerAnswers = @($answer)
            (& $script:GateBodies['composer-audit']).class | Should -Be 'infrastructure_error'
        }
    }

    It 'is infrastructure_error when docker never starts or the image is missing' {
        $script:ComposerAnswers = @(@{ ExitCode = 127; Output = @('docker fehlt'); StartFailed = $true })
        (& $script:GateBodies['composer-audit']).class | Should -Be 'infrastructure_error'
        $script:ComposerCalls = @()
        $script:ComposerAnswers = @($null)
        (& $script:GateBodies['composer-audit']).class | Should -Be 'infrastructure_error'
    }
}

Describe 'npm-audit on real npm outputs' {
    It 'passes and fails on a report' {
        (Get-NpmAuditOutcome (Get-FixtureResult 'npm-clean' 0) 'r.json').class | Should -Be 'pass'
        $outcome = Get-NpmAuditOutcome (Get-FixtureResult 'npm-vuln' 1) 'r.json'
        $outcome.class | Should -Be 'fail'
        $outcome.detail | Should -Be 'npm audit meldet Advisories ab high (Bericht: r.json)'
    }

    It 'is infrastructure_error for <Case>' -TestCases @(
        @{ Case = 'npm-dns'; Reason = 'getaddrinfo ENOTFOUND' }
        @{ Case = 'npm-s503'; Reason = '503 Service Unavailable' }
        @{ Case = 'npm-html'; Reason = 'invalid json response body' }
    ) {
        param($Case, $Reason)
        $outcome = Get-NpmAuditOutcome (Get-FixtureResult $Case 1) 'r.json'
        $outcome.class | Should -Be 'infrastructure_error'
        $outcome.detail | Should -Match $Reason
    }

    It 'never passes without a verdict' {
        (Get-NpmAuditOutcome @{ ExitCode = 0; Output = @(); StartFailed = $false } 'r.json').class | Should -Be 'infrastructure_error'
        (Get-NpmAuditOutcome (Get-FixtureResult 'npm-dns' 0) 'r.json').class | Should -Be 'infrastructure_error'
        (Get-NpmAuditOutcome @{ ExitCode = 127; Output = @('npm'); StartFailed = $true } 'r.json').class | Should -Be 'infrastructure_error'
    }

    It 'asks the registry even when the npm configuration says offline' {
        $script:GateBodies['npm-audit'].ToString() | Should -Match "'--json', '--offline=false'"
        $script:GateBodies['npm-audit'].ToString() | Should -Match 'Get-NpmAuditOutcome \$r \$reportPath'
    }
}

Describe 'image-cve and sbom tell a finding from a failure of trivy' {
    BeforeEach {
        $script:TrivyAnswers = @{}
        function Get-RuntimeImages { return @{ Images = @('a', 'b'); Missing = @() } }
        function Test-Path { return $true }
        # Key: image and whether the call asks for findings (--exit-code).
        function Invoke-Trivy {
            param([string[]]$Arguments)
            $key = '{0}:{1}' -f $Arguments[-1], $(if ($Arguments -contains '--exit-code') { 'scan' } else { 'report' })
            if (-not $script:TrivyAnswers.ContainsKey($key)) { return @{ ExitCode = 0; Output = @(); StartFailed = $false } }
            return $script:TrivyAnswers[$key]
        }
    }

    It 'passes when every image is clean' {
        (& $script:GateBodies['image-cve']).class | Should -Be 'pass'
    }

    It 'fails on a finding' {
        $script:TrivyAnswers['a:scan'] = @{ ExitCode = 10; Output = @('CVE-x'); StartFailed = $false }
        $outcome = & $script:GateBodies['image-cve']
        $outcome.class | Should -Be 'fail'
        $outcome.detail | Should -Match 'CVEs offen in: a '
    }

    It 'is infrastructure_error when the CVE database cannot be loaded, in either call' {
        foreach ($call in @('a:report', 'b:scan')) {
            $script:TrivyAnswers = @{ $call = (Get-FixtureResult 'trivy-net-fatal' 1) }
            $outcome = & $script:GateBodies['image-cve']
            $outcome.class | Should -Be 'infrastructure_error'
            $outcome.detail | Should -Match ('trivy ohne Ergebnis fuer: ' + $call.Substring(0, 1))
        }
    }

    It 'fails on a finding in <Finding> while <Failure> could not be scanned' -TestCases @(
        @{ Finding = 'a'; Failure = 'b' }
        @{ Finding = 'b'; Failure = 'a' }
    ) {
        param($Finding, $Failure)
        $script:TrivyAnswers[$Finding + ':scan'] = @{ ExitCode = 10; Output = @('CVE-x'); StartFailed = $false }
        $script:TrivyAnswers[$Failure + ':report'] = (Get-FixtureResult 'trivy-net-fatal' 1)
        $outcome = & $script:GateBodies['image-cve']
        $outcome.class | Should -Be 'fail'
        $outcome.detail | Should -Match ('offen in: {0}; nicht geprueft: {1} ' -f $Finding, $Failure)
    }

    It 'keeps the sbom fail for trivy itself and is infrastructure_error when docker cannot run it' {
        $script:TrivyAnswers['a:report'] = @{ ExitCode = 125; Output = @('docker: pull'); StartFailed = $false }
        (& $script:GateBodies['sbom']).class | Should -Be 'infrastructure_error'
        $script:TrivyAnswers['a:report'] = @{ ExitCode = 1; Output = @('trivy'); StartFailed = $false }
        (& $script:GateBodies['sbom']).class | Should -Be 'fail'
    }
}

Describe 'the offline bundle uses the same finding exit code' {
    BeforeAll {
        $script:Bundle = [System.IO.File]::ReadAllText((Join-Path (Join-Path $script:RepoRoot 'scripts') 'build-offline-bundle.sh'))
    }

    It 'asks trivy for the code of Get-TrivyFindingExitCode and treats only that one as a finding' {
        $code = Get-TrivyFindingExitCode
        $code | Should -Not -BeIn @(0, 1, 125, 126, 127)
        [regex]::Matches($script:Bundle, '--exit-code (\d+)').Count | Should -Be 1
        $script:Bundle | Should -Match ('--exit-code {0} "\$ref" >/dev/null \|\| cve_rc=\$\?' -f $code)
        $script:Bundle | Should -Match ('(?s)case "\$cve_rc" in\s+0\) ;;\s+{0}\)[^;]*?CVE_FAILED=1\s+;;\s+\*\)[^;]*?CVE_UNSCANNED=1' -f $code)
    }

    It 'ends with a finding before it ends with an incomplete environment' {
        $finding = $script:Bundle.IndexOf('if [ "$CVE_FAILED" -ne 0 ]')
        $incomplete = $script:Bundle.IndexOf('if [ "$CVE_UNSCANNED" -ne 0 ]')
        $finding | Should -BeGreaterThan 0
        $incomplete | Should -BeGreaterThan $finding
        $script:Bundle.Substring($incomplete) | Should -Match '(?s)^.*?exit 2\s+fi'
    }
}

# Sections 2 to 4 under a real shell, with the real locks: set -e ends a script at the
# first call that fails, which no look at the text shows. Only dkr answers from a table.
Describe 'loading and CVE sections of the offline bundle, executed' {
    BeforeAll {
        $script:ShExe = Find-Sh
        if (-not $script:ShExe) { throw 'sh not found: the sections of the bundle cannot be proven (infrastructure)' }
        $bundle = [System.IO.File]::ReadAllText((Join-Path (Join-Path $script:RepoRoot 'scripts') 'build-offline-bundle.sh')) -replace "`r`n", "`n"
        $start = $bundle.IndexOf('# --- 2) PHP-Abhaengigkeiten')
        $end = $bundle.IndexOf('# --- 5) ')
        if ($start -lt 0 -or $end -le $start) { throw 'sections of the bundle not found (zero-match)' }
        $script:CveSection = $bundle.Substring($start, $end - $start)
        $script:CveStub = @'
set -eu
STAGE=.
OUT_M=.
ROOT_M=.
TRIVY_REF=trivy
ANSIBLE_IMAGE=ansible
PHP_IMAGE=php
dkr() {
    kind=report
    for last in "$@"; do
        case "$last" in
            spdx-json) kind=sbom ;;
            --exit-code) kind=scan ;;
            *'composer install'*) kind=vendor ;;
            ansible-galaxy) kind=galaxy ;;
            pip) kind=wheels ;;
            python3) kind=probe ;;
        esac
    done
    case "$kind" in vendor|galaxy|wheels) last=load ;; esac
    printf '%s:%s\n' "$last" "$kind" >> calls
    if [ "$kind" = wheels ]; then
        mkdir -p deps/wheels
        : > deps/wheels/ansible_core-1-py3-none-any.whl
    fi
    answer=$(sed -n "s|^$last:$kind=||p" answers)
    return "${answer:-0}"
}
'@ -replace "`r`n", "`n"
        $script:CveRuns = 0

        function Invoke-CveSection {
            param([string[]]$Answers = @())
            $script:CveRuns++
            $work = Join-Path $TestDrive ('cve-{0}' -f $script:CveRuns)
            foreach ($directory in @('sbom', 'reports', 'deps', 'runner', 'collections')) { New-Item -ItemType Directory -Path (Join-Path $work $directory) -Force | Out-Null }
            $files = @{
                'run.sh'      = $script:CveStub + "`nROOT='" + ($script:RepoRoot -replace '\\', '/') + "'`n" + $script:CveSection + "`necho reached-the-end`n"
                'answers'     = (@($Answers | ForEach-Object { $_ + "`n" }) -join '')
                '.all-images' = "a`tt`ti`td`tf`nb`tt`ti`td`tf`n"
            }
            foreach ($name in $files.Keys) { [System.IO.File]::WriteAllText((Join-Path $work $name), $files[$name], (New-Object System.Text.UTF8Encoding($false))) }
            # sh.exe started directly has no usr/bin in PATH (Invoke-CheckShell).
            $previousPath = $env:PATH
            $env:PATH = (Split-Path $script:ShExe -Parent) + [System.IO.Path]::PathSeparator + $env:PATH
            Push-Location $work
            try {
                $output = @(& $script:ShExe 'run.sh')
                return @{ ExitCode = $LASTEXITCODE; Text = ($output -join "`n"); Calls = @([System.IO.File]::ReadAllLines((Join-Path $work 'calls'))) }
            } finally {
                Pop-Location
                $env:PATH = $previousPath
            }
        }
    }

    It 'goes on when every image is clean' {
        $run = Invoke-CveSection
        $run.ExitCode | Should -Be 0
        $run.Text | Should -Match 'reached-the-end$'
        $run.Calls | Should -Be @('load:vendor', 'load:galaxy', 'load:wheels', 'a:sbom', 'a:report', 'a:scan', 'b:sbom', 'b:report', 'b:scan')
    }

    It 'ends with 2 when <Step> fails (exit <Code>) and <Source> does not answer' -TestCases @(
        @{ Step = 'vendor'; Code = 100; Source = 'https://api.github.com/'; Text = 'composer vendor' }
        @{ Step = 'vendor'; Code = 1; Source = 'https://api.github.com/'; Text = 'composer vendor' }
        @{ Step = 'galaxy'; Code = 1; Source = 'https://galaxy.ansible.com/api/'; Text = 'Ansible-Collections' }
        @{ Step = 'wheels'; Code = 1; Source = 'https://pypi.org/simple/pip/'; Text = 'Python-Wheels' }
        @{ Step = 'wheels'; Code = 1; Source = 'https://files.pythonhosted.org/'; Text = 'Python-Wheels' }
    ) {
        param($Step, $Code, $Source, $Text)
        $run = Invoke-CveSection @(('load:{0}={1}' -f $Step, $Code), ('{0}:probe=1' -f $Source))
        $run.ExitCode | Should -Be 2
        $run.Text | Should -Match ('(?m)^offline-bundle: \[bundle\.load\] {0} \(exit {1}\): {2} nicht erreichbar' -f $Text, $Code, [regex]::Escape($Source))
        $run.Calls | Should -Contain ('{0}:probe' -f $Source)
        $run.Calls | Should -Not -Contain 'a:sbom'
    }

    It 'stays a fail when <Step> fails while its sources answer' -TestCases @(
        @{ Step = 'vendor'; Code = 100; Probes = 1 }
        @{ Step = 'vendor'; Code = 1; Probes = 1 }
        @{ Step = 'galaxy'; Code = 1; Probes = 1 }
        @{ Step = 'wheels'; Code = 1; Probes = 2 }
    ) {
        param($Step, $Code, $Probes)
        $run = Invoke-CveSection @('load:{0}={1}' -f $Step, $Code)
        $run.ExitCode | Should -Be 1
        $run.Text | Should -Match ('(?m)^offline-bundle: \[bundle\.load\] .* fehlgeschlagen \(exit {0}\)\.$' -f $Code)
        @($run.Calls -match ':probe$').Count | Should -Be $Probes
    }

    It 'ends with 2 and asks no source when docker cannot run <Call>' -TestCases @(
        @{ Call = 'load:vendor' }
        @{ Call = 'load:galaxy' }
        @{ Call = 'load:wheels' }
        @{ Call = 'a:sbom' }
    ) {
        param($Call)
        $run = Invoke-CveSection @($Call + '=125')
        $run.ExitCode | Should -Be 2
        $run.Text | Should -Match '\[bundle\.load\] .*docker konnte nicht starten'
        @($run.Calls -match ':probe$').Count | Should -Be 0
    }

    It 'stays a fail when trivy cannot write an SBOM' {
        $run = Invoke-CveSection @('a:sbom=1')
        $run.ExitCode | Should -Be 1
        $run.Text | Should -Match '\[bundle\.load\] SBOM fuer a fehlgeschlagen \(exit 1\)'
    }

    It 'ends with 2 when trivy has no result for <Call>, and still looks at the other image' -TestCases @(
        @{ Call = 'a:report'; Code = 1; Text = 'ohne Bericht fuer a \(exit 1\)' }
        @{ Call = 'b:report'; Code = 125; Text = 'ohne Bericht fuer b \(exit 125\)' }
        @{ Call = 'a:report'; Code = 10; Text = 'ohne Bericht fuer a \(exit 10\)' }
        @{ Call = 'a:scan'; Code = 1; Text = 'ohne Ergebnis fuer a \(exit 1\)' }
        @{ Call = 'b:scan'; Code = 125; Text = 'ohne Ergebnis fuer b \(exit 125\)' }
    ) {
        param($Call, $Code, $Text)
        $run = Invoke-CveSection @('{0}={1}' -f $Call, $Code)
        $run.ExitCode | Should -Be 2
        $run.Text | Should -Match ('\[bundle\.cve-scan\] trivy ' + $Text)
        $run.Text | Should -Not -Match 'reached-the-end|fixbare Critical/High-CVEs in'
        $run.Calls | Should -Contain $(if ($Call.StartsWith('a')) { 'b:scan' } else { 'a:scan' })
    }

    It 'ends with 1 on a finding in <Finding>, also while <Failure> could not be scanned' -TestCases @(
        @{ Finding = 'a'; Failure = 'b' }
        @{ Finding = 'b'; Failure = 'a' }
    ) {
        param($Finding, $Failure)
        $alone = Invoke-CveSection @('{0}:scan=10' -f $Finding)
        $alone.ExitCode | Should -Be 1
        $alone.Text | Should -Match ('fixbare Critical/High-CVEs in {0} ' -f $Finding)
        $alone.Text | Should -Not -Match 'bundle\.cve-scan'
        $both = Invoke-CveSection @(('{0}:scan=10' -f $Finding), ('{0}:report=1' -f $Failure))
        $both.ExitCode | Should -Be 1
        $both.Text | Should -Match ('fixbare Critical/High-CVEs in {0} ' -f $Finding)
        $both.Text | Should -Match ('ohne Bericht fuer {0} ' -f $Failure)
    }

    It 'asks every source a loading step uses' {
        # Derived: every docker run of a loading step ends in load_failed.
        $runs = [regex]::Matches($script:CveSection, '(?m)^\s*dkr run --rm(?:[^\n]*\\\n)+[^\n]*')
        $runs.Count | Should -BeGreaterThan 4
        foreach ($run in $runs) { $run.Value | Should -Match '\|\| (load_failed |cve_rc=\$\?)' }
        $lock = [System.IO.File]::ReadAllText((Join-Path $script:RepoRoot 'Docker/WebAPI/composer.lock')) | ConvertFrom-Json
        $hosts = @(@($lock.packages) + @($lock.'packages-dev') | ForEach-Object { ([uri]$_.dist.url).Host } | Sort-Object -Unique)
        $asked = @((Invoke-CveSection @('load:vendor=1')).Calls -match ':probe$' -replace '^https://([^/]+)/:probe$', '$1')
        $asked | Should -Be $hosts
    }
}

Describe 'the offline-bundle gate says why the environment is incomplete' {
    It 'shows the last line of the script behind exit 2, and keeps exit 1 a fail' {
        $script:BundleResult = $null
        $shExe = 'sh'
        $null = $shExe
        function Invoke-CheckShell { return $script:BundleResult }
        $script:BundleResult = @{ ExitCode = 2; Output = @('==> x', 'offline-bundle: [bundle.load] composer vendor (exit 100): https://api.github.com/ nicht erreichbar, kein Urteil ueber das Bundle.'); StartFailed = $false }
        $outcome = & $script:GateBodies['offline-bundle']
        $outcome.class | Should -Be 'infrastructure_error'
        $outcome.detail | Should -Be 'Bundle-Umgebung unvollstaendig: [bundle.load] composer vendor (exit 100): https://api.github.com/ nicht erreichbar, kein Urteil ueber das Bundle.'
        $script:BundleResult = @{ ExitCode = 2; Output = @('sh: gone'); StartFailed = $false }
        (& $script:GateBodies['offline-bundle']).detail | Should -Be 'Bundle-Umgebung unvollstaendig'
        $script:BundleResult = @{ ExitCode = 1; Output = @('offline-bundle: [bundle.load] Python-Wheels fehlgeschlagen (exit 1).'); StartFailed = $false }
        (& $script:GateBodies['offline-bundle']).class | Should -Be 'fail'
    }
}
