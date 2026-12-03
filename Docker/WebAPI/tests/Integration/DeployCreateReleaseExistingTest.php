<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/db.php';
require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/repo/deploy_jobs.php';
require_once dirname(__DIR__, 2) . '/lib/repo/deploy_create_results.php';
require_once dirname(__DIR__, 2) . '/lib/repo/deploy_create_identity.php';
require_once dirname(__DIR__, 2) . '/lib/repo/deploy_create_fence.php';
require_once dirname(__DIR__, 2) . '/lib/repo/deploy_create_release_existing_unit.php';
require_once dirname(__DIR__, 2) . '/lib/repo/deploy_job_retry.php';
require_once dirname(__DIR__, 2) . '/lib/repo/vm_identity.php';
require_once dirname(__DIR__, 2) . '/lib/deploy_create_release_existing.php';
require_once dirname(__DIR__, 2) . '/lib/deploy_log_create_release.php';

/**
 * The release of an unresolved create unit as existing (AU5) against a real
 * MySQL server: the two cases, every refusal of the closed list, the shared
 * refusals, what the write does and does not touch, and what a retry sees
 * afterwards. Numbers in the test names refer to section 11 of the AU5 draft.
 */
final class DeployCreateReleaseExistingTest extends TestCase
{
    private const LIVE_UUID = '5001aa00-0000-4000-8000-00000000au51';
    private const LIVE_MOID = 'vm-501';
    private const FLASH_MARKER = '@@phpunit-flash@@';

    private mysqli $db;
    private string $prefix;
    private int $missionId;
    private int $otherMissionId = 0;
    private int $userId;
    private int $esxiId;
    private int $ansibleId;

    protected function setUp(): void
    {
        try {
            $this->db = db(true);
        } catch (Throwable $exception) {
            self::markTestSkipped('Database is not reachable: ' . $exception->getMessage());
        }
        $this->prefix = 'phpunit_au5_' . bin2hex(random_bytes(4));
        $this->userId = (int) repo_scalar($this->db, 'SELECT id FROM deploy_users ORDER BY id LIMIT 1');
        $this->esxiId = $this->insertCredential(VIRTUSPHERE_CREDENTIAL_TYPE_ESXI, 443);
        $this->ansibleId = $this->insertCredential(VIRTUSPHERE_CREDENTIAL_TYPE_ANSIBLE, 22);
        $this->missionId = $this->insertMission('_mission');
    }

    protected function tearDown(): void
    {
        if (!isset($this->db)) {
            return;
        }
        foreach ([$this->missionId, $this->otherMissionId] as $missionId) {
            if ($missionId > 0) {
                repo_execute($this->db, 'DELETE FROM deploy_missions WHERE id = ?', 'i', [$missionId]);
            }
        }
        foreach ([$this->esxiId, $this->ansibleId] as $credentialId) {
            repo_execute($this->db, 'DELETE FROM deploy_esxi_inventory WHERE credential_id = ?', 'i', [$credentialId]);
            repo_execute($this->db, 'DELETE FROM deploy_esxi_inventory_state WHERE credential_id = ?', 'i', [$credentialId]);
            repo_execute($this->db, 'DELETE FROM deploy_credentials WHERE id = ?', 'i', [$credentialId]);
        }
    }

    // --- Decision -----------------------------------------------------------

    public function test01BoundCaseIsEligible(): void
    {
        [$jobId] = $this->boundUnit();
        $this->freshInventory(self::LIVE_UUID);

        $decision = deploy_create_release_existing_blockers($this->db, $jobId, 1);
        self::assertTrue($decision['eligible'], implode(',', $decision['blockers']));
        self::assertSame(VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_BOUND, $decision['case']);
    }

    public function test02NewCaseIsEligibleWithAnAsyncJobId(): void
    {
        [$jobId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);

        $decision = deploy_create_release_existing_blockers($this->db, $jobId, 1);
        self::assertTrue($decision['eligible'], implode(',', $decision['blockers']));
        self::assertSame(VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW, $decision['case']);
    }

    public function test02NewCaseIsEligibleWithOnlyTheLaunchIntent(): void
    {
        [$jobId] = $this->unit(['async_jid' => '', 'intent' => true]);
        $this->freshInventory(self::LIVE_UUID);

        $decision = deploy_create_release_existing_blockers($this->db, $jobId, 1);
        self::assertTrue($decision['eligible'], implode(',', $decision['blockers']));
        self::assertSame(VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW, $decision['case']);
    }

    /** @return iterable<string, array{string}> */
    public static function blockerCodes(): iterable
    {
        foreach (VIRTUSPHERE_CREATE_RELEASE_EXISTING_BLOCKERS as $code) {
            yield $code => [$code];
        }
    }

    /** 3: each reason of the closed list, produced alone. */
    #[DataProvider('blockerCodes')]
    public function test03EachReasonIsProducedAlone(string $code): void
    {
        $jobId = match ($code) {
            'existing_vm_not_in_inventory' => $this->arrange(fn () => $this->newUnit(), null),
            'existing_bound_vm_renamed_on_host' => $this->arrange(fn () => $this->boundUnit(), self::LIVE_UUID, $this->prefix . '_ELSEWHERE'),
            'existing_inventory_identity_incomplete' => $this->arrange(fn () => $this->newUnit(), self::LIVE_UUID, null, ''),
            'existing_portal_vm_changed' => $this->arrangeRenamedPortalVm(),
            'existing_stored_uuid_differs' => $this->arrange(fn () => $this->boundUnit(), '5001ffff-0000-4000-8000-000000000000'),
            'existing_evidence_contradictory' => $this->arrange(fn () => $this->unit(['stored' => self::LIVE_UUID, 'existed_before' => 0]), self::LIVE_UUID),
            'existing_launch_not_evidenced' => $this->arrange(fn () => $this->unit(['async_jid' => '', 'intent' => false]), self::LIVE_UUID),
            'existing_uuid_bound_elsewhere' => $this->arrangeBoundElsewhere(),
            default => throw new LogicException('no arrangement for ' . $code),
        };

        $decision = deploy_create_release_existing_blockers($this->db, $jobId, 1);
        self::assertFalse($decision['eligible']);
        self::assertSame([$code], $decision['blockers']);
    }

    public function test03AnUnboundUnitThatFoundTheNameBeforeTheLaunchIsContradictory(): void
    {
        [$jobId] = $this->unit(['existed_before' => 1, 'precheck' => self::LIVE_UUID]);
        $this->freshInventory(self::LIVE_UUID);

        self::assertSame(['existing_evidence_contradictory'], deploy_create_release_existing_blockers($this->db, $jobId, 1)['blockers']);
    }

    public function test03ABoundUnitWithAnotherPrecheckUuidIsContradictory(): void
    {
        [$jobId] = $this->unit(['stored' => self::LIVE_UUID, 'existed_before' => 1, 'precheck' => '5001eeee-0000-4000-8000-000000000000']);
        $this->freshInventory(self::LIVE_UUID);

        self::assertSame(['existing_evidence_contradictory'], deploy_create_release_existing_blockers($this->db, $jobId, 1)['blockers']);
    }

    public function test04TheSharedReasonsRefuseThisReleaseToo(): void
    {
        [$jobId, $vmId] = $this->newUnit();

        $decision = deploy_create_release_existing_blockers($this->db, $jobId, 1);
        self::assertContains('release_inventory_never_succeeded', $decision['blockers']);
        self::assertContains('release_inventory_vm_kind_unanswered', $decision['blockers']);

        $this->writeInventoryState('-1 hour', true);
        $this->writeInventoryRow($this->vmName($vmId), self::LIVE_UUID, self::LIVE_MOID);
        self::assertSame(['release_inventory_stale'], deploy_create_release_existing_blockers($this->db, $jobId, 1)['blockers']);

        $this->writeInventoryState('+2 minutes', false);
        self::assertSame(['release_inventory_vm_kind_unanswered'], deploy_create_release_existing_blockers($this->db, $jobId, 1)['blockers']);

        // Job active and mission busy are reasons of their own.
        $this->writeInventoryState('+2 minutes', true);
        repo_execute($this->db, 'UPDATE deploy_jobs SET status = ? WHERE id = ?', 'si', [VIRTUSPHERE_DEPLOY_STATUS_RUNNING, $jobId]);
        $blockers = deploy_create_release_existing_blockers($this->db, $jobId, 1)['blockers'];
        self::assertContains('release_job_active', $blockers);
        self::assertContains('release_mission_busy', $blockers);
        repo_execute($this->db, 'UPDATE deploy_jobs SET status = ? WHERE id = ?', 'si', [VIRTUSPHERE_DEPLOY_STATUS_PARTIAL, $jobId]);

        // A unit that is no longer unresolved.
        repo_execute($this->db, "UPDATE deploy_create_vm_results SET status = 'failed' WHERE job_id = ?", 'i', [$jobId]);
        self::assertContains('release_unit_not_uncertain', deploy_create_release_existing_blockers($this->db, $jobId, 1)['blockers']);
    }

    public function test04APullInTheSameSecondAsTheUnitStaysStale(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->writeInventoryRow($this->vmName($vmId), self::LIVE_UUID, self::LIVE_MOID);
        $notBefore = (string) repo_scalar(
            $this->db,
            'SELECT GREATEST(j.updated_at, r.updated_at) FROM deploy_jobs j JOIN deploy_create_vm_results r ON r.job_id = j.id WHERE j.id = ?',
            'i',
            [$jobId]
        );
        $this->writeInventoryStateAt($notBefore, true);

        self::assertSame(['release_inventory_stale'], deploy_create_release_existing_blockers($this->db, $jobId, 1)['blockers']);
    }

    public function test05TheSameInventoryNeverAllowsBothReleases(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->writeInventoryState('+2 minutes', true);

        // Name absent: only the not-created release.
        self::assertTrue(deploy_create_release_blockers($this->db, $jobId, 1)['eligible']);
        self::assertFalse(deploy_create_release_existing_blockers($this->db, $jobId, 1)['eligible']);

        // Name present: only the release as existing.
        $this->writeInventoryRow($this->vmName($vmId), self::LIVE_UUID, self::LIVE_MOID);
        self::assertFalse(deploy_create_release_blockers($this->db, $jobId, 1)['eligible']);
        self::assertTrue(deploy_create_release_existing_blockers($this->db, $jobId, 1)['eligible']);
    }

    public function test06ANameThatDiffersOnlyInCaseIsAnotherVm(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->writeInventoryState('+2 minutes', true);
        $this->writeInventoryRow(strtolower($this->vmName($vmId)), self::LIVE_UUID, self::LIVE_MOID);

        self::assertSame(['existing_vm_not_in_inventory'], deploy_create_release_existing_blockers($this->db, $jobId, 1)['blockers']);
    }

    // --- Write ----------------------------------------------------------------

    public function test07BoundCaseWritesResolutionAndTransitionAndLeavesTheVmAlone(): void
    {
        [$jobId, $vmId] = $this->boundUnit();
        $this->freshInventory(self::LIVE_UUID);
        $before = $this->vmIdentity($vmId);
        $logLines = (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_job_logs WHERE job_id = ?', 'i', [$jobId]);

        $outcome = repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, 'Seen on the host.', 'TICKET-5', true, false);
        self::assertTrue($outcome['released']);
        self::assertSame(VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_BOUND, $outcome['case']);

        $row = repo_deploy_create_results($this->db, $jobId)[0];
        self::assertSame(VIRTUSPHERE_CREATE_RESULT_STATUS_FAILED, (string) $row['status']);
        self::assertSame(VIRTUSPHERE_CREATE_ERROR_OPERATOR_RELEASED_EXISTING, (string) $row['error_code']);
        self::assertNull($row['outcome']);
        self::assertNull($row['vm_instance_uuid']);
        self::assertStringNotContainsString('Bound instance UUID', (string) $row['error_detail']);
        self::assertSame($before, $this->vmIdentity($vmId), 'case bound binds nothing');

        $resolution = $this->resolution((int) $outcome['resolution_id']);
        self::assertSame(VIRTUSPHERE_RECOVERY_RESOLUTION_SCOPE_CREATE_UNIT, (string) $resolution['resolution_scope']);
        self::assertSame(VIRTUSPHERE_RECOVERY_RESOLUTION_CONFIRMED_APPLIED, (string) $resolution['resolution_code']);
        self::assertSame((int) $row['id'], (int) $resolution['create_result_id']);
        self::assertSame('Seen on the host.', (string) $resolution['reason']);
        self::assertSame('TICKET-5', (string) $resolution['reference']);
        self::assertSame($logLines, (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_job_logs WHERE job_id = ?', 'i', [$jobId]), 'no line in the terminal job log');

        // A second release finds an established unit.
        $again = repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, 'again', null, true, false);
        self::assertFalse($again['released']);
        self::assertContains('release_unit_not_uncertain', $again['blockers']);
    }

    public function test08NewCaseBindsTheInventoryIdentityAndNothingElse(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        repo_execute($this->db, "INSERT INTO deploy_interfaces (vm_id,ip,subnet,gateway,vlan,mac) VALUES (?,'','','','WDS','00:50:56:aa:bb:01')", 'i', [$vmId]);
        $this->freshInventory(self::LIVE_UUID);
        $generation = $this->reportGeneration($vmId);

        $outcome = repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, 'Ours.', null, true, true);
        self::assertTrue($outcome['released']);
        self::assertSame(VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW, $outcome['case']);

        $vm = $this->vmIdentity($vmId);
        self::assertSame(self::LIVE_UUID, $vm['vm_instance_uuid']);
        self::assertSame(self::LIVE_MOID, $vm['vm_moid']);
        self::assertSame($this->esxiId, (int) $vm['vm_bound_credential_id']);
        self::assertSame('esxi.example.invalid', (string) $vm['vm_bound_esxi_host']);
        self::assertSame($generation, $this->reportGeneration($vmId), 'no report generation rotation');
        self::assertSame('00:50:56:aa:bb:01', (string) repo_scalar($this->db, 'SELECT mac FROM deploy_interfaces WHERE vm_id = ?', 'i', [$vmId]));

        $row = repo_deploy_create_results($this->db, $jobId)[0];
        self::assertSame(VIRTUSPHERE_CREATE_ERROR_OPERATOR_RELEASED_EXISTING, (string) $row['error_code']);
        self::assertStringEndsWith(' Bound instance UUID ' . self::LIVE_UUID . '.', (string) $row['error_detail']);
        self::assertNull($row['vm_instance_uuid'], 'no UUID in the create row of a failed unit');
    }

    public function test09TheLockDecidesAgainAndAChangedInventoryWritesNothing(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);
        self::assertTrue(deploy_create_release_existing_blockers($this->db, $jobId, 1)['eligible']);

        // Between the page and the submit the VM vanished from a newer pull.
        repo_execute($this->db, 'DELETE FROM deploy_esxi_inventory WHERE credential_id = ?', 'i', [$this->esxiId]);
        $outcome = repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, 'Ours.', null, true, true);
        self::assertFalse($outcome['released']);
        self::assertSame(['existing_vm_not_in_inventory'], $outcome['blockers']);
        self::assertSame(VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN, (string) repo_deploy_create_results($this->db, $jobId)[0]['status']);
        self::assertSame(0, $this->resolutionCount($jobId));
        self::assertNull($this->vmIdentity($vmId)['vm_instance_uuid']);
    }

    public function test10StatementsAndReasonAreRequired(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);

        foreach ([['  ', true, true, 'reason'], ['Ours.', false, true, 'recent_tasks_checked'], ['Ours.', true, false, 'own_vm_checked']] as [$reason, $tasks, $own, $field]) {
            try {
                repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, $reason, null, $tasks, $own);
                self::fail($field . ' was not required');
            } catch (ValidationException $exception) {
                self::assertSame([$field], array_keys($exception->errors()));
            }
        }
        self::assertSame(0, $this->resolutionCount($jobId));
        self::assertNull($this->vmIdentity($vmId)['vm_instance_uuid']);
    }

    public function test10TheBindingStatementIsNotRequiredForCaseBound(): void
    {
        [$jobId] = $this->boundUnit();
        $this->freshInventory(self::LIVE_UUID);

        self::assertTrue(repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, 'Ours.', null, true, false)['released']);
    }

    /** 11: the caller's audit row shares the transaction, so its failure undoes everything. */
    public function test11AFailureAfterTheReleaseRollsTheBindingBack(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);

        $refused = null;
        try {
            repo_transaction($this->db, function () use ($jobId): void {
                self::assertTrue(repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, 'Ours.', null, true, true)['released']);
                throw new RuntimeException('audit row refused');
            });
        } catch (RuntimeException $exception) {
            $refused = $exception->getMessage();
        }
        self::assertSame('audit row refused', $refused, 'the outer failure propagates');
        self::assertSame(VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN, (string) repo_deploy_create_results($this->db, $jobId)[0]['status']);
        self::assertSame(0, $this->resolutionCount($jobId));
        self::assertNull($this->vmIdentity($vmId)['vm_instance_uuid']);
    }

    /** 12: the box needs all three permissions; the handler asks for each. */
    public function test12TheBoxNeedsAllThreePermissions(): void
    {
        [$jobId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);
        $job = repo_fetch_one($this->db, 'SELECT * FROM deploy_jobs WHERE id = ?', 'i', [$jobId]);
        self::assertNotNull($job);
        // The form is CSRF-protected; the portal bootstrap normally supplies the session.
        if (session_status() !== PHP_SESSION_ACTIVE) {
            $_SESSION = [];
            session_start();
        }

        ob_start();
        deploy_log_render_create_release($this->db, $job, ['id' => $this->userId, 'role' => VIRTUSPHERE_ROLE_USER]);
        self::assertSame('', trim((string) ob_get_clean()), 'vms.write and deploy.run without system.config');

        ob_start();
        deploy_log_render_create_release($this->db, $job, ['id' => $this->userId, 'role' => VIRTUSPHERE_ROLE_ADMIN]);
        $html = (string) ob_get_clean();
        self::assertStringContainsString('data-create-release="existing"', $html);
        self::assertStringContainsString('value="create_unit_release_existing"', $html);
        self::assertStringContainsString('name="own_vm_checked"', $html);
        self::assertStringNotContainsString('value="create_unit_release"', $html, 'exactly one of the two forms');
    }

    /**
     * 12 (AU5 fix N2): a real POST of the action by a user without
     * `system.config` is refused by the dispatcher before anything is written,
     * and the refusal is audited. The same call by an admin releases (control).
     */
    public function test12AUserWithoutSystemConfigIsRefusedAndNothingIsWritten(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);

        $refused = $this->runHandler(['id' => $this->userId, 'role' => VIRTUSPHERE_ROLE_USER], $this->releasePost($jobId));
        $this->assertRefusedFor('system.config', $refused, $jobId, $vmId);

        $released = $this->runHandler(['id' => $this->userId, 'role' => VIRTUSPHERE_ROLE_ADMIN], $this->releasePost($jobId));
        self::assertSame(0, $released['exit'], $released['stderr'] . $released['stdout']);
        self::assertSame(VIRTUSPHERE_CREATE_ERROR_OPERATOR_RELEASED_EXISTING, (string) repo_deploy_create_results($this->db, $jobId)[0]['error_code']);
        self::assertSame(self::LIVE_UUID, $this->vmIdentity($vmId)['vm_instance_uuid']);
    }

    /**
     * 12 (AU5 fix N2): the handler asks for `deploy.run` itself, after the
     * dispatcher. No role has `system.config` without `deploy.run` and
     * `vms.write` (admin holds `*`), so the handler is called directly with a
     * role that holds none of them: it refuses at `deploy.run`, writes nothing.
     * `vms.write` cannot be withheld alone in this role model; its check is
     * asserted on the handler's source below.
     */
    public function test12TheHandlerRefusesWithoutDeployRunAndWritesNothing(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);

        $refused = $this->runHandler(['id' => $this->userId, 'role' => 'phpunit_no_permissions'], $this->releasePost($jobId), 'handler');
        $this->assertRefusedFor('deploy.run', $refused, $jobId, $vmId);

        $source = (string) file_get_contents(dirname(__DIR__, 2) . '/lib/deploy_recovery_actions.php');
        $handler = substr($source, (int) strpos($source, 'function deploy_handle_create_unit_release_existing('));
        self::assertStringContainsString("foreach (['deploy.run', 'vms.write'] as \$permission)", $handler);
    }

    /**
     * 11 (AU5 fix N2): the handler itself, not a test-made outer transaction,
     * keeps release, binding and audit row together. Its audit insert is held
     * by a gap lock of a second session until it times out: nothing stays,
     * no binding either. Once the lock is gone the same POST releases.
     * Since AU15 the lock-wait timeout (1205) ends as the refusal of a
     * concurrent change on the job log, not as an unexpected error.
     */
    public function test11TheHandlerLeavesNothingWhenItsAuditRowFails(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);
        $admin = ['id' => $this->userId, 'role' => VIRTUSPHERE_ROLE_ADMIN];

        $second = $this->secondConnection();
        try {
            $second->begin_transaction();
            $last = (int) repo_scalar($second, 'SELECT COALESCE(MAX(id), 0) FROM deploy_logs');
            // Next-key lock up to the supremum: every new audit row waits.
            $gap = $second->prepare('SELECT id FROM deploy_logs WHERE id > ? FOR UPDATE');
            $gap->bind_param('i', $last);
            $gap->execute();
            $gap->get_result()->fetch_all();
            $failed = $this->runHandler($admin, $this->releasePost($jobId));
        } finally {
            $second->rollback();
            $second->close();
        }
        self::assertSame(0, $failed['exit'], 'the lock-wait timeout ends as a refusal: ' . $failed['stderr'] . $failed['stdout']);
        $this->assertLockConflictRefusal($failed, 1205, $jobId);
        self::assertSame(VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN, (string) repo_deploy_create_results($this->db, $jobId)[0]['status']);
        self::assertSame(0, $this->resolutionCount($jobId));
        self::assertNull($this->vmIdentity($vmId)['vm_instance_uuid'], 'no binding without its audit row');

        $released = $this->runHandler($admin, $this->releasePost($jobId));
        self::assertSame(0, $released['exit'], $released['stderr'] . $released['stdout']);
        self::assertSame(1, $this->resolutionCount($jobId));
        self::assertSame(self::LIVE_UUID, $this->vmIdentity($vmId)['vm_instance_uuid']);
    }

    // --- Concurrency (AU5 fix N1) ---------------------------------------------

    /** 18: under the lock, the search for another carrier holds what it read. */
    public function test18TheLockedSearchForAnotherCarrierHoldsTheOtherVms(): void
    {
        [$jobId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);
        $this->otherMissionId = $this->insertMission('_other');
        $other = $this->insertVm($this->otherMissionId, 'BETA');

        $second = $this->secondConnection();
        try {
            repo_transaction($this->db, function () use ($jobId, $other, $second): void {
                $decision = deploy_create_release_existing_blockers($this->db, $jobId, 1, true);
                self::assertSame(VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW, $decision['case']);
                try {
                    repo_execute($second, 'UPDATE deploy_vms SET vm_instance_uuid = ? WHERE id = ?', 'si', [self::LIVE_UUID, $other]);
                    self::fail('A concurrent binding must wait for the release transaction.');
                } catch (mysqli_sql_exception $error) {
                    self::assertSame(1205, $error->getCode(), 'Require actual MySQL lock-wait evidence, not another failure.');
                }
            });
        } finally {
            $second->close();
        }
        self::assertNull($this->vmIdentity($other)['vm_instance_uuid']);
    }

    /**
     * 18: a binding committed after the transaction's snapshot was taken is
     * seen by the locked search: the release refuses instead of binding twice.
     */
    public function test18ABindingCommittedAfterTheSnapshotRefusesTheRelease(): void
    {
        [$jobId, $vmId, $other] = $this->unitWithLateCarrier();

        $outcome = repo_transaction($this->db, function () use ($jobId, $other): array {
            $this->commitCarrierAfterSnapshot($other);

            return repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, 'Ours.', null, true, true);
        });

        self::assertFalse($outcome['released']);
        self::assertSame(['existing_uuid_bound_elsewhere'], $outcome['blockers']);
        self::assertNull($this->vmIdentity($vmId)['vm_instance_uuid']);
    }

    /**
     * 18: whichever guard sees it, the search under the lock or the re-count
     * after the write, one instance UUID never ends up on two portal VMs.
     */
    public function test18OneInstanceUuidIsNeverCommittedOnTwoPortalVms(): void
    {
        [$jobId, $vmId, $other] = $this->unitWithLateCarrier();

        try {
            repo_transaction($this->db, function () use ($jobId, $other): void {
                $this->commitCarrierAfterSnapshot($other);
                repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, 'Ours.', null, true, true);
            });
        } catch (RuntimeException $exception) {
            self::assertStringContainsString('would be bound to 2 portal VMs', $exception->getMessage());
        }

        self::assertSame(1, (int) repo_scalar(
            $this->db,
            'SELECT COUNT(*) FROM deploy_vms WHERE LOWER(TRIM(vm_instance_uuid)) = LOWER(?)',
            's',
            [self::LIVE_UUID]
        ));
        self::assertNull($this->vmIdentity($vmId)['vm_instance_uuid']);
        self::assertSame(VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN, (string) repo_deploy_create_results($this->db, $jobId)[0]['status']);
        self::assertSame(0, $this->resolutionCount($jobId));
    }

    /**
     * 18 (AU15, AU5 review F2): the check after the binding wants exactly one
     * carrier of the UUID. None (a binding that hit no row) throws as two do;
     * casing and surrounding blanks do not make another identity.
     */
    public function test18TheCheckAfterTheBindingWantsExactlyOneCarrier(): void
    {
        $vmId = $this->insertVm($this->missionId, 'ALPHA');
        $this->otherMissionId = $this->insertMission('_other');
        $other = $this->insertVm($this->otherMissionId, 'BETA');

        foreach ([0 => null, 1 => $vmId, 2 => $other] as $expected => $carrier) {
            if ($carrier !== null) {
                $stored = $expected === 2 ? ' ' . strtoupper(self::LIVE_UUID) . ' ' : self::LIVE_UUID;
                repo_execute($this->db, 'UPDATE deploy_vms SET vm_instance_uuid = ? WHERE id = ?', 'si', [$stored, $carrier]);
            }
            $thrown = 'no exception';
            try {
                repo_deploy_create_release_existing_assert_sole($this->db, self::LIVE_UUID);
            } catch (RuntimeException $exception) {
                $thrown = $exception->getMessage();
            }
            if ($expected === 1) {
                self::assertSame('no exception', $thrown, 'exactly one carrier passes');
            } else {
                self::assertStringContainsString('would be bound to ' . $expected . ' portal VMs', $thrown, $expected . ' carriers');
            }
        }
    }

    /**
     * 19 (AU15, AU5 review F1): a release of case `new` holds its own VM row and
     * then share-locks every row of deploy_vms. Another such release in another
     * mission, with another instance UUID, does the same in the other order of
     * rows: MySQL breaks the cycle (1213) and rolls back the lighter one. When
     * that is the portal request, the operator gets a refusal on the job log
     * instead of an unexpected error, nothing is written, and the same POST
     * then releases.
     */
    public function test19ADeadlockWithAReleaseInAnotherMissionRefusesAndWritesNothing(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);
        $this->otherMissionId = $this->insertMission('_other');
        $other = $this->insertVm($this->otherMissionId, 'BETA');
        $admin = ['id' => $this->userId, 'role' => VIRTUSPHERE_ROLE_ADMIN];

        $second = $this->secondConnection();
        $probe = $this->secondConnection();
        $second->query('SET SESSION innodb_lock_wait_timeout = 10');
        try {
            $second->begin_transaction();
            // The other release up to its own VM row: mission, then VM, as the decision locks.
            repo_fetch_one($second, 'SELECT id FROM deploy_missions WHERE id = ? FOR UPDATE', 'i', [$this->otherMissionId]);
            repo_fetch_one($second, 'SELECT id FROM deploy_vms WHERE id = ? FOR UPDATE', 'i', [$other]);
            // InnoDB rolls back the transaction that changed fewer rows. These
            // rows (rolled back below) make the portal request the lighter one.
            for ($row = 0; $row < 50; $row++) {
                $name = strtoupper($this->prefix . '_W' . $row);
                repo_execute($second, 'INSERT INTO deploy_vms (mission_id, vm_name, vm_hostname) VALUES (?, ?, ?)', 'iss', [$this->otherMissionId, $name, $name]);
            }
            $started = $this->startHandler($admin, $this->releasePost($jobId), 'post', 10);
            $this->awaitRowLockedElsewhere($probe, $vmId);
            // The other release's search for its own, different UUID reaches the
            // portal request's VM row: the cycle closes here.
            self::assertFalse(deploy_create_release_existing_uuid_bound_elsewhere($second, '5001bb00-0000-4000-8000-0000000au519', $other, true));
            $run = $this->finishHandler($started);
        } finally {
            $second->rollback();
            $second->close();
            $probe->close();
        }

        self::assertSame(0, $run['exit'], $run['stderr'] . $run['stdout']);
        $this->assertLockConflictRefusal($run, 1213, $jobId);
        self::assertSame(VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN, (string) repo_deploy_create_results($this->db, $jobId)[0]['status']);
        self::assertSame(0, $this->resolutionCount($jobId));
        self::assertNull($this->vmIdentity($vmId)['vm_instance_uuid'], 'no binding after the deadlock');
        self::assertSame(0, (int) repo_scalar(
            $this->db,
            'SELECT COUNT(*) FROM deploy_logs WHERE id > ? AND event_code = ? AND object_id = ?',
            'iss',
            [$run['since'], VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CREATE_RELEASED_EXISTING, (string) $jobId]
        ), 'the audit row rolled back with the release');

        $released = $this->runHandler($admin, $this->releasePost($jobId), 'post');
        self::assertSame(0, $released['exit'], $released['stderr'] . $released['stdout']);
        self::assertSame('success', (string) ($released['flash'][0]['type'] ?? ''), json_encode($released['flash']) ?: '');
        self::assertSame(1, $this->resolutionCount($jobId));
        self::assertSame(self::LIVE_UUID, $this->vmIdentity($vmId)['vm_instance_uuid']);
    }

    /**
     * 19 (AU15 fix N1): only a lock conflict is reported as "nothing changed".
     * Any other database error keeps its unknown outcome (a lost connection at
     * COMMIT may have committed) and ends in the page's catch-all with the
     * correlation id. Here the resolution names an actor that does not exist
     * (foreign key, 1452): nothing is written either.
     */
    public function test19AnotherDatabaseErrorIsNotReportedAsALockConflict(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);
        $missing = (int) repo_scalar($this->db, 'SELECT COALESCE(MAX(id), 0) + 1000 FROM deploy_users');

        $run = $this->runHandler(['id' => $missing, 'role' => VIRTUSPHERE_ROLE_ADMIN], $this->releasePost($jobId), 'post');

        self::assertSame(0, $run['exit'], $run['stderr'] . $run['stdout']);
        $this->assertUnexpectedError($run);
        self::assertSame(VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN, (string) repo_deploy_create_results($this->db, $jobId)[0]['status']);
        self::assertSame(0, $this->resolutionCount($jobId));
        self::assertNull($this->vmIdentity($vmId)['vm_instance_uuid']);
    }

    /**
     * AU15 fix N2: a blocked retry says so and leads to the retry help, in
     * the message after the POST and in the job list.
     */
    public function test20ABlockedRetryLinksTheRetryHelp(): void
    {
        [$jobId] = $this->newUnit();
        $admin = ['id' => $this->userId, 'role' => VIRTUSPHERE_ROLE_ADMIN];

        $run = $this->runHandler($admin, ['job_id' => (string) $jobId], 'retry');
        self::assertSame(0, $run['exit'], $run['stderr'] . $run['stdout']);
        $shown = json_encode($run['flash']) . ' ' . $run['stderr'];
        self::assertCount(1, $run['flash'], $shown);
        self::assertSame('error', (string) ($run['flash'][0]['type'] ?? ''), $shown);
        self::assertSame(__t('deploy.retry_blocked'), (string) ($run['flash'][0]['message'] ?? ''), $shown);
        self::assertSame(
            ['url' => 'help.php#help-deploy-retry', 'label' => __t('help.link_deploy_retry')],
            $run['flash'][0]['action'] ?? null,
            $shown
        );
        self::assertSame(1, (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_jobs WHERE mission_id = ?', 'i', [$this->missionId]), 'no new job');

        // The job list, as deploy.php renders it for this mission. The view
        // model reads the form state, which the portal bootstrap keeps in the session.
        require_once dirname(__DIR__, 2) . '/lib/deploy_view_model.php';
        if (session_status() !== PHP_SESSION_ACTIVE) {
            $_SESSION = [];
            session_start();
        }
        $html = (function (mysqli $connection, int $missionId): string {
            extract(deploy_build_view_model($connection, $missionId), EXTR_SKIP);
            ob_start();
            require dirname(__DIR__, 2) . '/lib/deploy_jobs_panel.php';

            return (string) ob_get_clean();
        })($this->db, $this->missionId);
        self::assertSame(1, preg_match('~<tr>\s*<td>' . $jobId . '</td>.*?</tr>~s', $html, $row), 'the job row is rendered');
        self::assertStringContainsString(h(__t('deploy.retry_blocked_short')), $row[0]);
        self::assertMatchesRegularExpression(
            '~<a href="help\.php#help-deploy-retry" data-deploy-help="retry">' . preg_quote(h(__t('help.link_deploy_retry')), '~') . '</a>~',
            $row[0]
        );
    }

    // --- Consequences ---------------------------------------------------------

    /** 14: after the release, a retry is no longer blocked by this unit. */
    public function test14TheReleaseLiftsTheRetryBlockAndTheIdentityConflict(): void
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);
        $codes = static fn (array $findings): array => array_column($findings, 'code');

        self::assertContains('retry_create_unresolved', $codes(deploy_create_retry_findings($this->db, $this->missionId, 'create', repo_deploy_create_results($this->db, $jobId))));
        self::assertNotSame([], repo_deploy_create_fence_conflicts($this->db, $this->missionId, $this->esxiId, [$vmId]));
        self::assertNotSame([], repo_vm_identity_conflicts($this->db, $this->missionId, $this->esxiId, [$vmId]));

        self::assertTrue(repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, 'Ours.', null, true, true)['released']);

        self::assertNotContains('retry_create_unresolved', $codes(deploy_create_retry_findings($this->db, $this->missionId, 'create', repo_deploy_create_results($this->db, $jobId))));
        self::assertSame([], repo_deploy_create_fence_conflicts($this->db, $this->missionId, $this->esxiId, [$vmId]));
        self::assertSame([], repo_vm_identity_conflicts($this->db, $this->missionId, $this->esxiId, [$vmId]));
    }

    /** 17: the fingerprint covers the case, both UUIDs and both statements. */
    public function test17TheFingerprintCoversCaseUuidsAndStatements(): void
    {
        [$jobId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);

        $outcome = repo_deploy_create_release_existing_unit($this->db, $jobId, 1, $this->userId, 'Ours.', null, true, true);
        $resolution = $this->resolution((int) $outcome['resolution_id']);
        $state = json_decode((string) $resolution['previous_state'], true);
        self::assertIsArray($state);
        self::assertSame(VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW, $state['case']);
        self::assertSame(self::LIVE_UUID, $state['inventory_instance_uuid']);
        self::assertSame(self::LIVE_MOID, $state['inventory_moid']);
        self::assertSame('', $state['stored_instance_uuid']);
        self::assertTrue($state['recent_tasks_checked']);
        self::assertTrue($state['own_vm_checked']);
        self::assertSame(0, $state['existed_before']);
        // MySQL stores JSON with its own key order, so the hash is checked over
        // the state put back into the order the release encoded it in.
        $order = ['create_result_id', 'position', 'vm_name', 'status', 'error_code', 'async_jid', 'existed_before',
            'precheck_instance_uuid', 'inventory', 'case', 'vm_id', 'inventory_instance_uuid', 'inventory_moid',
            'stored_instance_uuid', 'recent_tasks_checked', 'own_vm_checked'];
        self::assertEqualsCanonicalizing($order, array_keys($state));
        $encoded = [];
        foreach ($order as $key) {
            $encoded[$key] = $state[$key];
        }
        self::assertIsArray($state['inventory']);
        $inventory = [];
        foreach (['blockers', 'pull_at', 'vm_kind_at', 'not_before'] as $key) {
            $inventory[$key] = $state['inventory'][$key];
        }
        $encoded['inventory'] = $inventory;
        self::assertSame(hash('sha256', json_encode($encoded, JSON_THROW_ON_ERROR)), (string) $resolution['evidence_fingerprint']);

        // A different statement is a different fingerprint: the hash covers it.
        $encoded['own_vm_checked'] = false;
        self::assertNotSame(hash('sha256', json_encode($encoded, JSON_THROW_ON_ERROR)), (string) $resolution['evidence_fingerprint']);
    }

    // --- Fixtures -------------------------------------------------------------

    /** @return array{0:int,1:int} */
    private function boundUnit(): array
    {
        return $this->unit(['stored' => self::LIVE_UUID, 'existed_before' => 1, 'precheck' => self::LIVE_UUID]);
    }

    /** @return array{0:int,1:int} */
    private function newUnit(): array
    {
        return $this->unit([]);
    }

    /**
     * An unresolved unit of a terminal, unlocked job.
     *
     * @param array{stored?:string,existed_before?:int,precheck?:string,async_jid?:string,intent?:bool} $options
     * @return array{0:int,1:int}
     */
    private function unit(array $options): array
    {
        $vmId = $this->insertVm($this->missionId, 'ALPHA');
        $stored = $options['stored'] ?? '';
        if ($stored !== '') {
            repo_execute($this->db, 'UPDATE deploy_vms SET vm_instance_uuid = ?, vm_moid = ? WHERE id = ?', 'ssi', [$stored, 'vm-old', $vmId]);
        }
        $jobId = repo_create_deploy_job($this->db, $this->missionId, $this->userId, $this->esxiId, $this->ansibleId, [
            'mode' => 'create',
            'vm_ids' => [$vmId],
        ]);
        $fence = ['worker_id' => 'phpunit-worker', 'lock_token' => bin2hex(random_bytes(16)), 'worker_epoch' => 1];
        repo_execute(
            $this->db,
            'UPDATE deploy_jobs SET status = ?, locked_by = ?, lock_token = ?, worker_epoch = ? WHERE id = ?',
            'sssii',
            [VIRTUSPHERE_DEPLOY_STATUS_RUNNING, $fence['worker_id'], $fence['lock_token'], $fence['worker_epoch'], $jobId]
        );
        $existedBefore = $options['existed_before'] ?? 0;
        $prepared = ['existed_before' => $existedBefore];
        if (isset($options['precheck'])) {
            $prepared['precheck_moid'] = 'vm-pre';
            $prepared['precheck_instance_uuid'] = $options['precheck'];
        }
        self::assertTrue(repo_deploy_create_transition($this->db, $jobId, 1, VIRTUSPHERE_CREATE_RESULT_STATUS_PENDING, VIRTUSPHERE_CREATE_RESULT_STATUS_PREPARED, $prepared, $fence));
        $asyncJid = $options['async_jid'] ?? '123456789012.1';
        $from = VIRTUSPHERE_CREATE_RESULT_STATUS_PREPARED;
        if ($asyncJid !== '') {
            self::assertTrue(repo_deploy_create_transition($this->db, $jobId, 1, $from, VIRTUSPHERE_CREATE_RESULT_STATUS_RUNNING, [
                'async_jid' => $asyncJid,
                'async_deadline_at' => gmdate('Y-m-d H:i:s', time() + 3600),
            ], $fence));
            $from = VIRTUSPHERE_CREATE_RESULT_STATUS_RUNNING;
        }
        self::assertTrue(repo_deploy_create_transition($this->db, $jobId, 1, $from, VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN, [
            'error_code' => VIRTUSPHERE_CREATE_ERROR_JOB_TIMEOUT,
            'error_detail' => 'fixture: the budget was reached while this VM was still being created',
        ], $fence));
        if (array_key_exists('intent', $options)) {
            repo_execute(
                $this->db,
                "INSERT INTO deploy_job_vm_states (job_id, vm_id, lifecycle_before, mecm_before, create_launch_intent) VALUES (?, ?, 'planned', 'none', ?)"
                . ' ON DUPLICATE KEY UPDATE create_launch_intent = VALUES(create_launch_intent)',
                'iii',
                [$jobId, $vmId, $options['intent'] ? 1 : 0]
            );
        }
        repo_execute(
            $this->db,
            'UPDATE deploy_jobs SET status = ?, locked_by = NULL, lock_token = NULL, worker_epoch = NULL WHERE id = ?',
            'si',
            [VIRTUSPHERE_DEPLOY_STATUS_PARTIAL, $jobId]
        );

        return [$jobId, $vmId];
    }

    /**
     * @param callable(): array{0:int,1:int} $unit
     */
    private function arrange(callable $unit, ?string $uuid, ?string $name = null, string $moid = self::LIVE_MOID): int
    {
        [$jobId, $vmId] = $unit();
        $this->writeInventoryState('+2 minutes', true);
        if ($uuid !== null) {
            $this->writeInventoryRow($name ?? $this->vmName($vmId), $uuid, $moid);
        }

        return $jobId;
    }

    private function arrangeRenamedPortalVm(): int
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);
        repo_execute($this->db, 'UPDATE deploy_vms SET vm_name = ? WHERE id = ?', 'si', [$this->vmName($vmId) . '_NEW', $vmId]);

        return $jobId;
    }

    private function arrangeBoundElsewhere(): int
    {
        [$jobId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);
        $this->otherMissionId = $this->insertMission('_other');
        $other = $this->insertVm($this->otherMissionId, 'BETA');
        // Another mission, other casing: still the same identity.
        repo_execute($this->db, 'UPDATE deploy_vms SET vm_instance_uuid = ? WHERE id = ?', 'si', [strtoupper(self::LIVE_UUID), $other]);

        return $jobId;
    }

    /**
     * A unit of case `new` and, in another mission, a portal VM that will carry
     * the inventory UUID only after the release transaction took its snapshot.
     *
     * @return array{0:int,1:int,2:int}
     */
    private function unitWithLateCarrier(): array
    {
        [$jobId, $vmId] = $this->newUnit();
        $this->freshInventory(self::LIVE_UUID);
        $this->otherMissionId = $this->insertMission('_other');

        return [$jobId, $vmId, $this->insertVm($this->otherMissionId, 'BETA')];
    }

    /**
     * Inside the caller's transaction: a plain read fixes the REPEATABLE READ
     * snapshot, then a second session binds the UUID to the other VM and
     * commits. A snapshot read would no longer see that binding.
     */
    private function commitCarrierAfterSnapshot(int $other): void
    {
        self::assertSame(0, (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_vms WHERE LOWER(TRIM(vm_instance_uuid)) = LOWER(?)', 's', [self::LIVE_UUID]));
        $second = $this->secondConnection();
        try {
            repo_execute($second, 'UPDATE deploy_vms SET vm_instance_uuid = ?, vm_moid = ? WHERE id = ?', 'ssi', [self::LIVE_UUID, 'vm-other', $other]);
        } finally {
            $second->close();
        }
        self::assertSame(0, (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_vms WHERE LOWER(TRIM(vm_instance_uuid)) = LOWER(?)', 's', [self::LIVE_UUID]), 'the snapshot hides the late binding');
    }

    private function secondConnection(): mysqli
    {
        $second = new mysqli(envboot_required('DB_HOST'), envboot_required('DB_USER'), envboot_required('DB_PASS'),
            envboot_required('DB_NAME'), (int) envboot_optional('DB_PORT', '3306'));
        $second->set_charset('utf8mb4');
        $second->query("SET time_zone = '+00:00'");
        $second->query('SET SESSION innodb_lock_wait_timeout = 1');
        self::assertNotSame($this->db->thread_id, $second->thread_id, 'The race needs two independent server sessions.');

        return $second;
    }

    /** @return array<string,string> */
    private function releasePost(int $jobId): array
    {
        return [
            'job_id' => (string) $jobId,
            'position' => '1',
            'reason' => 'Checked on the host.',
            'recent_tasks_checked' => '1',
            'own_vm_checked' => '1',
        ];
    }

    /**
     * Runs the recovery POST in its own PHP process, because a refusal and a
     * redirect end the request with exit. Throwables are reported with exit 4.
     *
     * $entry: `recovery` calls the recovery dispatcher, `handler` the release
     * handler alone, `post` the deploy page's POST handler with its catch-all.
     *
     * @param array<string,mixed> $user
     * @param array<string,string> $post
     * @return array{exit:int,stdout:string,stderr:string,since:int,flash:list<array<string,mixed>>}
     */
    private function runHandler(array $user, array $post, string $entry = 'recovery'): array
    {
        return $this->finishHandler($this->startHandler($user, $post, $entry, 1));
    }

    /**
     * Starts the POST process without waiting for it. The session's flash queue
     * goes to stderr behind a marker when the process ends.
     *
     * @param array<string,mixed> $user
     * @param array<string,string> $post
     * @return array{process:resource,pipes:array<int,resource>,since:int}
     */
    private function startHandler(array $user, array $post, string $entry, int $lockWaitSeconds): array
    {
        $root = dirname(__DIR__, 2);
        $since = (int) repo_scalar($this->db, 'SELECT COALESCE(MAX(id), 0) FROM deploy_logs');
        $call = match ($entry) {
            'handler' => 'deploy_handle_create_unit_release_existing($db, $user, (int) $_POST["job_id"], deploy_job_log_url((int) $_POST["job_id"]));',
            'post' => '$_POST["action"] = "create_unit_release_existing"; deploy_handle_post($db, $user, 0);',
            'retry' => '$_POST["action"] = "retry"; deploy_handle_post($db, $user, 0);',
            default => 'deploy_handle_recovery_action($db, $user, "create_unit_release_existing");',
        };
        // The PHPUnit bootstrap loads the locale; request.php is what the portal
        // bootstrap supplies to every page before its POST handler runs.
        $code = 'require_once ' . var_export($root . '/tests/bootstrap.php', true) . ';'
            . 'require_once ' . var_export($root . '/lib/request.php', true) . ';'
            . 'require_once ' . var_export($root . '/lib/db.php', true) . ';'
            . 'require_once ' . var_export($root . '/lib/layout.php', true) . ';'
            . 'require_once ' . var_export($root . '/lib/deploy_recovery_actions.php', true) . ';'
            . (in_array($entry, ['post', 'retry'], true) ? 'require_once ' . var_export($root . '/lib/deploy_actions.php', true) . ';' : '')
            // Server lines (error_log()) go to this process's stderr, whatever php.ini names.
            . 'ini_set("error_log", "");'
            . 'if (session_status() !== PHP_SESSION_ACTIVE) { $_SESSION = []; @session_start(); }'
            . 'register_shutdown_function(static function (): void { fwrite(STDERR, ' . var_export(self::FLASH_MARKER, true)
            . ' . json_encode(array_values((array) ($_SESSION["_flash"] ?? [])))); });'
            . '$_POST = json_decode($argv[1], true, 512, JSON_THROW_ON_ERROR);'
            . '$user = json_decode($argv[2], true, 512, JSON_THROW_ON_ERROR);'
            . '$db = db(true); $db->query("SET SESSION innodb_lock_wait_timeout = ' . $lockWaitSeconds . '");'
            . 'try { ' . $call . ' } catch (Throwable $e) { fwrite(STDERR, get_class($e) . ": " . $e->getMessage()); exit(4); }'
            . 'fwrite(STDERR, "the handler returned instead of ending the request"); exit(3);';
        $process = proc_open(
            [PHP_BINARY, '-r', $code, json_encode($post, JSON_THROW_ON_ERROR), json_encode($user, JSON_THROW_ON_ERROR)],
            [1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
            $pipes
        );
        self::assertIsResource($process);

        return ['process' => $process, 'pipes' => $pipes, 'since' => $since];
    }

    /**
     * @param array{process:resource,pipes:array<int,resource>,since:int} $started
     * @return array{exit:int,stdout:string,stderr:string,since:int,flash:list<array<string,mixed>>}
     */
    private function finishHandler(array $started): array
    {
        $stdout = (string) stream_get_contents($started['pipes'][1]);
        $stderr = (string) stream_get_contents($started['pipes'][2]);
        fclose($started['pipes'][1]);
        fclose($started['pipes'][2]);
        $flash = [];
        $at = strrpos($stderr, self::FLASH_MARKER);
        if ($at !== false) {
            $decoded = json_decode(substr($stderr, $at + strlen(self::FLASH_MARKER)), true);
            $flash = is_array($decoded) ? array_values(array_filter($decoded, 'is_array')) : [];
            $stderr = substr($stderr, 0, $at);
        }

        return ['exit' => proc_close($started['process']), 'stdout' => $stdout, 'stderr' => $stderr, 'since' => $started['since'], 'flash' => $flash];
    }

    /**
     * Waits until another session holds this VM row (a share lock without
     * waiting is refused with 3572), at most ten seconds.
     */
    private function awaitRowLockedElsewhere(mysqli $probe, int $vmId): void
    {
        $deadline = microtime(true) + 10.0;
        while (microtime(true) < $deadline) {
            try {
                repo_fetch_one($probe, 'SELECT id FROM deploy_vms WHERE id = ? FOR SHARE NOWAIT', 'i', [$vmId]);
            } catch (mysqli_sql_exception $error) {
                self::assertSame(3572, $error->getCode(), 'Require the NOWAIT refusal, not another failure: ' . $error->getMessage());

                return;
            }
            usleep(50_000);
        }
        self::fail('The release request never locked its own VM row.');
    }

    /**
     * The request ended with exactly the lock-conflict warning, no error flash,
     * and left exactly one server line with the code, the job and the unit
     * (AU15 fix N5), not the reference of an unexpected error.
     *
     * @param array{exit:int,stdout:string,stderr:string,since:int,flash:list<array<string,mixed>>} $run
     */
    private function assertLockConflictRefusal(array $run, int $code, int $jobId): void
    {
        $shown = json_encode($run['flash']) . ' ' . $run['stderr'];
        self::assertCount(1, $run['flash'], $shown);
        self::assertSame('warning', (string) ($run['flash'][0]['type'] ?? ''), $shown);
        self::assertSame(__t('deploy.create_release_existing_flash_lock_conflict'), (string) ($run['flash'][0]['message'] ?? ''), $shown);
        self::assertSame(1, preg_match_all('~\[virtusphere:portal-action\][^\n]*~', $run['stderr'], $lines), $shown);
        self::assertMatchesRegularExpression(
            '~\A\[virtusphere:portal-action\] ref=[0-9a-f]+ action=create_unit_release_existing code=' . $code . ' job=' . $jobId . ' position=1\z~',
            trim($lines[0][0]),
            'one server line, no message text'
        );
    }

    /**
     * The request ended in the page's catch-all: one error flash with the
     * correlation id, no lock-conflict warning, and the server line of an
     * unexpected error (R18), not the one of a lock conflict.
     *
     * @param array{exit:int,stdout:string,stderr:string,since:int,flash:list<array<string,mixed>>} $run
     */
    private function assertUnexpectedError(array $run): void
    {
        $shown = json_encode($run['flash']) . ' ' . $run['stderr'];
        self::assertCount(1, $run['flash'], $shown);
        self::assertSame('error', (string) ($run['flash'][0]['type'] ?? ''), $shown);
        [$before, $after] = explode('@@REF@@', __t('layout.err_unexpected', ['ref' => '@@REF@@']));
        self::assertMatchesRegularExpression(
            '~\A' . preg_quote($before, '~') . '[0-9a-f]+' . preg_quote($after, '~') . '\z~',
            (string) ($run['flash'][0]['message'] ?? ''),
            $shown
        );
        self::assertStringContainsString('[virtusphere:portal-action] ref=', $run['stderr']);
        self::assertStringContainsString('class=mysqli_sql_exception', $run['stderr']);
        self::assertStringNotContainsString('action=create_unit_release_existing', $run['stderr'], 'not reported as a lock conflict');
    }

    /** @param array{exit:int,stdout:string,stderr:string,since:int,flash:list<array<string,mixed>>} $run */
    private function assertRefusedFor(string $permission, array $run, int $jobId, int $vmId): void
    {
        self::assertSame(0, $run['exit'], $run['stderr'] . $run['stdout']);
        self::assertSame(__t('portal.forbidden'), $run['stdout'], $run['stderr']);
        $denied = repo_fetch_one(
            $this->db,
            'SELECT context_json FROM deploy_logs WHERE id > ? AND event_code = ? AND user_id = ? ORDER BY id DESC LIMIT 1',
            'isi',
            [$run['since'], VIRTUSPHERE_AUDIT_EVENT_AUTH_ACCESS_DENIED, $this->userId]
        );
        self::assertNotNull($denied);
        $context = json_decode((string) $denied['context_json'], true);
        self::assertIsArray($context);
        self::assertSame($permission, $context['permission'] ?? null);
        self::assertSame(VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN, (string) repo_deploy_create_results($this->db, $jobId)[0]['status']);
        self::assertSame(0, $this->resolutionCount($jobId));
        self::assertNull($this->vmIdentity($vmId)['vm_instance_uuid']);
        self::assertSame(0, (int) repo_scalar(
            $this->db,
            'SELECT COUNT(*) FROM deploy_logs WHERE id > ? AND event_code = ? AND object_id = ?',
            'iss',
            [$run['since'], VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CREATE_RELEASED_EXISTING, (string) $jobId]
        ), 'a refused request writes no release audit row');
    }

    private function freshInventory(string $uuid): void
    {
        $vmName = (string) repo_scalar($this->db, 'SELECT vm_name FROM deploy_vms WHERE mission_id = ? ORDER BY id DESC LIMIT 1', 'i', [$this->missionId]);
        $this->writeInventoryState('+2 minutes', true);
        $this->writeInventoryRow($vmName, $uuid, self::LIVE_MOID);
    }

    private function vmName(int $vmId): string
    {
        return (string) repo_scalar($this->db, 'SELECT vm_name FROM deploy_vms WHERE id = ?', 'i', [$vmId]);
    }

    /** @return array<string,mixed> */
    private function vmIdentity(int $vmId): array
    {
        return (array) repo_fetch_one(
            $this->db,
            'SELECT vm_moid, vm_instance_uuid, vm_bound_credential_id, vm_bound_esxi_host, updated_at FROM deploy_vms WHERE id = ?',
            'i',
            [$vmId]
        );
    }

    private function reportGeneration(int $vmId): string
    {
        return (string) repo_scalar($this->db, 'SELECT HEX(package_report_generation) FROM deploy_vms WHERE id = ?', 'i', [$vmId]);
    }

    /** @return array<string,mixed> */
    private function resolution(int $id): array
    {
        return (array) repo_fetch_one($this->db, 'SELECT * FROM deploy_recovery_resolutions WHERE id = ?', 'i', [$id]);
    }

    private function resolutionCount(int $jobId): int
    {
        return (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_recovery_resolutions WHERE job_id = ?', 'i', [$jobId]);
    }

    private function writeInventoryState(string $offset, bool $vmKindAnswered): void
    {
        $this->writeInventoryStateAt(gmdate('Y-m-d H:i:s', strtotime($offset) ?: time()), $vmKindAnswered);
    }

    private function writeInventoryStateAt(string $at, bool $vmKindAnswered): void
    {
        $freshness = json_encode($vmKindAnswered ? [VIRTUSPHERE_INVENTORY_KIND_VM => $at] : ['datastore' => $at], JSON_THROW_ON_ERROR);
        repo_execute(
            $this->db,
            'INSERT INTO deploy_esxi_inventory_state (credential_id, last_success_at, kind_freshness_json) VALUES (?, ?, ?)'
            . ' ON DUPLICATE KEY UPDATE last_success_at = VALUES(last_success_at), kind_freshness_json = VALUES(kind_freshness_json)',
            'iss',
            [$this->esxiId, $at, $freshness]
        );
    }

    private function writeInventoryRow(string $name, string $instanceUuid, string $moid): void
    {
        $meta = json_encode(['moid' => $moid, 'instance_uuid' => $instanceUuid], JSON_THROW_ON_ERROR);
        repo_execute(
            $this->db,
            'INSERT INTO deploy_esxi_inventory (credential_id, kind, name, meta_json) VALUES (?, ?, ?, ?)'
            . ' ON DUPLICATE KEY UPDATE meta_json = VALUES(meta_json)',
            'isss',
            [$this->esxiId, VIRTUSPHERE_INVENTORY_KIND_VM, $name, $meta]
        );
    }

    private function insertMission(string $suffix): int
    {
        $name = $this->prefix . $suffix;
        $active = 'active';
        $dc = 'DC1';
        $ds = 'DS1';
        $wds = 'WDS';
        $stmt = $this->db->prepare(
            'INSERT INTO deploy_missions (mission_name, mission_status, hypervisor_datacenter, hypervisor_datastorage, wds_vlan) '
            . 'VALUES (?, ?, ?, ?, ?)'
        );
        $stmt->bind_param('sssss', $name, $active, $dc, $ds, $wds);
        $stmt->execute();

        return (int) $this->db->insert_id;
    }

    private function insertVm(int $missionId, string $suffix): int
    {
        $name = strtoupper($this->prefix . '_' . $suffix);
        $stmt = $this->db->prepare('INSERT INTO deploy_vms (mission_id, vm_name, vm_hostname) VALUES (?, ?, ?)');
        $stmt->bind_param('iss', $missionId, $name, $name);
        $stmt->execute();

        return (int) $this->db->insert_id;
    }

    private function insertCredential(string $type, int $port): int
    {
        $name = $this->prefix . '_' . $type;
        $host = $type . '.example.invalid';
        $user = 'svc';
        $secret = 'ciphertext';
        $stmt = $this->db->prepare('INSERT INTO deploy_credentials (type, name, host, port, username, secret_ciphertext) VALUES (?, ?, ?, ?, ?, ?)');
        $stmt->bind_param('sssiss', $type, $name, $host, $port, $user, $secret);
        $stmt->execute();

        return (int) $this->db->insert_id;
    }
}
