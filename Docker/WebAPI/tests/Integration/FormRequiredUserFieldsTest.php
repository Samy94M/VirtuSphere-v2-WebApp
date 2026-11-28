<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/db.php';
require_once dirname(__DIR__, 2) . '/lib/request.php';
require_once dirname(__DIR__, 2) . '/lib/forms.php';
require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/layout_response.php';
require_once dirname(__DIR__, 2) . '/lib/audit_event_definitions.php';
require_once dirname(__DIR__, 2) . '/lib/repo/log.php';
require_once dirname(__DIR__, 2) . '/lib/password_policy.php';
require_once dirname(__DIR__, 2) . '/lib/users_admin.php';

/**
 * R5/G32: the user forms mark exactly the fields the server refuses when they
 * are empty (the other forms: tests/Unit/FormRequiredFieldsTest.php). Nothing is
 * written: every call is refused before its transaction.
 */
final class FormRequiredUserFieldsTest extends TestCase
{
    private mysqli $db;

    protected function setUp(): void
    {
        try {
            $this->db = db(true);
        } catch (Throwable $exception) {
            self::markTestSkipped('Database not reachable: ' . $exception->getMessage());
        }
        $_POST = [];
    }

    protected function tearDown(): void
    {
        $_POST = [];
    }

    /** @return list<string> */
    private function refused(string $action): array
    {
        try {
            users_handle_account_action($this->db, ['id' => 0], $action);
        } catch (ValidationException $exception) {
            $fields = array_keys($exception->errors());
            sort($fields);

            return $fields;
        }

        return [];
    }

    public function testTheCreateFormMarksExactlyWhatTheServerRefusesEmpty(): void
    {
        $_POST = ['name' => '', 'email' => '', 'password' => ''];
        $expected = VIRTUSPHERE_FORM_REQUIRED_FIELDS['user_create'];
        sort($expected);

        self::assertSame($expected, $this->refused('create'));
    }

    public function testThePasswordResetRefusesAnEmptyPassword(): void
    {
        $user = repo_fetch_one($this->db, "SELECT id FROM deploy_users WHERE auth_source = 'local' ORDER BY id LIMIT 1");
        self::assertNotNull($user, 'the suite needs a local portal user');
        $_POST = ['user_id' => (string) $user['id'], 'password' => ''];

        self::assertSame(VIRTUSPHERE_FORM_REQUIRED_FIELDS['user_reset_password'], $this->refused('reset_password'));
    }
}
