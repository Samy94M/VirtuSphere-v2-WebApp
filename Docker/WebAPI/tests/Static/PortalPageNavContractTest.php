<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once __DIR__ . '/../Support/CssRules.php';

/**
 * Two portal shapes that look like styling decisions but are contracts.
 *
 * The first is the server-rendered page navigation. Missions/templates and the
 * detail/VM pair each switch between two ADDRESSES, and a set of links that
 * merely looks like tabs must not be announced as an ARIA tab widget: that
 * promises a panel swapped in place, arrow-key movement between the tabs and a
 * single tab stop, none of which exist here. So `role="tab"` and
 * `aria-selected` stay out of the portal pages by contract, and exactly one
 * entry carries `aria-current="page"` - two would say the reader is in two
 * places at once, none would leave the whole set unanchored. The one exception
 * is help.php/settings.php, which are real in-page tab widgets with real panels
 * and are named here rather than matched by a pattern.
 *
 * The second is the pinned action column. It is opt-in on purpose: the VM list
 * is the only table wide enough that the row actions leave the viewport while
 * the row is still the one the operator means, and pinning a column costs
 * horizontal space on every table that does not need it. users.php is called
 * out explicitly because it is the other table with row actions and the one a
 * later copy-paste would reach for first.
 */
final class PortalPageNavContractTest extends TestCase
{
    /**
     * The real ARIA tab widgets. Both render panels in the same document and
     * drive them from assets/core.js, so they keep role="tab"/aria-selected.
     *
     * @var list<string>
     */
    private const TAB_WIDGET_PAGES = ['portal/help.php', 'portal/settings.php'];

    /** The one table that opts into the pinned action column. */
    private const STICKY_ACTIONS_PAGE = 'portal/vms.php';

    private function repoRoot(): string
    {
        return str_replace('\\', '/', dirname(__DIR__, 2));
    }

    private function source(string $relative): string
    {
        $path = $this->repoRoot() . '/' . $relative;
        self::assertFileExists($path, $relative . ' must exist');

        return (string) file_get_contents($path);
    }

    /**
     * Every portal stylesheet, in cascade order, as one text.
     *
     * Globbed rather than named. This used to read `components.css`, and
     * Etappe 16 split that file into four: a guard that names one sheet goes
     * quiet the moment its rules move next door, which is the same trap the
     * portal rules describe for renderer scans.
     */
    private function styles(): string
    {
        $sheets = CssRules::stylesheets($this->repoRoot());
        self::assertNotSame([], $sheets, 'no portal stylesheet found; the scan root moved');

        return implode("\n", $sheets);
    }

    /**
     * The file with its PHP comments removed.
     *
     * The guards below look for MARKUP, and every rule here is one a comment
     * has a legitimate reason to name: this contract is explained in prose in
     * lib/layout_presenters.php, and a page that opts out says why. Matching
     * the explanation of a rule as a violation of it is how a guard teaches
     * people to stop writing the explanation.
     */
    private function markup(string $relative): string
    {
        $out = '';
        foreach (token_get_all($this->source($relative)) as $token) {
            if (is_array($token) && in_array($token[0], [T_COMMENT, T_DOC_COMMENT], true)) {
                continue;
            }
            $out .= is_array($token) ? $token[1] : $token;
        }

        return $out;
    }

    /**
     * Every portal page plus the lib/ modules they render through, which is
     * where a partial extracted out of a page would otherwise escape the scan
     * (the same reason PortalConfirmNamingContractTest globs instead of listing).
     *
     * @return list<string>
     */
    private function portalSources(): array
    {
        $out = [];
        foreach (['portal/*.php', 'lib/*.php', 'lib/*/*.php'] as $pattern) {
            foreach (glob($this->repoRoot() . '/' . $pattern) ?: [] as $path) {
                $out[] = substr(str_replace('\\', '/', $path), strlen($this->repoRoot()) + 1);
            }
        }
        self::assertNotSame([], $out, 'the portal source scan matched nothing at all');

        return $out;
    }

    public function testOnlyTheRealTabWidgetsUseTabRoles(): void
    {
        foreach ($this->portalSources() as $relative) {
            if (in_array($relative, self::TAB_WIDGET_PAGES, true)) {
                continue;
            }
            $source = $this->markup($relative);
            self::assertStringNotContainsString(
                'role="tab"',
                $source,
                $relative . ' announces an ARIA tab widget; page navigation uses portal_page_nav() instead'
            );
            self::assertStringNotContainsString(
                'aria-selected',
                $source,
                $relative . ' uses aria-selected outside a real tab widget; the current page is aria-current="page"'
            );
        }
    }

    public function testTheCurrentPageMarkerIsOnlyWrittenByTheHelper(): void
    {
        foreach ($this->portalSources() as $relative) {
            if ($relative === 'lib/layout_presenters.php' || $relative === 'lib/layout.php') {
                continue;
            }
            self::assertStringNotContainsString(
                'aria-current="page"',
                $this->markup($relative),
                $relative . ' hand-writes aria-current="page"; render the navigation with portal_page_nav()'
            );
        }
    }

    /**
     * R5/G22: page navigation has one place, above the first panel, as a direct
     * child of the page stack. It used to sit above the panels on three pages,
     * at the head of the first panel on two and in the third panel under two
     * forms on one, where it switched content above itself. Derived over every
     * portal page and every navigation renderer, so a new page is covered.
     */
    public function testPageNavigationStandsOutsideEveryPanel(): void
    {
        $calls = 0;
        foreach (glob($this->repoRoot() . '/portal/*.php') ?: [] as $path) {
            $relative = 'portal/' . basename($path);
            $markup = $this->markup($relative);
            preg_match_all('/\b(portal_page_nav|mission_list_nav|mission_detail_nav|vm_overview_render_filter_nav)\(/', $markup, $matches, PREG_OFFSET_CAPTURE);
            foreach ($matches[0] as [$call, $offset]) {
                $before = substr($markup, 0, (int) $offset);
                $open = preg_match_all('/<section\b/', $before) - preg_match_all('~</section>~', $before);
                self::assertSame(0, $open, $relative . ': ' . $call . ' renders inside a panel; the navigation stands above the first one');
                $calls++;
            }
        }
        self::assertGreaterThanOrEqual(5, $calls, 'the navigation scan matched fewer pages than exist');
    }

    public function testTheHelperNeverEmitsTabWidgetSemantics(): void
    {
        $source = $this->source('lib/layout_presenters.php');
        $start = strpos($source, 'function portal_page_nav(');
        self::assertNotFalse($start, 'portal_page_nav() must exist in lib/layout_presenters.php');
        $body = substr($source, $start);

        self::assertStringNotContainsString('role="tab"', $body, 'portal_page_nav() must not emit role="tab"');
        self::assertStringNotContainsString('aria-selected', $body, 'portal_page_nav() must not emit aria-selected');
        self::assertStringContainsString('aria-current="page"', $body, 'portal_page_nav() must mark the current entry');
    }

    public function testOnlyTheVmListOptsIntoThePinnedActionColumn(): void
    {
        foreach ($this->portalSources() as $relative) {
            if ($relative === self::STICKY_ACTIONS_PAGE) {
                continue;
            }
            $source = $this->markup($relative);
            self::assertStringNotContainsString(
                'table-sticky-actions',
                $source,
                $relative . ' opts into the pinned action column; only ' . self::STICKY_ACTIONS_PAGE . ' is wide enough to need it'
            );
            self::assertStringNotContainsString(
                'table-action-cell',
                $source,
                $relative . ' marks a pinned action cell without opting the table in; the cell class alone does nothing'
            );
        }
    }

    public function testTheVmListMarksBothItsHeaderAndItsBodyCell(): void
    {
        $source = $this->source(self::STICKY_ACTIONS_PAGE);
        self::assertStringContainsString('class="table-sticky-actions"', $source, 'the VM list must opt its table in');
        self::assertStringContainsString(
            'th class="table-action-cell"',
            $source,
            'the VM list must pin the action header cell, or the header scrolls away from its column'
        );
        self::assertStringContainsString(
            'td class="actions table-action-cell"',
            $source,
            'the VM list must pin the action body cell'
        );
    }

    public function testUsersPageStaysOutOfThePinnedColumn(): void
    {
        $source = $this->source('portal/users.php');
        self::assertStringNotContainsString('table-sticky-actions', $source, 'users.php is exempt by decision, not by accident');
    }

    public function testTheStylesheetDefinesBothClassesAndStacksThemAboveTheStickyHeader(): void
    {
        $styles = $this->styles();
        $base = $this->source('portal/assets/css/base.css');

        self::assertStringContainsString('.table-sticky-actions .table-action-cell', $styles);
        self::assertStringContainsString('position: sticky', $styles);

        // The body cell slides over the data cells, the header cell over both.
        // Read out of the source rather than restated, so a later edit to any of
        // the three numbers has to keep the order.
        $bodyZ = $this->zIndexOf($styles, '.table-sticky-actions td.table-action-cell');
        $headZ = $this->zIndexOf($styles, '.table-sticky-actions th.table-action-cell');
        $headerZ = $this->zIndexOf($base, 'th');

        self::assertGreaterThan($headerZ, $bodyZ, 'the pinned body cell must clear the sticky table header');
        self::assertGreaterThan($bodyZ, $headZ, 'the pinned header cell must clear the pinned body cells');
    }

    public function testThePinnedColumnHasAnOpaqueBackgroundAndAHoverState(): void
    {
        $styles = $this->styles();

        self::assertMatchesRegularExpression(
            '/\.table-sticky-actions \.table-action-cell \{[^}]*background: var\(--surface\)/',
            $styles,
            'the pinned cell must paint its own opaque background; it overlaps the cells beside it'
        );
        self::assertStringContainsString(
            'tbody tr:hover > td.table-action-cell',
            $styles,
            'the pinned cell must repeat the row hover tint, or the hovered row breaks at the pinned column'
        );
    }

    public function testThePinnedColumnIsReleasedOnNarrowViewports(): void
    {
        $styles = $this->styles();
        self::assertMatchesRegularExpression(
            '/@media \(max-width: 720px\) \{[^@]*\.table-sticky-actions \.table-action-cell \{[^}]*position: static/s',
            $styles,
            'the pinned column must be released below the wrap breakpoint'
        );
    }

    /**
     * The z-index a selector declares. Anchored at the start of a line so a
     * short selector like `th` cannot match the tail of a longer one.
     */
    private function zIndexOf(string $css, string $selector): int
    {
        $pattern = '/^' . preg_quote($selector, '/') . ' \{(.*?)\}/ms';
        self::assertSame(1, preg_match($pattern, $css, $block), 'selector ' . $selector . ' must exist in the stylesheet');
        self::assertSame(1, preg_match('/z-index:\s*(\d+)/', $block[1], $m), $selector . ' must declare a z-index');

        return (int) $m[1];
    }
}
