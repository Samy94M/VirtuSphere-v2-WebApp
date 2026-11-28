<?php

declare(strict_types=1);

/**
 * Pure validation of one report of MECM membership rules without provenance
 * (TS1-K8, ADR-0034 Amendment 11): `mecm_report.php?action=reportUnownedMemberships`.
 *
 * The device sync probes, per VM whose membership it read completely, the
 * desired collections and every collection VirtuSphere owns. It reports the
 * CollectionIDs it probed and, among them, the rules that are present and
 * desired but have no provenance row (the plan bucket `preserve_manual`).
 * Display data like reportDeviceCauses: nothing here claims ownership, and the
 * portal never writes deploy_vms for it. Whether an entry's revision is CURRENT
 * is the repository's decision (lib/repo/mecm_unowned_rules.php), per entry.
 *
 * The schema is closed like reportDeviceCauses: an unknown field, a numeric
 * string where an integer belongs, a rule outside the probed set or a VM named
 * twice refuses the whole report with 400 and one of the closed tokens in
 * VIRTUSPHERE_MECM_UNOWNED_REPORT_ERRORS. Each entry stands for itself, so the
 * sync may split a large report into several requests; there is no `complete`.
 *
 * The PowerShell mirror `$script:VsUnownedReport*` in VirtuSphere-Common.ps1
 * reads the four bounds below by regex (VirtuSphere.UnownedReport.Tests.ps1),
 * so their layout (one `const NAME = <integer>;` per line) is part of the contract.
 */

require_once __DIR__ . '/constants.php';
require_once __DIR__ . '/repo/mecm_provenance.php';

const VIRTUSPHERE_MECM_UNOWNED_REPORT_SCHEMA_VERSION = 1;
const VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_ENTRIES = 500;
const VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_PROBED = 200;
const VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_BODY_BYTES = 262144;
const VIRTUSPHERE_MECM_UNOWNED_REPORT_VM_ID_MAX = 2147483647;

/** The closed refusal tokens of the validator; every 400 body names one of them. */
const VIRTUSPHERE_MECM_UNOWNED_REPORT_ERRORS = [
    'unknown_field',
    'missing_field',
    'unsupported_schema',
    'invalid_run_id',
    'invalid_entries',
    'too_many_entries',
    'invalid_entry',
    'invalid_vm_id',
    'invalid_rollout_revision',
    'duplicate_vm_id',
    'invalid_probed',
    'too_many_probed',
    'invalid_collection_id',
    'duplicate_collection_id',
    'invalid_unowned',
    'invalid_rule',
    'unowned_not_probed',
];

/**
 * @return array{error:string,status:int}|array{report:array{schema_version:int,run_id:string,entries:list<array{vm_id:int,rollout_revision:int,probed:list<string>,unowned:list<array{collection_id:string,collection_name:string,type:string}>}>}}
 */
function mecm_unowned_report_validate(array $data): array
{
    $fields = ['schema_version', 'run_id', 'entries'];
    if (array_diff(array_keys($data), $fields) !== []) {
        return mecm_unowned_report_error('unknown_field');
    }
    if (array_diff($fields, array_keys($data)) !== []) {
        return mecm_unowned_report_error('missing_field');
    }
    if ($data['schema_version'] !== VIRTUSPHERE_MECM_UNOWNED_REPORT_SCHEMA_VERSION) {
        return mecm_unowned_report_error('unsupported_schema');
    }
    $runId = $data['run_id'];
    if (!is_string($runId) || preg_match(VIRTUSPHERE_RUN_ID_PATTERN, $runId) !== 1) {
        return mecm_unowned_report_error('invalid_run_id');
    }
    $rawEntries = $data['entries'];
    if (!is_array($rawEntries) || !array_is_list($rawEntries)) {
        return mecm_unowned_report_error('invalid_entries');
    }
    if (count($rawEntries) > VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_ENTRIES) {
        return mecm_unowned_report_error('too_many_entries');
    }

    $entries = [];
    $seen = [];
    foreach ($rawEntries as $rawEntry) {
        $entry = mecm_unowned_report_entry($rawEntry);
        if (is_string($entry)) {
            return mecm_unowned_report_error($entry);
        }
        // One entry per VM: a second one is a broken producer, not a second
        // observation the portal could choose between.
        if (isset($seen[$entry['vm_id']])) {
            return mecm_unowned_report_error('duplicate_vm_id');
        }
        $seen[$entry['vm_id']] = true;
        $entries[] = $entry;
    }

    return ['report' => [
        'schema_version' => VIRTUSPHERE_MECM_UNOWNED_REPORT_SCHEMA_VERSION,
        'run_id' => $runId,
        'entries' => $entries,
    ]];
}

/**
 * @return array{vm_id:int,rollout_revision:int,probed:list<string>,unowned:list<array{collection_id:string,collection_name:string,type:string}>}|string
 *   the entry, or its refusal token
 */
function mecm_unowned_report_entry(mixed $entry): array|string
{
    $fields = ['vm_id', 'rollout_revision', 'probed', 'unowned'];
    if (!is_array($entry) || ($entry !== [] && array_is_list($entry))
        || array_diff(array_keys($entry), $fields) !== [] || array_diff($fields, array_keys($entry)) !== []
    ) {
        return 'invalid_entry';
    }
    $vmId = $entry['vm_id'];
    if (!is_int($vmId) || $vmId < 1 || $vmId > VIRTUSPHERE_MECM_UNOWNED_REPORT_VM_ID_MAX) {
        return 'invalid_vm_id';
    }
    $revision = $entry['rollout_revision'];
    if (!is_int($revision) || $revision < 1) {
        return 'invalid_rollout_revision';
    }

    $rawProbed = $entry['probed'];
    if (!is_array($rawProbed) || !array_is_list($rawProbed)) {
        return 'invalid_probed';
    }
    if (count($rawProbed) > VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_PROBED) {
        return 'too_many_probed';
    }
    $probed = [];
    foreach ($rawProbed as $collectionId) {
        if (!mecm_unowned_report_collection_id_valid($collectionId)) {
            return 'invalid_collection_id';
        }
        if (isset($probed[$collectionId])) {
            return 'duplicate_collection_id';
        }
        $probed[$collectionId] = true;
    }

    $rawUnowned = $entry['unowned'];
    if (!is_array($rawUnowned) || !array_is_list($rawUnowned)) {
        return 'invalid_unowned';
    }
    $unowned = [];
    $unownedIds = [];
    foreach ($rawUnowned as $rawRule) {
        $rule = mecm_unowned_report_rule($rawRule);
        if (is_string($rule)) {
            return $rule;
        }
        // Only what this run actually read can be called present without
        // provenance; a rule outside the probed set is a producer error.
        if (!isset($probed[$rule['collection_id']])) {
            return 'unowned_not_probed';
        }
        if (isset($unownedIds[$rule['collection_id']])) {
            return 'duplicate_collection_id';
        }
        $unownedIds[$rule['collection_id']] = true;
        $unowned[] = $rule;
    }

    return [
        'vm_id' => $vmId,
        'rollout_revision' => $revision,
        'probed' => array_map('strval', array_keys($probed)),
        'unowned' => $unowned,
    ];
}

/** @return array{collection_id:string,collection_name:string,type:string}|string the rule, or its refusal token */
function mecm_unowned_report_rule(mixed $rule): array|string
{
    $fields = ['collection_id', 'collection_name', 'type'];
    if (!is_array($rule) || ($rule !== [] && array_is_list($rule))
        || array_diff(array_keys($rule), $fields) !== [] || array_diff($fields, array_keys($rule)) !== []
    ) {
        return 'invalid_rule';
    }
    if (!mecm_unowned_report_collection_id_valid($rule['collection_id'])) {
        return 'invalid_collection_id';
    }
    $name = $rule['collection_name'];
    // The same bounds the provenance report holds (mecm_rule_report_entry), but
    // exact: the sync sends the collection name as MECM holds it, untrimmed.
    if (!is_string($name) || $name === '' || $name !== trim($name) || mb_strlen($name) > 255
        || preg_match('/[\x00-\x1F\x7F]/u', $name) !== 0
    ) {
        return 'invalid_rule';
    }
    $type = $rule['type'];
    if (!is_string($type) || !in_array($type, VIRTUSPHERE_MECM_RULE_TYPES, true)) {
        return 'invalid_rule';
    }

    return ['collection_id' => (string) $rule['collection_id'], 'collection_name' => $name, 'type' => $type];
}

/** A CollectionID as the provenance stores it: 1 to 16 printable ASCII characters, no blank. */
function mecm_unowned_report_collection_id_valid(mixed $collectionId): bool
{
    return is_string($collectionId) && preg_match('/\A[\x21-\x7E]{1,16}\z/', $collectionId) === 1;
}

/** @return array{error:string,status:int} */
function mecm_unowned_report_error(string $code): array
{
    return ['error' => $code, 'status' => 400];
}
