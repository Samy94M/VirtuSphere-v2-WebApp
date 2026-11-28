<?php

declare(strict_types=1);

/**
 * TS1-K8 (28.11.2026, ADR-0034 Amendment 11): MECM membership rules that the
 * device sync found present and desired but without provenance
 * (`reportUnownedMemberships`). One row per VM and CollectionID.
 *
 *  - The columns of the rule match deploy_vm_mecm_rules (migration 0033), so the
 *    reader can compare the two tables and an adoption copies the row as it is.
 *  - `rollout_revision` is the revision the sync read from getDeviceList. A reset
 *    raises the VM's revision; the reader then hides the row and the next report
 *    of that VM deletes it.
 *  - `run_id` is the device-sync run that last saw the rule, `observed_at` the
 *    server time of that report. There is no time-based retention: a leftover
 *    rule stays the best information until the sync probes that collection again,
 *    the VM is reset or deleted (the foreign key cascades), or an operator
 *    adopts it (user decision K8-4, 28.11.2026).
 *
 * Additive (class A in docs/operations/upgrade-recovery.md): an older portal
 * neither reads nor writes the table. No backfill: before this release the sync
 * reported nothing of the kind. Idempotent through CREATE TABLE IF NOT EXISTS.
 * lib/repo/mecm_unowned_rules.php is the table's only writer, reader and purge.
 */
function migrate_0074_mecm_unowned_rules(mysqli $db): void
{
    $db->query('CREATE TABLE IF NOT EXISTS deploy_vm_mecm_unowned_rules (
        id INT AUTO_INCREMENT PRIMARY KEY,
        vm_id INT NOT NULL,
        collection_id VARCHAR(16) NOT NULL,
        collection_name VARCHAR(255) NOT NULL,
        collection_type VARCHAR(16) NOT NULL,
        rollout_revision BIGINT UNSIGNED NOT NULL,
        run_id CHAR(32) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
        observed_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
        UNIQUE KEY deploy_vm_mecm_unowned_rules_unique (vm_id, collection_id),
        CONSTRAINT fk_deploy_vm_mecm_unowned_rules_vm FOREIGN KEY (vm_id) REFERENCES deploy_vms(id) ON DELETE CASCADE
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
}
