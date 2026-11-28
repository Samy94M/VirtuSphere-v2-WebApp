<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/db.php';
require_once dirname(__DIR__, 2) . '/lib/repo/heartbeats.php';
require_once dirname(__DIR__, 2) . '/lib/status_evidence.php';

/**
 * SY3-a (MECM-B, 28.11.2026): `last_full_scan_duration_ms` holds the duration of
 * the autoimporter's last full scan. Only a completed report with summary
 * `scan = full` writes it; a retry, a no-op run and a report of an older script
 * without the field leave it; a legacy heartbeat clears it with the rest of the
 * completion tuple. The grace of a run in progress takes the larger duration.
 * The test restores the autoimporter row it found.
 */
final class AutoimporterFullScanDurationTest extends TestCase
{
    private mysqli $db;

    /** @var array<string,mixed>|null */
    private ?array $saved = null;

    protected function setUp(): void
    {
        try {
            $this->db = db(true);
        } catch (Throwable $exception) {
            self::markTestSkipped('Database not reachable: ' . $exception->getMessage());
        }
        $this->saved = repo_fetch_one($this->db, "SELECT * FROM deploy_integration_heartbeats WHERE source = 'autoimporter'");
        repo_execute($this->db, "DELETE FROM deploy_integration_heartbeats WHERE source = 'autoimporter'", '', []);
    }

    protected function tearDown(): void
    {
        if (!isset($this->db)) {
            return;
        }
        repo_execute($this->db, "DELETE FROM deploy_integration_heartbeats WHERE source = 'autoimporter'", '', []);
        if ($this->saved !== null) {
            $columns = array_keys($this->saved);
            $insert = $this->db->prepare(
                'INSERT INTO deploy_integration_heartbeats (' . implode(',', $columns) . ') '
                . 'VALUES (' . implode(',', array_fill(0, count($columns), '?')) . ')'
            );
            $insert->bind_param(str_repeat('s', count($columns)), ...array_values($this->saved));
            $insert->execute();
        }
    }

    public function testOnlyAFullScanSetsTheDurationAndTheGraceKeepsIt(): void
    {
        $this->completed(1200000, ['folders' => 40, 'unchanged' => 0, 'scan' => 'full', 'templates_outdated' => 2]);
        $row = $this->row();
        self::assertSame(1200000, (int) $row['last_full_scan_duration_ms']);
        // MySQL normalises JSON objects and may reorder keys; compare the content only.
        $stored = json_decode((string) $row['last_summary'], true);
        self::assertIsArray($stored);
        ksort($stored);
        self::assertSame(['folders' => 40, 'scan' => 'full', 'templates_outdated' => 2, 'unchanged' => 0], $stored);

        // A retry of due packages and a no-op run are short; the full scan stays the measure.
        $this->completed(4000, ['folders' => 1, 'unchanged' => 0, 'scan' => 'retry']);
        $this->completed(300, ['folders' => 0, 'unchanged' => 1]);
        $row = $this->row();
        self::assertSame(300, (int) $row['last_duration_ms']);
        self::assertSame(1200000, (int) $row['last_full_scan_duration_ms']);

        // A started report keeps both; the grace of the running full scan follows the last full scan.
        repo_record_run_report($this->db, ['source' => 'autoimporter', 'event' => 'started', 'run_id' => $this->runId(), 'interval_seconds' => 60]);
        $row = $this->row();
        self::assertSame(1200000, (int) $row['last_full_scan_duration_ms']);
        self::assertSame(2400, virtusphere_run_grace_seconds($row));

        // A legacy heartbeat drops the completion tuple, the full scan included.
        repo_touch_integration_heartbeat($this->db, 'autoimporter', '192.0.2.80', 60, 'legacy heartbeat');
        self::assertNull($this->row()['last_full_scan_duration_ms']);
    }

    public function testAnOlderScriptWithoutTheFieldKeepsTodaysRule(): void
    {
        $this->completed(906000, ['folders' => 40, 'unchanged' => 0]);
        $row = $this->row();
        self::assertNull($row['last_full_scan_duration_ms']);
        self::assertSame(1812, virtusphere_run_grace_seconds($row));
    }

    /**
     * @param array<string,int|string> $summary
     */
    private function completed(int $durationMs, array $summary): void
    {
        repo_record_run_report($this->db, [
            'source' => 'autoimporter', 'event' => 'completed', 'run_id' => $this->runId(),
            'interval_seconds' => 60, 'outcome' => 'ok', 'error_category' => null,
            'duration_ms' => $durationMs, 'detail' => null, 'summary' => $summary,
            'script_version' => 'autoimporter/2.5',
        ]);
    }

    /** @return array<string,mixed> */
    private function row(): array
    {
        $row = repo_fetch_one($this->db, "SELECT * FROM deploy_integration_heartbeats WHERE source = 'autoimporter'");
        self::assertNotNull($row);

        return $row;
    }

    private function runId(): string
    {
        return bin2hex(random_bytes(16));
    }
}
