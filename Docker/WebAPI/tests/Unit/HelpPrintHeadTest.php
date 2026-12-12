<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/lang.php';
require_once dirname(__DIR__, 2) . '/lib/portal_time.php';
require_once dirname(__DIR__, 2) . '/lib/help_page.php';
require_once dirname(__DIR__, 2) . '/lib/help_print.php';

/**
 * HL2/H7: a printed help tab begins with a head line: the title of the help,
 * the tab, the date and time in the display language and the portal release
 * from the source the Version tab reads. help.php puts it first into every
 * rendered panel; help.css shows it only in print.
 */
final class HelpPrintHeadTest extends TestCase
{
    protected function tearDown(): void
    {
        Lang::load('de');
    }

    public function testTheValuesUseThePortalDateFormatAndTheRelease(): void
    {
        foreach (['de', 'en'] as $locale) {
            Lang::load($locale);
            $values = help_print_head_values(1_800_000_000, '2026.12.4');
            self::assertSame(portal_format_epoch(1_800_000_000), $values['date'], $locale . ': the one date formatter of the portal');
            self::assertSame(__t('help.toc_print_version', ['version' => '2026.12.4']), $values['version'], $locale);
            self::assertStringContainsString('2026.12.4', $values['version'], $locale);
        }
    }

    public function testWithoutAValidReleaseTheHeadSaysWhatTheVersionTabSays(): void
    {
        Lang::load('en');

        self::assertSame(__t('settings.version_portal_invalid'), help_print_head_values(1_800_000_000, null)['version']);
    }

    public function testTheHeadNamesHelpTabDateAndVersionAndStaysOutOfTheAccessibilityTree(): void
    {
        foreach (['de' => 'VirtuSphere Hilfe', 'en' => 'VirtuSphere Help'] as $locale => $title) {
            Lang::load($locale);
            $head = help_print_head('Rollen & Benutzer', ['date' => '12.12.2026 21:50:00', 'version' => 'Version 2026.12.4']);

            self::assertStringStartsWith('<div class="help-print-head" aria-hidden="true" data-help-print-head>', $head, $locale);
            self::assertStringContainsString('<strong data-help-print-title>' . $title . '</strong>', $head, $locale);
            self::assertStringContainsString('<span data-help-print-tab>Rollen &amp; Benutzer</span>', $head, $locale . ': the tab label is escaped');
            self::assertStringContainsString('<span data-help-print-date>12.12.2026 21:50:00</span>', $head, $locale);
            self::assertStringContainsString('<span data-help-print-version>Version 2026.12.4</span>', $head, $locale);
        }
    }

    public function testTheHeadOpensThePanelBeforeContentsAndText(): void
    {
        $html = '<div class="stack" id="panel-stack" role="tabpanel" data-tab-panel>'
            . '<section class="panel" id="help-stack-faq"><h2>Eins</h2></section>'
            . '<section class="panel"><h2 id="help-app-key" tabindex="-1">Zwei</h2></section>'
            . '</div>';
        $head = '<div class="help-print-head" aria-hidden="true" data-help-print-head>x</div>';

        $out = help_panel_with_print_head(help_panel_with_toc($html, 'stack'), 'stack', $head);

        self::assertMatchesRegularExpression('~^<div[^>]*id="panel-stack"[^>]*>\s*' . preg_quote($head, '~') . '\s*<div class="help-panel-layout"><nav~', $out);
        self::assertSame(1, substr_count($out, 'data-help-print-head'));
        self::assertStringEndsWith('</div>', $out);
    }

    public function testAPanelWithoutContentsGetsTheHeadToo(): void
    {
        $html = '<div class="stack" id="panel-stack" data-tab-panel><section class="panel" id="help-stack-faq"><h2>Eins</h2></section></div>';
        $head = '<div class="help-print-head" aria-hidden="true" data-help-print-head>x</div>';

        $out = help_panel_with_print_head(help_panel_with_toc($html, 'stack'), 'stack', $head);

        self::assertMatchesRegularExpression('~^<div[^>]*id="panel-stack"[^>]*>\s*' . preg_quote($head, '~') . '<section~', $out);
    }
}
