<?php

declare(strict_types=1);

require_once __DIR__ . '/../deploy_constants.php';
require_once __DIR__ . '/../deploy_create_release_existing.php';
require_once __DIR__ . '/../validate.php';
require_once __DIR__ . '/deploy_create_identity.php';
require_once __DIR__ . '/helpers.php';

/**
 * The operator release of an uncertain create unit AS EXISTING (AU5), re-decided
 * under the lock like the not-created release in deploy_create_release_unit.php.
 *
 * What it writes, in one transaction with the caller's audit row:
 *
 *  - the append-only resolution (`create_unit`, `confirmed_applied`) with the
 *    operator's own words, behind `system.config`, and a fingerprint over the
 *    state they judged: unit, inventory evidence, case, both UUIDs, the MOID and
 *    both statements;
 *  - in case `new` only, the binding of the portal VM through the one binding
 *    owner, repo_deploy_vm_write_binding(): MOID, instance UUID, the job's ESXi
 *    access and its current host. No report generation, no MACs: those belong
 *    to the success commit's replacement, which this release refuses. After
 *    the write a current read re-counts the carriers of that UUID: anything but
 *    exactly one throws and rolls the whole release back;
 *  - the unit's transition `uncertain -> failed` with
 *    `operator_released_existing`. Never `succeeded`, never an outcome or a UUID
 *    in the create row (deploy_create_result_no_false_outcome_check).
 *
 * Nothing on ESXi or the Ansible host, no lifecycle or MECM state of the VM, no
 * line in the terminal job's log.
 *
 * @param bool $recentTasksChecked The operator's Recent-Tasks statement.
 * @param bool $ownVmChecked Their statement that the VM on the host is the one
 *        this job created and exists there once; required in case `new`.
 * @return array{released:bool,blockers:list<string>,resolution_id:?int,case:?string}
 */
function repo_deploy_create_release_existing_unit(
    mysqli $db,
    int $jobId,
    int $position,
    int $actorId,
    string $reason,
    ?string $reference,
    bool $recentTasksChecked,
    bool $ownVmChecked
): array {
    if ($actorId <= 0) {
        throw new InvalidArgumentException('A create release needs an actor.');
    }
    $reason = trim($reason);
    $missing = deploy_create_release_existing_missing(null, $reason, $recentTasksChecked, $ownVmChecked);
    if ($missing !== []) {
        throw new ValidationException($missing, (string) reset($missing));
    }

    return repo_transaction($db, static function () use (
        $db,
        $jobId,
        $position,
        $actorId,
        $reason,
        $reference,
        $recentTasksChecked,
        $ownVmChecked
    ): array {
        $decision = deploy_create_release_existing_blockers($db, $jobId, $position, true);
        if (!$decision['eligible'] || $decision['case'] === null || $decision['vm'] === null || $decision['unit'] === null) {
            return ['released' => false, 'blockers' => $decision['blockers'], 'resolution_id' => null, 'case' => null];
        }
        $case = $decision['case'];
        // The statement that binds is required for the case the LOCK decided,
        // not the one the page showed.
        $missing = deploy_create_release_existing_missing($case, $reason, $recentTasksChecked, $ownVmChecked);
        if ($missing !== []) {
            throw new ValidationException($missing, (string) reset($missing));
        }
        $unit = $decision['unit'];
        $vmId = (int) $decision['vm']['id'];
        $inventoryUuid = $decision['inventory_instance_uuid'];

        $previous = [
            'create_result_id' => (int) $unit['id'],
            'position' => (int) $unit['position'],
            'vm_name' => (string) $unit['vm_name'],
            'status' => (string) $unit['status'],
            'error_code' => $unit['error_code'] === null ? null : (string) $unit['error_code'],
            'async_jid' => $unit['async_jid'] === null ? null : (string) $unit['async_jid'],
            'existed_before' => $unit['existed_before'] === null ? null : (int) $unit['existed_before'],
            'precheck_instance_uuid' => $unit['precheck_instance_uuid'] === null ? null : (string) $unit['precheck_instance_uuid'],
            'inventory' => $decision['evidence'],
            'case' => $case,
            'vm_id' => $vmId,
            'inventory_instance_uuid' => $inventoryUuid,
            'inventory_moid' => $decision['inventory_moid'],
            'stored_instance_uuid' => $decision['stored_instance_uuid'],
            'recent_tasks_checked' => $recentTasksChecked,
            'own_vm_checked' => $ownVmChecked,
        ];
        $encoded = json_encode($previous, JSON_THROW_ON_ERROR);
        $scope = VIRTUSPHERE_RECOVERY_RESOLUTION_SCOPE_CREATE_UNIT;
        $code = VIRTUSPHERE_RECOVERY_RESOLUTION_CONFIRMED_APPLIED;
        $fingerprint = hash('sha256', $encoded);
        $resultId = (int) $unit['id'];
        $boundedReason = mb_substr($reason, 0, 1024);
        repo_execute(
            $db,
            'INSERT INTO deploy_recovery_resolutions
                (job_id, remote_execution_id, create_result_id, resolution_scope, resolution_code, reason, reference, evidence_fingerprint, actor_id, previous_state)
             VALUES (?, NULL, ?, ?, ?, ?, ?, ?, ?, ?)',
            // job, result, scope, code, reason, reference, fingerprint, actor, state
            'iisssssis',
            [$jobId, $resultId, $scope, $code, $boundedReason, $reference, $fingerprint, $actorId, $encoded]
        );
        $resolutionId = (int) $db->insert_id;

        $detail = 'Released by an operator who confirmed on the ESXi host that this VM exists; '
            . 'recovery resolution ' . $resolutionId . '.';
        if ($case === VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW) {
            // The second binding path (ADR-0036 amendment to WM-E2a): only an
            // unbound portal VM, only this create's own launch, only a UUID no
            // other portal VM carries - all re-proven above under the lock.
            repo_deploy_vm_write_binding(
                $db,
                $vmId,
                (int) $decision['mission_id'],
                $decision['inventory_moid'],
                $inventoryUuid,
                $decision['credential_id'] > 0 ? (int) $decision['credential_id'] : null,
                false
            );
            repo_deploy_create_release_existing_assert_sole($db, $inventoryUuid);
            $detail .= ' Bound instance UUID ' . $inventoryUuid . '.';
        }

        // The status condition is the fence, as in the not-created release.
        $stmt = $db->prepare(
            'UPDATE deploy_create_vm_results SET status = ?, error_code = ?, error_detail = ?,'
            . ' finished_at = UTC_TIMESTAMP() WHERE id = ? AND status = ?'
        );
        $failed = VIRTUSPHERE_CREATE_RESULT_STATUS_FAILED;
        $releaseCode = VIRTUSPHERE_CREATE_ERROR_OPERATOR_RELEASED_EXISTING;
        $uncertain = VIRTUSPHERE_CREATE_RESULT_STATUS_UNCERTAIN;
        $stmt->bind_param('sssis', $failed, $releaseCode, $detail, $resultId, $uncertain);
        $stmt->execute();
        if ($stmt->affected_rows !== 1) {
            throw new RuntimeException('The create unit changed while it was being released.');
        }

        return ['released' => true, 'blockers' => [], 'resolution_id' => $resolutionId, 'case' => $case];
    });
}

/**
 * The check after the binding, in the same transaction (AU5 fix N1): exactly one
 * portal VM carries the instance UUID that was just bound. The decision already
 * refused another carrier under a locking read; this current read re-counts
 * after the write, so a binding that slipped past the decision is never
 * committed. Anything else throws, and the caller's transaction rolls back the
 * binding, the resolution and the audit row together.
 */
function repo_deploy_create_release_existing_assert_sole(mysqli $db, string $instanceUuid): void
{
    $carriers = (int) repo_scalar(
        $db,
        'SELECT COUNT(*) FROM deploy_vms WHERE LOWER(TRIM(vm_instance_uuid)) = LOWER(?) FOR SHARE',
        's',
        [trim($instanceUuid)]
    );
    if ($carriers !== 1) {
        throw new RuntimeException(
            'Instance UUID ' . $instanceUuid . ' would be bound to ' . $carriers . ' portal VMs; the release was rolled back.'
        );
    }
}
