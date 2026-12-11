<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/copy_control.php';

final class PortalCopyControlTest extends TestCase
{
    protected function tearDown(): void
    {
        Lang::load(Lang::DEFAULT_LOCALE);
    }

    public function testStaticValueIsEscapedExactlyAndRemainsSelectable(): void
    {
        Lang::load('en');
        $value = 'Ä <&" 😀';
        $html = portal_copy_value($value, 'VM identity', true);

        self::assertStringContainsString('<code class="copy-value">' . h($value) . '</code>', $html);
        self::assertStringContainsString('data-copy-value="' . h($value) . '"', $html);
        // K11: a short value is part of the name, escaped like the value itself.
        self::assertStringContainsString('aria-label="' . h('Copy VM identity: ' . $value) . '"', $html);
        self::assertStringContainsString('type="button"', $html);
        self::assertStringContainsString('role="status"', $html);
    }

    public function testButtonCarriesItsThreeLabelsAndAHiddenLiveStatus(): void
    {
        Lang::load('de');
        $html = portal_copy_value('scripts/backup.sh', 'Pfad', true);

        // K2: the confirmation shows inside the button, so all three labels are
        // rendered in it from the start (same width before and after a click).
        self::assertStringContainsString(
            '<span class="copy-labels"><span class="copy-label copy-label-idle">Kopieren</span>'
            . '<span class="copy-label copy-label-done">Kopiert</span>'
            . '<span class="copy-label copy-label-failed">Fehler</span></span></button>',
            $html
        );
        // The status line is a live region for screen readers only: rendered,
        // not hidden (a hidden region is not announced), visually clipped.
        self::assertStringContainsString('<span class="copy-status sr-only" role="status" data-copy-status></span>', $html);
        self::assertStringNotContainsString('data-copy-status hidden', $html);
        self::assertStringContainsString('data-copy-done="Kopiert"', $html);
        self::assertStringContainsString('data-copy-failed="' . h(__t('common.copy_failed')) . '"', $html);
    }

    public function testFailureLabelIsNoWiderThanTheIdleLabelInGerman(): void
    {
        Lang::load('de');
        self::assertLessThanOrEqual(mb_strlen(__t('common.copy')), mb_strlen(__t('common.copy_failed_short')));
        self::assertLessThanOrEqual(mb_strlen(__t('common.copy')), mb_strlen(__t('common.copy_done')));
    }

    public function testNamedValueStopsAtTheLengthLimitAndAtLineBreaks(): void
    {
        Lang::load('de');
        $atLimit = str_repeat('ä', PORTAL_COPY_NAMED_VALUE_MAX);
        self::assertStringContainsString('aria-label="Befehl kopieren: ' . $atLimit . '"', portal_copy_value($atLimit, 'Befehl', true));

        $overLimit = $atLimit . 'x';
        self::assertStringContainsString('aria-label="Befehl kopieren"', portal_copy_value($overLimit, 'Befehl', true));

        self::assertStringContainsString('aria-label="Supportkopie kopieren"', portal_copy_value("Zeile 1\nZeile 2", 'Supportkopie'));
        self::assertStringContainsString('aria-label="Wert kopieren"', portal_copy_value("a\tb", 'Wert'));

        // The help's longest command keeps its value in the name.
        $schedule = 'sudo sh scripts/install-backup-schedule.sh --schedule "0 6 * * *"';
        self::assertStringContainsString(
            'aria-label="' . h('Befehl kopieren: ' . $schedule) . '"',
            portal_copy_value($schedule, 'Befehl', true)
        );
    }

    public function testNamedValueIsFilledInOnePassAndNeverReadAsAPlaceholder(): void
    {
        Lang::load('en');
        $html = portal_copy_value(':label :value', 'Path', true);
        self::assertStringContainsString('aria-label="Copy Path: :label :value"', $html);
    }

    public function testFormAndLinkButtonsKeepTheirPlainName(): void
    {
        Lang::load('en');
        self::assertStringContainsString('aria-label="Copy support copy"', portal_copy_input_button('support', 'short', 'support copy'));
        self::assertStringContainsString(
            'aria-label="Copy Link to this attempt"',
            portal_copy_local_link('package_run.php?run_id=abc', 'Link to this attempt')
        );
        self::assertStringContainsString('copy-label-failed">Failed</span>', portal_copy_local_link('package_run.php?run_id=abc', 'x'));
    }

    public function testFormButtonNamesOnlyItsSourceAndNeverCachesTheValue(): void
    {
        Lang::load('en');
        $html = portal_copy_input_button('package-report-support-text', 'current-value', 'support copy');

        self::assertStringContainsString('data-copy-source="package-report-support-text"', $html);
        self::assertStringNotContainsString('data-copy-value=', $html);
        self::assertStringNotContainsString('current-value', $html);
    }

    public function testEmptyStaticValueHasNoCopyAction(): void
    {
        self::assertStringNotContainsString('button', portal_copy_value('', 'anything'));
        self::assertStringContainsString('hidden', portal_copy_input_button('field-id', '', 'field'));
    }

    public function testLocalLinkKeepsANavigableFallbackAndNeverEmbedsARequestHost(): void
    {
        Lang::load('en');
        $html = portal_copy_local_link('package_run.php?mission_id=3&vm_id=7&run_id=abc', 'Link to this attempt');

        self::assertStringContainsString('href="package_run.php?mission_id=3&amp;vm_id=7&amp;run_id=abc"', $html);
        self::assertStringContainsString('data-copy-link="package_run.php?mission_id=3&amp;vm_id=7&amp;run_id=abc"', $html);
        self::assertStringNotContainsString('http://', $html);
        $this->expectException(InvalidArgumentException::class);
        portal_copy_local_link('https://outside.example/run', 'Outside');
    }
}
