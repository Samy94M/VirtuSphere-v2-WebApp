<?php

declare(strict_types=1);

/**
 * SY3-a (MECM-B, 28.11.2026): the duration of the autoimporter's last full scan.
 *
 *  - `deploy_integration_heartbeats.last_full_scan_duration_ms` is written only
 *    by a `completed` report whose summary says `scan = full`
 *    (autoimporter/2.5). A retry of due packages or a no-op run leaves it as it
 *    is, so a short retry no longer shrinks the grace of the next full scan.
 *  - `virtusphere_run_grace_seconds()` takes the larger of the last duration and
 *    this one. NULL (older script, first run, legacy heartbeat) keeps today's
 *    rule.
 *
 * Additive (class A in docs/operations/upgrade-recovery.md): older code neither
 * reads nor writes the column. No backfill: before this release no report said
 * which runs were full scans. Idempotent through migrator_add_column().
 */
function migrate_0075_heartbeat_full_scan_duration(mysqli $db): void
{
    migrator_add_column($db, 'deploy_integration_heartbeats', 'last_full_scan_duration_ms', 'INT UNSIGNED NULL');
}
