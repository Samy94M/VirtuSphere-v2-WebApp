<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

final class PortalCopyControlContractTest extends TestCase
{
    private function source(string $relative): string
    {
        $path = str_replace('\\', '/', dirname(__DIR__, 2)) . '/' . $relative;
        self::assertFileExists($path, $relative . ' must exist');

        return (string) file_get_contents($path);
    }

    public function testOneSharedRendererOwnsAccessibleCopyActions(): void
    {
        $helper = $this->source('lib/copy_control.php');
        self::assertStringContainsString('type="button"', $helper);
        self::assertStringContainsString('role="status"', $helper);
        self::assertStringContainsString('class="copy-status sr-only"', $helper);
        self::assertStringContainsString("__t('common.copy_failed_short')", $helper);
        self::assertStringContainsString("'common.copy_value_named'", $helper);
        self::assertStringContainsString("__t('common.copy_failed')", $helper);
        self::assertStringContainsString('data-copy-source=', $helper);
        self::assertStringContainsString('data-copy-value=', $helper);

        self::assertStringContainsString('portal_copy_button(', $this->source('lib/correlation_display.php'));
    }

    public function testRemainingSurfacesUseTheSharedRenderer(): void
    {
        self::assertStringContainsString('portal_copy_value((string) $job[\'id\']', $this->source('portal/deploy_log.php'));

        $report = $this->source('lib/package_report_page.php');
        self::assertStringContainsString('portal_copy_local_link(', $report);
        self::assertStringContainsString("portal_copy_input_button('package-report-support-text'", $report);
    }

    public function testVmListAndEditorOfferNoCopyAction(): void
    {
        // Operator decision 2026-10-17: names and network values in the VM
        // list and editor are plain text and inputs. Derived from the file
        // names so a new VM renderer is covered without editing a list here.
        $root = str_replace('\\', '/', dirname(__DIR__, 2));
        $files = array_merge(glob($root . '/lib/vm*.php') ?: [], [$root . '/portal/vms.php', $root . '/portal/vm_edit.php']);
        self::assertGreaterThan(5, count($files), 'the VM renderers must be found');
        foreach ($files as $file) {
            $source = (string) file_get_contents($file);
            self::assertStringNotContainsString('portal_copy_', $source, basename($file));
            self::assertStringNotContainsString('copy_control.php', $source, basename($file));
        }
    }

    public function testBrowserReadsCurrentFieldsAndHasARealFailureBranch(): void
    {
        $core = $this->source('portal/assets/core.js');
        self::assertStringContainsString('document.getElementById(sourceId)', $core);
        self::assertStringContainsString("typeof source.value === 'string' ? source.value", $core);
        self::assertStringContainsString("button.hidden = currentValue(button) === ''", $core);
        self::assertStringContainsString('navigator.clipboard.writeText(value).then(', $core);
    }

    /** The copy handler of core.js, from initCopyButtons() to the next init function. */
    private function copyHandler(): string
    {
        $core = $this->source('portal/assets/core.js');
        $start = strpos($core, 'function initCopyButtons()');
        self::assertNotFalse($start, 'core.js must define initCopyButtons()');
        $end = strpos($core, 'initConfirmDialog();', $start);
        self::assertNotFalse($end);

        return substr($core, $start, $end - $start);
    }

    public function testAMissingOrRefusingClipboardFallsBackToTheOlderCopyPath(): void
    {
        // HK1/K1: over plain HTTP with a host name there is no
        // navigator.clipboard; a refused write (rejected promise or a throw)
        // takes the same fallback, and only when that fails too is the click
        // a failure.
        $copy = $this->copyHandler();
        self::assertStringContainsString("document.execCommand('copy') === true", $copy);
        self::assertMatchesRegularExpression(
            "/if \\(!navigator\\.clipboard \\|\\| typeof navigator\\.clipboard\\.writeText !== 'function'\\) \\{\\s*fallback\\(\\);/",
            $copy
        );
        self::assertMatchesRegularExpression('/announce\(button, value, true\);\s*\}, fallback\);/', $copy, 'a rejected write falls back');
        self::assertMatchesRegularExpression('/catch \(error\) \{\s*fallback\(\);/', $copy, 'a throwing write falls back');
        self::assertStringContainsString('announce(button, value, legacyCopy(button, value))', $copy);
    }

    public function testTheFallbackFieldIsShortLivedReadOnlyAndCopiesTheExactValue(): void
    {
        $copy = $this->copyHandler();
        // Beside the button, so it also works inside a modal dialog; never a
        // second lasting value in the document.
        self::assertStringContainsString('button.parentNode.insertBefore(field, button.nextSibling)', $copy);
        self::assertStringContainsString('field.readOnly = true', $copy);
        self::assertMatchesRegularExpression('/finally \{[^}]*field\.parentNode\.removeChild\(field\);\s*button\.focus\(\{ preventScroll: true \}\);/s', $copy);
        // Byte for byte: the copy listener sets the untouched value, and the
        // copy path trims nothing.
        self::assertStringContainsString("event.clipboardData.setData('text/plain', value)", $copy);
        self::assertStringNotContainsString('.trim(', $copy);
        self::assertStringNotContainsString('.style', $copy, 'CSP: styling through classes in the stylesheet only');
        self::assertStringContainsString("field.className = 'copy-scratch'", $copy);
    }

    public function testTheOutcomeShowsInsideTheButtonAndTheStatusStaysForScreenReaders(): void
    {
        $copy = $this->copyHandler();
        self::assertStringContainsString("button.setAttribute('data-copy-state', ok ? 'done' : 'failed')", $copy);
        self::assertStringNotContainsString('status.hidden', $copy, 'the status line is never shown as visible text');
        self::assertStringContainsString('selectShownValue(button, value)', $copy);

        $css = $this->source('portal/assets/css/panels.css');
        self::assertMatchesRegularExpression('/\.copy-label \{\s*grid-area: 1 \/ 1;/', $css, 'the labels share one grid cell, so the width never changes');
        self::assertMatchesRegularExpression('/\.copy-scratch \{\s*position: absolute;/', $css, 'the fallback field is out of flow');
        self::assertDoesNotMatchRegularExpression('/\.copy-status \{/', $css, 'the status line has no visible style of its own; it is .sr-only');
    }

    public function testWithoutJavaScriptNoCopyButtonIsShown(): void
    {
        // K7: the head script of layout_header() marks the document before the
        // body is parsed, outside the try block of the theme read (a storage
        // error must not leave the buttons hidden); core.js sets the same mark
        // for a head without it. Without the mark the button is not displayed.
        $layout = $this->source('lib/layout.php');
        self::assertMatchesRegularExpression(
            "/<script nonce=\"<\\?php echo \\\$nonce; \\?>\">\\s*(\\/\\/[^\\n]*\\n\\s*)*document\\.documentElement\\.setAttribute\\('data-js', ''\\);\\s*try \\{/",
            $layout
        );
        self::assertStringContainsString("document.documentElement.setAttribute('data-js', '')", $this->copyHandler());
        self::assertMatchesRegularExpression(
            '/html:not\(\[data-js\]\) \.copy-button \{\s*display: none;\s*\}/',
            $this->source('portal/assets/css/panels.css')
        );
    }

    public function testOverviewHelpOwnsTheFallbackExplanation(): void
    {
        self::assertStringContainsString("'help-copying-values' => 'overview'", $this->source('lib/help_page.php'));
        self::assertStringContainsString('id="help-copying-values"', $this->source('lib/help/overview.php'));
    }
}
