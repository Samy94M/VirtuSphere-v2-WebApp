<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/lang.php';
require_once dirname(__DIR__, 2) . '/lib/repo/missions.php';

/**
 * AU2 (K-02): a new mission or template name carries no PowerShell wildcard,
 * because it becomes the name of an MECM collection. The paths that need a
 * stored row live in tests/Integration/MissionNameWildcardWriteTest.php.
 */
final class MissionNameWildcardTest extends TestCase
{
    private const ROOT = __DIR__ . '/../..';

    /** @return iterable<string, array{string}> */
    public static function wildcards(): iterable
    {
        foreach (['*', '?', '[', ']'] as $character) {
            yield $character => [$character];
        }
    }

    /** A new name with a wildcard is refused before any query. */
    private function unusedDatabase(): mysqli
    {
        $db = $this->createMock(mysqli::class);
        $db->expects(self::never())->method('prepare');
        $db->expects(self::never())->method('query');

        return $db;
    }

    #[DataProvider('wildcards')]
    public function testANewMissionAndTemplateNameWithAWildcardIsRefused(string $character): void
    {
        foreach (['Lab' . $character . '1', VIRTUSPHERE_TEMPLATE_PREFIX . 'Lab' . $character, $character] as $name) {
            self::assertSame([__t('validate.name_no_wildcards')], repo_mission_name_problems($this->unusedDatabase(), $name, 0), $name);
        }
    }

    public function testTheWildcardIsNamedTogetherWithTheOtherNameProblems(): void
    {
        $label = __t('validate.field_mission_name');
        self::assertSame(
            [__t('validate.name_no_spaces', ['field' => $label]), __t('validate.name_no_wildcards')],
            repo_mission_name_problems($this->unusedDatabase(), 'Lab *', 0)
        );
    }

    public function testTheTextsNameEveryRefusedCharacterInBothLocales(): void
    {
        $catalog = static fn (string $locale, string $module): array => require self::ROOT . '/lang/' . $locale . '/' . $module . '.php';

        self::assertSame('Der Name darf die Zeichen * ? [ ] nicht enthalten.', $catalog('de', 'validate')['name_no_wildcards']);
        self::assertSame('The name must not contain the characters * ? [ ].', $catalog('en', 'validate')['name_no_wildcards']);
        $spelled = implode(' ', str_split(VIRTUSPHERE_MISSION_NAME_WILDCARDS));
        foreach (Lang::LOCALES as $locale) {
            self::assertStringContainsString($spelled, $catalog($locale, 'validate')['name_no_wildcards'], $locale);
            self::assertStringContainsString($spelled, $catalog($locale, 'validate')['mission_name_invalid'], $locale);
            self::assertStringContainsString($spelled, $catalog($locale, 'missions')['name_rules_title'], $locale);
            self::assertStringContainsString($spelled, $catalog($locale, 'help_missions')['naming_p1'], $locale);
        }
    }

    /** @return iterable<string, array{string, bool}> */
    public static function names(): iterable
    {
        yield 'plain' => ['Lab1', true];
        yield 'template' => ['_Lab-1.x', true];
        yield 'umlaut and parentheses' => ['Büro(2)', true];
        yield 'space' => ['Lab 1', false];
        foreach (['*', '?', '[', ']'] as $character) {
            yield 'wildcard ' . $character => ['Lab' . $character, false];
        }
    }

    #[DataProvider('names')]
    public function testTheFormPatternAndTheServerRuleAcceptTheSameNames(string $name, bool $accepted): void
    {
        self::assertSame($accepted, preg_match('/^(?:' . mission_name_input_pattern() . ')$/u', $name) === 1);
        self::assertSame($accepted, preg_match('/\s/', $name) !== 1 && !mission_name_has_wildcard($name));
    }

    public function testTheEditFormOfAnOlderNameDoesNotBlockItsOwnValue(): void
    {
        self::assertSame(VIRTUSPHERE_MISSION_NAME_INPUT_PATTERN, mission_name_input_pattern('Lab1'));
        self::assertSame(1, preg_match('/^(?:' . mission_name_input_pattern('Lab[1]*') . ')$/u', 'Lab[1]*'));
        self::assertSame(0, preg_match('/^(?:' . mission_name_input_pattern('Lab[1]*') . ')$/u', 'Lab 1'), 'the whitespace half stays');
    }

    /** Every control a mission or template name is typed into mirrors the rule the same way. */
    public function testEveryNameControlRendersTheSharedPattern(): void
    {
        $controls = 0;
        $files = array_merge(glob(self::ROOT . '/portal/*.php') ?: [], glob(self::ROOT . '/lib/*.php') ?: []);
        foreach ($files as $file) {
            preg_match_all('/<input name="(?:mission_name|target_mission_name|target_template_name)"[^\n]*/', (string) file_get_contents($file), $matches);
            foreach ($matches[0] as $control) {
                $controls++;
                self::assertStringContainsString('pattern="<?php echo h(mission_name_input_pattern(', $control, basename($file));
                self::assertStringContainsString("__t('missions.name_rules_title')", $control, basename($file));
            }
        }
        self::assertGreaterThanOrEqual(5, $controls, 'create, update, clone, save as template, import');
    }
}
