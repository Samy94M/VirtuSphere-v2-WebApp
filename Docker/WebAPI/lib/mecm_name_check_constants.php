<?php

declare(strict_types=1);

// MECM name check before the deployment (AW4, ADR-0043 Amendment 4).
// `mecm-api.php?action=getNameCheckList` hands the device sync the Windows
// hostnames of the VMs that are not bound to MECM yet; the sync compares them
// with its device index and reports only the hits through
// `mecm_report.php?action=reportNameCheck`. Display data like
// reportDeviceCauses: nothing here changes deploy_vms, and a hit never blocks.
// Kept apart from lib/constants.php (size ceiling) and small enough for the
// PowerShell mirror `$script:VsNameCheck*` in
// Powershell-MECM/mecm/VirtuSphere-Common.ps1, pinned by
// VirtuSphere.MecmNameCheck.Tests.ps1.
const VIRTUSPHERE_MECM_NAME_CHECK_SCHEMA_VERSION = 1;
// The list hands out at most this many VMs, newest first; more sets `truncated`.
const VIRTUSPHERE_MECM_NAME_CHECK_LIST_MAX_VMS = 2000;
// The pinned fields of one list entry, in wire order (MachineApiWireTest-style
// pin in MecmNameCheckWireTest). `vm_hostname` is the rollout snapshot, which
// follows the desired value while the VM is unbound (ADR-0043), i.e. exactly the
// name the next import would hand MECM. `macs` are the MACs the VM already has.
const VIRTUSPHERE_MECM_NAME_CHECK_LIST_FIELDS = ['vm_id', 'rollout_revision', 'vm_hostname', 'macs'];
const VIRTUSPHERE_MECM_NAME_CHECK_MAX_ENTRIES = 500;
const VIRTUSPHERE_MECM_NAME_CHECK_MAX_BODY_BYTES = 65536;
// Per hit at most this many devices are named; `device_count` says how many there are.
const VIRTUSPHERE_MECM_NAME_CHECK_MAX_DEVICES = 5;
const VIRTUSPHERE_MECM_NAME_CHECK_DEVICE_COUNT_MAX = 100000;
const VIRTUSPHERE_MECM_NAME_CHECK_VM_ID_MAX = 2147483647;
// A MECM ResourceID is an unsigned 32-bit number.
const VIRTUSPHERE_MECM_NAME_CHECK_RESOURCE_ID_MAX = 4294967295;
const VIRTUSPHERE_MECM_NAME_CHECK_RETENTION_DAYS = 7;
// The device sync checks at most this often (and earlier when the list changed);
// mirror `$script:VsNameCheckIntervalSeconds`.
const VIRTUSPHERE_MECM_NAME_CHECK_INTERVAL_SECONDS = 900;
// A hit older than this names its observation time ("Stand"), like the sync
// causes: two intervals, so one missed check is not yet worth a note.
const VIRTUSPHERE_MECM_NAME_CHECK_AS_OF_AFTER_SECONDS = 2 * VIRTUSPHERE_MECM_NAME_CHECK_INTERVAL_SECONDS;

// Closed refusal tokens of the validator; every one answers 400. The byte bound
// is checked before decoding and answers the endpoint's existing 413 body.
const VIRTUSPHERE_MECM_NAME_CHECK_ERRORS = [
    'unsupported_schema',
    'missing_field',
    'unknown_field',
    'invalid_run_id',
    'invalid_complete',
    'invalid_hits',
    'too_many_hits',
    'invalid_hit',
    'invalid_vm_id',
    'invalid_rollout_revision',
    'invalid_vm_hostname',
    'invalid_device_count',
    'invalid_devices',
    'invalid_device',
    'duplicate_vm_id',
    'duplicate_resource_id',
];
