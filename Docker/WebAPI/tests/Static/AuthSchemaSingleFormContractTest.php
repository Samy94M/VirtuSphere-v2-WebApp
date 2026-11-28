<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

/**
 * SCHEMA0040 (N2-B, user decision 09.11.2026 "no way back before 0040"): the
 * readers of the sign-in, account and directory code have exactly one SQL
 * form, the one of the migrated schema. New sources on an older schema are
 * only ever run for `migrate.php --check` (docs/operations/upgrade-recovery.md),
 * so a second, older form is dead code that hides a missing migration instead
 * of failing on it.
 *
 * Replaces AuthSchemaFeatureTest and AuthSchemaFallbackTest, which proved the
 * try-first fallback (C3) that left with lib/auth_schema.php. The scan is
 * derived: every PHP file of lib/ and portal/ outside the migrator, so a
 * fallback re-added anywhere fails, not only in the files that once had one.
 */
final class AuthSchemaSingleFormContractTest extends TestCase
{
    /** The migrator alone reads the catalog and asks whether a name exists. */
    private const MIGRATOR = '#^lib/(migrate\.php|migrations/)#';

    /** @var array<string,string> pattern => what it would bring back */
    private const FORBIDDEN = [
        '/\binformation_schema\b/i' => 'a schema probe through the catalog',
        "/'local'\\s+AS\\s+auth_source\\b/i" => 'the pre-0040 SQL form that fakes every account as local',
        '/\b(?:auth_user_source|auth_attempt_source|auth_attempt_result|directory)_schema_available\s*\(/' => 'a schema-availability branch',
        '/\bauth_schema_[a-z_]+\s*\(/' => 'the try-first fallback helpers',
        '/\bVIRTUSPHERE_SCHEMA_[A-Z_]+\b/' => 'the schema feature names of the fallback',
        '/\bauth_schema\.php\b/' => 'the fallback module',
        '/\b(?:1054|1146)\b/' => 'a catch of "unknown column/table" that switches to an older form',
    ];

    private static function webRoot(): string
    {
        return dirname(__DIR__, 2);
    }

    /** @return array<string,string> relative path => source */
    private static function sources(): array
    {
        $root = self::webRoot();
        $sources = [];
        foreach (['lib', 'portal'] as $dir) {
            $files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($root . '/' . $dir, FilesystemIterator::SKIP_DOTS));
            foreach ($files as $file) {
                if (!$file instanceof SplFileInfo || $file->getExtension() !== 'php') {
                    continue;
                }
                $relative = str_replace('\\', '/', substr($file->getPathname(), strlen($root) + 1));
                if (preg_match(self::MIGRATOR, $relative) === 1) {
                    continue;
                }
                $sources[$relative] = (string) file_get_contents($file->getPathname());
            }
        }
        ksort($sources);

        return $sources;
    }

    public function testTheScanSeesTheReadersThatOnceHadTwoForms(): void
    {
        // Zero-match guard: a scan that reads nothing looks exactly like a clean tree.
        $sources = self::sources();
        foreach (['lib/auth.php', 'lib/auth_rate_limit.php', 'lib/users_admin.php', 'lib/directory_config.php', 'lib/settings_actions.php', 'portal/login.php'] as $file) {
            self::assertArrayHasKey($file, $sources, $file . ' must be scanned');
        }
        self::assertArrayNotHasKey('lib/migrate.php', $sources, 'the migrator may probe names; it is not scanned');
        self::assertGreaterThan(200, count($sources));
    }

    public function testTheFallbackModuleIsGone(): void
    {
        self::assertFileDoesNotExist(self::webRoot() . '/lib/auth_schema.php');
    }

    public function testNoReaderKeepsAPre0040Form(): void
    {
        $found = [];
        foreach (self::sources() as $file => $source) {
            foreach (self::FORBIDDEN as $pattern => $meaning) {
                if (preg_match_all($pattern, $source, $matches, PREG_OFFSET_CAPTURE) > 0) {
                    foreach ($matches[0] as [$text, $offset]) {
                        $found[] = sprintf('%s:%d %s (%s)', $file, substr_count(substr($source, 0, $offset), "\n") + 1, $text, $meaning);
                    }
                }
            }
        }

        self::assertSame([], $found, 'SCHEMA0040: one SQL form per reader; an older schema fails on the missing migration instead');
    }

    public function testTheReadersUseTheMigratedColumns(): void
    {
        // The other half of the decision: the current form is really there, so
        // the guard above cannot pass because a reader stopped reading the source.
        $auth = self::sources()['lib/auth.php'];
        self::assertMatchesRegularExpression('/FROM deploy_users WHERE name = \? AND auth_source = \? LIMIT 1/', $auth);
        self::assertStringContainsString('SELECT auth_source, password FROM deploy_users WHERE id = ?', $auth);
        $rateLimit = self::sources()['lib/auth_rate_limit.php'];
        self::assertStringContainsString('auth_source', $rateLimit);
        self::assertStringContainsString('result', $rateLimit);
    }
}
