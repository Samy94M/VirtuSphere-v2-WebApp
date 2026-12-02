<?php

declare(strict_types=1);

// h() and __t() come with the portal bootstrap; this file is loaded by lib/forms.php.
require_once __DIR__ . '/lang.php';

/**
 * Which fields the SERVER refuses when they are empty, per form (R5/G32).
 *
 * The mark in the portal (asterisk, `aria-required`) follows this list and not
 * an HTML `required` that happens to stand on a control: the browser attribute
 * is a convenience of single forms, the refusal is the rule.
 * tests/Unit/FormRequiredFieldsTest.php and
 * tests/Integration/FormRequiredUserFieldsTest.php send every form empty
 * through its real validation and compare the fields that come back with this
 * list, so a rule that changes on the server fails there until the mark follows.
 *
 * Not listed: a field that is required only depending on another one (the
 * address and mask of a static network adapter, the certificate of a verified
 * ESXi credential). Its mark would be wrong half of the time; the server names
 * it when it applies.
 */
const VIRTUSPHERE_FORM_REQUIRED_FIELDS = [
    'vm_edit' => ['vm_name', 'vm_os', 'vm_ram', 'vm_cpu', 'interface_vlan', 'disk_size'],
    'mission_create' => ['mission_name'],
    'mission_update' => ['mission_name', 'hypervisor_datastorage', 'domain'],
    'mission_update_template' => ['mission_name'],
    'mission_clone' => ['target_mission_name'],
    'mission_save_template' => ['target_template_name'],
    'credential_create' => ['type', 'name', 'host', 'username', 'secret'],
    'credential_update' => ['type', 'name', 'host', 'username'],
    'user_create' => ['name', 'password'],
    'user_reset_password' => ['password'],
    'allowlist' => ['ip_address', 'role'],
    'account_password' => ['current_password', 'new_password', 'confirm_password'],
    // The password and the CA of a saved configuration are kept when empty, and
    // the controller is rendered only while the directory is active.
    'directory_config_create' => ['bind_upn', 'bind_password', 'ca_certificate_pem'],
    'directory_config_update' => ['bind_upn', 'controller_id'],
    'directory_controller' => ['host', 'port'],
    'directory_search' => ['directory_search'],
    'settings_retire' => ['retire_threshold'],
    // The Ansible access is rendered only while more than one is available.
    'settings_esxi' => ['esxi_inventory_interval_hours', 'esxi_inventory_ansible_credential_id'],
    'settings_ansible_test' => ['ansible_test_interval_hours'],
    'settings_api' => ['api_base_url'],
    'mission_import_upload' => ['import_file'],
    'mission_import_confirm' => ['mission_name'],
    'deploy_queue' => ['mission_id', 'credential_esxi_id', 'credential_ansible_id', 'mode'],
    'vlan_reassign' => ['vlan_from', 'vlan_to'],
    'host_identity' => ['host_fingerprint'],
    'create_release' => ['reason', 'recent_tasks_checked'],
    // AU5: the release as existing shows its binding statement only in case
    // `new`, and the server requires it exactly when the lock decides `new`.
    'create_release_existing' => ['reason', 'recent_tasks_checked'],
    'create_release_existing_new' => ['reason', 'recent_tasks_checked', 'own_vm_checked'],
    'recovery_document' => ['resolution_code', 'reason'],
];

/**
 * ` aria-required="true"` for a control the server requires, '' otherwise. The
 * stylesheet draws the asterisk from this attribute.
 *
 * @param string $form key of VIRTUSPHERE_FORM_REQUIRED_FIELDS; several pages
 *        share the sticky-form key `create`, so the forms are named here by
 *        what they create
 * @throws InvalidArgumentException for a form the list does not name
 */
function form_required_attr(string $form, string $field): string
{
    if (!isset(VIRTUSPHERE_FORM_REQUIRED_FIELDS[$form])) {
        throw new InvalidArgumentException('Unknown form: ' . $form);
    }

    return in_array($field, VIRTUSPHERE_FORM_REQUIRED_FIELDS[$form], true) ? ' aria-required="true"' : '';
}

/**
 * The legend of the required-field asterisk, once per form that marks a field.
 * It is for the eye: a screen reader hears "required" at the control.
 */
function form_required_legend(): string
{
    return '<p class="required-legend" aria-hidden="true">' . h(__t('common.required_legend')) . '</p>';
}
