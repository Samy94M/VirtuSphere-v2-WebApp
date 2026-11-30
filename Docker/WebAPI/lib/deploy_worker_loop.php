<?php

declare(strict_types=1);

require_once __DIR__ . '/db.php';
require_once __DIR__ . '/deploy_constants.php';
require_once __DIR__ . '/errors.php';
require_once __DIR__ . '/repo/deploy_jobs.php';
require_once __DIR__ . '/worker_heartbeat.php';
require_once __DIR__ . '/worker_database_connect.php';
require_once __DIR__ . '/worker_stop_signal.php';
require_once __DIR__ . '/deploy_worker_outcome.php';
require_once __DIR__ . '/deploy_worker_mission.php';
require_once __DIR__ . '/ansible_test_process.php';
require_once __DIR__ . '/ansible_test_config.php';

/**
 * The deploy worker's CLI shell: option parsing, the database connection with
 * its reconnect policy, the claim loop and the worker identity.
 *
 * Nothing here knows what a job does. That separation is what lets the two job
 * processors change without touching the loop's failure handling, which is the
 * part that decides whether a database outage costs a running playbook.
 */
/**
 * @param list<string> $argv
 * @return array{loop:bool,once:bool,sleep:int,cleanup:bool}
 */
function deploy_worker_options(array $argv): array
{
    $options = [
        'loop' => in_array('--loop', $argv, true),
        'once' => in_array('--once', $argv, true),
        'sleep' => VIRTUSPHERE_DEPLOY_WORKER_SLEEP_SECONDS,
        'cleanup' => !in_array('--keep-local-artifacts', $argv, true),
    ];

    foreach ($argv as $arg) {
        if (str_starts_with($arg, '--sleep=')) {
            $options['sleep'] = max(1, min(60, (int) substr($arg, 8)));
        }
    }

    if (!$options['loop']) {
        $options['once'] = true;
    }

    return $options;
}

/** @param list<string> $argv */
function deploy_worker_main(array $argv): int
{
    $options = deploy_worker_options($argv);
    $workerId = deploy_worker_id();
    worker_install_stop_handler(VIRTUSPHERE_INTEGRATION_SOURCE_DEPLOY_WORKER);
    $db = deploy_worker_connect_db($options);
    if ($db === null) {
        fwrite(STDERR, "[deploy-worker] stopping before database use\n");

        return 0;
    }

    $lastAnsibleScheduleCheck = 0;
    $ansibleTestProcess = null;
    register_shutdown_function(static function () use (&$ansibleTestProcess): void {
        ansible_test_process_stop($ansibleTestProcess);
    });
    do {
        if (!$options['once'] && worker_stop_requested()) {
            fwrite(STDERR, "[deploy-worker] stopping: no job in flight\n");

            return 0;
        }
        worker_heartbeat_touch();
        try {
            deploy_worker_report_alive($db);
            ansible_test_process_reap($ansibleTestProcess);
            $claimed = deploy_worker_run_once($db, $workerId, $options);
            if (!$claimed && !$options['once'] && !worker_stop_requested()
                && time() - $lastAnsibleScheduleCheck >= VIRTUSPHERE_ANSIBLE_TEST_SCHEDULE_CHECK_SECONDS) {
                $lastAnsibleScheduleCheck = time();
                try {
                    if ($ansibleTestProcess === null && ansible_test_interval_hours($db) > 0
                        && deploy_claim_state_allows_new_work(repo_deploy_claim_state($db)['state'])) {
                        $ansibleTestProcess = ansible_test_process_start();
                    }
                } catch (mysqli_sql_exception $exception) {
                    throw $exception;
                } catch (Throwable $exception) {
                    // Diagnostics must not terminate the deployment worker.
                    fwrite(STDERR, '[deploy-worker] Ansible full test: ' . virtusphere_redact_log_text($exception->getMessage()) . "\n");
                }
            }
        } catch (mysqli_sql_exception|DeployWorkerOutcomeUnpersisted $exception) {
            if ($options['once']) {
                throw $exception;
            }
            fwrite(STDERR, '[deploy-worker] Database error, reconnecting: ' . virtusphere_redact_log_text($exception->getMessage()) . "\n");
            $db = deploy_worker_connect_db($options);
            if ($db === null) {
                fwrite(STDERR, "[deploy-worker] stopping during database reconnect\n");

                return 0;
            }
            // Sleep before retrying. `continue` used to skip it, so a PERMANENT
            // SQL error (a dropped grant, a full disk, a schema mismatch) turned
            // the loop into a hot spin: it reconnected and failed thousands of
            // times a second, filling the log and pinning a core, and nothing in
            // the portal said anything at all. The reconnect helper waits on its
            // own attempts, but a successful reconnect followed by a failing query
            // never reached it.
            worker_idle_wait((int) $options['sleep']);
            if (worker_stop_requested()) {
                return 0;
            }
            continue;
        }
        if ($options['once']) {
            return $claimed ? 0 : 2;
        }
        if (!$claimed) {
            worker_idle_wait((int) $options['sleep']);
        }
    } while (true);
}

/** @param array{loop:bool,once:bool,sleep:int,cleanup:bool} $options */
function deploy_worker_connect_db(array $options): ?mysqli
{
    return worker_database_connect(
        $options,
        'deploy-worker',
        static function (mysqli $db): void {
            // Every connect AND every reconnect: the gap in front of this
            // moment was unobserved, so the reaper waits out its grace before
            // it calls anybody else dead (deploy_reap_observer_is_blind).
            deploy_reap_observer_since(time());
        }
    );
}

function deploy_worker_run_once(mysqli $db, string $workerId, array $options): bool
{
    deploy_worker_reap_stale_jobs($db);

    $job = repo_claim_next_deploy_job($db, $workerId);
    if ($job === null) {
        return false;
    }

    // FPM resets request state automatically; this process is a permanent
    // loop, so each claimed job establishes its own one-sample clock context.
    virtusphere_request_now_reset();

    // ADR-0032: every log line this job produces carries the job's stored
    // correlation id; a legacy job without one falls back to the worker's
    // process id. Dropped again in finally so the ids of two consecutive
    // jobs cannot bleed into each other.
    virtusphere_correlation_adopt(isset($job['correlation_id']) ? (string) $job['correlation_id'] : null);
    try {
        deploy_worker_process_job($db, $job, $workerId, $options);
    } finally {
        virtusphere_correlation_adopt(null);
    }
    return true;
}

function deploy_worker_id(): string
{
    $host = gethostname() ?: 'worker';
    return $host . ':' . getmypid();
}
