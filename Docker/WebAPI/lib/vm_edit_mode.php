<?php

declare(strict_types=1);

/**
 * The mode of the VM editor, named once (N1e).
 *
 * "Does the VM exist yet, and is it a real machine?" used to be decided anew at
 * every panel ($vmId > 0, $vmId > 0 && !$isTemplate), so each new panel had to
 * remember the question itself; the chronicle forgot it once (VE1). The page
 * now derives the mode once from the request (vm_edit_mode()) and every part of
 * the editor asks vm_edit_shows() whether it belongs to that mode. The parts and
 * the modes they appear in are one list, so a new part cannot be added without
 * naming its modes, and a unit test renders the list per mode.
 *
 * The mode says nothing about permissions: a part that also needs vms.write
 * (the MECM reset) still checks it at its own call.
 *
 * Loaded through the lib/vm_edit_form.php facade.
 */

/** A VM that is being added: nothing stored yet, no id, no history. */
const VIRTUSPHERE_VM_EDIT_MODE_NEW = 'new';
/** A stored VM of a real mission: a machine with status, MECM identity and history. */
const VIRTUSPHERE_VM_EDIT_MODE_EXISTING = 'existing';
/** A stored VM of a template: a record with a history, but never deployed itself. */
const VIRTUSPHERE_VM_EDIT_MODE_TEMPLATE_VM = 'template_vm';

const VIRTUSPHERE_VM_EDIT_MODES = [
    VIRTUSPHERE_VM_EDIT_MODE_NEW,
    VIRTUSPHERE_VM_EDIT_MODE_EXISTING,
    VIRTUSPHERE_VM_EDIT_MODE_TEMPLATE_VM,
];

/**
 * Every editor part whose presence depends on the mode, with the modes it shows
 * in. Parts that render in every mode (the form itself, the fields, the save
 * buttons) are not listed.
 */
const VIRTUSPHERE_VM_EDIT_PARTS = [
    // Read model of the stored machine: status panel, step bar, progress check
    // (vm_edit_status_view(), the live regions) and the client events behind them.
    'status' => [VIRTUSPHERE_VM_EDIT_MODE_EXISTING],
    // Package reports of this VM (vm_edit_render_package_reports()).
    'package_reports' => [VIRTUSPHERE_VM_EDIT_MODE_EXISTING],
    // The MECM ResourceID as a read-only field above the names.
    'mecm_id' => [VIRTUSPHERE_VM_EDIT_MODE_EXISTING],
    // Single-VM MECM reset at the Windows hostname (ADR-0043, VB3); also needs vms.write.
    'mecm_reset' => [VIRTUSPHERE_VM_EDIT_MODE_EXISTING],
    // Current versus next rollout name while the two diverge (Etappe 14D).
    'rollout_divergence' => [VIRTUSPHERE_VM_EDIT_MODE_EXISTING],
    // The previous MECM device a reset left for a person to delete.
    'previous_device' => [VIRTUSPHERE_VM_EDIT_MODE_EXISTING],
    // Timeline excerpt and the link to the whole chronicle (VE1: needs a saved id).
    'history' => [VIRTUSPHERE_VM_EDIT_MODE_EXISTING, VIRTUSPHERE_VM_EDIT_MODE_TEMPLATE_VM],
];

/** The editor mode of a request: the VM id it names and whether its mission is a template. */
function vm_edit_mode(int $vmId, bool $isTemplate): string
{
    if ($vmId <= 0) {
        return VIRTUSPHERE_VM_EDIT_MODE_NEW;
    }

    return $isTemplate ? VIRTUSPHERE_VM_EDIT_MODE_TEMPLATE_VM : VIRTUSPHERE_VM_EDIT_MODE_EXISTING;
}

/** Whether the mode edits a stored VM (it has an id, an edit version and status events). */
function vm_edit_mode_has_record(string $mode): bool
{
    return vm_edit_mode_known($mode) !== VIRTUSPHERE_VM_EDIT_MODE_NEW;
}

/** Whether a mode-dependent editor part belongs to the mode. An unknown part or mode is a programming error. */
function vm_edit_shows(string $mode, string $part): bool
{
    if (!array_key_exists($part, VIRTUSPHERE_VM_EDIT_PARTS)) {
        throw new InvalidArgumentException('Unknown VM editor part: ' . $part);
    }

    return in_array(vm_edit_mode_known($mode), VIRTUSPHERE_VM_EDIT_PARTS[$part], true);
}

function vm_edit_mode_known(string $mode): string
{
    if (!in_array($mode, VIRTUSPHERE_VM_EDIT_MODES, true)) {
        throw new InvalidArgumentException('Unknown VM editor mode: ' . $mode);
    }

    return $mode;
}
