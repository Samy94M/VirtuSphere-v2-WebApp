<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/help_render.php';
require_once dirname(__DIR__, 2) . '/lib/help_links.php';

/**
 * HT1: the links the help panels add in running text. A link appears only for a
 * reader who may open its target, its text is the heading it leads to, and the
 * one default the catalog help quotes from the MECM installer matches it.
 *
 * The users panel reads the database and links nowhere, so it is not rendered.
 */
final class HelpLinkPermissionTest extends TestCase
{
    /** The panels of HT1; the others are rendered only as link targets. */
    private const OWN_PANELS = ['overview', 'missions', 'packages', 'deploy', 'credentials'];

    /** Portal pages with their gate (the require_permission() of the page). */
    private const PAGE_PERMISSIONS = [
        'settings.php' => 'system.config',
        'credentials.php' => 'credentials.manage',
        'logs.php' => 'users.manage',
    ];

    protected function tearDown(): void
    {
        Lang::load(Lang::DEFAULT_LOCALE);
    }

    private function render(string $panel, string $role, string $locale): string
    {
        foreach (['deploy_display', 'vm_network_contract', 'ansible_command_modes', 'connection_errors', 'system_status', 'password_policy', 'mission_transfer'] as $module) {
            require_once dirname(__DIR__, 2) . '/lib/' . $module . '.php';
        }
        Lang::load($locale);
        $render = static function (string $partial, string $role): string {
            $user = ['role' => $role];
            $canUsers = false;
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
        foreach (self::OWN_PANELS as $panel) {
            $html = $this->render($panel, $role, $locale);
            preg_match_all('~href="([^"]+)"~', $html, $found);
            foreach ($found[1] as $href) {
                $page = (string) strtok($href, '?#');
                if (isset(self::PAGE_PERMISSIONS[$page])) {
                    self::assertTrue(can(self::PAGE_PERMISSIONS[$page], $user), $panel . ': ' . $role . ' gets a link to ' . $href);
                }
                if (preg_match('~\Ahelp\.php#(help-[a-z0-9-]+)\z~', $href, $match) === 1 && isset(VIRTUSPHERE_HELP_SECTIONS[$match[1]])) {
                    self::assertTrue(help_panel_visible(VIRTUSPHERE_HELP_SECTIONS[$match[1]], $user), $panel . ': ' . $role . ' gets a link to the hidden ' . $href);
                }
            }
        }
    }

    public function testTheSettingsLinksFollowTheRight(): void
    {
        foreach (['deploy', 'credentials'] as $panel) {
            self::assertStringContainsString('href="settings.php', $this->render($panel, VIRTUSPHERE_ROLE_ADMIN, 'de'), $panel);
            self::assertStringNotContainsString('href="settings.php', $this->render($panel, VIRTUSPHERE_ROLE_USER, 'de'), $panel);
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
        $all = '';
        foreach (array_keys(VIRTUSPHERE_HELP_PANELS) as $panel) {
            if ($panel !== 'users') {
                $all .= $this->render($panel, VIRTUSPHERE_ROLE_ADMIN, $locale);
            }
        }
        $checked = 0;
        foreach (self::OWN_PANELS as $panel) {
            $html = $this->render($panel, $role, $locale);
            preg_match_all('~(?:„|&quot;)<a href="help\.php#(help-[a-z0-9-]+)">([^<]+)</a>(?:“|&quot;)~u', $html, $links, PREG_SET_ORDER);
            foreach ($links as [, $id, $label]) {
                $at = strpos($all, ' id="' . $id . '"');
                self::assertNotFalse($at, $panel . ': ' . $id . ' is not rendered');
                // A quoted tab name may lead to a section of that tab.
                $targetPanel = VIRTUSPHERE_HELP_SECTIONS[$id] ?? null;
                if ($targetPanel !== null && $label === h(__t(VIRTUSPHERE_HELP_PANELS[$targetPanel]['label']))) {
                    $checked++;
                    continue;
                }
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
