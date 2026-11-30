<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/repo/deploy_jobs.php';

/**
 * A staggered group never derives its slots from a start it cannot read.
 *
 * strtotime() answers false for an unreadable text, and false plus an offset is
 * a moment in 1970: the horizon guard passes it and every job of the group is
 * due at once. The connection is never opened, so a passing test also proves
 * that the refusal comes before the first query.
 */
final class DeployGroupStartTimeTest extends TestCase
{
    public function testAnUnreadableStartIsRefusedBeforeTheFirstQuery(): void
    {
        $db = mysqli_init();
        self::assertInstanceOf(mysqli::class, $db);

        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('The group start is not a readable UTC time.');
        repo_enqueue_deploy_group($db, 1, 1, 1, 1, ['mode' => VIRTUSPHERE_DEPLOY_STAGGER_MODES[0]], 'not a time', VIRTUSPHERE_DEPLOY_STAGGER_MIN);
    }
}
