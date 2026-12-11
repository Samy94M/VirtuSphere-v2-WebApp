<?php

declare(strict_types=1);

/**
 * The one reading of a raw `--actor=<user id>` value for the command-line tools
 * that write an audit row (K22 APP_KEY rotation, CP1 claim pause).
 *
 * Only the plain decimal form of a positive id that fits the INT column of
 * deploy_logs.user_id is accepted: no sign, no leading zero, no whitespace.
 * mysqli binds an integer as a 32-bit value, so a larger id would be stored as a
 * different one.
 */
function cli_actor_user_id(string $raw): ?int
{
    if (preg_match('/^[1-9][0-9]{0,9}$/', $raw) !== 1) {
        return null;
    }
    $id = (int) $raw;

    return $id <= 2147483647 ? $id : null;
}
