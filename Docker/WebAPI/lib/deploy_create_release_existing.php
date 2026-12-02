<?php

declare(strict_types=1);

require_once __DIR__ . '/deploy_constants.php';
require_once __DIR__ . '/deploy_create_release.php';
require_once __DIR__ . '/lang.php';
require_once __DIR__ . '/repo/helpers.php';

/**
 * Whether an operator may release an unresolved create unit AS EXISTING (AU5,
 * ADR-0041 amendment 2026-12-02, ADR-0036 amendment to WM-E2a).
 *
 * This is the reverse of the release in deploy_create_release.php. There the
 * fresh inventory finds nothing and the unit may be created again; here the
 * fresh inventory finds a VM of exactly the unit's name, and the release ends
 * "nobody knows" so that another run treats that VM as its own and aligns it,
 * instead of creating a second one or stopping at identity_conflict.
 *
 * It never declares the VM finished. The unit becomes `failed` with
 * `operator_released_existing`, never `succeeded`: nothing here has seen the
 * hardware, and the next run's Prepare is what checks the VM live (exactly one
 * namesake, matching UUID) before its only mutation.
 *
 * Two cases, and nothing else:
 *
 *  - `bound`: the portal VM already carries the instance UUID the inventory
 *    reports under this name, and the row says the attempt aligned an existing
 *    own VM (existed_before = 1 with that very precheck UUID). A launch only ever
 *    addressed that VM by UUID, so no second VM can have appeared. Nothing is
 *    bound.
 *  - `new`: the portal VM carries no UUID, the job's Prepare did NOT find the
 *    name right before the launch (existed_before = 0), a launch is evidenced
 *    (async job id or durable launch intent), and the inventory UUID is bound to
 *    no other portal VM. The release binds it; the operator states in a second
 *    attestation that this VM is the one the job created and exists once.
 *
 * A stored UUID that differs from the one under this name - including the
 * IDR-P02 replacement, where the stored UUID was proven absent - is refused
 * (`existing_stored_uuid_differs`). Replacing a binding stays with the success
 * commit, which alone rotates the report generation and forgets the MACs.
 *
 * The freshness half of the evidence is not copied: it is the very decision of
 * the not-created release, minus its two "something is there" codes.
 */

const VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_BOUND = 'bound';
const VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW = 'new';

/** The closed reasons a release as existing is refused beyond the shared ones. */
const VIRTUSPHERE_CREATE_RELEASE_EXISTING_BLOCKERS = [
    'existing_vm_not_in_inventory',
    'existing_bound_vm_renamed_on_host',
    'existing_inventory_identity_incomplete',
    'existing_portal_vm_changed',
    'existing_stored_uuid_differs',
    'existing_evidence_contradictory',
    'existing_launch_not_evidenced',
    'existing_uuid_bound_elsewhere',
];

/**
 * The two codes of the not-created release that say "something IS there". They
 * are what this release is about, so they never refuse it.
 */
const VIRTUSPHERE_CREATE_RELEASE_NOT_CREATED_ONLY_BLOCKERS = [
    'release_inventory_name_present',
    'release_inventory_uuid_present',
];

/** The shared codes that say the inventory is no evidence yet. */
const VIRTUSPHERE_CREATE_RELEASE_INVENTORY_FRESHNESS_BLOCKERS = [
    'release_inventory_never_succeeded',
    'release_inventory_vm_kind_unanswered',
    'release_inventory_stale',
];

/**
 * @return array{
 *     eligible:bool,
 *     blockers:list<string>,
 *     case:?string,
 *     unit:?array<string,mixed>,
 *     evidence:array<string,mixed>,
 *     vm:?array<string,mixed>,
 *     credential_id:int,
 *     mission_id:int,
 *     inventory_instance_uuid:string,
 *     inventory_moid:string,
 *     stored_instance_uuid:string
 * }
 */
function deploy_create_release_existing_blockers(mysqli $db, int $jobId, int $position, bool $lock = false): array
{
    // Mission, job and unit are locked here in the order of every create owner.
    $shared = deploy_create_release_blockers($db, $jobId, $position, $lock);
    $decision = [
        'eligible' => false,
        'blockers' => array_values(array_diff($shared['blockers'], VIRTUSPHERE_CREATE_RELEASE_NOT_CREATED_ONLY_BLOCKERS)),
        'case' => null,
        'unit' => $shared['unit'],
        'evidence' => $shared['evidence'],
        'vm' => null,
        'credential_id' => 0,
        'mission_id' => 0,
        'inventory_instance_uuid' => '',
        'inventory_moid' => '',
        'stored_instance_uuid' => '',
    ];
    $unit = $shared['unit'];
    if ($unit === null) {
        return $decision;
    }
    $job = repo_fetch_one($db, 'SELECT mission_id, credential_esxi_id FROM deploy_jobs WHERE id = ? LIMIT 1', 'i', [$jobId]);
    $decision['mission_id'] = (int) ($job['mission_id'] ?? 0);
    $decision['credential_id'] = (int) ($job['credential_esxi_id'] ?? 0);
    // Like the not-created release: what the inventory says counts only once
    // the inventory is evidence at all.
    if (array_intersect($decision['blockers'], VIRTUSPHERE_CREATE_RELEASE_INVENTORY_FRESHNESS_BLOCKERS) !== []) {
        return $decision;
    }

    $specific = deploy_create_release_existing_specific($db, $decision['mission_id'], $decision['credential_id'], $unit, $lock);
    $decision['blockers'] = array_values(array_unique([...$decision['blockers'], ...$specific['blockers']]));
    $decision['case'] = $specific['case'];
    $decision['vm'] = $specific['vm'];
    $decision['stored_instance_uuid'] = $specific['stored_instance_uuid'];
    $decision['inventory_instance_uuid'] = $specific['inventory_instance_uuid'];
    $decision['inventory_moid'] = $specific['inventory_moid'];
    $decision['eligible'] = $decision['blockers'] === [] && $specific['case'] !== null;

    return $decision;
}

/**
 * The half of the decision that is this release's own: its codes, the case,
 * and the identity it read on the way.
 *
 * @param array<string,mixed> $unit
 * @return array{
 *     blockers:list<string>,
 *     case:?string,
 *     vm:?array<string,mixed>,
 *     stored_instance_uuid:string,
 *     inventory_instance_uuid:string,
 *     inventory_moid:string
 * }
 */
function deploy_create_release_existing_specific(mysqli $db, int $missionId, int $credentialId, array $unit, bool $lock): array
{
    $found = [
        'blockers' => [],
        'case' => null,
        'vm' => null,
        'stored_instance_uuid' => '',
        'inventory_instance_uuid' => '',
        'inventory_moid' => '',
    ];
    $vmId = $unit['vm_id'] === null ? 0 : (int) $unit['vm_id'];
    // Locked after mission, job and unit, the order of the success commit.
    $vm = $vmId > 0 && $missionId > 0
        ? repo_fetch_one(
            $db,
            'SELECT id, vm_name, vm_moid, vm_instance_uuid FROM deploy_vms WHERE id = ? AND mission_id = ? LIMIT 1'
            . ($lock ? ' FOR UPDATE' : ''),
            'ii',
            [$vmId, $missionId]
        )
        : null;
    // A portal rename since this job would bind or align a VM under a name the
    // portal no longer gives it; the next run would look for the new name.
    if ($vm === null || (string) $vm['vm_name'] !== (string) $unit['vm_name']) {
        $found['blockers'] = ['existing_portal_vm_changed'];

        return $found;
    }
    $found['vm'] = $vm;
    $stored = trim((string) ($vm['vm_instance_uuid'] ?? ''));
    $found['stored_instance_uuid'] = $stored;

    $entry = deploy_create_release_existing_inventory_entry($db, $credentialId, (string) $unit['vm_name']);
    if ($entry === null) {
        // The bound VM under another name is still the VM; aligning it would
        // first need it back under its portal name (IDR-P02 renamed rule).
        $found['blockers'] = [$stored !== '' && deploy_create_release_uuid_present($db, $credentialId, $stored)
            ? 'existing_bound_vm_renamed_on_host'
            : 'existing_vm_not_in_inventory'];

        return $found;
    }
    $found['inventory_instance_uuid'] = $entry['instance_uuid'];
    $found['inventory_moid'] = $entry['moid'];
    if ($entry['instance_uuid'] === '' || $entry['moid'] === '') {
        $found['blockers'] = ['existing_inventory_identity_incomplete'];

        return $found;
    }

    $existedBefore = $unit['existed_before'] === null ? null : (int) $unit['existed_before'];
    if ($stored !== '') {
        if (strcasecmp($stored, $entry['instance_uuid']) !== 0) {
            $found['blockers'] = ['existing_stored_uuid_differs'];
        } elseif ($existedBefore !== 1 || strcasecmp(trim((string) ($unit['precheck_instance_uuid'] ?? '')), $stored) !== 0) {
            // The row must tell the same story: the attempt aligned this very VM.
            $found['blockers'] = ['existing_evidence_contradictory'];
        } else {
            $found['case'] = VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_BOUND;
        }

        return $found;
    }

    $blockers = [];
    // existed_before = 0: the Prepare of this job did not find the name right
    // before the launch. Without that, the VM may predate the job.
    if ($existedBefore !== 0) {
        $blockers[] = 'existing_evidence_contradictory';
    }
    if (!deploy_create_release_existing_launch_evidenced($db, $unit)) {
        $blockers[] = 'existing_launch_not_evidenced';
    }
    if (deploy_create_release_existing_uuid_bound_elsewhere($db, $entry['instance_uuid'], (int) $vm['id'], $lock)) {
        $blockers[] = 'existing_uuid_bound_elsewhere';
    }

    $found['blockers'] = $blockers;
    $found['case'] = $blockers === [] ? VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW : null;

    return $found;
}

/**
 * The inventory entry of exactly this name, or null. The column is
 * binary-collated (migration 0046), so a name that differs only in case is
 * another VM, as it is on ESXi.
 *
 * @return array{instance_uuid:string,moid:string}|null
 */
function deploy_create_release_existing_inventory_entry(mysqli $db, int $credentialId, string $name): ?array
{
    if ($credentialId <= 0 || trim($name) === '') {
        return null;
    }
    $row = repo_fetch_one(
        $db,
        'SELECT meta_json FROM deploy_esxi_inventory WHERE credential_id = ? AND kind = ? AND name = ? LIMIT 1',
        'iss',
        [$credentialId, VIRTUSPHERE_INVENTORY_KIND_VM, $name]
    );
    if ($row === null) {
        return null;
    }
    $meta = json_decode((string) ($row['meta_json'] ?? ''), true);
    $meta = is_array($meta) ? $meta : [];

    return [
        'instance_uuid' => trim((string) ($meta['instance_uuid'] ?? '')),
        'moid' => trim((string) ($meta['moid'] ?? '')),
    ];
}

/**
 * Whether this unit's launch was attempted at all: the async job id of the row,
 * or the durable launch intent the worker journals before its one mutation.
 * Without either, a VM of this name does not come from this job, and binding
 * it would be the adoption WM-E2a removed.
 *
 * @param array<string,mixed> $unit
 */
function deploy_create_release_existing_launch_evidenced(mysqli $db, array $unit): bool
{
    if (trim((string) ($unit['async_jid'] ?? '')) !== '') {
        return true;
    }
    $vmId = $unit['vm_id'] === null ? 0 : (int) $unit['vm_id'];

    return $vmId > 0 && (int) repo_scalar(
        $db,
        'SELECT COUNT(*) FROM deploy_job_vm_states WHERE job_id = ? AND vm_id = ? AND create_launch_intent = 1',
        'ii',
        [(int) $unit['job_id'], $vmId]
    ) > 0;
}

/**
 * Whether another portal VM, in any mission, already carries this instance UUID.
 *
 * Under the lock this is a locking read (`FOR SHARE`): it sees the latest
 * committed bindings rather than the transaction's older snapshot, and it holds
 * what it read until the release commits. The column has no index, so InnoDB
 * share-locks every row it scans and the gaps between them; a concurrent binding
 * of any portal VM waits for this short transaction (AU5 fix N1). The release
 * re-counts after binding (repo_deploy_create_release_existing_assert_sole()).
 */
function deploy_create_release_existing_uuid_bound_elsewhere(mysqli $db, string $instanceUuid, int $vmId, bool $lock = false): bool
{
    return (int) repo_scalar(
        $db,
        'SELECT COUNT(*) FROM deploy_vms WHERE id <> ? AND LOWER(TRIM(vm_instance_uuid)) = LOWER(?)'
        . ($lock ? ' FOR SHARE' : ''),
        'is',
        [$vmId, trim($instanceUuid)]
    ) > 0;
}

/**
 * The fields the release refuses when they are missing, per case. Reason and
 * the Recent-Tasks statement hold for both; the statement that this VM is the
 * one the job created holds only where the release binds it.
 *
 * @return array<string,string> field => message
 */
function deploy_create_release_existing_missing(?string $case, string $reason, bool $recentTasksChecked, bool $ownVmChecked): array
{
    $missing = [];
    if (trim($reason) === '') {
        $missing['reason'] = __t('deploy.recovery_err_reason_required');
    }
    if (!$recentTasksChecked) {
        $missing['recent_tasks_checked'] = __t('deploy.create_release_err_attest_required');
    }
    if ($case === VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW && !$ownVmChecked) {
        $missing['own_vm_checked'] = __t('deploy.create_release_existing_err_attest_own_required');
    }

    return $missing;
}
