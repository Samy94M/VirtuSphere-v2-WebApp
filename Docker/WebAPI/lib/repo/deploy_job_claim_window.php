<?php

declare(strict_types=1);

require_once __DIR__ . '/../deploy_constants.php';
require_once __DIR__ . '/../deploy_create_constants.php';
require_once __DIR__ . '/helpers.php';

/**
 * What a maintenance window has to know about the jobs before it stops the
 * services (CP1): which jobs still run or cancel, how many wait in the queue,
 * and which create units nobody has clarified yet. Read only; the claim state
 * itself comes from repo_deploy_claim_state() (deploy_job_service_state.php).
 *
 * `running` and `cancelling` are listed by id because those are the jobs a stop
 * would cut off mid-playbook. Queued jobs are only counted: a paused claim keeps
 * them in the queue, and they may wait out the window (`scheduled` is the part
 * of them planned for later). `uncertain` lists every job with an `uncertain`
 * create unit whatever the job's status, because a terminal job can still hold
 * one, and the runbook asks the operator to note them, not to wait for them.
 *
 * @return array{running:list<int>,cancelling:list<int>,queued:int,scheduled:int,uncertain:list<array{job_id:int,units:int}>}
 */
function repo_deploy_claim_window_facts(mysqli $db): array
{
    $running = [];
    $cancelling = [];
    $stmt = $db->prepare('SELECT id, status FROM deploy_jobs WHERE status IN (?, ?) ORDER BY id');
    $runningStatus = VIRTUSPHERE_DEPLOY_STATUS_RUNNING;
    $cancellingStatus = VIRTUSPHERE_DEPLOY_STATUS_CANCELLING;
    $stmt->bind_param('ss', $runningStatus, $cancellingStatus);
    $stmt->execute();
    foreach (repo_fetch_all($stmt->get_result()) as $row) {
        if ((string) $row['status'] === VIRTUSPHERE_DEPLOY_STATUS_RUNNING) {
            $running[] = (int) $row['id'];
        } else {
            $cancelling[] = (int) $row['id'];
        }
    }

    // UTC_TIMESTAMP(), as in repo_claim_next_deploy_job(): `scheduled` is the
    // part of the queue the claim would not take yet even while accepting.
    $queue = repo_fetch_one(
        $db,
        'SELECT COUNT(*) AS queued,
                SUM(CASE WHEN scheduled_at IS NOT NULL AND scheduled_at > UTC_TIMESTAMP() THEN 1 ELSE 0 END) AS scheduled
         FROM deploy_jobs WHERE status = ?',
        's',
        [VIRTUSPHERE_DEPLOY_STATUS_QUEUED]
    );

    $stmt = $db->prepare('SELECT job_id, COUNT(*) AS units FROM deploy_create_vm_results WHERE status = ? GROUP BY job_id ORDER BY job_id');
    $uncertainStatus = VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN;
    $stmt->bind_param('s', $uncertainStatus);
    $stmt->execute();
    $uncertain = array_map(
        static fn (array $row): array => ['job_id' => (int) $row['job_id'], 'units' => (int) $row['units']],
        repo_fetch_all($stmt->get_result())
    );

    return [
        'running' => $running,
        'cancelling' => $cancelling,
        'queued' => (int) ($queue['queued'] ?? 0),
        'scheduled' => (int) ($queue['scheduled'] ?? 0),
        'uncertain' => $uncertain,
    ];
}
