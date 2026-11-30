<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\RunInSeparateProcess;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/vm_edit_modules.php';
require_once dirname(__DIR__, 2) . '/lib/vm_edit_mode.php';

/** Pins the VM editor's Etappe-14 request/render/helper split. */
final class VmEditModuleContractTest extends TestCase
{
    private const HELPER_SURFACE = [
        'vm_default_interfaces',
        'vm_default_disks',
        'vm_parse_interfaces',
        'vm_parse_disks',
        'vm_parse_packages',
        'vm_cidr_to_netmask',
        'vm_subnet_input_value',
        'vm_subnet_picker_value',
        'render_interface_row',
        'render_disk_row',
        'render_disk_type_hint',
        'render_disk_label_hint',
        'vm_disk_label_notice_text',
        'render_disk_label_island',
        'render_interface_gateway_hint',
        'vm_field_error',
        'vm_guest_os_options_for_value',
        'vm_guest_os_option_label',
        'vm_edit_render_status_panel',
        'render_vm_status_history',
        'vm_timeline_event_html',
        'vm_edit_finding_href',
        'vm_edit_sync_cause_html',
        'vm_edit_inventory_text',
        // VB2: the editor's two live regions and the views behind them (lib/vm_edit_live.php).
        'vm_edit_status_view',
        'vm_edit_progress_view',
        'vm_edit_render_progress_panel',
        'vm_edit_live_csrf_placeholder',
        'vm_edit_live_regions',
        'vm_edit_identity_fields',
        // VB3: the MECM reset at the Windows hostname (lib/vm_edit_names.php) and
        // the step bar of the status panel (lib/vm_edit_status.php).
        'vm_edit_offers_mecm_reset',
        'vm_edit_render_mecm_reset_button',
        'vm_edit_phase_steps_html',
        'vm_edit_ram_from_post',
        'render_vm_ram_field',
        'vm_edit_cpu_from_post',
        // NF1: numbers the editor cannot read are refused together and stay as typed.
        'vm_edit_refuse_unreadable_delays',
        'vm_edit_refuse_unreadable_numbers',
        'vm_edit_delay_input_value',
        'vm_edit_submitted_values',
        'vm_edit_sticky_vm',
        // R5/G32: every field error of the summary links its control.
        'vm_edit_error_target_id',
        'vm_edit_location_inherit_label',
        'vm_edit_conflict_fields',
        'vm_edit_conflict_guest_label',
        'vm_edit_conflict_interface_rows',
        'vm_edit_conflict_disk_rows',
        'vm_edit_conflict_package_rows',
        'vm_edit_conflict_rows',
        'vm_edit_conflict',
        // N1e: the editor mode, named once (lib/vm_edit_mode.php).
        'vm_edit_mode',
        'vm_edit_mode_has_record',
        'vm_edit_shows',
        'vm_edit_mode_known',
    ];

    public function testRegistryMatchesFilesystemInBothDirections(): void
    {
        $root = str_replace('\\', '/', dirname(__DIR__, 2));
        $files = ['portal/vm_edit.php'];
        $files = array_merge($files, array_map(
            static fn (string $path): string => 'lib/' . basename($path),
            glob($root . '/lib/vm_edit*.php') ?: []
        ));
        $files = array_values(array_diff($files, ['lib/vm_edit_modules.php']));

        self::assertSame($this->sorted($files), $this->sorted(VIRTUSPHERE_VM_EDIT_MODULES));
    }

    #[RunInSeparateProcess]
    public function testFormFacadeAloneDefinesCompleteHelperSurface(): void
    {
        require_once dirname(__DIR__, 2) . '/lib/vm_edit_form.php';

        $missing = array_values(array_filter(
            self::HELPER_SURFACE,
            static fn (string $name): bool => !function_exists($name)
        ));
        self::assertSame([], $missing, 'The VM form facade does not define: ' . implode(', ', $missing));
    }

    public function testEveryHelperHasExactlyOneOwner(): void
    {
        $owners = [];
        foreach (VIRTUSPHERE_VM_EDIT_MODULES as $module) {
            if (in_array($module, ['portal/vm_edit.php', 'lib/vm_edit_form.php'], true)) {
                continue;
            }
            $source = (string) file_get_contents(dirname(__DIR__, 2) . '/' . $module);
            preg_match_all('/^function\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(/m', $source, $matches);
            foreach ($matches[1] as $function) {
                $owners[$function][] = $module;
            }
        }

        self::assertSame([], array_filter($owners, static fn (array $files): bool => count($files) !== 1));
        self::assertSame($this->sorted(self::HELPER_SURFACE), $this->sorted(array_keys($owners)));
    }

    public function testPortalEntrypointIsOnlyRequestAndLayoutShell(): void
    {
        $source = (string) file_get_contents(dirname(__DIR__, 2) . '/portal/vm_edit.php');

        self::assertStringContainsString("require_once __DIR__ . '/../lib/vm_edit_page.php'", $source);
        self::assertStringContainsString("require __DIR__ . '/../lib/vm_edit_panels.php'", $source);
        self::assertStringContainsString('layout_header(', $source);
        self::assertStringContainsString('layout_footer();', $source);
        self::assertStringNotContainsString("REQUEST_METHOD", $source);
        self::assertStringNotContainsString('<form', $source);
    }

    /**
     * N1e: the editor modules ask the named mode (lib/vm_edit_mode.php), never the
     * raw id or the template flag. A new panel that writes `$vmId > 0` or
     * `!$isTemplate` again would decide the mode a second time; derived over the
     * module registry, so a new module is covered without editing this test.
     */
    public function testNoEditorModuleDecidesTheModeAgain(): void
    {
        $found = [];
        foreach (VIRTUSPHERE_VM_EDIT_MODULES as $module) {
            if ($module === 'lib/vm_edit_mode.php') {
                continue;
            }
            foreach (file(dirname(__DIR__, 2) . '/' . $module) ?: [] as $number => $line) {
                $code = preg_replace('~//.*$|^\s*\*.*$~', '', $line) ?? $line;
                if (preg_match('/\$vmId\s*(>|<=|>=|===|!==)\s*0|!\s*\$isTemplate\b/', $code) === 1) {
                    $found[] = $module . ':' . ($number + 1) . ': ' . trim($line);
                }
            }
        }

        self::assertSame([], $found, 'Ask vm_edit_shows() or $hasRecord instead.');
    }

    /**
     * VE1: the timeline links the chronicle, and vm_history_url() refuses an
     * unsaved VM (id 0). Unguarded, "VM hinzufügen" ended in the error renderer
     * below the form. Every render call in lib/ must carry the saved-VM guard:
     * the editor part `history` (N1e), which exists only in modes with a record.
     */
    public function testTimelineRendersOnlyForASavedVm(): void
    {
        $calls = [];
        foreach (glob(dirname(__DIR__, 2) . '/lib/*.php') ?: [] as $file) {
            foreach (file($file) ?: [] as $number => $line) {
                if (str_contains($line, 'render_vm_status_history(') && !str_contains($line, 'function render_vm_status_history(')) {
                    $calls[basename($file) . ':' . ($number + 1)] = $line;
                }
            }
        }

        self::assertNotSame([], $calls);
        foreach ($calls as $where => $line) {
            self::assertStringContainsString("if (vm_edit_shows(\$editMode, 'history'))", $line, $where);
        }
        self::assertFalse(vm_edit_shows(VIRTUSPHERE_VM_EDIT_MODE_NEW, 'history'));
    }

    /** @param list<string> $values @return list<string> */
    private function sorted(array $values): array
    {
        sort($values);

        return $values;
    }
}
