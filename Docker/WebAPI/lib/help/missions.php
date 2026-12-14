<?php
// Help panel partial, included by portal/help.php. Not directly reachable
// (nginx denies /lib/).
declare(strict_types=1);

require_once __DIR__ . '/../vm_phase.php';
require_once __DIR__ . '/../help_vm_path.php';
require_once __DIR__ . '/../vm_timeline.php';
require_once __DIR__ . '/../vm_status_live.php';
require_once __DIR__ . '/../help_links.php';

// PR-R6 order: missions first, then editing a VM, then reading its status,
// then retiring it. Every section keeps its anchor; the table of contents is
// generated from these sections (help_panel_with_toc()).
?>
    <div class="stack" id="panel-missions" role="tabpanel" aria-labelledby="tab-missions" tabindex="0" data-tab-panel>
        <section class="panel" id="help-missions">
            <h2><?php echo h(__t('help_missions.mission_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.mission_p1')); ?></p>
            <p><?php echo h(__t('help_missions.mission_p2')); ?></p>
            <p><?php echo h(__t('help_missions.mission_p3')); ?></p>
            <p><?php echo h(__t('help_missions.mission_p4')); ?></p>
            <?php echo help_subheading('help_missions.edit_conflict_heading'); ?>
            <p><?php echo h(__t('help_missions.edit_conflict_p1')); ?></p>
            <p><?php echo h(__t('help_missions.edit_conflict_p1_b')); ?></p>
        </section>

        <section class="panel" id="help-mission-transfer">
            <h2><?php echo h(__t('help_missions.transfer_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.transfer_p1')); ?></p>
            <p><?php echo h(__t('help_missions.transfer_p2')); ?></p>
            <p><?php echo h(__t('help_missions.transfer_p3')); ?></p>
            <ul>
                <?php for ($transferBlock = 1, $transferBlocks = Lang::countNumbered('help_missions.transfer_block'); $transferBlock <= $transferBlocks; $transferBlock++): ?>
                    <li><?php echo h(__t('help_missions.transfer_block' . $transferBlock)); ?></li>
                <?php endfor; ?>
            </ul>
            <p><?php echo h(__t('help_missions.transfer_p3_b', ['minutes' => intdiv(VIRTUSPHERE_MISSION_IMPORT_TTL_SECONDS, 60)])); ?></p>
            <p><?php echo h(__t('help_missions.transfer_p4', ['max' => virtusphere_human_bytes(VIRTUSPHERE_MISSION_IMPORT_MAX_BYTES), 'prefix' => VIRTUSPHERE_TEMPLATE_PREFIX])); ?></p>
            <p><?php echo h(__t('help_missions.transfer_scope')); ?></p>
            <p><?php echo h(__t('help_missions.transfer_session')); ?></p>
            <?php // The CSV note stays last: it answers "why can I not import the
                  // other download", which only comes up after the rest. ?>
            <p><?php echo h(__t('help_missions.transfer_p5')); ?></p>
        </section>

        <section class="panel" id="help-creator">
            <h2><?php echo h(__t('help_missions.creator_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.creator_p1')); ?></p>
            <p><?php echo h(__t('help_missions.creator_p2')); ?></p>
            <ul>
                <li><?php echo h(__t('help_missions.creator_capture')); ?></li>
                <li><?php echo h(__t('help_missions.creator_clone')); ?></li>
                <li><?php echo h(__t('help_missions.creator_import')); ?></li>
            </ul>
            <p><?php echo h(__t('help_missions.creator_unknown')); ?></p>
        </section>

        <section class="panel" id="help-vm-edit">
            <h2><?php echo h(__t('help_missions.vm_steps_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.vm_steps_intro')); ?></p>
            <p><?php echo h(__t('help_missions.vm_steps_1')); ?></p>
            <p><?php echo h(__t('help_missions.vm_steps_2')); ?></p>
            <p><?php echo h(__t('help_missions.vm_steps_3', ['max' => (int) VIRTUSPHERE_VM_LIMITS['vm_name_max_length']])); ?></p>
            <p><?php echo help_linked_text('help_missions.vm_steps_4', ['help_missions.naming_heading' => help_url('missions', 'help-naming')], ['hostname_max' => VIRTUSPHERE_MECM_ROLLOUT_HOSTNAME_MAX_LENGTH]); ?></p>
            <p><?php echo h(__t('help_missions.vm_steps_5')); ?></p>
            <?php // PR-R4A: the field keeps the rule, the reason it is the normal case lives here. ?>
            <p><?php echo h(__t('help_missions.vm_steps_gateway')); ?></p>
            <?php $diskNameParams = [
                'legacy' => VIRTUSPHERE_VM_DEFAULTS['disk_name_legacy_default'],
                'example' => vm_disk_default_name(2),
            ]; ?>
            <p><?php echo h(__t('help_missions.vm_steps_6', $diskNameParams)); ?></p>
            <p><?php echo h(__t('help_missions.vm_steps_6_b', $diskNameParams)); ?></p>
            <p><?php echo h(__t('help_missions.vm_steps_6_c', $diskNameParams)); ?></p>
            <p><?php echo h(__t('help_missions.vm_steps_7')); ?></p>
            <p><?php echo h(__t('help_missions.vm_steps_8')); ?></p>
            <p class="muted"><?php echo h(__t('help_missions.vm_steps_note')); ?></p>
            <p><?php echo h(__t('help_missions.vm_steps_mecm')); ?></p>
            <p><?php echo h(__t('help_missions.vm_steps_mecm_os')); ?></p>
        </section>

        <section class="panel" id="help-effective-values">
            <h2><?php echo h(__t('help_missions.effective_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.effective_p1')); ?></p>
            <p><?php echo help_linked_text('help_missions.effective_p2', ['help_missions.location_heading' => help_url('missions', 'help-location')]); ?></p>
            <p><?php echo h(__t('help_missions.effective_p3')); ?></p>
        </section>

        <section class="panel" id="help-naming">
            <h2><?php echo h(__t('help_missions.naming_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.naming_p0')); ?></p>
            <ul>
                <li><?php echo h(__t('help_missions.naming_p1')); ?></li>
                <li><?php echo h(__t('help_missions.naming_p2')); ?></li>
                <li>
                    <p><?php echo h(__t('help_missions.naming_p3')); ?></p>
                    <p><?php echo h(__t('help_missions.naming_p3_b')); ?></p>
                </li>
                <li>
                    <p><?php echo h(__t('help_missions.naming_p4')); ?></p>
                    <p><?php echo h(__t('help_missions.naming_p4_b')); ?></p>
                </li>
            </ul>
            <p><?php echo h(__t('help_missions.domain_p1')); ?></p>
        </section>

        <?php // Etappe 14D: Ein eigener Abschnitt, weil die beiden Namen und der
              // eingefrorene Rolloutname die haeufigste Rueckfrage der Etappe sind
              // und in der Namensregelliste als sechster Aufzaehlungspunkt
              // untergegangen waeren. ?>
        <section class="panel" id="help-rollout">
            <h2><?php echo h(__t('help_missions.rollout_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.rollout_p1')); ?></p>
            <p><?php echo h(__t('help_missions.rollout_p2')); ?></p>
            <p><?php echo h(__t('help_missions.rollout_p3')); ?></p>
            <ol>
                <?php for ($rolloutStep = 1, $rolloutSteps = Lang::countNumbered('help_missions.rollout_step'); $rolloutStep <= $rolloutSteps; $rolloutStep++): ?>
                    <li><?php echo h(__t('help_missions.rollout_step' . $rolloutStep)); ?></li>
                <?php endfor; ?>
            </ol>
            <p><?php echo h(__t('help_missions.rollout_p3_b')); ?></p>
            <?php echo help_warning('help_missions.rollout_p4'); ?>
            <p><?php echo h(__t('help_missions.rollout_p4_b')); ?></p>
        </section>

        <?php // AW4: der Hinweis vor der Bereitstellung, wenn ein MECM-Geraet den
              // Windows-Hostnamen schon traegt. Befund und Warnung verlinken hierher. ?>
        <section class="panel" id="help-mecm-name-check">
            <h2><?php echo h(__t('help_missions.mecm_name_check_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.mecm_name_check_p1', ['minutes' => intdiv(VIRTUSPHERE_MECM_NAME_CHECK_INTERVAL_SECONDS, 60)])); ?></p>
            <p><?php echo h(__t('help_missions.mecm_name_check_p2')); ?></p>
            <p><?php echo h(__t('help_missions.mecm_name_check_p3')); ?></p>
            <p><?php echo h(__t('help_missions.mecm_name_check_p4', ['as_of_minutes' => intdiv(VIRTUSPHERE_MECM_NAME_CHECK_AS_OF_AFTER_SECONDS, 60)])); ?></p>
        </section>

        <section class="panel" id="help-location">
            <h2><?php echo h(__t('help_missions.location_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.location_p1')); ?></p>
            <p><?php echo h(__t('help_missions.location_p1_b')); ?></p>
            <p><?php echo h(__t('help_missions.location_p2')); ?></p>
            <ul>
                <li><?php echo h(__t('help_missions.location_datacenter_optional', [
                    'hours' => intdiv(VIRTUSPHERE_ESXI_DATACENTER_DERIVATION_MAX_AGE_SECONDS, 3600),
                ])); ?> <a href="<?php echo h(system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_ESXI)); ?>"><?php echo h(__t('help_missions.link_system_status')); ?></a></li>
                <li><?php echo h(__t('help_missions.location_datastore_scope')); ?></li>
                <li><?php echo h(__t('help_missions.location_per_disk')); ?></li>
                <li>
                    <p><?php echo h(__t('help_missions.location_single_host')); ?></p>
                    <p><?php echo h(__t('help_missions.location_single_host_b')); ?></p>
                </li>
            </ul>
            <p><?php echo h(__t('help_missions.location_p3')); ?> <a href="<?php echo h(system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_ESXI)); ?>"><?php echo h(__t('help_missions.link_system_status')); ?></a></p>
        </section>

        <section class="panel" id="help-disk-types">
            <h2><?php echo h(__t('help_missions.disktype_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.disktype_p1')); ?></p>
            <ul>
                <li><?php echo h(__t('help_missions.disktype_thin')); ?></li>
                <li><?php echo h(__t('help_missions.disktype_thick')); ?></li>
                <li><?php echo h(__t('help_missions.disktype_eager')); ?></li>
            </ul>
            <?php // Der vorbelegte Typ und die Zeitgrenze kommen aus ihren Konstanten:
                  // beide stehen sonst als Zahl bzw. Name im Text und lügen, sobald
                  // jemand die Konstante bewegt. ?>
            <p><?php echo h(__t('help_missions.disktype_p2', ['default' => disk_type_label(VIRTUSPHERE_VM_DEFAULTS['disk_type'])])); ?></p>
            <?php $diskBudgetParams = [
                'minutes' => intdiv(VIRTUSPHERE_SSH_IDLE_TIMEOUT_SECONDS, 60),
                'hours' => intdiv(deploy_create_total_budget_seconds(), 3600),
            ]; ?>
            <p><?php echo h(__t('help_missions.disktype_p3', $diskBudgetParams)); ?></p>
            <p><?php echo h(__t('help_missions.disktype_p3_b', $diskBudgetParams)); ?></p>
        </section>

        <section class="panel" id="help-hotplug">
            <h2><?php echo h(__t('help_missions.hotplug_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.hotplug_p1')); ?></p>
        </section>

        <section class="panel" id="help-bulk">
            <h2><?php echo h(__t('help_missions.bulk_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.bulk_p1')); ?></p>
            <p><?php echo h(__t('help_missions.bulk_p2', ['cap' => VIRTUSPHERE_VM_BULK_CAP])); ?></p>
        </section>

        <section class="panel" id="help-work-context">
            <h2><?php echo h(__t('help_missions.work_context_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.work_context_p1')); ?></p>
            <p><?php echo h(__t('help_missions.unsaved_p1')); ?></p>
        </section>

        <section class="panel" id="help-vm-path">
            <h2><?php echo h(__t('help_vm_path.heading')); ?></h2>
            <p><?php echo help_linked_text('help_vm_path.intro', ['help_missions.status_heading' => help_url('missions', 'help-vm-status')], ['section' => __t('help_missions.status_heading')]); ?></p>
            <?php echo help_vm_path_figure(); ?>
        </section>

        <section class="panel" id="help-vm-status">
            <h2><?php echo h(__t('help_missions.status_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.status_p1')); ?></p>
            <?php // The one sentence that makes the list readable: a phase names the
                  // last report that arrived, not the work that is done. ?>
            <p><?php echo h(__t('help_missions.status_p2')); ?></p>
            <?php // The phase keys are built from the closed phase order of lib/vm_phase.php. ?>
            <ul>
                <?php foreach (VIRTUSPHERE_VM_PHASES as $phase) { ?>
                    <li><?php echo h(__t('help_missions.status_phase_' . $phase)); ?></li>
                <?php } ?>
                <li><?php echo h(__t('help_missions.status_template')); ?></li>
            </ul>
            <?php echo help_subheading('help_missions.status_technical_heading'); ?>
            <p><?php echo h(__t('help_missions.status_technical_p1')); ?></p>
            <?php echo help_subheading('help_missions.status_findings_heading'); ?>
            <p><?php echo h(__t('help_missions.status_findings_p1')); ?></p>
            <?php // The finding keys follow the closed kind table; each sentence takes only the
                  // placeholders its own text uses. The two overdue limits and the cause's as-of age come from their constants. ?>
            <ul>
                <?php foreach (array_keys(VIRTUSPHERE_VM_FINDINGS) as $kind) {
                    // HT1: one finding names a help section; its name is the link.
                    $findingLinks = $kind === VIRTUSPHERE_VM_FINDING_MECM_NAME_TAKEN
                        ? ['help_missions.mecm_name_check_heading' => help_url('missions', 'help-mecm-name-check')]
                        : []; ?>
                    <li><?php echo help_linked_text('help_missions.status_finding_' . $kind, $findingLinks, [
                        'hours' => $kind === VIRTUSPHERE_VM_FINDING_OS_INSTALL_OVERDUE
                            ? intdiv(VIRTUSPHERE_VM_OS_INSTALL_WARN_SECONDS, 3600)
                            : intdiv(VIRTUSPHERE_VM_MECM_PENDING_WARN_SECONDS, 3600),
                        'minutes' => intdiv(VIRTUSPHERE_CLIENT_PHASE_UNCONFIRMED_AFTER_SECONDS, 60),
                        'as_of_minutes' => intdiv(VIRTUSPHERE_VM_SYNC_CAUSE_AS_OF_AFTER_SECONDS, 60),
                    ]); ?></li>
                <?php } ?>
            </ul>
            <?php echo help_subheading('help_missions.status_history_heading'); ?>
            <p><?php echo h(__t('help_missions.status_history_p1', ['limit' => VIRTUSPHERE_VM_TIMELINE_LIMIT])); ?></p>
            <p><?php echo h(__t('help_missions.status_history_p2')); ?></p>
            <?php echo help_subheading('help_missions.status_axes_heading'); ?>
            <p><?php echo h(__t('help_missions.status_axes_p1')); ?></p>
            <ul>
                <li><?php echo h(__t('help_missions.status_axes_mecm_not_ready')); ?></li>
                <li><?php echo h(__t('help_missions.status_axes_mecm_pending')); ?></li>
                <li><?php echo h(__t('help_missions.status_axes_mecm_registered')); ?></li>
                <li><?php echo h(__t('help_missions.status_axes_mecm_deploy_failed')); ?></li>
                <li><?php echo h(__t('help_missions.status_axes_lifecycle')); ?></li>
            </ul>
            <?php echo help_subheading('help_missions.status_stuck_heading'); ?>
            <ul>
                <li><?php echo h(__t('help_missions.status_stuck_1')); ?> <a href="<?php echo h('deploy.php'); ?>"><?php echo h(__t('help_missions.link_deploy')); ?></a></li>
                <li>
                    <p><?php echo h(__t('help_missions.status_stuck_2')); ?></p>
                    <p><?php echo h(__t('help_missions.status_stuck_2_b', ['hours' => intdiv(VIRTUSPHERE_VM_MECM_PENDING_WARN_SECONDS, 3600)])); ?> <a href="<?php echo h(system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_MECM)); ?>"><?php echo h(__t('help_missions.link_system_status')); ?></a></p>
                </li>
                <li><?php echo h(__t('help_missions.status_stuck_3', ['hours' => intdiv(VIRTUSPHERE_VM_OS_INSTALL_WARN_SECONDS, 3600)])); ?></li>
                <li><?php echo h(__t('help_missions.status_stuck_4')); ?></li>
            </ul>
            <?php // VB2: the interval is the constant the four pages poll with. ?>
            <?php echo help_subheading('help_missions.status_live_heading'); ?>
            <p><?php echo h(__t('help_missions.status_live_p1', ['seconds' => VIRTUSPHERE_VM_STATUS_LIVE_INTERVAL_SECONDS])); ?></p>
            <p><?php echo h(__t('help_missions.status_live_p1_b')); ?></p>
        </section>

        <section class="panel" id="help-badges">
            <h2><?php echo h(__t('help_missions.badges_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.badges_p1')); ?></p>
            <ul>
                <li><?php echo h(__t('help_missions.badge_mission_attention')); ?></li>
                <li><?php echo h(__t('help_missions.badge_mission_phases')); ?></li>
                <li><?php echo h(__t('help_missions.badge_vm_attention')); ?></li>
                <li><?php echo h(__t('help_missions.badge_vm_editor')); ?></li>
                <li><?php echo h(__t('help_missions.badge_network')); ?></li>
                <li><?php echo help_linked_text('help_missions.badge_rollout', ['help_missions.rollout_heading' => help_url('missions', 'help-rollout')]); ?></li>
            </ul>
        </section>

        <section class="panel" id="help-vm-retire">
            <h2><?php echo h(__t('help_missions.vm_delete_heading')); ?></h2>
            <p><?php echo h(__t('help_missions.vm_delete_p1')); ?></p>
            <p><?php echo h(__t('help_missions.vm_delete_step1')); ?></p>
            <p><?php echo h(__t('help_missions.vm_delete_step2')); ?></p>
            <p><?php echo h(__t('help_missions.vm_delete_step3')); ?></p>
            <?php // AU8: what a forgotten step costs, as a warning box. ?>
            <?php echo help_warning('help_missions.vm_delete_p2'); ?>
        </section>
    </div>
