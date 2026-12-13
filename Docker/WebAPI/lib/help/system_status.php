<?php
// Help panel partial, included by portal/help.php. Not directly reachable
// (nginx denies /lib/).
declare(strict_types=1);

// The page size of the audit table is the one constant the logs text states.
require_once __DIR__ . '/../device_sync_cause_constants.php';
// The restore-test threshold of the host card comes from its owner (PR-R3C, TS1 H3-5).
require_once __DIR__ . '/../backup_evidence.php';
require_once __DIR__ . '/../log_filter.php';
require_once __DIR__ . '/../portal_status_display.php';
require_once __DIR__ . '/../system_status.php';
require_once __DIR__ . '/../settings_page.php';
require_once __DIR__ . '/../help_links.php';

// Uses $user from the page scope: the cross reference to the deploy help is
// gated on the panel that reader may actually open, so a link never leads to a
// tab that is not rendered for them.
// PR-R6: the hand-kept jump list is gone; the generated table of contents
// (help_panel_with_toc()) lists every section. Port groups moved to the
// catalog tab (lib/help/packages.php), the credential tests got a section of
// their own after the ESXi inventory.
/** @var array<string,mixed> $user */

// HT2: a section name a sentence quotes links to that section. A target the
// reader may not open (a tab, a page or an admin section) stays plain text.
$statusWordsLink = ['status_vocabulary.legend_heading' => help_url('system-status', 'help-status-vocabulary')];
$diagnosesLink = ['help_system_status.system_status_fix_heading' => help_anchor_url(help_heading_anchor('help_system_status.system_status_fix_heading'))];
$runResultLink = ['help_system_status.system_status_run_heading' => help_anchor_url(help_heading_anchor('help_system_status.system_status_run_heading'))];
$deviceCausesLink = ['help_system_status.system_status_identity_heading' => help_url('system-status', 'help-status-device-causes')];
$packagesLink = ['help_packages.packages_heading' => help_url('packages', 'help-packages')];
$catalogSettingsLink = ['settings.tab_catalog' => can('system.config', $user) ? settings_url(VIRTUSPHERE_SETTINGS_TAB_CATALOG) : null];
$machineApiSettingsLink = ['settings.tab_machine_api' => can('system.config', $user) ? settings_url(VIRTUSPHERE_SETTINGS_TAB_MACHINE_API) : null];
$codeLinks = ['collection_missing' => $deviceCausesLink, 'package_config_invalid' => $packagesLink];
$runLinks = ['catalog_conflict' => $catalogSettingsLink, 'portal_rejected' => $machineApiSettingsLink];
// The phase names are those of the VM list (status.phase_*), never written here.
$vmPhaseNames = [
    'mac_known' => __t('status.phase_mac_known'),
    'handed_to_mecm' => __t('status.phase_handed_to_mecm'),
    'windows_reports' => __t('status.phase_windows_reports'),
];
?>
    <div class="stack" id="panel-system-status" role="tabpanel" aria-labelledby="tab-system-status" tabindex="0" data-tab-panel>
        <section class="panel">
            <h2 id="help-status-overview" tabindex="-1"><?php echo h(__t('help_system_status.system_status_heading')); ?></h2>
            <p><?php echo h(__t('help_system_status.system_status_p1')); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_p2')); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_p3')); ?></p>
            <?php echo help_subheading('help_system_status.system_status_roles_heading'); ?>
            <p><?php echo h(__t('help_system_status.system_status_roles_p1')); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_single_site')); ?></p>
            <?php echo help_subheading('help_system_status.system_status_sources_heading'); ?>
            <ul>
                <li><?php echo h(__t('help_system_status.system_status_source_1', $vmPhaseNames)); ?></li>
                <li><?php echo h(__t('help_system_status.system_status_source_2')); ?></li>
                <li>
                    <p><?php echo h(__t('help_system_status.system_status_source_3')); ?></p>
                    <p><?php echo h(__t('help_system_status.system_status_source_3_b')); ?></p>
                </li>
                <li>
                    <p><?php echo h(__t('help_system_status.system_status_source_4')); ?></p>
                    <p><?php echo h(__t('help_system_status.system_status_source_4_b')); ?></p>
                </li>
                <li><?php echo h(__t('help_system_status.system_status_source_5')); ?></li>
            </ul>
            <?php echo help_subheading('help_system_status.system_status_signals_heading'); ?>
            <ul>
                <li><?php echo h(__t('help_system_status.system_status_signal_heartbeat')); ?></li>
                <li><?php echo help_linked_text('help_system_status.system_status_signal_combination', $statusWordsLink); ?></li>
            </ul>
            <h3 id="help-status-vocabulary" tabindex="-1"><?php echo h(__t('status_vocabulary.legend_heading')); ?></h3>
            <p><?php echo h(__t('status_vocabulary.legend_intro')); ?></p>
            <?php system_status_vocabulary_legend(4, true); ?>
        </section>

        <section class="panel" id="help-status-first-aid">
            <h2><?php echo h(__t('help_system_status.firstaid_heading')); ?></h2>
            <p><?php echo h(__t('help_system_status.firstaid_p1')); ?></p>
            <ol>
                <li><?php echo help_linked_text('help_system_status.firstaid_step1', $diagnosesLink); ?></li>
                <li><?php echo h(__t('help_system_status.firstaid_step2')); ?></li>
                <li><?php echo h(__t('help_system_status.firstaid_step3', $vmPhaseNames)); ?></li>
                <li>
                    <p><?php echo h(__t('help_system_status.firstaid_step4')); ?></p>
                    <p><?php echo h(__t('help_system_status.firstaid_step4_b')); ?></p>
                </li>
            </ol>
        </section>

        <section class="panel" id="help-status-reading">
            <h2><?php echo h(__t('help_system_status.system_status_status_heading')); ?></h2>
            <p><?php echo h(__t('help_system_status.system_status_status_p1')); ?></p>
            <?php // Same renderer as the page's own legend, so the two cannot list different states again. ?>
            <?php system_status_legend_items('heartbeat'); ?>
            <?php // What a dash in a row means. The fields are rendered unconditionally
                  // (lib/system_status_shared_panels.php) so the same field stays in the
                  // same column; that only reads correctly if the placeholder is
                  // explained once, here, instead of guessed at per card. ?>
            <p><?php echo h(__t('help_system_status.system_status_status_p2')); ?></p>
            <?php // SY3: the verdict line, times and the run in progress, before the cause line. ?>
            <p><?php echo h(__t('help_system_status.system_status_status_verdict')); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_status_verdict_b')); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_status_verdict_c')); ?></p>
            <?php // Directly after the field explanation, because the cause line sits
                  // in the same card and is the only place a counter names a VM. ?>
            <p><?php echo h(__t('help_system_status.system_status_status_p3')); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_status_p3_b')); ?></p>
            <?php // One entry per cause code the autoimporter writes into the cause line,
                  // from the same list the System status card reads. ?>
            <ul>
                <?php foreach ([...VIRTUSPHERE_AUTOIMPORTER_PACKAGE_CAUSES] as $statusCode) { ?>
                    <li><code><?php echo h($statusCode); ?></code>: <?php echo help_linked_text('help_system_status.system_status_status_code_' . $statusCode, $codeLinks[$statusCode] ?? []); ?></li>
                <?php } ?>
            </ul>
            <?php $countersParams = ['minutes' => (string) intdiv(VIRTUSPHERE_AUTOIMPORTER_HINT_REFRESH_SECONDS, 60)]; ?>
            <p><?php echo h(__t('help_system_status.system_status_status_counters_basis')); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_status_counters', $countersParams)); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_status_counters_scan')); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_status_counters_b', $countersParams)); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_status_counters_c', $countersParams)); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_status_cleanup_p4')); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_status_package_p5')); ?></p>
            <p><?php echo h(__t('help_system_status.system_status_status_package_p5_b')); ?></p>
            <?php // Jeder Identitaetscode bekommt eine
                  // Massnahme. Der Grenzwert kommt aus der Konstante, nicht aus
                  // dem Satz, damit er nicht luegen kann, wenn er sich bewegt. ?>
            <h3 id="help-status-device-causes" tabindex="-1"><?php echo h(__t('help_system_status.system_status_identity_heading')); ?></h3>
            <p><?php echo h(__t('help_system_status.system_status_identity_p1')); ?></p>
            <ul>
                <?php // Die Anzahl folgt den Katalogschluesseln, nicht einer Zahl hier. ?>
                <?php $identityCauseCount = Lang::countNumbered('help_system_status.system_status_identity_'); ?>
                <?php for ($identityCause = 1; $identityCause <= $identityCauseCount; $identityCause++) { ?>
                    <li><?php echo h(__t('help_system_status.system_status_identity_' . $identityCause, [
                        'max' => VIRTUSPHERE_MECM_ROLLOUT_HOSTNAME_MAX_LENGTH,
                    ])); ?></li>
                <?php } ?>
            </ul>
            <?php // A device sync code, explained here and not among the autoimporter codes above. ?>
            <p><code>membership_operation_uncertain</code>: <?php echo h(__t('help_system_status.system_status_status_code_membership_operation_uncertain')); ?></p>
            <?php
            // PR-R3C (TS1 H3-8): every other code of the portal list, with the
            // short text the VM shows. Codes explained above are taken from
            // their own help texts ("<code>: ..."), so no second hand list.
            $explainedDeviceCauses = ['membership_operation_uncertain'];
            for ($identityCause = 1; $identityCause <= $identityCauseCount; $identityCause++) {
                $explainedDeviceCauses[] = (string) strstr(__t('help_system_status.system_status_identity_' . $identityCause, [
                    'max' => VIRTUSPHERE_MECM_ROLLOUT_HOSTNAME_MAX_LENGTH,
                ]), ':', true);
            }
            $otherDeviceCauses = array_values(array_diff(VIRTUSPHERE_DEVICE_SYNC_CAUSES, $explainedDeviceCauses));
            ?>
            <?php if ($otherDeviceCauses !== []) { ?>
            <p><?php echo h(__t('help_system_status.system_status_cause_group_p1')); ?></p>
            <ul>
                <?php foreach ($otherDeviceCauses as $deviceCause) { ?>
                    <li><code><?php echo h($deviceCause); ?></code>: <?php echo h(__t('status.sync_cause_' . $deviceCause)); ?></li>
                <?php } ?>
            </ul>
            <p><?php echo h(__t('help_system_status.system_status_cause_group_action')); ?></p>
            <?php } ?>
            <p><?php echo h(__t('help_system_status.system_status_identity_p2', ['days' => VIRTUSPHERE_DEVICE_SYNC_CAUSE_RETENTION_DAYS])); ?></p>
            <?php // One entry per result category of a sync run, from the list the
                  // report endpoint accepts, with the label the card shows. ?>
            <?php echo help_subheading('help_system_status.system_status_run_heading'); ?>
            <p><?php echo h(__t('help_system_status.system_status_run_p1')); ?></p>
            <ul>
                <?php foreach (VIRTUSPHERE_RUN_SYNC_ERROR_CATEGORIES as $runCategory) { ?>
                    <li><strong><?php echo h(__t('system_status.err_' . $runCategory)); ?></strong>: <?php echo help_linked_text('help_system_status.system_status_run_' . $runCategory, $runLinks[$runCategory] ?? []); ?></li>
                <?php } ?>
            </ul>
            <?php echo help_subheading('help_system_status.system_status_work_heading'); ?>
            <p><?php echo h(__t('help_system_status.system_status_work_0')); ?></p>
            <ol>
                <li><?php echo h(__t('help_system_status.system_status_work_1')); ?></li>
                <li><?php echo h(__t('help_system_status.system_status_work_2')); ?></li>
                <li><?php echo h(__t('help_system_status.system_status_work_3')); ?></li>
                <li><?php echo help_linked_text('help_system_status.system_status_work_4', $diagnosesLink); ?></li>
            </ol>
            <?php echo help_subheading('help_system_status.system_status_fix_heading'); ?>
            <ul>
                <li>
                    <p><?php echo h(__t('help_system_status.system_status_fix_1')); ?></p>
                    <ol>
                        <?php for ($syncFixStep = 1, $syncFixSteps = Lang::countNumbered('help_system_status.system_status_fix_1_step'); $syncFixStep <= $syncFixSteps; $syncFixStep++): ?>
                            <li><?php echo h(__t('help_system_status.system_status_fix_1_step' . $syncFixStep)); ?></li>
                        <?php endfor; ?>
                    </ol>
                </li>
                <li><?php echo help_linked_text('help_system_status.system_status_fix_1_failed', $runResultLink); ?></li>
                <li>
                    <p><?php echo h(__t('help_system_status.system_status_fix_2')); ?></p>
                    <p><?php echo h(__t('help_system_status.system_status_fix_2_b')); ?></p>
                </li>
                <li><?php echo h(__t('help_system_status.system_status_fix_site_unknown')); ?></li>
                <li><?php echo h(__t('help_system_status.system_status_fix_3')); ?></li>
                <li><?php echo h(__t('help_system_status.system_status_fix_4')); ?></li>
            </ul>
        </section>

        <section class="panel">
            <h2 id="help-status-deploy" tabindex="-1"><?php echo h(__t('help_system_status.service_card_heading')); ?></h2>
            <p><?php echo h(__t('help_system_status.service_card_p1')); ?></p>
            <p><?php echo h(__t('help_system_status.service_card_p1_b')); ?></p>
            <?php // One text, one owner: the state machine is explained in the
                  // deploy help, and this page links to it rather than keeping a
                  // second copy that would drift. The link is gated on the help
                  // panel the reader may actually open. ?>
            <?php if (help_panel_visible('deploy', $user)) { ?>
                <p><a href="<?php echo h(help_url('deploy', 'help-deploy-service')); ?>"><?php echo h(__t('help_system_status.service_card_link')); ?></a></p>
            <?php } ?>
        </section>

        <section class="panel">
            <h2 id="help-status-directory" tabindex="-1"><?php echo h(__t('help_system_status.directory_heading')); ?></h2>
            <p><?php echo h(__t('help_system_status.directory_p1')); ?></p>
            <p><?php echo h(__t('help_system_status.directory_p1_b')); ?></p>
            <?php // Same sentence the card itself shows (system_status.directory_cadence),
                  // not a second copy that could drift from it. ?>
            <p><?php echo h(__t('system_status.directory_cadence')); ?></p>
            <?php // Same renderer/state set as the card's per-controller table
                  // (system_status_render_directory(), lib/system_status.php's
                  // 'directory' legend kind), so a colour there can always be
                  // looked up here. ?>
            <?php system_status_legend_items('directory'); ?>
            <p><?php echo h(__t('help_system_status.directory_overall')); ?></p>
            <?php // The troubleshooting section is rendered for user administrators only. ?>
            <p><?php echo help_linked_text('help_system_status.directory_p2', [
                'help_users.directory_troubleshooting_heading' => can('users.manage', $user) ? help_url('users', 'help-directory-troubleshooting') : null,
            ]); ?></p>
        </section>

        <section class="panel">
            <h2 id="help-status-host" tabindex="-1"><?php echo h(__t('help_system_status.host_heading')); ?></h2>
            <p><?php echo h(__t('help_system_status.host_p1')); ?></p>
            <p><?php echo h(__t('help_system_status.host_p2')); ?></p>
            <p><?php echo h(__t('help_system_status.host_p3', [
                'drill_days' => VIRTUSPHERE_RESTORE_DRILL_DUE_DAYS,
                'cert_days' => VIRTUSPHERE_HTTPS_CERT_EXPIRY_WARN_DAYS,
            ])); ?></p>
        </section>

        <section class="panel">
            <h2 id="help-status-mecm" tabindex="-1"><?php echo h(__t('help_system_status.mecmfolders_heading')); ?></h2>
            <p><?php echo h(__t('help_system_status.mecmfolders_p1')); ?></p>
            <ul>
                <li><?php echo h(__t('help_system_status.mecmfolders_item1')); ?></li>
                <li><?php echo h(__t('help_system_status.mecmfolders_item2')); ?></li>
                <li><?php echo h(__t('help_system_status.mecmfolders_item3')); ?></li>
            </ul>
            <p><?php echo h(__t('help_system_status.mecmfolders_p3')); ?></p>
        </section>

        <section class="panel" id="help-status-client-phases">
            <h2><?php echo h(__t('help_system_status.clientphases_heading')); ?></h2>
            <?php // The names are those of the page (vm_edit.phase_*), never written a second time.
            $phaseNames = array_combine(VIRTUSPHERE_CLIENT_PHASES, array_map('client_phase_label', VIRTUSPHERE_CLIENT_PHASES)); ?>
            <p><?php echo h(__t('help_system_status.clientphases_p1', [...$vmPhaseNames, ...$phaseNames])); ?></p><p><?php echo h(__t('help_system_status.k13_client_failure')); ?></p>
            <ul>
                <li><?php echo h(__t('help_system_status.clientphases_step1', $phaseNames)); ?></li>
                <li><?php echo h(__t('help_system_status.clientphases_step2', ['max' => VIRTUSPHERE_MECM_ROLLOUT_HOSTNAME_MAX_LENGTH, ...$phaseNames])); ?></li>
                <li><?php echo h(__t('help_system_status.clientphases_step3', $phaseNames)); ?></li>
                <li><?php echo h(__t('help_system_status.clientphases_step4', $phaseNames)); ?></li>
            </ul>
            <p><?php echo h(__t('help_system_status.clientphases_p2', ['minutes' => intdiv(VIRTUSPHERE_CLIENT_PHASE_UNCONFIRMED_AFTER_SECONDS, 60), ...$phaseNames])); ?></p>
            <p><?php echo h(__t('help_system_status.clientphases_p3')); ?></p>
            <p><?php echo h(__t('help_system_status.clientphases_p4', ['days' => VIRTUSPHERE_POWERSHELL_LOG_RETENTION_DAYS])); ?></p>
            <p><?php echo h(__t('help_system_status.clientphases_p4_b')); ?></p>
        </section>

        <section class="panel">
            <h2 id="help-status-esxi" tabindex="-1"><?php echo h(__t('help_system_status.esxi_inv_heading')); ?></h2>
            <p><?php echo help_linked_text('help_system_status.esxi_inv_p1', $catalogSettingsLink, ['hours' => VIRTUSPHERE_ESXI_INVENTORY_INTERVAL_HOURS_DEFAULT]); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_p2')); ?></p>
            <?php // The cadence line each inventory card carries. The card names the
                  // blocker that actually stops the pull (esxi_inventory_automation_blocker());
                  // this says why the named one is the one to fix first. ?>
            <p><?php echo h(__t('help_system_status.esxi_inv_cadence')); ?></p>
            <?php echo help_subheading('help_system_status.esxi_inv_rights_heading'); ?>
            <ul>
                <li><?php echo h(__t('help_system_status.esxi_inv_rights_read')); ?></li>
                <li><?php echo h(__t('help_system_status.esxi_inv_rights_deploy')); ?></li>
            </ul>
            <p><?php echo h(__t('help_system_status.esxi_inv_p3')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_deviation')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_deviation_b')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_exact_names')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_name_evidence', [
                'hours' => intdiv(VIRTUSPHERE_ESXI_DATACENTER_DERIVATION_MAX_AGE_SECONDS, 3600),
            ])); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_refresh_pause')); ?></p>
            <?php echo help_subheading('help_system_status.esxi_inv_ampel_heading'); ?>
            <p><?php
                // The legend interpolates the same constants the code uses, so
                // text and behaviour cannot drift (ADR-0016 idea).
                echo h(__t('help_system_status.esxi_inv_ampel_p1', [
                    'streak' => VIRTUSPHERE_ESXI_INVENTORY_FAILURE_STREAK_DANGER,
                    'factor' => VIRTUSPHERE_ESXI_INVENTORY_STALE_FACTOR,
                    'days' => VIRTUSPHERE_ESXI_INVENTORY_STALE_AFTER_DAYS,
                ]));
            ?></p>
            <?php system_status_legend_items('esxi'); ?>

            <?php echo help_subheading('help_system_status.esxi_cap_heading'); ?>
            <p><?php echo h(__t('help_system_status.esxi_cap_p1')); ?></p>
            <ul>
                <li><?php echo portal_badge('warning', __t('system_status.cap_license_free')); ?> <?php echo h(__t('system_status.cap_legend_license_free')); ?></li>
                <li><?php echo portal_badge('warning', __t('system_status.cap_in_ha_cluster')); ?> <?php echo h(__t('system_status.cap_legend_in_ha_cluster')); ?></li>
                <li><?php echo portal_badge('info', __t('system_status.cap_in_maintenance')); ?> <?php echo h(__t('system_status.cap_legend_in_maintenance')); ?></li>
            </ul>
            <p><?php echo h(__t('help_system_status.esxi_cap_unknown')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_host_facts', ['minutes' => intdiv(VIRTUSPHERE_ESXI_CLOCK_SKEW_WARN_SECONDS, 60)])); ?></p>

            <?php echo help_subheading('help_system_status.esxi_cause_heading'); ?>
            <p><?php echo h(__t('help_system_status.esxi_cause_p1')); ?></p>
            <div class="table-wrap"><table>
                <thead><tr><th><?php echo h(__t('help_system_status.esxi_cause_th_cause')); ?></th><th><?php echo h(__t('help_system_status.esxi_cause_th_meaning')); ?></th><th><?php echo h(__t('help_system_status.esxi_cause_th_fix')); ?></th></tr></thead>
                <tbody>
                <?php foreach (VIRTUSPHERE_INVENTORY_ERROR_CATEGORIES as $causeCode): ?>
                    <tr>
                        <td><code><?php echo h($causeCode); ?></code></td>
                        <td><?php echo h(connection_error_message($causeCode, ['host' => __t('help_system_status.esxi_cause_host_placeholder'), 'status' => '502'])); ?></td>
                        <td><?php echo h(__t('help_system_status.esxi_cause_fix_' . $causeCode)); ?></td>
                    </tr>
                <?php endforeach; ?>
                </tbody>
            </table></div>

            <?php // Sits after the failure table on purpose: this is the other case, a pull that succeeded and still left a category empty. ?>
            <?php echo help_subheading('help_system_status.esxi_inv_zero_heading'); ?>
            <p><?php echo h(__t('help_system_status.esxi_inv_zero_p1')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_zero_p2')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_zero_p3')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_zero_p3_b')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_zero_p4')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_zero_p5')); ?></p>

            <?php echo help_subheading('help_system_status.esxi_inv_catalog_heading'); ?>
            <p><?php echo h(__t('help_system_status.esxi_inv_catalog_presence')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_catalog_vlanid')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_inv_templates')); ?></p>
        </section>

        <section class="panel" id="help-status-credential-tests">
            <h2><?php echo h(__t('help_system_status.esxi_test_heading')); ?></h2>
            <p><?php echo h(__t('help_system_status.esxi_test_p1')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_test_p2')); ?></p>
            <?php echo help_subheading('help_system_status.esxi_test_ansible_heading'); ?>
            <p><?php echo help_linked_text('help_system_status.esxi_test_ansible_p1', [
                'help.tab_credentials' => help_panel_visible('credentials', $user) ? help_url('credentials', 'help-credentials-tests') : null,
            ]); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_test_ansible_p1_b')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_test_ansible_p1_c')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_test_ansible_p2')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_test_ansible_p3')); ?></p>
            <p><?php echo h(__t('help_system_status.esxi_test_ansible_p3_b')); ?></p>
            <p><?php echo h(__t('ansible_test.help')); ?></p>
            <?php echo help_subheading('system_status.ansible_legend_heading', 'h4'); ?>
            <?php system_status_legend_items('ansible'); ?>
        </section>

        <section class="panel" id="help-logs">
            <h2><?php echo h(__t('help_system_status.logs_heading')); ?></h2>
            <p><?php echo h(__t('help_system_status.logs_p1')); ?></p>
            <?php $logPageParams = ['page_size' => VIRTUSPHERE_LOG_PAGE_SIZE]; ?>
            <p><?php echo h(__t('help_system_status.logs_p2', $logPageParams)); ?></p>
            <p><?php echo h(__t('help_system_status.logs_p2_b', $logPageParams)); ?></p>
            <p><?php echo h(__t('help_system_status.logs_p2_c', $logPageParams)); ?></p>
            <p><?php echo h(__t('help_system_status.logs_p2b')); ?></p>
            <p><?php echo h(__t('help_system_status.logs_p2b_b')); ?></p>
            <?php // The export cap is a constant, so the sentence interpolates it. ?>
            <?php $logExportParams = ['limit' => VIRTUSPHERE_LOG_EXPORT_MAX_ROWS]; ?>
            <p><?php echo h(__t('help_system_status.logs_export', $logExportParams)); ?></p>
            <p><?php echo h(__t('help_system_status.logs_export_b', $logExportParams)); ?></p>
            <?php // Interpolates the constants the prune uses, so text and behaviour cannot drift. ?>
            <p><?php echo h(__t('help_system_status.logs_p3', [
                'security_days' => VIRTUSPHERE_LOG_RETENTION_SECURITY_DAYS,
                'other_days' => VIRTUSPHERE_LOG_RETENTION_DAYS,
                'attempt_days' => VIRTUSPHERE_LOGIN_ATTEMPT_RETENTION_DAYS,
                'client_days' => VIRTUSPHERE_CLIENT_EVENT_RETENTION_DAYS,
                'package_days' => VIRTUSPHERE_PACKAGE_PURGE_AFTER_DAYS,
            ])); ?></p>
            <p><?php echo h(__t('help_system_status.logs_p4', [
                'log_days' => VIRTUSPHERE_DEPLOY_JOB_LOG_RETENTION_DAYS,
                'system_days' => VIRTUSPHERE_SYSTEM_JOB_RETENTION_DAYS,
            ])); ?></p>
            <?php // What the free-text sentences of the log table mean. They are stored in English
                  // with codes and never rewritten (the logs are not translated on read). ?>
            <h3 id="help-log-texts" tabindex="-1"><?php echo h(__t('help_system_status.logs_texts_heading')); ?></h3>
            <p><?php echo h(__t('help_system_status.logs_texts_p1')); ?></p>
            <ul>
                <li><?php echo h(__t('help_system_status.logs_texts_mac')); ?></li>
                <li><?php echo h(__t('help_system_status.logs_texts_touch')); ?></li>
                <li><?php echo help_linked_text('help_system_status.logs_texts_catalog', $catalogSettingsLink); ?></li>
                <li><?php echo h(__t('help_system_status.logs_texts_recovery')); ?></li>
                <li><?php echo h(__t('help_system_status.logs_texts_refused')); ?></li>
                <li><?php echo help_linked_text('help_system_status.logs_texts_settings', $machineApiSettingsLink); ?></li>
            </ul>
        </section>
    </div>
