<?php

declare(strict_types=1);

if (PHP_SAPI !== 'cli') {
    http_response_code(404);
    exit;
}

/**
 * The claim pause of the deploy service from the Docker host (CP1).
 *
 * Step 3.1 of the update runbook stops the intake of new deploy jobs before the
 * services go down. The System status button does that in the browser; this
 * command does the same from the shell of the maintenance window, through the
 * same owner (`deploy_claim_pause_with_audit()`), so the CAS, the idempotence
 * and the one audit row per real change are the portal's own.
 *
 * It reports and it pauses. It does not resume: the runbook resumes only after
 * the browser check of step 3.9, which needs the portal anyway, and a resume
 * command would be the one way to skip that check.
 *
 * Usage:
 *   php lib/deploy_claims.php --status [--wait[=<seconds>]]
 *   php lib/deploy_claims.php --pause --actor=<user id> [--wait[=<seconds>]]
 *
 * Exit codes (all modes, from the state reached at the end):
 *   0  ready: no new job is taken, no job is running or cancelling
 *   1  intake stopped, but a job is still running or cancelling (also a --wait that ran out)
 *   2  usage error or a refused --actor; nothing was changed
 *   3  intake is open (`accepting`); nothing has been paused
 *   any other code: an error, reported on STDERR (database unreachable, for instance)
 */

require_once __DIR__ . '/errors.php';
require_once __DIR__ . '/cli_actor.php';
require_once __DIR__ . '/db.php';
require_once __DIR__ . '/deploy_claim_control.php';
require_once __DIR__ . '/permissions.php';
require_once __DIR__ . '/remote_execution_constants.php';
require_once __DIR__ . '/repo/helpers.php';

const VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_READY = 0;
const VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_BUSY = 1;
const VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_USAGE = 2;
const VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_ACCEPTING = 3;

/** --wait without a value, and the longest wait one call may ask for. */
const VIRTUSPHERE_DEPLOY_CLAIMS_WAIT_DEFAULT_SECONDS = 900;
const VIRTUSPHERE_DEPLOY_CLAIMS_WAIT_MAX_SECONDS = 86400;
/** How often --wait reads the jobs again, and how often it reports while nothing changes. */
const VIRTUSPHERE_DEPLOY_CLAIMS_WAIT_POLL_SECONDS = 5;
const VIRTUSPHERE_DEPLOY_CLAIMS_WAIT_REPORT_SECONDS = 60;

/** The permission the System status button checks; the CLI actor must hold it too. */
const VIRTUSPHERE_DEPLOY_CLAIMS_PERMISSION = 'system.config';

const VIRTUSPHERE_DEPLOY_CLAIMS_USAGE = "usage: php lib/deploy_claims.php --status [--wait[=<seconds>]]\n"
    . "       php lib/deploy_claims.php --pause --actor=<user id> [--wait[=<seconds>]]\n";

/**
 * Splits the arguments. Exactly one of --status and --pause; --actor only with,
 * and required for, --pause; --wait at most once. Anything else is null.
 *
 * @param list<string> $arguments the arguments after the script name
 * @return array{mode:string,actor:?string,wait:?int}|null
 */
function deploy_claims_parse_arguments(array $arguments): ?array
{
    $mode = null;
    $actor = null;
    $wait = null;
    foreach ($arguments as $argument) {
        if ($argument === '--status' || $argument === '--pause') {
            if ($mode !== null) {
                return null;
            }
            $mode = substr($argument, 2);
        } elseif (str_starts_with($argument, '--actor=') && $actor === null) {
            $actor = substr($argument, strlen('--actor='));
        } elseif ($argument === '--wait' && $wait === null) {
            $wait = VIRTUSPHERE_DEPLOY_CLAIMS_WAIT_DEFAULT_SECONDS;
        } elseif (str_starts_with($argument, '--wait=') && $wait === null) {
            $raw = substr($argument, strlen('--wait='));
            if (preg_match('/^[1-9][0-9]{0,5}$/', $raw) !== 1 || (int) $raw > VIRTUSPHERE_DEPLOY_CLAIMS_WAIT_MAX_SECONDS) {
                return null;
            }
            $wait = (int) $raw;
        } else {
            return null;
        }
    }
    if ($mode === null || ($mode === 'pause') !== ($actor !== null)) {
        return null;
    }

    return ['mode' => $mode, 'actor' => $actor, 'wait' => $wait];
}

/**
 * Why this user may not be named as the actor of a pause, or null when they may.
 *
 * The id lands in `claim_changed_by` and on the audit row, both of which the
 * portal shows as "who paused". Naming a user the portal would have refused, or
 * one that no longer exists (deploy_logs.user_id is a foreign key, so an unknown
 * id would roll the pause back at its last write), would make that record wrong.
 */
function deploy_claims_actor_refusal(mysqli $db, int $userId): ?string
{
    $row = repo_fetch_one($db, 'SELECT id, role, is_active FROM deploy_users WHERE id = ? LIMIT 1', 'i', [$userId]);
    if ($row === null) {
        return 'no deploy user has the id ' . $userId;
    }
    if ((int) $row['is_active'] !== 1) {
        return 'the deploy user ' . $userId . ' is deactivated';
    }
    if (!role_has_permission((string) $row['role'], VIRTUSPHERE_DEPLOY_CLAIMS_PERMISSION)) {
        return 'the deploy user ' . $userId . ' does not hold ' . VIRTUSPHERE_DEPLOY_CLAIMS_PERMISSION . ', which the portal button requires';
    }

    return null;
}

/** The exit code a window status stands for. */
function deploy_claims_exit_code(array $status): int
{
    if ($status['claim']['state'] === VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING) {
        return VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_ACCEPTING;
    }

    return $status['ready'] ? VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_READY : VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_BUSY;
}

/** @param list<int> $ids */
function deploy_claims_id_list(array $ids): string
{
    return $ids === [] ? 'none' : implode(', ', $ids);
}

/** Prints the window status, one fact per line, and the verdict last. */
function deploy_claims_report(array $status): void
{
    $claim = $status['claim'];
    $by = $claim['changed_by'] === null
        ? ''
        : ', by ' . ($claim['changed_by_name'] !== null ? $claim['changed_by_name'] . ' ' : '') . '(user ' . $claim['changed_by'] . ')';
    $since = $claim['changed_at'] === null ? '' : ' (since ' . $claim['changed_at'] . $by . ')';
    fwrite(STDOUT, 'claim_state: ' . $claim['state'] . $since . "\n");
    fwrite(STDOUT, 'running:     ' . deploy_claims_id_list($status['running']) . "\n");
    fwrite(STDOUT, 'cancelling:  ' . deploy_claims_id_list($status['cancelling']) . "\n");
    fwrite(STDOUT, 'queued:      ' . $status['queued']
        . ($status['scheduled'] > 0 ? ' (' . $status['scheduled'] . ' scheduled for later)' : '')
        . ($status['queued'] > 0 ? '; queued jobs may wait out the window' : '') . "\n");
    $uncertain = array_map(
        static fn (array $row): string => 'job ' . $row['job_id'] . ' (' . $row['units'] . ($row['units'] === 1 ? ' unit' : ' units') . ')',
        $status['uncertain']
    );
    fwrite(STDOUT, 'uncertain:   ' . ($uncertain === [] ? 'none' : implode(', ', $uncertain) . '; note them, do not cancel or requeue them') . "\n");

    $code = deploy_claims_exit_code($status);
    if ($code === VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_ACCEPTING) {
        fwrite(STDOUT, "verdict:     NOT PAUSED, the service still takes new jobs\n");

        return;
    }
    if ($code === VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_BUSY) {
        fwrite(STDOUT, "verdict:     WAIT, intake is stopped but a job is still running or cancelling\n");

        return;
    }
    fwrite(STDOUT, "verdict:     READY, no new job is taken and nothing is running or cancelling\n");
    if ($claim['state'] === VIRTUSPHERE_DEPLOY_CLAIM_PAUSE_AFTER_CURRENT) {
        // The portal shows "paused after the current job" here. Only the end of
        // a job turns it into `paused`, and with nothing running none will end.
        fwrite(STDOUT, "note:        pause_after_current with nothing running takes no new job, exactly like paused\n");
    }
}

/**
 * Re-reads the window until it is ready, the intake is open again, or the time
 * is up. Reports every change of the running and cancelling jobs, and at least
 * once a minute while nothing changes.
 *
 * It needs no state of its own: everything it waits for is a job end the worker
 * or the reaper writes anyway.
 */
function deploy_claims_wait(mysqli $db, array $status, int $seconds): array
{
    if ($status['claim']['state'] === VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING) {
        fwrite(STDOUT, "not waiting: the intake is open, so jobs would keep starting\n");

        return $status;
    }
    $started = time();
    $lastReport = $started;
    $lastActive = [$status['running'], $status['cancelling']];
    if (!$status['ready']) {
        fwrite(STDOUT, 'waiting up to ' . $seconds . " s for running and cancelling jobs to end\n");
    }
    while (!$status['ready'] && $status['claim']['state'] !== VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING) {
        $elapsed = time() - $started;
        if ($elapsed >= $seconds) {
            fwrite(STDOUT, 'wait ended after ' . $elapsed . " s; jobs are still running or cancelling\n");

            break;
        }
        // Not a container's PID 1 (it runs under `docker compose exec`), so
        // R23's sliced idle wait does not apply; Ctrl+C ends it at once and
        // changes nothing.
        sleep(min(VIRTUSPHERE_DEPLOY_CLAIMS_WAIT_POLL_SECONDS, $seconds - $elapsed));
        $status = deploy_claim_window_status($db);
        $active = [$status['running'], $status['cancelling']];
        $now = time();
        if ($active !== $lastActive || $now - $lastReport >= VIRTUSPHERE_DEPLOY_CLAIMS_WAIT_REPORT_SECONDS) {
            fwrite(STDOUT, '[' . ($now - $started) . '/' . $seconds . ' s] running: ' . deploy_claims_id_list($status['running'])
                . '; cancelling: ' . deploy_claims_id_list($status['cancelling']) . "\n");
            $lastActive = $active;
            $lastReport = $now;
        }
    }
    if ($status['claim']['state'] === VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING) {
        fwrite(STDOUT, "wait ended: the intake was resumed meanwhile\n");
    }

    return $status;
}

/** @param list<string> $arguments the arguments after the script name */
function deploy_claims_main(array $arguments): int
{
    virtusphere_install_error_handlers();

    $parsed = deploy_claims_parse_arguments($arguments);
    if ($parsed === null) {
        fwrite(STDERR, VIRTUSPHERE_DEPLOY_CLAIMS_USAGE);

        return VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_USAGE;
    }

    $db = db();
    if ($parsed['mode'] === 'pause') {
        // The actor is decided before anything is written: a refused actor
        // changes nothing.
        $actor = cli_actor_user_id((string) $parsed['actor']);
        if ($actor === null) {
            fwrite(STDERR, "--actor must be the positive integer id of a deploy user, without leading zeros\n");

            return VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_USAGE;
        }
        $refusal = deploy_claims_actor_refusal($db, $actor);
        if ($refusal !== null) {
            fwrite(STDERR, $refusal . "; nothing was changed\n");

            return VIRTUSPHERE_DEPLOY_CLAIMS_EXIT_USAGE;
        }

        $transition = deploy_claim_pause_with_audit($db, $actor, VIRTUSPHERE_DEPLOY_CLAIM_SOURCE_CLI);
        fwrite(STDOUT, ($transition['changed']
            ? 'pause: requested, intake now ' . $transition['state']
            : 'pause: unchanged, intake was already ' . $transition['state'] . ' (no audit row)') . "\n");
    }

    $status = deploy_claim_window_status($db);
    if ($parsed['mode'] === 'pause') {
        $active = array_merge($status['running'], $status['cancelling']);
        sort($active);
        fwrite(STDOUT, 'active jobs: ' . deploy_claims_id_list($active) . "\n");
    }
    if ($parsed['wait'] !== null) {
        $status = deploy_claims_wait($db, $status, $parsed['wait']);
    }
    deploy_claims_report($status);

    return deploy_claims_exit_code($status);
}

if (realpath((string) ($_SERVER['SCRIPT_FILENAME'] ?? '')) === __FILE__) {
    exit(deploy_claims_main(array_slice($argv ?? [], 1)));
}
