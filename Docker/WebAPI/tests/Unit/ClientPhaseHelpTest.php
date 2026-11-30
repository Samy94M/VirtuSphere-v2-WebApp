<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/constants.php';
require_once dirname(__DIR__, 2) . '/lib/lang.php';
require_once dirname(__DIR__, 2) . '/lib/portal_status_display.php';

/**
 * NF2: the help names a client phase as the "Edit VM" page does, with the short
 * name of the daily log in parentheses. The names reach the text as placeholders
 * from vm_edit.phase_*, so the help cannot keep an old name.
 */
final class ClientPhaseHelpTest extends TestCase
{
    private const ROOT = __DIR__ . '/../..';

    protected function tearDown(): void
    {
        Lang::load(Lang::DEFAULT_LOCALE);
    }

    public function testEveryStepNamesItsPhaseAndItsShortName(): void
    {
        foreach (Lang::LOCALES as $locale) {
            $texts = $this->texts($locale);
            Lang::load($locale);
            foreach (VIRTUSPHERE_CLIENT_PHASES as $index => $phase) {
                $step = $texts['clientphases_step' . ($index + 1)] ?? '';
                self::assertStringStartsWith(':' . $phase . ' (' . $phase . '): ', $step, $locale);
                self::assertStringStartsWith(
                    client_phase_label($phase) . ' (' . $phase . '): ',
                    __t('help_system_status.clientphases_step' . ($index + 1), $this->names())
                );
                self::assertStringContainsString(':' . $phase, $texts['clientphases_p1'], $locale . ': the order names every phase');
            }
            self::assertArrayNotHasKey('clientphases_step' . (count(VIRTUSPHERE_CLIENT_PHASES) + 1), $texts, $locale . ': a step without a phase');
        }
    }

    public function testNoTextWritesAPhaseNameOrABareShortName(): void
    {
        foreach (Lang::LOCALES as $locale) {
            Lang::load($locale);
            foreach ($this->texts($locale) as $key => $text) {
                foreach ($this->names() as $phase => $name) {
                    // As a name: at the start, quoted, or with its short name; the words alone may be prose.
                    $quoted = preg_quote($name, '/');
                    self::assertDoesNotMatchRegularExpression('/(?:^|[„"])' . $quoted . '|' . $quoted . ' \(/u', $text, $locale . '.' . $key . ' writes the name of ' . $phase);
                    $bare = str_replace(['(' . $phase . ')', ':' . $phase], '', $text);
                    self::assertDoesNotMatchRegularExpression('/(?:^|[.:;] )' . $phase . '\b/', $bare, $locale . '.' . $key . ' starts a sentence with ' . $phase);
                    // These two are words of no language, so they never stand alone.
                    if (in_array($phase, [VIRTUSPHERE_CLIENT_PHASE_GETINFO, VIRTUSPHERE_CLIENT_PHASE_STATICIP], true)) {
                        self::assertDoesNotMatchRegularExpression('/\b' . $phase . '\b/', $bare, $locale . '.' . $key);
                    }
                }
            }
        }
    }

    /** The page passes the names from their owner, and to every text that needs one. */
    public function testTheHelpPassesTheNamesOfThePage(): void
    {
        $view = (string) file_get_contents(self::ROOT . '/lib/help/system_status.php');
        self::assertStringContainsString("\$phaseNames = array_combine(VIRTUSPHERE_CLIENT_PHASES, array_map('client_phase_label', VIRTUSPHERE_CLIENT_PHASES));", $view);
        $checked = 0;
        foreach ($this->texts('de') as $key => $text) {
            if (preg_match('/:(?:' . implode('|', VIRTUSPHERE_CLIENT_PHASES) . ')\b/', $text) !== 1) {
                continue;
            }
            $checked++;
            self::assertMatchesRegularExpression('/help_system_status\.' . $key . "'[^;]*\\\$phaseNames\\b/", $view, $key);
        }
        self::assertGreaterThan(count(VIRTUSPHERE_CLIENT_PHASES), $checked, 'zero-match');
    }

    /** @return array<string, string> phase => name in the active language */
    private function names(): array
    {
        return array_combine(VIRTUSPHERE_CLIENT_PHASES, array_map('client_phase_label', VIRTUSPHERE_CLIENT_PHASES));
    }

    /** @return array<string, string> */
    private function texts(string $locale): array
    {
        $catalog = require self::ROOT . '/lang/' . $locale . '/help_system_status.php';
        self::assertIsArray($catalog);
        $texts = array_filter($catalog, static fn (string $key): bool => str_starts_with($key, 'clientphases_'), ARRAY_FILTER_USE_KEY);
        self::assertGreaterThan(count(VIRTUSPHERE_CLIENT_PHASES), count($texts), 'zero-match');

        return $texts;
    }
}
