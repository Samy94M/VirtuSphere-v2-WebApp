<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/help_render.php';

/**
 * AU8: commands and paths in the rendered help text become code with the shared
 * copy control; quoted portal words, links, headings, existing code and the
 * figures stay as written.
 */
final class HelpInlineCodeTest extends TestCase
{
    protected function setUp(): void
    {
        Lang::load('en');
    }

    protected function tearDown(): void
    {
        Lang::load(Lang::DEFAULT_LOCALE);
    }

    public function testAQuotedCommandBecomesCodeWithACopyButtonAndLosesItsQuotes(): void
    {
        $html = '<p>' . h('Run „sudo sh scripts/backup.sh“ on the host.') . '</p>';
        $out = help_render_inline_code($html);

        self::assertStringContainsString('<code class="copy-value">sudo sh scripts/backup.sh</code>', $out);
        self::assertStringContainsString('data-copy-value="sudo sh scripts/backup.sh"', $out);
        // K11 (HK1): the value is part of the name, so buttons in one paragraph differ.
        self::assertStringContainsString('aria-label="Copy Command: sudo sh scripts/backup.sh"', $out);
        self::assertStringNotContainsString('„', $out);
        self::assertStringStartsWith('<p>Run <span class="copy-control">', $out);
        self::assertStringEndsWith(' on the host.</p>', $out);
    }

    public function testACommandInEnglishQuotesBecomesCodeToo(): void
    {
        $html = '<p>' . h('Check "docker compose ps" and run "sudo sh scripts/restore_test.sh".') . '</p>';
        $out = help_render_inline_code($html);

        self::assertStringContainsString('<code class="copy-value">docker compose ps</code>', $out);
        self::assertStringContainsString('<code class="copy-value">sudo sh scripts/restore_test.sh</code>', $out);
        self::assertStringNotContainsString('&quot;', $out);
        self::assertStringEndsWith('</span>.</p>', $out);
    }

    public function testAPathBecomesCodeWithoutTheFullStopOfItsSentence(): void
    {
        $out = help_render_inline_code('<li>' . h('See docs/operations/backup.md. Logs: /var/log/virtusphere-backup.log and %ProgramData%\\VirtuSphere\\Logs.') . '</li>');

        self::assertStringContainsString('<code class="copy-value">docs/operations/backup.md</code>', $out);
        self::assertStringContainsString('<code class="copy-value">/var/log/virtusphere-backup.log</code>', $out);
        self::assertStringContainsString('<code class="copy-value">%ProgramData%\\VirtuSphere\\Logs</code>', $out);
        self::assertStringContainsString('aria-label="Copy Path: docs/operations/backup.md"', $out);
        self::assertStringContainsString('aria-label="Copy Path: /var/log/virtusphere-backup.log"', $out);
        self::assertStringEndsWith('</span>.</li>', $out);
    }

    public function testQuotedPortalWordsAndPlainTextStayAsWritten(): void
    {
        $html = '<p>' . h('The state „Completed“ and „docker compose“ alone, 3/5 steps, HTTP/HTTPS, ESXi/Ansible & "quotes".') . '</p>';

        self::assertSame($html, help_render_inline_code($html));
    }

    public function testLinksHeadingsCodeAndFiguresAreLeftAlone(): void
    {
        $html = '<h3 id="help-x">Run docs/operations/backup.md</h3>'
            . '<a href="x">docs/operations/backup.md</a>'
            . '<code>scripts/backup.sh</code>'
            . '<svg><title>docs/operations/flows.md</title><text>scripts/x.sh</text></svg>'
            . '<summary>„sudo sh scripts/restore_test.sh“</summary>';

        self::assertSame($html, help_render_inline_code($html));
    }

    public function testTextAfterASkippedElementIsConvertedAgain(): void
    {
        $out = help_render_inline_code('<p><a href="x">link</a> then scripts/backup.sh</p>');

        self::assertStringContainsString('<a href="x">link</a> then <span class="copy-control"><code class="copy-value">scripts/backup.sh</code>', $out);
    }
}
