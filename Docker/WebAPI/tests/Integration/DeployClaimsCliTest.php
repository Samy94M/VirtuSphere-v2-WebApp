<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/db.php';
require_once dirname(__DIR__, 2) . '/lib/deploy_claim_control.php';

/**
 * CP1: the claim pause from the Docker host, `lib/deploy_claims.php`, and the one
 * owner it shares with the System status buttons, `lib/deploy_claim_control.php`.
 *
 * The CLI runs as a child PHP process exactly as the runbook calls it, so its
 * require closure, its arguments and its exit codes are what is tested. The
 * window verdict is global (every job counts), so a test that needs "nothing
 * runs" skips instead of touching jobs it did not create.
 */
final class DeployClaimsCliTest extends TestCase
{
    private const CLI = 'lib/deploy_claims.php';
    private const WORKER = 'phpunit:claims-cli';

    private mysqli $db;
    private string $prefix;
    private int $missionId = 0;
    /** @var array{claim_state:string,claim_changed_at:?string,claim_changed_by:?string} */
    private array $claimBefore;
    /** @var list<int> */
    private array $userIds = [];

    protected function setUp(): void
    {
        try {
            $this->db = db(true);
        } catch (Throwable $exception) {
            self::markTestSkipped('Database is not reachable: ' . $exception->getMessage());
        }
        $this->prefix = 'phpunit_claims_' . bin2hex(random_bytes(4));
        $this->claimBefore = $this->claimRow();
        $this->missionId = $this->insertMission();
        $this->setClaimState(VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING);
    }

    protected function tearDown(): void
    {
        if (!isset($this->db)) {
            return;
        }
        if ($this->missionId > 0) {
            // Jobs and their create rows go with the mission (ON DELETE CASCADE).
            $stmt = $this->db->prepare('DELETE FROM deploy_missions WHERE id = ?');
            $stmt->bind_param('i', $this->missionId);
            $stmt->execute();
        }
        $stmt = $this->db->prepare('UPDATE deploy_runtime_identity SET claim_state = ?, claim_changed_at = ?, claim_changed_by = ? WHERE id = 1');
        $stmt->bind_param('sss', $this->claimBefore['claim_state'], $this->claimBefore['claim_changed_at'], $this->claimBefore['claim_changed_by']);
        $stmt->execute();
        foreach ($this->userIds as $userId) {
            // deploy_logs.user_id is ON DELETE SET NULL, so the rows of this test stay readable as unattributed.
            $stmt = $this->db->prepare('DELETE FROM deploy_users WHERE id = ?');
            $stmt->bind_param('i', $userId);
            $stmt->execute();
        }
    }

    public function testStatusOnAnOpenIntakeReportsAcceptingWritesNothingAndExitsThree(): void
    {
        $before = $this->claimRow();

        $run = $this->runCli(['--status']);

        self::assertSame(3, $run['exit'], $run['output']);
        self::assertStringContainsString('claim_state: accepting', $run['output']);
        self::assertStringContainsString('verdict:     NOT PAUSED', $run['output']);
        self::assertSame($before, $this->claimRow(), '--status only reads');

        $wait = $this->runCli(['--status', '--wait=30']);
        self::assertSame(3, $wait['exit'], 'waiting on an open intake ends at once: jobs would keep starting');
        self::assertStringContainsString('not waiting: the intake is open', $wait['output']);
    }

    public function testPauseWithoutAnActiveJobReachesPausedWithOneCliAuditRowAndIsIdempotent(): void
    {
        $this->skipUnlessNoForeignActiveJob();
        $admin = $this->insertUser('admin');

        $first = $this->runCli(['--pause', '--actor=' . $admin]);

        self::assertSame(0, $first['exit'], $first['output']);
        self::assertStringContainsString('pause: requested, intake now paused', $first['output']);
        self::assertStringContainsString('active jobs: none', $first['output']);
        self::assertStringContainsString('verdict:     READY', $first['output']);
        $row = $this->claimRow();
        self::assertSame(VIRTUSPHERE_DEPLOY_CLAIM_PAUSED, $row['claim_state']);
        self::assertSame((string) $admin, $row['claim_changed_by'], 'the actor is who the portal shows as having paused');

        $rows = $this->auditRows(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLAIM_PAUSED, $admin);
        self::assertCount(1, $rows);
        self::assertSame(['new_state' => 'paused', 'source' => 'cli'], $rows[0]['context']);
        self::assertSame('system', $rows[0]['object_type']);
        self::assertSame('deploy job intake set to paused, via the command line', $rows[0]['log_message']);

        $second = $this->runCli(['--pause', '--actor=' . $admin]);
        self::assertSame(0, $second['exit'], $second['output']);
        self::assertStringContainsString('pause: unchanged, intake was already paused (no audit row)', $second['output']);
        self::assertCount(1, $this->auditRows(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLAIM_PAUSED, $admin), 'a repeated pause writes no second row');

        $status = $this->runCli(['--status']);
        self::assertSame(0, $status['exit'], $status['output']);
        self::assertStringContainsString('claim_state: paused (since ', $status['output']);
        self::assertStringContainsString('(user ' . $admin . ')', $status['output']);
    }

    public function testPauseDuringARunningJobWaitsForItAndTheQueueMayStay(): void
    {
        $this->skipUnlessNoForeignActiveJob();
        $admin = $this->insertUser('admin');
        $running = $this->insertJob(VIRTUSPHERE_DEPLOY_STATUS_RUNNING, self::WORKER);
        // A queued job is locked by the pause but not waited for: the audit row
        // names the one running job, not the queue.
        $this->insertJob(VIRTUSPHERE_DEPLOY_STATUS_QUEUED, null, scheduledLater: true);

        $pause = $this->runCli(['--pause', '--actor=' . $admin]);

        self::assertSame(1, $pause['exit'], $pause['output']);
        self::assertStringContainsString('pause: requested, intake now pause_after_current', $pause['output']);
        self::assertStringContainsString('active jobs: ' . $running, $pause['output']);
        self::assertStringContainsString('running:     ' . $running, $pause['output']);
        self::assertStringContainsString('verdict:     WAIT', $pause['output']);
        $rows = $this->auditRows(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLAIM_PAUSED, $admin);
        self::assertCount(1, $rows);
        // The stored context is key-sorted, as every audit row's.
        self::assertSame(['job_id' => $running, 'new_state' => 'pause_after_current', 'source' => 'cli'], $rows[0]['context']);

        // --wait reads again until its time is up and changes nothing on the way.
        $wait = $this->runCli(['--status', '--wait=1']);
        self::assertSame(1, $wait['exit'], $wait['output']);
        self::assertStringContainsString('wait ended after', $wait['output']);

        // A job that ends cancelling still counts: the playbook may be in its step.
        $this->setJobStatus($running, VIRTUSPHERE_DEPLOY_STATUS_CANCELLING);
        $cancelling = $this->runCli(['--status']);
        self::assertSame(1, $cancelling['exit'], $cancelling['output']);
        self::assertStringContainsString('cancelling:  ' . $running, $cancelling['output']);

        // The job ends; a queued job for later and an uncertain unit stay. Ready.
        $this->setJobStatus($running, VIRTUSPHERE_DEPLOY_STATUS_FAILED);
        repo_deploy_confirm_claim_pause($this->db);
        $queued = $this->insertJob(VIRTUSPHERE_DEPLOY_STATUS_QUEUED, null, scheduledLater: true);
        $this->insertUncertainUnit($running);

        $ready = $this->runCli(['--status', '--wait=30']);
        self::assertSame(0, $ready['exit'], $ready['output']);
        self::assertStringContainsString('claim_state: paused', $ready['output']);
        self::assertMatchesRegularExpression('/queued:\s+[1-9][0-9]* \([1-9][0-9]* scheduled for later\); queued jobs may wait out the window/', $ready['output']);
        self::assertStringContainsString('job ' . $running . ' (1 unit)', $ready['output']);
        self::assertStringNotContainsString('waiting up to', $ready['output'], 'nothing to wait for');
        self::assertGreaterThan(0, $queued);
    }

    /**
     * CP1: a pause while only queued jobs exist is a pause at once. Before CP1 it
     * landed on `pause_after_current`, which only a job end confirms, and with
     * nothing running none ended: the service said "pausing after the current
     * job" with no current job for as long as the queue waited.
     */
    public function testAPauseOverOnlyQueuedJobsPausesAtOnce(): void
    {
        $this->skipUnlessNoForeignActiveJob();
        $admin = $this->insertUser('admin');
        $queued = $this->insertJob(VIRTUSPHERE_DEPLOY_STATUS_QUEUED, null, scheduledLater: true);

        $pause = $this->runCli(['--pause', '--actor=' . $admin]);

        self::assertSame(0, $pause['exit'], $pause['output']);
        self::assertStringContainsString('pause: requested, intake now paused', $pause['output']);
        self::assertStringContainsString('active jobs: none', $pause['output']);
        self::assertStringNotContainsString('note:', $pause['output']);
        self::assertSame(VIRTUSPHERE_DEPLOY_CLAIM_PAUSED, $this->claimRow()['claim_state']);
        $rows = $this->auditRows(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLAIM_PAUSED, $admin);
        self::assertCount(1, $rows);
        self::assertSame(['new_state' => 'paused', 'source' => 'cli'], $rows[0]['context'], 'a queued job is not the job the pause waited for');
        self::assertSame(VIRTUSPHERE_DEPLOY_STATUS_QUEUED, $this->jobStatus($queued), 'the queued job stays queued');
    }

    /**
     * The state a release before CP1 leaves behind when it paused over a queue
     * with nothing running: still ready, because no new job is taken, with a note.
     */
    public function testALeftOverPauseAfterCurrentWithNothingRunningIsReady(): void
    {
        $this->skipUnlessNoForeignActiveJob();
        $this->setClaimState(VIRTUSPHERE_DEPLOY_CLAIM_PAUSE_AFTER_CURRENT);
        $this->insertJob(VIRTUSPHERE_DEPLOY_STATUS_QUEUED, null, scheduledLater: true);

        $status = $this->runCli(['--status']);

        self::assertSame(0, $status['exit'], $status['output']);
        self::assertStringContainsString('claim_state: pause_after_current', $status['output']);
        self::assertStringContainsString('note:        pause_after_current with nothing running', $status['output']);
    }

    /** @return iterable<string, array{list<string>}> */
    public static function usageErrors(): iterable
    {
        yield 'no mode' => [[]];
        yield 'two modes' => [['--status', '--pause', '--actor=1']];
        yield 'pause without actor' => [['--pause']];
        yield 'actor on status' => [['--status', '--actor=1']];
        yield 'resume is not offered' => [['--resume']];
        yield 'wait zero' => [['--status', '--wait=0']];
        yield 'wait beyond a day' => [['--status', '--wait=86401']];
        yield 'wait twice' => [['--status', '--wait', '--wait=5']];
        yield 'unknown switch' => [['--status', '--force']];
    }

    /** @param list<string> $arguments */
    #[DataProvider('usageErrors')]
    public function testUsageErrorsExitTwoAndChangeNothing(array $arguments): void
    {
        $before = $this->claimRow();

        $run = $this->runCli($arguments);

        self::assertSame(2, $run['exit'], $run['output']);
        self::assertStringContainsString('usage: php lib/deploy_claims.php', $run['output']);
        self::assertSame($before, $this->claimRow());
    }

    public function testARefusedActorChangesNothing(): void
    {
        $plain = $this->insertUser('user');
        $inactive = $this->insertUser('admin', active: false);
        $missing = (int) (repo_fetch_one($this->db, 'SELECT COALESCE(MAX(id), 0) + 1000 AS id FROM deploy_users')['id'] ?? 0);
        $before = $this->claimRow();

        foreach ([
            '0' => '--actor must be the positive integer id',
            '07' => '--actor must be the positive integer id',
            (string) $missing => 'no deploy user has the id ' . $missing,
            (string) $plain => 'does not hold system.config',
            (string) $inactive => 'is deactivated',
        ] as $actor => $expected) {
            $run = $this->runCli(['--pause', '--actor=' . $actor]);
            self::assertSame(2, $run['exit'], $actor . ': ' . $run['output']);
            self::assertStringContainsString($expected, $run['output']);
        }
        self::assertSame($before, $this->claimRow(), 'a refused actor never reaches the pause');
        self::assertSame([], $this->auditRows(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLAIM_PAUSED, $plain));
        self::assertSame([], $this->auditRows(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLAIM_PAUSED, $inactive));
    }

    /**
     * The portal channel of the same owner: no `source` on its row, the sentence
     * of every row before CP1, one row per real change for pause and resume.
     */
    public function testThePortalChannelWritesTheRowsItAlwaysWrote(): void
    {
        $this->skipUnlessNoForeignActiveJob();
        $admin = $this->insertUser('admin');

        $pause = deploy_claim_pause_with_audit($this->db, $admin);
        self::assertTrue($pause['changed']);
        self::assertSame(VIRTUSPHERE_DEPLOY_CLAIM_PAUSED, $pause['state']);
        self::assertFalse(deploy_claim_pause_with_audit($this->db, $admin)['changed']);
        $rows = $this->auditRows(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLAIM_PAUSED, $admin);
        self::assertCount(1, $rows);
        self::assertSame(['new_state' => 'paused'], $rows[0]['context']);
        self::assertSame('deploy job intake set to paused', $rows[0]['log_message']);

        self::assertTrue(deploy_claim_resume_with_audit($this->db, $admin));
        self::assertFalse(deploy_claim_resume_with_audit($this->db, $admin), 'a second resume changes nothing');
        self::assertSame(VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING, $this->claimRow()['claim_state']);
        $resumed = $this->auditRows(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLAIM_RESUMED, $admin);
        self::assertCount(1, $resumed);
        self::assertSame(['new_state' => 'accepting'], $resumed[0]['context']);

        $this->expectException(InvalidArgumentException::class);
        deploy_claim_pause_with_audit($this->db, $admin, 'browser');
    }

    // --- helpers ------------------------------------------------------------

    private function skipUnlessNoForeignActiveJob(): void
    {
        // Queued jobs of others change neither the verdict nor the pause target.
        $foreign = (int) (repo_fetch_one(
            $this->db,
            'SELECT COUNT(*) AS c FROM deploy_jobs WHERE status IN (?, ?) AND (mission_id IS NULL OR mission_id <> ?)',
            'ssi',
            [VIRTUSPHERE_DEPLOY_STATUS_RUNNING, VIRTUSPHERE_DEPLOY_STATUS_CANCELLING, $this->missionId]
        )['c'] ?? 0);
        if ($foreign > 0) {
            self::markTestSkipped('Other running or cancelling jobs exist; the window verdict and the pause target are global.');
        }
    }

    /** @return array{claim_state:string,claim_changed_at:?string,claim_changed_by:?string} */
    private function claimRow(): array
    {
        $row = repo_fetch_one($this->db, 'SELECT claim_state, claim_changed_at, claim_changed_by FROM deploy_runtime_identity WHERE id = 1');
        self::assertNotNull($row);

        return [
            'claim_state' => (string) $row['claim_state'],
            'claim_changed_at' => $row['claim_changed_at'] === null ? null : (string) $row['claim_changed_at'],
            'claim_changed_by' => $row['claim_changed_by'] === null ? null : (string) $row['claim_changed_by'],
        ];
    }

    private function setClaimState(string $state): void
    {
        $stmt = $this->db->prepare('UPDATE deploy_runtime_identity SET claim_state = ?, claim_changed_at = NULL, claim_changed_by = NULL WHERE id = 1');
        $stmt->bind_param('s', $state);
        $stmt->execute();
    }

    private function insertUser(string $role, bool $active = true): int
    {
        $name = $this->prefix . '_' . count($this->userIds);
        $password = password_hash('irrelevant', PASSWORD_DEFAULT);
        $email = $name . '@example.invalid';
        $isActive = $active ? 1 : 0;
        $stmt = $this->db->prepare('INSERT INTO deploy_users (name, password, email, role, is_active) VALUES (?, ?, ?, ?, ?)');
        $stmt->bind_param('ssssi', $name, $password, $email, $role, $isActive);
        $stmt->execute();
        $id = (int) $this->db->insert_id;
        $this->userIds[] = $id;

        return $id;
    }

    private function insertMission(): int
    {
        $name = $this->prefix . '_m';
        $status = 'active';
        $stmt = $this->db->prepare('INSERT INTO deploy_missions (mission_name, mission_status) VALUES (?, ?)');
        $stmt->bind_param('ss', $name, $status);
        $stmt->execute();

        return (int) $this->db->insert_id;
    }

    /**
     * A running job carries a fresh lock so no reaper touches it; a queued one is
     * scheduled for tomorrow so no live worker claims it while intake is open.
     */
    private function insertJob(string $status, ?string $lockedBy, bool $scheduledLater = false): int
    {
        $payload = json_encode(['mode' => 'full', 'vm_ids' => []], JSON_THROW_ON_ERROR);
        if ($lockedBy === null) {
            $scheduled = $scheduledLater ? 'DATE_ADD(UTC_TIMESTAMP(), INTERVAL 1 DAY)' : 'NULL';
            $stmt = $this->db->prepare('INSERT INTO deploy_jobs (mission_id, status, payload_json, scheduled_at) VALUES (?, ?, ?, ' . $scheduled . ')');
            $stmt->bind_param('iss', $this->missionId, $status, $payload);
        } else {
            $stmt = $this->db->prepare('INSERT INTO deploy_jobs (mission_id, status, payload_json, locked_at, locked_by, lock_token, worker_epoch, heartbeat_at) VALUES (?, ?, ?, NOW(), ?, REPEAT(CHAR(97), 32), 1, NOW())');
            $stmt->bind_param('isss', $this->missionId, $status, $payload, $lockedBy);
        }
        $stmt->execute();

        return (int) $this->db->insert_id;
    }

    private function setJobStatus(int $jobId, string $status): void
    {
        $stmt = $this->db->prepare('UPDATE deploy_jobs SET status = ? WHERE id = ?');
        $stmt->bind_param('si', $status, $jobId);
        $stmt->execute();
    }

    private function jobStatus(int $jobId): string
    {
        return (string) (repo_fetch_one($this->db, 'SELECT status FROM deploy_jobs WHERE id = ?', 'i', [$jobId])['status'] ?? '');
    }

    private function insertUncertainUnit(int $jobId): void
    {
        $name = $this->prefix . '_vm';
        // deploy_create_result_failure_check: an uncertain unit carries code, detail and its end.
        $stmt = $this->db->prepare("INSERT INTO deploy_create_vm_results (job_id, vm_name, position, total, action, status, error_code, error_detail, finished_at) VALUES (?, ?, 1, 1, 'create', 'uncertain', 'protocol_error', 'phpunit', UTC_TIMESTAMP())");
        $stmt->bind_param('is', $jobId, $name);
        $stmt->execute();
    }

    /** @return list<array{object_type:?string,context:array<string,mixed>,log_message:string}> */
    private function auditRows(string $event, int $userId): array
    {
        $stmt = $this->db->prepare('SELECT object_type, context_json, log_message FROM deploy_logs WHERE event_code = ? AND user_id = ? ORDER BY id');
        $stmt->bind_param('si', $event, $userId);
        $stmt->execute();

        return array_map(static fn (array $row): array => [
            'object_type' => $row['object_type'] === null ? null : (string) $row['object_type'],
            'context' => (array) json_decode((string) ($row['context_json'] ?? '{}'), true, 512, JSON_THROW_ON_ERROR),
            'log_message' => (string) $row['log_message'],
        ], repo_fetch_all($stmt->get_result()));
    }

    /**
     * Runs the CLI from Docker/WebAPI with the test environment.
     *
     * @param list<string> $arguments
     * @return array{exit:int,output:string} the exit code and stdout plus stderr
     */
    private function runCli(array $arguments): array
    {
        self::assertFileExists(dirname(__DIR__, 2) . '/' . self::CLI);
        $pipes = [];
        $process = proc_open(
            array_merge([PHP_BINARY, self::CLI], $arguments),
            [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
            $pipes,
            dirname(__DIR__, 2),
            getenv()
        );
        self::assertIsResource($process, 'could not start the claims CLI');
        fclose($pipes[0]);
        $stdout = (string) stream_get_contents($pipes[1]);
        fclose($pipes[1]);
        $stderr = (string) stream_get_contents($pipes[2]);
        fclose($pipes[2]);

        return ['exit' => proc_close($process), 'output' => $stdout . $stderr];
    }
}
