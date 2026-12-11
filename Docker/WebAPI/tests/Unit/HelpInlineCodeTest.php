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

        // K6 (HK2): a document of the project folder is code without a button.
        self::assertStringContainsString('<code class="help-code">docs/operations/backup.md</code>.', $out);
        self::assertStringNotContainsString('data-copy-value="docs/', $out);
        self::assertStringContainsString('<code class="copy-value">/var/log/virtusphere-backup.log</code>', $out);
        self::assertStringContainsString('<code class="copy-value">%ProgramData%\\VirtuSphere\\Logs</code>', $out);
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

    /** The values the copy buttons of a rendered help text copy, decoded. @return list<string> */
    private function copiedValues(string $html): array
    {
        preg_match_all('~data-copy-value="([^"]*)"~', $html, $found);

        return array_map(static fn (string $value): string => html_entity_decode($value, ENT_QUOTES | ENT_HTML5, 'UTF-8'), $found[1]);
    }

    private function buttonCount(string $html): int
    {
        return substr_count($html, 'copy-button"');
    }

    /** One sentence the way a partial writes it: escaped inside a paragraph. */
    private function sentence(string $text): string
    {
        return help_render_inline_code('<p>' . h($text) . '</p>');
    }

    // K3 (HK2): an incomplete command is shown as code and never copied.

    public function testACommandWithAnEllipsisOrAPlaceholderIsCodeWithoutAButton(): void
    {
        $out = $this->sentence('Start it with "docker compose exec -T php …", not in the portal.');

        self::assertStringContainsString('<code class="help-code">docker compose exec -T php …</code>', $out);
        self::assertSame(0, $this->buttonCount($out));
        self::assertStringNotContainsString('&quot;', $out);

        $german = $this->sentence('Es klappt „curl http://<adresse>:8021/portal/health.php“ auf dem Host.');
        self::assertStringContainsString('<code class="help-code">curl http://&lt;adresse&gt;:8021/portal/health.php</code>', $german);
        self::assertSame(0, $this->buttonCount($german));
    }

    public function testACommandWithoutAPlaceholderStaysCopyable(): void
    {
        $out = $this->sentence('Run "curl http://127.0.0.1:8021/portal/health.php" there.');

        self::assertSame(['curl http://127.0.0.1:8021/portal/health.php'], $this->copiedValues($out));
        self::assertStringContainsString('<code class="copy-value">curl http://127.0.0.1:8021/portal/health.php</code>', $out);
    }

    // K4 (HK2): the restore test command is code with one button as a whole.

    /** @return array<string, array{string}> */
    public static function localesProvider(): array
    {
        return ['de' => ['de'], 'en' => ['en']];
    }

    #[\PHPUnit\Framework\Attributes\DataProvider('localesProvider')]
    public function testTheRestoreTestCommandOfTheBackupCardIsOneCopyValue(string $locale): void
    {
        require_once dirname(__DIR__, 2) . '/lib/backup_evidence.php';
        Lang::load($locale);
        $out = $this->sentence(__t('help_settings.settings_backup_p5', [
            'days' => VIRTUSPHERE_RESTORE_DRILL_DUE_DAYS,
            'command' => VIRTUSPHERE_RESTORE_DRILL_RECORD_COMMAND,
        ]));

        self::assertSame(['sudo sh scripts/restore_test.sh'], $this->copiedValues($out), $locale);
        self::assertStringNotContainsString('(sudo sh', $out, $locale);
    }

    // K5 (HK2): a path with a closing slash stays whole; the slash is never behind the button.

    #[\PHPUnit\Framework\Attributes\DataProvider('localesProvider')]
    public function testAPathWithAClosingSlashStaysWholeCode(string $locale): void
    {
        Lang::load($locale);
        $out = $this->sentence(__t('help_settings.settings_backup_p4'));

        self::assertContains('Docker/backups/', $this->copiedValues($out), $locale);
        self::assertStringNotContainsString('</span>/', $out, $locale);
        self::assertStringNotContainsString('data-copy-value="Docker/backups"', $out, $locale);

        $dot = $this->sentence('Written to Docker/backups/. Then scripts/backup.sh.');
        self::assertStringContainsString('<code class="copy-value">Docker/backups/</code>', $dot);
        self::assertStringContainsString('</span>. Then', $dot);
        self::assertStringContainsString('<code class="copy-value">scripts/backup.sh</code>', $dot);
    }

    // K6 (HK2): documents of the project folder are not reachable in the portal.

    public function testDocumentPathsAreCodeWithoutAButtonAndHostAndProjectPathsKeepOne(): void
    {
        $out = $this->sentence('See docs/operations/backup.md and docs/operations, then scripts/backup.sh, Docker/backups/, Ansible/host-identity/virtusphere-host-identity.sh, /etc/ssh, /var/log/virtusphere-backup.log, %ProgramFiles%\\VirtuSphere\\Logs.');

        self::assertStringContainsString('<code class="help-code">docs/operations/backup.md</code>', $out);
        self::assertStringContainsString('<code class="help-code">docs/operations</code>', $out);
        self::assertSame(
            ['scripts/backup.sh', 'Docker/backups/', 'Ansible/host-identity/virtusphere-host-identity.sh', '/etc/ssh', '/var/log/virtusphere-backup.log', '%ProgramFiles%\\VirtuSphere\\Logs'],
            $this->copiedValues($out),
        );
    }

    // K9 (HK2): one rule for what becomes code, with counter examples.

    public function testTheValuesOfTheReportBecomeCodeWithAButton(): void
    {
        $out = $this->sentence('Logs: C:\\Program Files\\VirtuSphere\\Logs. Run install-VirtuSphere-MECM.ps1 -Upgrade -ServerOnly as administrator. Check /tmp. The tool lib/app_key_rotate.php runs in the container.');

        self::assertSame(
            ['C:\\Program Files\\VirtuSphere\\Logs', 'install-VirtuSphere-MECM.ps1 -Upgrade -ServerOnly', '/tmp', 'lib/app_key_rotate.php'],
            $this->copiedValues($out),
        );
        self::assertStringContainsString('</span>. Run', $out);
        self::assertStringContainsString('</span> as administrator.', $out);
        self::assertStringContainsString('</span>. The tool', $out);
    }

    public function testProseThatLooksLikeAValueStaysPlainText(): void
    {
        $plain = '<p>' . h('Written on 11/12/2026 or 3/5 steps, HTTP/HTTPS, ESXi/Ansible, und/oder, /tmpfoo and a/tmp, visit https://example.org/docs/operations/backup.md, the installer install-VirtuSphere-MECM.ps1 prompts, mecm_autoimporter.ps1. Old C: drive, a library/helper, the lib folder.') . '</p>';

        self::assertSame($plain, help_render_inline_code($plain));
    }

    // Count over the rendered help: the same buttons in German and English, none at a document.

    /** @return array<string, string> panel => rendered html */
    private function renderedHelp(string $locale): array
    {
        require_once dirname(__DIR__, 2) . '/lib/deploy_display.php';
        require_once dirname(__DIR__, 2) . '/lib/vm_network_contract.php';
        require_once dirname(__DIR__, 2) . '/lib/ansible_command_modes.php';
        require_once dirname(__DIR__, 2) . '/lib/connection_errors.php';
        require_once dirname(__DIR__, 2) . '/lib/system_status.php';
        require_once dirname(__DIR__, 2) . '/lib/password_policy.php';
        require_once dirname(__DIR__, 2) . '/lib/mission_transfer.php';
        Lang::load($locale);
        $render = static function (string $partial): string {
            $user = ['role' => VIRTUSPHERE_ROLE_ADMIN];
            $canUsers = true;
            ob_start();
            try {
                require dirname(__DIR__, 2) . '/lib/help/' . $partial;
            } finally {
                $html = (string) ob_get_clean();
            }

            return $html;
        };
        $panels = [];
        foreach (VIRTUSPHERE_HELP_PANELS as $panel => $definition) {
            if ($panel === 'users') {
                // The users partial reads the configured password minimum from
                // the database, which a unit test has none of: its catalog
                // text goes through the same renderer instead.
                $catalog = require dirname(__DIR__, 2) . '/lang/' . $locale . '/help_users.php';
                $panels[$panel] = help_render_inline_code('<p>' . implode('</p><p>', array_map('h', $catalog)) . '</p>');
                continue;
            }
            $panels[$panel] = help_render_inline_code($render($definition['partial']));
        }

        return $panels;
    }

    public function testTheRenderedHelpHasTheSameButtonsInBothLanguagesAndNoneAtADocument(): void
    {
        $german = $this->renderedHelp('de');
        $english = $this->renderedHelp('en');

        $total = 0;
        foreach ($german as $panel => $html) {
            self::assertSame($this->buttonCount($html), $this->buttonCount($english[$panel]), 'buttons in panel ' . $panel);
            foreach ([$html, $english[$panel]] as $rendered) {
                foreach ($this->copiedValues($rendered) as $value) {
                    self::assertStringStartsNotWith('docs/', $value, $panel . ': a document path has no button');
                    self::assertStringNotContainsString('…', $value, $panel . ': ' . $value);
                    self::assertDoesNotMatchRegularExpression('~<[^<>\s]+>~', $value, $panel . ': ' . $value);
                }
            }
            $total += $this->buttonCount($html);
        }
        self::assertGreaterThan(10, $total, 'the help still has copy buttons');
    }
}
