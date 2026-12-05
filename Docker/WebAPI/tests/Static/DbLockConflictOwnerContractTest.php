<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/db_lock_conflict.php';

/**
 * AW2 (H2 of the AU15 review): the MySQL codes of a lock conflict, deadlock
 * 1213 and lock wait timeout 1205, have one owner, `lib/db_lock_conflict.php`.
 * Until AW2 the list `[1213, 1205]` stood four times in lib/ (password rehash,
 * status events, progress watch, recovery actions) with nothing keeping the
 * copies equal.
 *
 * The scan is lexical (token_get_all): an integer literal 1213 or 1205 in any
 * production PHP file other than the owner is a second copy, whatever form it
 * takes (`in_array(..., [1213, 1205])`, `=== 1213`, `match`, an `errno`
 * comparison). Comments and strings do not count. The file list is derived from
 * the tree; vendor/ and tests/ are the only exclusions.
 */
final class DbLockConflictOwnerContractTest extends TestCase
{
    private const OWNER = 'lib/db_lock_conflict.php';
    private const CODES = [1205, 1213];

    public function testOnlyTheOwnerSpellsTheLockConflictCodes(): void
    {
        $sources = $this->productionSources(dirname(__DIR__, 2));
        self::assertGreaterThan(100, count($sources), 'the tree walk saw too few PHP files');

        $found = $this->scan($sources);
        // The owner itself is found, so the walk and the scanner both reach it.
        self::assertSame(self::CODES, $found[self::OWNER] ?? [], 'the owner no longer spells both codes');
        unset($found[self::OWNER]);
        self::assertSame([], $found, 'a lock-conflict code outside ' . self::OWNER . ': call db_is_lock_conflict() instead');
    }

    public function testTheHelperRecognisesExactlyTheTwoCodes(): void
    {
        self::assertSame(self::CODES, $this->sorted(VIRTUSPHERE_DB_LOCK_CONFLICT_CODES));
        self::assertTrue(db_is_lock_conflict(new mysqli_sql_exception('Deadlock found when trying to get lock', 1213)));
        self::assertTrue(db_is_lock_conflict(new mysqli_sql_exception('Lock wait timeout exceeded', 1205)));
        // A duplicate key, a lost connection and a NOWAIT refusal are no lock conflict.
        foreach ([1062, 2006, 2013, 3572, 0] as $code) {
            self::assertFalse(db_is_lock_conflict(new mysqli_sql_exception('other', $code)), (string) $code);
        }
        // The code alone is not enough: only MySQL's own exception carries it.
        self::assertFalse(db_is_lock_conflict(new RuntimeException('not from MySQL', 1213)));
    }

    public function testScannerSeesEveryLiteralFormAndIgnoresCommentsAndStrings(): void
    {
        $found = $this->scan([
            'lib/list.php' => "<?php\nin_array(\$e->getCode(), [1213, 1205], true);\n",
            'lib/compare.php' => "<?php\nif (\$db->errno === 1_205) {}\n",
            'lib/hex.php' => "<?php\n\$x = 0x4BD;\n",
            'lib/comment.php' => "<?php\n// 1213 deadlock\n/* 1205 */\n\$x = '1213';\n\$y = \"code 1205\";\n",
            'lib/other.php' => "<?php\n\$x = [1062, 3572, 12130];\n",
        ]);

        self::assertSame(['lib/compare.php' => [1205], 'lib/hex.php' => [1213], 'lib/list.php' => [1205, 1213]], $found);
    }

    /**
     * @param array<string, string> $sources relative path => PHP source
     * @return array<string, list<int>> path => the codes it spells, sorted
     */
    private function scan(array $sources): array
    {
        $found = [];
        foreach ($sources as $path => $source) {
            foreach (token_get_all($source) as $token) {
                if (!is_array($token) || $token[0] !== T_LNUMBER) {
                    continue;
                }
                $value = intval(str_replace('_', '', $token[1]), 0);
                if (in_array($value, self::CODES, true)) {
                    $found[$path][] = $value;
                }
            }
        }
        $found = array_map(fn (array $codes): array => $this->sorted(array_values(array_unique($codes))), $found);
        ksort($found);

        return $found;
    }

    /**
     * @param array<int> $codes
     * @return list<int>
     */
    private function sorted(array $codes): array
    {
        $codes = array_values($codes);
        sort($codes);

        return $codes;
    }

    /** @return array<string, string> relative path => PHP source, derived from the tree */
    private function productionSources(string $root): array
    {
        $root = str_replace('\\', '/', $root);
        $files = new RecursiveIteratorIterator(new RecursiveCallbackFilterIterator(
            new RecursiveDirectoryIterator($root, FilesystemIterator::SKIP_DOTS),
            static function (SplFileInfo $current, mixed $key, RecursiveDirectoryIterator $iterator) use ($root): bool {
                if (!$iterator->hasChildren()) {
                    return true;
                }

                return !in_array(str_replace('\\', '/', $current->getPathname()), [$root . '/vendor', $root . '/tests'], true);
            },
        ));

        $sources = [];
        foreach ($files as $file) {
            if (!$file->isFile() || $file->getExtension() !== 'php') {
                continue;
            }
            $path = str_replace('\\', '/', $file->getPathname());
            $sources[substr($path, strlen($root) + 1)] = (string) file_get_contents($path);
        }

        return $sources;
    }
}
