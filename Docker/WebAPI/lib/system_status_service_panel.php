<?php

declare(strict_types=1);

// The "Bereitstellungsdienst" card on the System status page (Etappe 13R).
//
// It renders all three axes, never a single word for them. `busy` together with
// `pause_after_current` and `offline` together with `manual_review` are both
// real and both matter, and a card that folds them into one badge would drop
// whichever half its precedence happened to lose.
require_once __DIR__ . '/deploy_service_health.php';
require_once __DIR__ . '/deploy_urls.php';
require_once __DIR__ . '/system_status_service_actions.php';
require_once __DIR__ . '/system_status_shared_panels.php';
require_once __DIR__ . '/system_status_service_verdict.php';
// help_url() for the card's link to its help section (AU8).
require_once __DIR__ . '/help_page.php';

/** The localized name of one availability state. */
function deploy_service_availability_label(string $state): string
{
    return match ($state) {
        VIRTUSPHERE_DEPLOY_AVAILABILITY_READY => __t('system_status.service_ready'),
        VIRTUSPHERE_DEPLOY_AVAILABILITY_BUSY => __t('system_status.service_busy'),
        VIRTUSPHERE_DEPLOY_AVAILABILITY_DEGRADED => __t('system_status.service_degraded'),
        VIRTUSPHERE_DEPLOY_AVAILABILITY_COOLDOWN => __t('system_status.service_cooldown'),
        VIRTUSPHERE_DEPLOY_AVAILABILITY_OFFLINE => __t('system_status.service_offline'),
        default => __t('system_status.service_unknown'),
    };
}

/** The localized name of one claim state. */
function deploy_service_claim_label(string $state): string
{
    return match ($state) {
        VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING => __t('system_status.service_claim_accepting'),
        VIRTUSPHERE_DEPLOY_CLAIM_PAUSE_AFTER_CURRENT => __t('system_status.service_claim_pause_after_current'),
        VIRTUSPHERE_DEPLOY_CLAIM_PAUSED => __t('system_status.service_claim_paused'),
        default => __t('system_status.service_unknown'),
    };
}

/**
 * The localized name of one process contract.
 *
 * It exists because the card used to print `source_contract` raw, so an
 * operator read the token "worker_v1" on a status page. The technical value
 * stays raw everywhere it is stored or transported; only what a person reads
 * goes through a label helper, and an unknown value gets a neutral sentence
 * rather than its token.
 */
function deploy_service_contract_label(string $contract): string
{
    return match ($contract) {
        VIRTUSPHERE_SUPERVISOR_CONTRACT_WORKER => __t('system_status.service_contract_worker'),
        VIRTUSPHERE_SUPERVISOR_CONTRACT_SUPERVISOR => __t('system_status.service_contract_supervisor'),
        default => __t('system_status.service_contract_unknown'),
    };
}

/** The localized name of one supervisor phase, or a dash when none is published. */
function deploy_service_supervisor_phase_label(?string $phase): string
{
    return match ($phase) {
        VIRTUSPHERE_SUPERVISOR_PHASE_IDLE, VIRTUSPHERE_SUPERVISOR_PHASE_RUNNING => __t('system_status.service_supervisor_watching'),
        VIRTUSPHERE_SUPERVISOR_PHASE_STOPPING => __t('system_status.service_supervisor_stopping'),
        VIRTUSPHERE_SUPERVISOR_PHASE_COOLDOWN, VIRTUSPHERE_SUPERVISOR_PHASE_WAIT_RETRY => __t('system_status.service_supervisor_cooldown'),
        VIRTUSPHERE_SUPERVISOR_PHASE_MANUAL => __t('system_status.service_supervisor_manual'),
        VIRTUSPHERE_SUPERVISOR_PHASE_STOPPED => __t('system_status.service_supervisor_stopped'),
        default => __t('system_status.service_supervisor_none'),
    };
}

/** The localized name of one attention state. */
function deploy_service_attention_label(string $state): string
{
    return match ($state) {
        VIRTUSPHERE_DEPLOY_ATTENTION_NONE => __t('system_status.service_attention_none'),
        VIRTUSPHERE_DEPLOY_ATTENTION_RECOVERING => __t('system_status.service_attention_recovering'),
        VIRTUSPHERE_DEPLOY_ATTENTION_MANUAL_REVIEW => __t('system_status.service_attention_manual'),
        default => __t('system_status.service_unknown'),
    };
}

/**
 * The parts of the deploy service that need the dashboard's attention, each in
 * its axis word, and only those (SY3): a ready service or "no open case" next to
 * a pause is normal and does not belong in a warning. An empty list means no
 * banner. A busy service or a job scheduled for later is normal operation.
 *
 * @param array<string,mixed> $snapshot
 * @return list<string>
 */
function deploy_service_attention_parts(array $snapshot): array
{
    $availability = (string) $snapshot['availability'];
    $attention = (string) $snapshot['recovery_attention'];
    $claimState = (string) $snapshot['claim_state'];
    $parts = [];
    if (in_array($availability, [VIRTUSPHERE_DEPLOY_AVAILABILITY_DEGRADED, VIRTUSPHERE_DEPLOY_AVAILABILITY_OFFLINE], true)) {
        $parts[] = deploy_service_availability_label($availability);
    }
    if ($claimState !== VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING) {
        $parts[] = deploy_service_claim_label($claimState);
    }
    if ($attention !== VIRTUSPHERE_DEPLOY_ATTENTION_NONE) {
        $parts[] = deploy_service_attention_label($attention);
    }

    return $parts;
}

/**
 * Tone of the claim axis. Accepting is the normal state and reads green: grey is
 * reserved for "unknown" and "no data", and a grey badge with the question-mark
 * icon next to a healthy service read like missing evidence.
 */
function deploy_service_claim_tone(string $claimState): string
{
    return $claimState === VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING ? 'ok' : 'warning';
}

/** Tone of the recovery axis; "nothing to clarify" is the normal, green state. */
function deploy_service_attention_tone(string $attention): string
{
    return match ($attention) {
        VIRTUSPHERE_DEPLOY_ATTENTION_NONE => 'ok',
        VIRTUSPHERE_DEPLOY_ATTENTION_RECOVERING => 'warning',
        VIRTUSPHERE_DEPLOY_ATTENTION_MANUAL_REVIEW => 'critical',
        default => 'unknown',
    };
}

/**
 * Tone of the compact badge: the snapshot's own precedence
 * (deploy_service_badge_tone()), never a second one.
 *
 * @param array<string,mixed>|null $snapshot
 */
function deploy_service_summary_tone(?array $snapshot): string
{
    return $snapshot === null
        ? 'unknown'
        : deploy_service_badge_tone((string) $snapshot['availability'], (string) $snapshot['recovery_attention'], (string) $snapshot['claim_state']);
}

/**
 * The compact badge of the overview card: the summary word in the summary tone.
 *
 * @param array<string,mixed>|null $snapshot
 */
function deploy_service_summary_badge(?array $snapshot): string
{
    return $snapshot === null
        ? status_tone_badge('unknown')
        : status_value_badge(deploy_service_summary_tone($snapshot), deploy_service_summary_label($snapshot));
}

/**
 * Label following the same precedence as the compact combined badge.
 *
 * A pause comes after every fault and before the availability word, exactly
 * where deploy_service_badge_variant() puts it, and it is named with the claim
 * badge's own words, so the overview card and the card below say the same.
 */
function deploy_service_summary_label(array $snapshot): string
{
    $availability = (string) $snapshot['availability'];
    $attention = (string) $snapshot['recovery_attention'];
    $claimState = (string) $snapshot['claim_state'];
    if ($availability === VIRTUSPHERE_DEPLOY_AVAILABILITY_OFFLINE) {
        return deploy_service_availability_label($availability);
    }
    if ($attention === VIRTUSPHERE_DEPLOY_ATTENTION_MANUAL_REVIEW) {
        return deploy_service_attention_label($attention);
    }
    if (in_array($availability, [VIRTUSPHERE_DEPLOY_AVAILABILITY_DEGRADED, VIRTUSPHERE_DEPLOY_AVAILABILITY_COOLDOWN], true)) {
        return deploy_service_availability_label($availability);
    }
    if ($attention === VIRTUSPHERE_DEPLOY_ATTENTION_RECOVERING) {
        return deploy_service_attention_label($attention);
    }
    if ($claimState !== VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING) {
        return deploy_service_claim_label($claimState);
    }

    return deploy_service_availability_label($availability);
}

/**
 * The next step for a claim that is not accepting, or '' while it accepts.
 *
 * The overview card names the pause; this sentence says what it costs and how
 * it ends. It stays visible without the permission, like every explanation on
 * this page; only the button that resumes is gated.
 */
function deploy_service_claim_hint(string $claimState): string
{
    return match ($claimState) {
        VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING => '',
        VIRTUSPHERE_DEPLOY_CLAIM_PAUSE_AFTER_CURRENT => __t('system_status.service_pause_after_current_hint'),
        default => __t('system_status.service_paused_hint'),
    };
}

/**
 * The supervisor and its child, as two separate facts.
 *
 * Only under `supervisor_v1`, and deliberately so: under `worker_v1` there is
 * no supervisor and no child, and two rows saying "none" would be two rows an
 * operator has to learn to ignore. Both are shown whenever they exist, because
 * a compact badge is a summary and a summary must not be the only place a fact
 * appears: `cooldown` with a healthy supervisor and `degraded` with a hung
 * child look the same in one word and are two different next steps.
 *
 * @param array<string,mixed> $snapshot
 * @return list<array{label:string,html:string}>
 */
function system_status_supervisor_facts(array $snapshot): array
{
    if ((string) $snapshot['source_contract'] !== VIRTUSPHERE_SUPERVISOR_CONTRACT_SUPERVISOR) {
        return [];
    }
    $supervisor = $snapshot['supervisor'] ?? [];
    $facts = [
        [
            'label' => __t('system_status.service_fact_supervisor'),
            'html' => h(deploy_service_supervisor_phase_label($supervisor['phase'] ?? null)),
        ],
        [
            'label' => __t('system_status.service_fact_child'),
            'html' => h(($supervisor['child_alive'] ?? false)
                ? __t('system_status.service_child_answering')
                : __t('system_status.service_child_silent')),
        ],
    ];
    if ((int) ($supervisor['restart_count'] ?? 0) > 0) {
        $facts[] = [
            'label' => __t('system_status.service_fact_restarts'),
            'html' => h((string) (int) $supervisor['restart_count']),
        ];
    }
    if (($supervisor['next_retry_at'] ?? null) !== null) {
        $facts[] = [
            'label' => __t('system_status.service_fact_next_retry'),
            'html' => system_status_fact_time($supervisor['next_retry_at']),
        ];
    }

    return $facts;
}

/**
 * @param array<string,mixed> $snapshot the deploy_service_health_snapshot()
 * @param array<string,mixed> $user
 */
function system_status_render_deploy_service(?array $snapshot, array $user): void
{
    if ($snapshot === null) {
        ?>
        <section class="panel status-section" id="<?php echo h(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_DEPLOY_SERVICE); ?>">
            <h2><?php echo h(__t('system_status.service_heading')); ?></h2>
            <p class="status-action"><?php echo h(__t('system_status.service_snapshot_failed')); ?></p>
        </section>
        <?php
        return;
    }
    $canManage = can('system.config', $user);
    $claimState = (string) $snapshot['claim_state'];
    $active = $snapshot['active'];
    $queue = $snapshot['queue'];
    $processFacts = [
        ['label' => __t('system_status.service_fact_contract'), 'html' => h(deploy_service_contract_label((string) $snapshot['source_contract']))],
        ...system_status_supervisor_facts($snapshot),
    ];
    ?>
    <section class="panel status-section" id="<?php echo h(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_DEPLOY_SERVICE); ?>">
        <div class="section-heading-actions">
            <div>
                <h2><?php echo h(__t('system_status.service_heading')); ?></h2>
                <p class="muted"><?php echo h(__t('system_status.service_hint')); ?> <a href="<?php echo h(help_url('system-status', 'help-status-deploy')); ?>"><?php echo h(__t('help.link_status_deploy')); ?></a></p>
            </div>
        </div>
        <?php echo deploy_service_verdict($snapshot); ?>
        <article class="status-row">
            <div class="status-row-head">
                <?php // All three, always. The compact badge exists for a table
                      // cell; a detail view that shows only it would hide the
                      // half its precedence dropped. ?>
                <span><?php echo h(__t('system_status.service_axis_availability')); ?>: <?php echo status_value_badge(deploy_service_availability_tone((string) $snapshot['availability']), deploy_service_availability_label((string) $snapshot['availability'])); ?></span>
                <span><?php echo h(__t('system_status.service_axis_claim')); ?>: <?php echo status_value_badge(
                    deploy_service_claim_tone($claimState),
                    deploy_service_claim_label($claimState)
                ); ?></span>
                <span><?php echo h(__t('system_status.service_axis_recovery')); ?>: <?php echo status_value_badge(
                    deploy_service_attention_tone((string) $snapshot['recovery_attention']),
                    deploy_service_attention_label((string) $snapshot['recovery_attention'])
                ); ?></span>
            </div>
            <?php
            echo system_status_fact_list([
                ['label' => __t('system_status.service_fact_queue_due'), 'html' => h((string) $queue['due'])],
                ['label' => __t('system_status.service_fact_queue_scheduled'), 'html' => h((string) $queue['scheduled'])],
                ['label' => __t('system_status.service_fact_oldest_due'), 'html' => system_status_fact_time($queue['oldest_due_at'])],
                ['label' => __t('system_status.service_fact_active_count'), 'html' => h((string) ($active['count'] ?? ($active['job_id'] === null ? 0 : 1)))],
                [
                    'label' => __t('system_status.service_fact_active'),
                    // A job id alone is not a link an operator can use; the log
                    // is where the answer to "what is it doing" lives.
                    'html' => $active['job_id'] === null
                        ? portal_empty_value()
                        : '<a href="' . h(deploy_job_log_url((int) $active['job_id'])) . '">'
                            . h(__t('system_status.service_fact_active_job', ['id' => (int) $active['job_id']])) . '</a>',
                ],
                ['label' => __t('system_status.service_fact_job_heartbeat'), 'html' => system_status_fact_time($active['heartbeat_at'])],
                ['label' => __t('system_status.service_fact_service_heartbeat'), 'html' => system_status_fact_time($snapshot['service_heartbeat_at'] ?? null)],
                ['label' => __t('system_status.service_fact_manual_count'), 'html' => h((string) ($snapshot['recovery']['manual_total'] ?? ((int) $snapshot['recovery']['manual_required'] + (int) $snapshot['recovery']['legacy_uncertain_active'])))],
                ['label' => __t('system_status.service_fact_recovering_count'), 'html' => h((string) $snapshot['recovery']['recovering'])],
            ]);
            ?>
            <?php // The process shape speaks the architecture's words (supervisor,
                  // worker process), so it lives in the technical block only
                  // (glossary R15, PR-R4B). A degraded service opens the block,
                  // because the shape is then part of the diagnosis. ?>
            <details class="technical-details"<?php echo (string) $snapshot['availability'] === VIRTUSPHERE_DEPLOY_AVAILABILITY_DEGRADED ? ' open' : ''; ?>><summary><?php echo h(__t('system_status.service_process_details')); ?></summary><?php echo system_status_fact_list($processFacts); ?></details>
            <?php if (($active['count'] ?? 0) > 1) { ?>
                <ul><?php foreach ($active['jobs'] as $job) { ?><li><a href="<?php echo h(deploy_job_log_url((int) $job['job_id'])); ?>"><?php echo h(__t('system_status.service_fact_active_job', ['id' => (int) $job['job_id']])); ?></a> · <?php echo h((string) $job['ownership'] === 'recovery_waiting' ? __t('system_status.service_job_recovery_waiting') : ((bool) $job['consistent'] ? __t('system_status.service_job_owned') : __t('system_status.service_job_inconsistent'))); ?></li><?php } ?></ul>
            <?php } ?>
            <?php if (($snapshot['recovery']['cases'] ?? []) !== []) { ?>
                <h3><?php echo h(__t('system_status.service_cases_heading')); ?></h3>
                <ul><?php foreach ($snapshot['recovery']['cases'] as $case) { ?><li><a href="<?php echo h(deploy_job_log_url((int) $case['job_id'])); ?>"><?php echo h(__t('system_status.service_fact_active_job', ['id' => (int) $case['job_id']])); ?></a> · <?php echo h(__t('system_status.service_case_' . $case['kind'])); ?></li><?php } ?></ul>
                <?php if (($snapshot['recovery']['case_omitted'] ?? 0) > 0) { ?><p class="muted"><?php echo h(__t('system_status.service_cases_more', ['count' => (int) $snapshot['recovery']['case_omitted']])); ?></p><?php } ?>
            <?php } ?>
            <?php // A hint the verdict already names is not repeated; a second
                  // reason (offline AND paused) keeps its own line (R39). ?>
            <?php $verdictReason = deploy_service_verdict_action($snapshot)['reason']; ?>
            <?php $claimHint = $verdictReason === 'claim' ? '' : deploy_service_claim_hint($claimState); ?>
            <?php if ($claimHint !== '') { ?>
                <p class="status-action" data-claim-hint><?php echo h($claimHint); ?></p>
            <?php } ?>
            <?php if ($claimState !== VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING && $snapshot['claim']['changed_at'] !== null) { ?>
                <?php // Who and when, with the same deleted-user fallback the
                      // terminal presenter uses: an account that is gone must
                      // not erase the fact that somebody decided this. ?>
                <p class="muted"><?php echo h(__t('system_status.service_claim_by', [
                    'actor' => (string) ($snapshot['claim']['changed_by_name'] ?? __t('system_status.service_claim_actor_unknown')),
                    'time' => portal_format_timestamp((string) $snapshot['claim']['changed_at']),
                ])); ?></p>
            <?php } ?>
            <?php if ($snapshot['availability'] === VIRTUSPHERE_DEPLOY_AVAILABILITY_DEGRADED && $verdictReason !== 'degraded') { ?>
                <p class="status-action"><?php echo h(__t('system_status.service_degraded_hint')); ?></p>
            <?php } ?>
            <?php // The explanation stays visible without the permission; only
                  // the buttons are gated, exactly like every other action on
                  // this page. ?>
            <?php if ($canManage) { ?>
                <div class="actions">
                    <?php // Read-only in effect: it re-runs the policy and sets the
                          // flag the worker reads. Nothing is lost, so it does not
                          // ask; the flash reports what it found. ?>
                    <form class="inline-form" method="post" action="system_status.php">
                        <?php echo csrf_field(); ?>
                        <input type="hidden" name="action" value="deploy_recovery_review">
                        <button class="button button-secondary" type="submit"><?php echo h(__t('system_status.service_review')); ?></button>
                    </form>
                    <?php if ($claimState === VIRTUSPHERE_DEPLOY_CLAIM_ACCEPTING) { ?>
                        <form class="inline-form" method="post" action="system_status.php">
                            <?php echo csrf_field(); ?>
                            <input type="hidden" name="action" value="deploy_claim_pause">
                            <button class="button button-secondary" type="submit" data-confirm="<?php echo h(__t('system_status.service_confirm_pause')); ?>"><?php echo h(__t('system_status.service_pause')); ?></button>
                        </form>
                    <?php } else { ?>
                        <form class="inline-form" method="post" action="system_status.php">
                            <?php echo csrf_field(); ?>
                            <input type="hidden" name="action" value="deploy_claim_resume">
                            <?php // Resuming loses nothing, so it does not ask. ?>
                            <button class="button" type="submit"><?php echo h(__t('system_status.service_resume')); ?></button>
                        </form>
                    <?php } ?>
                </div>
            <?php } ?>
        </article>
    </section>
    <?php
}
