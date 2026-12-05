# database implementation reference

Read only the owner sections relevant to the change. These detailed contracts are shared by all agent adapters. Paths refer to the repository or Docker/WebAPI as in the source contract. Commands in the reference identify underlying checks; the public execution entry remains scripts/check.ps1 according to AGENTS.md and docs/QA.md.

## R1 Schema changes must be idempotent, utf8mb4, and preflight data blockers before DDL. Fresh struk

Schema changes must be idempotent, utf8mb4, and preflight data blockers before DDL. Fresh `struktur.sql` and live migrations must converge to the same shape.

Migration `0059_ansible_host_identity` grants one-time accept-new only to existing Ansible credentials. Follow the supported upgrade combination in `docs/operations/upgrade-recovery.md`: portal and workers are not released while migrations are pending. Fresh schema/new credential inserts explicitly default to no upgrade eligibility. The marker comes after the nullable identity/observation columns, so interrupted DDL can be retried without clearing an existing pin or regranting a consumed exception. Its temporary default of 1 bridges interrupted DDL; the new credential writer explicitly inserts 0 even during that interval. An old application writing credentials during this schema transition is outside the supported upgrade contract. Pins and their initial audit commit together; observed mismatches are separate from the anchor. Confirmation carries credential revision plus old pin.

## R2 ESXi object-name columns use binary collation because case and raw Unicode are operative identi

ESXi object-name columns use binary collation because case and raw Unicode are operative identity. Inventory name semantics, freshness and observation are updated per kind in the same cache transaction; one kind cannot upgrade another, and the VLAN catalog must not retire against semantics-1 evidence. Interface VLAN writers route through `lib/repo/vm_network.php`, preserve effective MACs and take the mission/active-job lock before validating the proposed fingerprint.

## R3 PHP constants in Docker/WebAPI/lib/ are the SSoT for ENUM value sets; the struktur.sql and migr

PHP constants in `Docker/WebAPI/lib/` are the SSoT for ENUM value sets; the `struktur.sql` and `migrate.php` ENUM columns are order-exact mirrors. Run `sh scripts/check-enum-sync.sh` after touching a mirrored ENUM or its constants (ADR-0016); it also runs quietly at session start. The `deploy_jobs.status` mirrors in `migrate.php` (0001, 0019, 0031) carry the current set; migration 0065 added `outcome_unknown` and its `stale_heartbeat` CHECK branch, migration 0071 (U-01) widened that branch to `ansible_connection_lost`; the CHECK text lives only in `struktur.sql` and the migration that last replaced it. The status preflight derives its allowed set from `VIRTUSPHERE_DEPLOY_JOB_ACTIVE_STATUSES` and `VIRTUSPHERE_DEPLOY_JOB_TERMINAL_STATUSES`, so older code stops before any DDL once a row carries a value it does not know.

## R4 The effective MECM rollout hostname is globally unique through deploy_vm_hostname_claims, not t

The effective MECM rollout hostname is globally unique through `deploy_vm_hostname_claims`, not through a preceding `SELECT`: two missions created in parallel both read "free" and both write. `hostname_key` is the primary key in `ascii_bin`, holding the output of `mecm_hostname_key()` so PHP and the column compare the same bytes; putting the case folding in a collation would be a second, differently-answering copy of the rule. `repo_vm_hostname_claims_sync()` is the ONLY writer, pinned by `MecmRolloutContractTest`. One VM may legitimately hold two keys at once, its frozen rollout name and its new desired name, and another VM may take the old one only in the reset commit, because the old Windows machine answers to it until then. Templates hold no claim, no revision and no tombstone. `REPO_VM_COLUMNS` carries no rollout runtime and must not: that list is what a template capture, a template clone and the mission JSON export copy field by field.

## R5 Logical backup is the only supported recovery stream; MySQL binlog is disabled.

`scripts/backup.sh`, its timestamp-matched manifest/config/database triplet and
`scripts/restore_test.sh` own the recovery contract (ADR-0017). With a stored
backup certificate both archives are `*.cms` envelopes (amendment 5); the drill
decrypts them only with `VIRTUSPHERE_BACKUP_PRIVATE_KEY`. An optional
`VIRTUSPHERE_BACKUP_RECIPIENT_SHA256` in `.env` (amendment 6) must match the
stored certificate or the run fails; the drill does not read it. The drill
accepts a triplet only when its manifest lists exactly the chosen archive names;
decrypted copies belong in a working directory outside `Docker/backups/` and are
deleted after the restore. Plaintext temp files of a killed run are swept under
the lock on the next run. There is no
replication or point-in-time-recovery consumer, so Compose starts MySQL with
`mysqld --skip-log-bin`. Disabling does not authorize direct deletion of old
binlog files from the data directory. Enabling it again requires a separately
accepted archive, retention and restore proof.

Both restore paths import only into the final MySQL server. With an empty data
directory the image first runs a temporary init server that answers only on the
socket; the drill therefore waits on a TCP probe (`--protocol=TCP`, bounded by
`MYSQL_READY_SECONDS` in `scripts/restore_test.sh`) and ends as a missing
prerequisite without importing, and the production runbook starts MySQL with
`docker compose up -d --wait mysql`, whose healthcheck pings `127.0.0.1`
(`docs/operations/backup.md` step 3, ADR-0017 amendment 7).

The drill's throwaway network always has a fixed subnet (default in
`RESTORE_SUBNET_DEFAULT`, override `VIRTUSPHERE_RESTORE_SUBNET`) and is created
only after the host routes and established connections show no overlap
(ADR-0017 amendment 8). In the backup directory the drill writes nothing but its
own record, `status/restore-drill.jsonl`, after a passed run with a clean
cleanup; `lib/backup_evidence.php` is its only reader (ADR-0021 amendment 2).

## R6 Audit category pagination uses the composite category/id index.

`deploy_logs_category_lookup` is exactly `(category, id)`. Migration 0054
replaces the earlier category-only shape under the same name: retaining both
made MariaDB prefer the shorter index and inspect thousands of rows for a
51-row keyset window. Fresh `struktur.sql` and live migration converge on the
same index. The portal orders audit windows by the primary identity, not by the
non-unique timestamp; do not introduce OFFSET or a second competing category
index.

## R7 Package-report identity, replay and retention

Migration 0056 and the matching fresh schema own ADR-0044 persistence. Each
`deploy_vms` row receives one immutable `package_report_generation`; the
singleton `deploy_package_report_state.acceptance_generation` is rotated only
by `lib/package_report_restore_converge.php` in the supported restore workflow,
after migrations and before the webserver starts. A first accepted event creates
the permanent
minimal `(run_id, expires_at)` marker and its diagnostic run in one transaction.
Diagnostic runs, events and step projections share the immutable 90-day expiry
and are purged by the maintenance retention job; markers are never cascaded or
removed by routine retention.
The repository admits indices 1..256 as normal details, one distinct
first-failure projection and one completion core, with closed event fingerprints
and no replay-based timestamp extension.

## R8 Package-report reads keep expiry, identity and counts together

`lib/repo/package_run_reads.php` scopes detail and step reads by exact VM/run
identity and the still-live marker. `lib/repo/package_run_search.php` applies
one normalized predicate to the list and the run/distinct-VM counts inside a
single transaction, then pages by `(first_received_at,id)` with a 50-row
window. First receipt is the date filter's UTC axis; last stored evidence is
separate. Search `%`, `_` and `!` are literal, exact package/version remains
binary, and a similar-error predicate binds category and known child code to
the same first-failure row. Neither a GET nor a count extends retention or
reconstructs a run from its permanent replay marker.

## R9 Deploy VM prestate is an immutable per-job journal, not a history backfill

Migration 0060 creates `deploy_job_vm_states`, keyed by durable `id` with unique `(job_id, vm_id)`. `lifecycle_before` and `mecm_before` are captured once and never overwritten (the one exception is a token rename: migration 0070 renamed a stored `failed` to `deploy_failed` in `mecm_before` together with the VM and its status events, so restore and sweep compare like with like; the captured fact is unchanged); `marked_deploying`, `esxi_touched`, `create_launch_intent` and `touch_phase` record the current job's evidence. There is no historical backfill. A sweep chooses the newest owner by journal `id`, then checks that job's generation still matches `deploy_runtime_identity` before writing the VM. A missing or stale-generation journal proves no authority to repair. Failure/cancel/reaper/sweep consumers share the same locked journal decision, and imported successful VM IDs remain excluded.

## R10 VM host binding is evidence, never a guess

Migration 0061 adds `vm_bound_credential_id` (FK, `ON DELETE SET NULL`) and `vm_bound_esxi_host` to `deploy_vms`, after `vm_instance_uuid`. Only the two identity writers set them (create success commit, MAC export identity write). The backfill takes the newest succeeded or skipped create unit whose UUID equals the stored one and copies its job's access and that access's host, but only when the access has not been updated since the unit finished; everything else stays NULL. Clones, templates and mission exports never copy them.

## R11 A job's actual start is written once by its first claim

Migration 0062 adds `deploy_jobs.started_at` (UTC `DATETIME`, after `scheduled_at`). `repo_claim_next_deploy_job()` sets it with `COALESCE(started_at, UTC_TIMESTAMP())` in the claim CAS, so a later re-claim never moves it; `locked_at` is not a substitute because every terminal transition clears it. There is no backfill and no expiry: `deploy_job_late_start_minutes()` (`lib/deploy_late_start.php`) owns the threshold `VIRTUSPHERE_DEPLOY_LATE_START_THRESHOLD_MINUTES` and the one late/not-late decision for list, job log and claim line (FM-E3).

## R12 A remembered ESXi access file is removed at the next contact on its own target

Migration 0064 adds `deploy_remote_secret_files` (`job_id`, `credential_ansible_id`, `remote_dir`, `target_host`, `target_port`, `target_fingerprint`, `uploaded_at`, `last_attempt_at`, `lease_until`, unique on `job_id` and `remote_dir`). A row means: `accounts.yml` may still be on the Ansible host `target_host`:`target_port` with the pinned host key `target_fingerprint` under `remote_dir`, and its removal is not confirmed. `deploy_remote_secret_remember()` (`lib/deploy_remote_secret.php`) writes the row before every upload that carries the file and reads the target from the credential row at that moment; a second upload of the same job directory to another target is refused. `deploy_remote_secret_forget()` deletes the row only after the host confirmed the removal: exit 0 plus the state line `removed` or `absent` of `ansible_remote_secret_remove_command()`. A failed removal sets `last_attempt_at` and clears `lease_until`. `job_id` deliberately has no foreign key to the job, so a mission delete leaves the row and the file for the next contact. `credential_ansible_id` references `deploy_credentials(id)` with `ON DELETE SET NULL`; a row whose credential was deleted cannot be resolved by any contact. The next contact sweeps only rows of its own credential whose target equals the credential's target now, whose job is not active (a missing job counts as inactive) and whose lease is not running, rows never tried first and then by `last_attempt_at`. Rows on another target stay and are named in the worker's error log. There is no backfill: files uploaded before migration 0064 are not remembered.

K21-F (ADR-0046) adds three rules on the same table, without a new column. `repo_remote_secret_fence_credential_change()` (`lib/repo/deploy_remote_secret_fence.php`) refuses a delete or a target change (type, host, effective port, pinned key) of a credential while any of its rows is open, in the writer's transaction after the job lock of the create fence; a password, name or username change on the same target passes. `deploy_remote_secret_remember()` locks the same credential row, so a remember and a target change serialise. `repo_remote_secret_acknowledge()` deletes the open rows of one credential (or of `credential_ansible_id IS NULL`) on one host and port, except rows under a running lease and rows of an active job, and writes `deploy.remote_secret_acknowledged` in the same `repo_transaction()`; zero rows write nothing. The System status notice (`repo_remote_secret_notice_groups()`, `lib/repo/deploy_remote_secret_notice.php`) only reads: orphaned and moved rows are due at once, overdue rows after `VIRTUSPHERE_REMOTE_SECRET_NOTICE_AFTER_SECONDS`, and leased or active rows are never due.

## R13 Create attempts, failure origin, failed step and audit VM references

- Migration 0066 gives `deploy_create_vm_results` an `attempt` (1 to `VIRTUSPHERE_CREATE_MAX_ATTEMPTS`) and the first attempt's `first_error_code`, `first_error_detail` and `first_async_jid`. A CHECK keeps them a unit: attempt 1 carries none, a later attempt all three. The row stays the same row, because the position is the identity portal, log and retry share; the attempt only derives the step key and async directory (`create.vm.<n>.attemptN`).
- Migration 0067 adds `error_detail_from_host` (NULL, 0 or 1, only with an `error_detail`). The status reader decides the origin when it writes; no reader compares the text (i18n R13).
- Migration 0068 adds `deploy_jobs.failed_step` (`powercycle`, `export`, `start`, `autostart` or NULL), written in the same terminal write as `last_error`. Only a retry of a failed full pipeline with a complete export reads it to resume at start or autostart.
- Migration 0069 creates `deploy_log_vm_refs` (`vm_id`, `log_id`), filled by `audit_event()` in the audit row's transaction from the context's `vm_ids` and backfilled once from stored rows. Its foreign key to `deploy_logs` cascades, so log retention removes the references with their row; there is no foreign key to `deploy_vms`, because a bulk delete names VMs that are gone. The VM chronicle reads it.

## R14 Device-sync causes: one row per VM, replaced only on an explicit complete report

Migration 0072 and the matching fresh schema own `deploy_vm_sync_causes` (MX1): primary key `vm_id` with a cascading foreign key to `deploy_vms`, `code` from `VIRTUSPHERE_DEVICE_SYNC_CAUSES`, the reported `rollout_revision`, the writing `run_id` and server time `observed_at`. `lib/repo/vm_sync_causes.php` is the only writer, reader and purge (`DeviceSyncCauseContractTest` derives that from every PHP file). It never writes `deploy_vms`, inserts only through a conditional `INSERT ... SELECT` on the VM's current revision and device-list predicate, and replaces the rows of other runs only when the producer says `complete = true`, in the same transaction. The reader hides a row whose revision is no longer the VM's; `retention:device_sync_causes` removes rows not observed for `VIRTUSPHERE_DEVICE_SYNC_CAUSE_RETENTION_DAYS`. A restore needs no step of its own: the next complete report replaces what the dump carried.

## R15 The sign-in counter stores a name key, and a local lock binds name and address

Migration 0073 (SEC3) and `lib/auth_rate_limit.php` own `deploy_login_attempts`. Its `username` column holds `auth_login_name_key()` (HMAC-SHA-256 under APP_KEY over source and lowercased name) for every row, known account or not; the typed name is never stored, and no budget depends on whether the account exists. A local name is counted per source address (`auth_login_budget_is_per_address()`), so an anonymous caller cannot lock out another account (C-04c); a directory name keeps one budget across addresses, because the domain controller locks the account domain-wide. The IP budget is unchanged. `deploy_users.locked_until` is never set and never read as a lock (a local sign-in only clears it to NULL); the users page derives the lock end from the counter (`auth_local_login_lock_ends()`), and "clear lock" deletes the counted failures (`auth_clear_local_login_lock()`). The migration deletes rows without the key shape and clears old locks (class N). The sign-in history lives in the `auth` audit channel, not here.

## R16 Rules without provenance: observations per VM and CollectionID, never ownership

Migration 0074 and the matching fresh schema own `deploy_vm_mecm_unowned_rules` (TS1-K8, ADR-0034 Amendment 11): one row per `(vm_id, collection_id)` (unique key, cascading foreign key to `deploy_vms`) with the collection's name and type as the device sync read them, the reported `rollout_revision`, the writing `run_id` and server time `observed_at`. `lib/repo/mecm_unowned_rules.php` is the only writer, reader and purge (`MecmUnownedRulesContractTest` derives that from every PHP file). It never writes `deploy_vms`, inserts only through a conditional `INSERT ... SELECT` on the VM's current revision, compares CollectionIDs with `BINARY` as `deploy_vm_mecm_rules` stores them, and deletes a VM's rows of another revision at its next accepted entry. The reader hides rows of another revision and rows that meanwhile have a provenance row in `deploy_vm_mecm_rules`. A row is never provenance: only the adoption (`repo_mecm_unowned_rule_adopt()`) turns one into a `deploy_vm_mecm_rules` row with origin `explicitly_adopted` and deletes it in the same transaction. There is no time-based retention (user decision K8-4); a restore needs no step of its own, because the next report of the sync corrects what the dump carried.

## R17 The last full scan's duration is written only by a report that says so

Migration 0075 (SY3-a, MECM-B) and the fresh schema add `deploy_integration_heartbeats.last_full_scan_duration_ms`. `repo_run_report_write_completed()` in `lib/repo/heartbeats.php` is the only writer: it sets the column to the reported `duration_ms` only when the summary carries `scan` = `full` (autoimporter/2.5); a retry, a no-op run and a report of an older script leave it, a legacy heartbeat clears it with the other completion fields, and a `started` report keeps it like `last_duration_ms`. `virtusphere_run_grace_seconds()` in `lib/status_evidence.php` reads the larger of both durations. Additive (class A): older code neither reads nor writes the column, no backfill. A restore needs no step of its own; the next full scan writes the value again.

## R18 The MECM name hits are display data with one owner and a fence on binding, revision and key

Migration 0076 (AW4, ADR-0043 Amendment 4) and the matching fresh schema own `deploy_vm_mecm_name_hits`: one row per VM (`vm_id` primary key, cascading foreign key to `deploy_vms`) with the `hostname_key` (`mecm_hostname_key()`, `ascii_bin`), the reported `rollout_revision`, `device_count`, the named `devices` as compact JSON `[{"resource_id":<int>,"has_mac":<bool>}]` (at most five, `VARCHAR(512)`), the writing `run_id` and server time `observed_at`. `lib/repo/vm_mecm_name_hits.php` is the only writer, reader and purge (`MecmNameHitsContractTest` derives that from every PHP file). It never writes `deploy_vms` and inserts only through a conditional `INSERT ... SELECT` that repeats: VM still unbound (`mecm_id` empty), the reported revision current, the reported hostname key equal to the key of `mecm_rollout_hostname`. A report with `complete = true` deletes the rows of other runs. The reader hides rows that are no longer admissible (bound, reset, renamed, template), so no writer has to clean them up at those moments. Retention is `VIRTUSPHERE_MECM_NAME_CHECK_RETENTION_DAYS` (7) through the maintenance task `mecm_name_hits`. Additive (class A): older code neither reads nor writes the table; a restore needs no step of its own, the next report corrects what the dump carried.
