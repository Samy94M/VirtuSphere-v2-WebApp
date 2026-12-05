<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/mecm_name_check_constants.php';

/**
 * AW4 (ADR-0043 Amendment 4) portal side of the name check before the deployment.
 *
 *  - The PowerShell mirror reads the bounds by regex, so their layout is wire.
 *  - deploy_vm_mecm_name_hits has one writer, reader and purge:
 *    lib/repo/vm_mecm_name_hits.php. The search is derived from every PHP file
 *    under Docker/WebAPI, not from a list of known callers.
 *  - The list is read only, behind the getDeviceList gate; the report passes the
 *    token gate, its own byte bound, the IP gate and the validator before the
 *    writer, and neither writes deploy_vms nor an audit row.
 *  - The finding and the deploy warning decide with the one display function.
 */
final class MecmNameHitsContractTest extends TestCase
{
    private const OWNER = 'lib/repo/vm_mecm_name_hits.php';

    public function testTheBoundsKeepTheLayoutThePowerShellMirrorReads(): void
    {
        $source = $this->source('lib/mecm_name_check_constants.php');
        foreach ([
            'VIRTUSPHERE_MECM_NAME_CHECK_SCHEMA_VERSION' => VIRTUSPHERE_MECM_NAME_CHECK_SCHEMA_VERSION,
            'VIRTUSPHERE_MECM_NAME_CHECK_MAX_ENTRIES' => VIRTUSPHERE_MECM_NAME_CHECK_MAX_ENTRIES,
            'VIRTUSPHERE_MECM_NAME_CHECK_MAX_BODY_BYTES' => VIRTUSPHERE_MECM_NAME_CHECK_MAX_BODY_BYTES,
            'VIRTUSPHERE_MECM_NAME_CHECK_MAX_DEVICES' => VIRTUSPHERE_MECM_NAME_CHECK_MAX_DEVICES,
            'VIRTUSPHERE_MECM_NAME_CHECK_RESOURCE_ID_MAX' => VIRTUSPHERE_MECM_NAME_CHECK_RESOURCE_ID_MAX,
            'VIRTUSPHERE_MECM_NAME_CHECK_INTERVAL_SECONDS' => VIRTUSPHERE_MECM_NAME_CHECK_INTERVAL_SECONDS,
        ] as $name => $value) {
            self::assertSame(1, preg_match('/^const ' . $name . ' = (\d+);$/m', $source, $match), $name);
            self::assertSame($value, (int) $match[1], $name);
        }
    }

    public function testTheTableHasOneOwner(): void
    {
        self::assertSame(
            ['lib/migrations/0076_mecm_name_hits.php', self::OWNER],
            $this->filesContaining('deploy_vm_mecm_name_hits')
        );
    }

    public function testTheListIsReadOnlyBehindTheDeviceListGate(): void
    {
        $api = $this->code($this->source('mecm-api.php'));
        $branch = (string) strstr($api, "if (\$action === 'getNameCheckList')");
        $branch = substr($branch, 0, (int) strpos($branch, "machine_api_json(['message' => 'Invalid action specified'], 400);"));

        self::assertNotSame('', $branch);
        // Every action other than getDeviceInfos passes the MECM server gate.
        self::assertStringContainsString("\$action === 'getDeviceInfos' ? 'device_infos' : 'device_list'", $api);
        self::assertLessThan($this->at($branch, 'repo_mecm_name_check_list('), $this->at($branch, 'machine_api_forbidden('), 'IP gate first');
        foreach (['INSERT', 'UPDATE', 'DELETE', 'audit'] as $write) {
            self::assertStringNotContainsString($write, $branch, 'read only: ' . $write);
        }
        $list = (string) strstr($this->source(self::OWNER), 'function repo_mecm_name_check_list(');
        $list = substr($list, 0, (int) strpos($list, "\n}\n"));
        self::assertStringContainsString("(v.mecm_id IS NULL OR v.mecm_id = '')", $list, 'only VMs not bound to MECM');
        self::assertStringContainsString('mission_name_is_template(', $list, 'no templates');
        self::assertStringContainsString('mecm_hostname_is_rollout_valid(', $list, 'only names MECM could receive');
    }

    public function testTheReportGatesBoundsAndValidatesTheAction(): void
    {
        $report = $this->source('mecm_report.php');
        $branch = (string) strstr($this->code($report), "if (\$action === 'reportNameCheck')");
        $branch = substr($branch, 0, (int) strpos($branch, "if (\$action === 'reportPhase')"));

        self::assertStringContainsString("'reportNameCheck' => VIRTUSPHERE_MECM_NAME_CHECK_MAX_BODY_BYTES", $report);
        self::assertStringContainsString("\$action === 'reportNameCheck';", $report, 'token gate');
        self::assertNotSame('', $branch);
        self::assertLessThan($this->at($branch, 'mecm_name_check_validate('), $this->at($branch, 'machine_api_forbidden('), 'IP gate first');
        self::assertLessThan($this->at($branch, 'repo_vm_mecm_name_hits_record('), $this->at($branch, 'mecm_name_check_validate('), 'validate before write');
        self::assertStringNotContainsString('deploy_vms', $branch, 'display data');
        self::assertStringNotContainsString('audit', $branch, 'no audit row per report');
        self::assertStringNotContainsString('409', $branch, 'the fence counts per entry, it never refuses the report');
    }

    public function testTheWriterRepeatsTheFenceInItsConditionalInsert(): void
    {
        $owner = $this->source(self::OWNER);
        $upsert = (string) strstr($owner, 'function repo_vm_mecm_name_hits_upsert(');
        $upsert = substr($upsert, 0, (int) strpos($upsert, "\n}\n"));

        self::assertStringContainsString('INSERT INTO deploy_vm_mecm_name_hits', $upsert);
        self::assertStringContainsString('FROM deploy_vms v', $upsert);
        self::assertStringContainsString("(v.mecm_id IS NULL OR v.mecm_id = '')", $upsert, 'unbound at write time');
        self::assertStringContainsString('COALESCE(v.mecm_rollout_revision, ?) = ?', $upsert, 'current revision at write time');
        self::assertStringContainsString('LOWER(TRIM(v.mecm_rollout_hostname)) = ?', $upsert, 'same hostname key at write time');
        self::assertStringContainsString('mecm_rollout_fence_revision_current(', $owner, 'the one fence function');
    }

    public function testFindingAndWarningDecideWithTheOneDisplayFunction(): void
    {
        self::assertSame(
            ['lib/deploy_network_blockers.php', 'lib/vm_mecm_name_hit.php', 'lib/vm_phase_findings.php'],
            $this->filesMatching('/\bvirtusphere_vm_mecm_name_hit_params\s*\(/')
        );
        self::assertSame(
            ['lib/deploy_network_blockers.php', 'lib/repo/vm_evidence.php', self::OWNER],
            $this->filesMatching('/\brepo_vm_mecm_name_hits_current\s*\(/')
        );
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
