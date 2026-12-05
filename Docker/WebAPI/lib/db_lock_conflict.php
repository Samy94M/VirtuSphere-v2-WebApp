<?php

declare(strict_types=1);

/**
 * The MySQL errors that mean "another transaction held the same rows" (AW2, H2).
 *
 * 1213 (ER_LOCK_DEADLOCK): MySQL broke a lock cycle and rolled back the whole
 * transaction of this connection. 1205 (ER_LOCK_WAIT_TIMEOUT): a statement
 * waited out `innodb_lock_wait_timeout`; without `innodb_rollback_on_timeout`
 * only that statement is rolled back, so the transaction is in a state its
 * caller did not plan for. Either way the unit of work cannot continue, and a
 * caller inside `repo_transaction()` must let it propagate so the outermost
 * call rolls everything back.
 *
 * This list has one owner. Every `lib/` caller asks db_is_lock_conflict();
 * `DbLockConflictOwnerContractTest` derives from the source that the two codes
 * appear nowhere else as a lock conflict.
 */
const VIRTUSPHERE_DB_LOCK_CONFLICT_CODES = [1213, 1205];

/** True when $exception is a MySQL deadlock (1213) or lock wait timeout (1205). */
function db_is_lock_conflict(Throwable $exception): bool
{
    return $exception instanceof mysqli_sql_exception
        && in_array($exception->getCode(), VIRTUSPHERE_DB_LOCK_CONFLICT_CODES, true);
}
