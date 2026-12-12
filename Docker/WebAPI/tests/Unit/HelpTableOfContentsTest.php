<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/help_page.php';

/**
 * PR-R6: every help tab opens with a table of contents that help.php builds
 * from the rendered panel (help_panel_with_toc()). Nothing lists the entries by
 * hand, so this test derives them too: from the partial sources and the
 * section registry. A new H2 section without an anchor, an anchor registered
 * to another panel, or a section that does not start with its H2 fails here.
 */
final class HelpTableOfContentsTest extends TestCase
{
    /** @return array<string,string> panel => partial source */
    private function partials(): array
    {
        $root = str_replace('\\', '/', dirname(__DIR__, 2));
        $sources = [];
        foreach (VIRTUSPHERE_HELP_PANELS as $panel => $definition) {
            $sources[$panel] = (string) file_get_contents($root . '/lib/help/' . $definition['partial']);
        }
        self::assertNotSame([], $sources, 'no help partials found (zero-match)');

        return $sources;
    }

    public function testEverySectionStartsWithAnAnchoredHeadingOfItsOwnPanel(): void
    {
        $tocEntries = 0;
        foreach ($this->partials() as $panel => $source) {
            $sectionCount = preg_match_all('~<section\b[^>]*\bclass="panel\b~', $source);
            $sections = help_panel_sections($source);
            self::assertSame(
                $sectionCount,
                preg_match_all(VIRTUSPHERE_HELP_TOC_SECTION_PATTERN, $source),
                $panel . ': every panel section must open with its H2'
            );
            self::assertCount($sectionCount, $sections, $panel . ': every H2 section needs a help-… anchor on the section or its heading');
            foreach ($sections as $section) {
                self::assertSame(
                    $panel,
                    VIRTUSPHERE_HELP_SECTIONS[$section['id']] ?? null,
                    $panel . ': ' . $section['id'] . ' must be registered to the panel that renders it'
                );
                $tocEntries++;
            }
        }
        self::assertGreaterThan(40, $tocEntries, 'too few table-of-contents entries found; the pattern no longer matches the partials');
    }

    public function testEveryAnchorOfAPartialIsRegisteredToThatPartialsPanel(): void
    {
        foreach ($this->partials() as $panel => $source) {
            preg_match_all('/id="(help-[a-z-]+)"/', $source, $matches);
            $rendered = array_values(array_unique($matches[1]));
            sort($rendered);
            $registered = array_keys(array_filter(
                VIRTUSPHERE_HELP_SECTIONS,
                static fn (string $owner): bool => $owner === $panel
            ));
            sort($registered);
            self::assertSame($registered, $rendered, $panel . ': registry and partial anchors differ');
        }
    }

    public function testTheTableListsExactlyTheH2SectionsInOrder(): void
    {
        // Two real sections of one panel, one anchored on the section, one on
        // its heading, plus an anchored H3. AU8: the H3 is listed nested under
        // its section (it was left out before), an H3 without a mark is not,
        // and contents and sections share one layout box.
        $stack = array_keys(array_filter(VIRTUSPHERE_HELP_SECTIONS, static fn (string $owner): bool => $owner === 'stack'));
        self::assertContains('help-stack-faq', $stack);
        self::assertContains('help-app-key', $stack);
        self::assertContains('help-backup', $stack);
        $html = '<div class="stack" id="panel-stack" role="tabpanel" data-tab-panel>'
            . '<section class="panel faq" id="help-stack-faq"><h2>Fragen &amp; Antworten</h2>'
            . '<h3 id="help-backup" tabindex="-1">Backup</h3><h3>Ohne Marke</h3></section>'
            . '<section class="panel"><h2 id="help-app-key" tabindex="-1">APP_KEY</h2><p>x</p></section>'
            . '</div>';

        $out = help_panel_with_toc($html, 'stack');

        self::assertSame(1, substr_count($out, '<nav class="panel help-toc" aria-labelledby="toc-stack" data-help-toc>'));
        self::assertSame(1, substr_count($out, '<h2 id="toc-stack">'));
        self::assertMatchesRegularExpression('~^<div[^>]*id="panel-stack"[^>]*>\s*<div class="help-panel-layout"><nav~', $out, 'the table opens the panel');
        // HL1/H12: each entry carries its escaped label once more in data-label
        // (the hidden bold copy that keeps the entry's height), the visible
        // label sits in a span.
        self::assertStringContainsString(
            '<ol><li><a href="' . h(help_url('stack', 'help-stack-faq')) . '" data-label="Fragen &amp; Antworten"><span>Fragen &amp; Antworten</span></a>'
            . '<ol><li><a href="help.php#help-backup" data-label="Backup"><span>Backup</span></a></li></ol></li>'
            . '<li><a href="' . h(help_url('stack', 'help-app-key')) . '" data-label="APP_KEY"><span>APP_KEY</span></a></li></ol>',
            $out,
            'the table lists every H2 in order with its marked H3 nested, keeps the escaped label and leaves an unmarked H3 out'
        );
        $content = substr($html, (int) strpos($html, '<section'), (int) strrpos($html, '</div>') - (int) strpos($html, '<section'));
        self::assertStringContainsString('<div class="stack help-panel-body" id="text-stack" tabindex="-1">' . $content . '</div></div>', $out, 'the panel content follows unchanged inside the layout box, as the skip target');
        self::assertStringEndsWith('</div>', $out, 'the panel stays closed');
    }

    public function testTheContentsOpenWithTheSkipLinkAndCarryTheirActionsAboveTheList(): void
    {
        // HL1/H9 and H2: skip link, heading, actions (back to top, print), list.
        $html = '<div class="stack" id="panel-stack" role="tabpanel" data-tab-panel>'
            . '<section class="panel faq" id="help-stack-faq"><h2>Eins</h2></section>'
            . '<section class="panel"><h2 id="help-app-key" tabindex="-1">Zwei</h2></section>'
            . '</div>';

        $out = help_panel_with_toc($html, 'stack');

        $nav = substr($out, (int) strpos($out, '<nav'), (int) strpos($out, '</nav>') - (int) strpos($out, '<nav'));
        $skip = strpos($nav, '<a class="help-toc-skip" href="#text-stack" data-help-toc-skip>' . h(__t('help.toc_skip')) . '</a>');
        $heading = strpos($nav, '<h2 id="toc-stack">');
        $actions = strpos($nav, '<p class="help-toc-actions"><a href="' . h(help_url('stack')) . '">' . h(__t('help.toc_top')) . '</a>');
        $print = strpos($nav, 'data-help-print hidden>');
        $list = strpos($nav, '<ol>');
        self::assertSame(0, strpos($nav, '<nav class="panel help-toc"'));
        self::assertNotFalse($skip, 'the contents carry the skip link');
        self::assertNotFalse($actions, 'the contents carry the way back to the top of the tab');
        self::assertNotFalse($print, 'the contents carry the print button');
        self::assertNotFalse($list);
        self::assertTrue($skip < $heading && $heading < $actions && $actions < $print && $print < $list, 'skip link, heading, actions, list');
        self::assertStringContainsString('<div class="help-toc-head"><a class="help-toc-skip"', $nav, 'skip link, heading and actions form the head that stays at the top of the column');
        self::assertStringContainsString('</button></p></div><ol>', $nav, 'the list follows the head');
        self::assertSame($skip, strpos($nav, '<a '), 'the skip link is the first link, before the back link and the entries');
        self::assertSame(1, substr_count($out, 'id="text-stack"'), 'the skip target exists once');
        self::assertStringNotContainsString('href="#help-', $nav, 'the skip link is no entry of the contents (help.js reads entries by #help-)');
    }

    public function testAPanelWithOneSectionGetsNoTable(): void
    {
        $html = '<div class="stack" id="panel-stack" data-tab-panel>'
            . '<section class="panel" id="help-stack-faq"><h2>Eins</h2></section></div>';

        self::assertSame($html, help_panel_with_toc($html, 'stack'));
    }

    public function testAnUnregisteredSectionAnchorIsRefused(): void
    {
        $html = '<div class="stack" id="panel-stack" data-tab-panel>'
            . '<section class="panel" id="help-stack-faq"><h2>Eins</h2></section>'
            . '<section class="panel" id="help-not-registered"><h2>Zwei</h2></section></div>';

        $this->expectException(InvalidArgumentException::class);
        help_panel_with_toc($html, 'stack');
    }
}
