<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once __DIR__ . '/ClientIpAllowlist.php';
require_once dirname(__DIR__, 2) . '/lib/repo/helpers.php';
require_once dirname(__DIR__, 2) . '/lib/repo/log.php';
require_once dirname(__DIR__, 2) . '/lib/mecm_unowned_report.php';
require_once dirname(__DIR__, 2) . '/lib/repo/mecm_unowned_rules.php';
require_once dirname(__DIR__, 2) . '/lib/vm_mecm_unowned.php';

/**
 * TS1-K8 (ADR-0034 Amendment 11) against the live stack: the wire of
 * `mecm_report.php?action=reportUnownedMemberships` (per-entry revision fence,
 * probed-scope replacement, gates and bounds), the reader of the editor and the
 * explicit adoption with its queueing and audit row.
 *
 * The VM wants OS-A and its mission; VirtuSphere owns only the mission rule, so
 * OS-A in MECM is a rule without provenance until somebody adopts it.
 */
final class MecmUnownedRulesWireTest extends TestCase
{
    use ClientIpAllowlist;

    private mysqli $db;
    private string $mission;
    private int $missionId;
    private int $vmId;
    private int $userId;

    protected function setUp(): void
    {
        $health = @file_get_contents(virtusphere_test_base_url() . '/portal/health.php');
        if ($health === false) {
            self::markTestSkipped('VirtuSphere test stack is not reachable.');
        }
        $this->db = db(true);
        $this->ensureClientIpAllowlisted($this->db);
        $this->mission = 'PHPUNIT-UNOWNED-' . bin2hex(random_bytes(4));
        $this->userId = (int) repo_scalar($this->db, 'SELECT id FROM deploy_users ORDER BY id LIMIT 1');
        self::assertGreaterThan(0, $this->userId);
        repo_execute($this->db, "INSERT INTO deploy_missions (mission_name, mission_status, hypervisor_datacenter, hypervisor_datastorage, wds_vlan) VALUES (?, 'active', 'DC1', 'DS1', 'WDS')", 's', [$this->mission]);
        $this->missionId = (int) $this->db->insert_id;
        repo_execute($this->db,
            "INSERT INTO deploy_vms (mission_id, vm_name, vm_hostname, vm_os, mecm_id, mecm_rollout_revision, mecm_sync_state, updated) VALUES (?, ?, ?, 'OS-A', '16777001', 3, 'registered', 0)",
            'iss', [$this->missionId, $this->mission . '-VM', 'PHPUNITUNOWNED']);
        $this->vmId = (int) $this->db->insert_id;
        repo_execute($this->db, "INSERT INTO deploy_vm_mecm_rules (vm_id, collection_id, collection_name, collection_type, origin, actor) VALUES (?, 'VSM00001', ?, 'mission', 'created', 'phpunit')", 'is', [$this->vmId, $this->mission]);
    }

    protected function tearDown(): void
    {
        if (isset($this->missionId)) {
            repo_execute($this->db, 'DELETE FROM deploy_logs WHERE object_type = ? AND object_id = ?', 'ss', ['vm', (string) $this->vmId]);
            repo_execute($this->db, 'DELETE FROM deploy_missions WHERE id = ?', 'i', [$this->missionId]);
        }
        $this->restoreClientIpAllowlistIfTouched();
    }

    public function testAReportLandsAndTheEditorReaderShowsTheRule(): void
    {
        $run = $this->runId();
        [$status, $body] = $this->post($this->report($run, [$this->entry(3, ['VSM00001', 'VSO00001'], [['VSO00001', 'OS-A', 'os']])]));

        self::assertSame(200, $status, $body);
        self::assertSame(['success' => true, 'schema_version' => 1, 'run_id' => $run, 'accepted' => 1, 'stale' => 0, 'unknown_vm' => 0], $this->json($body));
        $rows = repo_mecm_unowned_for_vm($this->db, $this->vmId);
        self::assertCount(1, $rows);
        self::assertSame(['VSO00001', 'OS-A', 'os'], [$rows[0]['collection_id'], $rows[0]['collection_name'], $rows[0]['collection_type']]);
        self::assertSame(0, (int) repo_scalar($this->db, 'SELECT updated FROM deploy_vms WHERE id = ?', 'i', [$this->vmId]), 'display data never writes deploy_vms');
        self::assertSame(1, $this->ownedCount(), 'nothing is adopted by a report');
    }

    /** ADR-0043 per entry: an older and a newer revision and a deleted VM are counted, never 409. */
    public function testTheFenceCountsStaleAndUnknownEntriesAndWritesNothingForThem(): void
    {
        [$status, $body] = $this->post($this->report($this->runId(), [
            $this->entry(2, ['VSO00001'], [['VSO00001', 'OS-A', 'os']]),
            ['vm_id' => 2147483000, 'rollout_revision' => 1, 'probed' => [], 'unowned' => []],
        ]));
        self::assertSame(200, $status, $body);
        $answer = $this->json($body);
        self::assertSame([0, 1, 1], [$answer['accepted'], $answer['stale'], $answer['unknown_vm']]);

        [, $body] = $this->post($this->report($this->runId(), [$this->entry(4, ['VSO00001'], [['VSO00001', 'OS-A', 'os']])]));
        self::assertSame(1, $this->json($body)['stale'], 'a future revision is refused as firmly as an old one');
        self::assertSame(0, $this->rowCount());
    }

    /** The writer itself holds the fence; the endpoint adds nothing to it. */
    public function testTheWriterCountsAnOtherRevisionStaleAndAVanishedVmUnknown(): void
    {
        $this->observe([['VSP00001', 'Package-1', 'package']]);
        $result = repo_mecm_unowned_record($this->db, ['run_id' => $this->runId(), 'entries' => [
            $this->entry(2, ['VSO00001', 'VSP00001'], [['VSO00001', 'OS-A', 'os']]),
            $this->entry(4, ['VSO00001', 'VSP00001'], [['VSO00001', 'OS-A', 'os']]),
            ['vm_id' => 2147483000, 'rollout_revision' => 1, 'probed' => ['VSO00001'], 'unowned' => [['collection_id' => 'VSO00001', 'collection_name' => 'OS-A', 'type' => 'os']]],
        ]]);

        self::assertSame(['accepted' => 0, 'stale' => 2, 'unknown_vm' => 1], $result);
        self::assertSame(['VSP00001'], array_column(repo_mecm_unowned_for_vm($this->db, $this->vmId), 'collection_id'), 'a stale entry neither replaces nor purges the current observation');
        self::assertSame(1, $this->rowCount());
        self::assertSame(0, (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_vm_mecm_unowned_rules WHERE vm_id = 2147483000'));
    }

    public function testAProbedRuleThatIsNoLongerUnownedGoesAndAnUnprobedOneStays(): void
    {
        $this->post($this->report($this->runId(), [$this->entry(3, ['VSO00001', 'VSP00001'], [['VSO00001', 'OS-A', 'os'], ['VSP00001', 'Old package', 'package']])]));
        self::assertSame(2, $this->rowCount());

        [, $body] = $this->post($this->report($this->runId(), [$this->entry(3, ['VSO00001'], [])]));
        self::assertSame(1, $this->json($body)['accepted']);
        $rows = repo_mecm_unowned_for_vm($this->db, $this->vmId);
        self::assertSame(['VSP00001'], array_column($rows, 'collection_id'), 'the leftover of a collection no longer probed stays visible (K8-4)');
    }

    public function testAResetHidesTheRowAndTheNextReportPurgesTheOldRevision(): void
    {
        $this->post($this->report($this->runId(), [$this->entry(3, ['VSO00001'], [['VSO00001', 'OS-A', 'os']])]));
        repo_execute($this->db, 'UPDATE deploy_vms SET mecm_rollout_revision = 4 WHERE id = ?', 'i', [$this->vmId]);

        self::assertSame([], repo_mecm_unowned_for_vm($this->db, $this->vmId), 'a rule of revision 3 belongs to the old device');
        $this->post($this->report($this->runId(), [$this->entry(4, [], [])]));
        self::assertSame(0, $this->rowCount());
    }

    public function testTheReaderHidesARuleThatHasProvenanceByNow(): void
    {
        $this->post($this->report($this->runId(), [$this->entry(3, ['VSO00001'], [['VSO00001', 'OS-A', 'os']])]));
        repo_execute($this->db, "INSERT INTO deploy_vm_mecm_rules (vm_id, collection_id, collection_name, collection_type, origin, actor) VALUES (?, 'VSO00001', 'OS-A', 'os', 'created', 'phpunit')", 'i', [$this->vmId]);

        self::assertSame([], repo_mecm_unowned_for_vm($this->db, $this->vmId));
    }

    public function testDeletingTheVmCascadesItsObservations(): void
    {
        $this->post($this->report($this->runId(), [$this->entry(3, ['VSO00001'], [['VSO00001', 'OS-A', 'os']])]));
        repo_execute($this->db, 'DELETE FROM deploy_vms WHERE id = ?', 'i', [$this->vmId]);
        self::assertSame(0, $this->rowCount());
    }

    /** @return iterable<string, array{0: array<string,mixed>, 1: string}> */
    public static function refusals(): iterable
    {
        yield 'rule outside the probed set' => [['probed' => ['VSO00001'], 'unowned' => [['collection_id' => 'VSX00001', 'collection_name' => 'X', 'type' => 'os']]], 'unowned_not_probed'];
        yield 'numeric string revision' => [['rollout_revision' => '3'], 'invalid_rollout_revision'];
        yield 'unknown type' => [['probed' => ['VSO00001'], 'unowned' => [['collection_id' => 'VSO00001', 'collection_name' => 'OS-A', 'type' => 'driver']]], 'invalid_rule'];
        yield 'unknown field' => [['owned' => []], 'invalid_entry'];
    }

    /** @param array<string,mixed> $override */
    #[\PHPUnit\Framework\Attributes\DataProvider('refusals')]
    public function testAValidationRefusalWritesNothing(array $override, string $token): void
    {
        $entry = array_merge($this->entry(3, ['VSO00001'], [['VSO00001', 'OS-A', 'os']]), $override);
        [$status, $body] = $this->post($this->report($this->runId(), [$this->entry(3, ['VSO00001'], [['VSO00001', 'OS-A', 'os']]), $entry]));

        self::assertSame(400, $status, $body);
        self::assertSame(['error' => $token], $this->json($body));
        self::assertSame(0, $this->rowCount(), 'the whole report is refused before anything is written');
    }

    public function testTheActionUsesItsOwnByteBound(): void
    {
        $payload = $this->report($this->runId(), []) + ['padding' => str_repeat('x', VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_BODY_BYTES)];
        [$status] = $this->post($payload);
        self::assertSame(413, $status);
    }

    public function testTheActionRequiresTheIpAllowlist(): void
    {
        $this->ensureClientIpNotAllowlisted($this->db);
        [$status] = $this->post($this->report($this->runId(), [$this->entry(3, ['VSO00001'], [['VSO00001', 'OS-A', 'os']])]));
        self::assertSame(403, $status);
        self::assertSame(0, $this->rowCount());
    }

    public function testTheActionRequiresTheReportTokenWhenOneIsConfigured(): void
    {
        require_once dirname(__DIR__, 2) . '/lib/repo/settings.php';
        $key = VIRTUSPHERE_SETTING_MACHINE_REPORT_TOKEN_HASH;
        $previous = repo_setting_value($this->db, $key, '');
        repo_set_setting($this->db, $key, hash('sha256', 'phpunit-unowned-token'));
        try {
            $payload = $this->report($this->runId(), [$this->entry(3, ['VSO00001'], [['VSO00001', 'OS-A', 'os']])]);
            [$status] = $this->post($payload);
            self::assertSame(401, $status, 'reportUnownedMemberships must require the report token when configured');
            self::assertSame(0, $this->rowCount());

            [$status, $body] = $this->post($payload, 'phpunit-unowned-token');
            self::assertSame(200, $status, $body);
            self::assertSame(1, $this->json($body)['accepted']);
        } finally {
            repo_set_setting($this->db, $key, $previous);
        }
    }

    public function testAdoptingAWantedRuleWritesProvenanceAndLeavesNothingPending(): void
    {
        $this->observe([['VSO00001', 'OS-A', 'os']]);
        self::assertNotSame([], mecm_transfer_state($this->db, $this->missionId, $this->vmId)['plan']['add'], 'before: the portal plan would add OS-A');

        $result = vm_mecm_unowned_adopt($this->db, $this->missionId, $this->vmId, 'VSO00001', $this->userId);

        self::assertSame(['collection_name' => 'OS-A', 'removed' => false, 'queued' => false], $result);
        $owned = repo_fetch_one($this->db, "SELECT origin, actor, collection_name, collection_type FROM deploy_vm_mecm_rules WHERE vm_id = ? AND collection_id = 'VSO00001'", 'i', [$this->vmId]);
        self::assertSame(['origin' => 'explicitly_adopted', 'actor' => 'user:' . $this->userId, 'collection_name' => 'OS-A', 'collection_type' => 'os'], $owned);
        self::assertSame(0, $this->rowCount(), 'the observation leaves with the adoption');
        self::assertSame([], mecm_transfer_state($this->db, $this->missionId, $this->vmId)['plan']['add']);
        self::assertSame(0, (int) repo_scalar($this->db, 'SELECT updated FROM deploy_vms WHERE id = ?', 'i', [$this->vmId]));
        self::assertSame(1, $this->auditRows(VIRTUSPHERE_VM_MECM_ACTION_RULE_ADOPTED));
    }

    public function testAdoptingARuleThatIsNoLongerWantedQueuesItsRemoval(): void
    {
        $this->observe([['VSO00001', 'OS-A', 'os'], ['VSO00002', 'OS-OLD', 'os']]);

        $result = vm_mecm_unowned_adopt($this->db, $this->missionId, $this->vmId, 'VSO00002', $this->userId);

        self::assertSame(['collection_name' => 'OS-OLD', 'removed' => true, 'queued' => true], $result);
        self::assertSame(1, (int) repo_scalar($this->db, 'SELECT updated FROM deploy_vms WHERE id = ?', 'i', [$this->vmId]), 'the next sync removes it (K8-2)');
        self::assertSame(['OS-OLD'], array_column(mecm_transfer_state($this->db, $this->missionId, $this->vmId)['plan']['remove'], 'collection_name'));
        self::assertSame(['VSO00001'], array_column(repo_mecm_unowned_for_vm($this->db, $this->vmId), 'collection_id'));
    }

    /** @return iterable<string, array{0: string, 1: string}> */
    public static function adoptionRefusals(): iterable
    {
        yield 'not observed' => ['VSX00009', VIRTUSPHERE_MECM_ADOPT_REFUSED_NOT_OBSERVED];
        yield 'other spelling of the ID' => ['vso00001', VIRTUSPHERE_MECM_ADOPT_REFUSED_NOT_OBSERVED];
        yield 'already owned' => ['VSM00001', VIRTUSPHERE_MECM_ADOPT_REFUSED_ALREADY_OWNED];
    }

    #[\PHPUnit\Framework\Attributes\DataProvider('adoptionRefusals')]
    public function testAnAdoptionIsRefusedWithAClosedReasonAndWritesNothing(string $collectionId, string $reason): void
    {
        $this->observe([['VSO00001', 'OS-A', 'os'], ['VSM00001', $this->mission, 'mission']]);
        $before = $this->ownedCount();

        try {
            vm_mecm_unowned_adopt($this->db, $this->missionId, $this->vmId, $collectionId, $this->userId);
            self::fail('the adoption must be refused');
        } catch (MecmUnownedRuleAdoptRefused $refused) {
            self::assertSame($reason, $refused->reasonCode());
        }
        self::assertSame($before, $this->ownedCount());
        self::assertSame(0, $this->auditRows(VIRTUSPHERE_VM_MECM_ACTION_RULE_ADOPTED));
    }

    public function testAnObservationOfAnOldRevisionCannotBeAdopted(): void
    {
        $this->observe([['VSO00001', 'OS-A', 'os']]);
        repo_execute($this->db, 'UPDATE deploy_vms SET mecm_rollout_revision = 4 WHERE id = ?', 'i', [$this->vmId]);

        $this->expectException(MecmUnownedRuleAdoptRefused::class);
        vm_mecm_unowned_adopt($this->db, $this->missionId, $this->vmId, 'VSO00001', $this->userId);
    }

    public function testAnAdoptionInAnotherMissionFindsNoVm(): void
    {
        $this->observe([['VSO00001', 'OS-A', 'os']]);
        try {
            repo_mecm_unowned_rule_adopt($this->db, $this->missionId + 100000, $this->vmId, 'VSO00001', 'user:' . $this->userId);
            self::fail('the adoption must be refused');
        } catch (MecmUnownedRuleAdoptRefused $refused) {
            self::assertSame(VIRTUSPHERE_MECM_ADOPT_REFUSED_VM_MISSING, $refused->reasonCode());
        }
        self::assertSame(1, $this->rowCount());
    }

    /** @param list<array{0:string,1:string,2:string}> $rules */
    private function observe(array $rules): void
    {
        $ids = array_map(static fn (array $rule): string => $rule[0], $rules);
        $result = repo_mecm_unowned_record($this->db, ['run_id' => $this->runId(), 'entries' => [$this->entry(3, $ids, $rules)]]);
        self::assertSame(1, $result['accepted']);
    }

    /**
     * @param list<string> $probed
     * @param list<array{0:string,1:string,2:string}> $unowned
     * @return array<string,mixed>
     */
    private function entry(int $revision, array $probed, array $unowned): array
    {
        return [
            'vm_id' => $this->vmId,
            'rollout_revision' => $revision,
            'probed' => $probed,
            'unowned' => array_map(static fn (array $rule): array => ['collection_id' => $rule[0], 'collection_name' => $rule[1], 'type' => $rule[2]], $unowned),
        ];
    }

    /**
     * @param list<array<string,mixed>> $entries
     * @return array<string,mixed>
     */
    private function report(string $runId, array $entries): array
    {
        return ['schema_version' => 1, 'run_id' => $runId, 'entries' => $entries];
    }

    private function runId(): string
    {
        return bin2hex(random_bytes(16));
    }

    private function rowCount(): int
    {
        return (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_vm_mecm_unowned_rules WHERE vm_id = ?', 'i', [$this->vmId]);
    }

    private function ownedCount(): int
    {
        return (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_vm_mecm_rules WHERE vm_id = ?', 'i', [$this->vmId]);
    }

    private function auditRows(string $action): int
    {
        return (int) repo_scalar(
            $this->db,
            "SELECT COUNT(*) FROM deploy_logs WHERE object_type = 'vm' AND object_id = ? AND event_code = ? AND JSON_UNQUOTE(JSON_EXTRACT(context_json, '$.action')) = ?",
            'sss',
            [(string) $this->vmId, VIRTUSPHERE_AUDIT_EVENT_VM_MECM_CHANGED, $action]
        );
    }

    /** @return array<string,mixed> */
    private function json(string $body): array
    {
        $data = json_decode($body, true, 16, JSON_THROW_ON_ERROR);
        self::assertIsArray($data);

        return $data;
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
        $body = file_get_contents(virtusphere_test_base_url() . '/mecm_report.php?action=reportUnownedMemberships', false, $context);
        self::assertIsString($body);
        $status = 0;
        foreach ($http_response_header as $header) {
            if (preg_match('/^HTTP\/\S+\s+(\d{3})/', $header, $match) === 1) {
                $status = (int) $match[1];
                break;
            }
        }

        return [$status, $body];
    }
}
