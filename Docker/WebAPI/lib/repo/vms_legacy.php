<?php

declare(strict_types=1);

/** Compatibility surface for the legacy aggregate VM API. Wire behavior is unchanged. */

// Bound each prepared IN-list independently of the number of VMs in a mission.
// This remains request-local: callers receive a fresh aggregate on every read.
const REPO_VM_RELATION_BATCH_SIZE = 500;

/** @return list<array<string, mixed>> */
function getVMs(mysqli $connection, int $missionId): array
{
    $missionId = repo_id($missionId);
    $stmt = $connection->prepare('SELECT * FROM deploy_vms WHERE mission_id = ? ORDER BY vm_name');
    $stmt->bind_param('i', $missionId);
    $stmt->execute();
    $vms = repo_fetch_all($stmt->get_result());

    $packagesByVm = [];
    $interfacesByVm = [];
    $disksByVm = [];
    $vmIds = array_map(static fn (array $vm): int => (int) $vm['id'], $vms);

    foreach (array_chunk($vmIds, REPO_VM_RELATION_BATCH_SIZE) as $batchIds) {
        $placeholders = implode(',', array_fill(0, count($batchIds), '?'));
        $types = str_repeat('i', count($batchIds));

        $packageStmt = $connection->prepare(
            'SELECT dvp.vm_id AS relation_vm_id, dp.*'
            . ' FROM deploy_packages dp INNER JOIN deploy_vm_packages dvp ON dp.id = dvp.package_id'
            . ' WHERE dvp.vm_id IN (' . $placeholders . ')'
            . ' ORDER BY dvp.vm_id, dp.package_name'
        );
        $packageStmt->bind_param($types, ...$batchIds);
        $packageStmt->execute();
        foreach (repo_fetch_all($packageStmt->get_result()) as $package) {
            $vmId = (int) $package['relation_vm_id'];
            unset($package['relation_vm_id']);
            $packagesByVm[$vmId][] = $package;
        }

        $interfaceStmt = $connection->prepare(
            'SELECT * FROM deploy_interfaces WHERE vm_id IN (' . $placeholders . ') ORDER BY vm_id, id'
        );
        $interfaceStmt->bind_param($types, ...$batchIds);
        $interfaceStmt->execute();
        foreach (repo_fetch_all($interfaceStmt->get_result()) as $interface) {
            $interfacesByVm[(int) $interface['vm_id']][] = $interface;
        }

        $diskStmt = $connection->prepare(
            'SELECT * FROM deploy_disks WHERE vm_id IN (' . $placeholders . ') ORDER BY vm_id, id'
        );
        $diskStmt->bind_param($types, ...$batchIds);
        $diskStmt->execute();
        foreach (repo_fetch_all($diskStmt->get_result()) as $disk) {
            $disksByVm[(int) $disk['vm_id']][] = $disk;
        }
    }

    foreach ($vms as &$vm) {
        $vmId = (int) $vm['id'];
        $vm['packages'] = $packagesByVm[$vmId] ?? [];
        $vm['interfaces'] = $interfacesByVm[$vmId] ?? [];
        $vm['disks'] = $disksByVm[$vmId] ?? [];
        $vm['progress_watch_kind'] = virtusphere_vm_progress_watch_kind($vm);
        $vm['progress_attention'] = virtusphere_vm_progress_attention($vm);
    }
    unset($vm);

    return $vms;
}

/** @return list<array<string, mixed>> */
function repo_fetch_related(mysqli $connection, string $sql, int $vmId): array
{
    $stmt = $connection->prepare($sql);
    $stmt->bind_param('i', $vmId);
    $stmt->execute();

    return repo_fetch_all($stmt->get_result());
}
