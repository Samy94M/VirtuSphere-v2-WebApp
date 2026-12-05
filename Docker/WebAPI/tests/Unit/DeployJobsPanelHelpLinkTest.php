<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/help_page.php';
require_once dirname(__DIR__, 2) . '/lib/portal_controls.php';

/**
 * AW2: the head of the job list on the deploy page links the help on the
 * states of a job, like the head of the job log. It sits above the table, so
 * an empty list has it too: that is exactly the page a first-time operator
 * sees.
 */
final class DeployJobsPanelHelpLinkTest extends TestCase
{
    protected function tearDown(): void
    {
        Lang::load(Lang::DEFAULT_LOCALE);
    }

    public function testTheEmptyListLinksTheJobStatesHelpInItsHead(): void
    {
        foreach (['de', 'en'] as $locale) {
            Lang::load($locale);
            $html = self::panel();
            $link = '<a href="' . h(help_url('deploy', 'help-deploy-job-states')) . '">' . h(__t('help.link_deploy_job_states')) . '</a>';

            self::assertSame(1, substr_count($html, 'data-deploy-help="jobs-head"'), $locale);
            self::assertMatchesRegularExpression(
                '~<p class="muted" data-deploy-help="jobs-head">' . preg_quote($link, '~') . '</p>~',
                $html,
                $locale
            );
            // In the head: after the heading, before the table and its empty row.
            $head = (int) strpos($html, 'data-deploy-help="jobs-head"');
            self::assertGreaterThan((int) strpos($html, h(__t('deploy.jobs_heading'))), $head, $locale);
            self::assertLessThan((int) strpos($html, '<table'), $head, $locale);
            self::assertStringContainsString(h(__t('deploy.empty')), $html, $locale);
        }
    }

    private static function panel(): string
    {
        $missions = [];
        $selectedMissionId = 0;
        $jobs = [];
        $groupPositions = [];
        $retryEvaluations = [];
        ob_start();
        require dirname(__DIR__, 2) . '/lib/deploy_jobs_panel.php';

        return (string) ob_get_clean();
    }
}
