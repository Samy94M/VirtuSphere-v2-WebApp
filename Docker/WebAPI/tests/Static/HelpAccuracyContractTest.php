<?php

declare(strict_types=1);

require_once dirname(__DIR__, 2) . '/lib/constants.php';
require_once dirname(__DIR__, 2) . '/lib/lang.php';
require_once dirname(__DIR__, 2) . '/lib/auth_rate_limit.php';
require_once dirname(__DIR__, 2) . '/lib/directory_constants.php';
require_once dirname(__DIR__, 2) . '/lib/vm_phase_findings.php';

use PHPUnit\Framework\TestCase;

/**
 * AU7: what the help says about the portal and the scripts, compared with them.
 *
 * Every clause below was wrong or missing when the help was measured against
 * the code on 2026-12-01. Where the portal owns the wording, the test reads it
 * from the portal catalog, so a later rename breaks here and not for the reader.
 */
final class HelpAccuracyContractTest extends TestCase
{
    private const ROOT = __DIR__ . '/../..';

    /**
     * key => locale => [needed, retired]. A retired wording is the former claim.
     *
     * @var array<string, array<string, array{0: list<string>, 1: list<string>}>>
     */
    private const CLAUSES = [
        'help_stack.stack_a3_p4' => [
            'de' => [['Inventar-Warnungen beim Einreihen'], ['Drei Sperren']],
            'en' => [['Inventory warnings when queuing'], ['Three blocks']],
        ],
        'help_stack.stack_a1_li4' => [
            'de' => [['verwaiste Aufträge', 'verwaiste VMs', 'Inventarabrufe'], ['Aufräumjobs']],
            'en' => [['orphaned jobs', 'orphaned VMs', 'inventory pulls'], ['cleanup jobs']],
        ],
        'help_stack.ops_jobs_maintenance' => [
            'de' => [['Wartungsdienst:', 'verwaiste Aufträge'], ['Wartungs-Worker']],
            'en' => [['Maintenance service:', 'orphaned jobs'], ['Maintenance worker']],
        ],
        'help_stack.stack_a2_p2' => [
            'de' => [['unless-stopped', 'in der Vorgabe aus'], ['Aufsicht über die Container']],
            'en' => [['unless-stopped', 'off by default'], ['container supervisor']],
        ],
        'help_stack.stack_a11_li6' => [
            'de' => [['Nur wenn die Prozessaufsicht'], ['Restartbudget']],
            'en' => [['Only if the process supervisor'], ['restart budget']],
        ],
        'help_stack.stack_a9_p2' => [
            'de' => [['keine Anmeldung'], ['höchstens seine eigenen Meldungen']],
            'en' => [['not a sign-in'], ['at most fake its own reports']],
        ],
        'help_stack.stack_a10_p2' => [
            'de' => [['eine Zuordnung, keine Anmeldung'], ['weisen sich']],
            'en' => [['an assignment, not a sign-in'], ['identify themselves']],
        ],
        'help_settings.settings_machine_api_directions' => [
            'de' => [['keine Anmeldung'], []],
            'en' => [['not a sign-in'], []],
        ],
        'help_settings.settings_allowlist_p2' => [
            'de' => [['keine Anmeldung'], []],
            'en' => [['not a sign-in'], []],
        ],
        'help_stack.stack_a2_li1' => [
            'de' => [['APP_BIND_IP', 'WEB_HTTPS_PORT'], []],
            'en' => [['APP_BIND_IP', 'WEB_HTTPS_PORT'], []],
        ],
        'help_settings.settings_api_p3' => [
            'de' => [['APP_BIND_IP'], []],
            'en' => [['APP_BIND_IP'], []],
        ],
        'help_settings.settings_token_p1' => [
            'de' => [['reportUnownedMemberships'], []],
            'en' => [['reportUnownedMemberships'], []],
        ],
        'help_settings.settings_https_scripts' => [
            'de' => [['schalten Sie HTTP dann nicht ab'], []],
            'en' => [['do not switch HTTP off'], []],
        ],
        'help_settings.settings_backup_p3' => [
            'de' => [['Hinweis über der Tabelle'], ['neben dem Abzeichen']],
            'en' => [['note above the table'], ['next to the badge']],
        ],
        'help_users.usersmgmt_safety_4' => [
            'de' => [['aktiver lokaler Administrator'], []],
            'en' => [['active local administrator'], []],
        ],
        'help_overview.workflow_step2' => [
            'de' => [['Ein Administrator hinterlegt'], []],
            'en' => [['An administrator adds'], []],
        ],
        'help_overview.intro_p1' => [
            'de' => [['nie von Hand bedient'], []],
            'en' => [['never operated by hand'], ['operator-facing part']],
        ],
        'help_missions.status_finding_old_mecm_device' => [
            'de' => [['auch wenn das Gerät schon gelöscht ist'], []],
            'en' => [['even if the device is already deleted'], []],
        ],
        'help_missions.rollout_p4' => [
            'de' => [['bis der Device-Sync sie neu gebunden hat'], []],
            'en' => [['until the device sync has bound it again'], []],
        ],
        'help_missions.vm_delete_step2' => [
            'de' => [['Datenträger', 'Paketberichte', 'Client-Meldungen'], []],
            'en' => [['disks', 'package reports', 'client reports'], []],
        ],
        'help_missions.transfer_p4' => [
            'de' => [['* ? [ ]'], ['darf keine Leerzeichen enthalten']],
            'en' => [['* ? [ ]'], ['must not contain spaces']],
        ],
        'help_missions.naming_p3_b' => [
            'de' => [['durch das Löschen der VM frei'], []],
            'en' => [['by deleting the VM'], []],
        ],
        'help_missions.bulk_p2' => [
            'de' => [['Vorlagen', 'Rolloutname'], []],
            'en' => [['templates', 'rollout name'], []],
        ],
        'help_missions.mission_p3' => [
            'de' => [['für MECM vorgemerkt', 'genau eine'], ['Sobald eine VM eine MAC-Adresse hat']],
            'en' => [['queued for MECM', 'exactly one'], ['as soon as a VM has a MAC address']],
        ],
        'help_credentials.ansible_host_identity_tool' => [
            'de' => [['Schlüsseltyp, den das Portal für diesen Host beobachtet hat', 'Abweichung'], []],
            'en' => [['key type the portal observed for this host', 'deviation'], []],
        ],
        'help_system_status.system_status_status_cleanup_p4' => [
            'de' => [['wird behalten', 'noch gesperrt:'], ['Parallele Quellversionen']],
            'en' => [['is kept', 'noch gesperrt:'], ['Parallel source versions']],
        ],
        'help_system_status.system_status_status_code_package_source_duplicate' => [
            'de' => [['1.0 und 1.0.0 sind verschiedene Versionen'], []],
            'en' => [['1.0 and 1.0.0 are different versions'], []],
        ],
        'help_system_status.system_status_status_code_package_definition_drift' => [
            'de' => [['mehrere gleichnamige'], []],
            'en' => [['share the name'], []],
        ],
        'help_system_status.system_status_identity_p1' => [
            'de' => [['Außer bei stale_rollout_revision wurde nichts geändert', 'zählen als Warnung'], ['Sie bedeuten immer']],
            'en' => [['Except for stale_rollout_revision, nothing was changed', 'count as a warning'], ['They always mean']],
        ],
        'help_system_status.system_status_identity_9' => [
            'de' => [['Die Mission hat keine WDS-Portgruppe'], []],
            'en' => [['the mission has no WDS port group'], []],
        ],
        'help_system_status.system_status_fix_2_b' => [
            'de' => [['dauerhaft außer Betrieb'], []],
            'en' => [['permanently out of service'], []],
        ],
        'help_system_status.clientphases_step2' => [
            'de' => [['meldet keine Phase ans Portal'], []],
            'en' => [['reports no phase to the portal'], []],
        ],
        'help_system_status.clientphases_step4' => [
            'de' => [['Windows-Laufwerk', 'Zusatz „optional“'], []],
            'en' => [['Windows drive', 'note "optional"'], []],
        ],
        'help_deploy.autostart_run_p1b' => [
            'de' => [['ändert auf dem Host nichts', 'ESXi-Autostart anwenden'], []],
            'en' => [['changes nothing on the host', 'Apply ESXi autostart policy'], []],
        ],
        'help_deploy.autostart_limit_ha' => [
            'de' => [['Ohne aktuellen Befund'], ['schaltet den Autostart dort ab']],
            'en' => [['Without a current finding'], ['ESXi disables autostart there']],
        ],
        'help_deploy.create_progress_p3' => [
            'de' => [['jeden neuen Auftrag für diese VM', 'Startformular'], []],
            'en' => [['every new job for this VM', 'start form'], []],
        ],
        // AU5 replaced the interim "not implemented yet, contact support" step
        // with the release as existing; the interim claim is retired.
        'help_deploy.create_progress_p3_b' => [
            'de' => [['„Als vorhanden freigeben“ erklärt die VM nicht für fertig'], ['noch nicht implementiert']],
            'en' => [['"Release as existing" does not declare the VM finished'], ['not implemented yet']],
        ],
        'help_deploy.create_progress_release_step1' => [
            'de' => [['kein anderer Auftrag der Mission'], []],
            'en' => [['no other job of the mission'], []],
        ],
        'help_deploy.create_progress_release_step2' => [
            'de' => [['VM-Liste vollständig'], []],
            'en' => [['complete VM list'], []],
        ],
        'help_deploy.deploy_uncreated_vm_p1' => [
            'de' => [['uncreated VM(s) skipped'], ['Ergebnis und Protokoll nennen']],
            'en' => [['uncreated VM(s) skipped'], ['The result and log report']],
        ],
        // AU8 (AU7-B7): the sentence on numeric versions fell away when the
        // config.json rules moved to the catalog. It is back in the form the
        // version model AV-R01 to AV-R03 holds: compared part by part as numbers,
        // and only a HIGHER version creates an application ("a changed version
        // can create" was the former claim).
        'help_packages.packages_p1_li1' => [
            'de' => [['Teil für Teil als Zahl', '1.10 ist höher als 1.9', '1.0 gleicht 1.0.0', 'nur eine höhere Version erzeugt'], ['geänderte Version kann']],
            'en' => [['part by part as numbers', '1.10 is higher than 1.9', '1.0 equals 1.0.0', 'only a higher version creates'], ['changed version can']],
        ],
        // HT3 (A01): the field that lets the autoimporter retire older versions,
        // and the cases in which it keeps them.
        'help_packages.packages_p1_li4' => [
            'de' => [['removeOldVersion „true“', 'Paketvorlage', 'gültiger config.json', 'bleibt erhalten', '„Zurückgezogen“'], []],
            'en' => [['removeOldVersion "true"', 'package template', 'valid config.json', 'is kept', '"Retired"'], []],
        ],
        'help_packages.packages_p1_li5' => [
            // AV3: a longer package name is not a candidate and never blocks.
            // AV4: supersedence in both directions, group membership and an
            // unreadable group list block as well.
            'de' => [['wird gar nichts entfernt', 'in MECM', 'eine andere ersetzt', 'von einer anderen ersetzt wird', 'Mitglied einer Gruppe', 'nicht vollständig lesen', 'Rest ohne weiteren Bindestrich', 'längerem Namen', 'bleibt unberührt'], ['trifft auch ein anderes Paket']],
            'en' => [['nothing is removed', 'in MECM', 'supersedes another one', 'is superseded by another one', 'member of a group', 'cannot be read completely', 'a rest without another hyphen', 'longer name', 'stays untouched'], ['also affects another package']],
        ],
        'help_packages.vlans_p1' => [
            'de' => [['nur einen zurückgezogenen Eintrag'], ['kann einen Eintrag nur löschen']],
            'en' => [['only delete a retired entry'], ['only delete an entry']],
        ],
    ];

    /**
     * Help text that quotes the portal: key => quoted portal key and the
     * placeholder values the help shows in the same place.
     *
     * @var array<string, list<string>>
     */
    private const QUOTES = [
        'help_deploy.deploy_blockers_p1' => ['deploy.preparation_checking'],
        'help_deploy.deploy_retry_p1' => ['deploy.retry_blocked_short', 'deploy.retry_fix_configuration', 'deploy.retry'],
        'help_settings.settings_token_p3' => ['logs.eventcode_mecm_report_token_rejected', 'settings.report_token_regenerate'],
        'help_system_status.esxi_inv_p3' => ['common.conn_authz'],
        'help_overview.dashboard_groups_p1' => ['status.finding_short_create_uncertain'],
        'help_missions.status_finding_create_uncertain' => ['status.finding_short_create_uncertain'],
        'help_missions.status_stuck_1' => ['status.finding_short_create_uncertain'],
        'help_packages.packages_portal_reports_states' => ['package_report.state_error', 'package_report.state_no_completion', 'package_report.step_failure_no_completion'],
        'help_stack.stack_a3_p4' => ['help_deploy.deploy_warn_heading'],
        'help_stack.stack_a2_p2' => ['help_deploy.service_heading'],
        'help_deploy.create_progress_release_step2' => ['system_status.inv_refresh_one'],
        'help_settings.ansible_test_hint' => ['help.tab_credentials'],
        'help_settings.settings_backup_encryption' => ['settings.backup_cert_heading'],
        'help_settings.settings_esxi_p1' => ['settings.esxi_ansible_label'],
        'help_settings.settings_deploy_test_stale' => ['help.tab_credentials'],
        'help_settings.settings_retention_p1' => ['help_system_status.logs_heading', 'help.tab_system_status'],
        'help_stack.stack_a12_p1' => ['help_settings.settings_backup_heading', 'help.tab_settings'],
        'help_stack.ops_restore_p1' => ['help_settings.settings_backup_heading', 'help.tab_settings'],
        'help_stack.stack_a6_p6' => ['help_missions.rollout_heading', 'help.tab_missions'],
        'help_deploy.deploy_identity_p3' => ['help_missions.rollout_heading', 'help.tab_missions'],
        'help_missions.badge_rollout' => ['help_missions.rollout_heading'],
        'help_system_status.system_status_status_code_package_config_invalid' => ['help_packages.packages_heading', 'help.tab_packages'],
        'help_system_status.esxi_test_ansible_p1' => ['help.tab_credentials'],
        'help_system_status.directory_p2' => ['help_users.directory_troubleshooting_heading', 'help.tab_users'],
        'help_deploy.deploy_log_window_p2' => ['help_system_status.logs_heading', 'help.tab_system_status'],
        'help_packages.vlans_p3' => ['vlans.th_hosts', 'vlans.th_vlan_id'],
        'help_packages.packages_p1_li4' => ['packages.status_retired'],
        'help_packages.packages_p1_li5' => ['system_status_cards.cause_package_cleanup_failed'],
        'help_users.directory_controller_change' => ['system_status.directory_heading'],
        'help_credentials.ansible_host_identity_b' => ['credentials.host_identity_upgrade_pending'],
        'help_credentials.credentials_ansible' => ['credentials.remote_secret_acknowledge_submit'],
        'help_credentials.credentials_tests_p1_b' => ['system_status.ansible_th_last_mission_job', 'system_status.ansible_heading'],
    ];

    /** Merged on the user's decision: a fact stands in these keys only, every other place refers to them. */
    private const ONE_HOME = [
        'KEEP' => ['help_settings.settings_backup_p4'],
        'pyvmomi' => ['help_credentials.credentials_tests_checks'],
        '*, ?, [' => ['help_packages.packages_p1_li1', 'help_packages.packages_p1_li3'],
    ];

    /**
     * The comparison the catalog states (1.10 above 1.9, 1.0 equal to 1.0.0) is
     * the autoimporter's own: a longer part is the larger number, a missing part
     * counts as 0. If the owner changes its comparison, this fails before the
     * help states an order the autoimporter no longer uses.
     */
    public function testTheVersionComparisonTheHelpStatesIsTheAutoimportersOwn(): void
    {
        $common = (string) file_get_contents(self::ROOT . '/../../Powershell-MECM/mecm/VirtuSphere-Common.ps1');
        self::assertSame(1, preg_match('~function Compare-VsPackageVersion \{(.*?)\n\}~s', $common, $body), 'Compare-VsPackageVersion not found');
        self::assertStringContainsString("else { '0' }", $body[1], 'a missing part must count as 0 (1.0 equals 1.0.0)');
        self::assertStringContainsString('if ($l.Length -lt $r.Length) { return -1 }', $body[1], 'a longer part must be the larger number (1.10 above 1.9)');
        self::assertStringContainsString('^(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*))*$', $common, 'versions are digits and dots without a leading zero');
    }

    public function testEveryCorrectedClauseStandsInBothLocales(): void
    {
        foreach (self::CLAUSES as $key => $locales) {
            foreach (Lang::LOCALES as $locale) {
                self::assertSame([], $this->clauseErrors($this->text($locale, $key), $locales[$locale]), $locale . ' ' . $key);
            }
        }
    }

    public function testEveryClauseIsEffective(): void
    {
        foreach (self::CLAUSES as $key => $locales) {
            foreach (Lang::LOCALES as $locale) {
                [$needed, $retired] = $locales[$locale];
                $text = $this->text($locale, $key);
                foreach ($needed as $needle) {
                    self::assertNotSame([], $this->clauseErrors(str_replace($needle, '', $text), $locales[$locale]), $locale . ' ' . $key . ': ' . $needle);
                }
                foreach ($retired as $needle) {
                    self::assertNotSame([], $this->clauseErrors($text . ' ' . $needle, $locales[$locale]), $locale . ' ' . $key . ': ' . $needle);
                }
            }
        }
    }

    public function testQuotedPortalTextsAreThePortalTexts(): void
    {
        foreach (self::QUOTES as $key => $quoted) {
            foreach (Lang::LOCALES as $locale) {
                foreach ($quoted as $portalKey) {
                    self::assertStringContainsString($this->text($locale, $portalKey), $this->text($locale, $key), $locale . ' ' . $key . ' quotes ' . $portalKey);
                }
            }
        }
    }

    /** User decision 2026-12-01: the help names a finding by the short text of the portal, word for word. */
    public function testFindingsCarryTheShortTextOfThePortal(): void
    {
        foreach (Lang::LOCALES as $locale) {
            foreach (array_keys(VIRTUSPHERE_VM_FINDINGS) as $kind) {
                $short = $this->text($locale, 'status.finding_short_' . $kind);
                self::assertStringStartsWith($short . ': ', $this->text($locale, 'help_missions.status_finding_' . $kind), $locale . ' ' . $kind);
            }
            foreach ([
                'status_finding_job_failed' => ['create_failed', 'job_outcome_unknown'],
                'status_stuck_1' => ['create_uncertain', 'job_failed'],
                'status_stuck_2' => ['mecm_pending'],
                'status_stuck_2_b' => ['mecm_pending_overdue'],
                'status_stuck_3' => ['pxe_unwatched', 'os_install_watching', 'os_install_overdue'],
                'status_stuck_4' => ['client_phase_failed', 'client_phase_unconfirmed', 'powered_off'],
            ] as $key => $kinds) {
                foreach ($kinds as $kind) {
                    $short = $this->text($locale, 'status.finding_short_' . $kind);
                    $quoted = $locale === 'de' ? '„' . $short . '“' : '"' . $short . '"';
                    self::assertStringContainsString($quoted, $this->text($locale, 'help_missions.' . $key), $locale . ' ' . $key . ' ' . $kind);
                }
            }
        }
    }

    public function testAMergedFactHasOneHome(): void
    {
        foreach (Lang::LOCALES as $locale) {
            foreach (self::ONE_HOME as $needle => $home) {
                $found = [];
                foreach (glob(self::ROOT . '/lang/' . $locale . '/help_*.php') ?: [] as $path) {
                    foreach ((array) require $path as $key => $text) {
                        if (str_contains((string) $text, $needle)) {
                            $found[] = basename($path, '.php') . '.' . $key;
                        }
                    }
                }
                self::assertSame($home, $found, $locale . ' ' . $needle);
            }
        }
    }

    public function testNoEnglishHelpTextUsesTheRetiredFindingName(): void
    {
        $seen = 0;
        foreach (glob(self::ROOT . '/lang/en/help_*.php') ?: [] as $path) {
            foreach ((array) require $path as $key => $text) {
                $seen++;
                self::assertStringNotContainsString('Create unresolved', (string) $text, basename($path) . ' ' . $key);
            }
        }
        self::assertGreaterThan(200, $seen, 'zero-match');
    }

    public function testTheConnectionListNamesTheDirectoryPathAndItsPort(): void
    {
        foreach (Lang::LOCALES as $locale) {
            $text = $this->text($locale, 'help_stack.stack_a9_li8');
            self::assertStringContainsString('LDAPS', $text, $locale);
            self::assertStringContainsString((string) VIRTUSPHERE_DIRECTORY_DEFAULT_PORT, $text, $locale);
        }
    }

    public function testTheCredentialLinkIsOnlyRenderedForRolesThatCanOpenIt(): void
    {
        $page = (string) file_get_contents(self::ROOT . '/portal/credentials.php');
        $partial = (string) file_get_contents(self::ROOT . '/lib/help/overview.php');
        self::assertStringContainsString("can('credentials.manage'", $page);
        self::assertMatchesRegularExpression(
            "/if \\(can\\('credentials\\.manage'\\)\\): \\?> <a href=\"credentials\\.php\">/",
            $partial,
            'a user without the permission must not get a link into a refused page'
        );
        self::assertSame(1, substr_count($partial, 'href="credentials.php"'));
    }

    public function testTheDirectoryStepsImportBeforeTheyEnable(): void
    {
        $partial = (string) file_get_contents(self::ROOT . '/lib/help/users.php');
        self::assertSame(4, preg_match_all("/help_users\\.directory_step_([a-z]+)'/", $partial, $matches));
        self::assertSame(['config', 'controller', 'import', 'enable'], $matches[1]);
    }

    public function testTheAppKeyStepsAreRenderedAsAList(): void
    {
        $partial = (string) file_get_contents(self::ROOT . '/lib/help/stack.php');
        self::assertStringContainsString("Lang::countNumbered('help_stack.app_key_step')", $partial);
        $count = Lang::countNumbered('help_stack.app_key_step', Lang::DEFAULT_LOCALE);
        self::assertGreaterThan(5, $count);
        foreach (Lang::LOCALES as $locale) {
            self::assertSame($count, Lang::countNumbered('help_stack.app_key_step', $locale), $locale);
            // The old key file goes last, after the new backup.
            self::assertMatchesRegularExpression('/Backup.*(vernichten|destroy)|backup.*destroy/', $this->text($locale, 'help_stack.app_key_step' . $count), $locale);
        }
    }

    /**
     * The help partial cannot load the rotation command, so it repeats the age
     * the command accepts for the backup; the two must stay equal (HT2).
     */
    public function testTheBackupAgeTheHelpStatesIsTheOneOfTheRotationCommand(): void
    {
        $command = (string) file_get_contents(self::ROOT . '/lib/app_key_rotate.php');
        self::assertSame(1, preg_match('/^const VIRTUSPHERE_APP_KEY_ROTATE_BACKUP_MAX_AGE_SECONDS = (\d+);/m', $command, $limit));
        $partial = (string) file_get_contents(self::ROOT . '/lib/help/stack.php');
        self::assertSame(1, preg_match('/^\$appKeyBackupMaxAgeHours = (\d+);/m', $partial, $stated));
        self::assertSame((int) $limit[1], (int) $stated[1] * 3600);
        foreach (Lang::LOCALES as $locale) {
            self::assertStringContainsString(':hours', $this->text($locale, 'help_stack.app_key_step2'), $locale);
        }
    }

    /**
     * Part 3: instructions are numbered steps, enumerations are lists. The
     * partial loops over the catalog, so a step cannot stay unrendered.
     */
    public function testInstructionsAreRenderedAsLists(): void
    {
        foreach ([
            ['deploy', 'help_deploy.deploy_warn_block', 'ul', 4],
            ['deploy', 'help_deploy.deploy_identity_fix', 'ol', 3],
            ['deploy', 'help_deploy.create_progress_release_step', 'ol', 4],
            ['missions', 'help_missions.transfer_block', 'ul', 6],
            ['missions', 'help_missions.rollout_step', 'ol', 4],
            ['credentials', 'help_credentials.ansible_host_identity_step', 'ol', 4],
            ['credentials', 'help_credentials.credentials_trust_step', 'ol', 4],
            ['settings', 'help_settings.settings_backup_state', 'ul', 4],
            ['system_status', 'help_system_status.system_status_fix_1_step', 'ol', 3],
        ] as [$panel, $prefix, $tag, $steps]) {
            $partial = (string) file_get_contents(self::ROOT . '/lib/help/' . $panel . '.php');
            // HT1: an item that names another help section is written by
            // help_linked_text(), which escapes like h(__t()).
            self::assertMatchesRegularExpression(
                '~<' . $tag . '>\s*<\?php for \(\$(\w+) = 1, \$(\w+) = Lang::countNumbered\(\'' . preg_quote($prefix, '~') . '\'\); \$\1 <= \$\2; \$\1\+\+\): \?>\s*<li><\?php echo (?:h\(__t|help_linked_text)\(\'' . preg_quote($prefix, '~') . '\' \. \$\1\b~',
                $partial,
                $prefix
            );
            foreach (Lang::LOCALES as $locale) {
                self::assertSame($steps, Lang::countNumbered($prefix, $locale), $locale . ' ' . $prefix);
            }
        }
    }

    public function testTheSupervisorLimitsComeFromTheirOwner(): void
    {
        $partial = (string) file_get_contents(self::ROOT . '/lib/help/deploy.php');
        foreach ([
            'max' => 'VIRTUSPHERE_SUPERVISOR_RESTART_WINDOW_MAX',
            'window' => 'intdiv(VIRTUSPHERE_SUPERVISOR_RESTART_WINDOW_SECONDS, 60)',
            'backoff' => 'intdiv(VIRTUSPHERE_SUPERVISOR_BACKOFF_MAX_SECONDS, 60)',
        ] as $placeholder => $owner) {
            self::assertStringContainsString("'" . $placeholder . "' => " . $owner . ',', $partial);
            foreach (Lang::LOCALES as $locale) {
                self::assertStringContainsString(':' . $placeholder, $this->text($locale, 'help_deploy.service_supervisor_p4'), $locale);
            }
        }
    }

    /**
     * HT3: the figures the second pass added are passed from their owners, and
     * both catalogs use the placeholder instead of a typed number.
     */
    public function testTheFiguresOfTheSecondPassComeFromTheirOwner(): void
    {
        foreach ([
            ['overview', 'help_overview.glossary_stagger', [
                'min' => 'VIRTUSPHERE_DEPLOY_STAGGER_MIN',
                'max' => 'VIRTUSPHERE_DEPLOY_STAGGER_MAX',
            ]],
            ['missions', 'help_missions.transfer_p4', ['prefix' => 'VIRTUSPHERE_TEMPLATE_PREFIX']],
            ['users', 'help_users.directory_troubleshooting_session', [
                'recheck' => 'intdiv(VIRTUSPHERE_DIRECTORY_SESSION_RECHECK_SECONDS, 60)',
                'grace' => 'intdiv(VIRTUSPHERE_DIRECTORY_SESSION_GRACE_SECONDS, 60)',
            ]],
            ['deploy', 'help_deploy.deploy_powercycle_wait_p1', [
                'default' => 'VIRTUSPHERE_POWERCYCLE_WAIT_DEFAULT',
                'min' => 'VIRTUSPHERE_POWERCYCLE_WAIT_MIN',
                'max' => 'VIRTUSPHERE_POWERCYCLE_WAIT_MAX',
            ]],
            // HT4 (C07, C23, C24).
            ['system_status', 'help_system_status.system_status_status_danger', [
                'multiplier' => 'VIRTUSPHERE_HEARTBEAT_DANGER_MULTIPLIER',
                'minutes' => 'intdiv(VIRTUSPHERE_HEARTBEAT_DANGER_FLOOR_SECONDS, 60)',
            ]],
            ['system_status', 'help_system_status.host_p3', [
                'grace_hours' => 'intdiv(VIRTUSPHERE_BACKUP_GRACE_SECONDS, 3600)',
                'disk_pct' => 'VIRTUSPHERE_BACKUP_DISK_LOW_PCT',
            ]],
            ['system_status', 'help_system_status.esxi_inv_p2', [
                'min' => 'intdiv(VIRTUSPHERE_ESXI_INVENTORY_HOST_ERROR_RETRY_SECONDS, 60)',
                'max' => 'intdiv(VIRTUSPHERE_ESXI_INVENTORY_HOST_ERROR_RETRY_SECONDS + VIRTUSPHERE_ESXI_INVENTORY_SCHEDULE_CHECK_SECONDS, 60)',
            ]],
        ] as [$panel, $key, $owners]) {
            $partial = (string) file_get_contents(self::ROOT . '/lib/help/' . $panel . '.php');
            self::assertStringContainsString($key, $partial);
            foreach ($owners as $placeholder => $owner) {
                self::assertStringContainsString("'" . $placeholder . "' => " . $owner, $partial, $key);
                foreach (Lang::LOCALES as $locale) {
                    self::assertStringContainsString(':' . $placeholder, $this->text($locale, $key), $locale . ' ' . $key);
                }
            }
        }
    }

    /** HT4 (C24): the two places that stated "a few minutes" name the waits of the code. */
    public function testTheHelpNamesTheWaitsBeforeARecheck(): void
    {
        $partial = (string) file_get_contents(self::ROOT . '/lib/help/system_status.php');
        self::assertStringContainsString('help_esxi_cause_table($hostErrorRetry)', $partial);
        self::assertStringContainsString("__t('help_system_status.system_status_identity_p1', ['minutes' => \$deviceRecheckMinutes])", $partial);
        self::assertSame(1, preg_match('/^\$deviceRecheckMinutes = (\d+);/m', $partial, $minutes));
        $script = (string) file_get_contents(self::ROOT . '/../../Powershell-MECM/mecm/mecm_new-device-sync.ps1');
        self::assertSame(1, preg_match('/^\$script:VsDeviceRecheckSeconds = (\d+)\r?$/m', $script, $seconds));
        self::assertSame((int) $seconds[1], (int) $minutes[1] * 60);

        foreach (Lang::LOCALES as $locale) {
            foreach (['esxi_cause_fix_host_error' => [':min', ':max'], 'system_status_identity_p1' => [':minutes']] as $key => $placeholders) {
                foreach ($placeholders as $placeholder) {
                    self::assertStringContainsString($placeholder, $this->text($locale, 'help_system_status.' . $key), $locale . ' ' . $key);
                }
            }
        }
    }

    /** HT4 (D23): the default number of backups kept is the one the script sets. */
    public function testTheBackupCountTheHelpStatesIsTheOneOfTheScript(): void
    {
        $partial = (string) file_get_contents(self::ROOT . '/lib/help/settings.php');
        self::assertStringContainsString("__t('help_settings.settings_backup_p4', ['keep' => \$backupKeepDefault])", $partial);
        self::assertSame(1, preg_match('/^\$backupKeepDefault = (\d+);/m', $partial, $stated));
        $script = (string) file_get_contents(self::ROOT . '/../../scripts/backup.sh');
        self::assertSame(1, preg_match('/^KEEP=(\d+)\r?$/m', $script, $owner));
        self::assertSame((int) $owner[1], (int) $stated[1]);
        foreach (Lang::LOCALES as $locale) {
            self::assertStringContainsString(':keep', $this->text($locale, 'help_settings.settings_backup_p4'), $locale);
        }
    }

    /** The help says the template sets removeOldVersion; the template is the owner. */
    public function testThePackageTemplateSetsRemoveOldVersionAsTheHelpSays(): void
    {
        $template = json_decode((string) file_get_contents(self::ROOT . '/../../Powershell-MECM/Package_Vorlage/config.json'), true, 8, JSON_THROW_ON_ERROR);
        self::assertSame('true', $template['removeOldVersion'] ?? null);
    }

    /** Cut on the user's decision: no catalog key and no partial brings a removed block back. */
    public function testRemovedBlocksStayRemoved(): void
    {
        foreach ([
            'overview' => ['unsaved_p2', 'unsaved_p3'],
            'missions' => ['work_context_p2', 'work_context_p3'],
            'stack' => ['stack_q14', 'stack_a14_p1', 'stack_a14_p2', 'glossary_async_job', 'glossary_start_intent', 'glossary_best_effort', 'glossary_name_semantics'],
            'deploy' => ['service_supervisor_p3'],
            'packages' => ['packages_p1b_b'],
            'system_status' => ['mecmfolders_p2'],
        ] as $module => $keys) {
            $partial = (string) file_get_contents(self::ROOT . '/lib/help/' . $module . '.php');
            foreach ($keys as $key) {
                self::assertStringNotContainsString('help_' . $module . '.' . $key . "'", $partial);
                foreach (Lang::LOCALES as $locale) {
                    $catalog = require self::ROOT . '/lang/' . $locale . '/help_' . $module . '.php';
                    self::assertArrayNotHasKey($key, $catalog, $locale);
                }
            }
        }
    }

    /** The help leaves these details to the operations docs: the reference and its target heading both exist. */
    public function testShortenedBlocksReferToAnExistingSection(): void
    {
        foreach ([
            'help_deploy.service_supervisor_p5' => ['deploy-chain.md', '## Wie der Bereitstellungsdienst beendet und neu gestartet wird'],
            'help_packages.packages_p1_c' => ['mecm-scheduled-tasks.md', '## Package Import (Autoimporter)'],
            'help_system_status.clientphases_p4_b' => ['client-flows.md', '## Clientlog'],
        ] as $key => [$document, $heading]) {
            $content = (string) file_get_contents(self::ROOT . '/../../docs/operations/' . $document);
            self::assertStringContainsString("\n" . $heading . "\n", str_replace("\r\n", "\n", $content), $key);
            foreach (Lang::LOCALES as $locale) {
                self::assertStringContainsString('docs/operations/' . $document, $this->text($locale, $key), $locale . ' ' . $key);
            }
        }
    }

    public function testEveryRunResultCategoryIsExplained(): void
    {
        $partial = (string) file_get_contents(self::ROOT . '/lib/help/system_status.php');
        self::assertStringContainsString('foreach (VIRTUSPHERE_RUN_SYNC_ERROR_CATEGORIES as $runCategory)', $partial);
        self::assertContains(VIRTUSPHERE_RUN_ERROR_JOURNAL_BLOCKED, VIRTUSPHERE_RUN_SYNC_ERROR_CATEGORIES);
        foreach (VIRTUSPHERE_RUN_SYNC_ERROR_CATEGORIES as $category) {
            foreach (Lang::LOCALES as $locale) {
                self::assertNotSame('', $this->text($locale, 'system_status.err_' . $category));
                self::assertGreaterThan(60, strlen($this->text($locale, 'help_system_status.system_status_run_' . $category)), $locale . ' ' . $category);
            }
        }
        foreach (Lang::LOCALES as $locale) {
            $journal = $this->text($locale, 'help_system_status.system_status_run_journal_blocked');
            foreach (['membership-journal.json', '.quarantine.', 'ResourceID'] as $needle) {
                self::assertStringContainsString($needle, $journal, $locale);
            }
        }
    }

    public function testTheSignInLocksStateTheirLimitsFromTheirOwner(): void
    {
        $partial = (string) file_get_contents(self::ROOT . '/lib/help/users.php');
        foreach (['usersmgmt_safety_3' => 'VIRTUSPHERE_LOGIN_USER_FAILURE_LIMIT', 'usersmgmt_safety_3_d' => 'VIRTUSPHERE_LOGIN_IP_FAILURE_LIMIT'] as $key => $constant) {
            self::assertTrue(defined($constant));
            self::assertStringContainsString("help_users." . $key . "', ['limit' => " . $constant . ',', $partial);
            foreach (Lang::LOCALES as $locale) {
                self::assertStringContainsString(':limit', $this->text($locale, 'help_users.' . $key), $locale);
            }
        }
    }

    /**
     * health-matrix.spec.js reads the rendered page for PHP error markers. A
     * text with such a marker is red there although PHP reported nothing
     * (settings_backup_state3 began with "Warning:"). The list is the spec's own.
     */
    public function testNoCatalogOrHelpPartialCarriesAPhpErrorMarker(): void
    {
        $markers = $this->phpErrorMarkers();
        $checked = 0;
        $partials = 0;
        $hits = [];
        $scan = static function (string $where, string $text) use ($markers, &$hits): void {
            foreach ($markers as $marker) {
                if (str_contains($text, $marker)) {
                    $hits[] = $where . ': ' . $marker;
                }
            }
        };
        foreach (Lang::LOCALES as $locale) {
            foreach (glob(self::ROOT . '/lang/' . $locale . '/*.php') ?: [] as $path) {
                foreach ((array) require $path as $key => $text) {
                    $checked++;
                    $scan($locale . '/' . basename($path) . ' ' . $key, (string) $text);
                }
            }
        }
        // Text between the PHP blocks and literals, where a label and its colon could meet.
        foreach (glob(self::ROOT . '/lib/help/*.php') ?: [] as $path) {
            $partials++;
            foreach (token_get_all((string) file_get_contents($path)) as $token) {
                if (is_array($token) && in_array($token[0], [T_INLINE_HTML, T_CONSTANT_ENCAPSED_STRING, T_ENCAPSED_AND_WHITESPACE], true)) {
                    $scan(basename($path) . ':' . $token[2], $token[1]);
                }
            }
        }
        self::assertSame([], $hits);
        self::assertGreaterThan(1000, $checked, 'zero-match');
        self::assertGreaterThan(8, $partials, 'zero-match');
    }

    /** @return list<string> */
    private function phpErrorMarkers(): array
    {
        $spec = (string) file_get_contents(self::ROOT . '/../../tests/e2e/specs/health-matrix.spec.js');
        self::assertSame(1, preg_match('/const PHP_ERROR_MARKERS = \[(.*?)\];/s', $spec, $list), 'the spec names its markers');
        $count = preg_match_all("/^\s*'([^']+)',\s*$/m", $list[1], $found);
        self::assertSame(substr_count($list[1], ','), $count, 'every marker is read');
        self::assertContains('Warning:', $found[1]);

        return $found[1];
    }

    public function testHelpCatalogsKeepTheArrowSpacing(): void
    {
        $seen = 0;
        foreach (Lang::LOCALES as $locale) {
            foreach (glob(self::ROOT . '/lang/' . $locale . '/help*.php') ?: [] as $path) {
                $seen++;
                self::assertDoesNotMatchRegularExpression("/=>'/", (string) file_get_contents($path), $path);
            }
        }
        self::assertGreaterThan(10, $seen, 'zero-match');
    }

    /**
     * @param array{0: list<string>, 1: list<string>} $clauses
     * @return list<string>
     */
    private function clauseErrors(string $text, array $clauses): array
    {
        $errors = [];
        foreach ($clauses[0] as $needle) {
            if (!str_contains($text, $needle)) {
                $errors[] = 'missing: ' . $needle;
            }
        }
        foreach ($clauses[1] as $needle) {
            if (str_contains($text, $needle)) {
                $errors[] = 'retired wording: ' . $needle;
            }
        }

        return $errors;
    }

    private function text(string $locale, string $key): string
    {
        [$module, $name] = explode('.', $key, 2);
        $catalog = require self::ROOT . '/lang/' . $locale . '/' . $module . '.php';
        self::assertIsArray($catalog);
        self::assertArrayHasKey($name, $catalog, $locale . ' ' . $key);

        return (string) $catalog[$name];
    }
}
