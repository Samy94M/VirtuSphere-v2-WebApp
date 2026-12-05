<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\RunInSeparateProcess;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/repo/helpers.php';
require_once dirname(__DIR__, 2) . '/lib/deploy_recovery_actions.php';

/**
 * AW2: the refusal of a lost lock conflict claims "nothing changed". That
 * holds only when the attempt was the outermost transaction, because only
 * then has repo_transaction() rolled everything back. Inside an outer
 * transaction, and for any other database error, the exception goes on to
 * the caller unchanged. The refusal itself ends the request (redirect, exit),
 * so DeployRecoveryLockConflictTest proves it in a process of its own; here
 * each propagation case runs in a separate process too, so a refusal given
 * by mistake ends that child without a result, which PHPUnit reports as an
 * error instead of silently ending the whole run.
 */
final class DeployRecoveryRefuseLockConflictTest extends TestCase
{
    #[RunInSeparateProcess]
    public function testALockConflictInsideAnOuterTransactionIsNotRefused(): void
    {
        $connection = mysqli_init();
        self::assertInstanceOf(mysqli::class, $connection);
        repo_transaction_depth($connection, 1);
        try {
            $this->assertPropagates($connection, 1205);
            $this->assertPropagates($connection, 1213);
        } finally {
            repo_transaction_depth($connection, -1);
        }
    }

    #[RunInSeparateProcess]
    public function testAnotherDatabaseErrorIsNotRefused(): void
    {
        $connection = mysqli_init();
        self::assertInstanceOf(mysqli::class, $connection);
        $this->assertPropagates($connection, 2013);
    }

    public function testTheAttemptsResultIsReturned(): void
    {
        $connection = mysqli_init();
        self::assertInstanceOf(mysqli::class, $connection);
        self::assertSame(7, deploy_recovery_refuse_lock_conflict($connection, 'remote_review_document', ['job' => 1], 'deploy.recovery_flash_documented_lock_conflict', 'deploy_log.php?id=1', static fn (): int => 7));
    }

    private function assertPropagates(mysqli $connection, int $code): void
    {
        $thrown = null;
        try {
            deploy_recovery_refuse_lock_conflict($connection, 'remote_review_document', ['job' => 1], 'deploy.recovery_flash_documented_lock_conflict', 'deploy_log.php?id=1', static function () use ($code): int {
                throw new mysqli_sql_exception('fixture', $code);
            });
        } catch (mysqli_sql_exception $exception) {
            $thrown = $exception;
        }
        self::assertInstanceOf(mysqli_sql_exception::class, $thrown, 'the exception reaches the caller');
        self::assertSame($code, $thrown->getCode());
    }
}
