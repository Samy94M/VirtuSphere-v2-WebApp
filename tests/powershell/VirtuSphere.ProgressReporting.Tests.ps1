# Repository contract for visible progress in long-running checks. This test
# deliberately reads the agent instructions as well as both canonical runners:
# the convention must survive new sessions and future model changes, not only
# today's implementation.

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:AgentGuide = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'AGENTS.md') -Raw
    $script:ClaudeGuide = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'CLAUDE.md') -Raw
    $script:QaGuide = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'docs') 'QA.md') -Raw
    $script:CheckRunner = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'check.ps1') -Raw
    $script:CheckRuntime = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib/check') 'runtime.ps1') -Raw
    $script:FastGates = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib/check') 'gates-fast.ps1') -Raw
    $script:CreateAsyncContract = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'Docker') 'qa-ansible') 'create-async-contract.py') -Raw
    $script:PowercycleInfoTasks = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'Ansible') 'powercycle_vm_info.yml') -Raw
    $script:ExportInfoTasks = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'Ansible') 'export_vm_info.yml') -Raw
    $script:GuardRunner = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'test-guards.ps1') -Raw
    $script:DocHygiene = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'check-doc-hygiene.sh') -Raw
    $script:DocFragments = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'check-doc-fragments.sh') -Raw
    $script:ChangelogMerge = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'merge-changelog-fragments.sh') -Raw
    $script:PowerShellRunner = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'run-pester.ps1') -Raw
    $script:VisualRunner = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'tests') 'e2e/visual') 'harness.js') -Raw
    $script:CollectionLock = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'Docker/qa-ansible') 'verify-collection-lock.py') -Raw
    $script:CollectionLockContract = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'Docker/qa-ansible') 'collection-lock-contract.py') -Raw
    $script:NetworkPreflight = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'Docker') 'WebAPI/lib') 'deploy_worker_network_preflight.php') -Raw
    $script:MecmCommon = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm') 'VirtuSphere-Common.ps1') -Raw
    $script:ClientPreflight = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm') 'VirtuSphere-ClientPreflight.ps1') -Raw
    $script:LegacyRetirement = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm') 'VirtuSphere-LegacyRetirement.ps1') -Raw
    $script:SiteSurvey = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm') 'VirtuSphere-SiteSurvey.ps1') -Raw
    $script:ClientBundles = Get-Content -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'mecm') 'VirtuSphere-ClientBundles.ps1') -Raw
    $script:PackageWrapper = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'Powershell-MECM') 'Package_Vorlage/install.ps1') -Raw
    $script:RestoreDrill = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'restore_test.sh') -Raw
    $script:BackupRunner = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'backup.sh') -Raw
    $script:NetworkPins = Get-Content -LiteralPath (Join-Path (Join-Path $script:RepoRoot 'scripts') 'check-compose-network-pins.sh') -Raw
}


Describe 'Visible progress reporting contract' {
    It 'reports each client preflight phase and each content manifest read' {
        $script:ClientPreflight | Should -Match '\[0/\$total\] RUN client-preflight'
        $script:ClientPreflight | Should -Match '\$total = 8\b'
        foreach ($index in 1..8) {
            $script:ClientPreflight | Should -Match ("\[$index/\`$total\] RUN ")
            $script:ClientPreflight | Should -Match ("\[$index/\`$total\] DONE ")
        }
        $script:ClientPreflight | Should -Match '\[\$specIndex/\$specCount\] RUN content-manifest'
        $script:ClientPreflight | Should -Match '\[\$specIndex/\$specCount\] DONE content-manifest'
        $script:ClientPreflight | Should -Match '\[0/4\] RUN shared-references'
        foreach ($unit in @('1/4\] (RUN|DONE) application-groups', '2/4\] (RUN|DONE) task-sequence-references', '3/4\] (RUN|DONE) dependence-relations', '4/4\] (RUN|DONE) ci-relations')) {
            ([regex]::Matches($script:ClientPreflight, ('\[' + $unit))).Count | Should -Be 2 -Because $unit
        }
        $script:ClientPreflight | Should -Match '\[0/\$\(\$policyCollections.Count\)\] RUN deployment-collections'
        $script:ClientPreflight | Should -Match '\[\$collectionIndex/\$\(\$policyCollections.Count\)\] RUN deployment-collection \$id'
        $script:ClientPreflight | Should -Match '\[\$collectionIndex/\$\(\$policyCollections.Count\)\] DONE deployment-collection \$id'
        $script:ClientPreflight | Should -Match '\[0/\$\(\$points.Count\)\] RUN distribution-points'
        $script:ClientPreflight | Should -Match '\[\$pointIndex/\$\(\$points.Count\)\] RUN distribution-point'
        $script:ClientPreflight | Should -Match '\[\$pointIndex/\$\(\$points.Count\)\] DONE distribution-point'
    }

    It 'reports each client bundle folder build with a total derived from the specs' {
        $script:ClientBundles | Should -Match "'\[0/\{0\}\] RUN client-bundle-content' -f \`$specs.Count"
        foreach ($result in @('RUN', 'DONE', 'FAIL')) {
            $script:ClientBundles | Should -Match ("'\[\{0\}/\{1\}\] $result client-bundle \{2\}' -f \`$ordinal, \`$specs.Count")
        }
        $script:ClientBundles | Should -Not -Match '\[\{0\}/4\]|\[0/4\]'
    }

    It 'reports each legacy retirement read and each guarded write' {
        $script:LegacyRetirement | Should -Match '\[0/\$total\] RUN legacy-retirement-inventory'
        $script:LegacyRetirement | Should -Match '\[\$position/\$total\] RUN legacy-application'
        $script:LegacyRetirement | Should -Match '\[\$position/\$total\] DONE legacy-application'
        foreach ($unit in @('similar-names', 'application-groups', 'core-chain')) {
            $script:LegacyRetirement | Should -Match ("\[\`$position/\`$total\] RUN $unit")
            $script:LegacyRetirement | Should -Match ("\[\`$position/\`$total\] DONE $unit")
        }
        $script:LegacyRetirement | Should -Match '\[0/\$total\] RUN legacy-retirement \$Stage'
        $script:LegacyRetirement | Should -Match '\[\$index/\$total\] RUN \$label'
        $script:LegacyRetirement | Should -Match '\[\$index/\$total\] pass \$label'
        $script:LegacyRetirement | Should -Match '\[\$index/\$total\] fail \$label'
        $script:LegacyRetirement | Should -Match '\[\{0\}/\{1\}\] skip \{2\}'
    }

    It 'reports the site survey start and each section before and after it runs' {
        $script:SiteSurvey | Should -Match "Format-VsSurveyProgress -Position 0 -Total \`$total -Phase 'RUN' -Unit 'site-survey'"
        $script:SiteSurvey | Should -Match "Format-VsSurveyProgress -Position \`$Position -Total \`$Total -Phase 'RUN' -Unit \`$Name"
        $script:SiteSurvey | Should -Match "Format-VsSurveyProgress -Position \`$Position -Total \`$Total -Phase \`$status -Unit \`$Name"
    }

    It 'reports each package step around the existing hash and child decision' {
        $script:PackageWrapper | Should -Match '\[0/\$knownStepTotal\]'
        $script:PackageWrapper | Should -Match '\[\$stepIndex/\$knownStepTotal\] RUN \$scriptName'
        $script:PackageWrapper | Should -Match '\[\$Index/\$displayTotal\] \$Outcome \$ScriptName'
        $script:PackageWrapper | Should -Match "'SKIP'|Outcome SKIP"
    }

    It 'streams the powercycle production-flow cases with bounded progress' {
        $source = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Docker/qa-ansible/powercycle-sequence-contract.py') -Raw
        # QL2: the counted loop moved into the shared case runner; the script
        # hands it every case and prints no progress line of its own.
        $source | Should -Match 'from contract_cases import run_cases'
        $source | Should -Match 'raise SystemExit\(run_cases\(\[\(case\[0\], functools\.partial\(run_case, \*case\)\) for case in CASES\]\)\)'
        $source | Should -Not -Match "print\(f'\["
        $script:FastGates | Should -Match "Live = \`$true; ResultWord = 'pass'\s+Arguments = \`$container \+ @\('python', '/repo/Docker/qa-ansible/powercycle-sequence-contract\.py'\)"
    }

    It 'runs the Ansible contract cases on a bounded pool with one RUN and one result line per case (QL2)' {
        $runner = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Docker/qa-ansible/contract_cases.py') -Raw
        $runner | Should -Match "WORKERS_ENV = 'VIRTUSPHERE_QA_CONTRACT_WORKERS'"
        $runner | Should -Match 'DEFAULT_WORKERS = 4\b'
        $runner | Should -Match 'MAX_WORKERS = 8\b'
        $runner | Should -Match 'ThreadPoolExecutor\(max_workers=count\)'
        $runner | Should -Match 'if count == 1:'
        $runner | Should -Match "emit\(f'contract cases: \{total\}, workers: \{count\}'\)"
        # One whole line per print, under one lock.
        $runner | Should -Match 'def emit\(text: str\) -> None:\s+with lock:\s+print\(text, flush=True\)'
        $unit = $runner.Substring($runner.IndexOf('def unit('))
        $unit = $unit.Substring(0, $unit.IndexOf("emit(f'contract cases"))
        $run = $unit.IndexOf("emit(f'[{position}/{total}] RUN {label}')")
        $body = $unit.IndexOf('body()')
        $pass = $unit.IndexOf("emit(f'[{position}/{total}] {passed} {label}')")
        $run | Should -BeGreaterOrEqual 0
        $body | Should -BeGreaterThan $run
        $pass | Should -BeGreaterThan $body
        $unit | Should -Match "emit\(f'\[\{position\}/\{total\}\] \{failed\} \{label\}: \{exc\}'\)"
        $unit | Should -Match "emit\(f'\[\{position\}/\{total\}\] \{failed\} \{label\}\\n' \+ traceback\.format_exc\(\)"
        # After the first failure no further case starts, as in the serial loop.
        $unit | Should -Match 'if stop\.is_set\(\):\s+return\s+emit'
        $unit | Should -Match 'stop\.set\(\)'
        foreach ($name in @('VIRTUSPHERE_QA_CONTRACT_WORKERS')) {
            ([regex]::Matches($script:FastGates, ("'-e', '" + $name + "'"))).Count | Should -Be 2 -Because 'both contract gates pass the worker count through'
        }
        # The output-buffering probe measures arrival times and stays serial.
        $probe = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Docker/qa-ansible/output-buffering-probe.py') -Raw
        $probe | Should -Not -Match 'contract_cases|ThreadPoolExecutor'
    }

    It 'checks every green contract step for complete interleaved progress and records the time per step (QL2)' {
        $script:FastGates | Should -Match 'function Get-ContractCaseProgress'
        $script:FastGates | Should -Match 'function Invoke-ContractSteps'
        $script:FastGates | Should -Match '\$progress = Get-ContractCaseProgress -Output \$r\.Output -ResultWord \$step\.ResultWord'
        $script:FastGates | Should -Match "Fortschrittszeilen verletzen A22"
        $script:FastGates | Should -Match "'== \{0\}: exit \{1\}, \{2\}s ==' -f \`$step\.Label"
        $script:QaGuide | Should -Match 'Interleaved progress \(QL2\)'
        $script:QaGuide | Should -Match 'exactly once with `RUN` and exactly once with its result'
    }

    It 'reports each per-VM touch and info boundary before the ESXi read' {
        $script:PowercycleInfoTasks | Should -Match '\[\{\{ powercycle_info_index \+ 1 \}\}/\{\{ powercycle_targets \| length \}\}\] RUN Powercycle info'
        $script:PowercycleInfoTasks | Should -Match '\[\{\{ powercycle_info_index \+ 1 \}\}/\{\{ powercycle_targets \| length \}\}\] (pass|fail) Powercycle info'
        $script:ExportInfoTasks | Should -Match '\[\{\{ export_info_index \+ 1 \}\}/\{\{ vm_configurations \| length \}\}\] RUN Export info'
        $script:ExportInfoTasks | Should -Match '\[\{\{ export_info_index \+ 1 \}\}/\{\{ vm_configurations \| length \}\}\] (pass|fail) Export info'

        foreach ($source in @($script:PowercycleInfoTasks, $script:ExportInfoTasks)) {
            $touchPosition = $source.IndexOf('./report_vm_touch.py')
            # K4a: the ESXi read is the shared, repeated include.
            $infoPosition = $source.IndexOf('include_tasks: ./esxi_vm_read_tasks.yml')
            $touchPosition | Should -BeGreaterOrEqual 0
            $infoPosition | Should -BeGreaterThan $touchPosition
        }
    }

    It 'reports every start and autostart VM before and after its ESXi call (K4a)' {
        $ansible = Join-Path $script:RepoRoot 'Ansible'
        $identity = Get-Content -LiteralPath (Join-Path $ansible 'vm_identity_read_tasks.yml') -Raw
        $start = Get-Content -LiteralPath (Join-Path $ansible 'start_vm_power_tasks.yml') -Raw
        $autostart = Get-Content -LiteralPath (Join-Path $ansible 'autostart_write_tasks.yml') -Raw
        $identity | Should -Match '\[\{\{ vs_identity_index \+ 1 \}\}/\{\{ vs_identity_total \}\}\] RUN \{\{ vs_identity_step \}\} info'
        $identity | Should -Match "'fail' if vs_vm_read\['failed'\]"
        $start | Should -Match '\[\{\{ start_index \+ 1 \}\}/\{\{ start_identity_results\.results \| length \}\}\] RUN Start'
        $start | Should -Match "'fail' if start_power_result\['failed'\]"
        $autostart | Should -Match '\{\{ autostart_position \}\} RUN \{\{ autostart_unit \}\}'
        $autostart | Should -Match "'fail' if autostart_write_result\['failed'\]"
        $identity.IndexOf('] RUN ') | Should -BeLessThan $identity.IndexOf('include_tasks: ./esxi_vm_read_tasks.yml')
        foreach ($pair in @(@($start, '] RUN Start'), @($autostart, ' RUN {{ autostart_unit }}'))) {
            $call = $pair[0].IndexOf('community.vmware.')
            $run = $pair[0].IndexOf($pair[1])
            $run | Should -BeGreaterOrEqual 0
            $call | Should -BeGreaterThan $run
        }
    }

    It 'streams the export, start and autostart retry cases with bounded progress' {
        $source = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Docker/qa-ansible/esxi-step-retry-contract.py') -Raw
        $source | Should -Match 'from contract_cases import run_cases'
        $source | Should -Match 'raise SystemExit\(run_cases\(\[\(case\[0\], functools\.partial\(run_case, \*case\)\) for case in CASES\]\)\)'
        $source | Should -Not -Match "print\(f'\["
        $script:FastGates | Should -Match "Live = \`$true; ResultWord = 'pass'\s+Arguments = \`$container \+ @\('python', '/repo/Docker/qa-ansible/esxi-step-retry-contract\.py'\)"
    }

    It 'binds future agents and multi-unit runners to the n/total convention' {
        $script:AgentGuide | Should -Match 'Progress reporting is a repository contract'
        $script:AgentGuide | Should -Match '\[n/total\] RUN'
        $script:AgentGuide | Should -Match 'buffered'
        $script:AgentGuide | Should -Match '\[0/total\]'
        $script:AgentGuide | Should -Match 'elapsed-time-only'
        $script:ClaudeGuide | Should -Match 'actual latest `\[n/total\]`'
        $script:QaGuide | Should -Match 'latest real `\[n/total\]`'
        $script:QaGuide | Should -Match '`\[0/total\]`'
    }

    It 'reports every selected check gate before and after execution' {
        $script:CheckRunner | Should -Match '\$gateTotal\s*=\s*\$selected\.Count'
        $script:CheckRunner | Should -Match "'\[\{0\}/\{1\}\] RUN\s+\{2\}'"
        $script:CheckRunner | Should -Match "'\[\{0\}/\{1\}\] \{2\} \{3\}"
    }

    It 'counts the advisory selection with the same per-gate lines (QL3 A5)' {
        # The selection filter must run before the total is taken, and an
        # advisory run must print RUN and result lines for exactly its gates.
        # -NoNetwork keeps the run offline: every advisory gate is a network gate.
        $filterAt = $script:CheckRunner.IndexOf('$selected = @($selected | Where-Object { $_.Advisory })')
        $totalAt = $script:CheckRunner.IndexOf('$gateTotal = $selected.Count')
        $filterAt | Should -BeGreaterThan -1
        $filterAt | Should -BeLessThan $totalAt

        $engine = (Get-Process -Id $PID).Path
        $runner = Join-Path (Join-Path $script:RepoRoot 'scripts') 'check.ps1'
        $output = @(& $engine -NoProfile -ExecutionPolicy Bypass -File $runner -Lane Release -Advisory -NoNetwork 2>&1 | ForEach-Object { "$_" })
        $LASTEXITCODE | Should -Be 0
        $runLines = @($output | Where-Object { $_ -match '^\[\d+/\d+\] RUN ' })
        $resultLines = @($output | Where-Object { $_ -match '^\[\d+/\d+\] not_applicable ' })
        $runLines.Count | Should -BeGreaterThan 0
        $resultLines.Count | Should -Be $runLines.Count
        $total = $runLines.Count
        for ($i = 1; $i -le $total; $i++) {
            $runLines[$i - 1] | Should -Match ('^\[{0}/{1}\] RUN ' -f $i, $total)
            $resultLines[$i - 1] | Should -Match ('^\[{0}/{1}\] not_applicable ' -f $i, $total)
        }
    }

    It 'streams the long PowerShell child while preserving its captured artifact' {
        $script:CheckRuntime | Should -Match 'param\(\[string\]\$Exe, \[string\[\]\]\$Arguments = @\(\), \[switch\]\$Live, \[switch\]\$Utf8\)'
        # -Utf8 reads until the process ends, so it may never swallow live progress.
        $script:CheckRuntime | Should -Match 'if \(\$Live -and \$Utf8\) \{ throw '
        $script:CheckRuntime | Should -Match 'if \(\$Live\) \{ Write-Host \$line \}'
        $script:FastGates | Should -Match "run-pester\.ps1'\)\) -Live"
    }

    It 'reports the selected analyzer, Pester suite and historical register units before and after execution' {
        $script:PowerShellRunner | Should -Match '\$unitTotal\s*=\s*0'
        $script:PowerShellRunner | Should -Match 'if \(-not \$SkipAnalyzer\) \{ \$unitTotal \+= 2 \}'
        $script:PowerShellRunner | Should -Match 'if \(-not \$SkipTests\) \{\s+\$unitTotal\+\+'
        $script:PowerShellRunner | Should -Match 'if \(\$registerPresent\) \{ \$unitTotal\+\+ \}'
        $script:PowerShellRunner | Should -Match "'\[\{0\}/\{1\}\] RUN\s+\{2\}'"
        ([regex]::Matches($script:PowerShellRunner, "Write-Host \('\[\{0\}/\{1\}\] RUN\s+\{2\}'")).Count | Should -Be 4
        $script:PowerShellRunner | Should -Match '\$unitName\s*=\s*''PSScriptAnalyzer \(Powershell-MECM\)'''
        $script:PowerShellRunner | Should -Match '\$unitName\s*=\s*''PSScriptAnalyzer \(scripts, tests\\powershell\)'''
        $script:PowerShellRunner | Should -Match '\$unitName\s*=\s*''Pester \(tests\\powershell\)'''
        $script:PowerShellRunner | Should -Match '\$unitName\s*=\s*''Haertungsregister 2026-08 \(nicht Teil des Gates\)'''
        $script:PowerShellRunner | Should -Match "'\[\{0\}/\{1\}\] pass \{2\}:"
        $script:PowerShellRunner | Should -Match "'\[\{0\}/\{1\}\] fail \{2\}:"
        $script:PowerShellRunner | Should -Match "'\[\{0\}/\{1\}\] open \{2\}:"
        $script:PowerShellRunner | Should -Match "'\[\{0\}/\{1\}\] infrastructure_error \{2\}:"
    }

    It 'classifies the blocking Pester run from its run object with the canonical result lines' {
        $script:PowerShellRunner | Should -Match '\[\{0\}/\{1\}\] infrastructure_error \{2\}: Invoke-Pester lieferte kein Ergebnisobjekt'
        $script:PowerShellRunner | Should -Match '\[\{0\}/\{1\}\] infrastructure_error \{2\}: 0 Tests entdeckt'
        $script:PowerShellRunner | Should -Match '\[\{0\}/\{1\}\] pass \{2\}: \{3\} Test\(s\) gruen'
        $script:PowerShellRunner | Should -Match '\[\{0\}/\{1\}\] fail \{2\}: \{3\} Test\(s\) rot, \{4\} Container gescheitert, \{5\} Setup/Teardown-Bloecke gescheitert'
        $script:PowerShellRunner | Should -Match 'Container gescheitert: \{0\}: \{1\}'
        $script:PowerShellRunner | Should -Match 'Coverage-Ergebnis fehlt'
    }

    It 'announces the duration-based split as an indented note before the part counters (QL3 A1)' {
        # Die Teilungszeile ist kein Zaehler: eingerueckt, vor dem ersten
        # '[k/K] RUN  Pester-Teil', und die Teil-Zeilen behalten ihre Form.
        $script:PowerShellRunner | Should -Match "Write-Host \('    Teilung nach gemessener Laufzeit: \{0\} von \{1\} Dateien gemessen, erwartet \{2\}'"
        $script:PowerShellRunner | Should -Match "Write-Host \('    Teilung nach Dateigroesse: keine Laufzeiten dieses Checkouts \(\{0\}\)'"
        $script:PowerShellRunner.IndexOf('Teilung nach gemessener Laufzeit') | Should -BeLessThan $script:PowerShellRunner.IndexOf("RUN  Pester-Teil {0}/{1} ({2} Dateien)")
        $script:PowerShellRunner | Should -Match "'\[\{0\}/\{1\}\] \{2\} Pester-Teil \{0\}/\{1\}: \{3\} Test\(s\), \{4\} rot \(\{5\}s\)'"
    }

    It 'shows named historical results and distinguishes discovery failure from an empty register without blocking the gate' {
        $script:PowerShellRunner | Should -Match '\$regConfig\.Output\.Verbosity\s*=\s*''Detailed'''
        $script:PowerShellRunner | Should -Match '\$registerFailedContainers\s*=\s*@\(\$reg\.FailedContainers'
        $script:PowerShellRunner | Should -Match '\$reg\.FailedContainersCount -gt 0 -or \$reg\.FailedBlocksCount -gt 0'
        $script:PowerShellRunner | Should -Match 'Discovery/Containerfehler:'
        $script:PowerShellRunner | Should -Match '\$reg\.TotalCount\s*-eq\s*0'
        $script:PowerShellRunner | Should -Match '0 Tests entdeckt \(nicht blockierend\)'
        $registerSection = $script:PowerShellRunner.Substring($script:PowerShellRunner.IndexOf('# --- Haertungsregister'))
        $registerSection | Should -Not -Match '\$failed\s*=\s*\$true'
    }

    It 'reports every host cleanup case before and after it and streams the gate live' {
        $probe = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tests/host-cleanup/host-cleanup-probe.sh') -Raw
        $probe | Should -Match '\[0/\$TOTAL\] START'
        $probe | Should -Match 'echo "\[\$DONE/\$TOTAL\] RUN '
        $probe | Should -Match 'echo "\[\$DONE/\$TOTAL\] PASS '
        $probe | Should -Match 'echo "\[\$DONE/\$TOTAL\] FAIL '
        $script:FastGates | Should -Match "host-cleanup-probe\.sh', '/repo/Ansible/host-cleanup'\) -Live"
    }

    It 'reports and streams every create async production sample' {
        # QL2: the counted loop is the shared case runner; the create samples
        # keep their PASS/FAIL words and the error on the FAIL line.
        $script:CreateAsyncContract | Should -Match 'from contract_cases import run_cases'
        $script:CreateAsyncContract | Should -Match 'return run_cases\(\[\(label, functools\.partial\(run_sample, repo, label, case\)\) for label, case in cases\],\s+passed="PASS", failed="FAIL", error_on_fail_line=True\)'
        $script:CreateAsyncContract | Should -Not -Match 'print\(f"\['
        $script:FastGates | Should -Match "Live = \`$true; ResultWord = 'PASS'\s+Arguments = \`$container \+ @\('python3', '/repo/Docker/qa-ansible/create-async-contract\.py', '/repo'\)"
    }

    It 'keeps launch and status read-failure samples inside the counted create loop' {
        foreach ($label in @('prepare-bound-powered-on', 'launch-powered-on', 'launch-power-unknown', 'launch-suspended', 'launch-powered-off', 'status-power-read-failure', 'status-identity-read-failure')) {
            $script:CreateAsyncContract | Should -Match ([regex]::Escape($label))
        }
        # Every sample of the list goes through the counted runner, and the
        # runner dispatches launch and read-failure samples to their cases.
        $main = $script:CreateAsyncContract.Substring($script:CreateAsyncContract.IndexOf('def main('))
        $main.IndexOf('cases += [("launch-powered-on"') | Should -BeLessThan $main.IndexOf('return run_cases(')
        $sample = $script:CreateAsyncContract.Substring($script:CreateAsyncContract.IndexOf('def run_sample('))
        $sample | Should -Match 'run_launch_case\(repo, label, case\[1\]\)'
        $sample | Should -Match 'read_failure=case\[1\]'
    }

    It 'reports every selected guard case before and after execution' {
        $script:GuardRunner | Should -Match '\$caseTotal\s*=\s*\$selected\.Count'
        $script:GuardRunner | Should -Match "'\[\{0\}/\{1\}\] RUN\s+\{2\}'"
        $script:GuardRunner | Should -Match "'\[\{0\}/\{1\}\] proven\s+\{2\}'"
    }

    It 'reports each document boundary while preserving quiet hook operation' {
        $script:DocHygiene | Should -Match 'for file in AGENTS\.md GROK\.md CLAUDE\.md README\.md'
        $script:DocHygiene | Should -Match '\[\$file_index/4\] RUN doc-hygiene \$file'
        $script:DocHygiene | Should -Match '\[\$file_index/4\] \$result doc-hygiene \$file'
        $script:DocHygiene | Should -Match '\[\$file_index/4\] fail doc-hygiene \$file'
        $script:DocHygiene | Should -Match '\[ "\$quiet" -eq 1 \] \|\| echo'
        $script:DocHygiene | Should -Match 'if \[ "\$quiet" -eq 0 \]; then'
    }

    # B1: the fragment guard reports its four units like doc-hygiene; the
    # release-commit merge announces [0/N] and reports each fragment.
    It 'reports each fragment-guard unit and each merged changelog fragment' {
        $script:DocFragments | Should -Match 'unit_total=4'
        $script:DocFragments | Should -Match '\[\$unit_index/\$unit_total\] RUN doc-fragments \$1'
        $script:DocFragments | Should -Match '\[\$unit_index/\$unit_total\] \$result doc-fragments \$1'
        foreach ($unit in @('changelog-head', 'changelog-since-release', 'register-archive', 'fragments')) {
            $script:DocFragments | Should -Match ('unit_start ' + $unit)
            $script:DocFragments | Should -Match ('unit_end ' + $unit)
        }
        $script:DocFragments | Should -Match '\[ "\$quiet" -eq 1 \] \|\| echo'
        $script:ChangelogMerge | Should -Match 'echo "\[0/\$total\] merge-changelog'
        $script:ChangelogMerge | Should -Match 'echo "\[\$index/\$total\] RUN merge-changelog \$name"'
        $script:ChangelogMerge | Should -Match 'echo "\[\$index/\$total\] pass merge-changelog \$name"'
        $script:ChangelogMerge | Should -Match 'echo "\[\$index/\$total\] fail merge-changelog \$name"'
    }

    It 'counts the complete unmutated module fixture as an observable guard case' {
        $script:GuardRunner | Should -Match "Name = 'runner.ansible-module-contract.control'"
        $script:GuardRunner | Should -Match 'New-Fixture \$moduleContractFixtureFiles'
        $script:GuardRunner | Should -Match 'Docker/qa-ansible/verify-collection-lock.py'
        $script:GuardRunner | Should -Match 'Docker/qa-ansible/collection-lock-contract.py'
    }

    It 'reports every visual theme before and after, and every capture inside it' {
        # Die Fortschrittseinheit ist seit Etappe 17 das Theme, nicht der
        # einzelne Playwright-Lauf: wie viele Aufnahmen ein Theme braucht, haengt
        # am Ergebnis (zwei Versuche immer, ein dritter nur fuer noch offene
        # Bilder), und ein Gesamtwert, der nie erreicht wird, liest sich wie ein
        # abgebrochener Lauf. Jede Aufnahme meldet sich weiterhin, als Unterzeile
        # unter ihrem Theme.
        $script:VisualRunner | Should -Match 'const total = contract\.themes\.length'
        $script:VisualRunner | Should -Match '`\[\$\{position\}/\$\{total\}\] RUN visual-'
        $script:VisualRunner | Should -Match '`\[\$\{position\}/\$\{total\}\] \$\{state\} visual-'
        $script:VisualRunner | Should -Match "const state = themes\[theme\]\.unmatched\.length === 0 \? 'pass' : 'fail'"
        $script:VisualRunner | Should -Match '`  capture \$\{label\}'
    }

    It 'reports every effective VM around the worker network preflight' {
        $script:NetworkPreflight | Should -Match '\$progressRows\s*=\s*\$preflight\[''vms''\]'
        $script:NetworkPreflight | Should -Match 'foreach\s*\(\$missingVmIds\s+as\s+\$missingVmId\)'
        $script:NetworkPreflight | Should -Match '\$total\s*=\s*count\(\$progressRows\)'
        $script:NetworkPreflight | Should -Match '\$position.+\$total.+RUN network/WDS preflight'
        $script:NetworkPreflight | Should -Match '\$position.+\$total.+OK network/WDS preflight'
        $script:NetworkPreflight | Should -Match '\$position.+\$total.+FAIL network/WDS preflight'
    }

    It 'reports every dependency-osv source and GitHub request before and after it and streams the gate live' {
        $library = Get-Content -Raw -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib') 'dependency-osv.ps1')
        $releaseGates = Get-Content -Raw -LiteralPath (Join-Path (Join-Path (Join-Path $script:RepoRoot 'scripts') 'lib/check') 'gates-release.ps1')
        $library | Should -Match '\$total = \$units\.Count'
        $library | Should -Match "'\[\{0\}/\{1\}\] RUN \{2\}' -f \`$position, \`$total, \`$unit\.Name"
        $library | Should -Match "'\[\{0\}/\{1\}\] \{2\} \{3\}' -f \`$position, \`$total, \`$state, \`$unit\.Name"
        $releaseGates | Should -Match "check-dependency-osv\.ps1'\)"
        $releaseGates | Should -Match 'Invoke-Tool \$hostExe \$arguments -Live'
    }

    It 'reports every pinned Ansible collection before and after lock verification' {
        $script:CollectionLock | Should -Match '\[\{position\}/\{total\}\] RUN collection-lock-'
        $script:CollectionLock | Should -Match '\[\{position\}/\{total\}\] PASS collection-lock-'
        $script:CollectionLock | Should -Match '\[\{position\}/\{total\}\] FAIL collection-lock-'
        $script:CollectionLockContract | Should -Match '\[\{position\}/\{total\}\] RUN collection-lock-contract-'
        $script:CollectionLockContract | Should -Match '\[\{position\}/\{total\}\] PASS collection-lock-contract-'
        $script:CollectionLockContract | Should -Match '\[\{position\}/\{total\}\] FAIL collection-lock-contract-'
    }

    It 'keeps the portal closure probes inside the counted guard harness' {
        $script:GuardRunner | Should -Match "Name = 'portal-require-closure.probes'"
        $script:GuardRunner | Should -Match '--fail-on-empty-test-suite'
        $script:GuardRunner | Should -Match 'Zero entrypoints are a contract error'
        $integration = Get-Content -Raw (Join-Path $script:RepoRoot 'scripts/lib/check/gates-integration.ps1')
        $integration | Should -Match "test-guards\.ps1'\), '-Parallel', '4'\)"
        $integration | Should -Match 'Invoke-Tool \$hostExe \$guardArguments -Live'
        # R1 (C2): mit dem JUnit-Bericht von phpunit-unit liest der Fall die
        # Proben dort, ohne Bericht faehrt er sie selbst.
        $integration | Should -Match "Join-Path \`$artifactDir 'phpunit-unit\.xml'"
        $script:GuardRunner | Should -Match 'function Test-ClosureProbesInJUnit'
    }

    # C2: der Harness in N Shard-Prozessen ist ein eigener Ausfuehrungsweg. Er
    # meldet jeden Shard davor und danach und reicht die Zaehler der Kinder
    # verschachtelt mit Praefix weiter, die Ergebniszeilen mit Gesamtzaehler.
    It 'reports every guard shard before and after it and passes the nested case counters on' {
        $script:GuardRunner | Should -Match "'\[\{0\}/\{1\}\] RUN  Shard \{0\}/\{1\} \(\{2\} Fall/Faelle\)'"
        $script:GuardRunner | Should -Match "'\[\{0\}/\{1\}\] \{2\} Shard \{0\}/\{1\} \(\{3\}\) - \{4\}, Exit \{5\}'"
        $script:GuardRunner | Should -Match "'\[Shard \{0\}/\{1\}\] \{2\}\{3\}'"
        $script:GuardRunner | Should -Match "' \| gesamt \{0\}/\{1\}'"
    }

    # C2: die Pester-Suite in K Kindprozessen; jeder Teil wird davor und danach
    # gemeldet, die Zeilen der Kinder laufen mit Praefix live weiter.
    It 'reports every Pester part before and after it and streams its lines' {
        $script:PowerShellRunner | Should -Match "'\[\{0\}/\{1\}\] RUN  Pester-Teil \{0\}/\{1\} \(\{2\} Dateien\)'"
        $script:PowerShellRunner | Should -Match "'\[\{0\}/\{1\}\] \{2\} Pester-Teil \{0\}/\{1\}: \{3\} Test\(s\), \{4\} rot \(\{5\}s\)'"
        $script:PowerShellRunner | Should -Match "'\[\{0\}/\{1\}\] infrastructure_error Pester-Teil \{0\}/\{1\}: kein Ergebnis"
        $script:PowerShellRunner | Should -Match "'\[Teil \{0\}/\{1\}\] \{2\}'"
        $streams = Get-Content -Raw (Join-Path $script:RepoRoot 'scripts/lib/check/child-streams.ps1')
        $streams | Should -Match 'function Read-StreamedChildLines'
    }

    It 'reports every restore and backup phase before and after execution' {
        $script:RestoreDrill | Should -Match 'PROGRESS_TOTAL=11'
        $script:RestoreDrill | Should -Match 'echo "\[\$progress_position/\$PROGRESS_TOTAL\] RUN \$progress_unit"'
        ([regex]::Matches($script:RestoreDrill, 'progress_run (1[01]|[1-9]) ')).Count | Should -Be 11
        $script:RestoreDrill | Should -Match 'progress_result (pass|fail|infrastructure_error)'
        $script:RestoreDrill | Should -Match 'progress_run 10 cleanup'
        $script:RestoreDrill | Should -Match 'progress_run 11 drill-record'
        $script:BackupRunner | Should -Match 'BACKUP_PROGRESS_TOTAL=6'
        $script:BackupRunner | Should -Match 'echo "\[\$backup_progress_position/\$BACKUP_PROGRESS_TOTAL\] RUN \$backup_progress_unit"'
        ([regex]::Matches($script:BackupRunner, 'backup_progress_run [1-6] ')).Count | Should -Be 6
        $script:BackupRunner | Should -Match 'backup_progress_result (pass|fail)'
    }

    It 'reports every network of the pin check before and after it, with a total derived from the config (C-07)' {
        $script:NetworkPins | Should -Match 'total=\$\(printf .%s\\n. "\$result" \| grep -c \.'
        $script:NetworkPins | Should -Match 'echo "\[0/\$total\]'
        $script:NetworkPins | Should -Match 'echo "\[\$position/\$total\] RUN \$net"'
        $script:NetworkPins | Should -Match 'echo "\[\$position/\$total\] gepinnt=\$flag \$net"'
    }

    It 'reports every automatically requested and revalidated MECM cleanup unit without polluting its result stream' {
        $script:MecmCommon | Should -Match '\$total\s*=\s*@\(\$CurrentPlan\.Items\)\.Count'
        $script:MecmCommon | Should -Match '\[\{0\}/\{1\}\] RUN cleanup'
        $script:MecmCommon | Should -Match '\[\{0\}/\{1\}\] pass cleanup'
        $script:MecmCommon | Should -Match '\[\{0\}/\{1\}\] fail cleanup'
        $script:MecmCommon | Should -Not -Match 'Write-Output\s+\("\[\{0\}/\{1\}\].*cleanup'
    }
}
