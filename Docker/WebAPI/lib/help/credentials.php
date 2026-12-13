<?php

declare(strict_types=1);
require_once __DIR__ . '/../settings_page.php';
require_once __DIR__ . '/../system_status_urls.php';

/** @var array<string, mixed> $user Provided by portal/help.php. */

// HT1: the settings page needs system.config; without it the sentence stands alone.
$settingsLink = static fn (string $tab): string => can('system.config', $user)
    ? ' <a href="' . h(settings_url($tab)) . '">' . h(__t('help_credentials.link_settings')) . '</a>'
    : '';
?>
    <div class="stack" id="panel-credentials" role="tabpanel" aria-labelledby="tab-credentials" tabindex="0" data-tab-panel>
        <section class="panel" id="help-credentials-kinds">
            <h2><?php echo h(__t('help_credentials.credentials_heading')); ?></h2>
            <p><?php echo h(__t('help_credentials.credentials_p1')); ?></p>
            <ul>
                <li><?php echo h(__t('help_credentials.credentials_ansible')); ?></li>
                <li><?php echo h(__t('help_credentials.credentials_esxi')); ?></li>
                <li><?php echo h(__t('help_credentials.credentials_mecm')); ?><?php echo $settingsLink(VIRTUSPHERE_SETTINGS_TAB_MACHINE_API); ?></li>
            </ul>
            <?php echo help_subheading('help_credentials.credentials_ports_heading'); ?>
            <p><?php echo h(__t('help_credentials.credentials_ports_esxi')); ?></p>
            <p><?php echo h(__t('help_credentials.credentials_ports_ansible')); ?></p>
            <p><?php echo h(__t('help_credentials.credentials_usage')); ?></p>
        </section>
        <?php // PR-R6: the Ansible host key stood as the first subsection under the
              // ESXi certificate check; it is a section of its own, its anchor
              // stays on its heading. ?>
        <section class="panel">
            <h2 id="help-host-identity" tabindex="-1"><?php echo h(__t('help_credentials.ansible_host_identity_heading')); ?></h2>
            <p><?php echo h(__t('help_credentials.ansible_host_identity')); ?></p>
            <ol>
                <?php for ($hostIdentityStep = 1, $hostIdentitySteps = Lang::countNumbered('help_credentials.ansible_host_identity_step'); $hostIdentityStep <= $hostIdentitySteps; $hostIdentityStep++): ?>
                    <li><?php echo h(__t('help_credentials.ansible_host_identity_step' . $hostIdentityStep)); ?></li>
                <?php endfor; ?>
            </ol>
            <?php // HT1: how to fill the field comes right after the steps, the
                  // upgrade and interception paragraphs follow. ?>
            <p><?php echo h(__t('help_credentials.ansible_host_identity_tool')); ?></p>
            <p><?php echo h(__t('help_credentials.ansible_host_identity_fingerprint_only')); ?></p>
            <p><?php echo h(__t('help_credentials.ansible_host_identity_change')); ?></p>
            <p><?php echo h(__t('help_credentials.ansible_host_identity_b')); ?></p>
            <p><?php echo h(__t('help_credentials.ansible_host_identity_c')); ?></p>
        </section>
        <section class="panel" id="help-credentials-trust">
            <h2><?php echo h(__t('help_credentials.credentials_trust_heading')); ?></h2>
            <?php echo help_subheading('help_credentials.credentials_trust_why_heading'); ?>
            <p><?php echo h(__t('help_credentials.credentials_trust_why')); ?></p>
            <?php echo help_subheading('help_credentials.credentials_trust_what_heading'); ?>
            <p><?php echo h(__t('help_credentials.credentials_trust_what')); ?></p>
            <?php echo help_subheading('help_credentials.credentials_trust_how_heading'); ?>
            <p><?php echo h(__t('help_credentials.credentials_trust_how')); ?></p>
            <ol>
                <?php for ($trustStep = 1, $trustSteps = Lang::countNumbered('help_credentials.credentials_trust_step'); $trustStep <= $trustSteps; $trustStep++): ?>
                    <li><?php echo h(__t('help_credentials.credentials_trust_step' . $trustStep)); ?></li>
                <?php endfor; ?>
            </ol>
            <p><?php echo h(__t('help_credentials.credentials_trust_off')); ?></p>
        </section>
        <section class="panel" id="help-credentials-tests">
            <h2><?php echo h(__t('help_credentials.credentials_tests_heading')); ?></h2>
            <p><?php echo h(__t('help_credentials.credentials_tests_p1', ['days' => VIRTUSPHERE_ANSIBLE_PREFLIGHT_STALE_AFTER_DAYS])); ?></p>
            <p><?php echo h(__t('help_credentials.credentials_tests_p1_b', ['days' => VIRTUSPHERE_ANSIBLE_PREFLIGHT_STALE_AFTER_DAYS])); ?></p>
            <p><?php echo h(__t('help_credentials.credentials_tests_checks')); ?></p>
            <p><?php echo h(__t('ansible_test.help')); ?><?php echo $settingsLink(VIRTUSPHERE_SETTINGS_TAB_CATALOG); ?></p>
            <p><?php echo h(__t('help_credentials.credentials_tests_p2')); ?></p>
            <p><?php echo h(__t('help_credentials.credentials_tests_p3')); ?><?php echo $settingsLink(VIRTUSPHERE_SETTINGS_TAB_CATALOG); ?></p>
            <?php echo help_subheading('help_credentials.credentials_cadence_heading'); ?>
            <p><?php echo h(__t('help_credentials.credentials_cadence_p1')); ?></p>
            <ul>
                <li><?php echo h(__t('help_credentials.credentials_cadence_off')); ?><?php echo $settingsLink(VIRTUSPHERE_SETTINGS_TAB_CATALOG); ?></li>
                <li><?php echo h(__t('help_credentials.credentials_cadence_no_ansible')); ?><?php echo $settingsLink(VIRTUSPHERE_SETTINGS_TAB_CATALOG); ?></li>
                <li><?php echo h(__t('help_credentials.credentials_cadence_no_worker')); ?> <a href="<?php echo h(system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_DEPLOY_SERVICE)); ?>"><?php echo h(__t('help_credentials.link_system_status')); ?></a></li>
                <li><?php echo h(__t('help_credentials.credentials_cadence_paused')); ?></li>
            </ul>
        </section>
    </div>
