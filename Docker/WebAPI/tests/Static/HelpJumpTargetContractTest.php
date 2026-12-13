<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/help_page.php';
// The heading writers are rendered in a test (AU15): layout.php installs the
// portal's error handlers, so it loads here and not inside a test (AU15 fix N3).
require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/help_render.php';

/**
 * AU8: every jump target the portal points to exists, and every subheading and
 * FAQ question of the help has a jump mark.
 *
 * Nothing here is a written list of links or marks. The call sites are found by
 * reading every PHP file of the portal and lib/ with the tokenizer; the marks
 * are derived from the catalog keys the partials render (help_heading_anchor()).
 * A link to a section that a partial no longer renders, a new subheading
 * without a mark, or two headings that derive the same mark fail here.
 */
final class HelpJumpTargetContractTest extends TestCase
{
    private function root(): string
    {
        return str_replace('\\', '/', dirname(__DIR__, 2));
    }

    /** @return list<string> every PHP file of the portal, lib/ and its subdirectories */
    private function portalSources(): array
    {
        $files = [];
        foreach (['portal', 'lib'] as $dir) {
            $iterator = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($this->root() . '/' . $dir, FilesystemIterator::SKIP_DOTS));
            foreach ($iterator as $file) {
                if ($file instanceof SplFileInfo && $file->getExtension() === 'php') {
                    $files[] = str_replace('\\', '/', $file->getPathname());
                }
            }
        }
        sort($files);

        return $files;
    }

    /** @return array<string, string> panel => partial source */
    private function partials(): array
    {
        $sources = [];
        foreach (VIRTUSPHERE_HELP_PANELS as $panel => $definition) {
            $sources[$panel] = (string) file_get_contents($this->root() . '/lib/help/' . $definition['partial']);
        }

        return $sources;
    }

    /**
     * Every help_url() call: its literal arguments, or null where an argument is
     * not a string literal, with the names of the parameters of the function
     * the call sits in.
     *
     * @return list<array{file: string, line: int, args: list<string|null>, raw: list<string>, params: list<string>}>
     */
    private function helpUrlCalls(): array
    {
        $calls = [];
        foreach ($this->portalSources() as $path) {
            $tokens = token_get_all((string) file_get_contents($path));
            $params = [];
            $count = count($tokens);
            for ($i = 0; $i < $count; $i++) {
                $token = $tokens[$i];
                if (is_array($token) && $token[0] === T_FUNCTION) {
                    // Parameters of the function that follows, until its body opens.
                    $params = [];
                    for ($j = $i + 1; $j < $count && $tokens[$j] !== '{' && $tokens[$j] !== ';'; $j++) {
                        if (is_array($tokens[$j]) && $tokens[$j][0] === T_VARIABLE) {
                            $params[] = $tokens[$j][1];
                        }
                    }
                    continue;
                }
                if (!is_array($token) || $token[0] !== T_STRING || $token[1] !== 'help_url') {
                    continue;
                }
                $previous = $i - 1;
                while ($previous >= 0 && is_array($tokens[$previous]) && $tokens[$previous][0] === T_WHITESPACE) {
                    $previous--;
                }
                if ($previous >= 0 && is_array($tokens[$previous]) && $tokens[$previous][0] === T_FUNCTION) {
                    continue; // the declaration itself
                }
                $next = $i + 1;
                while ($next < $count && is_array($tokens[$next]) && $tokens[$next][0] === T_WHITESPACE) {
                    $next++;
                }
                if (($tokens[$next] ?? null) !== '(') {
                    continue; // a mention, not a call
                }
                $args = [];
                $raw = [];
                $current = '';
                $literal = null;
                $parts = 0;
                $depth = 0;
                for ($k = $next + 1; $k < $count; $k++) {
                    $piece = $tokens[$k];
                    $text = is_array($piece) ? $piece[1] : $piece;
                    if ($piece === '(' || $piece === '[') {
                        $depth++;
                    } elseif (($piece === ')' || $piece === ']') && $depth > 0) {
                        $depth--;
                    } elseif ($depth === 0 && ($piece === ',' || $piece === ')')) {
                        if (trim($current) !== '') {
                            $args[] = $parts === 1 ? $literal : null;
                            $raw[] = trim($current);
                        }
                        if ($piece === ')') {
                            break;
                        }
                        $current = '';
                        $literal = null;
                        $parts = 0;
                        continue;
                    }
                    if (is_array($piece) && $piece[0] === T_WHITESPACE) {
                        $current .= $text;
                        continue;
                    }
                    $parts++;
                    if (is_array($piece) && $piece[0] === T_CONSTANT_ENCAPSED_STRING) {
                        $literal = stripslashes(substr($piece[1], 1, -1));
                    }
                    $current .= $text;
                }
                $calls[] = ['file' => substr($path, strlen($this->root()) + 1), 'line' => $token[2], 'args' => $args, 'raw' => $raw, 'params' => $params];
            }
        }

        return $calls;
    }

    /** @return array<string, list<string>> panel => every id a partial renders, written or derived */
    private function renderedIds(): array
    {
        $ids = [];
        foreach ($this->partials() as $panel => $source) {
            preg_match_all('~\bid="(help-[a-z0-9-]+)"~', $source, $written);
            $ids[$panel] = array_merge($written[1], array_column($this->derivedMarks($source), 'mark'));
        }
        foreach ($this->helperHeadings() as $heading) {
            if ($heading['id'] !== null) {
                $ids[$heading['panel']][] = $heading['id'];
            }
        }

        return $ids;
    }

    /**
     * AU15: functions outside the partials that write a heading tag, found in
     * lib/ with the tokenizer. A helper the System status page shares with the
     * help, such as the status legend, renders its subheadings in the help
     * without a help_subheading() call in the partial.
     *
     * @return array<string, string> function name => defining file
     */
    private function headingWriters(): array
    {
        $sources = [];
        foreach ($this->portalSources() as $path) {
            if (str_contains($path, '/lib/') && !str_contains($path, '/lib/help/')) {
                $sources[$path] = (string) file_get_contents($path);
            }
        }

        return self::headingWritersIn($sources);
    }

    /**
     * The scan behind headingWriters(), on given sources (AW3, N6 of the AU15
     * review). A named function writes a heading when `<h1` to `<h6`, or `<h`
     * before a computed level, appears anywhere in it: in a string literal, in
     * the literal parts of an interpolated string or heredoc, or in inline HTML
     * between `?>` and `<?php`. A function that calls such a function by name
     * writes one as well, across files and over any number of calls. Not seen:
     * a heading assembled from pieces that are no heading on their own (`'<' .
     * 'h3>'`), a call through a variable, method or callback.
     *
     * @param array<string, string> $sources path => PHP source
     * @return array<string, string> function name => defining file
     */
    private static function headingWritersIn(array $sources): array
    {
        $writers = [];
        $defined = [];
        $calls = [];
        $significant = static function (array $tokens, int $from, int $step): mixed {
            for ($k = $from; isset($tokens[$k]); $k += $step) {
                if (!is_array($tokens[$k]) || !in_array($tokens[$k][0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT], true)) {
                    return $tokens[$k];
                }
            }

            return null;
        };
        foreach ($sources as $path => $source) {
            $tokens = token_get_all($source);
            $count = count($tokens);
            $depth = 0;
            $pending = null;
            $current = null;
            $bodyDepth = 0;
            for ($i = 0; $i < $count; $i++) {
                $token = $tokens[$i];
                if (is_array($token) && $token[0] === T_FUNCTION) {
                    $name = $significant($tokens, $i + 1, 1);
                    // A named function; a closure has no name and stays inside its function.
                    if (is_array($name) && $name[0] === T_STRING) {
                        $pending = $name[1];
                    }
                    continue;
                }
                if ($token === '{' || (is_array($token) && in_array($token[0], [T_CURLY_OPEN, T_DOLLAR_OPEN_CURLY_BRACES], true))) {
                    if ($pending !== null && $current === null) {
                        $current = $pending;
                        $bodyDepth = $depth;
                        $defined[$current] = $path;
                        $calls[$current] ??= [];
                    }
                    $pending = null;
                    $depth++;
                    continue;
                }
                if ($token === ';' && $pending !== null) {
                    $pending = null; // an abstract or interface declaration
                    continue;
                }
                if ($token === '}') {
                    $depth--;
                    if ($current !== null && $depth === $bodyDepth) {
                        $current = null;
                    }
                    continue;
                }
                if ($current === null || !is_array($token)) {
                    continue;
                }
                if (in_array($token[0], [T_CONSTANT_ENCAPSED_STRING, T_ENCAPSED_AND_WHITESPACE, T_INLINE_HTML], true)
                    && preg_match('~<h(?:[1-6](?![0-9a-z])|(?![0-9a-z]))~i', $token[1]) === 1) {
                    $writers[$current] = $path;
                    continue;
                }
                // A plain call by name: not a method, static call, declaration or `new`.
                if ($token[0] === T_STRING && $significant($tokens, $i + 1, 1) === '(') {
                    $before = $significant($tokens, $i - 1, -1);
                    $foreign = [T_OBJECT_OPERATOR, T_NULLSAFE_OBJECT_OPERATOR, T_DOUBLE_COLON, T_FUNCTION, T_NEW];
                    if (!is_array($before) || !in_array($before[0], $foreign, true)) {
                        $calls[$current][] = $token[1];
                    }
                }
            }
        }
        do {
            $added = false;
            foreach ($calls as $function => $callees) {
                if (isset($writers[$function])) {
                    continue;
                }
                foreach ($callees as $callee) {
                    if (isset($writers[$callee])) {
                        $writers[$function] = $defined[$function];
                        $added = true;
                        break;
                    }
                }
            }
        } while ($added);

        return $writers;
    }

    /**
     * Each form of N6 as a source the scan reads (AW3). The heading writers in
     * lib/ use none of them today except the plain literal; the cases keep the
     * scan from going blind when one appears.
     *
     * @return array<string, array{0: array<string, string>, 1: list<string>}>
     */
    public static function headingFormProvider(): array
    {
        return [
            'literal opening a heading' => [['a.php' => "<?php\nfunction fx_open(): string { return '<h3>x</h3>'; }\n"], ['fx_open']],
            'heading in the middle of a literal' => [['a.php' => "<?php\nfunction fx_mid(): string { return '</ul><h4 class=\"x\">' . 'y' . '</h4>'; }\n"], ['fx_mid']],
            'inline HTML' => [['a.php' => "<?php\nfunction fx_inline(): void { ?>\n<div class=\"legend\"><h3 id=\"x\">T</h3></div>\n<?php }\n"], ['fx_inline']],
            'interpolated level' => [['a.php' => "<?php\nfunction fx_level(int \$level): string { return \"<h\$level>x</h\$level>\"; }\n"], ['fx_level']],
            'interpolated literal part' => [['a.php' => "<?php\nfunction fx_interp(string \$id): string { return \"<div><h4 id=\\\"{\$id}\\\">x</h4></div>\"; }\n"], ['fx_interp']],
            'heredoc' => [['a.php' => "<?php\nfunction fx_heredoc(string \$t): string {\n    return <<<HTML\n<section><h4>{\$t}</h4></section>\nHTML;\n}\n"], ['fx_heredoc']],
            'second function' => [
                [
                    'a.php' => "<?php\nfunction fx_outer(): string { return '<div>' . fx_middle() . '</div>'; }\n",
                    'b.php' => "<?php\nfunction fx_middle(): string { return fx_inner(); }\nfunction fx_inner(): string { return '<h3>x</h3>'; }\n",
                ],
                ['fx_inner', 'fx_middle', 'fx_outer'],
            ],
            'no heading tag' => [['a.php' => "<?php\nfunction fx_header(): string { return '<header><hr><html>' . \"<head>\"; }\n?>\n<h3>outside any function</h3>\n"], []],
            'method and static calls are no calls by name' => [
                [
                    'a.php' => "<?php\nfunction fx_method(object \$o): string { return \$o->fx_inner() . \$o?->fx_inner() . Fx::fx_inner(); }\n"
                        . "function fx_inner(): string { return '<h3>x</h3>'; }\n",
                ],
                ['fx_inner'],
            ],
        ];
    }

    /**
     * @param array<string, string> $sources
     * @param list<string> $expected
     */
    #[\PHPUnit\Framework\Attributes\DataProvider('headingFormProvider')]
    public function testTheHeadingWriterScanSeesEveryForm(array $sources, array $expected): void
    {
        $found = array_keys(self::headingWritersIn($sources));
        sort($found);
        self::assertSame($expected, $found);
    }

    /**
     * Every call of a heading writer in a help partial, rendered with the
     * literal arguments the partial passes, and each heading it writes.
     *
     * @return list<array{panel: string, call: string, tag: string, id: ?string}>
     */
    private function helperHeadings(): array
    {
        static $cache = null;
        if ($cache !== null) {
            return $cache;
        }
        $writers = $this->headingWriters();
        $headings = [];
        foreach ($this->partials() as $panel => $source) {
            $tokens = token_get_all($source);
            $count = count($tokens);
            for ($i = 0; $i < $count; $i++) {
                $token = $tokens[$i];
                if (!is_array($token) || $token[0] !== T_STRING || !isset($writers[$token[1]])) {
                    continue;
                }
                $next = $i + 1;
                while ($next < $count && is_array($tokens[$next]) && $tokens[$next][0] === T_WHITESPACE) {
                    $next++;
                }
                if (($tokens[$next] ?? null) !== '(') {
                    continue;
                }
                $args = [];
                for ($k = $next + 1; $k < $count && $tokens[$k] !== ')'; $k++) {
                    $piece = $tokens[$k];
                    if ($piece === ',' || (is_array($piece) && $piece[0] === T_WHITESPACE)) {
                        continue;
                    }
                    self::assertIsArray($piece, $panel . ': ' . $token[1] . '() in a help partial takes literal arguments only');
                    $args[] = match (true) {
                        $piece[0] === T_LNUMBER => (int) $piece[1],
                        $piece[0] === T_CONSTANT_ENCAPSED_STRING => stripslashes(substr($piece[1], 1, -1)),
                        $piece[0] === T_STRING && in_array(strtolower($piece[1]), ['true', 'false'], true) => strtolower($piece[1]) === 'true',
                        default => self::fail($panel . ': ' . $token[1] . '() in a help partial takes literal arguments only, not ' . $piece[1]),
                    };
                }
                require_once $writers[$token[1]];
                $function = $token[1];
                self::assertTrue(is_callable($function), $function . ' is not defined by ' . $writers[$function]);
                $call = $function . '(' . implode(', ', array_map(static fn (mixed $arg): string => var_export($arg, true), $args)) . ')';
                $html = '';
                ob_start();
                try {
                    $returned = $function(...$args);
                } finally {
                    $html = (string) ob_get_clean();
                }
                $html .= is_string($returned) ? $returned : '';
                preg_match_all('~<(h[1-6])\b([^>]*)>~', $html, $found, PREG_SET_ORDER);
                self::assertNotSame([], $found, $panel . ': ' . $call . ' writes no heading; the scan no longer matches the sources');
                foreach ($found as $heading) {
                    $id = preg_match('~\bid="([^"]+)"~', $heading[2], $match) === 1 ? $match[1] : null;
                    $headings[] = ['panel' => $panel, 'call' => $call, 'tag' => $heading[1], 'id' => $id];
                }
            }
        }

        return $cache = $headings;
    }

    /**
     * Every help_subheading() call of one partial source with its derived mark,
     * one entry per call: a key rendered twice appears twice.
     *
     * @return list<array{key: string, mark: string}>
     */
    private function derivedMarks(string $source): array
    {
        preg_match_all("~help_subheading\\(\\s*'([a-z0-9_.]+)'~", $source, $matches);
        $marks = [];
        foreach ($matches[1] as $key) {
            $marks[] = ['key' => $key, 'mark' => help_heading_anchor($key)];
        }

        return $marks;
    }

    public function testEveryPortalJumpTargetIsRenderedByItsPanel(): void
    {
        $rendered = $this->renderedIds();
        $literalCalls = 0;
        foreach ($this->helpUrlCalls() as $call) {
            $where = $call['file'] . ':' . $call['line'];
            self::assertNotSame([], $call['args'], $where . ': help_url() needs a panel');
            if (in_array(null, $call['args'], true)) {
                // A computed argument is only allowed where it is handed through
                // from the caller (layout_header(), the table of contents); the
                // literal values then sit at the callers, which
                // HelpAnchorContractTest and help_panel_sections() check.
                foreach ($call['args'] as $index => $value) {
                    if ($value === null) {
                        self::assertMatchesRegularExpression('~\A\$[a-zA-Z_]+(\[\'[a-z]+\'\])?\z~', $call['raw'][$index], $where . ': a computed help_url() argument must be a variable');
                        $variable = (string) preg_replace('~\[.*\z~', '', $call['raw'][$index]);
                        self::assertTrue(
                            in_array($variable, $call['params'], true) || $call['file'] === 'lib/help_page.php',
                            $where . ': ' . $call['raw'][$index] . ' must be a parameter of the enclosing function'
                        );
                    }
                }
                continue;
            }
            $literalCalls++;
            $panel = (string) $call['args'][0];
            self::assertArrayHasKey($panel, VIRTUSPHERE_HELP_PANELS, $where . ': unknown help panel ' . $panel);
            if (count($call['args']) < 2) {
                continue;
            }
            $section = (string) $call['args'][1];
            self::assertSame($panel, VIRTUSPHERE_HELP_SECTIONS[$section] ?? null, $where . ': ' . $section . ' is not a registered section of ' . $panel);
            self::assertContains($section, $rendered[$panel], $where . ': ' . $section . ' is not rendered by the ' . $panel . ' partial');
        }
        self::assertGreaterThan(30, $literalCalls, 'too few help_url() calls found; the scan no longer matches the sources');
    }

    /**
     * HT1: a partial may link a subheading mark it derives from a catalog key
     * (help_anchor_url() over help_heading_anchor()); that mark must be rendered
     * by some partial, or the link ends nowhere.
     */
    public function testEveryDerivedMarkAPartialLinksIsRendered(): void
    {
        $rendered = array_merge(...array_values($this->renderedIds()));
        $found = 0;
        foreach ($this->partials() as $panel => $source) {
            preg_match_all("~help_anchor_url\\(\\s*help_heading_anchor\\(\\s*'([a-z0-9_.]+)'~", $source, $matches);
            foreach ($matches[1] as $key) {
                $found++;
                self::assertContains(help_heading_anchor($key), $rendered, $panel . ': the mark of ' . $key . ' is linked but not rendered');
            }
        }
        self::assertGreaterThan(1, $found, 'no linked derived mark found; the scan no longer matches the sources');
    }

    public function testEveryLayoutHeaderSectionIsRenderedByItsPanel(): void
    {
        $rendered = $this->renderedIds();
        $found = 0;
        foreach (glob($this->root() . '/portal/*.php') ?: [] as $page) {
            preg_match_all("/layout_header\\([^;]+?,\\s*'([a-z-]+)'\\s*,\\s*'(help-[a-z0-9-]+)'\\s*\\);/", (string) file_get_contents($page), $matches, PREG_SET_ORDER);
            foreach ($matches as $match) {
                $found++;
                self::assertContains($match[2], $rendered[$match[1]] ?? [], basename($page) . ': ' . $match[2] . ' is not rendered by the ' . $match[1] . ' partial');
            }
        }
        self::assertGreaterThan(3, $found, 'too few topbar help sections found');
    }

    public function testEverySubheadingOfAPartialCarriesAMark(): void
    {
        foreach ($this->partials() as $panel => $source) {
            preg_match_all('~<h[34]\b(?![^>]*\bid=)[^>]*>~', $source, $bare);
            self::assertSame([], $bare[0], $panel . ': every subheading needs a jump mark (help_subheading() or a registered id)');
        }
    }

    /**
     * AU15: a subheading written by a shared helper, such as the three axis
     * headings of the status legend, carries a mark in the help as well.
     */
    public function testEverySubheadingOfASharedHelperCarriesAMark(): void
    {
        $headings = $this->helperHeadings();
        self::assertNotSame([], $headings, 'no heading writer is called from a help partial; the scan no longer matches the sources');
        foreach ($headings as $heading) {
            self::assertMatchesRegularExpression('~\Ahelp-[a-z0-9-]+\z~', (string) $heading['id'], $heading['panel'] . ': ' . $heading['call'] . ' writes an ' . $heading['tag'] . ' without a jump mark');
        }
    }

    public function testEveryFaqQuestionCarriesAMark(): void
    {
        $stack = $this->partials()['stack'];
        self::assertSame(1, preg_match_all('~<details\b~', $stack), 'the stack FAQ renders its questions in one loop');
        self::assertStringContainsString("<details id=\"<?php echo h(help_heading_anchor(\$faqEntry['question'])); ?>\"", $stack);
    }

    public function testDerivedMarksAreUniqueAndApartFromRegisteredSections(): void
    {
        $all = [];
        foreach ($this->partials() as $panel => $source) {
            foreach ($this->derivedMarks($source) as ['key' => $key, 'mark' => $mark]) {
                self::assertMatchesRegularExpression('~\Ahelp-[a-z0-9-]+\z~', $mark, $key);
                self::assertArrayNotHasKey($mark, VIRTUSPHERE_HELP_SECTIONS, $panel . ': ' . $key . ' derives the registered section ' . $mark);
                self::assertArrayNotHasKey($mark, $all, $panel . ': ' . $key . ' derives the same mark as ' . ($all[$mark] ?? ''));
                $all[$mark] = $key;
            }
        }
        // The subheadings of shared helpers (AU15), as the help renders them.
        foreach ($this->helperHeadings() as $heading) {
            $mark = (string) $heading['id'];
            self::assertArrayNotHasKey($mark, VIRTUSPHERE_HELP_SECTIONS, $heading['call'] . ' writes the registered section ' . $mark);
            self::assertArrayNotHasKey($mark, $all, $heading['call'] . ' writes the same mark as ' . ($all[$mark] ?? ''));
            $all[$mark] = $heading['call'];
        }
        // The FAQ questions, derived from the same catalog keys the loop renders.
        $count = Lang::countNumbered('help_stack.stack_q', 'de');
        self::assertGreaterThan(5, $count, 'no FAQ questions found');
        for ($n = 1; $n <= $count; $n++) {
            $mark = help_heading_anchor('help_stack.stack_q' . $n);
            self::assertArrayNotHasKey($mark, VIRTUSPHERE_HELP_SECTIONS);
            self::assertArrayNotHasKey($mark, $all, 'FAQ question ' . $n);
            $all[$mark] = 'help_stack.stack_q' . $n;
        }
        self::assertGreaterThan(40, count($all), 'too few derived marks; help_subheading() is no longer found in the partials');
    }

    public function testTheMarkComesFromTheKey(): void
    {
        self::assertSame('help-system-status--roles', help_heading_anchor('help_system_status.system_status_roles_heading'));
        self::assertSame('help-stack--q4', help_heading_anchor('help_stack.stack_q4'));
        self::assertSame('help-deploy--credentials', help_heading_anchor('help_deploy.credentials_heading'));
        self::assertSame('help-system-status--ansible-legend', help_heading_anchor('system_status.ansible_legend_heading'));
        // The section around this subheading is registered as help-settings-https.
        self::assertSame('help-settings--https', help_heading_anchor('help_settings.settings_https_heading'));
        foreach (array_keys(VIRTUSPHERE_HELP_SECTIONS) as $section) {
            self::assertStringNotContainsString('--', $section, 'a registered section never uses the separator of derived marks');
        }
        $this->expectException(InvalidArgumentException::class);
        help_heading_anchor('not a key');
    }
}
