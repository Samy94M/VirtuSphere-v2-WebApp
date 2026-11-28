<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/vm_edit_form.php';

/**
 * N1e: the VM editor's mode is named once (lib/vm_edit_mode.php) and every
 * mode-dependent part asks vm_edit_shows(). The identity block renders once per
 * mode from the same stored bundle, so a part that leaks into the wrong mode
 * (a MECM reset under "add VM", a rollout pair on a template VM) turns red here
 * without a browser and without a database.
 */
final class VmEditModeTest extends TestCase
{
    private const RESOURCE_ID = 'RES-4711';
    private const PREVIOUS_ID = 'OLD-R1';

    protected function tearDown(): void
    {
        Lang::load(Lang::DEFAULT_LOCALE);
    }

    /** @return iterable<string, array{0:int, 1:bool, 2:string}> */
    public static function requests(): iterable
    {
        yield 'add to a mission' => [0, false, VIRTUSPHERE_VM_EDIT_MODE_NEW];
        yield 'add to a template' => [0, true, VIRTUSPHERE_VM_EDIT_MODE_NEW];
        yield 'negative id is no record' => [-3, false, VIRTUSPHERE_VM_EDIT_MODE_NEW];
        yield 'stored VM of a mission' => [7, false, VIRTUSPHERE_VM_EDIT_MODE_EXISTING];
        yield 'stored VM of a template' => [7, true, VIRTUSPHERE_VM_EDIT_MODE_TEMPLATE_VM];
    }

    #[DataProvider('requests')]
    public function testTheRequestNamesOneMode(int $vmId, bool $isTemplate, string $expected): void
    {
        $mode = vm_edit_mode($vmId, $isTemplate);

        self::assertSame($expected, $mode);
        self::assertSame($vmId > 0, vm_edit_mode_has_record($mode));
    }

    /**
     * What each mode renders of the identity block, from one bundle that would
     * trigger every optional part: a ResourceID, a rollout snapshot that differs
     * from the desired hostname, and a previous device left to delete.
     *
     * @return iterable<string, array{0:string, 1:array<string,bool>}>
     */
    public static function modes(): iterable
    {
        yield 'new' => [VIRTUSPHERE_VM_EDIT_MODE_NEW, [
            'mecm_id' => false, 'mecm_reset' => false, 'rollout_divergence' => false, 'previous_device' => false,
        ]];
        yield 'existing' => [VIRTUSPHERE_VM_EDIT_MODE_EXISTING, [
            'mecm_id' => true, 'mecm_reset' => true, 'rollout_divergence' => true, 'previous_device' => true,
        ]];
        yield 'template VM' => [VIRTUSPHERE_VM_EDIT_MODE_TEMPLATE_VM, [
            'mecm_id' => false, 'mecm_reset' => false, 'rollout_divergence' => false, 'previous_device' => false,
        ]];
    }

    /** @param array<string, bool> $expected */
    #[DataProvider('modes')]
    public function testTheIdentityBlockRendersOnlyThePartsOfItsMode(string $mode, array $expected): void
    {
        Lang::load('de');
        $html = $this->identityHtml($mode, true);

        // The fields of every mode.
        self::assertStringContainsString('name="vm_name"', $html);
        self::assertStringContainsString('name="vm_hostname"', $html);

        $seen = [
            'mecm_id' => str_contains($html, self::RESOURCE_ID),
            'mecm_reset' => str_contains($html, 'form="vm-mecm-reset"'),
            'rollout_divergence' => str_contains($html, h(__t('portal.vm_rollout_current_label'))),
            'previous_device' => str_contains($html, self::PREVIOUS_ID),
        ];
        self::assertSame($expected, $seen);
        foreach ($expected as $part => $shown) {
            self::assertSame($shown, vm_edit_shows($mode, $part), $part);
        }
    }

    public function testTheResetAlsoNeedsAWriter(): void
    {
        self::assertTrue(vm_edit_offers_mecm_reset(VIRTUSPHERE_VM_EDIT_MODE_EXISTING, true));
        self::assertFalse(vm_edit_offers_mecm_reset(VIRTUSPHERE_VM_EDIT_MODE_EXISTING, false));
        self::assertStringNotContainsString('form="vm-mecm-reset"', $this->identityHtml(VIRTUSPHERE_VM_EDIT_MODE_EXISTING, false));
    }

    public function testOnlyAStoredVmHasAHistoryAndOnlyAMachineHasAStatus(): void
    {
        self::assertFalse(vm_edit_shows(VIRTUSPHERE_VM_EDIT_MODE_NEW, 'history'));
        self::assertTrue(vm_edit_shows(VIRTUSPHERE_VM_EDIT_MODE_TEMPLATE_VM, 'history'));
        self::assertTrue(vm_edit_shows(VIRTUSPHERE_VM_EDIT_MODE_EXISTING, 'history'));
        foreach (['status', 'package_reports'] as $part) {
            self::assertSame(
                [VIRTUSPHERE_VM_EDIT_MODE_EXISTING],
                array_values(array_filter(VIRTUSPHERE_VM_EDIT_MODES, static fn (string $mode): bool => vm_edit_shows($mode, $part))),
                $part
            );
        }
    }

    public function testEveryPartNamesKnownModesAndAnUnknownNameIsAnError(): void
    {
        foreach (VIRTUSPHERE_VM_EDIT_PARTS as $part => $modes) {
            self::assertNotSame([], $modes, $part);
            self::assertSame([], array_diff($modes, VIRTUSPHERE_VM_EDIT_MODES), $part);
        }

        $this->expectException(InvalidArgumentException::class);
        vm_edit_shows(VIRTUSPHERE_VM_EDIT_MODE_EXISTING, 'no_such_part');
    }

    public function testAnUnknownModeIsAnError(): void
    {
        $this->expectException(InvalidArgumentException::class);
        vm_edit_mode_has_record('editing');
    }

    /** R5/G32: each field error of the summary points at the control that shows it. */
    public function testEveryFieldErrorPointsAtItsControl(): void
    {
        self::assertSame(form_element_id('vm_edit', 'vm_name'), vm_edit_error_target_id('vm_name'));
        self::assertSame(form_element_id('vm_edit', 'interface_vlan', 2), vm_edit_error_target_id('interfaces.2.vlan'));
        self::assertSame(form_element_id('vm_edit', 'interface_ip', 0), vm_edit_error_target_id('interfaces.0.ip'));
        self::assertSame(form_element_id('vm_edit', 'disk_size', 1), vm_edit_error_target_id('disks.1.disk_size'));
        // The network section's id is the deep-link anchor of vm_edit_url(), not a form-contract id.
        self::assertSame('interfaces', vm_edit_error_target_id('interfaces.3'));
        $panels = (string) file_get_contents(dirname(__DIR__, 2) . '/lib/vm_edit_panels.php');
        self::assertStringContainsString('<section class="panel stack" id="interfaces"', $panels);
        self::assertStringContainsString("form_control_attrs('vm_edit', 'disks', null, true, '')", $panels);
        self::assertSame(form_element_id('vm_edit', 'disks'), vm_edit_error_target_id('disks'));
    }

    private function identityHtml(string $mode, bool $canWrite): string
    {
        $vm = [
            'vm_name' => 'srv-app-01',
            'vm_hostname' => 'SRV-APP-02',
            'mecm_id' => self::RESOURCE_ID,
            'mecm_rollout_hostname' => 'SRV-APP-01',
            'mecm_previous_id' => self::PREVIOUS_ID,
        ];
        ob_start();
        vm_edit_identity_fields($vm, $mode, $canWrite, []);

        return (string) ob_get_clean();
    }
}
