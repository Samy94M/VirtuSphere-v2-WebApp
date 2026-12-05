<?php

declare(strict_types=1);

/**
 * The MECM name hit of a VM as finding parameters (AW4, ADR-0043 Amendment 4).
 * Pure: no database, no clock of its own, no writer. The stored row comes from
 * repo_vm_mecm_name_hits_current() (lib/repo/vm_mecm_name_hits.php) through the
 * evidence slice `mecm_name_hit`; lib/vm_phase_findings.php turns the result
 * into the finding `mecm_name_taken` and lib/deploy_network_blockers.php into
 * the queue warning, so both decide with this one function.
 *
 * A hit whose only device is the VM's own previous device (its tombstone after
 * "Reset MECM ID") is not shown again: the finding `old_mecm_device` already
 * names exactly that device. A hit older than
 * VIRTUSPHERE_MECM_NAME_CHECK_AS_OF_AFTER_SECONDS names its observation time
 * ("Stand"), so a device deleted meanwhile is not read as a fresh report.
 */

require_once __DIR__ . '/mecm_name_check_constants.php';
require_once __DIR__ . '/status_evidence.php';

/**
 * @param mixed $hit the evidence slice: `device_count`, `devices` (each
 *   `resource_id` as text and `has_mac`) and `observed_at`, or null
 * @param ?string $previousId the VM's `mecm_previous_id`
 * @return array{}|array{ids:string,count:int,more:bool,without_mac:bool,observed_at:string,as_of:bool}
 */
function virtusphere_vm_mecm_name_hit_params(mixed $hit, ?string $previousId, int $now): array
{
    if (!is_array($hit) || !is_array($hit['devices'] ?? null) || $hit['devices'] === []) {
        return [];
    }
    $count = (int) ($hit['device_count'] ?? 0);
    $ids = [];
    $withoutMac = false;
    foreach ($hit['devices'] as $device) {
        if (!is_array($device) || (string) ($device['resource_id'] ?? '') === '') {
            continue;
        }
        $ids[] = (string) $device['resource_id'];
        $withoutMac = $withoutMac || ($device['has_mac'] ?? true) === false;
    }
    if ($ids === [] || $count < count($ids)) {
        return [];
    }
    $previous = trim((string) $previousId);
    if ($count === 1 && $previous !== '' && $ids[0] === $previous) {
        return [];
    }

    $observedAt = (string) ($hit['observed_at'] ?? '');
    $observed = virtusphere_evidence_timestamp($observedAt, $now);

    return [
        'ids' => implode(', ', $ids),
        'count' => $count,
        'more' => $count > count($ids),
        'without_mac' => $withoutMac,
        // An unusable time is not claimed; the hit itself still shows.
        'observed_at' => $observed === null ? '' : $observedAt,
        'as_of' => $observed !== null && $now - $observed >= VIRTUSPHERE_MECM_NAME_CHECK_AS_OF_AFTER_SECONDS,
    ];
}
