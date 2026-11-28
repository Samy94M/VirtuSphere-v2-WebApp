<?php

declare(strict_types=1);

/**
 * Phase of a VM, derived at read time from stored evidence (plan "Phase und
 * Befund", 20.10.2026), and its SQL twin. Pure: no database, no clock of its
 * own, no writer. Nothing here changes `vm_status`, `lifecycle_state` or
 * `mecm_sync_state`; they stay stored and on the wire (ADR-0008), the raw x/5
 * value in tooltip and editor.
 *
 * The phase rule virtusphere_vm_phase() and its twin virtusphere_vm_phase_sql()
 * are one SSoT and stay in this file together. The findings (closed vocabulary
 * and derivation) live in lib/vm_phase_findings.php, which this file loads, so
 * a caller requiring this file keeps getting both (split SYS1, 2026-11-28).
 *
 * The phase vocabulary carries its badge colour here, because the colour
 * belongs to the phase state machine (lib/status.php has no budget left); the
 * visible words come from lib/portal_status_display.php (A26).
 *
 * No conclusion from silence (ADR-0038): a phase is granted only for a report
 * that arrived. A failed job does not move the phase backwards; the phase keeps
 * its last evidence (lib/vm_phase_evidence.php).
 */

require_once __DIR__ . '/constants.php';
require_once __DIR__ . '/deploy_constants.php';
require_once __DIR__ . '/status.php';
require_once __DIR__ . '/vm_phase_evidence.php';
require_once __DIR__ . '/vm_phase_findings.php';

// --- Phases (rank = index in VIRTUSPHERE_VM_PHASES plus one) -----------------
const VIRTUSPHERE_VM_PHASE_CREATED = 'created';
const VIRTUSPHERE_VM_PHASE_IN_PROGRESS = 'in_progress';
const VIRTUSPHERE_VM_PHASE_ON_ESXI = 'on_esxi';
const VIRTUSPHERE_VM_PHASE_MAC_KNOWN = 'mac_known';
const VIRTUSPHERE_VM_PHASE_HANDED_TO_MECM = 'handed_to_mecm';
const VIRTUSPHERE_VM_PHASE_WINDOWS_REPORTS = 'windows_reports';
const VIRTUSPHERE_VM_PHASE_CLIENT_DONE = 'client_done';
// A template VM has no phase: its mission is never deployed.
const VIRTUSPHERE_VM_PHASE_TEMPLATE = 'template';

const VIRTUSPHERE_VM_PHASES = [
    VIRTUSPHERE_VM_PHASE_CREATED,
    VIRTUSPHERE_VM_PHASE_IN_PROGRESS,
    VIRTUSPHERE_VM_PHASE_ON_ESXI,
    VIRTUSPHERE_VM_PHASE_MAC_KNOWN,
    VIRTUSPHERE_VM_PHASE_HANDED_TO_MECM,
    VIRTUSPHERE_VM_PHASE_WINDOWS_REPORTS,
    VIRTUSPHERE_VM_PHASE_CLIENT_DONE,
];

/**
 * The phase of one VM; the first rule that matches wins (plan section 3).
 *
 * $evidence carries `is_template` and `client_phases` (phase => latest event
 * row or null, as repo_client_phase_summary() shapes it); everything else is
 * read from the VM row. Rules 4 to 6 are the predicates of
 * virtusphere_legacy_status_from_states(). Behind a worker mark (`deploying`,
 * `failed`) the axes carry no evidence and the rules read the stored x/5 value.
 *
 * @param array<string,mixed> $vm
 * @param array<string,mixed> $evidence
 */
function virtusphere_vm_phase(array $vm, array $evidence = []): string
{
    if (!empty($evidence['is_template'])) {
        return VIRTUSPHERE_VM_PHASE_TEMPLATE;
    }
    $lifecycle = (string) ($vm['lifecycle_state'] ?? '');
    $mecm = (string) ($vm['mecm_sync_state'] ?? '');
    $stage = virtusphere_vm_marked_stage($vm);

    if ($lifecycle === VIRTUSPHERE_LIFECYCLE_OS_INSTALLED || $stage === VIRTUSPHERE_STATUS_OS_INSTALLED) {
        return virtusphere_vm_client_phases_done((array) ($evidence['client_phases'] ?? []))
            ? VIRTUSPHERE_VM_PHASE_CLIENT_DONE
            : VIRTUSPHERE_VM_PHASE_WINDOWS_REPORTS;
    }
    if ($lifecycle === VIRTUSPHERE_LIFECYCLE_OS_INSTALLING || $mecm === VIRTUSPHERE_MECM_SYNC_REGISTERED || $stage === VIRTUSPHERE_STATUS_OS_INSTALLING) {
        return VIRTUSPHERE_VM_PHASE_HANDED_TO_MECM;
    }
    if ($lifecycle === VIRTUSPHERE_LIFECYCLE_DEPLOYED || $mecm === VIRTUSPHERE_MECM_SYNC_PENDING || $stage === VIRTUSPHERE_STATUS_DEPLOYED) {
        return VIRTUSPHERE_VM_PHASE_MAC_KNOWN;
    }
    if (virtusphere_vm_is_bound($vm)) {
        return VIRTUSPHERE_VM_PHASE_ON_ESXI;
    }
    if ($lifecycle === VIRTUSPHERE_LIFECYCLE_DEPLOYING) {
        return VIRTUSPHERE_VM_PHASE_IN_PROGRESS;
    }

    return VIRTUSPHERE_VM_PHASE_CREATED;
}

/**
 * The binding predicate, exactly as the SQL twin states it: a non-empty stored
 * instance UUID. No trim, because the twin cannot trim either and the writers
 * never store whitespace (K17).
 *
 * @param array<string,mixed> $vm
 */
function virtusphere_vm_is_bound(array $vm): bool
{
    return (string) ($vm['vm_instance_uuid'] ?? '') !== '';
}

/**
 * All four client phases have `finished` as their latest received event.
 *
 * @param array<string,array<string,mixed>|null> $clientPhases
 */
function virtusphere_vm_client_phases_done(array $clientPhases): bool
{
    foreach (VIRTUSPHERE_CLIENT_PHASES as $phase) {
        $latest = $clientPhases[$phase] ?? null;
        if (!is_array($latest) || (string) ($latest['event'] ?? '') !== VIRTUSPHERE_CLIENT_EVENT_FINISHED) {
            return false;
        }
    }

    return true;
}

/**
 * Sort rank of a phase: 1 to 7 along the chain, 0 for a template. An unknown
 * phase throws, like virtusphere_lifecycle_rank(): a silent default would rank
 * the state it knows least about as either first or last.
 */
function virtusphere_vm_phase_rank(string $phase): int
{
    if ($phase === VIRTUSPHERE_VM_PHASE_TEMPLATE) {
        return 0;
    }
    $index = array_search($phase, VIRTUSPHERE_VM_PHASES, true);
    if ($index === false) {
        throw new InvalidArgumentException('Unranked VM phase: ' . $phase);
    }

    return $index + 1;
}

function virtusphere_vm_phase_meta(string $phase): array
{
    return match ($phase) {
        VIRTUSPHERE_VM_PHASE_CREATED, VIRTUSPHERE_VM_PHASE_TEMPLATE => ['badge' => 'neutral'],
        VIRTUSPHERE_VM_PHASE_IN_PROGRESS => ['badge' => 'warning'],
        VIRTUSPHERE_VM_PHASE_ON_ESXI, VIRTUSPHERE_VM_PHASE_MAC_KNOWN, VIRTUSPHERE_VM_PHASE_HANDED_TO_MECM => ['badge' => 'info'],
        VIRTUSPHERE_VM_PHASE_WINDOWS_REPORTS, VIRTUSPHERE_VM_PHASE_CLIENT_DONE => ['badge' => 'success'],
        default => ['badge' => 'neutral'],
    };
}

/**
 * The phase rank as one SQL CASE over deploy_vms (alias $vm), the twin of
 * virtusphere_vm_phase() for sorting and later counters. Rule 7 reads the
 * client events through a correlated subquery over the (vm_id, phase, id)
 * index, so the twin is exact and not "phase 6 or 7". Templates are a mission
 * property and are not ranked here; the overview marks them with their badge.
 * The literals are PHP constants (state tokens here, stored x/5 values behind a
 * worker mark in virtusphere_vm_marked_stage_sql()), never request text, and
 * each is checked against a closed class before it enters the string.
 */
function virtusphere_vm_phase_sql(string $vm = 'v'): string
{
    $lit = static function (string $token): string {
        if (preg_match('/\A[a-z_]+\z/', $token) !== 1) {
            throw new InvalidArgumentException('Not a SQL-safe state token: ' . $token);
        }

        return "'" . $token . "'";
    };
    $phases = implode(', ', array_map($lit, VIRTUSPHERE_CLIENT_PHASES));
    $finishedPhases = '(SELECT COUNT(DISTINCT e.phase) FROM deploy_client_events e'
        . ' WHERE e.vm_id = ' . $vm . '.id AND e.event = ' . $lit(VIRTUSPHERE_CLIENT_EVENT_FINISHED)
        . ' AND e.phase IN (' . $phases . ')'
        . ' AND NOT EXISTS (SELECT 1 FROM deploy_client_events n WHERE n.vm_id = e.vm_id AND n.phase = e.phase AND n.id > e.id))';
    $behindMark = static fn (string $stage): string => virtusphere_vm_marked_stage_sql($vm, $stage);
    $installed = '(' . $vm . '.lifecycle_state = ' . $lit(VIRTUSPHERE_LIFECYCLE_OS_INSTALLED) . ' OR ' . $behindMark(VIRTUSPHERE_STATUS_OS_INSTALLED) . ')';

    return 'CASE'
        . ' WHEN ' . $installed . ' AND ' . $finishedPhases . ' = ' . count(VIRTUSPHERE_CLIENT_PHASES) . ' THEN ' . virtusphere_vm_phase_rank(VIRTUSPHERE_VM_PHASE_CLIENT_DONE)
        . ' WHEN ' . $installed . ' THEN ' . virtusphere_vm_phase_rank(VIRTUSPHERE_VM_PHASE_WINDOWS_REPORTS)
        . ' WHEN ' . $vm . '.lifecycle_state = ' . $lit(VIRTUSPHERE_LIFECYCLE_OS_INSTALLING) . ' OR ' . $vm . '.mecm_sync_state = ' . $lit(VIRTUSPHERE_MECM_SYNC_REGISTERED)
            . ' OR ' . $behindMark(VIRTUSPHERE_STATUS_OS_INSTALLING) . ' THEN ' . virtusphere_vm_phase_rank(VIRTUSPHERE_VM_PHASE_HANDED_TO_MECM)
        . ' WHEN ' . $vm . '.lifecycle_state = ' . $lit(VIRTUSPHERE_LIFECYCLE_DEPLOYED) . ' OR ' . $vm . '.mecm_sync_state = ' . $lit(VIRTUSPHERE_MECM_SYNC_PENDING)
            . ' OR ' . $behindMark(VIRTUSPHERE_STATUS_DEPLOYED) . ' THEN ' . virtusphere_vm_phase_rank(VIRTUSPHERE_VM_PHASE_MAC_KNOWN)
        . ' WHEN ' . $vm . ".vm_instance_uuid IS NOT NULL AND " . $vm . ".vm_instance_uuid <> '' THEN " . virtusphere_vm_phase_rank(VIRTUSPHERE_VM_PHASE_ON_ESXI)
        . ' WHEN ' . $vm . '.lifecycle_state = ' . $lit(VIRTUSPHERE_LIFECYCLE_DEPLOYING) . ' THEN ' . virtusphere_vm_phase_rank(VIRTUSPHERE_VM_PHASE_IN_PROGRESS)
        . ' ELSE ' . virtusphere_vm_phase_rank(VIRTUSPHERE_VM_PHASE_CREATED)
        . ' END';
}
