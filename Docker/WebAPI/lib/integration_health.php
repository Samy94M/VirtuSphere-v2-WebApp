<?php

declare(strict_types=1);

/**
 * One request-scoped health snapshot for System status and Dashboard. Every
 * age calculation receives the same clock value so tiles cannot disagree at a
 * threshold boundary.
 */

require_once __DIR__ . '/constants.php';
require_once __DIR__ . '/status.php';
require_once __DIR__ . '/status_vocabulary.php';
require_once __DIR__ . '/esxi_inventory.php';
require_once __DIR__ . '/repo/ansible_activity.php';
require_once __DIR__ . '/repo/ansible_preflight.php';
require_once __DIR__ . '/ansible_test_config.php';
require_once __DIR__ . '/repo/credentials.php';
require_once __DIR__ . '/repo/heartbeats.php';
// Refused machine accesses are what separates "rejected" from "never set up".
require_once __DIR__ . '/repo/log.php';

/**
 * @return array<string,mixed>
 */
function integration_health_snapshot(mysqli $db, ?int $now = null): array
{
    $now ??= time();
    $rows = array_map(
        static fn (array $entry): array => integration_health_maintenance_entry($entry, $now),
        integration_health_site_evidence_rows(repo_integration_status_rows($db, $now), $now)
    );
    $bySource = [];
    foreach ($rows as $row) {
        $bySource[(string) $row['source']] = $row;
    }

    $syncRows = repo_integration_rows_for_sources($rows, VIRTUSPHERE_INTEGRATION_MECM_SYNC_SOURCES);
    $siteRows = repo_integration_rows_for_sources($rows, VIRTUSPHERE_INTEGRATION_MECM_SITE_SOURCES);
    $internalRows = repo_integration_rows_for_sources($rows, VIRTUSPHERE_INTEGRATION_INTERNAL_SOURCES);
    $maintenanceEntry = $bySource[VIRTUSPHERE_INTEGRATION_SOURCE_MAINTENANCE] ?? null;
    // The two groups keep their own state and are never collapsed on the
    // Dashboard or the detail panel; 'mecm' is a worst-of ONLY for the System
    // status overview nav card ("something in the MECM area needs attention").
    $mecmRows = array_merge($syncRows, $siteRows);
    $syncReportCount = count(array_filter($syncRows, static fn (array $entry): bool => $entry['row'] !== null));
    $siteReportCount = count(array_filter($siteRows, static fn (array $entry): bool => $entry['row'] !== null));

    // The installer registers all four MECM tasks (three syncs plus site-health)
    // on the same host, so a fresh report arriving from a second IP is equally
    // suspicious for any of them; the mismatch warning spans all four sources.
    $freshIps = [];
    foreach ($mecmRows as $entry) {
        $row = $entry['row'];
        if ($row === null || trim((string) ($row['last_ip'] ?? '')) === '') {
            continue;
        }
        $seen = virtusphere_evidence_timestamp(isset($row['last_seen_at']) ? (string) $row['last_seen_at'] : null, $now);
        $freshFor = max(
            (int) ($row['interval_seconds'] ?? 0) * VIRTUSPHERE_HEARTBEAT_WARN_MULTIPLIER,
            VIRTUSPHERE_HEARTBEAT_WARN_FLOOR_SECONDS
        );
        if ($seen !== null && ($now - $seen) <= $freshFor) {
            $freshIps[(string) $row['last_ip']][] = (string) $entry['source'];
        }
    }

    $ansibleIntervalHours = ansible_test_interval_hours($db);
    $preflightStates = repo_ansible_preflight_states($db);
    $ansibleCredentials = repo_credentials_by_type($db, VIRTUSPHERE_CREDENTIAL_TYPE_ANSIBLE);
    // Actual mission history is a second, display-only signal. It never enters
    // ansible_preflight_ampel(): a successful start/shutdown job does not prove
    // the SFTP, callback and allowlist checks of the dedicated full test.
    // The reader takes the credential ids this loop is about to render: one
    // indexed lookup each beats a window function over the whole unpurged
    // mission history, and the bound is visible right where it is paid.
    $missionJobs = repo_latest_completed_ansible_mission_jobs(
        $db,
        array_map(static fn (array $credential): int => (int) $credential['id'], $ansibleCredentials)
    );
    $ansibleRows = [];
    $ansibleWorst = null;
    foreach ($ansibleCredentials as $credential) {
        $credentialId = (int) $credential['id'];
        $stateRow = $preflightStates[$credentialId] ?? null;
        // Same derivation as the badge on the Credentials page. This used to be
        // a second copy of that match, so the staleness axis would have landed
        // on one page only and the two would have disagreed about the same row.
        $state = ansible_preflight_ampel($stateRow, $now, $ansibleIntervalHours);
        if ($ansibleWorst === null || virtusphere_heartbeat_state_rank($state) > virtusphere_heartbeat_state_rank($ansibleWorst)) {
            $ansibleWorst = $state;
        }
        $ansibleRows[] = [
            'credential' => $credential,
            'state_row' => $stateRow,
            'state' => $state,
            'last_mission_job' => $missionJobs[$credentialId] ?? null,
        ];
    }

    $esxiRows = esxi_inventory_summaries($db);
    $intervalHours = esxi_inventory_interval_hours($db);
    // Stays null when no ESXi credential exists at all, and the dashboard hides
    // its tile on that: a permanently grey tile for a feature nobody configured
    // is noise. Fetch health only, like every other rollup here; a free licence
    // or an HA cluster is a property of a *successful* pull and surfaces as its
    // own badge (esxi_capability_warnings()), never as this colour.
    $esxiWorst = null;
    foreach ($esxiRows as &$entry) {
        $entry['health'] = esxi_inventory_ampel($entry['state'], $intervalHours, $now);
        if ($esxiWorst === null || virtusphere_heartbeat_state_rank($entry['health']) > virtusphere_heartbeat_state_rank($esxiWorst)) {
            $esxiWorst = $entry['health'];
        }
    }
    unset($entry);

    return [
        'generated_at' => gmdate('Y-m-d H:i:s', $now),
        'now' => $now,
        'rows' => $rows,
        'by_source' => $bySource,
        'mecm_sync' => ['rows' => $syncRows, 'state' => repo_integration_worst_state($syncRows), 'report_count' => $syncReportCount, 'has_reports' => $syncReportCount > 0],
        'mecm_site' => ['rows' => $siteRows, 'state' => repo_integration_worst_state($siteRows), 'site_state' => integration_health_site_group_state($siteRows), 'report_count' => $siteReportCount, 'has_reports' => $siteReportCount > 0],
        'mecm' => ['rows' => $mecmRows, 'state' => repo_integration_worst_state($mecmRows)],
        'internal' => ['rows' => $internalRows, 'state' => integration_health_internal_state($internalRows)],
        'mecm_fresh_ips' => $freshIps,
        'mecm_ip_mismatch' => count($freshIps) > 1,
        // Refused machine accesses within the last day. Without this, "configured
        // but rejected" and "never configured" render identically as a grey row,
        // and the commonest setup mistake in the product is invisible: the task
        // runs every minute against a closed IP gate, and the portal looks like a
        // server where MECM was never installed.
        'machine_api_denials' => repo_recent_machine_api_denial_summary($db, VIRTUSPHERE_MACHINE_API_DENIAL_WINDOW_SECONDS),
        'ansible' => ['rows' => $ansibleRows, 'state' => $ansibleWorst, 'interval_hours' => $ansibleIntervalHours],
        // ansible_selected is what esxi_inventory_automation_blocker() needs as
        // its third input, and it is resolved here rather than in the renderer:
        // this function already resolves the interval, and no other renderer on
        // the page reaches into the database itself.
        'esxi' => [
            'rows' => $esxiRows,
            'state' => $esxiWorst,
            'interval_hours' => $intervalHours,
            'ansible_selected' => esxi_inventory_ansible_resolution($db)['credential_id'] !== null,
            // The fourth input of esxi_inventory_automation_blocker(). The pull is
            // a deploy JOB, so a dead deploy worker stops the cycle as thoroughly
            // as a switched-off interval, and the cadence line must say so instead
            // of promising a cycle nobody drives.
            'deploy_worker_alive' => integration_deploy_worker_alive($bySource),
            'maintenance_alive' => integration_maintenance_alive($maintenanceEntry),
        ],
    ];
}

/**
 * The self-report of the maintenance worker, written by maintenance_worker_run_
 * once() and read back by integration_health_maintenance_entry(). One owner for
 * both directions, so the format the portal parses is the format the worker
 * writes.
 *
 * @param list<string> $failedJobs
 */
function integration_maintenance_heartbeat_detail(array $failedJobs): string
{
    return $failedJobs === [] ? 'loop ok' : 'failed jobs: ' . implode(', ', $failedJobs);
}

/**
 * The failed job names of a maintenance report, or an empty list when the detail
 * is not a failure report of that format. Only job-name characters are accepted:
 * the names end up in a visible hint, and a detail somebody else wrote must not
 * smuggle text into it.
 *
 * @return list<string>
 */
function integration_maintenance_failed_jobs(?string $detail): array
{
    $prefix = 'failed jobs: ';
    $detail = (string) $detail;
    if (!str_starts_with($detail, $prefix)) {
        return [];
    }
    $jobs = [];
    foreach (explode(', ', substr($detail, strlen($prefix))) as $job) {
        if (preg_match('/^[a-z][a-z0-9_:-]*$/', $job) === 1) {
            $jobs[] = $job;
        }
    }

    return array_values(array_unique($jobs));
}

/**
 * TS1-K4 (G2-6): the maintenance service that runs but whose jobs fail is
 * `degraded` ("Beeinträchtigt"), not `danger` ("Nicht erreichbar"). The stored
 * row cannot tell the two apart by its status alone, because both are `fail`;
 * what separates them is whether the service still reports on time, which is
 * `last_checked_at` (every report, failing or not) against the same thresholds
 * a healthy row is judged by. Only a current check with named jobs is degraded;
 * a late or unparseable failure keeps the old state, and with it the restart
 * hint, because then nothing establishes that the service is still running.
 *
 * Every other source, and every non-failing maintenance row, passes unchanged.
 *
 * @param array{source:string,row:array|null,state:string} $entry
 * @return array{source:string,row:array|null,state:string,failed_jobs?:list<string>}
 */
function integration_health_maintenance_entry(array $entry, int $now): array
{
    $row = $entry['row'] ?? null;
    if ((string) $entry['source'] !== VIRTUSPHERE_INTEGRATION_SOURCE_MAINTENANCE
        || $row === null
        || (string) ($row['last_status'] ?? '') !== VIRTUSPHERE_HEARTBEAT_STATUS_FAIL
    ) {
        return $entry;
    }
    $jobs = integration_maintenance_failed_jobs(isset($row['last_detail']) ? (string) $row['last_detail'] : null);
    $checked = virtusphere_heartbeat_staleness(
        isset($row['last_checked_at']) ? (string) $row['last_checked_at'] : null,
        (int) ($row['interval_seconds'] ?? 0),
        null,
        $now
    );
    if ($jobs === [] || $checked !== 'ok') {
        return $entry;
    }
    $entry['state'] = VIRTUSPHERE_LIVENESS_STATE_DEGRADED;
    $entry['failed_jobs'] = $jobs;

    return $entry;
}

/**
 * The worst state of the internal services. `degraded` is a display state the
 * token rank of lib/status.php does not know, so it is compared by its tone
 * (status_tone_rank(), the scale the System status headline uses); the other
 * rows keep the token roll-up. Ties go to the stored state.
 *
 * @param list<array{source:string,row:array|null,state:string}> $rows
 */
function integration_health_internal_state(array $rows): string
{
    $stored = array_values(array_filter(
        $rows,
        static fn (array $entry): bool => (string) $entry['state'] !== VIRTUSPHERE_LIVENESS_STATE_DEGRADED
    ));
    $worst = repo_integration_worst_state($stored);
    if (count($stored) === count($rows)) {
        return $worst;
    }

    return status_tone_rank(status_tone_for('liveness', VIRTUSPHERE_LIVENESS_STATE_DEGRADED)) > status_tone_rank(status_tone_for('liveness', $worst))
        ? VIRTUSPHERE_LIVENESS_STATE_DEGRADED
        : $worst;
}

/**
 * Whether the maintenance service is driving its interval jobs, for the ESXi
 * cadence line. A degraded service still runs; it stops driving the inventory
 * cycle only when `esxi-inventory` is one of the jobs that fail.
 *
 * @param array{source:string,row:array|null,state:string,failed_jobs?:list<string>}|null $entry
 */
function integration_maintenance_alive(?array $entry): bool
{
    if ($entry === null || ($entry['row'] ?? null) === null) {
        return false;
    }
    $state = (string) $entry['state'];
    if ($state === VIRTUSPHERE_LIVENESS_STATE_DEGRADED) {
        return !in_array('esxi-inventory', $entry['failed_jobs'] ?? [], true);
    }

    return $state === 'ok';
}

/**
 * Keep reporter availability separate from the retained site verdict. Both
 * cards and dashboard receive these axes at the snapshot's one clock value.
 * @param list<array{source:string,row:array|null,state:string}> $rows
 * @return list<array{source:string,row:array|null,state:string,result_state?:string,site_state?:string,reporter_state?:string}>
 */
function integration_health_site_evidence_rows(array $rows, int $now): array
{
    foreach ($rows as &$entry) {
        if (!in_array($entry['source'], VIRTUSPHERE_INTEGRATION_MECM_SITE_SOURCES, true) || $entry['row'] === null) {
            continue;
        }
        $entry['result_state'] = virtusphere_site_completed_state($entry['row'], $now);
        $entry['site_state'] = virtusphere_site_state($entry['row'], $now);
        $entry['reporter_state'] = virtusphere_site_reporter_state($entry['row'], $now);
        $entry['state'] = $entry['reporter_state'] === 'warning' ? 'warning' : $entry['result_state'];
    }
    unset($entry);

    return $rows;
}

/**
 * The one state the group heading and the Dashboard tile show for the MECM
 * site, in the site's own words: `none` before any report, `overdue` while the
 * reporter is late (the reporter axis, not a MECM verdict), otherwise the
 * assessed verdict (ok, warning, limited, critical, unknown).
 *
 * @param list<array{source:string,row:array|null,state:string,site_state?:string,reporter_state?:string}> $rows
 */
function integration_health_site_group_state(array $rows): string
{
    foreach ($rows as $entry) {
        if (($entry['row'] ?? null) === null) {
            continue;
        }
        if (($entry['reporter_state'] ?? '') === 'warning') {
            return 'overdue';
        }

        return (string) ($entry['site_state'] ?? VIRTUSPHERE_MECM_SITE_VERDICT_UNKNOWN);
    }

    return 'none';
}

/**
 * Whether the deploy worker's own status row is currently healthy.
 *
 * Reads the state the page already derived rather than re-deriving staleness:
 * the row and the cadence line have to agree, and two derivations of "stale" is
 * exactly how they would drift apart. A missing row (a stack that never ran the
 * worker) counts as not alive, because nothing has ever proven otherwise.
 *
 * @param array<string, array{source:string,row:array|null,state:string}> $bySource
 */
function integration_deploy_worker_alive(array $bySource): bool
{
    $entry = $bySource[VIRTUSPHERE_INTEGRATION_SOURCE_DEPLOY_WORKER] ?? null;
    if ($entry === null || ($entry['row'] ?? null) === null) {
        return false;
    }

    return in_array((string) $entry['state'], ['ok', 'legacy'], true);
}

/**
 * The same answer for a page that needs only this one fact and not a whole
 * snapshot (the Credentials list). Reuses repo_integration_status_rows(), so the
 * staleness derivation stays single-sourced.
 */
function integration_deploy_worker_alive_now(mysqli $db, ?int $now = null): bool
{
    $entry = integration_deploy_worker_status_now($db, $now);

    return $entry !== null && integration_deploy_worker_alive([
        VIRTUSPHERE_INTEGRATION_SOURCE_DEPLOY_WORKER => $entry,
    ]);
}

/**
 * The worker row and its derived state, evaluated on the caller's clock.
 *
 * @return array{source:string,row:array|null,state:string,report_overdue?:bool}|null
 */
function integration_deploy_worker_status_now(mysqli $db, ?int $now = null): ?array
{
    $bySource = [];
    foreach (repo_integration_status_rows($db, $now ?? time()) as $row) {
        $bySource[(string) $row['source']] = $row;
    }

    return $bySource[VIRTUSPHERE_INTEGRATION_SOURCE_DEPLOY_WORKER] ?? null;
}
