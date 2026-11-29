<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/form_error_summary.php';
require_once dirname(__DIR__, 2) . '/lib/mission_details_page.php';
require_once dirname(__DIR__, 2) . '/lib/repo/missions.php';
require_once dirname(__DIR__, 2) . '/lib/users_directory_admin.php';

/** NB-B: a refused save names every field error at once, each linked to its control. */
final class FormErrorSummaryTest extends TestCase
{
    protected function tearDown(): void
    {
        unset($_SESSION['_form_state']);
    }

    public function testEveryErrorIsListedAndLinkedToItsControl(): void
    {
        $html = form_error_summary_html('A < B', ['name' => 'A < B', 'email' => 'E', 'user_id' => 'gone'], [
            'name' => form_element_id('create', 'name'),
            'email' => form_element_id('create', 'email'),
        ]);

        self::assertStringContainsString('role="alert"', $html);
        self::assertStringContainsString(h(__t('common.form_errors_many', ['count' => 3])), $html);
        self::assertStringContainsString('<li><a href="#form-create-name">A &lt; B</a></li>', $html);
        self::assertStringContainsString('<li><a href="#form-create-email">E</a></li>', $html);
        self::assertStringContainsString('<li>gone</li>', $html, 'a field without a control has no link');
        self::assertSame(1, substr_count($html, 'A &lt; B'), 'a message that is a field error is not repeated');
    }

    public function testAMessageThatIsNoFieldErrorStandsAsItsOwnLine(): void
    {
        self::assertStringContainsString('<p>refused</p><ul>', form_error_summary_html('refused', ['name' => 'N'], []));
        self::assertSame('<div class="alert alert-error" role="alert">refused</div>', form_error_summary_html('refused', [], []));
        self::assertSame('', form_error_summary_html('', [], []));
    }

    public function testARefusalKeepsValuesErrorsAndSummaryButNoSecret(): void
    {
        form_remember_refusal('create', ['name' => '', 'email' => 'x', 'password' => 'secret'], new ValidationException(['name' => 'N', 'email' => 'E']));
        $state = $_SESSION['_form_state']['create'];

        self::assertSame(['name' => '', 'email' => 'x'], $state['old']);
        self::assertSame(['name' => 'N', 'email' => 'E'], $state['errors']);
        self::assertSame('', $state['summary'], 'the generic sentence says nothing beside the list');

        form_remember_refusal('create', [], new ValidationException([], 'conflict'));
        self::assertSame('conflict', $_SESSION['_form_state']['create']['summary']);
    }

    /** @param array<string, mixed> $payload */
    private function refused(array $payload, array $known, bool $requireLocation): array
    {
        $db = $this->createMock(mysqli::class);
        $db->expects(self::never())->method('prepare');
        $db->expects(self::never())->method('query');
        try {
            repo_refuse_mission_values($db, $payload, $known, 7, false, $requireLocation);
        } catch (ValidationException $exception) {
            return $exception->errors();
        }

        return [];
    }

    public function testTheTemplatePrefixIsReportedTogetherWithEveryOtherFieldError(): void
    {
        $errors = $this->refused(
            ['mission_name' => '_a b', 'hypervisor_datastorage' => '', 'domain' => 'nodot', 'autostart_start_delay' => '1e'],
            mission_details_prefix_errors('_a b', false),
            true
        );

        self::assertSame(['mission_name', 'hypervisor_datastorage', 'domain', 'autostart_start_delay'], array_keys($errors));
        self::assertStringContainsString(__t('mission_details.err_mission_prefix', ['prefix' => VIRTUSPHERE_TEMPLATE_PREFIX]), $errors['mission_name']);
        self::assertStringContainsString(__t('validate.name_no_spaces', ['field' => __t('validate.field_template_name')]), $errors['mission_name'], 'both problems of the one name');
    }

    public function testWithoutAKnownErrorTheOrdinaryValidationDecides(): void
    {
        self::assertSame([], $this->refused(['mission_name' => ''], [], true));
        self::assertSame([], mission_details_prefix_errors('', true), 'an empty name is "required", not a prefix error');
        self::assertSame([], mission_details_prefix_errors('_t', true));
        self::assertArrayHasKey('mission_name', mission_details_prefix_errors('t', true));
    }

    public function testEveryPrefixMessageNamesTheSign(): void
    {
        foreach (['missions.err_prefix_reserved', 'mission_details.err_template_prefix_keep', 'mission_details.err_mission_prefix', 'validate.target_mission_no_prefix', 'validate.mission_import_no_template'] as $key) {
            foreach (Lang::LOCALES as $locale) {
                $text = (require dirname(__DIR__, 2) . '/lang/' . $locale . '/' . explode('.', $key)[0] . '.php')[explode('.', $key)[1]];
                self::assertStringContainsString(':prefix', $text, $locale . ' ' . $key);
            }
        }
        $root = dirname(__DIR__, 2);
        foreach (['portal/missions.php' => 'err_prefix_reserved', 'lib/repo/missions.php' => 'target_mission_no_prefix', 'lib/mission_transfer_import.php' => 'mission_import_no_template'] as $file => $key) {
            self::assertMatchesRegularExpression('/' . $key . "'.*\\['prefix' => VIRTUSPHERE_TEMPLATE_PREFIX\\]/", (string) file_get_contents($root . '/' . $file));
        }
    }

    public function testTheSavedDirectoryMessageCountsTheUntestedControllers(): void
    {
        self::assertSame(__t('directory.flash_config_saved'), users_directory_saved_message(0));
        self::assertSame(__t('directory.flash_config_saved_one'), users_directory_saved_message(1));
        self::assertStringContainsString('2', users_directory_saved_message(2));
        self::assertStringNotContainsString(':count', users_directory_saved_message(2));
    }
}
