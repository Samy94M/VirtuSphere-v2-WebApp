<?php

declare(strict_types=1);

/**
 * The "Seit" cell of the VM list (VB3): since when the state the operator is
 * waiting on holds. Only the three clocks of their own owners count: the start
 * of the running job, `mecm_pending_since` and `os_install_watch_started_at`.
 * `updated_at` is never a clock: every save moves it, so "seit" would restart
 * whenever someone corrects a note (ADR-0038, plan VB3).
 *
 * The clock is read from the findings of lib/vm_phase.php, which already carry
 * each time validated (virtusphere_vm_finding_time(): parsable, not in the
 * future); a finding without a usable time gives no cell content, never a guess.
 *
 * The cell is a live cell (R61): vm_live_cells() (lib/vm_phase_cells.php) is the
 * only caller of its renderer, so the page and the poll render the same markup.
 */

require_once __DIR__ . '/layout_presenters.php';
require_once __DIR__ . '/portal_time_display.php';
require_once __DIR__ . '/vm_phase.php';

/** The finding kinds that carry a clock, and the clock each one names. */
const VIRTUSPHERE_VM_SINCE_CLOCKS = [
    VIRTUSPHERE_VM_FINDING_JOB_RUNNING => 'job',
    VIRTUSPHERE_VM_FINDING_MECM_PENDING_OVERDUE => 'mecm',
    VIRTUSPHERE_VM_FINDING_MECM_PENDING => 'mecm',
    VIRTUSPHERE_VM_FINDING_OS_INSTALL_OVERDUE => 'install',
    VIRTUSPHERE_VM_FINDING_OS_INSTALL_WATCHING => 'install',
];

/**
 * The clock of the most severe finding that has one, or null.
 *
 * The OS-install overdue finding carries the warning threshold rather than its
 * start, so its time is the stored watch start, validated the way the finding
 * validates its own.
 *
 * @param array<string,mixed> $vm
 * @param list<array<string,mixed>> $findings in severity order
 * @return array{clock:string,at:string}|null
 */
function vm_since_clock(array $vm, array $findings, ?int $now = null): ?array
{
    $current = $now ?? time();
    foreach ($findings as $finding) {
        $kind = (string) ($finding['kind'] ?? '');
        if (!isset(VIRTUSPHERE_VM_SINCE_CLOCKS[$kind])) {
            continue;
        }
        $at = $kind === VIRTUSPHERE_VM_FINDING_OS_INSTALL_OVERDUE
            ? virtusphere_vm_finding_time(trim((string) ($vm['os_install_watch_started_at'] ?? '')), $current)
            : virtusphere_vm_finding_time(trim((string) (((array) ($finding['params'] ?? []))['since'] ?? '')), $current);
        if ($at !== '') {
            return ['clock' => VIRTUSPHERE_VM_SINCE_CLOCKS[$kind], 'at' => $at];
        }
    }

    return null;
}

/**
 * The elapsed time in one unit ("3 Stunden"), or the date past a week, where a
 * count of days stops helping (VIRTUSPHERE_TIME_RELATIVE_MAX_SECONDS). The
 * column header says "Seit", so the cell carries the duration alone.
 */
function vm_since_text(int $elapsedSeconds, string $at): string
{
    if ($elapsedSeconds > VIRTUSPHERE_TIME_RELATIVE_MAX_SECONDS) {
        return portal_format_timestamp($at);
    }
    if ($elapsedSeconds < 60) {
        return __t('vms.since_now');
    }
    [$count, $one, $many] = match (true) {
        $elapsedSeconds < 3600 => [intdiv($elapsedSeconds, 60), 'minute', 'minutes'],
        $elapsedSeconds < 86400 => [intdiv($elapsedSeconds, 3600), 'hour', 'hours'],
        default => [intdiv($elapsedSeconds, 86400), 'day', 'days'],
    };

    return __t('common.time_unit_' . ($count === 1 ? $one : $many), ['count' => $count]);
}

/**
 * The cell: `<time>` with the machine-readable moment, the duration as text and
 * the clock with its absolute time as tooltip and screen-reader text. Without a
 * clock the cell is a dash like every other empty cell of the list.
 *
 * @param array<string,mixed> $vm
 * @param list<array<string,mixed>> $findings in severity order
 */
function vm_since_cell(array $vm, array $findings, ?int $now = null): string
{
    $current = $now ?? time();
    $clock = vm_since_clock($vm, $findings, $current);
    $iso = $clock === null ? '' : portal_time_iso($clock['at']);
    if ($clock === null || $iso === '') {
        return portal_empty_value();
    }
    $elapsed = max(0, $current - (new DateTimeImmutable($iso))->getTimestamp());
    $title = __t('vms.since_title_' . $clock['clock'], ['time' => portal_format_timestamp($clock['at'])]);

    return '<time datetime="' . h($iso) . '" title="' . h($title) . '">'
        . '<span aria-hidden="true">' . h(vm_since_text($elapsed, $clock['at'])) . '</span>'
        . '<span class="sr-only">' . h($title) . '</span></time>';
}
