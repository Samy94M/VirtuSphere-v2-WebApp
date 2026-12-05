<?php

declare(strict_types=1);

/**
 * Pure validation of one MECM name-check report (AW4, ADR-0043 Amendment 4).
 *
 * The schema is closed like reportDeviceCauses: an unknown field, a numeric
 * string where an integer belongs, a hostname MECM would never receive, a VM
 * named twice or a device listed twice refuses the whole report with 400 and one
 * of the closed tokens in VIRTUSPHERE_MECM_NAME_CHECK_ERRORS. A portal that
 * silently dropped part of a report would make "delivered" and "discarded" look
 * the same to the script (ADR-0038).
 *
 * Whether an entry still describes the VM (unbound, current revision, same
 * hostname key) is the repository's decision, per entry
 * (lib/repo/vm_mecm_name_hits.php).
 */

require_once __DIR__ . '/constants.php';
require_once __DIR__ . '/mecm_hostname.php';
require_once __DIR__ . '/mecm_name_check_constants.php';

/**
 * @return array{error:string,status:int}|array{report:array{schema_version:int,run_id:string,complete:bool,hits:list<array{vm_id:int,rollout_revision:int,vm_hostname:string,device_count:int,devices:list<array{resource_id:int,has_mac:bool}>}>}}
 */
function mecm_name_check_validate(array $data): array
{
    $fields = ['schema_version', 'run_id', 'complete', 'hits'];
    if (array_diff(array_keys($data), $fields) !== []) {
        return mecm_name_check_error('unknown_field');
    }
    if (array_diff($fields, array_keys($data)) !== []) {
        return mecm_name_check_error('missing_field');
    }
    if ($data['schema_version'] !== VIRTUSPHERE_MECM_NAME_CHECK_SCHEMA_VERSION) {
        return mecm_name_check_error('unsupported_schema');
    }
    $runId = $data['run_id'];
    if (!is_string($runId) || preg_match(VIRTUSPHERE_RUN_ID_PATTERN, $runId) !== 1) {
        return mecm_name_check_error('invalid_run_id');
    }
    if (!is_bool($data['complete'])) {
        return mecm_name_check_error('invalid_complete');
    }
    $entries = $data['hits'];
    if (!is_array($entries) || !array_is_list($entries)) {
        return mecm_name_check_error('invalid_hits');
    }
    if (count($entries) > VIRTUSPHERE_MECM_NAME_CHECK_MAX_ENTRIES) {
        return mecm_name_check_error('too_many_hits');
    }

    $hits = [];
    $seen = [];
    foreach ($entries as $entry) {
        $hit = mecm_name_check_entry($entry);
        if (is_string($hit)) {
            return mecm_name_check_error($hit);
        }
        if (isset($seen[$hit['vm_id']])) {
            return mecm_name_check_error('duplicate_vm_id');
        }
        $seen[$hit['vm_id']] = true;
        $hits[] = $hit;
    }

    return ['report' => [
        'schema_version' => VIRTUSPHERE_MECM_NAME_CHECK_SCHEMA_VERSION,
        'run_id' => $runId,
        'complete' => $data['complete'],
        'hits' => $hits,
    ]];
}

/**
 * One hit: the VM, the revision and hostname the sync read from the list, how
 * many MECM devices carry that name and up to VIRTUSPHERE_MECM_NAME_CHECK_MAX_DEVICES
 * of them. Exactly min(device_count, max) devices are named, each once.
 *
 * @return array{vm_id:int,rollout_revision:int,vm_hostname:string,device_count:int,devices:list<array{resource_id:int,has_mac:bool}>}|string the entry, or its refusal token
 */
function mecm_name_check_entry(mixed $entry): array|string
{
    $fields = ['vm_id', 'rollout_revision', 'vm_hostname', 'device_count', 'devices'];
    if (!is_array($entry) || ($entry !== [] && array_is_list($entry))
        || array_diff(array_keys($entry), $fields) !== [] || array_diff($fields, array_keys($entry)) !== []
    ) {
        return 'invalid_hit';
    }
    $vmId = $entry['vm_id'];
    if (!is_int($vmId) || $vmId < 1 || $vmId > VIRTUSPHERE_MECM_NAME_CHECK_VM_ID_MAX) {
        return 'invalid_vm_id';
    }
    $revision = $entry['rollout_revision'];
    if (!is_int($revision) || $revision < 1) {
        return 'invalid_rollout_revision';
    }
    // Only a name MECM could ever receive is a hit; the portal hands out no other.
    $hostname = $entry['vm_hostname'];
    if (!is_string($hostname) || $hostname !== trim($hostname) || !mecm_hostname_is_rollout_valid($hostname)) {
        return 'invalid_vm_hostname';
    }
    $count = $entry['device_count'];
    if (!is_int($count) || $count < 1 || $count > VIRTUSPHERE_MECM_NAME_CHECK_DEVICE_COUNT_MAX) {
        return 'invalid_device_count';
    }
    $list = $entry['devices'];
    if (!is_array($list) || !array_is_list($list) || count($list) !== min($count, VIRTUSPHERE_MECM_NAME_CHECK_MAX_DEVICES)) {
        return 'invalid_devices';
    }

    $devices = [];
    $seen = [];
    foreach ($list as $device) {
        if (!is_array($device) || ($device !== [] && array_is_list($device))
            || array_diff(array_keys($device), ['resource_id', 'has_mac']) !== []
            || array_diff(['resource_id', 'has_mac'], array_keys($device)) !== []
        ) {
            return 'invalid_device';
        }
        $resourceId = $device['resource_id'];
        if (!is_int($resourceId) || $resourceId < 1 || $resourceId > VIRTUSPHERE_MECM_NAME_CHECK_RESOURCE_ID_MAX
            || !is_bool($device['has_mac'])
        ) {
            return 'invalid_device';
        }
        if (isset($seen[$resourceId])) {
            return 'duplicate_resource_id';
        }
        $seen[$resourceId] = true;
        $devices[] = ['resource_id' => $resourceId, 'has_mac' => $device['has_mac']];
    }

    return [
        'vm_id' => $vmId,
        'rollout_revision' => $revision,
        'vm_hostname' => $hostname,
        'device_count' => $count,
        'devices' => $devices,
    ];
}

/** @return array{error:string,status:int} */
function mecm_name_check_error(string $code): array
{
    return ['error' => $code, 'status' => 400];
}
