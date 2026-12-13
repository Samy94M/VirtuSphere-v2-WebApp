<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/help_render.php';
require_once dirname(__DIR__, 2) . '/lib/help_links.php';

/**
 * HT1/HT2: the links of the help panels. A link appears only for a reader who
 * may open its target, its quoted text is the heading it leads to, and the one
 * default the catalog help quotes from the MECM installer matches it.
 *
 * Nothing here is a hand-kept list of panels or pages (HT2): the panels come
 * from VIRTUSPHERE_HELP_PANELS, the right of a linked portal page from the page
 * itself.
 */
final class HelpLinkPermissionTest extends TestCase
{
    /**
     * Panels that cannot be rendered without a database, with the reason. Their
     * links are not checked here; a link INTO one is judged from its source.
     */
    private const NOT_RENDERABLE = [
        'users' => 'it reads the configured password minimum from the database; it links nowhere',
    ];

    protected function tearDown(): void
    {
        Lang::load(Lang::DEFAULT_LOCALE);
    }

    /** @return list<string> */
    private static function renderablePanels(): array
    {
        return array_values(array_diff(array_keys(VIRTUSPHERE_HELP_PANELS), array_keys(self::NOT_RENDERABLE)));
    }

    private static function partialSource(string $panel): string
    {
        return (string) file_get_contents(dirname(__DIR__, 2) . '/lib/help/' . VIRTUSPHERE_HELP_PANELS[$panel]['partial']);
    }

    private function render(string $panel, string $role, string $locale): string
    {
        foreach (['deploy_display', 'vm_network_contract', 'ansible_command_modes', 'connection_errors', 'system_status', 'password_policy', 'mission_transfer'] as $module) {
            require_once dirname(__DIR__, 2) . '/lib/' . $module . '.php';
        }
        Lang::load($locale);
        $render = static function (string $partial, string $role): string {
            $user = ['role' => $role];
            $canUsers = can('users.manage', $user);
            ob_start();
            try {
                require dirname(__DIR__, 2) . '/lib/help/' . $partial;
            } finally {
                $html = (string) ob_get_clean();
            }

            return $html;
        };

        return $render(VIRTUSPHERE_HELP_PANELS[$panel]['partial'], $role);
    }

    /**
     * The right a portal page demands, read from the gate at its top; null for a
     * page without one, which every signed-in user may open.
     */
    private static function pageRight(string $page): ?string
    {
        $path = dirname(__DIR__, 2) . '/portal/' . $page;
        self::assertFileExists($path, 'a help panel links a portal page that does not exist: ' . $page);
        $gate = '~^if \(!can\(\'([a-z_.]+)\', \$user\)\) \{\r?\n[ \t]+portal_forbid\(~m';

        return preg_match($gate, (string) file_get_contents($path), $match) === 1 ? $match[1] : null;
    }

    /** The panel that carries a help anchor: registered, or rendered for an administrator. */
    private function panelOfAnchor(string $id): string
    {
        if (isset(VIRTUSPHERE_HELP_SECTIONS[$id])) {
            return VIRTUSPHERE_HELP_SECTIONS[$id];
        }
        foreach (self::renderablePanels() as $panel) {
            if (str_contains($this->render($panel, VIRTUSPHERE_ROLE_ADMIN, 'de'), ' id="' . $id . '"')) {
                return $panel;
            }
        }
        self::fail('no panel renders the help anchor ' . $id);
    }

    /**
     * Whether an unrenderable panel shows a section to user administrators only:
     * the section stands inside the partial's "if ($canUsers)" block. A panel
     * without that block fails here, because no rule would judge its sections.
     */
    private static function sectionIsForUserAdministrators(string $panel, string $id): bool
    {
        $source = self::partialSource($panel);
        $at = strpos($source, ' id="' . $id . '"');
        self::assertNotFalse($at, 'the ' . $panel . ' panel writes no section ' . $id);
        $from = strpos($source, '<?php if ($canUsers): ?>');
        self::assertNotFalse($from, 'no rule for the sections of ' . $panel);
        $to = strpos($source, '<?php endif; ?>', $from);
        self::assertNotFalse($to);

        return $at > $from && $at < $to;
    }

    private function assertMayFollow(string $href, string $role, string $locale, string $where): void
    {
        $user = ['role' => $role];
        $message = $where . ': ' . $role . ' gets a link to ' . $href;

        if (preg_match('~\Ahelp\.php#panel-([a-z-]+)\z~', $href, $match) === 1) {
            self::assertTrue(help_panel_visible($match[1], $user), $message);

            return;
        }
        if (preg_match('~\Ahelp\.php#(help-[a-z0-9-]+)\z~', $href, $match) === 1) {
            $panel = $this->panelOfAnchor($match[1]);
            self::assertTrue(help_panel_visible($panel, $user), $message);
            if (isset(self::NOT_RENDERABLE[$panel])) {
                self::assertTrue(!self::sectionIsForUserAdministrators($panel, $match[1]) || can('users.manage', $user), $message);
            } else {
                self::assertStringContainsString(' id="' . $match[1] . '"', $this->render($panel, $role, $locale), $message . ', which is not rendered for them');
            }

            return;
        }
        self::assertSame(1, preg_match('~\A([a-z_]+\.php)(?:[?#].*)?\z~', $href, $match), $where . ': unknown kind of link ' . $href);
        $right = self::pageRight($match[1]);
        self::assertTrue($right === null || can($right, $user), $message);
    }

    /** @return array<string, array{0: string, 1: string}> */
    public static function readerProvider(): array
    {
        $cases = [];
        foreach ([VIRTUSPHERE_ROLE_ADMIN, VIRTUSPHERE_ROLE_USER] as $role) {
            foreach (['de', 'en'] as $locale) {
                $cases[$role . ' ' . $locale] = [$role, $locale];
            }
        }

        return $cases;
    }

    #[\PHPUnit\Framework\Attributes\DataProvider('readerProvider')]
    public function testNoLinkLeadsWhereTheReaderMayNotGo(string $role, string $locale): void
    {
        $user = ['role' => $role];
        $checked = 0;
        foreach (self::renderablePanels() as $panel) {
            if (!help_panel_visible($panel, $user)) {
                continue;
            }
            $html = $this->render($panel, $role, $locale);
            preg_match_all('~href="([^"]+)"~', $html, $found);
            foreach ($found[1] as $href) {
                $this->assertMayFollow(html_entity_decode($href, ENT_QUOTES), $role, $locale, $panel);
                $checked++;
            }
        }
        self::assertGreaterThan(20, $checked, 'too few links found');
    }

    public function testThePageRightIsReadFromThePage(): void
    {
        self::assertSame('system.config', self::pageRight('settings.php'));
        self::assertNull(self::pageRight('system_status.php'));
    }

    /** A link behind a right is there with it and gone without it. */
    public function testTheLinksFollowTheRight(): void
    {
        $gated = [
            'deploy' => ['href="settings.php'],
            'credentials' => ['href="settings.php'],
            'system-status' => ['href="settings.php', 'href="help.php#help-directory-troubleshooting"', 'href="help.php#help-credentials-tests"'],
            'stack' => ['href="settings.php', 'href="logs.php"', 'href="help.php#help-settings--backup"'],
        ];
        foreach ($gated as $panel => $links) {
            $admin = $this->render($panel, VIRTUSPHERE_ROLE_ADMIN, 'de');
            $user = $this->render($panel, VIRTUSPHERE_ROLE_USER, 'de');
            foreach ($links as $link) {
                self::assertStringContainsString($link, $admin, $panel . ' ' . $link);
                self::assertStringNotContainsString($link, $user, $panel . ' ' . $link);
            }
        }
    }

    public function testTheOverviewLinksTheDeployHelpOnlyForSomeoneWhoSeesIt(): void
    {
        $link = 'href="help.php#help-deploy-mode-list"';
        self::assertStringContainsString($link, $this->render('overview', VIRTUSPHERE_ROLE_USER, 'de'));
        self::assertStringNotContainsString($link, $this->render('overview', 'none', 'de'));
    }

    /** A section name quoted as a link is the heading the link leads to. */
    #[\PHPUnit\Framework\Attributes\DataProvider('readerProvider')]
    public function testAQuotedLinkCarriesTheHeadingOfItsTarget(string $role, string $locale): void
    {
        $user = ['role' => $role];
        $all = '';
        foreach (self::renderablePanels() as $panel) {
            $all .= $this->render($panel, VIRTUSPHERE_ROLE_ADMIN, $locale);
        }
        $checked = 0;
        foreach (self::renderablePanels() as $panel) {
            if (!help_panel_visible($panel, $user)) {
                continue;
            }
            $html = $this->render($panel, $role, $locale);
            preg_match_all('~(?:„|&quot;)<a href="help\.php#(help-[a-z0-9-]+)">([^<]+)</a>(?:“|&quot;)~u', $html, $links, PREG_SET_ORDER);
            foreach ($links as [, $id, $label]) {
                // A quoted tab name may lead to a section of that tab.
                $targetPanel = VIRTUSPHERE_HELP_SECTIONS[$id] ?? null;
                if ($targetPanel !== null && $label === h(__t(VIRTUSPHERE_HELP_PANELS[$targetPanel]['label']))) {
                    $checked++;
                    continue;
                }
                if ($targetPanel !== null && isset(self::NOT_RENDERABLE[$targetPanel])) {
                    self::assertSame(1, preg_match('~ id="' . $id . '".*?__t\(\'([a-z0-9_.]+)\'~s', self::partialSource($targetPanel), $key), $id);
                    self::assertSame($label, h(__t($key[1])), $panel . ': ' . $id);
                    $checked++;
                    continue;
                }
                $at = strpos($all, ' id="' . $id . '"');
                self::assertNotFalse($at, $panel . ': ' . $id . ' is not rendered');
                $from = (int) strrpos(substr($all, 0, $at), '<');
                self::assertSame(1, preg_match('~<h[2-4]\b[^>]*>(.*?)</h[2-4]>~s', substr($all, $from), $heading), $id);
                self::assertSame($label, trim(strip_tags($heading[1])), $panel . ': ' . $id);
                $checked++;
            }
        }
        self::assertGreaterThan($role === VIRTUSPHERE_ROLE_ADMIN ? 10 : 8, $checked, 'too few quoted links found');
    }

    public function testALabelThatIsNotQuotedIsRefused(): void
    {
        Lang::load('de');
        $this->expectException(LogicException::class);
        help_linked_text('help_missions.effective_p1', ['help_missions.location_heading' => help_url('missions', 'help-location')]);
    }

    public function testWithoutAnAddressTheNameStaysText(): void
    {
        Lang::load('de');
        $plain = help_linked_text('help_missions.effective_p2', ['help_missions.location_heading' => null]);

        self::assertSame(h(__t('help_missions.effective_p2')), $plain);
    }

    public function testThePackageSyncDefaultIsTheOneOfTheInstaller(): void
    {
        $installer = (string) file_get_contents(dirname(__DIR__, 4) . '/Powershell-MECM/install-VirtuSphere-MECM.ps1');
        self::assertSame(1, preg_match('~\[int\]\$PackagesSyncIntervalSeconds = (\d+)~', $installer, $default));
        $partial = (string) file_get_contents(dirname(__DIR__, 2) . '/lib/help/packages.php');
        self::assertSame(1, preg_match('~\$packagesSyncDefaultSeconds = (\d+);~', $partial, $quoted));
        self::assertSame($default[1], $quoted[1]);
    }
}
