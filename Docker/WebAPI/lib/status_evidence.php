<?php

declare(strict_types=1);

require_once __DIR__ . '/mecm_site_assessment.php';

const VIRTUSPHERE_STATUS_EVIDENCE_FUTURE_SKEW_SECONDS = 300;

function virtusphere_evidence_timestamp(?string $value, int $now): ?int
{
    if ($value === null || trim($value) === '') {
        return null;
    }
    $timestamp = strtotime($value . ' UTC');

    return $timestamp === false || $timestamp > $now + VIRTUSPHERE_STATUS_EVIDENCE_FUTURE_SKEW_SECONDS
        ? null
        : $timestamp;
}

/** One completed sync run; missing or invalid time is not current evidence. */
function virtusphere_run_completed_state(array $row, ?int $now = null): string
{
    $outcome = (string) ($row['last_status'] ?? '');
    $current = $now ?? time();
    $resultAt = isset($row['last_result_at']) ? (string) $row['last_result_at'] : null;
    if (virtusphere_evidence_timestamp($resultAt, $current) === null) {
        return 'unknown';
    }
    if ($outcome === VIRTUSPHERE_RUN_OUTCOME_FAIL) {
        return 'danger';
    }
    $stale = virtusphere_heartbeat_staleness($resultAt, (int) ($row['interval_seconds'] ?? 0), null, $current);
    if (in_array($stale, ['danger', 'warning'], true)) {
        return $stale;
    }

    return match ($outcome) {
        VIRTUSPHERE_RUN_OUTCOME_OK => 'ok',
        VIRTUSPHERE_RUN_OUTCOME_WARNING => 'warning',
        default => 'unknown',
    };
}

// A normal autoimporter scan of many folders takes 15-20 min, longer than the
// fixed run grace, so every run turned red and back on completion (AI1). A run
// therefore also gets this multiple of the duration its last `completed`
// reported; no per-source number. The duration part is capped, so one run that
// hung and still completed late cannot hide the next hang for a day.
const VIRTUSPHERE_RUN_DURATION_GRACE_FACTOR = 2;
const VIRTUSPHERE_RUN_DURATION_GRACE_MAX_SECONDS = 21600;

/**
 * How long a run in progress may take before it counts as overdue:
 * max(3x interval, 60s, RUN_GRACE, FACTOR x last completed duration). A
 * `started` report keeps last_duration_ms, so it is the previous run's length.
 * The autoimporter also reports which runs were full scans (SY3-a); the larger
 * of the last duration and the last full scan's duration counts, so a short
 * retry of due packages no longer shrinks the grace of the next full scan.
 * Without either (first run, legacy history, older script) only the fixed
 * floors apply.
 */
function virtusphere_run_grace_seconds(array $row): int
{
    $grace = max(
        (int) ($row['interval_seconds'] ?? 0) * VIRTUSPHERE_HEARTBEAT_WARN_MULTIPLIER,
        VIRTUSPHERE_HEARTBEAT_WARN_FLOOR_SECONDS,
        VIRTUSPHERE_RUN_GRACE_SECONDS
    );
    $durationMs = 0;
    foreach (['last_duration_ms', 'last_full_scan_duration_ms'] as $column) {
        $value = $row[$column] ?? null;
        if (is_numeric($value) && (int) $value > $durationMs) {
            $durationMs = (int) $value;
        }
    }
    if ($durationMs <= 0) {
        return $grace;
    }
    $expected = (int) ceil(((int) $durationMs / 1000) * VIRTUSPHERE_RUN_DURATION_GRACE_FACTOR);

    return max($grace, min($expected, VIRTUSPHERE_RUN_DURATION_GRACE_MAX_SECONDS));
}

/**
 * Whether a sync reporter itself is late, as opposed to reporting on time with a
 * non-green outcome. Both read "warning", and they need opposite instructions: a
 * late reporter points at Task Scheduler, a punctual run with open points does
 * not, because restarting a task that reports every few seconds clears nothing.
 * Late means no in-time evidence: the completed result (or, for a legacy
 * reporter, its heartbeat) is past the warn threshold, or a reported start has
 * outlived its grace. A missing row or unreadable timestamp is late as well:
 * nothing proves the task is alive.
 */
function virtusphere_run_report_overdue(?array $row, ?int $now = null): bool
{
    if ($row === null) {
        return true;
    }
    $current = $now ?? time();
    $interval = (int) ($row['interval_seconds'] ?? 0);
    $event = (string) ($row['last_event'] ?? VIRTUSPHERE_INTEGRATION_EVENT_HEARTBEAT);
    if ($event === VIRTUSPHERE_RUN_EVENT_STARTED) {
        $attemptTs = virtusphere_evidence_timestamp(isset($row['last_attempt_at']) ? (string) $row['last_attempt_at'] : null, $current);

        return $attemptTs === null || ($current - $attemptTs) > virtusphere_run_grace_seconds($row);
    }
    $evidenceAt = $event === VIRTUSPHERE_RUN_EVENT_COMPLETED ? ($row['last_result_at'] ?? null) : ($row['last_seen_at'] ?? null);

    return virtusphere_heartbeat_staleness($evidenceAt !== null ? (string) $evidenceAt : null, $interval, null, $current) !== 'ok';
}

/** Freshness of the completed site report, independent of its verdict. */
function virtusphere_site_evidence_freshness(array $row, ?int $now = null): string
{
    $current = $now ?? time();
    $resultAt = isset($row['last_result_at']) ? (string) $row['last_result_at'] : null;
    $timestamp = virtusphere_evidence_timestamp($resultAt, $current);
    if ($timestamp === null) {
        return 'unknown';
    }
    $freshFor = max(
        (int) ($row['interval_seconds'] ?? 0) * VIRTUSPHERE_HEARTBEAT_WARN_MULTIPLIER,
        VIRTUSPHERE_HEARTBEAT_WARN_FLOOR_SECONDS
    );
    if (($current - $timestamp) > $freshFor) {
        return 'stale';
    }

    return 'ok';
}

/** The reporter can be overdue without a critical MECM site verdict. */
function virtusphere_site_reporter_state(array $row, ?int $now = null): string
{
    $freshness = virtusphere_site_evidence_freshness($row, $now);

    return $freshness === 'stale' ? 'warning' : $freshness;
}

/**
 * Site evidence never invents MECM criticality from age or provider faults. A
 * critical MECM verdict whose critical parts are all supporting types ranks as
 * a warning ("limited"), see lib/mecm_site_assessment.php.
 */
function virtusphere_site_completed_state(array $row, ?int $now = null): string
{
    $state = virtusphere_site_state($row, $now);

    return in_array($state, ['stale', 'unknown'], true) ? $state : mecm_site_verdict_rank_state($state);
}

/**
 * The site state in its own words (ok, warning, limited, critical, unknown) or
 * the freshness (stale, unknown) when the last result is no current evidence.
 */
function virtusphere_site_state(array $row, ?int $now = null): string
{
    $freshness = virtusphere_site_evidence_freshness($row, $now);
    if ($freshness !== 'ok') {
        return $freshness;
    }

    return mecm_site_assessment($row)['verdict'];
}
