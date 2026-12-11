<?php

declare(strict_types=1);

// The one owner of a claim pause or resume together with its audit row (CP1).
//
// Two callers reach it: the System status buttons
// (`system_status_handle_service_action()`) and the maintenance-window CLI
// (`lib/deploy_claims.php`). Both get exactly the same unit, the CAS on the
// runtime row and the `deploy.claim_*` row in ONE transaction, so neither
// channel can pause without a record or record a pause that did not happen.
// It loads nothing from the portal (no flash, no session, no translation), so
// the CLI's require closure stays the database and the audit registry.
require_once __DIR__ . '/audit_event_definitions.php';
require_once __DIR__ . '/remote_execution_constants.php';
require_once __DIR__ . '/repo/deploy_jobs.php';
require_once __DIR__ . '/repo/helpers.php';
require_once __DIR__ . '/repo/log.php';

/**
 * The `source` a CLI pause writes into its `deploy.claim_paused` row. A portal
 * row carries no `source` at all, exactly as every row before CP1 did, so the
 * absence keeps meaning "portal" for old and new rows alike.
 */
const VIRTUSPHERE_DEPLOY_CLAIM_SOURCE_CLI = 'cli';

/**
 * Requests a pause and records it when it changed the state.
 *
 * Exactly one audit line per real change: a second request lands on the same
 * state, writes nothing and reports `changed => false`, so a double click or a
 * repeated command cannot turn the trail into a click counter. The registry's
 * own vocabulary: this is a state machine transition, so the row names the
 * `new_state` that was REACHED (`paused` or `pause_after_current`), not the
 * button.
 *
 * The result is repo_deploy_request_claim_pause()'s: the claim state read back
 * (`state`, `changed_at`, `changed_by`, `changed_by_name`), `changed` and the
 * locked active `job_ids` when it changed.
 *
 * @param string|null $source null for the portal, VIRTUSPHERE_DEPLOY_CLAIM_SOURCE_CLI for the CLI
 * @return array<string, mixed>
 */
function deploy_claim_pause_with_audit(mysqli $db, int $actorId, ?string $source = null): array
{
    if ($source !== null && $source !== VIRTUSPHERE_DEPLOY_CLAIM_SOURCE_CLI) {
        throw new InvalidArgumentException('Unknown claim pause source.');
    }

    // LG-09 / HA-23: the state change and its audit row are one transaction, so a row
    // that cannot be stored rolls the pause back instead of leaving it unattributed.
    return repo_transaction($db, static function () use ($db, $actorId, $source): array {
        $transition = repo_deploy_request_claim_pause($db, $actorId);
        if ($transition['changed']) {
            $context = ['new_state' => (string) $transition['state']];
            if (count($transition['job_ids']) === 1) {
                $context['job_id'] = $transition['job_ids'][0];
            }
            if ($source !== null) {
                $context['source'] = $source;
            }
            audit_event_required(
                $db,
                VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLAIM_PAUSED,
                'system',
                null,
                VIRTUSPHERE_AUDIT_RESULT_SUCCESS,
                $context,
                $actorId
            );
        }

        return $transition;
    });
}

/**
 * Resumes claiming and records it when it changed the state.
 *
 * Only the portal calls it. A CLI resume is deliberately not offered: the
 * runbook resumes after the browser check of step 3.9, which needs the portal
 * anyway, so a command would only add a way around that check.
 */
function deploy_claim_resume_with_audit(mysqli $db, int $actorId): bool
{
    // LG-09 / HA-23: the resume and its audit row are one transaction.
    return repo_transaction($db, static function () use ($db, $actorId): bool {
        $changed = repo_deploy_resume_claims($db, $actorId);
        if ($changed) {
            audit_event_required(
                $db,
                VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CLAIM_RESUMED,
                'system',
                null,
                VIRTUSPHERE_AUDIT_RESULT_SUCCESS,
                ['new_state' => VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING],
                $actorId
            );
        }

        return $changed;
    });
}

/**
 * Whether the services may be stopped for a maintenance window, and why not.
 *
 * `ready` is exactly "takes no new job and nothing runs or cancels". It does
 * NOT require `paused`: a pause requested while only queued jobs exist lands on
 * `pause_after_current` (the pause locks every active job, queued ones
 * included), and only the end of a job turns that into `paused`. With nothing
 * running no job ends, so the state can stay there for the whole window, and
 * it is just as safe: the claim gate admits new work only under `accepting`.
 * Queued jobs and `uncertain` create units are reported, never part of the
 * verdict: the first may wait out the window, the second are noted, not waited
 * for (docs/operations/update.md, step 3.1).
 *
 * Two separate reads, claim first: a resume and a claim between them can only
 * make the verdict stricter (a job read as running), never wrongly ready.
 *
 * @return array{claim:array{state:string,changed_at:?string,changed_by:?int,changed_by_name:?string},running:list<int>,cancelling:list<int>,queued:int,scheduled:int,uncertain:list<array{job_id:int,units:int}>,ready:bool}
 */
function deploy_claim_window_status(mysqli $db): array
{
    $claim = repo_deploy_claim_state($db);
    $facts = repo_deploy_claim_window_facts($db);

    return ['claim' => $claim] + $facts + [
        'ready' => $claim['state'] !== VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING
            && $facts['running'] === []
            && $facts['cancelling'] === [],
    ];
}
