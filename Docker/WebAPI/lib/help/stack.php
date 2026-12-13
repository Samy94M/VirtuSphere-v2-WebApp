<?php
// Help panel partial, included by portal/help.php. Not directly reachable
// (nginx denies /lib/).
declare(strict_types=1);

// portal_copy_value() for the backup schedule command (R5/G34).
require_once __DIR__ . '/../copy_control.php';
require_once __DIR__ . '/../settings_page.php';
require_once __DIR__ . '/../help_links.php';

// HT2: a section or page name a sentence quotes links there. A page, tab or
// admin section the reader may not open stays plain text.
/** @var array<string,mixed> $user */
$isAdministrator = can('system.config', $user);
$systemStatusLink = ['layout.nav_system_status' => 'system_status.php'];
$logsLink = ['layout.nav_logs' => can('users.manage', $user) ? 'logs.php' : null];
$backupHelpLink = ['help_settings.settings_backup_heading' => $isAdministrator ? help_anchor_url(help_heading_anchor('help_settings.settings_backup_heading')) : null];
$backupSettingsLink = ['settings.tab_system' => $isAdministrator ? settings_url('backup') : null];
$deployHelp = static fn (string $section): ?string => help_panel_visible('deploy', $user) ? help_url('deploy', $section) : null;
$faqLinks = [
    'help_stack.stack_a2_p2' => [
        'help_deploy.service_heading' => $deployHelp('help-deploy-service'),
        'settings.tab_https' => $isAdministrator ? settings_url(VIRTUSPHERE_SETTINGS_TAB_HTTPS) : null,
    ],
    'help_stack.stack_a3_p4' => ['help_deploy.deploy_warn_heading' => $deployHelp('help-deploy-warnings')],
    'help_stack.stack_a6_p6' => ['help_missions.rollout_heading' => help_panel_visible('missions', $user) ? help_url('missions', 'help-rollout') : null],
    'help_stack.stack_a10_p2' => ['layout.nav_settings' => $isAdministrator ? settings_url(VIRTUSPHERE_SETTINGS_TAB_MACHINE_API) : null],
    'help_stack.stack_a10_p3' => [...$systemStatusLink, ...$logsLink],
    'help_stack.stack_a12_p1' => [
        ...$backupHelpLink,
        'help_stack.ops_backup_heading' => help_anchor_url(help_heading_anchor('help_stack.ops_backup_heading')),
    ],
];
// The age lib/app_key_rotate.php accepts for the backup before --apply. That
// file is a command and cannot be loaded here; a unit test holds the two equal.
$appKeyBackupMaxAgeHours = 2;
?>
    <div class="stack" id="panel-stack" role="tabpanel" aria-labelledby="tab-stack" tabindex="0" data-tab-panel>
        <section class="panel faq" id="help-stack-faq">
            <h2><?php echo h(__t('help_stack.stack_heading')); ?></h2>
            <p><?php echo h(__t('help_stack.stack_p1')); ?></p>
            <?php
            // The FAQ is read from the catalog (help_stack_faq() in lib/help_page.php),
            // never from a written table of counts: a new key renders without an edit here.
            $stackFaq = help_stack_faq(static fn (string $prefix): int => Lang::countNumbered($prefix));
            ?>
            <?php // AU8: each question carries its jump mark, derived from its
                  // catalog key; a jump or a search hit opens it (help.js). ?>
            <?php foreach ($stackFaq as $faqEntry): ?>
                <details id="<?php echo h(help_heading_anchor($faqEntry['question'])); ?>" tabindex="-1">
                    <summary><?php echo h(__t($faqEntry['question'])); ?></summary>
                    <?php foreach ($faqEntry['before'] as $faqKey): ?>
                        <p><?php echo help_linked_text($faqKey, $faqLinks[$faqKey] ?? []); ?></p>
                    <?php endforeach; ?>
                    <?php if ($faqEntry['list_tag'] === 'ol'): ?>
                        <ol>
                            <?php foreach ($faqEntry['items'] as $faqKey): ?>
                                <li><?php echo help_linked_text($faqKey, $faqLinks[$faqKey] ?? []); ?></li>
                            <?php endforeach; ?>
                        </ol>
                    <?php elseif ($faqEntry['list_tag'] === 'ul'): ?>
                        <ul>
                            <?php foreach ($faqEntry['items'] as $faqKey): ?>
                                <li><?php echo help_linked_text($faqKey, $faqLinks[$faqKey] ?? []); ?></li>
                            <?php endforeach; ?>
                        </ul>
                    <?php endif; ?>
                    <?php foreach ($faqEntry['after'] as $faqKey): ?>
                        <p><?php echo help_linked_text($faqKey, $faqLinks[$faqKey] ?? []); ?></p>
                    <?php endforeach; ?>
                </details>
            <?php endforeach; ?>
        </section>

        <section class="panel" id="help-operations">
            <h2><?php echo h(__t('help_stack.ops_heading')); ?></h2>
            <p><?php echo h(__t('help_stack.ops_p1')); ?></p>
            <ul>
                <li><?php echo help_linked_text('help_stack.ops_daily', $systemStatusLink); ?></li>
                <li><?php echo help_linked_text('help_stack.ops_weekly', [...$logsLink, ...$backupSettingsLink]); ?></li>
                <li><?php echo h(__t('help_stack.ops_monthly')); ?></li>
            </ul>
            <?php // Deep-link target of the backup card in portal/settings.php. From here
                  // the section reads in the order the link promises: Ablauf (ops_jobs_backup),
                  // Ablageort and Zurueckspielen (ops_restore_p1/p2). ?>
            <h3 id="help-backup" tabindex="-1"><?php echo h(__t('help_stack.ops_jobs_heading')); ?></h3>
            <p><?php echo h(__t('help_stack.ops_jobs_p1')); ?></p>
            <ul>
                <li><?php echo h(__t('help_stack.ops_jobs_backup')); ?></li>
                <li><?php echo h(__t('help_stack.ops_jobs_deploy', ['seconds' => VIRTUSPHERE_DEPLOY_WORKER_SLEEP_SECONDS])); ?></li>
                <li><?php echo h(__t('help_stack.ops_jobs_maintenance', [
                    'sleep' => VIRTUSPHERE_MAINTENANCE_WORKER_SLEEP_SECONDS,
                ])); ?></li>
                <li><?php echo h(__t('help_stack.ops_jobs_esxi', ['hours' => VIRTUSPHERE_ESXI_INVENTORY_INTERVAL_HOURS_DEFAULT])); ?></li>
            </ul>
            <p><?php echo h(__t('help_stack.ops_jobs_p2')); ?></p>
            <p><?php echo portal_copy_value('sudo sh scripts/install-backup-schedule.sh --schedule "0 6 * * *"', __t('common.command'), true); ?></p>
            <p><?php echo h(__t('help_stack.ops_jobs_p3')); ?></p>

            <?php echo help_subheading('help_stack.ops_restore_heading'); ?>
            <p><?php echo help_linked_text('help_stack.ops_restore_p1', $backupHelpLink); ?></p>
            <p><?php echo h(__t('help_stack.ops_restore_p2')); ?></p>
            <?php // Only the start of a restore; the runbook owns the rest. ?>
            <?php echo help_warning('help_stack.ops_restore_warning'); ?>
            <ol>
                <?php for ($restoreStep = 1, $restoreSteps = Lang::countNumbered('help_stack.ops_restore_step'); $restoreStep <= $restoreSteps; $restoreStep++): ?>
                    <li><?php echo h(__t('help_stack.ops_restore_step' . $restoreStep)); ?></li>
                <?php endfor; ?>
            </ol>
            <p><?php echo h(__t('help_stack.ops_restore_rest')); ?></p>
            <p><?php echo h(__t('help_stack.ops_restore_p3')); ?></p>
            <p><?php echo help_linked_text('help_stack.ops_restore_p4', $backupSettingsLink); ?></p>
            <p><?php echo h(__t('help_stack.ops_restore_p4_b')); ?></p>

            <?php echo help_subheading('help_stack.ops_backup_heading'); ?>
            <ul>
                <li><?php echo h(__t('help_stack.ops_backup_failed')); ?></li>
                <li><?php echo h(__t('help_stack.ops_backup_stale')); ?></li>
                <li><?php echo h(__t('help_stack.ops_backup_disk_low')); ?></li>
                <li><?php echo h(__t('help_stack.ops_backup_unknown')); ?></li>
                <li><?php echo h(__t('help_stack.ops_backup_unencrypted')); ?></li>
                <li><?php echo h(__t('help_stack.ops_backup_scrub')); ?></li>
            </ul>
            <p class="muted"><?php echo h(__t('help_stack.ops_backup_more')); ?></p>
        </section>

        <?php // Target of the APP_KEY links from the directory error texts (R11). ?>
        <section class="panel">
            <h2 id="help-app-key" tabindex="-1"><?php echo h(__t('help_stack.app_key_heading')); ?></h2>
            <p><?php echo h(__t('help_stack.app_key_p1')); ?></p>
            <p><?php echo h(__t('help_stack.app_key_p2')); ?></p>
            <ol>
                <?php for ($appKeyStep = 1, $appKeySteps = Lang::countNumbered('help_stack.app_key_step'); $appKeyStep <= $appKeySteps; $appKeyStep++): ?>
                    <li><?php echo h(__t('help_stack.app_key_step' . $appKeyStep, ['hours' => $appKeyBackupMaxAgeHours])); ?></li>
                <?php endfor; ?>
            </ol>
            <p><?php echo h(__t('help_stack.app_key_p3')); ?></p>
            <?php // AU8: a backup from the rotation window is no way back. ?>
            <?php echo help_warning('help_stack.app_key_p3_b'); ?>
            <p><?php echo h(__t('help_stack.app_key_p4')); ?></p>
        </section>

        <?php // PR-R6: the internal terms that used to stand in the overview
              // glossary. The overview explains the operator words (R15). ?>
        <section class="panel" id="help-internal-terms">
            <h2><?php echo h(__t('help_stack.glossary_heading')); ?></h2>
            <p><?php echo h(__t('help_stack.glossary_intro')); ?></p>
            <ul>
                <li><?php echo h(__t('help_stack.glossary_moid')); ?></li>
                <li><?php echo h(__t('help_stack.glossary_client_ready_ack')); ?></li>
            </ul>
        </section>
    </div>
