<?php

declare(strict_types=1);

require_once __DIR__ . '/vm_ram.php';
// portal_empty_value() (R5/G28).
require_once __DIR__ . '/layout_presenters.php';

/** @param array<string, mixed> $vm */
function vms_page_location_override(array $vm): string
{
    $parts = array_filter([
        trim((string) ($vm['vm_datastore'] ?? '')),
        trim((string) ($vm['vm_datacenter'] ?? '')),
    ], static fn (string $value): bool => $value !== '');

    return implode(' / ', $parts);
}

/**
 * The "Größe" column (VB3): CPU and RAM in one cell, "4 vCPU · 8 GB". Two
 * columns of one number each took two sort headers' worth of width for what
 * the operator reads as one fact. An empty value keeps its place as the shared
 * empty value (portal_empty_value(), R5/G28), so the two halves never swap
 * sides; a VM with neither shows the empty value alone. Returns HTML.
 *
 * @param array<string, mixed> $vm
 */
function vms_page_size_html(array $vm): string
{
    $cpu = trim((string) ($vm['vm_cpu'] ?? ''));
    $ram = trim((string) ($vm['vm_ram'] ?? ''));
    if ($cpu === '' && $ram === '') {
        return portal_empty_value();
    }

    return __t('vms.size_value', [
        'cpu' => $cpu === '' ? portal_empty_value() : h($cpu),
        'ram' => $ram === '' ? portal_empty_value() : h(vm_ram_format($ram)),
    ]);
}

/**
 * Comparator of the "Größe" column: the first key, then the second on a tie,
 * both numeric like portal_sort_number().
 *
 * @return callable(array,array):int
 */
function vms_page_sort_size(string $first, string $second): callable
{
    return static fn (array $a, array $b): int => [(float) ($a[$first] ?? 0), (float) ($a[$second] ?? 0)]
        <=> [(float) ($b[$first] ?? 0), (float) ($b[$second] ?? 0)];
}

/**
 * The "Umfang" column (VB3): network adapters, disks and packages as three
 * counts in one narrow cell. The visible form is the bare numbers in the order
 * the header names; the words travel as the tooltip and as screen-reader text,
 * so no reader has to guess which number is which.
 *
 * @param array<string, mixed> $vm
 */
function vms_page_scope_html(array $vm): string
{
    $counts = [
        'interfaces' => count((array) ($vm['interfaces'] ?? [])),
        'disks' => count((array) ($vm['disks'] ?? [])),
        'packages' => count((array) ($vm['packages'] ?? [])),
    ];
    // __t() does not pluralize (R26): one sentence part per count and number.
    $parts = [];
    foreach ($counts as $kind => $count) {
        $parts[] = __t('vms.scope_' . $kind . ($count === 1 ? '_one' : '_many'), ['count' => $count]);
    }
    $words = implode(', ', $parts);

    return '<span title="' . h($words) . '" aria-hidden="true">'
        . h(implode(' · ', array_map('strval', $counts))) . '</span>'
        . '<span class="sr-only">' . h($words) . '</span>';
}

/**
 * Stream the already sorted VM list as CSV when the page requests it.
 *
 * @param array<string, mixed> $user
 * @param array<string, mixed> $mission
 * @param list<array<string, mixed>> $rows
 * @param array<int, list<array<string, mixed>>> $networkIssuesByVm
 */
function vms_export_csv_if_requested(
    mysqli $connection,
    array $user,
    int $missionId,
    array $mission,
    array $rows,
    array $networkIssuesByVm
): void {
    if (($_GET['export'] ?? '') !== 'csv') {
        return;
    }

    // Override columns are stable in the export even when every value is empty.
    $header = [
        __t('vms.th_vm_name'), __t('vms.th_hostname'), __t('vms.th_os'), __t('vms.th_cpu'), __t('vms.csv_ram'),
        __t('common.status'), __t('vms.csv_phase'), __t('vms.th_datastore_override'), __t('vms.th_datacenter_override'),
        __t('vms.th_mecm'), __t('vms.th_interfaces'), __t('vms.th_disks'), __t('vms.th_packages'),
        __t('vms.csv_network_status'), __t('vms.csv_network_detail'),
    ];
    $csvRows = [];
    foreach ($rows as $vm) {
        $networkIssues = $networkIssuesByVm[(int) $vm['id']] ?? [];
        $networkDetail = implode(';', array_map(static fn (array $issue): string => (string) $issue['code'] . ((string) $issue['vlan'] !== '' ? ':' . (string) $issue['vlan'] : ''), $networkIssues));
        $csvRows[] = [
            (string) ($vm['vm_name'] ?? ''),
            (string) ($vm['vm_hostname'] ?? ''),
            (string) ($vm['vm_os'] ?? ''),
            (string) ($vm['vm_cpu'] ?? ''),
            (string) ($vm['vm_ram'] ?? ''),
            (string) ($vm['vm_status'] ?? ''),
            (string) ($vm['phase'] ?? ''),
            (string) ($vm['vm_datastore'] ?? ''),
            (string) ($vm['vm_datacenter'] ?? ''),
            (string) ($vm['mecm_sync_state'] ?? ''),
            (string) count($vm['interfaces'] ?? []),
            (string) count($vm['disks'] ?? []),
            (string) count($vm['packages'] ?? []),
            $networkIssues === [] ? 'valid' : 'invalid',
            $networkDetail,
        ];
    }
    audit_event($connection, VIRTUSPHERE_AUDIT_EVENT_VM_LIST_EXPORTED, 'mission', $missionId, VIRTUSPHERE_AUDIT_RESULT_SUCCESS, [
        'row_count' => count($csvRows),
    ], (int) $user['id']);
    portal_send_csv('vms-' . (string) $mission['mission_name'], $header, $csvRows);
}
