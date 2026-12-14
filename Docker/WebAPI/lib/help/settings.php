<?php
// Help panel partial, included by portal/help.php only when the viewer has
// system.config. Not directly reachable (nginx denies /lib/).
// One panel per settings.php tab, headed by the same __t('settings.tab_*')
// label the tab itself renders, so the grouping cannot drift from the page
// it explains. Sections inside a group are h3, mirroring the card order.
declare(strict_types=1);
require_once __DIR__ . '/../ansible_test_config.php';
require_once __DIR__ . '/../backup_evidence.php';
require_once __DIR__ . '/../settings_page.php';
require_once __DIR__ . '/../help_links.php';

// HT2: a section or page name a sentence quotes links there. A page or tab the
// reader may not open stays plain text.
/** @var array<string,mixed> $user */
$credentialTestsLink = ['help.tab_credentials' => help_panel_visible('credentials', $user) ? help_url('credentials', 'help-credentials-tests') : null];
$systemStatusLink = ['layout.nav_system_status' => 'system_status.php'];
$logsLink = ['layout.nav_logs' => can('users.manage', $user) ? 'logs.php' : null];
$usersLink = ['layout.nav_users' => can('users.manage', $user) ? 'users.php' : null];
// Mirrors KEEP of scripts/backup.sh (a shell script); a test holds them equal.
$backupKeepDefault = 14;
?>
    <div class="stack" id="panel-settings" role="tabpanel" aria-labelledby="tab-settings" tabindex="0" data-tab-panel>
        <section class="panel" id="help-settings-intro">
            <h2><?php echo h(__t('help_settings.settings_heading')); ?></h2>
            <p><?php echo help_linked_text('help_settings.settings_p1', ['layout.nav_settings' => can('system.config', $user) ? 'settings.php' : null]); ?></p>
            <p><?php echo h(__t('help_settings.settings_p1_b')); ?></p>
        </section>

        <section class="panel" id="help-settings-deploy">
            <h2><?php echo h(__t('settings.tab_deploy')); ?></h2>
            <?php echo help_subheading('help_settings.settings_api_heading'); ?>
            <p><?php echo h(__t('help_settings.settings_api_p1')); ?></p>
            <p><?php echo h(__t('help_settings.settings_api_p2')); ?></p>
            <p><?php echo h(__t('help_settings.settings_api_p3')); ?></p>
            <?php echo help_subheading('help_settings.settings_runtime_heading'); ?>
            <p><?php echo h(__t('help_settings.settings_runtime_p1')); ?></p>
            <p><?php echo help_linked_text('help_settings.settings_deploy_test_stale', $credentialTestsLink); ?></p>
        </section>

        <section class="panel" id="help-settings-machine-api">
            <h2><?php echo h(__t('settings.tab_machine_api')); ?></h2>
            <?php // The one sentence that makes the whole tab readable: it is inbound only. ?>
            <p><?php echo help_linked_text('help_settings.settings_machine_api_directions', $systemStatusLink); ?></p>
            <h3 id="help-settings-allowlist" tabindex="-1"><?php echo h(__t('help_settings.settings_allowlist_heading')); ?></h3>
            <p><?php echo h(__t('help_settings.settings_allowlist_p1')); ?></p>
            <p><?php echo h(__t('help_settings.settings_allowlist_p2')); ?></p>
            <p><?php echo h(__t('help_settings.settings_allowlist_p3')); ?></p>
            <p><?php echo h(__t('help_settings.settings_allowlist_p3_b')); ?></p>
            <?php echo help_subheading('help_settings.settings_reporting_heading'); ?>
            <p><?php echo help_linked_text('help_settings.settings_reporting_p1', $systemStatusLink); ?></p>
            <p><?php echo h(__t('help_settings.settings_reporting_p2')); ?></p>
            <p><?php echo h(__t('help_settings.settings_reporting_p3')); ?></p>
            <h3 id="help-settings-token" tabindex="-1"><?php echo h(__t('help_settings.settings_token_heading')); ?></h3>
            <p><?php echo h(__t('help_settings.settings_token_p1')); ?></p>
            <p><?php echo h(__t('help_settings.settings_token_p2')); ?></p>
            <p><?php echo h(__t('help_settings.settings_token_p3')); ?></p>
        </section>

        <section class="panel" id="help-settings-catalog">
            <h2><?php echo h(__t('settings.tab_catalog')); ?></h2>
            <h3 id="help-settings-retire" tabindex="-1"><?php echo h(__t('help_settings.settings_retire_heading')); ?></h3>
            <p><?php echo h(__t('help_settings.settings_retire_p1')); ?></p>
            <p><?php echo h(__t('help_settings.settings_retire_p1_b', [
                'default' => VIRTUSPHERE_PACKAGE_RETIRE_THRESHOLD_DEFAULT,
                'min' => VIRTUSPHERE_PACKAGE_RETIRE_THRESHOLD_MIN,
                'max' => VIRTUSPHERE_PACKAGE_RETIRE_THRESHOLD_MAX,
            ])); ?></p>
            <p><?php echo help_linked_text('help_settings.settings_retire_p2', $logsLink); ?></p>
            <p><?php echo h(__t('help_settings.settings_retire_p3', ['min_active' => VIRTUSPHERE_PACKAGE_RETIRE_MIN_ACTIVE])); ?></p>
            <?php echo help_subheading('help_settings.settings_esxi_heading'); ?>
            <p><?php echo h(__t('help_settings.settings_esxi_p1', [
                'max' => VIRTUSPHERE_ESXI_INVENTORY_INTERVAL_HOURS_MAX,
                'evidence_hours' => intdiv(VIRTUSPHERE_ESXI_DATACENTER_DERIVATION_MAX_AGE_SECONDS, 3600),
            ])); ?></p>
            <p><?php echo h(__t('help_settings.settings_esxi_p2_interval_zero', ['days' => VIRTUSPHERE_ESXI_INVENTORY_STALE_AFTER_DAYS])); ?></p>
            <?php // PR-R4A: the settings card carries the short forms; the full
                  // explanation of the automatic test is help text of its own. ?>
            <h3 id="help-settings-ansible-test" tabindex="-1"><?php echo h(__t('ansible_test.title')); ?></h3>
            <p><?php echo help_linked_text('help_settings.ansible_test_hint', $credentialTestsLink, ['default' => VIRTUSPHERE_ANSIBLE_TEST_INTERVAL_HOURS_DEFAULT, 'max' => VIRTUSPHERE_ANSIBLE_TEST_INTERVAL_HOURS_MAX]); ?></p>
            <p><?php echo h(__t('help_settings.ansible_test_behaviour')); ?></p>
            <p><?php echo h(__t('ansible_test.help')); ?></p>
        </section>

        <section class="panel" id="help-settings-https">
            <h2><?php echo h(__t('settings.tab_https')); ?></h2>
            <?php echo help_subheading('help_settings.settings_https_heading'); ?>
            <p><?php echo h(__t('help_settings.settings_https_p1')); ?></p>
            <p><?php echo h(__t('help_settings.settings_https_p2', ['days' => VIRTUSPHERE_HTTPS_CERT_EXPIRY_WARN_DAYS])); ?></p>
            <p><?php echo h(__t('help_settings.settings_https_p3', [
                'port' => envboot_optional('WEB_HTTPS_PORT', '8443'),
                'days' => intdiv(VIRTUSPHERE_HTTPS_HSTS_MAX_AGE_SECONDS, 86400),
            ])); ?></p>
            <p><?php echo h(__t('help_settings.settings_https_p4')); ?></p><p><?php echo h(__t('help_settings.settings_https_plaintext')); ?></p>
            <p><?php echo h(__t('help_settings.settings_https_scripts')); ?></p>
            <?php // Not settings.https_pin_consumers: the help says when the pin matters at all. ?>
            <p><?php echo h(__t('help_settings.settings_https_pin')); ?></p>
        </section>

        <section class="panel" id="help-settings-system">
            <h2><?php echo h(__t('settings.tab_system')); ?></h2>
            <?php echo help_subheading('help_settings.settings_time_heading'); ?>
            <p><?php echo h(__t('help_settings.settings_time_p1')); ?></p>
            <p><?php echo h(__t('help_settings.settings_time_p2')); ?></p>
            <?php echo help_subheading('help_settings.settings_mecm_terms_heading'); ?>
            <p><?php echo h(__t('help_settings.settings_mecm_terms_p1')); ?></p>
            <?php echo help_subheading('help_settings.settings_session_heading'); ?>
            <p><?php echo h(__t('help_settings.settings_session_p1')); ?></p>
            <p><?php echo h(__t('help_settings.settings_session_p2', ['warn' => intdiv(VIRTUSPHERE_SESSION_WARN_SECONDS, 60)])); ?></p>
            <p><?php echo h(__t('help_settings.settings_session_p3', [
                'min' => VIRTUSPHERE_SESSION_LIFETIME_MINUTES_MIN,
                'max' => VIRTUSPHERE_SESSION_LIFETIME_MINUTES_MAX,
                'default' => VIRTUSPHERE_SESSION_LIFETIME_MINUTES_DEFAULT,
            ])); ?></p>
            <?php echo help_subheading('help_settings.settings_password_heading'); ?>
            <p><?php echo h(__t('help_settings.settings_password_p1')); ?></p>
            <p><?php echo help_linked_text('help_settings.settings_password_p2', $usersLink, [
                'min' => VIRTUSPHERE_PASSWORD_MIN_LENGTH_MIN,
                'max' => VIRTUSPHERE_PASSWORD_MIN_LENGTH_MAX,
                'default' => VIRTUSPHERE_PASSWORD_MIN_LENGTH_DEFAULT,
            ]); ?></p>
            <?php echo help_subheading('help_settings.settings_retention_heading'); ?>
            <p><?php echo help_linked_text('help_settings.settings_retention_p1', ['help_system_status.logs_heading' => help_url('system-status', 'help-logs')]); ?></p>
            <?php echo help_subheading('help_settings.settings_backup_heading'); ?>
            <p><?php echo help_linked_text('help_settings.settings_backup_p1', ['settings.tab_system' => can('system.config', $user) ? settings_url('backup') : null]); ?></p>
            <p><?php echo h(__t('help_settings.settings_backup_p2')); ?></p>
            <p><?php echo h(__t('help_settings.settings_backup_p3')); ?></p>
            <?php $backupStateParams = [
                'pct' => VIRTUSPHERE_BACKUP_DISK_LOW_PCT,
                'grace' => portal_format_duration(VIRTUSPHERE_BACKUP_GRACE_SECONDS),
            ]; ?>
            <ul>
                <?php for ($backupState = 1, $backupStates = Lang::countNumbered('help_settings.settings_backup_state'); $backupState <= $backupStates; $backupState++): ?>
                    <li><?php echo h(__t('help_settings.settings_backup_state' . $backupState, $backupStateParams)); ?></li>
                <?php endfor; ?>
            </ul>
            <p><?php echo h(__t('help_settings.settings_backup_p3_b')); ?></p>
            <p><?php echo h(__t('help_settings.settings_backup_p4', ['keep' => $backupKeepDefault])); ?></p>
            <p><?php echo h(__t('help_settings.settings_backup_encryption')); ?></p>
            <p><?php echo h(__t('help_settings.settings_backup_p5', [
                'days' => VIRTUSPHERE_RESTORE_DRILL_DUE_DAYS,
                'command' => VIRTUSPHERE_RESTORE_DRILL_RECORD_COMMAND,
            ])); ?></p>
        </section>

        <section class="panel" id="help-settings-version">
            <h2><?php echo h(__t('settings.tab_version')); ?></h2>
            <?php echo help_subheading('help_settings.settings_version_heading'); ?>
            <p><?php echo h(__t('help_settings.settings_version_p1')); ?></p>
            <p><?php echo h(__t('help_settings.settings_version_p2')); ?></p>
            <p><?php echo h(__t('help_settings.settings_version_p3')); ?></p>
            <p><?php echo h(__t('help_settings.settings_version_p4')); ?></p>
        </section>
    </div>
