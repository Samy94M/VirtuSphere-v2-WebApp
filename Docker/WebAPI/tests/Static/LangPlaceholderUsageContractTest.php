<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

/**
 * NF1: a catalog text with a placeholder reaches the operator filled in. Three
 * refusals called __t('validate.required') without its field and would have
 * shown the literal ":field".
 *
 * Keys, placeholders and calls are all derived: the catalogs say which keys have
 * placeholders, the sources say which calls pass which names. A text handed to a
 * script unfilled is recognized by the script that fills it.
 */
final class LangPlaceholderUsageContractTest extends TestCase
{
    private const ROOT = __DIR__ . '/../..';

    /** Functions that substitute, with the position of their replacement array. */
    private const CALLS = ['__t' => 1, 'validator_text' => 2];

    public function testEveryLiteralCallPassesThePlaceholdersOfItsText(): void
    {
        $catalog = self::catalog();
        $scripts = self::scripts();
        $offenders = [];
        $checked = 0;
        foreach (self::sources() as $path => $source) {
            foreach (self::calls($source) as $call) {
                $needed = self::placeholders($catalog[$call['key']] ?? '');
                if ($needed === []) {
                    continue;
                }
                $checked++;
                // Null: the names are not readable from the source (a variable, a spread).
                foreach ($call['names'] === null ? [] : array_diff($needed, $call['names']) as $missing) {
                    if ($call['names'] === [] && self::filledByScript($missing, $scripts)) {
                        continue;
                    }
                    $offenders[] = $path . ':' . $call['line'] . ' ' . $call['key'] . ' :' . $missing;
                }
            }
        }

        self::assertGreaterThan(300, $checked, 'the scan still finds the calls');
        self::assertSame([], $offenders, 'these texts would show a literal placeholder');
    }

    /** @return iterable<string, array{string, list<array{key: string, names: list<string>|null}>}> */
    public static function samples(): iterable
    {
        yield 'no array' => ["__t('a.b')", [['key' => 'a.b', 'names' => []]]];
        yield 'names' => ["__t('a.b', ['x' => f(1, [2 => 3]), 'y' => \$z])", [['key' => 'a.b', 'names' => ['x', 'y']]]];
        yield 'variable' => ["__t('a.b', \$replace)", [['key' => 'a.b', 'names' => null]]];
        yield 'spread' => ["__t('a.b', ['x' => 1, ...\$more])", [['key' => 'a.b', 'names' => null]]];
        yield 'sum' => ["__t('a.b', ['x' => 1] + \$more)", [['key' => 'a.b', 'names' => null]]];
        yield 'fallback' => ["validator_text('a.b', ':field is bad.', ['field' => g('c', 'd')])", [['key' => 'a.b', 'names' => ['field']]]];
        yield 'dynamic key' => ["__t('a.' . \$b)", []];
        yield 'definition' => ["function __t(string \$key) {}", []];
    }

    /** @param list<array{key: string, names: list<string>|null}> $expected */
    #[DataProvider('samples')]
    public function testTheScanReadsACall(string $code, array $expected): void
    {
        $found = array_map(
            static fn (array $call): array => ['key' => $call['key'], 'names' => $call['names']],
            self::calls('<?php ' . $code . ';')
        );

        self::assertSame($expected, $found);
    }

    /** @return array<string, string> */
    private static function catalog(): array
    {
        $catalog = [];
        foreach (glob(self::ROOT . '/lang/de/*.php') ?: [] as $file) {
            foreach ((array) require $file as $key => $text) {
                $catalog[basename($file, '.php') . '.' . $key] = (string) $text;
            }
        }

        return $catalog;
    }

    /** @return list<string> */
    private static function placeholders(string $text): array
    {
        $text = (string) preg_replace('/\{mecm:[^}]*\}/', '', $text);
        preg_match_all('/:([a-z][a-z0-9_]*)/', $text, $matches);

        return array_values(array_unique($matches[1]));
    }

    /** @return array<string, string> path relative to the web root => source */
    private static function sources(): array
    {
        $sources = [];
        foreach (['lib', 'portal'] as $directory) {
            $files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator(self::ROOT . '/' . $directory, FilesystemIterator::SKIP_DOTS));
            foreach ($files as $file) {
                if ($file instanceof SplFileInfo && $file->getExtension() === 'php') {
                    $path = str_replace('\\', '/', $file->getPathname());
                    $sources[substr($path, (int) strpos($path, '/' . $directory . '/') + 1)] = (string) file_get_contents($file->getPathname());
                }
            }
        }

        return $sources;
    }

    private static function scripts(): string
    {
        $scripts = '';
        foreach (glob(self::ROOT . '/portal/assets/*.js') ?: [] as $file) {
            $scripts .= (string) file_get_contents($file) . "\n";
        }

        return $scripts;
    }

    /** A script fills the name itself (':time') or through its translate() helper ({time: ...}). */
    private static function filledByScript(string $name, string $scripts): bool
    {
        return preg_match('/[\'"]:' . $name . '[\'"]/', $scripts) === 1
            || preg_match('/\btranslate\([^;]*\{\s*' . $name . '\s*:/', $scripts) === 1;
    }

    /** @return list<array{key: string, names: list<string>|null, line: int}> */
    private static function calls(string $source): array
    {
        $tokens = array_values(array_filter(
            PhpToken::tokenize($source),
            static fn (PhpToken $token): bool => !$token->is([T_WHITESPACE, T_COMMENT, T_DOC_COMMENT])
        ));
        $calls = [];
        foreach ($tokens as $at => $token) {
            $position = $token->is(T_STRING) ? (self::CALLS[$token->text] ?? null) : null;
            if ($position === null || ($tokens[$at + 1]->text ?? '') !== '(' || ($at > 0 && $tokens[$at - 1]->is(T_FUNCTION))) {
                continue;
            }
            $arguments = self::arguments($tokens, $at + 1);
            $key = $arguments[0] ?? [];
            if (count($key) !== 1 || !$key[0]->is(T_CONSTANT_ENCAPSED_STRING)) {
                continue;
            }
            $calls[] = [
                'key' => substr($key[0]->text, 1, -1),
                'names' => self::names($arguments[$position] ?? []),
                'line' => $token->line,
            ];
        }

        return $calls;
    }

    /**
     * The argument tokens of a call whose opening parenthesis stands at $open.
     *
     * @param list<PhpToken> $tokens
     * @return list<list<PhpToken>>
     */
    private static function arguments(array $tokens, int $open): array
    {
        $arguments = [[]];
        $depth = 0;
        for ($at = $open, $count = count($tokens); $at < $count; $at++) {
            $text = $tokens[$at]->text;
            if (in_array($text, ['(', '[', '{'], true)) {
                if ($depth++ === 0) {
                    continue;
                }
            } elseif (in_array($text, [')', ']', '}'], true)) {
                if (--$depth === 0) {
                    break;
                }
            } elseif ($text === ',' && $depth === 1) {
                $arguments[] = [];
                continue;
            }
            $arguments[count($arguments) - 1][] = $tokens[$at];
        }

        return $arguments;
    }

    /**
     * The literal keys of a replacement array: [] when none is passed, null when
     * they cannot be read from the source.
     *
     * @param list<PhpToken> $argument
     * @return list<string>|null
     */
    private static function names(array $argument): ?array
    {
        if ($argument === []) {
            return [];
        }
        if ($argument[0]->text !== '[' || $argument[count($argument) - 1]->text !== ']') {
            return null;
        }
        $names = [];
        $depth = 0;
        foreach ($argument as $at => $token) {
            if (in_array($token->text, ['(', '[', '{'], true)) {
                $depth++;
            } elseif (in_array($token->text, [')', ']', '}'], true)) {
                // The first array ends before the argument does: it is one operand of several.
                if (--$depth === 0 && $at !== count($argument) - 1) {
                    return null;
                }
            } elseif ($depth === 1 && $token->is(T_ELLIPSIS)) {
                return null;
            } elseif ($depth === 1 && $token->is(T_DOUBLE_ARROW)) {
                if (!$argument[$at - 1]->is(T_CONSTANT_ENCAPSED_STRING)) {
                    return null;
                }
                $names[] = substr($argument[$at - 1]->text, 1, -1);
            }
        }

        return $names;
    }
}
