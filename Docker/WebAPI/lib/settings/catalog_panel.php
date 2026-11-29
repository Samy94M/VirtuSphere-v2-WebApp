<?php

declare(strict_types=1);

/** @var array<string,mixed> $user Authenticated settings-page user. */

/** @var string $retireThreshold */
/** @var string $esxiIntervalHours */
/** @var array{state:string,credential_id:?int,configured_id:int,credentials:array<int,array<string,mixed>>} $esxiAnsibleResolution */
/** @var string $esxiSelectedAnsible */
/** @var int $ansibleTestIntervalHours */

?>
    <div class="stack" id="panel-catalog" role="tabpanel" aria-labelledby="tab-catalog" tabindex="0" data-tab-panel hidden>
        <section class="panel">
            <h2><?php echo h(__t('settings.retire_threshold_title')); ?></h2>
            <p class="muted" id="<?php echo h(form_hint_id('retire', 'retire_threshold')); ?>"><?php echo h(__t('settings.retire_threshold_hint', [
                'default' => VIRTUSPHERE_PACKAGE_RETIRE_THRESHOLD_DEFAULT,
                'min' => VIRTUSPHERE_PACKAGE_RETIRE_THRESHOLD_MIN,
                'max' => VIRTUSPHERE_PACKAGE_RETIRE_THRESHOLD_MAX,
                // P2b-5: below this many active entries the brake does not apply
                // (packages_retire_guard(), per catalog table).
                'min_active' => VIRTUSPHERE_PACKAGE_RETIRE_MIN_ACTIVE,
            ])); ?> <a href="<?php echo h(help_url('settings', 'help-settings-retire')); ?>"><?php echo h(__t('common.help')); ?></a></p>
            <?php echo form_required_legend(); ?>
            <form class="form-grid" method="post" action="settings.php" autocomplete="off">
                <?php echo csrf_field(); ?>
                <input type="hidden" name="action" value="save_retire_threshold">
                <label><?php echo h(__t('settings.retire_threshold_label')); ?>
                    <input name="retire_threshold" type="number" min="<?php echo h((string) VIRTUSPHERE_PACKAGE_RETIRE_THRESHOLD_MIN); ?>" max="<?php echo h((string) VIRTUSPHERE_PACKAGE_RETIRE_THRESHOLD_MAX); ?>" value="<?php echo h(form_old('retire', 'retire_threshold', $retireThreshold)); ?>"<?php echo form_control_attrs('retire', 'retire_threshold', null, true) . form_required_attr('settings_retire', 'retire_threshold'); ?>>
                    <?php echo form_error_html('retire', 'retire_threshold'); ?>
                </label>
                <div class="actions"><button class="button" type="submit"><?php echo h(__t('common.save')); ?></button></div>
            </form>
        </section>

        <section class="panel">
            <h2><?php echo h(__t('settings.esxi_title')); ?></h2>
            <?php $esxiHintId = form_hint_id('esxi', 'inventory_group'); ?>
            <?php
            // One link to System status for the panel (PR-R4A, R2F hand-over): it
            // sits with the sentence that says the results are shown there. The
            // note about the Ansible access no longer repeats it.
            ?>
            <p class="muted" id="<?php echo h($esxiHintId); ?>"><?php echo h(__t('settings.esxi_hint')); ?><?php if (can('system.config', $user)) { ?> <a href="<?php echo h(system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_ESXI)); ?>"><?php echo h(__t('settings.esxi_status_link')); ?></a><?php } ?></p>
            <?php
            // The note is about the Ansible access the form below chooses, not
            // about its save button; under the button it read as the button's
            // consequence (G13, PR-R2F). Same for the test interval below.
            ?>
            <p class="muted"><?php echo h(__t('settings.esxi_ansible_note')); ?></p>
            <?php echo form_required_legend(); ?>
            <form class="form-grid" method="post" action="settings.php"<?php echo form_control_attrs('esxi', 'inventory_group', null, [$esxiHintId], ''); ?> role="group" autocomplete="off">
                <?php echo csrf_field(); ?>
                <input type="hidden" name="action" value="save_esxi_inventory">
                <label><?php echo h(__t('settings.esxi_interval_label')); ?>
                    <input name="esxi_inventory_interval_hours" type="number" min="<?php echo h((string) VIRTUSPHERE_ESXI_INVENTORY_INTERVAL_HOURS_MIN); ?>" max="<?php echo h((string) VIRTUSPHERE_ESXI_INVENTORY_INTERVAL_HOURS_MAX); ?>" value="<?php echo h(form_old('esxi', 'esxi_inventory_interval_hours', $esxiIntervalHours)); ?>"<?php echo form_control_attrs('esxi', 'esxi_inventory_interval_hours') . form_required_attr('settings_esxi', 'esxi_inventory_interval_hours'); ?>>
                    <?php echo form_error_html('esxi', 'esxi_inventory_interval_hours'); ?>
                </label>
                <?php if ($esxiAnsibleResolution['state'] === 'none') { ?>
                    <div class="alert alert-warning form-grid-full"><?php echo h(__t('settings.esxi_ansible_none')); ?> <a href="credentials.php"><?php echo h(__t('settings.esxi_ansible_manage')); ?></a></div>
                <?php } elseif ($esxiAnsibleResolution['state'] === 'automatic') { ?>
                    <div class="form-grid-full">
                        <strong><?php echo h(__t('settings.esxi_ansible_label')); ?></strong>
                        <p><?php echo portal_badge('info', __t('settings.esxi_ansible_automatic')); ?> <?php echo h((string) $esxiAnsibleResolution['credentials'][0]['name']); ?></p>
                    </div>
                <?php } else { ?>
                    <label><?php echo h(__t('settings.esxi_ansible_label')); ?>
                        <select name="esxi_inventory_ansible_credential_id"<?php echo form_control_attrs('esxi', 'esxi_inventory_ansible_credential_id') . form_required_attr('settings_esxi', 'esxi_inventory_ansible_credential_id'); ?> required>
                            <option value=""><?php echo h(__t('settings.esxi_ansible_choose')); ?></option>
                            <?php foreach ($esxiAnsibleResolution['credentials'] as $ansibleCredential) { ?>
                                <option value="<?php echo h((string) $ansibleCredential['id']); ?>"<?php echo (string) $ansibleCredential['id'] === $esxiSelectedAnsible ? ' selected' : ''; ?>><?php echo h((string) $ansibleCredential['name']); ?> — <?php echo h((string) $ansibleCredential['host']); ?></option>
                            <?php } ?>
                        </select>
                        <?php echo form_error_html('esxi', 'esxi_inventory_ansible_credential_id'); ?>
                    </label>
                <?php } ?>
                <div class="actions"><button class="button" type="submit"><?php echo h(__t('common.save')); ?></button></div>
            </form>
        </section>
        <section class="panel">
            <h2><?php echo h(__t('ansible_test.title')); ?></h2>
            <p class="muted" id="<?php echo h(form_hint_id('ansible_test', 'ansible_test_interval_hours')); ?>"><?php echo h(__t('ansible_test.hint', ['default' => VIRTUSPHERE_ANSIBLE_TEST_INTERVAL_HOURS_DEFAULT, 'max' => VIRTUSPHERE_ANSIBLE_TEST_INTERVAL_HOURS_MAX])); ?></p>
            <p class="hint"><?php echo h(__t('ansible_test.behaviour')); ?> <a href="<?php echo h(help_url('settings', 'help-settings-ansible-test')); ?>"><?php echo h(__t('common.help')); ?></a> &middot; <a href="<?php echo h(system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_ANSIBLE)); ?>"><?php echo h(__t('ansible_test.status_link')); ?></a></p>
            <?php echo form_required_legend(); ?>
            <form class="form-grid" method="post" action="settings.php" autocomplete="off">
                <?php echo csrf_field(); ?>
                <input type="hidden" name="action" value="save_ansible_test_interval">
                <label><?php echo h(__t('ansible_test.interval')); ?>
                    <input name="ansible_test_interval_hours" type="number" required step="1" min="<?php echo h((string) VIRTUSPHERE_ANSIBLE_TEST_INTERVAL_HOURS_MIN); ?>" max="<?php echo h((string) VIRTUSPHERE_ANSIBLE_TEST_INTERVAL_HOURS_MAX); ?>" value="<?php echo h(form_old('ansible_test', 'ansible_test_interval_hours', (string) $ansibleTestIntervalHours)); ?>"<?php echo form_control_attrs('ansible_test', 'ansible_test_interval_hours', null, true) . form_required_attr('settings_ansible_test', 'ansible_test_interval_hours'); ?>>
                    <?php echo form_error_html('ansible_test', 'ansible_test_interval_hours'); ?>
                </label>
                <div class="actions"><button class="button" type="submit"><?php echo h(__t('common.save')); ?></button></div>
            </form>
        </section>
    </div>
