<?php

declare(strict_types=1);

/**
 * deploy_vm_mecm_unowned_rules (migration 0074, TS1-K8, ADR-0034 Amendment 11):
 * MECM membership rules that the device sync found present and desired but
 * without provenance. This file is the table's only writer, reader and purge.
 *
 * Display data, not a callback: the report writes nothing in deploy_vms, so the
 * revision fence (ADR-0043) decides PER ENTRY and a refused entry is counted
 * (`stale`, `unknown_vm`), never answered with 409 and never audited. Unlike the
 * device-sync causes, an entry is admitted without the getDeviceList predicate:
 * the sync reports at the end of its run, when updateDevice has usually taken the
 * VM off the queue already, and the observation is still true.
 *
 * Per admitted entry, in one transaction with the rest of the report:
 *  - rows of the VM under another revision go (a reset made them refer to an
 *    old MECM device);
 *  - rows of a PROBED collection that is no longer present without provenance
 *    go (the sync read it and found it absent or owned);
 *  - every reported rule is upserted with this run and the server time.
 * A collection the sync did not probe keeps its row: that is exactly the
 * leftover rule of an OS or package that is no longer desired, which nothing
 * else would show (user decision K8-4: no time-based retention).
 *
 * Nothing here claims ownership. The only way from an observation to provenance
 * is the explicit adoption of a person (repo_mecm_unowned_rule_adopt()).
 */

require_once __DIR__ . '/../constants.php';
require_once __DIR__ . '/../mecm_rollout_fence.php';
require_once __DIR__ . '/../mecm_unowned_report.php';
require_once __DIR__ . '/helpers.php';
require_once __DIR__ . '/mecm_provenance.php';

/** Why an adoption was refused; the portal maps each to its sentence. */
final class MecmUnownedRuleAdoptRefused extends RuntimeException
{
    public function __construct(private readonly string $reasonCode)
    {
        parent::__construct('MECM rule adoption refused: ' . $reasonCode);
    }

    public function reasonCode(): string
    {
        return $this->reasonCode;
    }
}

const VIRTUSPHERE_MECM_ADOPT_REFUSED_NOT_OBSERVED = 'not_observed';
const VIRTUSPHERE_MECM_ADOPT_REFUSED_ALREADY_OWNED = 'already_owned';
const VIRTUSPHERE_MECM_ADOPT_REFUSED_VM_MISSING = 'vm_missing';

/**
 * @param array{run_id:string,entries:list<array{vm_id:int,rollout_revision:int,probed:list<string>,unowned:list<array{collection_id:string,collection_name:string,type:string}>}>} $report
 *   a report validated by mecm_unowned_report_validate()
 * @return array{accepted:int,stale:int,unknown_vm:int}
 */
function repo_mecm_unowned_record(mysqli $db, array $report): array
{
    return repo_transaction($db, static function () use ($db, $report): array {
        $runId = (string) $report['run_id'];
        $entries = $report['entries'];
        $vms = repo_mecm_unowned_vm_states($db, array_map(static fn (array $entry): int => (int) $entry['vm_id'], $entries));

        $counts = ['accepted' => 0, 'stale' => 0, 'unknown_vm' => 0];
        foreach ($entries as $entry) {
            $vmId = (int) $entry['vm_id'];
            $revision = (int) $entry['rollout_revision'];
            $vm = $vms[$vmId] ?? null;
            if ($vm === null) {
                $counts['unknown_vm']++;
                continue;
            }
            if (!mecm_rollout_fence_revision_current($revision, $vm['mecm_rollout_revision'], $vm['mecm_previous_id'])) {
                $counts['stale']++;
                continue;
            }

            repo_execute($db, 'DELETE FROM deploy_vm_mecm_unowned_rules WHERE vm_id = ? AND rollout_revision <> ?', 'ii', [$vmId, $revision]);
            $unownedIds = array_map(static fn (array $rule): string => $rule['collection_id'], $entry['unowned']);
            $gone = array_values(array_diff($entry['probed'], $unownedIds));
            if ($gone !== []) {
                $in = implode(',', array_fill(0, count($gone), '?'));
                repo_execute(
                    $db,
                    'DELETE FROM deploy_vm_mecm_unowned_rules WHERE vm_id = ? AND BINARY collection_id IN (' . $in . ')',
                    'i' . str_repeat('s', count($gone)),
                    array_merge([$vmId], $gone)
                );
            }

            foreach ($entry['unowned'] as $rule) {
                repo_mecm_unowned_upsert($db, $vmId, $revision, $rule, $runId);
            }
            // The conditional insert writes nothing for a VM deleted or reset
            // between the read above and the write; count what it is now.
            $now = repo_mecm_unowned_vm_states($db, [$vmId])[$vmId] ?? null;
            if ($now === null) {
                $counts['unknown_vm']++;
            } elseif (!mecm_rollout_fence_revision_current($revision, $now['mecm_rollout_revision'], $now['mecm_previous_id'])) {
                $counts['stale']++;
            } else {
                $counts['accepted']++;
            }
        }

        return $counts;
    });
}

/**
 * One conditional upsert. The INSERT ... SELECT repeats the revision fence
 * against the VM row as it is at write time, so a VM deleted or reset meanwhile
 * gets no row and no foreign-key error. For a reported revision the fence
 * function reduces to "stored revision, or the initial one when NULL, equals the
 * reported one" (as in lib/repo/vm_sync_causes.php).
 *
 * @param array{collection_id:string,collection_name:string,type:string} $rule
 */
function repo_mecm_unowned_upsert(mysqli $db, int $vmId, int $revision, array $rule, string $runId): void
{
    $initial = VIRTUSPHERE_MECM_ROLLOUT_REVISION_INITIAL;
    $collectionId = $rule['collection_id'];
    $name = $rule['collection_name'];
    $type = $rule['type'];
    $stmt = $db->prepare('INSERT INTO deploy_vm_mecm_unowned_rules (vm_id, collection_id, collection_name, collection_type, rollout_revision, run_id, observed_at)
        SELECT v.id, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP
          FROM deploy_vms v
         WHERE v.id = ? AND COALESCE(v.mecm_rollout_revision, ?) = ?
        ON DUPLICATE KEY UPDATE collection_name = ?, collection_type = ?, rollout_revision = ?, run_id = ?, observed_at = CURRENT_TIMESTAMP');
    $stmt->bind_param('sssisiiissis', $collectionId, $name, $type, $revision, $runId, $vmId, $initial, $revision, $name, $type, $revision, $runId);
    $stmt->execute();
}

/**
 * @param list<int> $vmIds
 * @return array<int,array{mecm_rollout_revision:?int,mecm_previous_id:?string}>
 */
function repo_mecm_unowned_vm_states(mysqli $db, array $vmIds): array
{
    $vmIds = array_values(array_unique($vmIds));
    if ($vmIds === []) {
        return [];
    }
    $in = implode(',', array_fill(0, count($vmIds), '?'));
    $stmt = $db->prepare('SELECT id, mecm_rollout_revision, mecm_previous_id FROM deploy_vms WHERE id IN (' . $in . ')');
    $stmt->bind_param(str_repeat('i', count($vmIds)), ...$vmIds);
    $stmt->execute();

    $states = [];
    foreach (repo_fetch_all($stmt->get_result()) as $row) {
        $states[(int) $row['id']] = [
            'mecm_rollout_revision' => $row['mecm_rollout_revision'] === null ? null : (int) $row['mecm_rollout_revision'],
            'mecm_previous_id' => $row['mecm_previous_id'] === null ? null : (string) $row['mecm_previous_id'],
        ];
    }

    return $states;
}

/**
 * The rules of one VM that are in MECM without provenance, as the editor shows
 * them: only rows of the VM's current revision, never a rule that has a
 * provenance row by now (a later report of the sync or an adoption), ordered by
 * type and name. The reader decides this, so neither reportMembership nor the
 * provenance writer has to know the table.
 *
 * @return list<array{collection_id:string,collection_name:string,collection_type:string,observed_at:string}>
 */
function repo_mecm_unowned_for_vm(mysqli $db, int $vmId): array
{
    $stmt = $db->prepare('SELECT o.collection_id, o.collection_name, o.collection_type, o.observed_at
        FROM deploy_vm_mecm_unowned_rules o
        INNER JOIN deploy_vms v ON v.id = o.vm_id
        WHERE o.vm_id = ?
          AND o.rollout_revision = COALESCE(v.mecm_rollout_revision, ?)
          AND NOT EXISTS (SELECT 1 FROM deploy_vm_mecm_rules r WHERE r.vm_id = o.vm_id AND BINARY r.collection_id = BINARY o.collection_id)
        ORDER BY o.collection_type, o.collection_name, o.collection_id');
    $initial = VIRTUSPHERE_MECM_ROLLOUT_REVISION_INITIAL;
    $stmt->bind_param('ii', $vmId, $initial);
    $stmt->execute();

    $rows = [];
    foreach (repo_fetch_all($stmt->get_result()) as $row) {
        $rows[] = [
            'collection_id' => (string) $row['collection_id'],
            'collection_name' => (string) $row['collection_name'],
            'collection_type' => (string) $row['collection_type'],
            'observed_at' => (string) $row['observed_at'],
        ];
    }

    return $rows;
}

/**
 * The explicit adoption of one observed rule by a person (ADR-0034 decision
 * "Adoption ist eine ausdrückliche Portal-Aktion mit menschlichem Akteur").
 *
 * Under the mission lock, then the VM row (the established deploy lock order),
 * it re-reads the observation of the VM's CURRENT revision and refuses with a
 * closed reason when it is gone or the rule already has provenance. It then
 * writes the provenance row with origin `explicitly_adopted` through the
 * provenance owner and deletes the observation, in the same transaction. The
 * caller decides the queueing and the audit row inside the same transaction.
 *
 * @return array{collection_id:string,collection_name:string,collection_type:string}
 */
function repo_mecm_unowned_rule_adopt(mysqli $db, int $missionId, int $vmId, string $collectionId, string $actor): array
{
    // Portal-only path: the machine endpoint that records reports must not load
    // the deploy guards and their credential dependencies.
    require_once __DIR__ . '/deploy_job_guards.php';

    return repo_transaction($db, static function () use ($db, $missionId, $vmId, $collectionId, $actor): array {
        if (repo_deploy_lock_mission($db, $missionId) === null) {
            throw new MecmUnownedRuleAdoptRefused(VIRTUSPHERE_MECM_ADOPT_REFUSED_VM_MISSING);
        }
        $vm = repo_fetch_one($db, 'SELECT id, mecm_rollout_revision FROM deploy_vms WHERE id = ? AND mission_id = ? LIMIT 1 FOR UPDATE', 'ii', [$vmId, $missionId]);
        if ($vm === null) {
            throw new MecmUnownedRuleAdoptRefused(VIRTUSPHERE_MECM_ADOPT_REFUSED_VM_MISSING);
        }
        $revision = $vm['mecm_rollout_revision'] === null ? VIRTUSPHERE_MECM_ROLLOUT_REVISION_INITIAL : (int) $vm['mecm_rollout_revision'];

        $observed = repo_fetch_one(
            $db,
            'SELECT id, collection_id, collection_name, collection_type FROM deploy_vm_mecm_unowned_rules
              WHERE vm_id = ? AND BINARY collection_id = ? AND rollout_revision = ? LIMIT 1 FOR UPDATE',
            'isi',
            [$vmId, $collectionId, $revision]
        );
        if ($observed === null || !in_array((string) $observed['collection_type'], VIRTUSPHERE_MECM_RULE_TYPES, true)) {
            throw new MecmUnownedRuleAdoptRefused(VIRTUSPHERE_MECM_ADOPT_REFUSED_NOT_OBSERVED);
        }
        foreach (repo_mecm_rules_for_vm($db, $vmId) as $owned) {
            if ((string) $owned['collection_id'] === $collectionId) {
                throw new MecmUnownedRuleAdoptRefused(VIRTUSPHERE_MECM_ADOPT_REFUSED_ALREADY_OWNED);
            }
        }

        $rule = [
            'collection_id' => (string) $observed['collection_id'],
            'collection_name' => (string) $observed['collection_name'],
            'collection_type' => (string) $observed['collection_type'],
        ];
        repo_mecm_rule_adopt($db, $vmId, $rule, $actor);
        repo_execute($db, 'DELETE FROM deploy_vm_mecm_unowned_rules WHERE id = ?', 'i', [(int) $observed['id']]);

        return $rule;
    });
}
