<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

/**
 * The option errors of lib/create_history_review_cli.php.
 *
 * getopt() returns a list for an option given twice. That value is a format
 * error like any other: the one sentence an operator can act on, exit 2, and no
 * PHP warning about an array in front of it. All of it happens before the CLI
 * opens a database connection, so the host name that resolves nowhere (RFC 2606)
 * is only the proof that it stays that way.
 */
final class CreateHistoryReviewCliTest extends TestCase
{
    /** @return iterable<string, array{list<string>, string}> */
    public static function refusedOptions(): iterable
    {
        $before = '--before must use UTC format YYYY-MM-DDTHH:MM:SSZ.';
        $jobId = '--job-id must be a positive integer.';
        yield 'before given twice' => [['--before=2026-01-01T00:00:00Z', '--before=2026-01-02T00:00:00Z'], $before];
        yield 'before not a time' => [['--before=yesterday'], $before];
        yield 'job id given twice' => [['--job-id=1', '--job-id=2'], $jobId];
        yield 'job id zero' => [['--job-id=0'], $jobId];
        yield 'job id not a number' => [['--job-id=abc'], $jobId];
    }

    /** @param list<string> $options */
    #[PHPUnit\Framework\Attributes\DataProvider('refusedOptions')]
    public function testARefusedOptionNamesItsFormatAndNothingElse(array $options, string $message): void
    {
        $process = proc_open(
            [PHP_BINARY, dirname(__DIR__, 2) . '/lib/create_history_review_cli.php', ...$options],
            [1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
            $pipes,
            dirname(__DIR__, 2),
            array_merge($_ENV, getenv(), ['DB_HOST' => 'vs-smoke-unreachable.invalid'])
        );
        self::assertIsResource($process, 'could not start the CLI');
        $stdout = (string) stream_get_contents($pipes[1]);
        $stderr = (string) stream_get_contents($pipes[2]);
        fclose($pipes[1]);
        fclose($pipes[2]);
        $exitCode = proc_close($process);

        self::assertSame('', $stdout);
        self::assertSame($message, trim($stderr));
        self::assertSame(2, $exitCode);
    }
}
