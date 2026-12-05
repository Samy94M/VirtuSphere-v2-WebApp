<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/db.php';
require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/repo/deploy_jobs.php';
require_once dirname(__DIR__, 2) . '/lib/repo/deploy_create_results.php';
require_once dirname(__DIR__, 2) . '/lib/repo/deploy_remote_execution.php';
require_once dirname(__DIR__, 2) . '/lib/deploy_create_release.php';

/**
 * AW2 (H2 of the AU15 review): every recovery action of the job log refuses a
 * lost lock conflict the way the release as existing has since AU15. A second
 * session holds what the action needs; the portal POST runs in its own PHP
 * process through deploy_handle_post() with its catch-all, so the test sees
 * what the operator sees. Before AW2 each of these ended in that catch-all as
 * an unexpected error with a correlation id.
 *
 * Asserted for each: one warning of the action's own, no error flash, one
 * server line in the R18 shape with the code, nothing written (no state
 * change, no resolution, no audit row), and the same POST succeeds once the
 * lock is gone. The release as existing has its own tests in
 * DeployCreateReleaseExistingTest (test11, test19ADeadlock).
 */
final class DeployRecoveryLockConflictTest extends TestCase
{
    private const FLASH_MARKER = '@@phpunit-flash@@';

    private mysqli $db;
    private string $prefix;
    private int $missionId;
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
        $this->prefix = 'phpunit_aw2_' . bin2hex(random_bytes(4));
        $this->userId = (int) repo_scalar($this->db, 'SELECT id FROM deploy_users ORDER BY id LIMIT 1');
        $this->esxiId = $this->insertCredential(VIRTUSPHERE_CREDENTIAL_TYPE_ESXI, 443);
        $this->ansibleId = $this->insertCredential(VIRTUSPHERE_CREDENTIAL_TYPE_ANSIBLE, 22);
        $name = $this->prefix . '_mission';
        repo_execute(
            $this->db,
            'INSERT INTO deploy_missions (mission_name, mission_status, hypervisor_datacenter, hypervisor_datastorage, wds_vlan) VALUES (?, ?, ?, ?, ?)',
            'sssss',
            [$name, 'active', 'DC1', 'DS1', 'WDS']
        );
        $this->missionId = (int) $this->db->insert_id;
    }

    protected function tearDown(): void
    {
        if (!isset($this->db)) {
            return;
        }
        // Jobs, units, executions and resolutions go with the mission (ON DELETE CASCADE).
        repo_execute($this->db, 'DELETE FROM deploy_missions WHERE id = ?', 'i', [$this->missionId]);
        foreach ([$this->esxiId, $this->ansibleId] as $credentialId) {
            repo_execute($this->db, 'DELETE FROM deploy_esxi_inventory_state WHERE credential_id = ?', 'i', [$credentialId]);
            repo_execute($this->db, 'DELETE FROM deploy_credentials WHERE id = ?', 'i', [$credentialId]);
        }
    }

    /**
     * "Retry cleanup" while the cleanup sweep of the worker holds the execution
     * row: the lock wait times out (1205).
     */
    public function testTheCleanupRetryRefusesALockWaitTimeoutAndWritesNothing(): void
    {
        [$jobId] = $this->unresolvedUnit();
        $executionId = $this->failedCleanup($jobId);
        $post = ['job_id' => (string) $jobId, 'execution_id' => (string) $executionId, 'result_hash' => ''];

        $second = $this->secondConnection();
        try {
            $second->begin_transaction();
            repo_fetch_one($second, 'SELECT id FROM deploy_remote_executions WHERE id = ? FOR UPDATE', 'i', [$executionId]);
            $run = $this->runPost('remote_cleanup_retry', $post);
        } finally {
            $second->rollback();
            $second->close();
        }

        $this->assertLockConflictRefusal($run, 'remote_cleanup_retry', 1205, 'job=' . $jobId . ' execution=' . $executionId, 'deploy.recovery_flash_cleanup_lock_conflict');
        self::assertSame('failed', $this->cleanupState($executionId));
        self::assertSame(0, $this->auditRows($run['since'], VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLEANUP_RETRIED, $jobId));

        $retried = $this->runPost('remote_cleanup_retry', $post);
        $this->assertFlash($retried, 'success', 'deploy.recovery_flash_cleanup_queued');
        self::assertSame('eligible', $this->cleanupState($executionId));
    }

    /**
     * "Document an external check" while another transaction holds the job
     * row: the lock wait times out (1205).
     */
    public function testTheExternalCheckRefusesALockWaitTimeoutAndWritesNothing(): void
    {
        [$jobId] = $this->unresolvedUnit();
        $post = $this->documentPost($jobId);

        $second = $this->secondConnection();
        try {
            $second->begin_transaction();
            repo_fetch_one($second, 'SELECT id FROM deploy_jobs WHERE id = ? FOR UPDATE', 'i', [$jobId]);
            $run = $this->runPost('remote_review_document', $post);
        } finally {
            $second->rollback();
            $second->close();
        }

        $this->assertLockConflictRefusal($run, 'remote_review_document', 1205, 'job=' . $jobId . ' execution=0', 'deploy.recovery_flash_documented_lock_conflict');
        self::assertSame(0, $this->resolutionCount($jobId));
        self::assertSame(0, $this->auditRows($run['since'], VIRTUSPHERE_AUDIT_EVENT_DEPLOY_RECOVERY_DOCUMENTED, $jobId));

        $documented = $this->runPost('remote_review_document', $post);
        $this->assertFlash($documented, 'success', 'deploy.recovery_flash_documented');
        self::assertSame(1, $this->resolutionCount($jobId));
    }

    /**
     * The same action losing a real deadlock (1213): the POST holds the job
     * row and has written its resolution; its audit insert waits behind the
     * next-key lock of the second session, which then asks for the job row.
     * MySQL breaks the cycle and rolls back the lighter side; the 50 rows
     * of the second session (rolled back below) make that the POST.
     */
    public function testTheExternalCheckRefusesADeadlockAndWritesNothing(): void
    {
        [$jobId] = $this->unresolvedUnit();
        $post = $this->documentPost($jobId);

        $second = $this->secondConnection();
        $probe = $this->secondConnection();
        $second->query('SET SESSION innodb_lock_wait_timeout = 10');
        try {
            $second->begin_transaction();
            for ($row = 0; $row < 50; $row++) {
                $name = strtoupper($this->prefix . '_W' . $row);
                repo_execute($second, 'INSERT INTO deploy_vms (mission_id, vm_name, vm_hostname) VALUES (?, ?, ?)', 'iss', [$this->missionId, $name, $name]);
            }
            $last = (int) repo_scalar($second, 'SELECT COALESCE(MAX(id), 0) FROM deploy_logs');
            // Next-key lock up to the supremum: every new audit row waits.
            $gap = $second->prepare('SELECT id FROM deploy_logs WHERE id > ? FOR UPDATE');
            $gap->bind_param('i', $last);
            $gap->execute();
            $gap->get_result()->fetch_all();
            $started = $this->startPost('remote_review_document', $post, 10);
            $this->awaitJobLockedElsewhere($probe, $jobId);
            // The POST now holds the job row and waits for its audit row: the cycle closes here.
            repo_fetch_one($second, 'SELECT id FROM deploy_jobs WHERE id = ? FOR UPDATE', 'i', [$jobId]);
            $run = $this->finishPost($started);
        } finally {
            $second->rollback();
            $second->close();
            $probe->close();
        }

        $this->assertLockConflictRefusal($run, 'remote_review_document', 1213, 'job=' . $jobId . ' execution=0', 'deploy.recovery_flash_documented_lock_conflict');
        self::assertSame(0, $this->resolutionCount($jobId), 'the resolution rolled back with the deadlock');
        self::assertSame(0, $this->auditRows($run['since'], VIRTUSPHERE_AUDIT_EVENT_DEPLOY_RECOVERY_DOCUMENTED, $jobId));
    }

    /**
     * "Release as not created" while another transaction holds the job row:
     * the lock wait times out (1205), the unit stays unresolved.
     */
    public function testTheReleaseAsNotCreatedRefusesALockWaitTimeoutAndWritesNothing(): void
    {
        [$jobId] = $this->unresolvedUnit();
        $this->writeAnsweredInventory();
        $post = [
            'job_id' => (string) $jobId,
            'position' => '1',
            'reason' => 'Checked on the host.',
            'recent_tasks_checked' => '1',
        ];

        $second = $this->secondConnection();
        try {
            $second->begin_transaction();
            repo_fetch_one($second, 'SELECT id FROM deploy_jobs WHERE id = ? FOR UPDATE', 'i', [$jobId]);
            $run = $this->runPost('create_unit_release', $post);
        } finally {
            $second->rollback();
            $second->close();
        }

        $this->assertLockConflictRefusal($run, 'create_unit_release', 1205, 'job=' . $jobId . ' position=1', 'deploy.create_release_flash_lock_conflict');
        self::assertSame(VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN, (string) repo_deploy_create_results($this->db, $jobId)[0]['status']);
        self::assertSame(0, $this->resolutionCount($jobId));
        self::assertSame(0, $this->auditRows($run['since'], VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CREATE_RELEASED, $jobId));

        $released = $this->runPost('create_unit_release', $post);
        $this->assertFlash($released, 'success', 'deploy.create_release_flash_done');
        self::assertSame(1, $this->resolutionCount($jobId));
    }

    // --- Fixtures -------------------------------------------------------------

    /**
     * An unresolved create unit of a terminal, unlocked job, as a reaped or
     * timed-out job leaves it.
     *
     * @return array{0:int,1:int}
     */
    private function unresolvedUnit(): array
    {
        $name = strtoupper($this->prefix . '_ALPHA');
        repo_execute($this->db, 'INSERT INTO deploy_vms (mission_id, vm_name, vm_hostname) VALUES (?, ?, ?)', 'iss', [$this->missionId, $name, $name]);
        $vmId = (int) $this->db->insert_id;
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
        self::assertTrue(repo_deploy_create_transition($this->db, $jobId, 1, VIRTUSPHERE_CREATE_RESULT_STATUS_PENDING, VIRTUSPHERE_CREATE_RESULT_STATUS_PREPARED, ['existed_before' => 0], $fence));
        self::assertTrue(repo_deploy_create_transition($this->db, $jobId, 1, VIRTUSPHERE_CREATE_RESULT_STATUS_PREPARED, VIRTUSPHERE_CREATE_RESULT_STATUS_RUNNING, [
            'async_jid' => '123456789012.1',
            'async_deadline_at' => gmdate('Y-m-d H:i:s', time() + 3600),
        ], $fence));
        self::assertTrue(repo_deploy_create_transition($this->db, $jobId, 1, VIRTUSPHERE_CREATE_RESULT_STATUS_RUNNING, VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN, [
            'error_code' => VIRTUSPHERE_CREATE_ERROR_JOB_TIMEOUT,
            'error_detail' => 'fixture: the budget was reached while this VM was still being created',
        ], $fence));
        repo_execute(
            $this->db,
            'UPDATE deploy_jobs SET status = ?, locked_by = NULL, lock_token = NULL, worker_epoch = NULL WHERE id = ?',
            'si',
            [VIRTUSPHERE_DEPLOY_STATUS_PARTIAL, $jobId]
        );

        return [$jobId, $vmId];
    }

    /** A remote handle of the job whose cleanup failed, without a result hash. */
    private function failedCleanup(int $jobId): int
    {
        $generation = (string) repo_scalar($this->db, 'SELECT current_generation_id FROM deploy_runtime_identity WHERE id = 1');
        $token = bin2hex(random_bytes(16));
        $unit = 'virtusphere-j' . $jobId . '-a1-inventory-' . substr($token, 0, 12) . '.service';
        $dir = '/home/ansible/.local/state/virtusphere/' . str_repeat('1', 32) . '/' . bin2hex($generation) . '/jobs/' . $jobId . '/1/inventory/' . $token;
        repo_execute(
            $this->db,
            'INSERT INTO deploy_remote_executions (job_id, job_attempt, step_key, protocol_version, run_token, unit_name, remote_dir, instance_id, generation_id,'
            . ' controller_state, effect_state, reconciliation_state, cleanup_state) VALUES (?, 1, ?, 1, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            'issssssssss',
            [$jobId, 'inventory', $token, $unit, $dir, random_bytes(16), $generation, 'exited_0', 'goal_verified', 'not_required', 'failed']
        );

        return (int) $this->db->insert_id;
    }

    /** A fresh pull of the job's ESXi access that answered the VM query and did not find the VM. */
    private function writeAnsweredInventory(): void
    {
        $at = gmdate('Y-m-d H:i:s', time() + 120);
        repo_execute(
            $this->db,
            'INSERT INTO deploy_esxi_inventory_state (credential_id, last_success_at, kind_freshness_json) VALUES (?, ?, ?)'
            . ' ON DUPLICATE KEY UPDATE last_success_at = VALUES(last_success_at), kind_freshness_json = VALUES(kind_freshness_json)',
            'iss',
            [$this->esxiId, $at, json_encode([VIRTUSPHERE_INVENTORY_KIND_VM => $at], JSON_THROW_ON_ERROR)]
        );
    }

    /** @return array<string,string> */
    private function documentPost(int $jobId): array
    {
        return [
            'job_id' => (string) $jobId,
            'execution_id' => '0',
            'resolution_code' => VIRTUSPHERE_RECOVERY_RESOLUTION_CODES[0],
            'reason' => 'Looked at the host.',
        ];
    }

    private function insertCredential(string $type, int $port): int
    {
        repo_execute(
            $this->db,
            'INSERT INTO deploy_credentials (type, name, host, port, username, secret_ciphertext) VALUES (?, ?, ?, ?, ?, ?)',
            'sssiss',
            [$type, $this->prefix . '_' . $type, $type . '.example.invalid', $port, 'svc', 'ciphertext']
        );

        return (int) $this->db->insert_id;
    }

    private function cleanupState(int $executionId): string
    {
        return (string) repo_scalar($this->db, 'SELECT cleanup_state FROM deploy_remote_executions WHERE id = ?', 'i', [$executionId]);
    }

    private function resolutionCount(int $jobId): int
    {
        return (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_recovery_resolutions WHERE job_id = ?', 'i', [$jobId]);
    }

    private function auditRows(int $since, string $event, int $jobId): int
    {
        return (int) repo_scalar(
            $this->db,
            'SELECT COUNT(*) FROM deploy_logs WHERE id > ? AND event_code = ? AND object_id = ?',
            'iss',
            [$since, $event, (string) $jobId]
        );
    }

    // --- The POST in its own process --------------------------------------------

    private function secondConnection(): mysqli
    {
        $second = new mysqli(envboot_required('DB_HOST'), envboot_required('DB_USER'), envboot_required('DB_PASS'),
            envboot_required('DB_NAME'), (int) envboot_optional('DB_PORT', '3306'));
        $second->set_charset('utf8mb4');
        $second->query("SET time_zone = '+00:00'");
        $second->query('SET SESSION innodb_lock_wait_timeout = 1');
        self::assertNotSame($this->db->thread_id, $second->thread_id, 'The conflict needs two independent server sessions.');

        return $second;
    }

    /**
     * @param array<string,string> $post
     * @return array{exit:int,stdout:string,stderr:string,since:int,flash:list<array<string,mixed>>}
     */
    private function runPost(string $action, array $post): array
    {
        return $this->finishPost($this->startPost($action, $post, 1));
    }

    /**
     * Starts the deploy page's POST handler (with its catch-all) in its own PHP
     * process, because a refusal and a redirect end the request with exit. The
     * session's flash queue goes to stderr behind a marker when it ends;
     * server lines (error_log()) go to stderr as well.
     *
     * @param array<string,string> $post
     * @return array{process:resource,pipes:array<int,resource>,since:int}
     */
    private function startPost(string $action, array $post, int $lockWaitSeconds): array
    {
        $root = dirname(__DIR__, 2);
        $since = (int) repo_scalar($this->db, 'SELECT COALESCE(MAX(id), 0) FROM deploy_logs');
        $post['action'] = $action;
        $user = ['id' => $this->userId, 'role' => VIRTUSPHERE_ROLE_ADMIN];
        $code = 'require_once ' . var_export($root . '/tests/bootstrap.php', true) . ';'
            . 'require_once ' . var_export($root . '/lib/request.php', true) . ';'
            . 'require_once ' . var_export($root . '/lib/db.php', true) . ';'
            . 'require_once ' . var_export($root . '/lib/layout.php', true) . ';'
            . 'require_once ' . var_export($root . '/lib/deploy_actions.php', true) . ';'
            . 'ini_set("error_log", "");'
            . 'if (session_status() !== PHP_SESSION_ACTIVE) { $_SESSION = []; @session_start(); }'
            . 'register_shutdown_function(static function (): void { fwrite(STDERR, ' . var_export(self::FLASH_MARKER, true)
            . ' . json_encode(array_values((array) ($_SESSION["_flash"] ?? [])))); });'
            . '$_POST = json_decode($argv[1], true, 512, JSON_THROW_ON_ERROR);'
            . '$user = json_decode($argv[2], true, 512, JSON_THROW_ON_ERROR);'
            . '$db = db(true); $db->query("SET SESSION innodb_lock_wait_timeout = ' . $lockWaitSeconds . '");'
            . 'try { deploy_handle_post($db, $user, 0); } catch (Throwable $e) { fwrite(STDERR, get_class($e) . ": " . $e->getMessage()); exit(4); }'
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
    private function finishPost(array $started): array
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

    /** Waits until another session holds this job row (NOWAIT refuses with 3572), at most ten seconds. */
    private function awaitJobLockedElsewhere(mysqli $probe, int $jobId): void
    {
        $deadline = microtime(true) + 10.0;
        while (microtime(true) < $deadline) {
            try {
                repo_fetch_one($probe, 'SELECT id FROM deploy_jobs WHERE id = ? FOR SHARE NOWAIT', 'i', [$jobId]);
            } catch (mysqli_sql_exception $error) {
                self::assertSame(3572, $error->getCode(), 'Require the NOWAIT refusal, not another failure: ' . $error->getMessage());

                return;
            }
            usleep(50_000);
        }
        self::fail('The POST never locked the job row.');
    }

    /**
     * The request ended with exactly the action's lock-conflict warning, no
     * error flash, and exactly one server line with action, code and subject,
     * not the line of an unexpected error.
     *
     * @param array{exit:int,stdout:string,stderr:string,since:int,flash:list<array<string,mixed>>} $run
     */
    private function assertLockConflictRefusal(array $run, string $action, int $code, string $subject, string $key): void
    {
        $this->assertFlash($run, 'warning', $key);
        $shown = json_encode($run['flash']) . ' ' . $run['stderr'];
        self::assertSame(1, preg_match_all('~\[virtusphere:portal-action\][^\n]*~', $run['stderr'], $lines), $shown);
        self::assertMatchesRegularExpression(
            '~\A\[virtusphere:portal-action\] ref=[0-9a-f]+ action=' . preg_quote($action, '~') . ' code=' . $code . ' ' . preg_quote($subject, '~') . '\z~',
            trim($lines[0][0]),
            'one server line, no message text: ' . $shown
        );
    }

    /** @param array{exit:int,stdout:string,stderr:string,since:int,flash:list<array<string,mixed>>} $run */
    private function assertFlash(array $run, string $type, string $key): void
    {
        $shown = json_encode($run['flash']) . ' ' . $run['stderr'] . $run['stdout'];
        self::assertSame(0, $run['exit'], $shown);
        self::assertCount(1, $run['flash'], $shown);
        self::assertSame($type, (string) ($run['flash'][0]['type'] ?? ''), $shown);
        self::assertSame(__t($key), (string) ($run['flash'][0]['message'] ?? ''), $shown);
    }
}
