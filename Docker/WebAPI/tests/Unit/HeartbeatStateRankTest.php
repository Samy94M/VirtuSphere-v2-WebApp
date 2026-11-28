<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/status.php';
require_once dirname(__DIR__, 2) . '/lib/status_vocabulary.php';
require_once dirname(__DIR__, 2) . '/lib/audit_vocabulary.php';
require_once dirname(__DIR__, 2) . '/lib/integration_health.php';

/**
 * SYS1: virtusphere_heartbeat_state_rank() does not know `degraded`, on purpose.
 *
 * Its arms are the stored states, and the audit's closed integration-state list
 * is pinned to them (AuditCodeVocabularyContractTest). `degraded` is a display
 * state of the maintenance row (TS1-K4): derived in the snapshot, never stored,
 * never audited as a transition. The internal roll-up ranks it by its tone
 * instead. An arm would add a word to the audit vocabulary that no transition
 * writes; this test keeps the decision and the reasons it rests on together.
 */
final class HeartbeatStateRankTest extends TestCase
{
    private const SOURCE_ROOT = __DIR__ . '/../..';

    public function testTheTokenRankDoesNotKnowDegraded(): void
    {
        // An unknown token falls to the default arm; a `degraded` arm would
        // change this, and with it the audit vocabulary pinned to the arms.
        self::assertSame(
            virtusphere_heartbeat_state_rank('unknown'),
            virtusphere_heartbeat_state_rank(VIRTUSPHERE_LIVENESS_STATE_DEGRADED),
            'degraded must stay out of the token rank (display state, ranked by its tone)'
        );
        self::assertNotContains(VIRTUSPHERE_LIVENESS_STATE_DEGRADED, VIRTUSPHERE_AUDIT_INTEGRATION_STATES);
        self::assertNotContains(VIRTUSPHERE_LIVENESS_STATE_DEGRADED, VIRTUSPHERE_HEARTBEAT_STATES);
    }

    public function testDegradedRanksByItsToneBetweenWarningAndDanger(): void
    {
        $degraded = status_tone_rank(status_tone_for('liveness', VIRTUSPHERE_LIVENESS_STATE_DEGRADED));

        self::assertSame(virtusphere_heartbeat_state_rank('missing'), $degraded, 'limited ranks like missing');
        self::assertGreaterThan(virtusphere_heartbeat_state_rank('warning'), $degraded);
        self::assertLessThan(virtusphere_heartbeat_state_rank('danger'), $degraded);
    }

    public function testNoStoredStateOrTransitionAuditProducesDegraded(): void
    {
        // The transition audit reads the stored derivation, not the snapshot
        // that adds `degraded`; the stored derivation never names it.
        $tasks = (string) file_get_contents(self::SOURCE_ROOT . '/lib/maintenance_tasks.php');
        self::assertSame(1, preg_match('/function maintenance_worker_audit_transitions\(.*?\n\}/s', $tasks, $audit), 'maintenance_worker_audit_transitions() not found');
        self::assertStringContainsString('repo_integration_status_rows($db)', $audit[0]);
        self::assertStringNotContainsString('integration_health_', $audit[0], 'the audit must not read the display snapshot');

        $heartbeats = (string) file_get_contents(self::SOURCE_ROOT . '/lib/repo/heartbeats.php');
        $status = (string) file_get_contents(self::SOURCE_ROOT . '/lib/status.php');
        self::assertSame(1, preg_match('/function virtusphere_integration_row_state\(.*?\n\}/s', $status, $rowState), 'virtusphere_integration_row_state() not found');
        foreach (['lib/repo/heartbeats.php' => $heartbeats, 'virtusphere_integration_row_state()' => $rowState[0]] as $where => $source) {
            self::assertStringNotContainsString('DEGRADED', $source, $where . ' must not produce the display state');
            self::assertStringNotContainsString("'degraded'", $source, $where . ' must not produce the display state');
        }
    }
}
