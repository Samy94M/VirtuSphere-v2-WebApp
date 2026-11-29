<?php

declare(strict_types=1);

require_once __DIR__ . '/esxi_inventory_evidence.php';
require_once __DIR__ . '/inventory_error_constants.php';
require_once __DIR__ . '/portal_time.php';
require_once __DIR__ . '/layout_response.php';

/** " Grund: <sentence>" for a known reason code; nothing for an unknown or empty one. */
function system_status_esxi_observation_reason_part(string $code): string
{
    return in_array($code, VIRTUSPHERE_INVENTORY_OBSERVATION_REASONS, true)
        ? ' ' . __t('system_status.inv_observation_reason', ['reason' => __t('system_status.inv_observation_reason_' . $code)])
        : '';
}

/** @return list<string> */
function system_status_esxi_evidence_lines(array $evidence): array
{
    $lines = [__t((int) ($evidence['semantics'] ?? 1) === 2
        ? 'system_status.inv_name_semantics_exact'
        : 'system_status.inv_name_semantics_legacy')];
    $observation = is_array($evidence['observation'] ?? null) ? $evidence['observation'] : [];
    $outcome = (string) ($observation['outcome'] ?? '');
    if ($outcome !== '') {
        $outcome = in_array($outcome, ['answered', 'failed', 'skipped'], true) ? $outcome : 'unknown';
        $lines[] = __t('system_status.inv_observation_' . $outcome, [
            'time' => portal_format_timestamp($observation['attempted_at'] ?? null),
            'reason_part' => system_status_esxi_observation_reason_part((string) ($observation['reason_code'] ?? '')),
        ]);
    }
    $resolution = is_array($evidence['datacenter_resolution'] ?? null) ? $evidence['datacenter_resolution'] : null;
    if ($resolution !== null) {
        $lines[] = esxi_datacenter_detail_message($resolution);
    }
    return $lines;
}
