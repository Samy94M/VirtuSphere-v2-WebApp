<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

final class CiArtifactContractTest extends TestCase
{
    private string $workflow;

    protected function setUp(): void
    {
        $this->workflow = str_replace("\r\n", "\n", (string) file_get_contents(dirname(__DIR__, 4) . '/.github/workflows/ci.yml'));
    }

    public function testEveryCanonicalJsonProducerMatchesItsRequiredUpload(): void
    {
        foreach (['fast', 'integration', 'ps51'] as $lane) {
            self::assertStringContainsString('-Json qa-artifacts/qa-' . $lane . '.json', $this->workflow, $lane);
            self::assertMatchesRegularExpression(
                '/path:\s*qa-artifacts\/qa-' . preg_quote($lane, '/') . '\.json\s+retention-days:\s*14\s+if-no-files-found:\s*error/',
                $this->workflow,
                $lane
            );
        }
    }

    public function testFailureEvidenceUsesTheActualScopedOutputFolders(): void
    {
        self::assertStringContainsString("hashFiles('tests/e2e/playwright-report-chromium/**')", $this->workflow);
        self::assertStringContainsString('path: tests/e2e/playwright-report-chromium', $this->workflow);
        self::assertStringContainsString("hashFiles('qa-artifacts/visual-baselines-*/**')", $this->workflow);
        self::assertStringContainsString('path: qa-artifacts/visual-baselines-*', $this->workflow);
    }

    public function testArtifactUploadsNeverSweepSecretsOrTheCheckout(): void
    {
        self::assertDoesNotMatchRegularExpression('/path:\s*(?:\.|\.env|.*accounts\.yml)\s*$/m', $this->workflow);
    }

    public function testOnlyAProvenRegisterPushReplacesTheFullLanesByTheFastLane(): void
    {
        // AU3: a skipped, red or silent lane-selection must never skip the full
        // lanes, so "fast" counts only from a successful job and the full jobs
        // carry the exact complement. !cancelled() keeps a pull request and a
        // manual run going although lane-selection is skipped there.
        $fast = "needs.lane-selection.result == 'success' && needs.lane-selection.outputs.lane == 'fast'";
        $full = "!cancelled() && (github.event_name == 'workflow_dispatch' || (github.event_name == 'push' && !(" . $fast . ')))';

        self::assertSame("github.event_name == 'push'", $this->jobCondition('lane-selection'));
        self::assertSame(
            "!cancelled() && (github.event_name == 'pull_request' || github.event_name == 'workflow_dispatch' || (github.event_name == 'push' && " . $fast . '))',
            $this->jobCondition('fast-lane')
        );
        self::assertSame($full, $this->jobCondition('integration-lane'));
        self::assertSame($full, $this->jobCondition('windows-powershell-51'));
        foreach (['fast-lane', 'integration-lane', 'windows-powershell-51'] as $job) {
            self::assertStringContainsString("\n    needs: lane-selection\n", $this->job($job), $job);
        }
        self::assertStringNotContainsString('needs:', $this->job('advisory-gates'));
    }

    public function testLaneSelectionReadsTheWholeSpanFromTheScriptAndNamesNoGate(): void
    {
        $job = $this->job('lane-selection');
        self::assertStringContainsString("\n          fetch-depth: 0\n", $job);
        self::assertStringContainsString("\n      lane: \${{ steps.select.outputs.lane }}\n", $job);
        self::assertStringContainsString("\n        id: select\n", $job);
        self::assertStringContainsString("\n          CI_EVENT_NAME: \${{ github.event_name }}\n", $job);
        self::assertStringContainsString("\n          CI_BEFORE: \${{ github.event.before }}\n", $job);
        self::assertStringContainsString("\n          CI_AFTER: \${{ github.sha }}\n", $job);
        self::assertStringContainsString("\n        run: sh scripts/select-ci-lane.sh >> \"\$GITHUB_OUTPUT\"\n", $job);
        self::assertStringNotContainsString('check.ps1', $job);
        self::assertStringNotContainsString('continue-on-error', $job);
        self::assertFileExists(dirname(__DIR__, 4) . '/scripts/select-ci-lane.sh');
    }

    public function testEveryPushKeepsItsOwnRunAndOnlyOtherEventsCancel(): void
    {
        // AU9 (Y-01): the commit in the push group is what keeps a waiting run;
        // cancel-in-progress: false alone still drops the older waiting one.
        self::assertSame(1, preg_match('/^concurrency:\n((?:  [^\n]*\n)+)/m', $this->workflow, $match));
        $settings = [];
        foreach (explode("\n", trim($match[1], "\n")) as $line) {
            if (preg_match('/^  ([a-z-]+): (.+)$/', $line, $setting) === 1) {
                $settings[$setting[1]] = $setting[2];
            }
        }
        self::assertSame([
            'group' => "ci-\${{ github.ref }}-\${{ github.event_name }}-\${{ github.event_name == 'push' && github.sha || 'latest' }}",
            'cancel-in-progress' => "\${{ github.event_name != 'push' }}",
        ], $settings);
        self::assertSame(1, substr_count($this->workflow, 'concurrency:'));
    }

    public function testBothLanesHandThePushedSpanToTheNameDenylistGate(): void
    {
        // AU9 (W-01): the same values as lane-selection, and the whole history;
        // without them the gate would see origin/main..HEAD, empty after a push.
        foreach (['fast-lane' => 'Fast', 'integration-lane' => 'Integration'] as $job => $lane) {
            self::assertStringContainsString(
                "\n      - name: " . $lane . "-Lane (kanonischer Runner)\n        shell: pwsh\n        env:\n"
                . "          # name-denylist prueft bei Push diese Spanne (AU9); dieselben Werte\n          # wie in lane-selection.\n"
                . "          CI_EVENT_NAME: \${{ github.event_name }}\n          CI_BEFORE: \${{ github.event.before }}\n          CI_AFTER: \${{ github.sha }}\n"
                . "        run: ./scripts/check.ps1 -Lane " . $lane . ' -Json ',
                $this->job($job),
                $job
            );
            self::assertSame(1, preg_match('/uses: actions\/checkout@[^\n]*\n        with:\n          fetch-depth: 0\n/', $this->job($job)), $job);
        }
    }

    public function testNoShellLineInterpolatesAWorkflowExpression(): void
    {
        $found = 0;
        $inRun = null;
        foreach (explode("\n", $this->workflow) as $number => $line) {
            $indent = strlen($line) - strlen(ltrim($line, ' '));
            if ($inRun !== null && trim($line) !== '' && $indent <= $inRun) {
                $inRun = null;
            }
            if (preg_match('/^( *)(- )?run:/', $line, $match) === 1) {
                $inRun = strlen($match[1]);
                $found++;
            }
            if ($inRun !== null) {
                self::assertStringNotContainsString('${{', $line, 'ci.yml line ' . ($number + 1) . ': pass the value through env');
            }
        }
        self::assertGreaterThan(10, $found, 'run steps not recognised');
    }

    private function job(string $name): string
    {
        self::assertSame(1, preg_match('/^  ' . preg_quote($name, '/') . ':\n(?:(?: {3,}[^\n]*|  #[^\n]*)?\n)+/m', $this->workflow, $match), $name);
        return $match[0];
    }

    private function jobCondition(string $name): string
    {
        self::assertSame(1, preg_match('/^    if: (?:>-\n((?: {6}[^\n]*\n)+)|([^\n]+)\n)/m', $this->job($name), $match), $name);
        $folded = ($match[1] !== '' ? $match[1] : $match[2]);
        return trim((string) preg_replace('/\s+/', ' ', $folded));
    }
}
