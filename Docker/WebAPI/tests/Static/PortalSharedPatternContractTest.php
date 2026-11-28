<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

/**
 * R5 (PORTAL-B): three operating patterns have one owner each in
 * lib/portal_controls.php, and no page writes its own copy.
 *
 * - G23 back link: portal_back_link() is the only writer of a back button.
 * - G25 filter buttons: portal_filter_buttons() is the only writer of the
 *   apply/reset pair of a filter form.
 * - G28 empty value: portal_empty_value() is the only writer of the dash for a
 *   value that is not set (a grey dash plus screen-reader words).
 *
 * The scan set is derived from the tree (every PHP file under lib/ and
 * portal/), never listed. The empty-value exemptions are files owned by other
 * packages that still render a bare dash; each carries its exact count, so a new
 * bare dash in an exempt file fails as well, and an exemption whose dash is gone
 * fails as stale until it is removed here.
 */
final class PortalSharedPatternContractTest extends TestCase
{
    private const ROOT = __DIR__ . '/../..';

    private const OWNER = 'lib/portal_controls.php';

    /** A hand-written <a> whose label is a back key (common.back, vm_history.back, vm_edit.back_to_vms, ...). */
    private const HAND_BACK_LINK = '/<a\b(?:(?!<\/a>).){0,400}?__t\(\s*\'[a-z_]+\.back(?:_[a-z_]+)?\'/';

    /** A hand-written button, submit or link whose label is a filter apply/reset key. */
    private const HAND_FILTER_BUTTON = '/<(?:button|input|a)\b(?:(?!<\/button>|<\/a>).){0,400}?__t\(\s*\'[a-z_]+\.(?:filter_apply|filter_reset)\'/';

    /** Bare empty-value dashes: a quoted dash, a dash-only cell, a muted dash span, a dash-only template line. */
    private const BARE_DASHES = [
        '/\'(?:&mdash;|—)\'/u',
        '/<td[^>]*>\s*(?:&mdash;|—)\s*<\/td>/u',
        '/<span class="muted">(?:&mdash;|—)<\/span>/u',
        '/^[ \t]*(?:&mdash;|—)[ \t]*$/mu',
    ];

    /**
     * Files of other owners that still render a bare dash (handover in
     * docs/register/2026-11-28-PORTAL-B.md), plus one text API.
     *
     * @var array<string, int>
     */
    private const DASH_EXEMPTIONS = [
        // mecm_updated_display() returns text for h(), not HTML; PortalMecmUpdatedDisplayTest pins it.
        'lib/layout_presenters.php' => 1,
        // The live storage table: deploy_storage.js rewrites these cells (EMPTY_CELL).
        'lib/deploy_storage.php' => 4,
        'lib/correlation_display.php' => 1,
        'lib/settings/https_panel.php' => 1,
        'lib/system_status_directory_panels.php' => 4,
        'lib/system_status_mecm_panels.php' => 2,
        'lib/system_status_mecm_site_panel.php' => 2,
        'lib/system_status_service_panel.php' => 1,
        'lib/system_status_shared_panels.php' => 2,
        'lib/vm_phase_cells.php' => 1,
        'portal/dashboard.php' => 1,
    ];

    /** @return array<string, string> relative path => source */
    private static function sources(): array
    {
        $out = [];
        $iterator = new RecursiveIteratorIterator(new RecursiveDirectoryIterator(self::ROOT . '/lib', FilesystemIterator::SKIP_DOTS));
        foreach ($iterator as $file) {
            if ($file instanceof SplFileInfo && $file->getExtension() === 'php') {
                $relative = 'lib/' . str_replace('\\', '/', substr($file->getPathname(), strlen(self::ROOT . '/lib/')));
                $out[$relative] = (string) file_get_contents($file->getPathname());
            }
        }
        foreach ((array) glob(self::ROOT . '/portal/*.php') as $path) {
            $out['portal/' . basename((string) $path)] = (string) file_get_contents((string) $path);
        }
        ksort($out);

        return $out;
    }

    public function testTheScanSeesTheWholeTree(): void
    {
        $sources = self::sources();
        self::assertArrayHasKey(self::OWNER, $sources);
        self::assertArrayHasKey('portal/vms.php', $sources);
        self::assertArrayHasKey('lib/settings/system_panel.php', $sources, 'the scan must descend into lib/ subdirectories');
        self::assertGreaterThan(100, count($sources));
    }

    public function testNoPageWritesItsOwnBackLink(): void
    {
        $offenders = [];
        foreach (self::sources() as $path => $source) {
            if ($path !== self::OWNER && preg_match(self::HAND_BACK_LINK, $source) === 1) {
                $offenders[] = $path;
            }
            if ($path !== self::OWNER && str_contains($source, 'data-back-link')) {
                $offenders[] = $path . ' (data-back-link)';
            }
        }

        self::assertSame([], $offenders, 'a back button comes from portal_back_link() (R5/G23)');
        self::assertStringContainsString('function portal_back_link(', self::sources()[self::OWNER]);
    }

    public function testNoFilterFormWritesItsOwnApplyOrResetButton(): void
    {
        $offenders = [];
        foreach (self::sources() as $path => $source) {
            if ($path === self::OWNER) {
                continue;
            }
            if (preg_match(self::HAND_FILTER_BUTTON, $source) === 1) {
                $offenders[] = $path;
            }
            if (str_contains($source, 'data-filter-apply') || str_contains($source, 'data-filter-reset')) {
                $offenders[] = $path . ' (data-filter-*)';
            }
        }

        self::assertSame([], $offenders, 'a filter form takes its buttons from portal_filter_buttons() (R5/G25)');
    }

    public function testEveryEmptyValueComesFromTheSharedPlaceholder(): void
    {
        $counts = [];
        foreach (self::sources() as $path => $source) {
            $count = 0;
            foreach (self::BARE_DASHES as $pattern) {
                $count += (int) preg_match_all($pattern, $source);
            }
            if ($count > 0) {
                $counts[$path] = $count;
            }
        }

        $unexpected = array_diff_key($counts, self::DASH_EXEMPTIONS);
        self::assertSame([], $unexpected, 'an empty value renders through portal_empty_value() (R5/G28)');
        foreach (self::DASH_EXEMPTIONS as $path => $allowed) {
            self::assertSame(
                $allowed,
                $counts[$path] ?? 0,
                sprintf('%s: exemption count is %d; a new bare dash belongs in portal_empty_value(), a removed one shrinks the exemption', $path, $allowed)
            );
        }
    }

    public function testThePlaceholderIsAMutedDashWithWordsForScreenReaders(): void
    {
        require_once self::ROOT . '/lib/layout_presenters.php';
        $html = portal_empty_value();
        self::assertStringContainsString('class="empty-value"', $html);
        self::assertStringContainsString('<span aria-hidden="true">&mdash;</span>', $html);
        self::assertStringContainsString('<span class="sr-only">' . h(__t('common.not_set')) . '</span>', $html);
    }
}
