<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';

final class PortalPageAssetSelectionTest extends TestCase
{
    public function testEveryPageHasItsExactScriptSet(): void
    {
        $expected = [];
        foreach (VIRTUSPHERE_LAYOUT_PAGES as $page) {
            $expected[$page] = ['assets/core.js'];
        }
        $expected['mission_details.php'][] = 'assets/unsaved_changes.js';
        $expected['credentials.php'][] = 'assets/forms.js';
        $expected['vm_edit.php'] = ['assets/core.js', 'assets/unsaved_changes.js', 'assets/forms.js', 'assets/vm-network.js', 'assets/vm-disk-label.js', 'assets/vm_status_live.js'];
        $expected['vms.php'][] = 'assets/forms.js';
        // VB2: the live VM status, on the four pages that render its line.
        $expected['vms.php'][] = 'assets/vm_status_live.js';
        $expected['vm_overview.php'][] = 'assets/vm_status_live.js';
        $expected['dashboard.php'][] = 'assets/vm_status_live.js';
        $expected['deploy_log.php'][] = 'assets/deploy_log.js';
        // AU8: search, contents and print of the help page.
        $expected['help.php'][] = 'assets/help.js';
        $expected['deploy.php'] = [
            'assets/core.js',
            'assets/deploy_form.js',
            'assets/deploy_warnings.js',
            'assets/deploy_blockers.js',
            'assets/deploy_storage.js',
        ];

        foreach ($expected as $page => $assets) {
            self::assertSame($assets, layout_assets_for_page(layout_script_registry(), $page), $page);
        }
    }

    public function testEveryPageHasItsExactStylesheetSetInCascadeOrder(): void
    {
        $commonBefore = ['assets/css/base.css', 'assets/css/layout.css', 'assets/css/panels.css'];
        $commonAfter = ['assets/css/controls.css', 'assets/css/feedback.css'];
        $tablePages = [
            'credentials.php', 'dashboard.php', 'deploy.php', 'deploy_log.php',
            'help.php', 'logs.php', 'missions.php', 'os.php', 'package_run.php', 'package_reports.php', 'packages.php',
            'settings.php', 'system_status.php', 'users.php', 'vlans.php', 'vm_history.php',
            'vm_edit.php', 'vm_overview.php', 'vms.php',
        ];

        foreach (VIRTUSPHERE_LAYOUT_PAGES as $page) {
            $expected = $commonBefore;
            if (in_array($page, $tablePages, true)) {
                $expected[] = 'assets/css/tables.css';
            }
            array_push($expected, ...$commonAfter);
            // AU8: the help page's own sheet, before status.css (never on the same page).
            if ($page === 'help.php') {
                $expected[] = 'assets/css/help.css';
            }
            if (in_array($page, ['deploy_log.php', 'package_run.php', 'system_status.php'], true)) {
                $expected[] = 'assets/css/status.css';
            }
            $expected[] = 'assets/css/forced-colors.css';

            self::assertSame($expected, layout_assets_for_page(layout_style_registry(), $page), $page);
        }
    }

    public function testAnUnclassifiedPageFailsClosed(): void
    {
        $this->expectException(LogicException::class);
        layout_assets_for_page(layout_script_registry(), 'new-page.php');
    }

    public function testServerPathResolvesOnlyToAClassifiedBasename(): void
    {
        self::assertSame('deploy.php', layout_asset_page('/portal/deploy.php'));
        self::assertSame('login.php', layout_asset_page('C:\\portal\\login.php'));
    }
}
