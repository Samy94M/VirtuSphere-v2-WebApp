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
