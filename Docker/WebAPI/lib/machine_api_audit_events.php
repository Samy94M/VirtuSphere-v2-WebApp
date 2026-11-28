<?php

declare(strict_types=1);

require_once __DIR__ . '/audit_event_definitions.php';

/**
 * ATOM-WRAP (N2-B): the closed list of events that machine_api_audit_warning()
 * may write. The wrapper is a throttled, fail-soft observation of a refused or
 * failed machine call and writes no domain state, which is why its single
 * audit_event() site is a `pure` exception in AuditTransactionOwnershipContractTest.
 * That reasoning only holds for observations, so a caller cannot route another
 * event through it: an event outside this list is not written, only reported in
 * the error log. AuditTransactionOwnershipContractTest derives every caller from
 * the source and requires each event argument to be a constant from this list,
 * and every entry to have a caller.
 */
const VIRTUSPHERE_MACHINE_API_AUDIT_EVENTS = [
    VIRTUSPHERE_AUDIT_EVENT_MACHINE_API_CALLBACK_REJECTED,
    VIRTUSPHERE_AUDIT_EVENT_MACHINE_API_DENIED,
    VIRTUSPHERE_AUDIT_EVENT_MACHINE_API_FAILURE,
    VIRTUSPHERE_AUDIT_EVENT_MACHINE_API_TOUCH_REFUSED,
    VIRTUSPHERE_AUDIT_EVENT_MECM_CATALOG_REJECTED,
    VIRTUSPHERE_AUDIT_EVENT_MECM_CLIENT_CAP,
    VIRTUSPHERE_AUDIT_EVENT_MECM_REPORTER_UPGRADED,
    VIRTUSPHERE_AUDIT_EVENT_MECM_REPORT_TOKEN_REJECTED,
    VIRTUSPHERE_AUDIT_EVENT_MECM_ROLLOUT_REVISION_REFUSED,
    VIRTUSPHERE_AUDIT_EVENT_MECM_UNKNOWN_VM,
];
