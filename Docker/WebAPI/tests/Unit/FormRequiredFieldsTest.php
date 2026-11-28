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
        sort($refused);

        self::assertSame(self::listed('vm_edit'), $refused);
    }

    public function testAnEmptyDhcpAdapterAndDiskRowRefuseNoOtherField(): void
    {
        $adapter = array_fill_keys(['ip', 'subnet', 'gateway', 'dns1', 'dns2', 'vlan', 'mode', 'type', 'mac'], '');
        self::assertSame([], self::refused(static fn () => repo_validate_interfaces([$adapter])));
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
        self::assertStringContainsString("form_remember('clone', \$_POST, ['target_mission_name' => \$message]);", $page);
        self::assertStringContainsString("form_remember('save_template', \$_POST, ['target_template_name' => \$message]);", $page);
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

        preg_match_all('/form_required_attr\((\'[a-z_]+\'|\$requiredForm), \'([a-z_]+)\'\)/', $all, $calls, PREG_SET_ORDER);
        $marked = [];
        foreach ($calls as $call) {
            // The mission settings form serves a mission and a template.
            $forms = $call[1] === '$requiredForm' ? ['mission_update', 'mission_update_template'] : [trim($call[1], "'")];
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

    public function testAnUnknownFormThrows(): void
    {
        self::assertSame('', form_required_attr('vm_edit', 'vm_notes'));
        $this->expectException(InvalidArgumentException::class);
        form_required_attr('no_such_form', 'name');
    }
}
