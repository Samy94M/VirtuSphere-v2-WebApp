<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/mecm_unowned_report.php';

/**
 * TS1-K8 (ADR-0034 Amendment 11) portal side of the rules without provenance.
 *
 *  - The PowerShell mirror reads the four bounds by regex, so their layout is wire.
 *  - deploy_vm_mecm_unowned_rules has one writer, reader and purge:
 *    lib/repo/mecm_unowned_rules.php. The search is derived from every PHP file
 *    under Docker/WebAPI, not from a list of known callers.
 *  - The endpoint routes the action through the token gate, its own byte bound,
 *    the IP gate and the validator before the writer, and the display branch
 *    writes neither deploy_vms nor an audit row.
 *  - Provenance from an observation has exactly one path: the POST page, its
 *    orchestrator, the locked repository function, the provenance writer. Each
 *    step is called only by the one before it.
 */
final class MecmUnownedRulesContractTest extends TestCase
{
    private const OWNER = 'lib/repo/mecm_unowned_rules.php';

    public function testTheBoundsKeepTheLayoutThePowerShellMirrorReads(): void
    {
        $source = $this->source('lib/mecm_unowned_report.php');
        foreach ([
            'VIRTUSPHERE_MECM_UNOWNED_REPORT_SCHEMA_VERSION' => VIRTUSPHERE_MECM_UNOWNED_REPORT_SCHEMA_VERSION,
            'VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_ENTRIES' => VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_ENTRIES,
            'VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_PROBED' => VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_PROBED,
            'VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_BODY_BYTES' => VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_BODY_BYTES,
        ] as $name => $value) {
            self::assertSame(1, preg_match('/^const ' . $name . ' = (\d+);$/m', $source, $match), $name);
            self::assertSame($value, (int) $match[1], $name);
        }
    }

    public function testTheTableHasOneOwner(): void
    {
        self::assertSame(
            ['lib/migrations/0074_mecm_unowned_rules.php', self::OWNER],
            $this->filesContaining('deploy_vm_mecm_unowned_rules')
        );
    }

    public function testTheEndpointGatesBoundsAndValidatesTheAction(): void
    {
        $report = $this->source('mecm_report.php');
        // Comments out: the MX1 comment in front of the next branch names deploy_vms.
        $branch = (string) strstr($this->code($report), "if (\$action === 'reportUnownedMemberships')");
        $branch = substr($branch, 0, (int) strpos($branch, "if (\$action === 'reportDeviceCauses')"));

        self::assertStringContainsString("'reportUnownedMemberships' => VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_BODY_BYTES", $report);
        self::assertStringContainsString("\$tokenGatedAction = \$tokenGatedAction || \$action === 'reportUnownedMemberships';", $report, 'token gate');
        self::assertNotSame('', $branch);
        self::assertLessThan($this->at($branch, 'mecm_unowned_report_validate('), $this->at($branch, 'machine_api_forbidden('), 'IP gate first');
        self::assertLessThan($this->at($branch, 'repo_mecm_unowned_record('), $this->at($branch, 'mecm_unowned_report_validate('), 'validate before write');
        self::assertStringNotContainsString('deploy_vms', $branch, 'display data');
        self::assertStringNotContainsString('audit', $branch, 'no audit row per report');
        self::assertStringNotContainsString('409', $branch, 'the fence counts per entry, it never refuses the report');
    }

    /** @return iterable<string, array{0: string, 1: list<string>}> */
    public static function adoptionPath(): iterable
    {
        yield 'report writer' => ['repo_mecm_unowned_record', ['mecm_report.php', self::OWNER]];
        yield 'adoption page' => ['vm_mecm_unowned_adopt', ['lib/vm_mecm_unowned.php', 'portal/vm_mecm_rule_adopt.php']];
        yield 'locked repository step' => ['repo_mecm_unowned_rule_adopt', ['lib/vm_mecm_unowned.php', self::OWNER]];
        yield 'provenance writer' => ['repo_mecm_rule_adopt', ['lib/repo/mecm_provenance.php', self::OWNER]];
    }

    /** @param list<string> $expected the defining file and its one caller */
    #[\PHPUnit\Framework\Attributes\DataProvider('adoptionPath')]
    public function testEachStepOfTheAdoptionHasOneCaller(string $function, array $expected): void
    {
        $found = $this->filesMatching('/\b' . preg_quote($function, '/') . '\s*\(/');
        sort($expected);

        self::assertSame($expected, $found, $function);
    }

    public function testThePageChecksPostPermissionActionAndTemplateBeforeItAdopts(): void
    {
        $page = $this->source('portal/vm_mecm_rule_adopt.php');
        $adopt = (int) strpos($page, 'vm_mecm_unowned_adopt(');

        self::assertGreaterThan(0, $adopt);
        foreach (["\$_SERVER['REQUEST_METHOD'] !== 'POST'", 'portal_guard_post(', "can('vms.write'", 'VIRTUSPHERE_VM_MECM_ADOPT_ACTION', 'mission_name_is_template('] as $guard) {
            $at = strpos($page, $guard);
            self::assertNotFalse($at, $guard);
            self::assertLessThan($adopt, $at, $guard . ' comes before the adoption');
        }
    }

    public function testTheRepositoryAdoptsUnderTheMissionLockAndOnlyTheCurrentRevision(): void
    {
        $owner = $this->source(self::OWNER);
        $function = (string) strstr($owner, 'function repo_mecm_unowned_rule_adopt(');
        $function = substr($function, 0, (int) strpos($function, "\n}\n"));

        $lock = strpos($function, 'repo_deploy_lock_mission(');
        self::assertNotFalse($lock, 'mission first (lock order)');
        self::assertLessThan($this->at($function, 'FOR UPDATE'), $lock);
        self::assertStringContainsString('repo_transaction(', $function);
        self::assertLessThan($this->at($function, 'repo_mecm_rule_adopt('), $this->at($function, 'VIRTUSPHERE_MECM_ADOPT_REFUSED_ALREADY_OWNED'), 'refuse an owned rule before writing');
    }

    /** @return list<string> */
    private function filesContaining(string $needle): array
    {
        return $this->filesMatching('/' . preg_quote($needle, '/') . '/');
    }

    /** @return list<string> */
    private function filesMatching(string $pattern): array
    {
        $root = dirname(__DIR__, 2);
        $files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($root, FilesystemIterator::SKIP_DOTS));
        $found = [];
        foreach ($files as $file) {
            $path = str_replace('\\', '/', substr((string) $file, strlen($root) + 1));
            if (!str_ends_with($path, '.php') || str_starts_with($path, 'tests/') || str_starts_with($path, 'vendor/')) {
                continue;
            }
            if (preg_match($pattern, $this->code((string) file_get_contents((string) $file))) === 1) {
                $found[] = $path;
            }
        }
        sort($found);

        return $found;
    }

    /** The position of $needle; a missing one fails instead of comparing as 0. */
    private function at(string $haystack, string $needle): int
    {
        $position = strpos($haystack, $needle);
        self::assertNotFalse($position, 'missing: ' . $needle);

        return $position;
    }

    /** The source without comments: a docblock that names a function is no caller. */
    private function code(string $source): string
    {
        $code = '';
        foreach (token_get_all($source) as $token) {
            if (is_array($token) && ($token[0] === T_COMMENT || $token[0] === T_DOC_COMMENT)) {
                continue;
            }
            $code .= is_array($token) ? $token[1] : $token;
        }

        return $code;
    }

    private function source(string $relative): string
    {
        $path = dirname(__DIR__, 2) . '/' . $relative;
        self::assertFileExists($path);

        return (string) file_get_contents($path);
    }
}
