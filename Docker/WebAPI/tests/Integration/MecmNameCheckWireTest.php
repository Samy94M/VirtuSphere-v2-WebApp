<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once __DIR__ . '/ClientIpAllowlist.php';
require_once dirname(__DIR__, 2) . '/lib/mecm_name_check_constants.php';
require_once dirname(__DIR__, 2) . '/lib/repo/helpers.php';
require_once dirname(__DIR__, 2) . '/lib/repo/vm_mecm_name_hits.php';
require_once dirname(__DIR__, 2) . '/lib/deploy_network_blockers.php';

/**
 * Wire contract of the name check before the deployment (AW4, ADR-0043
 * Amendment 4) against the live stack: the list of unbound VMs
 * (`mecm-api.php?action=getNameCheckList`), the hit report
 * (`mecm_report.php?action=reportNameCheck`) with its per-entry fence, complete
 * versus partial reports, replay, retention, cascade, token, IP gate and byte
 * bound, and the deploy queue warning that reads the stored hits.
 *
 * A complete report replaces the whole table by design, so this class owns the
 * table while it runs and leaves it empty.
 */
final class MecmNameCheckWireTest extends TestCase
{
    use ClientIpAllowlist;

    private const MISSION = 'PHPUNIT-NAME-CHECK-MISSION';
    private const TEMPLATE = VIRTUSPHERE_TEMPLATE_PREFIX . 'PHPUNIT-NAME-CHECK';

    private mysqli $db;
    private int $missionId;
    /** @var array{free:int,hit:int,bound:int,invalid:int,template:int} */
    private array $vm;

    protected function setUp(): void
    {
        $health = @file_get_contents(virtusphere_test_base_url() . '/portal/health.php');
        if ($health === false) {
            self::markTestSkipped('VirtuSphere test stack is not reachable.');
        }
        $this->db = db(true);
        $this->cleanup();
        $this->ensureClientIpAllowlisted($this->db);
        repo_execute($this->db, "INSERT INTO deploy_missions (mission_name, mission_status, wds_vlan) VALUES (?, 'active', 'WDS')", 's', [self::MISSION]);
        $this->missionId = (int) $this->db->insert_id;
        repo_execute($this->db, "INSERT INTO deploy_missions (mission_name, mission_status) VALUES (?, 'active')", 's', [self::TEMPLATE]);
        $templateId = (int) $this->db->insert_id;
        $this->vm = [
            'free' => $this->insertVm($this->missionId, 'PHPUNIT-NC-FREE', 'NcFree-1', 1, null),
            'hit' => $this->insertVm($this->missionId, 'PHPUNIT-NC-HIT', 'NcHit-1', 4, null),
            'bound' => $this->insertVm($this->missionId, 'PHPUNIT-NC-BOUND', 'NcBound-1', 2, '16777099'),
            'invalid' => $this->insertVm($this->missionId, 'PHPUNIT-NC-INVALID', 'nc.invalid', 1, null),
            'template' => $this->insertVm($templateId, 'PHPUNIT-NC-TEMPLATE', 'NcTemplate-1', 1, null),
        ];
        repo_execute($this->db, "INSERT INTO deploy_interfaces (vm_id, ip, subnet, gateway, vlan, mac) VALUES (?, '', '', '', 'WDS', '00:50:56:aa:bb:01')", 'i', [$this->vm['hit']]);
    }

    protected function tearDown(): void
    {
        if (isset($this->db)) {
            $this->cleanup();
        }
        $this->restoreClientIpAllowlistIfTouched();
    }

    public function testTheListNamesOnlyUnboundVmsWithAHostnameMecmCouldReceive(): void
    {
        [$status, $body] = $this->get('getNameCheckList');

        self::assertSame(200, $status, $body);
        $list = $this->json($body);
        self::assertSame(['schema_version', 'truncated', 'vms'], array_keys($list));
        self::assertSame(1, $list['schema_version']);
        self::assertIsBool($list['truncated']);
        $byId = [];
        foreach ($list['vms'] as $entry) {
            self::assertSame(VIRTUSPHERE_MECM_NAME_CHECK_LIST_FIELDS, array_keys($entry), 'pinned fields in wire order');
            $byId[$entry['vm_id']] = $entry;
        }
        self::assertSame(['vm_id' => $this->vm['hit'], 'rollout_revision' => 4, 'vm_hostname' => 'NcHit-1', 'macs' => ['00:50:56:aa:bb:01']], $byId[$this->vm['hit']]);
        self::assertSame([], $byId[$this->vm['free']]['macs']);
        foreach (['bound', 'invalid', 'template'] as $absent) {
            self::assertArrayNotHasKey($this->vm[$absent], $byId, $absent);
        }
    }

    public function testAcceptedHitsLandAndTheResponseCarriesTheReceipt(): void
    {
        $run = $this->runId();
        [$status, $body] = $this->post($this->report($run, true, [$this->hit($this->vm['hit'], 4, 'NcHit-1')]));

        self::assertSame(200, $status, $body);
        self::assertSame([
            'success' => true,
            'schema_version' => 1,
            'run_id' => $run,
            'complete' => true,
            'accepted' => 1,
            'stale' => 0,
            'unknown_vm' => 0,
            'deduplicated' => false,
        ], $this->json($body));
        $current = repo_vm_mecm_name_hits_current($this->db, [$this->vm['hit']]);
        self::assertSame(2, $current[$this->vm['hit']]['device_count']);
        self::assertSame([['resource_id' => '16777001', 'has_mac' => false], ['resource_id' => '16777002', 'has_mac' => true]], $current[$this->vm['hit']]['devices']);
    }

    /** Per entry: a bound VM, another revision, another hostname and a template are stale, never 409. */
    public function testTheFenceCountsEveryEntryThatNoLongerDescribesTheVm(): void
    {
        [$status, $body] = $this->post($this->report($this->runId(), false, [
            $this->hit($this->vm['bound'], 2, 'NcBound-1'),
            $this->hit($this->vm['hit'], 3, 'NcHit-1'),
            $this->hit($this->vm['free'], 1, 'NcOther-1'),
            $this->hit($this->vm['template'], 1, 'NcTemplate-1'),
            $this->hit(2147483000, 1, 'NcGone-1'),
        ]));

        self::assertSame(200, $status, $body);
        $answer = $this->json($body);
        self::assertSame([0, 4, 1], [$answer['accepted'], $answer['stale'], $answer['unknown_vm']]);
        self::assertSame(0, $this->rowCount());
    }

    /**
     * The writer repeats the fence at write time: between the admission read and
     * the insert a reset, a binding or a rename may land, and then the
     * conditional insert itself must refuse, whatever the caller decided.
     */
    public function testTheConditionalInsertRefusesAnotherRevisionABindingAndAnotherName(): void
    {
        $devices = '[{"resource_id":16777001,"has_mac":true}]';
        $hit = ['vm_id' => $this->vm['hit'], 'rollout_revision' => 3, 'device_count' => 1];
        self::assertFalse(repo_vm_mecm_name_hits_upsert($this->db, $hit, 'nchit-1', $devices, $this->runId()), 'older revision');
        $hit['rollout_revision'] = 5;
        self::assertFalse(repo_vm_mecm_name_hits_upsert($this->db, $hit, 'nchit-1', $devices, $this->runId()), 'newer revision');
        $hit['rollout_revision'] = 4;
        self::assertFalse(repo_vm_mecm_name_hits_upsert($this->db, $hit, 'nchit-2', $devices, $this->runId()), 'another name');
        $bound = ['vm_id' => $this->vm['bound'], 'rollout_revision' => 2, 'device_count' => 1];
        self::assertFalse(repo_vm_mecm_name_hits_upsert($this->db, $bound, 'ncbound-1', $devices, $this->runId()), 'bound VM');
        self::assertSame(0, $this->rowCount());

        self::assertTrue(repo_vm_mecm_name_hits_upsert($this->db, $hit, 'nchit-1', $devices, $this->runId()), 'the current state writes');
        self::assertSame(1, $this->rowCount());
    }

    public function testARenameOrTheBindingHidesTheHitAndAStaleReplayCannotRestoreIt(): void
    {
        $run = $this->runId();
        $payload = $this->report($run, false, [$this->hit($this->vm['hit'], 4, 'NcHit-1')]);
        $this->post($payload);
        self::assertArrayHasKey($this->vm['hit'], repo_vm_mecm_name_hits_current($this->db, [$this->vm['hit']]));

        // Spelling only is the same machine: the hit stays.
        repo_execute($this->db, 'UPDATE deploy_vms SET mecm_rollout_hostname = ? WHERE id = ?', 'si', ['NCHIT-1', $this->vm['hit']]);
        self::assertArrayHasKey($this->vm['hit'], repo_vm_mecm_name_hits_current($this->db, [$this->vm['hit']]));

        repo_execute($this->db, 'UPDATE deploy_vms SET mecm_rollout_hostname = ? WHERE id = ?', 'si', ['NcHit-2', $this->vm['hit']]);
        self::assertSame([], repo_vm_mecm_name_hits_current($this->db, [$this->vm['hit']]), 'another name is another check');
        [, $body] = $this->post($payload);
        self::assertSame(1, $this->json($body)['stale']);

        repo_execute($this->db, 'UPDATE deploy_vms SET mecm_rollout_hostname = ?, mecm_id = ? WHERE id = ?', 'ssi', ['NcHit-1', '16777050', $this->vm['hit']]);
        self::assertSame([], repo_vm_mecm_name_hits_current($this->db, [$this->vm['hit']]), 'a bound VM has no name check');
    }

    public function testAPartialReportOnlyUpsertsAndACompleteReportReplacesTheRest(): void
    {
        $first = $this->runId();
        $this->post($this->report($first, true, [$this->hit($this->vm['hit'], 4, 'NcHit-1'), $this->hit($this->vm['free'], 1, 'NcFree-1')]));

        $this->post($this->report($this->runId(), false, [$this->hit($this->vm['hit'], 4, 'NcHit-1', 1)]));
        $rows = repo_vm_mecm_name_hits_current($this->db, [$this->vm['hit'], $this->vm['free']]);
        self::assertSame(1, $rows[$this->vm['hit']]['device_count']);
        self::assertArrayHasKey($this->vm['free'], $rows, 'complete=false never removes a row it did not name');

        $this->post($this->report($this->runId(), true, [$this->hit($this->vm['free'], 1, 'NcFree-1')]));
        self::assertSame([$this->vm['free']], array_keys(repo_vm_mecm_name_hits_current($this->db, [$this->vm['hit'], $this->vm['free']])));

        $this->post($this->report($this->runId(), true, []));
        self::assertSame(0, $this->rowCount(), 'an empty complete report clears the table: the names are free');
    }

    public function testAnIdenticalReplayIsDeduplicatedAndKeepsTheObservationTime(): void
    {
        $payload = $this->report($this->runId(), true, [$this->hit($this->vm['hit'], 4, 'NcHit-1')]);
        $this->post($payload);
        repo_execute($this->db, 'UPDATE deploy_vm_mecm_name_hits SET observed_at = ? WHERE vm_id = ?', 'si', ['2026-11-01 08:00:00', $this->vm['hit']]);

        [$status, $body] = $this->post($payload);

        self::assertSame(200, $status, $body);
        self::assertTrue($this->json($body)['deduplicated']);
        self::assertSame('2026-11-01 08:00:00', (string) repo_scalar($this->db, 'SELECT observed_at FROM deploy_vm_mecm_name_hits WHERE vm_id = ?', 'i', [$this->vm['hit']]));
    }

    public function testRetentionAndCascade(): void
    {
        $this->post($this->report($this->runId(), false, [$this->hit($this->vm['hit'], 4, 'NcHit-1'), $this->hit($this->vm['free'], 1, 'NcFree-1')]));
        repo_execute($this->db, 'UPDATE deploy_vm_mecm_name_hits SET observed_at = DATE_SUB(NOW(), INTERVAL ? DAY) WHERE vm_id = ?',
            'ii', [VIRTUSPHERE_MECM_NAME_CHECK_RETENTION_DAYS + 1, $this->vm['hit']]);

        self::assertSame(1, repo_purge_mecm_name_hits($this->db));
        repo_execute($this->db, 'DELETE FROM deploy_vms WHERE id = ?', 'i', [$this->vm['free']]);
        self::assertSame(0, $this->rowCount());
    }

    public function testRefusalsWriteNothing(): void
    {
        [$status, $body] = $this->post($this->report($this->runId(), true, [$this->hit($this->vm['hit'], 4, 'NcHit-1'), $this->hit($this->vm['hit'], 4, 'NcHit-1')]));
        self::assertSame(400, $status);
        self::assertSame(['error' => 'duplicate_vm_id'], $this->json($body));

        [$status, $body] = $this->post($this->report($this->runId(), false, []) + ['padding' => str_repeat('x', VIRTUSPHERE_MECM_NAME_CHECK_MAX_BODY_BYTES)]);
        self::assertSame(413, $status);
        self::assertSame(['error' => 'Payload too large'], $this->json($body));
        self::assertSame(0, $this->rowCount());
    }

    public function testBothActionsRequireTheIpAllowlist(): void
    {
        $this->ensureClientIpNotAllowlisted($this->db);

        [$status] = $this->post($this->report($this->runId(), false, [$this->hit($this->vm['hit'], 4, 'NcHit-1')]));
        self::assertSame(403, $status);
        [$status] = $this->get('getNameCheckList');
        self::assertSame(403, $status);
        self::assertSame(0, $this->rowCount());
    }

    public function testTheReportRequiresTheReportTokenWhenOneIsConfigured(): void
    {
        require_once dirname(__DIR__, 2) . '/lib/repo/settings.php';
        $key = VIRTUSPHERE_SETTING_MACHINE_REPORT_TOKEN_HASH;
        $previous = repo_setting_value($this->db, $key, '');
        repo_set_setting($this->db, $key, hash('sha256', 'phpunit-name-check-token'));
        try {
            $payload = $this->report($this->runId(), false, [$this->hit($this->vm['hit'], 4, 'NcHit-1')]);
            [$status] = $this->post($payload);
            self::assertSame(401, $status);
            self::assertSame(0, $this->rowCount());

            [$status, $body] = $this->post($payload, 'phpunit-name-check-token');
            self::assertSame(200, $status, $body);
            self::assertSame(1, $this->json($body)['accepted']);
        } finally {
            repo_set_setting($this->db, $key, $previous);
        }
    }

    public function testTheDeployQueueWarnsBeforeTheJobAndNotForTheOwnPreviousDevice(): void
    {
        $input = ['mission_id' => $this->missionId, 'credential_esxi_id' => 0, 'credential_ansible_id' => 0, 'mode' => 'create', 'vm_ids' => [$this->vm['hit'], $this->vm['free']]];
        self::assertSame([], $this->nameWarnings($input), 'no hit, no warning');

        $this->post($this->report($this->runId(), true, [$this->hit($this->vm['hit'], 4, 'NcHit-1', 1)]));
        $warnings = $this->nameWarnings($input);
        self::assertCount(1, $warnings);
        self::assertStringContainsString('PHPUNIT-NC-HIT', (string) $warnings[0]['message']);
        self::assertStringContainsString('16777001', (string) $warnings[0]['message']);
        self::assertSame('help.php#help-mecm-name-check', $warnings[0]['action']['url']);
        self::assertSame([], $this->nameWarnings(['vm_ids' => [$this->vm['free']]] + $input), 'only VMs of this request');

        repo_execute($this->db, 'UPDATE deploy_vms SET mecm_previous_id = ? WHERE id = ?', 'si', ['16777001', $this->vm['hit']]);
        self::assertSame([], $this->nameWarnings($input), 'the own previous device has its own finding');
    }

    /**
     * Reads the database on every call, so an earlier empty answer says nothing
     * about the next one.
     *
     * @phpstan-impure
     * @return list<array<string,mixed>>
     */
    private function nameWarnings(array $input): array
    {
        return array_values(array_filter(deploy_queue_warnings($this->db, $input), static fn (array $w): bool => ($w['code'] ?? '') === 'mecm_name_taken'));
    }

    private function insertVm(int $missionId, string $name, string $hostname, int $revision, ?string $mecmId): int
    {
        repo_execute($this->db,
            'INSERT INTO deploy_vms (mission_id, vm_name, vm_hostname, mecm_rollout_hostname, mecm_rollout_revision, mecm_id) VALUES (?, ?, ?, ?, ?, ?)',
            'isssis', [$missionId, $name, $hostname, $hostname, $revision, $mecmId]);

        return (int) $this->db->insert_id;
    }

    /** @return array<string,mixed> */
    private function hit(int $vmId, int $revision, string $hostname, int $count = 2): array
    {
        $devices = [['resource_id' => 16777001, 'has_mac' => false], ['resource_id' => 16777002, 'has_mac' => true]];

        return ['vm_id' => $vmId, 'rollout_revision' => $revision, 'vm_hostname' => $hostname, 'device_count' => $count, 'devices' => array_slice($devices, 0, $count)];
    }

    /**
     * @param list<array<string,mixed>> $hits
     * @return array<string,mixed>
     */
    private function report(string $runId, bool $complete, array $hits): array
    {
        return ['schema_version' => 1, 'run_id' => $runId, 'complete' => $complete, 'hits' => $hits];
    }

    private function runId(): string
    {
        return bin2hex(random_bytes(16));
    }

    private function rowCount(): int
    {
        return (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_vm_mecm_name_hits');
    }

    /** @return array<string,mixed> */
    private function json(string $body): array
    {
        $data = json_decode($body, true, 16, JSON_THROW_ON_ERROR);
        self::assertIsArray($data);

        return $data;
    }

    /** @return array{0:int,1:string} */
    private function get(string $action): array
    {
        $context = stream_context_create(['http' => ['method' => 'GET', 'ignore_errors' => true, 'timeout' => 10]]);
        $body = file_get_contents(virtusphere_test_base_url() . '/mecm-api.php?action=' . $action, false, $context);
        self::assertIsString($body);

        return [$this->httpStatus($http_response_header), $body];
    }

    /** @return array{0:int,1:string} */
    private function post(array $payload, ?string $token = null): array
    {
        $headers = "Content-Type: application/json\r\n";
        if ($token !== null) {
            $headers .= 'X-VirtuSphere-Token: ' . $token . "\r\n";
        }
        $context = stream_context_create(['http' => [
            'method' => 'POST',
            'header' => $headers,
            'content' => json_encode($payload, JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES),
            'ignore_errors' => true,
            'timeout' => 10,
        ]]);
        $body = file_get_contents(virtusphere_test_base_url() . '/mecm_report.php?action=reportNameCheck', false, $context);
        self::assertIsString($body);

        return [$this->httpStatus($http_response_header), $body];
    }

    /** @param list<string> $headers */
    private function httpStatus(array $headers): int
    {
        foreach ($headers as $header) {
            if (preg_match('/^HTTP\/\S+\s+(\d{3})/', $header, $match) === 1) {
                return (int) $match[1];
            }
        }

        return 0;
    }

    private function cleanup(): void
    {
        repo_execute($this->db, 'DELETE FROM deploy_vm_mecm_name_hits');
        repo_execute($this->db, 'DELETE FROM deploy_missions WHERE mission_name IN (?, ?)', 'ss', [self::MISSION, self::TEMPLATE]);
    }
}
