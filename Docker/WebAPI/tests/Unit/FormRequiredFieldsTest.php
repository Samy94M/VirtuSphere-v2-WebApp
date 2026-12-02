<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/repo/credentials.php';
require_once dirname(__DIR__, 2) . '/lib/repo/missions.php';
require_once dirname(__DIR__, 2) . '/lib/request.php';
require_once dirname(__DIR__, 2) . '/lib/vm_edit_form.php';
require_once dirname(__DIR__, 2) . '/lib/vm_network_contract.php';
require_once dirname(__DIR__, 2) . '/lib/settings_allowlist_actions.php';
require_once dirname(__DIR__, 2) . '/lib/settings_actions.php';
require_once dirname(__DIR__, 2) . '/lib/crypto.php';
require_once dirname(__DIR__, 2) . '/lib/directory_service.php';
require_once dirname(__DIR__, 2) . '/lib/users_directory_admin.php';
require_once dirname(__DIR__, 2) . '/lib/deploy_blockers.php';
require_once dirname(__DIR__, 2) . '/lib/deploy_recovery_actions.php';
require_once dirname(__DIR__, 2) . '/lib/mission_import_portal.php';
require_once dirname(__DIR__, 2) . '/lib/system_status_page.php';
require_once dirname(__DIR__, 2) . '/lib/repo/credential_host_identity.php';
require_once dirname(__DIR__, 2) . '/lib/mission_details_page.php';

/**
 * R5/G32: the required mark follows the server rule. Every form below goes
 * EMPTY through its real validation, and the fields that come back must be
 * exactly the ones VIRTUSPHERE_FORM_REQUIRED_FIELDS names. The user forms read
 * the password policy from the database and live in
 * tests/Integration/FormRequiredUserFieldsTest.php.
 */
final class FormRequiredFieldsTest extends TestCase
{
    private const ROOT = __DIR__ . '/../..';

    protected function tearDown(): void
    {
        $_POST = [];
        unset($_SESSION['_form_state'], $_SESSION['_flash']);
    }

    /** @return list<string> the fields a refused payload names, sorted */
    private static function refused(callable $validate): array
    {
        try {
            $validate();
        } catch (ValidationException $exception) {
            $fields = array_keys($exception->errors());
            sort($fields);

            return $fields;
        }

        return [];
    }

    /** @return list<string> */
    private static function listed(string $form): array
    {
        $fields = VIRTUSPHERE_FORM_REQUIRED_FIELDS[$form];
        sort($fields);

        return $fields;
    }

    /** A connection that fails the test when a rule reaches it: these refusals come before any query. */
    private function unusedDatabase(): mysqli
    {
        $db = $this->createMock(mysqli::class);
        $db->expects(self::never())->method('prepare');
        $db->expects(self::never())->method('query');

        return $db;
    }

    public function testTheVmEditorMarksExactlyWhatTheServerRefusesEmpty(): void
    {
        $empty = array_fill_keys([
            'vm_name', 'vm_hostname', 'vm_domain', 'vm_os', 'vm_datastore', 'vm_datacenter',
            'vm_guest_id', 'vm_creator', 'vm_notes', 'vm_disk',
        ], '');
        $db = $this->unusedDatabase();
        $refused = [
            ...self::refused(static fn () => repo_validate_vm_payload($db, 1, $empty)),
            ...self::refused(static fn () => vm_edit_ram_from_post(['vm_ram' => '', 'vm_ram_unit' => 'mb'])),
            ...self::refused(static fn () => vm_edit_cpu_from_post(['vm_cpu' => ''])),
        ];
        // The port group is a rule of the whole bundle, not of one payload field.
        $issues = vm_network_issues_for_interfaces([['id' => 1, 'vlan' => '']], 1, 1, 'vm');
        self::assertSame([VIRTUSPHERE_VM_NETWORK_EMPTY], array_column($issues, 'code'));
        $refused[] = 'interface_vlan';
        // The disk size is refused at its row; the registry names the control.
        $disk = ['disk_name' => '', 'disk_size' => '', 'disk_type' => VIRTUSPHERE_VM_DEFAULTS['disk_type']];
        foreach (self::refused(static fn () => vm_parse_disks([$disk])) as $field) {
            $refused[] = str_replace('disks.0.', '', $field);
        }
        sort($refused);

        self::assertSame(self::listed('vm_edit'), $refused);
    }

    public function testAnEmptyDhcpAdapterAndDiskRowRefuseNoOtherField(): void
    {
        $adapter = array_fill_keys(['ip', 'subnet', 'gateway', 'dns1', 'dns2', 'vlan', 'mode', 'type', 'mac'], '');
        self::assertSame([], self::refused(static fn () => repo_validate_interfaces([$adapter])));
        // The repository keeps its default for a caller that sends no size; the editor refuses first.
        self::assertSame([], self::refused(static fn () => repo_validate_disks([['disk_name' => '', 'disk_size' => '', 'disk_type' => '']])));
    }

    /** @return iterable<string, array{string, bool, bool}> */
    public static function missionForms(): iterable
    {
        yield 'create' => ['mission_create', true, false];
        yield 'update of a mission' => ['mission_update', false, true];
        yield 'update of a template' => ['mission_update_template', false, false];
    }

    #[DataProvider('missionForms')]
    public function testTheMissionFormsMarkExactlyWhatTheServerRefusesEmpty(string $form, bool $create, bool $requireLocation): void
    {
        $payload = $create
            ? ['mission_name' => '']
            : array_fill_keys(['mission_name', 'wds_vlan', 'hypervisor_datastorage', 'hypervisor_datacenter', 'domain', 'mission_notes'], '');
        $db = $this->unusedDatabase();

        self::assertSame(
            self::listed($form),
            self::refused(static fn () => repo_validate_mission_values($db, $payload, 0, $create, $requireLocation))
        );
    }

    public function testTheCopyFormsHaveOneFieldAndTheServerRefusesItEmpty(): void
    {
        // Both copies validate their name as mission_name with requireName and
        // report any refusal at their single input (portal/mission_details.php).
        $db = $this->unusedDatabase();
        self::assertSame(['mission_name'], self::refused(static fn () => repo_validate_mission_values($db, ['mission_name' => ''], 0, true)));
        self::assertSame(['target_mission_name'], VIRTUSPHERE_FORM_REQUIRED_FIELDS['mission_clone']);
        self::assertSame(['target_template_name'], VIRTUSPHERE_FORM_REQUIRED_FIELDS['mission_save_template']);
        $page = (string) file_get_contents(self::ROOT . '/portal/mission_details.php');
        self::assertStringContainsString('mission_details_remember_refusal($_POST, $exception);', $page);
        foreach (['clone_template' => ['clone', 'target_mission_name'], 'save_as_template' => ['save_template', 'target_template_name']] as $action => [$form, $field]) {
            mission_details_remember_refusal(['action' => $action], new ValidationException(['mission_name' => 'taken', 'domain' => 'no fqdn'], 'taken'));
            self::assertSame([$field => 'taken', 'domain' => 'no fqdn'], $_SESSION['_form_state'][$form]['errors'], 'every refusal of the copy is kept, the name at its input');
        }
    }

    public function testTheCredentialFormsMarkExactlyWhatTheServerRefusesEmpty(): void
    {
        $empty = array_fill_keys(['type', 'name', 'host', 'port', 'username', 'esxi_cert_kind', 'esxi_certificate_pem'], '');
        $db = $this->unusedDatabase();

        self::assertSame(self::listed('credential_create'), self::refused(static fn () => credential_validate_payload($db, $empty, '', true)));
        self::assertSame(self::listed('credential_update'), self::refused(static fn () => credential_validate_payload($db, $empty, '', false, 7)));
    }

    public function testTheAllowlistFormMarksExactlyWhatTheServerRefusesEmpty(): void
    {
        $_POST = ['ip_address' => '', 'role' => '', 'description' => ''];
        settings_allowlist_handle_action($this->unusedDatabase(), ['id' => 1], 'allow_create');
        $fields = array_keys((array) ($_SESSION['_form_state']['allowlist']['errors'] ?? []));
        sort($fields);

        self::assertSame(self::listed('allowlist'), $fields);
    }

    public function testTheDirectoryFormsMarkExactlyWhatTheServerRefusesEmpty(): void
    {
        self::assertSame(self::listed('directory_config_create'), self::refused(static fn () => directory_config_candidate([], null)));
        // The rest of the update form needs a saved row (FormRequiredUserFieldsTest).
        self::assertSame(['directory_search'], self::refused(fn () => directory_search_users($this->unusedDatabase(), '')));
        self::assertSame(['directory_search'], VIRTUSPHERE_FORM_REQUIRED_FIELDS['directory_search']);
    }

    public function testTheSettingsFormsMarkExactlyWhatTheServerRefusesEmpty(): void
    {
        // settings_handle_post() ends the request, so each rule is checked at the
        // value the handler reads from an empty field, and the handler is pinned
        // to that reading.
        $handler = (string) file_get_contents(self::ROOT . '/lib/settings_actions.php');

        self::assertLessThan(VIRTUSPHERE_PACKAGE_RETIRE_THRESHOLD_MIN, request_int(['retire_threshold' => ''], 'retire_threshold'));
        self::assertStringContainsString("\$threshold = request_int(\$_POST, 'retire_threshold');\n        if (\$threshold < VIRTUSPHERE_PACKAGE_RETIRE_THRESHOLD_MIN ", $handler);
        self::assertSame(['retire_threshold'], self::listed('settings_retire'));

        self::assertStringContainsString("\$hours = preg_match('/^[0-9]+$/', \$hoursRaw) === 1 ? (int) \$hoursRaw : -1;", $handler);
        self::assertStringContainsString('if ($hours < VIRTUSPHERE_ESXI_INVENTORY_INTERVAL_HOURS_MIN ', $handler);
        self::assertGreaterThan(-1, VIRTUSPHERE_ESXI_INVENTORY_INTERVAL_HOURS_MIN);
        self::assertStringContainsString("\$selection = preg_match('/^[0-9]+$/', \$selectionRaw) === 1 ? (int) \$selectionRaw : 0;", $handler);
        self::assertStringContainsString('if ($selection <= 0 || !in_array($selection, $validIds, true)) {', $handler);
        self::assertSame(['esxi_inventory_ansible_credential_id', 'esxi_inventory_interval_hours'], self::listed('settings_esxi'));

        self::assertNull(ansible_test_parse_interval(''));
        self::assertStringContainsString("ansible_test_parse_interval(request_trimmed(\$_POST, 'ansible_test_interval_hours'));", $handler);
        self::assertSame(['ansible_test_interval_hours'], self::listed('settings_ansible_test'));

        self::assertStringContainsString("ansible_normalize_api_base_url(request_string(\$_POST, 'api_base_url'));", $handler);
        self::assertSame(['api_base_url'], self::listed('settings_api'));
        $this->expectException(InvalidArgumentException::class);
        ansible_normalize_api_base_url('');
    }

    public function testTheMissionImportFormsMarkExactlyWhatTheServerRefusesEmpty(): void
    {
        self::assertNotNull(mission_import_upload_rejection(null), 'an upload without a file is refused');
        self::assertNotNull(mission_import_upload_rejection(['error' => UPLOAD_ERR_NO_FILE, 'name' => '', 'tmp_name' => '', 'size' => 0]));
        self::assertSame(['import_file'], self::listed('mission_import_upload'));
        // The confirm form's name is refused through the report; its database
        // case is tests/Integration/MissionTransferRoundTripTest.php.
        self::assertStringContainsString("if (\$newName === '' || ", (string) file_get_contents(self::ROOT . '/lib/mission_transfer_import.php'));
        self::assertSame(['mission_name'], self::listed('mission_import_confirm'));
    }

    public function testTheDeployFormMarksExactlyWhatTheServerRefusesEmpty(): void
    {
        $empty = array_fill_keys(['mission_id', 'credential_esxi_id', 'credential_ansible_id', 'powercycle_wait', 'start_wait', 'scheduled_at', 'stagger_minutes'], '');
        $refused = [];
        try {
            deploy_queue_normalize_input($empty + ['mode' => '']);
        } catch (InvalidArgumentException) {
            $refused[] = 'mode';
        }
        $input = deploy_queue_normalize_input($empty);
        self::assertContains('mission_selection', array_column(deploy_queue_base_blockers(true, true, true, true, '', $input['mission_id'] > 0, null, [], []), 'code'));
        $refused[] = 'mission_id';
        $blockers = (string) file_get_contents(self::ROOT . '/lib/deploy_blockers.php');
        foreach (['credential_esxi_id' => 'esxi_selection', 'credential_ansible_id' => 'ansible_selection'] as $field => $code) {
            self::assertSame(0, $input[$field]);
            self::assertMatchesRegularExpression('/\$state\[\'' . $field . '\'\] <= 0\) \{\s+\$blockers\[\] = deploy_selection_blocker\(\'' . $code . '\'/', $blockers);
            $refused[] = $field;
        }
        sort($refused);

        self::assertSame(self::listed('deploy_queue'), $refused);
    }

    public function testTheVlanReassignFormMarksExactlyWhatTheServerRefusesEmpty(): void
    {
        $refused = array_keys(system_status_validate_vlan_reassign('', '', ['VM Network']));
        sort($refused);

        self::assertSame(self::listed('vlan_reassign'), $refused);
    }

    public function testTheHostIdentityFormMarksExactlyWhatTheServerRefusesEmpty(): void
    {
        $db = $this->unusedDatabase();

        // The key type is refused only beside a fingerprint that does not carry it.
        self::assertSame(self::listed('host_identity'), self::refused(static fn () => repo_confirm_ansible_host_identity($db, 7, 1, '', '', '', 1)));
    }

    public function testTheRecoveryFormsMarkExactlyWhatTheServerRefusesEmpty(): void
    {
        $db = $this->unusedDatabase();
        $admin = ['id' => 1, 'role' => VIRTUSPHERE_ROLE_ADMIN];

        $_POST = ['position' => '1', 'reason' => '', 'reference' => ''];
        $refused = [
            ...self::refused(static fn () => deploy_handle_create_unit_release($db, $admin, 5, 'deploy_log.php?id=5')),
            ...self::refused(static fn () => repo_deploy_create_release_unit($db, 5, 1, 1, '', null)),
        ];
        sort($refused);
        self::assertSame(self::listed('create_release'), $refused);

        // AU5: the release as existing refuses reason and Recent Tasks before it
        // touches the database; the binding statement is refused exactly where
        // the lock decides case `new`, by the same function.
        $_POST = ['position' => '1', 'reason' => '', 'reference' => ''];
        $refused = self::refused(static fn () => deploy_handle_create_unit_release_existing($db, $admin, 5, 'deploy_log.php?id=5'));
        self::assertSame(self::listed('create_release_existing'), $refused);
        $refused = array_keys(deploy_create_release_existing_missing(VIRTUSPHERE_CREATE_RELEASE_EXISTING_CASE_NEW, '', false, false));
        sort($refused);
        self::assertSame(self::listed('create_release_existing_new'), $refused);
        self::assertSame(
            self::listed('create_release_existing'),
            array_values(array_diff(self::listed('create_release_existing_new'), ['own_vm_checked']))
        );

        $refused = self::refused(static fn () => repo_deploy_record_external_review($db, 5, null, 1, VIRTUSPHERE_RECOVERY_RESOLUTION_CODES[0], ''));
        try {
            repo_deploy_record_external_review($db, 5, null, 1, '', 'checked');
        } catch (InvalidArgumentException) {
            $refused[] = 'resolution_code';
        }
        sort($refused);
        self::assertSame(self::listed('recovery_document'), $refused);
    }

    public function testEveryListedFieldIsMarkedAtItsControlAndOnlyThroughTheHelper(): void
    {
        $sources = [];
        $iterator = new RecursiveIteratorIterator(new RecursiveDirectoryIterator(self::ROOT . '/lib', FilesystemIterator::SKIP_DOTS));
        foreach ($iterator as $file) {
            if ($file instanceof SplFileInfo && $file->getExtension() === 'php' && $file->getFilename() !== 'form_required.php') {
                $sources[] = (string) file_get_contents($file->getPathname());
            }
        }
        foreach ((array) glob(self::ROOT . '/portal/*.php') as $path) {
            $sources[] = (string) file_get_contents((string) $path);
        }
        $all = implode("\n", $sources);
        self::assertStringNotContainsString('aria-required', $all, 'the mark comes from form_required_attr()');

        preg_match_all('/form_required_attr\((\'[a-z_]+\'|\$requiredForm|\$directoryForm), \'([a-z_]+)\'\)/', $all, $calls, PREG_SET_ORDER);
        $marked = [];
        foreach ($calls as $call) {
            // The mission settings form serves a mission and a template, the AD form a new and a saved configuration.
            $forms = match ($call[1]) {
                '$requiredForm' => ['mission_update', 'mission_update_template'],
                '$directoryForm' => ['directory_config_create', 'directory_config_update'],
                default => [trim($call[1], "'")],
            };
            foreach ($forms as $form) {
                if (form_required_attr($form, $call[2]) !== '') {
                    $marked[$form][] = $call[2];
                }
            }
        }
        foreach (VIRTUSPHERE_FORM_REQUIRED_FIELDS as $form => $fields) {
            $found = $marked[$form] ?? [];
            sort($found);
            self::assertSame(self::listed($form), $found, $form . ': every required field is marked once at its control');
        }
    }

    public function testTheEditorLetsTheServerNameEveryError(): void
    {
        // The browser stopped at the first empty field, so the summary never saw a second one.
        $panels = (string) file_get_contents(self::ROOT . '/lib/vm_edit_panels.php');
        $start = strpos($panels, 'id="vm-editor-form"');
        self::assertNotFalse($start);
        $form = substr($panels, $start, (int) strpos($panels, '</form>', $start) - $start);
        $submits = substr_count($form, 'type="submit"');
        self::assertGreaterThan(0, $submits);
        self::assertSame($submits, substr_count($form, 'type="submit" formnovalidate'));
    }

    /** @return iterable<string, array{string, string}> file and the button label key */
    public static function summaryForms(): iterable
    {
        yield 'mission and template create' => ['/portal/missions.php', 'common.create'];
        yield 'mission settings' => ['/portal/mission_details.php', 'common.save'];
        yield 'copy a template' => ['/portal/mission_details.php', 'mission_details.copy'];
        yield 'save as template' => ['/portal/mission_details.php', 'mission_details.save_as_template'];
        yield 'user create' => ['/lib/users_accounts_panels.php', 'common.create'];
        yield 'AD configuration' => ['/lib/users_directory_panels.php', 'directory.save_config'];
        yield 'AD controller' => ['/lib/users_directory_panels.php', 'directory.add_controller'];
    }

    #[DataProvider('summaryForms')]
    public function testTheFormsWithASummaryLetTheServerNameEveryError(string $file, string $label): void
    {
        $source = (string) file_get_contents(self::ROOT . $file);
        $pattern = '/<button class="button" type="submit"([^>]*)(?:<\?php[^>]*\?>[^>]*)*>(?:<\?php echo h\(__t\(\'' . preg_quote($label, '/') . '\'\)\); \?>)<\/button>/';
        self::assertSame(1, preg_match_all($pattern, $source, $matches), $file . ': one submit button ' . $label);
        self::assertStringContainsString('formnovalidate', $matches[0][0]);
    }

    public function testAnUnknownFormThrows(): void
    {
        self::assertSame('', form_required_attr('vm_edit', 'vm_notes'));
        $this->expectException(InvalidArgumentException::class);
        form_required_attr('no_such_form', 'name');
    }
}
