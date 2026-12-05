<?php

declare(strict_types=1);

/**
 * AW4 (06.12.2026): the MECM devices that already carry the Windows hostname of
 * a VM not yet bound to MECM, as the device sync last reported them through
 * `mecm_report.php?action=reportNameCheck` (ADR-0043 Amendment 4).
 *
 *  - `vm_id` is the primary key: one hit per VM. The foreign key cascades, so
 *    deleting a VM removes its hit; the writer never inserts for a VM that is gone
 *    (conditional INSERT ... SELECT in lib/repo/vm_mecm_name_hits.php).
 *  - `hostname_key` and `rollout_revision` are what the sync checked. A rename, a
 *    reset or the binding makes the reader ignore the row.
 *  - `device_count` is how many MECM devices carry the name, `devices` names at
 *    most five of them as compact ASCII JSON (`resource_id`, `has_mac`).
 *  - `run_id` is the sync run that last wrote the row; a complete report replaces
 *    every row of other runs. `observed_at` drives the 7-day retention.
 *
 * Additive (class A in docs/operations/upgrade-recovery.md): an older portal
 * neither reads nor writes the table. No backfill. Idempotent through
 * CREATE TABLE IF NOT EXISTS.
 */
function migrate_0076_mecm_name_hits(mysqli $db): void
{
    $db->query('CREATE TABLE IF NOT EXISTS deploy_vm_mecm_name_hits (
        vm_id INT NOT NULL,
        hostname_key VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
        rollout_revision BIGINT UNSIGNED NOT NULL,
        device_count INT UNSIGNED NOT NULL,
        devices VARCHAR(512) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
        run_id CHAR(32) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
        observed_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
        PRIMARY KEY (vm_id),
        INDEX deploy_vm_mecm_name_hits_observed (observed_at),
        CONSTRAINT fk_deploy_vm_mecm_name_hits_vm FOREIGN KEY (vm_id) REFERENCES deploy_vms(id) ON DELETE CASCADE
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
}
