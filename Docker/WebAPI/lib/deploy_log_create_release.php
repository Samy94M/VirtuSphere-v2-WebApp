<?php

declare(strict_types=1);

// The action box of an unresolved create unit (Etappe 14B, Teiletappe F).
//
// It renders only when a unit of this job actually ended unresolved and the
// reader holds every permission the action needs. A permanently visible block
// would teach people to scroll past the one place this ever appears, and a
// disabled button without a reason is a dead end - so when the evidence is not
// there yet, the block says WHICH evidence is missing and what produces it,
// instead of offering a control that would be refused.
//
// The panel decides nothing. deploy_create_release_blockers() is the one
// decision, and the transaction behind the button re-runs it under the lock:
// what a person saw is a statement about the moment they looked.
require_once __DIR__ . '/deploy_create_release.php';
require_once __DIR__ . '/deploy_create_release_existing.php';
require_once __DIR__ . '/deploy_recovery_actions.php';
require_once __DIR__ . '/system_status_urls.php';
require_once __DIR__ . '/help_page.php';

/**
 * Renders the release box for the first unresolved create unit of this job.
 *
 * First, not all of them: an unresolved unit stops its job, so there is at most
 * one - and if a reaped job left several, they are released one at a time,
 * each with its own look at the host.
 *
 * @param array<string,mixed> $job
 * @param array<string,mixed> $user
 */
function deploy_log_render_create_release(mysqli $db, array $job, array $user): void
{
    $jobId = (int) ($job['id'] ?? 0);
    if ($jobId <= 0 || !can('system.config', $user) || !can('deploy.run', $user) || !can('vms.write', $user)) {
        return;
    }
    $unresolved = null;
    foreach (repo_deploy_create_results($db, $jobId) as $row) {
        if ((string) $row['status'] === VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN) {
            $unresolved = $row;
            break;
        }
    }
    if ($unresolved === null) {
        return;
    }
    $position = (int) $unresolved['position'];
    $decision = deploy_create_release_blockers($db, $jobId, $position);
    // AU5: the box shows exactly one of three versions. The two releases
    // exclude each other through the inventory (name absent or present), and
    // the reasons both share (unit, job, mission, inventory freshness) appear
    // once, under the not-created heading as before.
    $existing = $decision['eligible'] ? null : deploy_create_release_existing_blockers($db, $jobId, $position);
    $shared = array_values(array_diff($decision['blockers'], VIRTUSPHERE_CREATE_RELEASE_NOT_CREATED_ONLY_BLOCKERS));
    if ($existing !== null && ($existing['eligible'] || $shared === [])) {
        deploy_log_render_create_release_existing($job, $unresolved, $existing);

        return;
    }
    $vmName = (string) $unresolved['vm_name'];
    ?>
    <section class="panel" data-create-release="not_created">
        <h2><?php echo h(__t('deploy.create_release_heading')); ?></h2>
        <?php // PR-R4A: the conditions stay here, what the release does and does not do is the help's create section. ?>
        <p class="muted"><?php echo h(__t('deploy.create_release_hint')); ?> <a href="<?php echo h(help_url('deploy', 'help-create-progress')); ?>"><?php echo h(__t('common.help')); ?></a></p>
        <?php if (!$decision['eligible']) { ?>
            <?php deploy_log_render_create_release_blockers($job, $shared); ?>
        <?php } else { ?>
            <?php echo form_required_legend(); ?>
            <form class="form-grid" method="post" action="deploy.php">
                <?php echo csrf_field(); ?>
                <input type="hidden" name="action" value="create_unit_release">
                <input type="hidden" name="job_id" value="<?php echo h((string) $jobId); ?>">
                <input type="hidden" name="position" value="<?php echo h((string) $unresolved['position']); ?>">
                <label for="create-release-reason"><?php echo h(__t('deploy.create_release_label_reason')); ?>
                    <textarea id="create-release-reason" name="reason" rows="3"<?php echo form_required_attr('create_release', 'reason'); ?> required></textarea>
                </label>
                <label for="create-release-reference"><?php echo h(__t('deploy.create_release_label_reference')); ?>
                    <input id="create-release-reference" name="reference" maxlength="255">
                </label>
                <?php // A statement, not a probe. The note under it says so, so
                      // the record cannot later be read as a task check this
                      // system performed. ?>
                <label for="create-release-attest">
                    <input id="create-release-attest" type="checkbox" name="recent_tasks_checked" value="1"<?php echo form_required_attr('create_release', 'recent_tasks_checked'); ?> required>
                    <?php echo h(__t('deploy.create_release_attest')); ?>
                </label>
                <p class="muted"><?php echo h(__t('deploy.create_release_attest_note')); ?></p>
                <div class="actions">
                    <button class="button" type="submit" data-confirm="<?php echo h(__t('deploy.create_release_confirm', ['name' => $vmName])); ?>"><?php echo h(__t('deploy.create_release_submit')); ?></button>
                </div>
            </form>
        <?php } ?>
    </section>
    <?php
}

/**
 * The open reasons and the way to the inventory pull that produces evidence.
 *
 * @param array<string,mixed> $job
 * @param list<string> $blockers
 */
function deploy_log_render_create_release_blockers(array $job, array $blockers): void
{
    // A job whose credential was deleted keeps no id (ON DELETE SET NULL); the
    // card then links the ESXi section instead of a row.
    $releaseEsxiId = (int) ($job['credential_esxi_id'] ?? 0);
    $releaseInventoryUrl = $releaseEsxiId > 0
        ? system_status_url('credential-' . $releaseEsxiId, ['inventory' => $releaseEsxiId])
        : system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_ESXI);
    ?>
    <div class="alert alert-warning">
        <p><strong><?php echo h(__t('deploy.create_release_blocked_heading')); ?></strong></p>
        <ul>
            <?php foreach ($blockers as $blocker) { ?>
                <li><?php echo h(__t('deploy.create_release_blocker_' . $blocker)); ?></li>
            <?php } ?>
        </ul>
        <a href="<?php echo h($releaseInventoryUrl); ?>"><?php echo h(__t('deploy.create_progress_link_inventory')); ?></a>
    </div>
    <?php
}

/**
 * The release as existing (AU5): its form for the case the evidence shows, or
 * its own open reasons once the shared ones are met. The case shown here only
 * picks the wording and the second statement; the transaction decides the case
 * again under the lock.
 *
 * @param array<string,mixed> $job
 * @param array<string,mixed> $unresolved
 * @param array<string,mixed> $existing
 */
function deploy_log_render_create_release_existing(array $job, array $unresolved, array $existing): void
{
    $vmName = (string) $unresolved['vm_name'];
    $isNew = $existing['case'] === VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW;
    $existingConfirm = $isNew
        ? __t('deploy.create_release_existing_confirm_new', ['name' => $vmName])
        : __t('deploy.create_release_existing_confirm_bound', ['name' => $vmName]);
    // Literal form names, so the required mark follows the register per case.
    $reasonRequired = $isNew ? form_required_attr('create_release_existing_new', 'reason') : form_required_attr('create_release_existing', 'reason');
    $attestRequired = $isNew ? form_required_attr('create_release_existing_new', 'recent_tasks_checked') : form_required_attr('create_release_existing', 'recent_tasks_checked');
    $helpLink = '<a href="' . h(help_url('deploy', 'help-create-progress')) . '">' . h(__t('common.help')) . '</a>';
    ?>
    <section class="panel" data-create-release="existing">
        <h2><?php echo h(__t('deploy.create_release_existing_heading')); ?></h2>
        <?php if (!$existing['eligible']) { ?>
            <p class="muted"><?php echo $helpLink; ?></p>
            <?php deploy_log_render_create_release_blockers($job, $existing['blockers']); ?>
        <?php } else { ?>
            <p class="muted"><?php echo h(__t($isNew ? 'deploy.create_release_existing_hint_new' : 'deploy.create_release_existing_hint_bound')); ?> <?php echo $helpLink; ?></p>
            <?php echo form_required_legend(); ?>
            <form class="form-grid" method="post" action="deploy.php" data-create-release-case="<?php echo h((string) $existing['case']); ?>">
                <?php echo csrf_field(); ?>
                <input type="hidden" name="action" value="create_unit_release_existing">
                <input type="hidden" name="job_id" value="<?php echo h((string) (int) ($job['id'] ?? 0)); ?>">
                <input type="hidden" name="position" value="<?php echo h((string) $unresolved['position']); ?>">
                <label for="create-release-existing-reason"><?php echo h(__t('deploy.create_release_label_reason')); ?>
                    <textarea id="create-release-existing-reason" name="reason" rows="3"<?php echo $reasonRequired; ?> required></textarea>
                </label>
                <label for="create-release-existing-reference"><?php echo h(__t('deploy.create_release_label_reference')); ?>
                    <input id="create-release-existing-reference" name="reference" maxlength="255">
                </label>
                <label for="create-release-existing-attest">
                    <input id="create-release-existing-attest" type="checkbox" name="recent_tasks_checked" value="1"<?php echo $attestRequired; ?> required>
                    <?php echo h(__t('deploy.create_release_attest')); ?>
                </label>
                <?php if ($isNew) { ?>
                    <label for="create-release-existing-own">
                        <input id="create-release-existing-own" type="checkbox" name="own_vm_checked" value="1"<?php echo form_required_attr('create_release_existing_new', 'own_vm_checked'); ?> required>
                        <?php echo h(__t('deploy.create_release_existing_attest_own', ['name' => $vmName])); ?>
                    </label>
                <?php } ?>
                <p class="muted"><?php echo h(__t('deploy.create_release_attest_note')); ?></p>
                <div class="actions">
                    <button class="button" type="submit" data-confirm="<?php echo h($existingConfirm); ?>"><?php echo h(__t('deploy.create_release_existing_submit')); ?></button>
                </div>
            </form>
        <?php } ?>
    </section>
    <?php
}
