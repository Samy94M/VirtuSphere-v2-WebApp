<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/vm_phase.php';
require_once dirname(__DIR__, 2) . '/lib/vm_phase_cells.php';
require_once dirname(__DIR__, 2) . '/lib/vm_list_cells.php';
require_once dirname(__DIR__, 2) . '/lib/vms_page.php';
require_once dirname(__DIR__, 2) . '/lib/vm_edit_status.php';

/**
 * VB3: the columns of the VM list after the column decision of 25.11.2026
 * ("Größe", "Umfang", "Seit") and the step bar of the VM editor.
 *
 * "Seit" reads only the three clocks of their own owners through the findings
 * of lib/vm_phase.php; `updated_at` must never become a clock.
 */
final class VmListColumnsTest extends TestCase
{
    private const NOW = 1_764_316_800; // 2025-11-28 08:00:00 UTC

    protected function setUp(): void
    {
        Lang::load('de');
    }

    protected function tearDown(): void
    {
        Lang::load('de');
    }

    private static function at(int $secondsAgo): string
    {
        return gmdate('Y-m-d H:i:s', self::NOW - $secondsAgo);
    }

    /** @param array<string,mixed> $params */
    private static function finding(string $kind, array $params = []): array
    {
        return ['kind' => $kind, 'severity' => VIRTUSPHERE_VM_FINDINGS[$kind], 'params' => $params, 'link' => []];
    }

    public function testTheClockComesFromTheMostSevereFindingThatHasOne(): void
    {
        $findings = [
            self::finding(VIRTUSPHERE_VM_FINDING_OLD_MECM_DEVICE, ['id' => 'R1']),
            self::finding(VIRTUSPHERE_VM_FINDING_MECM_PENDING, ['since' => self::at(3 * 3600)]),
            self::finding(VIRTUSPHERE_VM_FINDING_OS_INSTALL_WATCHING, ['since' => self::at(600)]),
        ];

        self::assertSame(['clock' => 'mecm', 'at' => self::at(3 * 3600)], vm_since_clock([], $findings, self::NOW));
        self::assertSame(
            ['clock' => 'job', 'at' => self::at(120)],
            vm_since_clock([], [self::finding(VIRTUSPHERE_VM_FINDING_JOB_RUNNING, ['since' => self::at(120)])], self::NOW)
        );
    }

    public function testTheOverdueInstallTakesTheStoredWatchStartAndNeverUpdatedAt(): void
    {
        $vm = ['os_install_watch_started_at' => self::at(7 * 3600), 'updated_at' => self::at(60)];
        $overdue = [self::finding(VIRTUSPHERE_VM_FINDING_OS_INSTALL_OVERDUE, ['hours' => 6])];

        self::assertSame(['clock' => 'install', 'at' => self::at(7 * 3600)], vm_since_clock($vm, $overdue, self::NOW));
        self::assertNull(
            vm_since_clock(['updated_at' => self::at(60)], [self::finding(VIRTUSPHERE_VM_FINDING_JOB_FAILED, ['time' => self::at(60)])], self::NOW),
            'a finding without a clock of its own gives no time, and updated_at is none'
        );
    }

    public function testAFutureOrUnreadableTimeIsNoClock(): void
    {
        $future = [self::finding(VIRTUSPHERE_VM_FINDING_MECM_PENDING, ['since' => gmdate('Y-m-d H:i:s', self::NOW + 3600)])];
        $garbage = [self::finding(VIRTUSPHERE_VM_FINDING_MECM_PENDING, ['since' => 'not a time'])];
        $empty = [self::finding(VIRTUSPHERE_VM_FINDING_JOB_RUNNING, [])];

        self::assertNull(vm_since_clock([], $future, self::NOW));
        self::assertNull(vm_since_clock([], $garbage, self::NOW));
        self::assertNull(vm_since_clock([], $empty, self::NOW), 'a running job read without its job row has no start');
        self::assertSame(portal_empty_value(), vm_since_cell([], $empty, self::NOW));
    }

    public function testTheCellShowsTheDurationAndNamesTheClockWithItsAbsoluteTime(): void
    {
        $cell = vm_since_cell([], [self::finding(VIRTUSPHERE_VM_FINDING_MECM_PENDING, ['since' => self::at(3 * 3600 + 59)])], self::NOW);

        self::assertStringContainsString('<time datetime="', $cell);
        self::assertStringContainsString('>3 Stunden<', $cell);
        self::assertStringContainsString('Wartet auf MECM seit ' . portal_format_timestamp(self::at(3 * 3600 + 59)), $cell);
        self::assertStringContainsString('class="sr-only"', $cell, 'the clock is spoken, not only a tooltip');

        self::assertSame(__t('vms.since_now'), vm_since_text(30, self::at(30)));
        self::assertSame('1 Minute', vm_since_text(60, self::at(60)));
        self::assertSame('2 Tagen', vm_since_text(2 * 86400 + 5, self::at(2 * 86400 + 5)));
        self::assertSame(portal_format_timestamp(self::at(8 * 86400)), vm_since_text(8 * 86400, self::at(8 * 86400)), 'past a week the date');
    }

    public function testSizeAndScopeCells(): void
    {
        $vm = ['vm_cpu' => '4', 'vm_ram' => '8192', 'interfaces' => [[], []], 'disks' => [[]], 'packages' => []];

        self::assertSame('4 vCPU · 8 GB', vms_page_size_html($vm));
        // VB3 V1 / R5 G28: an empty half is the shared empty value in its place, never a bare unit.
        self::assertSame(portal_empty_value() . ' vCPU · 8 GB', vms_page_size_html(['vm_cpu' => '', 'vm_ram' => '8192']));
        self::assertSame('4 vCPU · ' . portal_empty_value(), vms_page_size_html(['vm_cpu' => '4', 'vm_ram' => '']));
        self::assertSame(portal_empty_value(), vms_page_size_html([]));
        $scope = vms_page_scope_html($vm);
        self::assertStringContainsString('>2 · 1 · 0<', $scope);
        self::assertStringContainsString('2 Netzwerkkarten, 1 Datenträger, 0 Pakete', $scope);
        self::assertStringContainsString('aria-hidden="true"', $scope);

        Lang::load('en');
        self::assertStringContainsString('2 network adapters, 1 disk, 0 packages', vms_page_scope_html($vm));
    }

    public function testSizeSortsByTheNumberShownFirstAndBreaksATieWithTheOther(): void
    {
        $rows = [
            ['id' => 1, 'vm_cpu' => '4', 'vm_ram' => '4096'],
            ['id' => 2, 'vm_cpu' => '2', 'vm_ram' => '16384'],
            ['id' => 3, 'vm_cpu' => '4', 'vm_ram' => '2048'],
        ];
        $byCpu = $rows;
        usort($byCpu, vms_page_sort_size('vm_cpu', 'vm_ram'));
        self::assertSame([2, 3, 1], array_column($byCpu, 'id'));

        $byRam = $rows;
        usort($byRam, vms_page_sort_size('vm_ram', 'vm_cpu'));
        self::assertSame([3, 1, 2], array_column($byRam, 'id'), 'the old `ram` key keeps sorting by RAM');
    }

    public function testTheStepBarMarksReachedCurrentAndOpenStepsWithoutColourAlone(): void
    {
        $html = vm_edit_phase_steps_html(VIRTUSPHERE_VM_PHASE_MAC_KNOWN);

        self::assertSame(count(VIRTUSPHERE_VM_PHASES), substr_count($html, '<li class="vm-phase-step '));
        self::assertSame(3, substr_count($html, 'vm-phase-step-reached'));
        self::assertSame(1, substr_count($html, 'aria-current="step"'));
        self::assertSame(count(VIRTUSPHERE_VM_PHASES) - 4, substr_count($html, 'vm-phase-step-open'));
        self::assertSame(3, substr_count($html, '&#10003;'), 'a reached step shows a check mark, not only a colour');
        self::assertSame(1, substr_count($html, '(' . __t('vm_edit.phase_step_current') . ')'));
        self::assertStringNotContainsString('<time', $html, 'no step claims a time');
        self::assertStringNotContainsString('class="badge', $html, 'the findings stand in full below, not as a short form in the bar');

        $first = vm_edit_phase_steps_html(VIRTUSPHERE_VM_PHASE_CREATED);
        self::assertSame(0, substr_count($first, 'vm-phase-step-reached'));
        self::assertSame(1, substr_count($first, 'aria-current="step"'));
    }
}
