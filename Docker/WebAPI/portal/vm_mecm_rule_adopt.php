<?php

declare(strict_types=1);

// TS1-K8 (ADR-0034 Amendment 11): POST-only adoption of one MECM membership
// rule without provenance, started from the VM editor's section
// (lib/vm_mecm_unowned.php). The confirmation there is UX only; this handler
// checks CSRF, permission, template and the observation again and decides
// alone. It renders nothing and always returns to the editor.

require_once __DIR__ . '/../lib/bootstrap.php';
require_once __DIR__ . '/../lib/layout.php';
require_once __DIR__ . '/../lib/repo/missions.php';
require_once __DIR__ . '/../lib/vm_urls.php';
require_once __DIR__ . '/../lib/vm_mecm_unowned.php';

/** @var mysqli $connection Provided by bootstrap.php. */

$user = portal_require_user($connection);
$workContext = portal_work_context($_GET);
$missionId = request_int($_GET, 'mission_id');
$vmId = request_int($_GET, 'vm_id');

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    redirect_to($missionId > 0 && $vmId > 0
        ? vm_edit_url($missionId, $vmId, null, $workContext)
        : portal_work_context_mission_list_url($workContext));
}

portal_guard_post($connection, $user);
if (!can('vms.write', $user)) {
    portal_forbid($connection, $user, 'vms.write');
}

$mission = repo_get_mission($connection, $missionId);
if ($mission === null || $vmId <= 0) {
    flash_set('error', __t('portal.vm_not_found'));
    redirect_to(portal_work_context_mission_list_url($workContext));
}
$editorUrl = vm_edit_url($missionId, $vmId, null, $workContext);
if (request_string($_POST, 'action') !== VIRTUSPHERE_VM_MECM_ADOPT_ACTION) {
    redirect_to($editorUrl);
}
if (mission_name_is_template((string) $mission['mission_name'])) {
    flash_set('error', __t('vm_mecm_rules.err_template'));
    redirect_to($editorUrl);
}

try {
    $result = vm_mecm_unowned_adopt($connection, $missionId, $vmId, request_string($_POST, VIRTUSPHERE_VM_MECM_ADOPT_FIELD), (int) $user['id']);
    flash_set('success', vm_mecm_unowned_adopt_message($result));
} catch (MecmUnownedRuleAdoptRefused $refused) {
    flash_set('error', vm_mecm_unowned_refusal_message($refused->reasonCode()));
} catch (Throwable $exception) {
    flash_set('error', portal_error_message($exception));
}
redirect_to($editorUrl);
