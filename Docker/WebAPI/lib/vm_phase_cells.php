<?php

declare(strict_types=1);

/**
 * The phase and finding cells of the VM list (portal/vms.php) and of the
 * dashboard VM overview (lib/vm_overview_page.php). Both tables show the same
 * derived phase and the same findings, so the cells live here and cannot drift
 * apart. Words and badges come from lib/portal_status_display.php and
 * lib/layout_presenters.php; a finding's closed link target (lib/vm_phase.php)
 * becomes an href here, with the work context of the page (A40).
 */

require_once __DIR__ . '/layout_presenters.php';
require_once __DIR__ . '/vm_phase.php';
require_once __DIR__ . '/vm_urls.php';
require_once __DIR__ . '/deploy_urls.php';
require_once __DIR__ . '/deploy_log_filter.php';
require_once __DIR__ . '/system_status_urls.php';
require_once __DIR__ . '/help_page.php';
require_once __DIR__ . '/package_report_page.php';

/**
 * The phase badge. The raw stage value (x/5) is the tooltip, so the operator
 * still finds the value the MECM interface reads. A template has no stage.
 *
 * @param array<string,mixed> $vm
 */
function vm_phase_cell(array $vm, string $phase): string
{
    $badge = vm_phase_badge($phase);
    if ($phase === VIRTUSPHERE_VM_PHASE_TEMPLATE) {
        return $badge;
    }

    return '<span title="' . h(__t('status.phase_technical', ['status' => (string) ($vm['vm_status'] ?? '')])) . '">'
        . $badge . '</span>';
}

/**
 * The MECM cell: the sync state and, beside it, whether a transfer is queued.
 *
 * @param array<string,mixed> $vm
 */
function vm_mecm_cell(array $vm): string
{
    return mecm_sync_badge((string) ($vm['mecm_sync_state'] ?? ''))
        . ' <span class="muted">' . h(mecm_updated_display($vm['updated'] ?? 0)) . '</span>';
}

/**
 * The status cells of one VM row, by their live key (VB2). The VM list,
 * the VM overview and the live poll (lib/vm_status_live.php) all take them from
 * here, so a cell that follows without a reload is the cell the page rendered.
 * No other file calls the cell renderers (VmStatusLiveContractTest). "since" is
 * the VM list's "Seit" (VB3, renderer in lib/vm_list_cells.php); the overview
 * has no such column and its script finds no cell for the key.
 *
 * @param array<string,mixed> $vm
 * @param list<array<string,mixed>> $findings in severity order
 * @param array<string,mixed> $workContext
 * @return array{phase:string,finding:string,since:string,mecm:string}
 */
function vm_live_cells(array $vm, string $phase, array $findings, int $missionId, array $workContext): array
{
    require_once __DIR__ . '/vm_list_cells.php';

    return [
        'phase' => vm_phase_cell($vm, $phase),
        'finding' => vm_findings_cell($findings, $missionId, (int) ($vm['id'] ?? 0), $workContext),
        'since' => vm_since_cell($vm, $findings),
        'mecm' => vm_mecm_cell($vm),
    ];
}

/**
 * The page a finding links to, resolved from its closed target. An unknown
 * target lands in the VM editor, which lists every finding of the VM.
 *
 * @param array<string,mixed> $finding one entry of virtusphere_vm_findings()
 * @param array<string,mixed> $workContext
 */
function vm_finding_href(array $finding, int $missionId, int $vmId, array $workContext): string
{
    $link = (array) ($finding['link'] ?? []);

    return match ((string) ($link['target'] ?? '')) {
        // E1: a failed create unit opens that VM's FAIL lines, not the log top.
        VIRTUSPHERE_VM_FINDING_LINK_JOB_LOG => (int) ($link['create_position'] ?? 0) > 0
            ? deploy_log_create_unit_url((int) ($link['job_id'] ?? 0), [
                'position' => (int) $link['create_position'],
                'total' => (int) ($link['create_total'] ?? 0),
                'severity' => VIRTUSPHERE_DEPLOY_LOG_SEVERITY_FAIL,
            ])
            : deploy_job_log_url((int) ($link['job_id'] ?? 0)),
        VIRTUSPHERE_VM_FINDING_LINK_DEPLOY => deploy_mission_url($missionId),
        VIRTUSPHERE_VM_FINDING_LINK_SYSTEM_STATUS_MECM => system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_MECM),
        VIRTUSPHERE_VM_FINDING_LINK_SYSTEM_STATUS_ESXI => system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_ESXI),
        VIRTUSPHERE_VM_FINDING_LINK_HELP_MECM_NAME => help_url('missions', 'help-mecm-name-check'),
        VIRTUSPHERE_VM_FINDING_LINK_PACKAGE_RUN => package_report_detail_url(
            $missionId,
            $vmId,
            (string) ($link['run_id'] ?? ''),
            $workContext
        ),
        default => vm_edit_url($missionId, $vmId, null, $workContext),
    };
}

/**
 * The short form of a finding for the tables (SP4 R3, F7): the kind in a few
 * words, without time, number or name. The full sentence of
 * portal_vm_finding_text() stays the tooltip and the editor's text. The two
 * job_failed variants keep their own words, because an unknown outcome is not
 * a failure (WK-04/WK-07 A). An unknown kind gets the neutral sentence.
 *
 * @param array<string,mixed> $finding one entry of virtusphere_vm_findings()
 */
function vm_finding_short_text(array $finding): string
{
    $kind = (string) ($finding['kind'] ?? '');
    $params = (array) ($finding['params'] ?? []);
    if ($kind === VIRTUSPHERE_VM_FINDING_JOB_FAILED && !empty($params['create_failed'])) {
        return __t('status.finding_short_create_failed');
    }
    if ($kind === VIRTUSPHERE_VM_FINDING_JOB_FAILED && !empty($params['outcome_unknown'])) {
        return __t('status.finding_short_job_outcome_unknown');
    }

    return isset(VIRTUSPHERE_VM_FINDINGS[$kind])
        ? __t('status.finding_short_' . $kind)
        : __t('status.finding_unknown');
}

/**
 * The findings cell: the most severe finding as a link with its badge in the
 * short form and the full sentence as tooltip, and "+n" for the rest, which
 * leads to the VM editor where all of them are listed with their sentence.
 *
 * @param list<array<string,mixed>> $findings in severity order
 * @param array<string,mixed> $workContext
 */
function vm_findings_cell(array $findings, int $missionId, int $vmId, array $workContext): string
{
    if ($findings === []) {
        return portal_empty_value();
    }

    $first = $findings[0];
    $html = '<a href="' . h(vm_finding_href($first, $missionId, $vmId, $workContext))
        . '" title="' . h(portal_vm_finding_text($first)) . '">'
        . portal_badge((string) virtusphere_vm_finding_meta($first)['badge'], vm_finding_short_text($first)) . '</a>';

    $more = count($findings) - 1;
    if ($more > 0) {
        $html .= ' <a href="' . h(vm_edit_url($missionId, $vmId, null, $workContext))
            . '" title="' . h(__t('status.finding_more_title', ['count' => $more])) . '">'
            . h(__t('status.finding_more', ['count' => $more])) . '</a>';
    }

    return $html;
}
