<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/lang.php';
require_once dirname(__DIR__, 2) . '/lib/system_status_esxi_evidence.php';

/**
 * DA1 question 32 (29.11.2026): the reason of a failed inventory query is a
 * sentence, never the stored code, and an unknown or missing code leaves the
 * reason out. The list of codes is derived from the one writer.
 */
final class EsxiObservationReasonTest extends TestCase
{
    private const ROOT = __DIR__ . '/../..';
    private const KEY = 'inv_observation_reason_';

    protected function setUp(): void
    {
        Lang::load('de');
    }

    public function testTheReasonListIsWhatTheWriterStores(): void
    {
        $source = (string) file_get_contents(self::ROOT . '/lib/repo/esxi_inventory_cache.php');
        self::assertSame(1, preg_match("/^\s*'reason_code' => (.*)$/m", $source, $line), 'the writer stores reason_code in exactly one place');
        preg_match_all('/VIRTUSPHERE_INVENTORY_[A-Z_]+/', $line[1], $constants);
        self::assertNotEmpty($constants[0], 'zero-match: the writer names no reason constant');
        $written = array_map(static fn (string $name): string => (string) constant($name), $constants[0]);
        preg_match_all("/'([^']+)'/", str_replace("''", '', $line[1]), $literals);
        self::assertSame([], array_values(array_diff($literals[1], ['name_failures', 'observation_failure_reason'])), 'the writer types a reason by hand');

        // The pull-wide reason: one producer, and it stores categories only.
        preg_match('/function repo_esxi_inventory_record_failed_observations\(.*?\n\}/s', $source, $producer);
        self::assertStringContainsString('in_array($reasonCode, VIRTUSPHERE_INVENTORY_ERROR_CATEGORIES, true)', $producer[0] ?? '');
        $producers = 0;
        foreach ([...(glob(self::ROOT . '/lib/*.php') ?: []), ...(glob(self::ROOT . '/lib/*/*.php') ?: [])] as $file) {
            $producers += substr_count((string) file_get_contents($file), "'observation_failure_reason' =>");
        }
        self::assertSame(1, $producers, 'a second producer of a pull-wide reason');

        $expected = [...VIRTUSPHERE_INVENTORY_ERROR_CATEGORIES, ...$written];
        sort($expected);
        $declared = VIRTUSPHERE_INVENTORY_OBSERVATION_REASONS;
        sort($declared);
        self::assertSame($expected, $declared);
    }

    public function testEveryReasonHasASentenceInBothLocalesAndNoSentenceIsLeftOver(): void
    {
        foreach (['de', 'en'] as $locale) {
            $catalog = require self::ROOT . '/lang/' . $locale . '/system_status.php';
            $codes = [];
            foreach (array_keys($catalog) as $key) {
                if (str_starts_with((string) $key, self::KEY)) {
                    $codes[] = substr((string) $key, strlen(self::KEY));
                }
            }
            sort($codes);
            $declared = VIRTUSPHERE_INVENTORY_OBSERVATION_REASONS;
            sort($declared);
            self::assertSame($declared, $codes, $locale);
            foreach ($codes as $code) {
                self::assertStringEndsWith('.', $catalog[self::KEY . $code], $locale . ': ' . $code);
            }
        }
    }

    public function testTheLineNamesTheReasonAsASentence(): void
    {
        foreach (VIRTUSPHERE_INVENTORY_OBSERVATION_REASONS as $code) {
            $line = $this->observationLine('failed', $code);
            self::assertStringContainsString(__t('system_status.inv_observation_reason', ['reason' => __t('system_status.' . self::KEY . $code)]), $line, $code);
            self::assertStringNotContainsString(':reason', $line, $code);
        }
        self::assertStringNotContainsString(VIRTUSPHERE_INVENTORY_OBSERVATION_QUERY_INCOMPLETE, $this->observationLine('failed', VIRTUSPHERE_INVENTORY_OBSERVATION_QUERY_INCOMPLETE));
    }

    public function testAnUnknownOrMissingReasonLeavesTheReasonOut(): void
    {
        foreach (['failed', 'skipped', 'something_new'] as $outcome) {
            foreach (['', 'transport_of_tomorrow', null] as $code) {
                $line = $this->observationLine($outcome, $code);
                self::assertStringNotContainsString('Grund', $line);
                self::assertStringNotContainsString('reason', $line);
                self::assertStringNotContainsString('transport_of_tomorrow', $line);
            }
        }
    }

    private function observationLine(string $outcome, ?string $code): string
    {
        $lines = system_status_esxi_evidence_lines([
            'semantics' => 2,
            'observation' => ['attempted_at' => '2026-11-29 08:00:00', 'outcome' => $outcome, 'reason_code' => $code],
        ]);

        return $lines[1];
    }
}
