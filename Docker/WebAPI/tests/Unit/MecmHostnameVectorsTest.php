<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/constants.php';
require_once dirname(__DIR__, 2) . '/lib/mecm_hostname.php';

/**
 * AW4: the rollout hostname identity exists twice, mecm_hostname_key() and
 * mecm_hostname_is_rollout_valid() here and ConvertTo-VsHostnameKey and
 * Test-VsRolloutHostname on the MECM server. tests/fixtures/hostname-key-vectors.json
 * is the shared truth; Pester VirtuSphere.MecmNameCheck.Tests.ps1 reads the same
 * table, so a change on one side that the other does not follow fails a build.
 */
final class MecmHostnameVectorsTest extends TestCase
{
    /** @return iterable<string, array{0: string, 1: string, 2: bool}> */
    public static function vectors(): iterable
    {
        $raw = file_get_contents(dirname(__DIR__) . '/fixtures/hostname-key-vectors.json');
        self::assertIsString($raw);
        /** @var array{vectors: list<array{input: string, key: string, rollout_valid: bool, why: string}>} $data */
        $data = json_decode($raw, true, 512, JSON_THROW_ON_ERROR);
        foreach ($data['vectors'] as $vector) {
            yield $vector['why'] => [$vector['input'], $vector['key'], $vector['rollout_valid']];
        }
    }

    #[DataProvider('vectors')]
    public function testSharedVectorTable(string $input, string $key, bool $valid): void
    {
        self::assertSame($key, mecm_hostname_key($input));
        self::assertSame($valid, mecm_hostname_is_rollout_valid($input));
    }

    public function testTheTableCoversTheEdgesBothSidesOnceDisagreedOn(): void
    {
        $inputs = array_map(static fn (array $case): string => $case[0], iterator_to_array(self::vectors()));
        self::assertGreaterThan(15, count($inputs));
        self::assertContains("\u{00A0}Backup\u{00A0}", $inputs, 'non-ASCII whitespace');
        self::assertContains("B\u{00C4}CKUP", $inputs, 'non-ASCII letter');
        self::assertContains("\u{0000}Host\u{0000}", $inputs, 'NUL, trimmed by PHP trim()');
    }
}
