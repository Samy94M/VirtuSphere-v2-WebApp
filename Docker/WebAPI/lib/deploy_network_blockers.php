<?php

declare(strict_types=1);

require_once __DIR__ . '/deploy_form_state.php';
require_once __DIR__ . '/deploy_host_move.php';
require_once __DIR__ . '/deploy_page.php';
require_once __DIR__ . '/deploy_urls.php';
require_once __DIR__ . '/vm_network_display.php';
require_once __DIR__ . '/vm_urls.php';
require_once __DIR__ . '/repo/missions.php';
require_once __DIR__ . '/repo/vms.php';
require_once __DIR__ . '/repo/vm_network.php';
require_once __DIR__ . '/repo/deploy_job_scope.php';
require_once __DIR__ . '/repo/vm_identity.php';
require_once __DIR__ . '/repo/vm_mecm_name_hits.php';
require_once __DIR__ . '/help_page.php';
require_once __DIR__ . '/vm_mecm_name_hit.php';

/** @return list<array<string,mixed>> */
function deploy_queue_warnings(mysqli $db, array $input): array
{
    $state = deploy_queue_normalize_input($input);
    if ($state['mission_id'] <= 0) {
        return [];
    }
    $mission = repo_get_mission($db, $state['mission_id']);
    if ($mission === null || mission_name_is_template((string) ($mission['mission_name'] ?? ''))) {
        return [];
    }
    $missionVms = getVMs($db, $state['mission_id']);
    $missionVmIds = array_map(static fn (array $vm): int => (int) $vm['id'], $missionVms);
    $scopeIds = $state['vm_ids'] === [] ? [] : array_values(array_intersect($state['vm_ids'], $missionVmIds));
    // An explicitly emptied form selection is a blocker, never "whole mission".
    if (($state['vm_ids'] !== [] && $scopeIds === []) || ($state['vm_selection_explicit'] && $state['vm_ids'] === [])) {
        return [];
    }
    $scope = repo_deploy_mode_vm_selection($db, $state['mission_id'], $state['vm_ids'], $state['mode']);
    $eligibleIds = array_map(static fn (array $vm): int => $vm['id'], $scope['eligible_vms']);
    $warnings = $scope['skipped_vms'] === [] ? [] : [[
        'kind' => 'vm_uncreated_skipped',
        'code' => 'uncreated_vm_skipped',
        'message' => __t(count($scope['skipped_vms']) === 1 ? 'deploy.uncreated_vm_skipped_one' : 'deploy.uncreated_vm_skipped_many', [
            'count' => count($scope['skipped_vms']),
        ]),
        'action' => [
            'type' => 'link',
            'url' => deploy_mission_url($state['mission_id']) . '&mode=create#deploy-queue-form',
            'label' => __t('status.mode_create'),
            'permission' => 'deploy.run',
        ],
    ]];
    if ($eligibleIds === []) {
        return $warnings;
    }
    $hostMoves = repo_vm_create_host_moves($db, $state['mission_id'], $state['credential_esxi_id'], $eligibleIds, $state['mode']);
    if ($hostMoves !== []) {
        $warnings[] = ['kind' => 'vm_host_move', 'code' => 'vm_host_move', 'message' => deploy_host_move_message($hostMoves)];
    }
    $nameWarning = deploy_mecm_name_hit_warning($db, $missionVms, $eligibleIds);
    if ($nameWarning !== null) {
        $warnings[] = $nameWarning;
    }
    $preflight = repo_vm_network_preflight($db, $state['mission_id'], $eligibleIds, (string) ($mission['wds_vlan'] ?? ''));
    return [...$warnings, ...array_map(
        static fn (array $finding): array => deploy_network_finding_item($finding, false),
        repo_vm_network_preflight_warnings($preflight, $state['mode'])
    )];
}

/**
 * K17: the bound VMs this queue request would build anew on another host. The
 * POST asks for a confirmation while this is non-empty, so the warning stands
 * before the job exists even without JavaScript.
 *
 * @return list<array<string,mixed>>
 */
function deploy_queue_host_moves(mysqli $db, array $input): array
{
    $state = deploy_queue_normalize_input($input);
    if ($state['mission_id'] <= 0 || $state['credential_esxi_id'] <= 0) {
        return [];
    }
    $scope = repo_deploy_mode_vm_selection($db, $state['mission_id'], $state['vm_ids'], $state['mode']);

    return repo_vm_create_host_moves(
        $db,
        $state['mission_id'],
        $state['credential_esxi_id'],
        array_map(static fn (array $vm): int => $vm['id'], $scope['eligible_vms']),
        $state['mode']
    );
}

/** @return array<string,mixed> */
function deploy_network_finding_item(array $finding, bool $blocking): array
{
    $vmId = (int) ($finding['vm_id'] ?? 0);
    $missionId = (int) ($finding['mission_id'] ?? 0);
    $code = (string) ($finding['code'] ?? '');
    $action = $code === VIRTUSPHERE_WDS_MISSION_MISSING
        ? ['type' => 'link', 'url' => mission_details_url($missionId), 'label' => __t('deploy.open_mission_details'), 'permission' => 'missions.write']
        : ['type' => 'link', 'url' => vm_edit_url($missionId, $vmId, 'interfaces'), 'label' => __t('deploy.network_open'), 'permission' => 'vms.write'];
    return [
        'kind' => VIRTUSPHERE_DEPLOY_BLOCKER_VM_NETWORK_MAPPING,
        'code' => $code,
        'message' => vm_network_finding_message($finding),
        'action' => $action,
        'finding' => $finding,
        'blocking' => $blocking,
    ];
}

/**
 * AW4: the VMs of this queue request whose Windows hostname a MECM device
 * already carries, as one warning before the job exists. Never a blocker: the
 * administrator may delete the device meanwhile, and the check after the
 * deployment stays. The same decision as the finding at the VM
 * (virtusphere_vm_mecm_name_hit_params()), so the own previous device after a
 * reset is not named twice.
 *
 * @param list<array<string,mixed>> $missionVms
 * @param list<int> $eligibleIds
 * @return array<string,mixed>|null
 */
function deploy_mecm_name_hit_warning(mysqli $db, array $missionVms, array $eligibleIds): ?array
{
    $hits = repo_vm_mecm_name_hits_current($db, $eligibleIds);
    if ($hits === []) {
        return null;
    }
    $now = time();
    $named = [];
    foreach ($missionVms as $vm) {
        $vmId = (int) ($vm['id'] ?? 0);
        if (!isset($hits[$vmId]) || !in_array($vmId, $eligibleIds, true)) {
            continue;
        }
        $params = virtusphere_vm_mecm_name_hit_params($hits[$vmId], isset($vm['mecm_previous_id']) ? (string) $vm['mecm_previous_id'] : null, $now);
        if ($params !== []) {
            $named[] = ['vm' => $vm, 'params' => $params];
        }
    }
    if ($named === []) {
        return null;
    }

    if (count($named) === 1) {
        $message = __t('deploy.mecm_name_taken_one', [
            'name' => (string) ($named[0]['vm']['vm_name'] ?? ''),
            'hostname' => (string) ($named[0]['vm']['mecm_rollout_hostname'] ?? $named[0]['vm']['vm_hostname'] ?? ''),
            'ids' => (string) $named[0]['params']['ids'],
        ]);
    } else {
        $names = array_map(static fn (array $entry): string => (string) ($entry['vm']['vm_name'] ?? ''), array_slice($named, 0, VIRTUSPHERE_MECM_NAME_CHECK_MAX_DEVICES));
        $message = __t(count($named) > VIRTUSPHERE_MECM_NAME_CHECK_MAX_DEVICES ? 'deploy.mecm_name_taken_many_more' : 'deploy.mecm_name_taken_many', [
            'count' => count($named),
            'names' => implode(', ', $names),
        ]);
    }

    return [
        'kind' => 'vm_mecm_name_taken',
        'code' => 'mecm_name_taken',
        'message' => $message,
        // A warning renders its action link only (deploy_render_blockers() and
        // the live list); the help needs no permission of its own.
        'action' => [
            'type' => 'link',
            'url' => help_url('missions', 'help-mecm-name-check'),
            'label' => __t('deploy.mecm_name_taken_help'),
            'permission' => '',
        ],
    ];
}
