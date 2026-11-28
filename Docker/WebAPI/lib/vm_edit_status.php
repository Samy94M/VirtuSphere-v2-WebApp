<?php

declare(strict_types=1);

/**
 * VM-editor status (plan ST-2, section 4): the derived phase with its findings,
 * the client phases, the technical block with the stored values and the timeline.
 * Read-only. The phase, findings, inventory reading and timeline come from their
 * pure owners (lib/vm_phase.php, lib/vm_inventory_observation.php,
 * lib/vm_timeline.php); nothing here decides or writes a state.
 */

require_once __DIR__ . '/vm_phase.php';
require_once __DIR__ . '/vm_phase_cells.php';
require_once __DIR__ . '/vm_timeline.php';
// portal_empty_value() (R5/G28).
require_once __DIR__ . '/layout_presenters.php';
require_once __DIR__ . '/vm_history.php';
require_once __DIR__ . '/vm_inventory_observation.php';
require_once __DIR__ . '/deploy_display.php';
require_once __DIR__ . '/deploy_mode_labels.php';
require_once __DIR__ . '/layout_presenters.php';

function vm_guest_os_options_for_value(string $guestId): array
{
    $options = VIRTUSPHERE_GUEST_OS_OPTIONS;
    if ($guestId !== '' && !in_array($guestId, virtusphere_guest_os_ids(), true)) {
        $options[] = ['guest_id' => $guestId, 'legacy' => true];
    }

    return $options;
}

function vm_guest_os_option_label(array $option): string
{
    $guestId = (string) ($option['guest_id'] ?? '');
    if (!empty($option['legacy'])) {
        return __t('portal.vm_guest_os_legacy', ['guest_id' => $guestId]);
    }

    return __t((string) ($option['label_key'] ?? 'portal.vm_guest_os_unknown')) . ' (' . $guestId . ')';
}

/**
 * Read-only status panel: the derived phase and its findings, the client phase
 * track and the technical block with the stored values. The caller owns the
 * visibility guard (a real VM, not a template), matching how the row renderers
 * leave permission checks to the page.
 *
 * @param array<string, mixed> $vm
 * @param list<array<string, mixed>> $findings in severity order
 * @param array<string, array<string, mixed>|null> $clientPhaseSummary latest event per phase
 * @param array<string, mixed>|null $inventory the bound access's inventory, or null
 * @param array<string, mixed> $workContext
 */
function vm_edit_render_status_panel(array $vm, string $phase, array $findings, array $clientPhaseSummary, ?array $inventory, int $missionId, array $workContext): void
{
    $vmId = (int) ($vm['id'] ?? 0);
    $notSet = '<span class="muted">' . h(__t('vm_edit.technical_none')) . '</span>';
    $text = static fn (mixed $raw): string => trim((string) $raw) === '' ? $notSet : h((string) $raw);
    $code = static fn (mixed $raw): string => trim((string) $raw) === '' ? $notSet : '<code>' . h((string) $raw) . '</code>';
    $item = static fn (string $labelKey, string $valueHtml): string => '<div class="diagnostics-item"><dt>' . h(__t($labelKey)) . '</dt><dd>' . $valueHtml . '</dd></div>';
    ?>
        <section class="panel" data-vm-live-region="status">
            <div class="vm-status-head">
                <h2><?php echo h(__t('vm_edit.heading_status')); ?></h2>
                <?php echo vm_phase_badge($phase); ?>
            </div>
            <?php echo vm_edit_phase_steps_html($phase); ?>
            <h3><?php echo h(__t('vm_edit.findings_heading')); ?></h3>
            <?php if ($findings === []) { ?>
                <p class="muted"><?php echo h(__t('vm_edit.findings_none')); ?></p>
            <?php } else { ?>
                <ul class="vm-finding-list">
                    <?php foreach ($findings as $finding) { ?>
                        <li><a href="<?php echo h(vm_edit_finding_href($finding, $missionId, $vmId, $workContext)); ?>"><?php echo vm_finding_badge($finding); ?></a></li>
                    <?php } ?>
                </ul>
            <?php } ?>
            <h3 id="vm-client-phases"><?php echo h(__t('vm_edit.heading_client_phases')); ?></h3>
            <ol class="phase-track">
                <?php foreach (VIRTUSPHERE_CLIENT_PHASES as $index => $clientPhase) {
                    $latestEvent = $clientPhaseSummary[$clientPhase] ?? null;
                    $phaseState = virtusphere_client_phase_state($latestEvent);
                    ?>
                    <li class="phase-step phase-step-<?php echo h($phaseState); ?>">
                        <span class="phase-step-index"><?php echo h((string) ($index + 1)); ?></span>
                        <span class="phase-step-body">
                            <span class="phase-step-name"><?php echo h(client_phase_label($clientPhase)); ?></span>
                            <span class="phase-step-state">
                                <?php echo client_phase_badge($phaseState); ?>
                                <?php if ($latestEvent !== null) { ?>
                                    <span class="muted"><?php echo h(portal_format_timestamp((string) $latestEvent['created_at'])); ?></span>
                                <?php } ?>
                            </span>
                        </span>
                    </li>
                <?php } ?>
            </ol>
            <h3 id="vm-technical"><?php echo h(__t('vm_edit.technical_heading')); ?></h3>
            <dl class="diagnostics">
                <?php
                echo $item('vm_edit.technical_stage', status_badge((string) ($vm['vm_status'] ?? VIRTUSPHERE_STATUS_REGISTERED)));
                echo $item('vm_edit.diagnostics_lifecycle', lifecycle_badge((string) ($vm['lifecycle_state'] ?? '')));
                echo $item('vm_edit.diagnostics_mecm', mecm_sync_badge((string) ($vm['mecm_sync_state'] ?? '')));
                echo $item('vm_edit.diagnostics_updated', h(mecm_updated_display($vm['updated'] ?? 0)));
                echo $item('vm_edit.technical_resource_id', $code($vm['mecm_id'] ?? null));
                echo $item('vm_edit.technical_tombstone', $code($vm['mecm_previous_id'] ?? null));
                echo $item('vm_edit.technical_rollout_revision', $text($vm['mecm_rollout_revision'] ?? null));
                echo $item('vm_edit.technical_sync_cause', vm_edit_sync_cause_html($findings) ?? $notSet);
                echo $item('vm_edit.technical_instance_uuid', $code($vm['vm_instance_uuid'] ?? null));
                echo $item('vm_edit.technical_moid', $code($vm['vm_moid'] ?? null));
                echo $item('vm_edit.technical_host', $text($vm['vm_bound_esxi_host'] ?? null));
                echo $item('vm_edit.technical_inventory', h(vm_edit_inventory_text(virtusphere_vm_inventory_observation($vm, $inventory))));
                ?>
            </dl>
        </section>
    <?php
}

/**
 * The path of the VM as a step bar (VB3): one step per VIRTUSPHERE_VM_PHASES
 * entry, the steps before the current phase reached, the current one marked.
 * The phase comes from its one owner (lib/vm_phase.php), the order is its rank;
 * nothing here derives a state.
 *
 * Shape and text carry the state, never the colour alone (R59): a reached step
 * shows a check mark, the current one `aria-current="step"` and a filled index,
 * an open one its number; each says its state in words to a screen reader. The
 * bar names no finding: the editor lists every finding with its full sentence
 * right below (VmFindingShortTextTest), and a short form above it would say the
 * same thing twice. No step shows a time: the time of an earlier step would
 * need a mapping from status events to phases that no owner has, and the
 * current step's clock is already in the findings below.
 */
function vm_edit_phase_steps_html(string $phase): string
{
    $current = in_array($phase, VIRTUSPHERE_VM_PHASES, true) ? virtusphere_vm_phase_rank($phase) : 0;
    $html = '<ol class="vm-phase-steps" aria-label="' . h(__t('vm_edit.phase_steps_label')) . '">';
    foreach (VIRTUSPHERE_VM_PHASES as $index => $step) {
        $rank = $index + 1;
        $state = $rank < $current ? 'reached' : ($rank === $current ? 'current' : 'open');
        $html .= '<li class="vm-phase-step vm-phase-step-' . $state . '"' . ($state === 'current' ? ' aria-current="step"' : '') . '>'
            . '<span class="vm-phase-step-index" aria-hidden="true">' . ($state === 'reached' ? '&#10003;' : h((string) $rank)) . '</span>'
            . '<span class="vm-phase-step-name">' . h(portal_vm_phase_label($step))
            . '<span class="sr-only"> (' . h(__t('vm_edit.phase_step_' . $state)) . ')</span></span></li>';
    }

    return $html . '</ol>';
}

/**
 * The link of one finding in the VM editor. A finding whose target is the editor
 * lands on the section that explains it on this page; every other target resolves
 * exactly as in the VM list (lib/vm_phase_cells.php).
 *
 * @param array<string, mixed> $finding one entry of virtusphere_vm_findings()
 * @param array<string, mixed> $workContext
 */
function vm_edit_finding_href(array $finding, int $missionId, int $vmId, array $workContext): string
{
    $link = (array) ($finding['link'] ?? []);
    if ((string) ($link['target'] ?? '') !== VIRTUSPHERE_VM_FINDING_LINK_VM_EDITOR) {
        return vm_finding_href($finding, $missionId, $vmId, $workContext);
    }

    return match ((string) ($finding['kind'] ?? '')) {
        VIRTUSPHERE_VM_FINDING_CLIENT_PHASE_FAILED, VIRTUSPHERE_VM_FINDING_CLIENT_PHASE_UNCONFIRMED => '#vm-client-phases',
        VIRTUSPHERE_VM_FINDING_PXE_UNWATCHED, VIRTUSPHERE_VM_FINDING_OS_INSTALL_WATCHING, VIRTUSPHERE_VM_FINDING_OS_INSTALL_OVERDUE => '#vm-progress-watch',
        default => '#vm-technical',
    };
}

/**
 * The device sync's cause in the technical block (MX1): code, rollout revision
 * and observation time. It is read from the MECM-wait finding, so the block
 * shows a cause exactly where the finding names it (Q7: a pending VM only), and
 * null otherwise. The code is the token of the system status cause line; the
 * finding above carries its words.
 *
 * @param list<array<string, mixed>> $findings in severity order
 */
function vm_edit_sync_cause_html(array $findings): ?string
{
    foreach ($findings as $finding) {
        $params = (array) ($finding['params'] ?? []);
        $code = (string) ($params['cause'] ?? '');
        if ($code === '' || !in_array((string) ($finding['kind'] ?? ''), [VIRTUSPHERE_VM_FINDING_MECM_PENDING, VIRTUSPHERE_VM_FINDING_MECM_PENDING_OVERDUE], true)) {
            continue;
        }
        $observedAt = (string) ($params['cause_observed_at'] ?? '');

        return '<code>' . h($code) . '</code> ' . h($observedAt === ''
            ? __t('vm_edit.technical_sync_cause_detail_no_time', ['revision' => (int) ($params['cause_revision'] ?? 0)])
            : __t('vm_edit.technical_sync_cause_detail', ['revision' => (int) ($params['cause_revision'] ?? 0), 'time' => portal_format_timestamp($observedAt)]));
    }

    return null;
}

/**
 * The inventory line of the technical block: the state of the reading and, where
 * it counts as evidence, the time of that inventory. Exhaustive over the closed
 * states of lib/vm_inventory_observation.php; an unknown state gets the neutral
 * sentence, never its token.
 *
 * @param array{state:string, power:?string, time:string} $observation
 */
function vm_edit_inventory_text(array $observation): string
{
    $time = $observation['time'];
    $at = $time === '' ? '' : portal_format_timestamp($time);

    return match ((string) $observation['state']) {
        VIRTUSPHERE_VM_INVENTORY_UNBOUND => __t('vm_edit.inventory_unbound'),
        VIRTUSPHERE_VM_INVENTORY_NONE => __t('vm_edit.inventory_none'),
        VIRTUSPHERE_VM_INVENTORY_UNANSWERED => __t('vm_edit.inventory_unanswered'),
        VIRTUSPHERE_VM_INVENTORY_STALE => $at === ''
            ? __t('vm_edit.inventory_stale_no_time')
            : __t('vm_edit.inventory_stale', ['time' => $at]),
        VIRTUSPHERE_VM_INVENTORY_MISSING => __t('vm_edit.inventory_missing', ['time' => $at]),
        VIRTUSPHERE_VM_INVENTORY_PRESENT => match ((string) ($observation['power'] ?? '')) {
            'poweredOn' => __t('vm_edit.inventory_powered_on', ['time' => $at]),
            'poweredOff' => __t('vm_edit.inventory_powered_off', ['time' => $at]),
            'suspended' => __t('vm_edit.inventory_suspended', ['time' => $at]),
            default => __t('vm_edit.inventory_power_unknown', ['time' => $at]),
        },
        default => __t('vm_edit.inventory_unknown'),
    };
}

/**
 * The event cell of one timeline entry (editor and chronicle, SP3). The job text
 * links into the job log only for a reader with deploy.run, the permission
 * deploy_log.php asks for (F2); everyone else reads the same words without a link.
 * The caller decides that permission once per page.
 *
 * @param array{kind:string,row:array<string,mixed>} $entry from virtusphere_vm_timeline() or virtusphere_vm_history_merge()
 * @param array<string, mixed> $workContext
 */
function vm_timeline_event_html(array $entry, int $missionId, int $vmId, array $workContext, bool $canOpenJobLog): string
{
    $link = static fn (string $url, string $text): string => '<a href="' . h($url) . '">' . h($text) . '</a>';
    $jobLink = static fn (int $jobId, string $text): string => $canOpenJobLog ? $link(deploy_job_log_url($jobId), $text) : h($text);
    $row = (array) $entry['row'];
    $jobId = (int) ($row['id'] ?? 0);
    $mode = (string) ($row['mode'] ?? '');
    $package = trim((string) ($row['project_name'] ?? '') . ' ' . (string) ($row['package_version'] ?? ''));
    $runUrl = static fn (): string => package_report_detail_url($missionId, $vmId, (string) ($row['run_id'] ?? ''), $workContext);
    $failed = (int) ($row['reported_failures'] ?? 0) > 0 || (string) ($row['wrapper_result'] ?? '') === 'failed';
    $detail = (string) ($row['detail'] ?? '');
    $note = (string) $entry['kind'] === VIRTUSPHERE_VM_TIMELINE_STATUS
        ? virtusphere_vm_status_note_text((string) ($row['note'] ?? ''), Lang::locale())
        : '';
    $clientEvent = match ((string) ($row['event'] ?? '')) {
        VIRTUSPHERE_CLIENT_EVENT_STARTED => __t('vm_timeline.client_started'),
        VIRTUSPHERE_CLIENT_EVENT_FINISHED => __t('vm_timeline.client_finished'),
        VIRTUSPHERE_CLIENT_EVENT_FAILED => __t('vm_timeline.client_failed'),
        default => __t('vm_timeline.client_unknown'),
    };

    return match ((string) $entry['kind']) {
        VIRTUSPHERE_VM_TIMELINE_STATUS => lifecycle_badge((string) ($row['lifecycle_state'] ?? ''))
            . ' ' . mecm_sync_badge((string) ($row['mecm_sync_state'] ?? ''))
            . ($note === '' ? '' : ' <span>' . h($note) . '</span>'),
        VIRTUSPHERE_VM_TIMELINE_JOB_STARTED => $jobLink($jobId, $mode === ''
            ? __t('vm_timeline.job_started_no_mode', ['id' => $jobId])
            : __t('vm_timeline.job_started', ['id' => $jobId, 'mode' => deploy_mode_label($mode)])),
        VIRTUSPHERE_VM_TIMELINE_JOB_FINISHED => $jobLink($jobId, __t('vm_timeline.job_finished', ['id' => $jobId]))
            . ' ' . deploy_job_status_badge((string) ($row['status'] ?? '')),
        VIRTUSPHERE_VM_TIMELINE_PACKAGE_RECEIVED => $link($runUrl(), __t('vm_timeline.package_received', ['package' => $package])),
        VIRTUSPHERE_VM_TIMELINE_PACKAGE_COMPLETED => $link($runUrl(), __t('vm_timeline.package_completed', ['package' => $package]))
            . ' ' . ($failed
                ? portal_badge('warning', __t('vm_timeline.package_failed'))
                : portal_badge('success', __t('vm_timeline.package_ok'))),
        VIRTUSPHERE_VM_TIMELINE_CLIENT => h(client_phase_label((string) ($row['phase'] ?? '')) . ': ' . $clientEvent)
            . ($detail === '' ? '' : ' <span class="muted">' . h($detail) . '</span>'),
        default => '',
    };
}

/**
 * The VM timeline (plan ST-2, section 4.4): status events, deploy jobs, package runs
 * and client events in one table, open without a click. The whole chronicle with
 * filters and paging is its own page (SP3, F3), linked from here; the section and
 * its link stay without entries (NL1, user decision 01.11.2026), because the
 * chronicle also holds sources the timeline does not show. The caller owns the
 * visibility guard like the panel above.
 *
 * @param array{entries:list<array<string,mixed>>,truncated:bool} $timeline from virtusphere_vm_timeline()
 * @param array<string, mixed> $workContext
 */
function render_vm_status_history(array $timeline, int $missionId, int $vmId, array $workContext, ?bool $canOpenJobLog = null): void
{
    $canOpenJobLog ??= can('deploy.run');
    $event = static fn (array $entry): string => vm_timeline_event_html($entry, $missionId, $vmId, $workContext, $canOpenJobLog);
    ?>
        <section class="panel" aria-labelledby="vm-timeline-heading">
            <h2 id="vm-timeline-heading"><?php echo h(__t('vm_timeline.heading')); ?></h2>
            <p class="muted"><?php echo h(__t('vm_timeline.hint', ['days' => VIRTUSPHERE_STATUS_EVENT_RETENTION_DAYS])); ?></p>
            <p><a href="<?php echo h(vm_history_url($missionId, $vmId, $workContext)); ?>" data-vm-history-link><?php echo h(__t('vm_history.open_full')); ?></a></p>
            <?php if ($timeline['entries'] === []) { ?>
                <p class="muted"><?php echo h(__t('vm_timeline.empty')); ?></p>
            <?php } else { ?>
            <?php if ($timeline['truncated']) { ?>
                <p class="muted"><?php echo h(__t('vm_timeline.truncated', ['limit' => VIRTUSPHERE_VM_TIMELINE_LIMIT])); ?></p>
            <?php } ?>
            <div class="table-wrap" tabindex="0">
                <table>
                    <thead><tr><th><?php echo h(__t('vm_edit.th_time')); ?></th><th><?php echo h(__t('vm_timeline.th_source')); ?></th><th><?php echo h(__t('vm_edit.th_event')); ?></th><th><?php echo h(__t('vm_edit.status_history_actor')); ?></th></tr></thead>
                    <tbody>
                    <?php foreach ($timeline['entries'] as $entry) {
                        $at = (string) $entry['at'];
                        $row = (array) $entry['row'];
                        $actor = $entry['kind'] === VIRTUSPHERE_VM_TIMELINE_STATUS ? (string) ($row['actor_name'] ?? '') : '';
                        ?>
                        <tr>
                            <td class="nowrap"><?php echo $at === '' ? portal_empty_value() : h(portal_format_timestamp($at)); ?></td>
                            <td><?php echo h(__t('vm_timeline.source_' . $entry['source'])); ?></td>
                            <td><?php echo $event($entry); ?></td>
                            <td><?php echo $actor !== '' ? h($actor) : portal_empty_value(); ?></td>
                        </tr>
                    <?php } ?>
                    </tbody>
                </table>
            </div>
            <?php } ?>
        </section>
    <?php
}
