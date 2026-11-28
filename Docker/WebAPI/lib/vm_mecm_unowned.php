<?php

declare(strict_types=1);

require_once __DIR__ . '/mecm_plan.php';
require_once __DIR__ . '/portal_work_context.php';
require_once __DIR__ . '/repo/log.php';
require_once __DIR__ . '/repo/mecm_provenance.php';
require_once __DIR__ . '/repo/mecm_unowned_rules.php';
require_once __DIR__ . '/repo/vms.php';

/**
 * MECM membership rules without provenance in the VM editor (TS1-K8, ADR-0034
 * Amendment 11): the section that lists them and the adoption a person starts
 * there. The table, its writer and reader belong to lib/repo/mecm_unowned_rules.php;
 * this module only renders and orchestrates.
 *
 * Adoption makes the rule VirtuSphere's own. A rule that is still desired then
 * stays as it is; one that is no longer desired is what the plan removes, so the
 * VM is queued at once (user decision K8-2), under the same locks and in the
 * same transaction as the provenance row and its audit row. The confirmation
 * names the collection; the server decides everything again.
 */

/** Audit action of an adoption (vm.mecm_state_changed, label in lang/<locale>/audit_log.php). */
const VIRTUSPHERE_VM_MECM_ACTION_RULE_ADOPTED = 'adopted_mecm_rule';

/**
 * The one action the adoption page accepts. The form writes it literally, so the
 * portal action inventory (confirm contract, E2E coverage) sees the action.
 */
const VIRTUSPHERE_VM_MECM_ADOPT_ACTION = 'adopt_mecm_rule';

/** The POST field that names the adopted rule. */
const VIRTUSPHERE_VM_MECM_ADOPT_FIELD = 'collection_id';

/**
 * Adopts one observed rule and queues the VM when the plan is no longer empty.
 *
 * @return array{collection_name:string,removed:bool,queued:bool}
 */
function vm_mecm_unowned_adopt(mysqli $db, int $missionId, int $vmId, string $collectionId, int $userId): array
{
    return repo_transaction($db, static function () use ($db, $missionId, $vmId, $collectionId, $userId): array {
        $rule = repo_mecm_unowned_rule_adopt($db, $missionId, $vmId, $collectionId, 'user:' . $userId);

        $state = mecm_transfer_state($db, $missionId, $vmId);
        $removed = false;
        foreach ($state['plan']['remove'] as $planned) {
            if ((string) ($planned['collection_id'] ?? '') === $rule['collection_id']) {
                $removed = true;
            }
        }
        $pending = $state['plan']['add'] !== [] || $state['plan']['remove'] !== [];
        $vm = repo_get_vm_bundle($db, $vmId) ?? [];
        // A VM that is not registered yet is on the device list anyway; its next
        // sync reads the new provenance with owned_collections.
        $queued = $pending && (string) ($vm['mecm_sync_state'] ?? '') === VIRTUSPHERE_MECM_SYNC_REGISTERED;
        if ($queued) {
            repo_mark_vm_for_mecm_resync($db, $missionId, $vmId, $userId);
        }
        audit_event_required($db, VIRTUSPHERE_AUDIT_EVENT_VM_MECM_CHANGED, 'vm', $vmId, VIRTUSPHERE_AUDIT_RESULT_SUCCESS, [
            'action' => VIRTUSPHERE_VM_MECM_ACTION_RULE_ADOPTED,
            'mission_id' => $missionId,
        ], $userId);

        return ['collection_name' => $rule['collection_name'], 'removed' => $removed, 'queued' => $queued];
    });
}

/** @param array{collection_name:string,removed:bool,queued:bool} $result */
function vm_mecm_unowned_adopt_message(array $result): string
{
    return __t($result['removed'] ? 'vm_mecm_rules.flash_adopted_remove' : 'vm_mecm_rules.flash_adopted', ['name' => $result['collection_name']]);
}

function vm_mecm_unowned_refusal_message(string $reasonCode): string
{
    return match ($reasonCode) {
        VIRTUSPHERE_MECM_ADOPT_REFUSED_ALREADY_OWNED => __t('vm_mecm_rules.err_already_owned'),
        VIRTUSPHERE_MECM_ADOPT_REFUSED_VM_MISSING => __t('portal.vm_not_found'),
        default => __t('vm_mecm_rules.err_not_observed'),
    };
}

/**
 * The query of the address the adoption form posts to; it carries the editor's
 * work context. The page name stays literal in the form's action, so the portal
 * action inventory (tests/Support/PortalActionInventory.php) attributes the form
 * to vm_mecm_rule_adopt.php and the confirm contracts apply to it.
 */
function vm_mecm_unowned_action_query(int $missionId, int $vmId, array $workContext): string
{
    $url = portal_work_context_append_url('vm_mecm_rule_adopt.php?mission_id=' . $missionId . '&vm_id=' . $vmId, $workContext);

    return substr($url, strlen('vm_mecm_rule_adopt.php?'));
}

/**
 * The editor section. Empty for a new VM, a template and a VM without such
 * rules (only text that answers an operator's question, portal restraint). The
 * buttons need vms.write, the permission the POST handler checks.
 */
function vm_mecm_unowned_panel_html(mysqli $db, int $missionId, int $vmId, bool $isTemplate, bool $canWrite, array $workContext): string
{
    if ($vmId <= 0 || $isTemplate) {
        return '';
    }
    $rules = repo_mecm_unowned_for_vm($db, $vmId);
    if ($rules === []) {
        return '';
    }
    $desired = [];
    foreach (mecm_transfer_state($db, $missionId, $vmId)['desired'] as $target) {
        $desired[$target['type'] . "\0" . $target['name']] = true;
    }

    return vm_mecm_unowned_panel_markup($rules, $desired, $canWrite, vm_mecm_unowned_action_query($missionId, $vmId, $workContext), csrf_field());
}

/**
 * Pure markup of the section, so the render test needs no database.
 *
 * @param list<array{collection_id:string,collection_name:string,collection_type:string,observed_at:string}> $rules
 * @param array<string,true> $desired keys "<type>\0<name>" of the VM's desired targets
 */
function vm_mecm_unowned_panel_markup(array $rules, array $desired, bool $canWrite, string $actionQuery, string $csrfField): string
{
    ob_start();
    ?>
    <section class="panel" id="mecm-unowned">
        <h3><?php echo h(__t('vm_mecm_rules.heading')); ?></h3>
        <p class="muted"><?php echo h(__t('vm_mecm_rules.hint')); ?></p>
        <div class="table-wrap" tabindex="0">
            <table>
                <thead><tr>
                    <th><?php echo h(__t('vm_mecm_rules.th_collection')); ?></th>
                    <th><?php echo h(__t('vm_mecm_rules.th_type')); ?></th>
                    <th><?php echo h(__t('vm_mecm_rules.th_seen')); ?></th>
                    <th><?php echo h(__t('vm_mecm_rules.th_wanted')); ?></th>
                    <?php if ($canWrite) { ?><th><?php echo h(__t('vm_mecm_rules.th_action')); ?></th><?php } ?>
                </tr></thead>
                <tbody>
                <?php foreach ($rules as $rule) {
                    $name = $rule['collection_name'];
                    $wanted = isset($desired[$rule['collection_type'] . "\0" . $name]);
                    ?>
                    <tr>
                        <td><?php echo h($name); ?></td>
                        <td><?php echo h(__t('vm_mecm_rules.type_' . $rule['collection_type'])); ?></td>
                        <td><?php echo h(portal_format_timestamp($rule['observed_at'])); ?></td>
                        <td><?php echo h(__t($wanted ? 'vm_mecm_rules.wanted_yes' : 'vm_mecm_rules.wanted_no')); ?></td>
                        <?php if ($canWrite) { ?>
                            <td>
                                <form class="inline-form" method="post" action="vm_mecm_rule_adopt.php?<?php echo h($actionQuery); ?>">
                                    <?php echo $csrfField; ?>
                                    <input type="hidden" name="action" value="adopt_mecm_rule">
                                    <input type="hidden" name="<?php echo h(VIRTUSPHERE_VM_MECM_ADOPT_FIELD); ?>" value="<?php echo h($rule['collection_id']); ?>">
                                    <?php if ($wanted) { ?>
                                        <button class="button button-secondary" type="submit" data-confirm="<?php echo h(__t('vm_mecm_rules.confirm_adopt', ['name' => $name])); ?>"><?php echo h(__t('vm_mecm_rules.adopt')); ?></button>
                                    <?php } else { ?>
                                        <button class="button button-danger" type="submit" data-confirm="<?php echo h(__t('vm_mecm_rules.confirm_adopt_remove', ['name' => $name])); ?>"><?php echo h(__t('vm_mecm_rules.adopt_remove')); ?></button>
                                    <?php } ?>
                                </form>
                            </td>
                        <?php } ?>
                    </tr>
                <?php } ?>
                </tbody>
            </table>
        </div>
    </section>
    <?php

    return (string) ob_get_clean();
}
