<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

/**
 * What tests/phpstan/MysqliStrictReturnTypeExtension.php takes for granted.
 *
 * The extension tells PHPStan that prepare(), query() and get_result() never
 * return false and that a fetched row is a row or null. That holds only while
 * one owner opens every connection, sets the strict report mode before it does,
 * and nothing turns the mode off or asks for an unbuffered result. A second
 * connection without the mode would make the analysis green about code that
 * then runs into false.
 *
 * The sources are scanned without comments, so a sentence about the mode is
 * never taken for the mode.
 */
final class MysqliStrictModeContractTest extends TestCase
{
    private const ROOT = __DIR__ . '/../..';

    public function testOneOwnerOpensEveryConnectionInStrictMode(): void
    {
        $openers = [];
        $reports = [];
        foreach ($this->productSources() as $file => $code) {
            if (preg_match('/\bnew\s+(?:\x5C)?mysqli\s*\(|\bmysqli_(?:connect|init|real_connect)\s*\(/i', $code) === 1) {
                $openers[] = $file;
            }
            if (preg_match('/\bmysqli_report\s*\(|->report_mode\b|\bmysqli_driver\b/i', $code) === 1) {
                $reports[] = $file;
            }
        }

        self::assertSame(['lib/db.php'], $openers, 'a second place opens a connection');
        self::assertSame(['lib/db.php'], $reports, 'a second place decides the mysqli report mode');

        $db = $this->productSources()['lib/db.php'];
        $mode = strpos($db, 'mysqli_report(MYSQLI_REPORT_ERROR | MYSQLI_REPORT_STRICT);');
        $open = strpos($db, 'new mysqli(');
        self::assertIsInt($mode, 'lib/db.php no longer sets the strict report mode');
        self::assertIsInt($open);
        self::assertLessThan($open, $mode, 'the mode must be set before the connection is opened');
    }

    public function testNoResultIsFetchedUnbuffered(): void
    {
        foreach ($this->productSources() as $file => $code) {
            self::assertSame(
                0,
                preg_match('/\bMYSQLI_USE_RESULT\b|\buse_result\s*\(|\breal_query\s*\(|\bmulti_query\s*\(|\bMYSQLI_ASYNC\b/i', $code),
                $file . ' reads a result unbuffered or asynchronously; fetch_assoc() may then return false'
            );
        }
    }

    /**
     * Both configs analyse lib and portal, the second one tests and the files of the
     * WebAPI root as well. Neither
     * scans: a scanned file is part of the cache key as a whole, so one change in
     * lib would throw the tests cache away. The extension is analysed by the config
     * that loads it, because only then does a change to it invalidate that cache.
     */
    public function testTheTwoConfigsCoverTheAgreedScope(): void
    {
        $app = $this->read('phpstan.neon.dist');
        $tests = $this->read('phpstan-tests.neon.dist');

        self::assertSame(['lib', 'portal', 'tests/phpstan'], $this->listUnder('paths', $app));
        // Every PHP file in the WebAPI root (the machine API) is analysed, derived and not listed (NF2).
        self::assertSame(['lib', 'portal', 'tests', ...self::rootFiles()], $this->listUnder('paths', $tests));
        foreach ([$app, $tests] as $config) {
            self::assertDoesNotMatchRegularExpression('/^\s*scan(?:Directories|Files):/m', $config);
        }
        self::assertSame(['phpstan-baseline.neon', 'tests/phpstan/mysqli-strict.php'], $this->listUnder('includes', $app));
        self::assertSame(['phpstan-baseline.neon', 'phpstan-tests-baseline.neon'], $this->listUnder('includes', $tests));
        self::assertStringNotContainsString('ignoreErrors', $tests);
        preg_match_all('/^\s+(?:- )?(?:identifier|message|path|paths|count): *(\S+)$/m', $app, $ignored);
        self::assertSame(
            ['missingType.iterableValue', 'if.alwaysTrue', 'lib/migrate.php', '1'],
            $ignored[1],
            'the config ignores more than the agreed identifier and the one finding of the released migration 0034'
        );
        self::assertStringNotContainsString('path: tests/', $this->read('phpstan-baseline.neon'));
    }

    /**
     * The annotation that gives a root file its connection is true: mysql.php is
     * loaded, and it takes the connection from the one owner.
     */
    public function testARootFileTakesItsConnectionFromTheOwner(): void
    {
        $sources = $this->productSources();
        self::assertMatchesRegularExpression('/\$connection\s*=\s*db\(\);/', $sources['mysql.php']);
        $users = [];
        foreach (self::rootFiles() as $file) {
            if ($file === 'mysql.php' || preg_match('/\$connection\b/', $sources[$file]) !== 1) {
                continue;
            }
            $users[] = $file;
            $load = strpos($sources[$file], "require_once __DIR__ . '/mysql.php';");
            self::assertIsInt($load, $file . ' uses $connection without mysql.php');
            self::assertLessThan(strpos($sources[$file], '$connection'), $load, $file);
            self::assertDoesNotMatchRegularExpression('/\$connection\s*=[^=]/', $sources[$file], $file . ' replaces the connection');
            self::assertSame(1, substr_count($this->read($file), '/** @var mysqli $connection Provided by mysql.php. */'), $file);
        }
        self::assertGreaterThan(5, count($users), 'zero-match');
    }

    /** @return list<string> */
    private static function rootFiles(): array
    {
        $files = array_map('basename', glob(self::ROOT . '/*.php') ?: []);
        sort($files);
        self::assertContains('mysql.php', $files);
        self::assertContains('mecm-api.php', $files);

        return $files;
    }

    private static function withoutComments(string $file): string
    {
        $code = '';
        foreach (token_get_all((string) file_get_contents($file)) as $token) {
            $code .= is_array($token) ? (in_array($token[0], [T_COMMENT, T_DOC_COMMENT], true) ? ' ' : $token[1]) : $token;
        }

        return $code;
    }

    /** @return array<string, string> path relative to the WebAPI root => source without comments */
    private function productSources(): array
    {
        $sources = [];
        foreach (self::rootFiles() as $file) {
            $sources[$file] = self::withoutComments(self::ROOT . '/' . $file);
        }
        foreach (['lib', 'portal'] as $directory) {
            $files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator(self::ROOT . '/' . $directory, FilesystemIterator::SKIP_DOTS));
            foreach ($files as $file) {
                if (!$file instanceof SplFileInfo || $file->getExtension() !== 'php') {
                    continue;
                }
                $sources[strtr(substr($file->getPathname(), strlen(self::ROOT) + 1), DIRECTORY_SEPARATOR, '/')] = self::withoutComments($file->getPathname());
            }
        }
        self::assertArrayHasKey('lib/db.php', $sources);
        ksort($sources);

        return $sources;
    }

    /** @return list<string> */
    private function listUnder(string $key, string $neon): array
    {
        self::assertSame(1, preg_match('/^\s*' . $key . ':\n((?:\s+(?:-|#).*\n)+)/m', $neon, $block), $key . ' not found');
        preg_match_all('/^\s+- (\S+)$/m', $block[1], $entries);

        return $entries[1];
    }

    private function read(string $file): string
    {
        $content = file_get_contents(self::ROOT . '/' . $file);
        self::assertIsString($content);

        return $content;
    }
}
