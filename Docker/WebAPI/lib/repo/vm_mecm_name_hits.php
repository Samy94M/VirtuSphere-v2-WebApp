<?php

declare(strict_types=1);

/**
 * deploy_vm_mecm_name_hits (migration 0076, AW4): the MECM devices that already
 * carry the Windows hostname of a VM that is not bound to MECM yet, as the device
 * sync last reported them through `mecm_report.php?action=reportNameCheck`. This
 * file builds the sync's check list and is the table's only writer, reader and
 * purge (MecmNameHitsContractTest derives that from every PHP file).
 *
 * Display data, not a callback: nothing here touches deploy_vms, and a hit never
 * blocks a deployment. The revision fence (ADR-0043) decides PER ENTRY like
 * reportDeviceCauses: an entry whose VM is bound meanwhile, whose revision is not
 * the current one or whose hostname key no longer matches is counted as `stale`;
 * one whose VM is gone as `unknown_vm`. `complete = true` replaces the rows of
 * other runs in the same transaction; `complete = false` only upserts.
 */

require_once __DIR__ . '/../constants.php';
require_once __DIR__ . '/../defaults.php';
require_once __DIR__ . '/../mecm_hostname.php';
require_once __DIR__ . '/../mecm_name_check_constants.php';
require_once __DIR__ . '/../mecm_rollout_fence.php';
require_once __DIR__ . '/helpers.php';

/**
 * The check list for the device sync: every VM of a real mission that is not
 * bound to MECM and whose rollout hostname MECM could receive, newest first, at
 * most VIRTUSPHERE_MECM_NAME_CHECK_LIST_MAX_VMS of them. Templates and names that
 * never reach MECM are left out, because neither can collide there.
 *
 * @return array{truncated:bool,vms:list<array{vm_id:int,rollout_revision:int,vm_hostname:string,macs:list<string>}>}
 */
function repo_mecm_name_check_list(mysqli $db): array
{
    $stmt = $db->prepare("SELECT v.id, v.mecm_rollout_hostname, v.mecm_rollout_revision, m.mission_name
          FROM deploy_vms v
          INNER JOIN deploy_missions m ON m.id = v.mission_id
         WHERE (v.mecm_id IS NULL OR v.mecm_id = '')
         ORDER BY v.id DESC");
    $stmt->execute();

    $vms = [];
    $truncated = false;
    foreach (repo_fetch_all($stmt->get_result()) as $row) {
        $hostname = (string) ($row['mecm_rollout_hostname'] ?? '');
        if (mission_name_is_template((string) $row['mission_name']) || !mecm_hostname_is_rollout_valid($hostname)) {
            continue;
        }
        if (count($vms) >= VIRTUSPHERE_MECM_NAME_CHECK_LIST_MAX_VMS) {
            $truncated = true;
            break;
        }
        $vms[(int) $row['id']] = [
            'vm_id' => (int) $row['id'],
            'rollout_revision' => $row['mecm_rollout_revision'] === null
                ? VIRTUSPHERE_MECM_ROLLOUT_REVISION_INITIAL
                : (int) $row['mecm_rollout_revision'],
            'vm_hostname' => trim($hostname),
            'macs' => [],
        ];
    }

    foreach (array_chunk(array_keys($vms), VIRTUSPHERE_MECM_NAME_CHECK_MAX_ENTRIES) as $batch) {
        $in = implode(',', array_fill(0, count($batch), '?'));
        $macs = $db->prepare("SELECT vm_id, mac FROM deploy_interfaces
            WHERE vm_id IN ($in) AND mac IS NOT NULL AND mac <> '' ORDER BY vm_id, id");
        $macs->bind_param(str_repeat('i', count($batch)), ...$batch);
        $macs->execute();
        foreach (repo_fetch_all($macs->get_result()) as $row) {
            $vmId = (int) $row['vm_id'];
            if (isset($vms[$vmId])) {
                $vms[$vmId]['macs'][] = (string) $row['mac'];
            }
        }
    }

    return ['truncated' => $truncated, 'vms' => array_values($vms)];
}

/**
 * @param array{run_id:string,complete:bool,hits:list<array{vm_id:int,rollout_revision:int,vm_hostname:string,device_count:int,devices:list<array{resource_id:int,has_mac:bool}>}>} $report
 *   a report validated by mecm_name_check_validate()
 * @return array{accepted:int,stale:int,unknown_vm:int,deduplicated:bool}
 */
function repo_vm_mecm_name_hits_record(mysqli $db, array $report): array
{
    return repo_transaction($db, static function () use ($db, $report): array {
        $runId = (string) $report['run_id'];
        $hits = $report['hits'];
        $vmIds = array_map(static fn (array $hit): int => (int) $hit['vm_id'], $hits);
        $vms = repo_vm_mecm_name_hits_vm_states($db, $vmIds);
        $stored = repo_vm_mecm_name_hits_rows($db, $vmIds, true);

        $counts = ['accepted' => 0, 'stale' => 0, 'unknown_vm' => 0];
        $changed = false;
        foreach ($hits as $hit) {
            $vmId = (int) $hit['vm_id'];
            $vm = $vms[$vmId] ?? null;
            if ($vm === null) {
                $counts['unknown_vm']++;
                continue;
            }
            if (!repo_vm_mecm_name_hits_admissible($vm, (int) $hit['rollout_revision'], (string) $hit['vm_hostname'])) {
                $counts['stale']++;
                continue;
            }
            $devices = repo_vm_mecm_name_hits_encode_devices($hit['devices']);
            $key = mecm_hostname_key((string) $hit['vm_hostname']);
            $row = $stored[$vmId] ?? null;
            if ($row !== null && $row['run_id'] === $runId && $row['hostname_key'] === $key
                && $row['rollout_revision'] === (int) $hit['rollout_revision']
                && $row['device_count'] === (int) $hit['device_count'] && $row['devices_raw'] === $devices
            ) {
                $counts['accepted']++;
                continue;
            }
            if (repo_vm_mecm_name_hits_upsert($db, $hit, $key, $devices, $runId)) {
                $counts['accepted']++;
                $changed = true;
                continue;
            }
            // Deleted, bound, reset or renamed between the read above and this
            // write: the conditional write refused it; count what it is now.
            $counts[repo_vm_mecm_name_hits_vm_states($db, [$vmId]) === [] ? 'unknown_vm' : 'stale']++;
        }

        if ($report['complete'] === true) {
            $stmt = $db->prepare('DELETE FROM deploy_vm_mecm_name_hits WHERE run_id <> ?');
            $stmt->bind_param('s', $runId);
            $stmt->execute();
            $changed = $changed || $stmt->affected_rows > 0;
        }

        return $counts + ['deduplicated' => !$changed];
    });
}

/**
 * Whether a hit still describes the VM: not bound to MECM, the reported revision
 * is the current one (the same pure function every MECM callback uses) and the
 * reported hostname has the key of the current rollout snapshot. A template VM
 * never goes to MECM and is never admissible, even with a legacy snapshot.
 *
 * @param array{is_template:bool,mecm_id:?string,mecm_rollout_hostname:?string,mecm_rollout_revision:?int,mecm_previous_id:?string} $vm
 */
function repo_vm_mecm_name_hits_admissible(array $vm, int $revision, string $hostname): bool
{
    $key = mecm_hostname_key($hostname);

    return !$vm['is_template']
        && ($vm['mecm_id'] === null || $vm['mecm_id'] === '')
        && mecm_rollout_fence_revision_current($revision, $vm['mecm_rollout_revision'], $vm['mecm_previous_id'])
        && $key !== '' && $key === mecm_hostname_key($vm['mecm_rollout_hostname']);
}

/**
 * One conditional upsert. The INSERT ... SELECT repeats the admission predicate
 * against the row as it is at write time, so a VM deleted, bound, reset or
 * renamed meanwhile gets no row and no foreign-key error. The key is ASCII
 * (only valid NetBIOS names pass the validator), so LOWER(TRIM()) answers like
 * mecm_hostname_key().
 *
 * @param array{vm_id:int,rollout_revision:int,device_count:int} $hit
 */
function repo_vm_mecm_name_hits_upsert(mysqli $db, array $hit, string $key, string $devices, string $runId): bool
{
    $vmId = (int) $hit['vm_id'];
    $revision = (int) $hit['rollout_revision'];
    $count = (int) $hit['device_count'];
    $initial = VIRTUSPHERE_MECM_ROLLOUT_REVISION_INITIAL;
    $stmt = $db->prepare("INSERT INTO deploy_vm_mecm_name_hits (vm_id, hostname_key, rollout_revision, device_count, devices, run_id, observed_at)
        SELECT v.id, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP
          FROM deploy_vms v
         WHERE v.id = ? AND (v.mecm_id IS NULL OR v.mecm_id = '')
           AND COALESCE(v.mecm_rollout_revision, ?) = ? AND LOWER(TRIM(v.mecm_rollout_hostname)) = ?
        ON DUPLICATE KEY UPDATE hostname_key = ?, rollout_revision = ?, device_count = ?, devices = ?, run_id = ?,
            observed_at = CURRENT_TIMESTAMP");
    $stmt->bind_param(
        'siissiiissiiss',
        $key,
        $revision,
        $count,
        $devices,
        $runId,
        $vmId,
        $initial,
        $revision,
        $key,
        $key,
        $revision,
        $count,
        $devices,
        $runId
    );
    $stmt->execute();

    return $stmt->affected_rows > 0;
}

/**
 * The stored form of the named devices: compact JSON in report order, ASCII only.
 *
 * @param list<array{resource_id:int,has_mac:bool}> $devices
 */
function repo_vm_mecm_name_hits_encode_devices(array $devices): string
{
    $list = array_map(static fn (array $device): array => [
        'resource_id' => (int) $device['resource_id'],
        'has_mac' => (bool) $device['has_mac'],
    ], $devices);

    return (string) json_encode($list, JSON_THROW_ON_ERROR);
}

/**
 * The named devices of a stored row, ResourceIDs as text like mecm_previous_id.
 * A row this writer did not produce yields no device rather than a guess.
 *
 * @return list<array{resource_id:string,has_mac:bool}>
 */
function repo_vm_mecm_name_hits_decode_devices(string $raw): array
{
    $decoded = json_decode($raw, true);
    if (!is_array($decoded) || !array_is_list($decoded)) {
        return [];
    }
    $devices = [];
    foreach ($decoded as $device) {
        if (is_array($device) && is_int($device['resource_id'] ?? null) && is_bool($device['has_mac'] ?? null)) {
            $devices[] = ['resource_id' => (string) $device['resource_id'], 'has_mac' => $device['has_mac']];
        }
    }

    return $devices;
}

/**
 * @param list<int> $vmIds
 * @return array<int,array{is_template:bool,mecm_id:?string,mecm_rollout_hostname:?string,mecm_rollout_revision:?int,mecm_previous_id:?string}>
 */
function repo_vm_mecm_name_hits_vm_states(mysqli $db, array $vmIds): array
{
    if ($vmIds === []) {
        return [];
    }
    $in = implode(',', array_fill(0, count($vmIds), '?'));
    $stmt = $db->prepare('SELECT v.id, v.mecm_id, v.mecm_rollout_hostname, v.mecm_rollout_revision, v.mecm_previous_id, m.mission_name
        FROM deploy_vms v INNER JOIN deploy_missions m ON m.id = v.mission_id WHERE v.id IN (' . $in . ')');
    $stmt->bind_param(str_repeat('i', count($vmIds)), ...$vmIds);
    $stmt->execute();

    $states = [];
    foreach (repo_fetch_all($stmt->get_result()) as $row) {
        $states[(int) $row['id']] = [
            'is_template' => mission_name_is_template((string) $row['mission_name']),
            'mecm_id' => $row['mecm_id'] === null ? null : (string) $row['mecm_id'],
            'mecm_rollout_hostname' => $row['mecm_rollout_hostname'] === null ? null : (string) $row['mecm_rollout_hostname'],
            'mecm_rollout_revision' => $row['mecm_rollout_revision'] === null ? null : (int) $row['mecm_rollout_revision'],
            'mecm_previous_id' => $row['mecm_previous_id'] === null ? null : (string) $row['mecm_previous_id'],
        ];
    }

    return $states;
}

/**
 * @param list<int> $vmIds
 * @return array<int,array{hostname_key:string,rollout_revision:int,device_count:int,devices_raw:string,run_id:string,observed_at:string}>
 */
function repo_vm_mecm_name_hits_rows(mysqli $db, array $vmIds, bool $forUpdate = false): array
{
    if ($vmIds === []) {
        return [];
    }
    $in = implode(',', array_fill(0, count($vmIds), '?'));
    $stmt = $db->prepare('SELECT vm_id, hostname_key, rollout_revision, device_count, devices, run_id, observed_at
        FROM deploy_vm_mecm_name_hits WHERE vm_id IN (' . $in . ')' . ($forUpdate ? ' FOR UPDATE' : ''));
    $stmt->bind_param(str_repeat('i', count($vmIds)), ...$vmIds);
    $stmt->execute();

    $rows = [];
    foreach (repo_fetch_all($stmt->get_result()) as $row) {
        $rows[(int) $row['vm_id']] = [
            'hostname_key' => (string) $row['hostname_key'],
            'rollout_revision' => (int) $row['rollout_revision'],
            'device_count' => (int) $row['device_count'],
            'devices_raw' => (string) $row['devices'],
            'run_id' => (string) $row['run_id'],
            'observed_at' => (string) $row['observed_at'],
        ];
    }

    return $rows;
}

/**
 * The current hit of each given VM: only a row that still admits (unbound,
 * current revision, same hostname key). A row from before a rename, a reset or
 * the binding is not shown; the next complete report or the retention removes
 * it. Whether a hit is SHOWN (for example not when the only device is the VM's
 * own previous one) is the display's decision (lib/vm_mecm_name_hit.php).
 *
 * @param list<int> $vmIds
 * @return array<int,array{device_count:int,devices:list<array{resource_id:string,has_mac:bool}>,observed_at:string}>
 */
function repo_vm_mecm_name_hits_current(mysqli $db, array $vmIds): array
{
    $vmIds = array_values(array_unique(array_filter(array_map('intval', $vmIds), static fn (int $id): bool => $id > 0)));
    $rows = repo_vm_mecm_name_hits_rows($db, $vmIds);
    if ($rows === []) {
        return [];
    }
    $states = repo_vm_mecm_name_hits_vm_states($db, array_keys($rows));

    $current = [];
    foreach ($rows as $vmId => $row) {
        $vm = $states[$vmId] ?? null;
        if ($vm === null || !repo_vm_mecm_name_hits_admissible($vm, $row['rollout_revision'], $row['hostname_key'])) {
            continue;
        }
        $current[$vmId] = [
            'device_count' => $row['device_count'],
            'devices' => repo_vm_mecm_name_hits_decode_devices($row['devices_raw']),
            'observed_at' => $row['observed_at'],
        ];
    }

    return $current;
}

/** Retention: a hit not observed again within the window is removed. */
function repo_purge_mecm_name_hits(mysqli $db, int $retentionDays = VIRTUSPHERE_MECM_NAME_CHECK_RETENTION_DAYS): int
{
    $stmt = $db->prepare('DELETE FROM deploy_vm_mecm_name_hits WHERE observed_at < DATE_SUB(NOW(), INTERVAL ? DAY)');
    $stmt->bind_param('i', $retentionDays);
    $stmt->execute();

    return $stmt->affected_rows;
}
