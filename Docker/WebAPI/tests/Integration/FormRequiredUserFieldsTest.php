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
require_once dirname(__DIR__, 2) . '/lib/auth.php';
require_once dirname(__DIR__, 2) . '/lib/users_directory_admin.php';
require_once dirname(__DIR__, 2) . '/lib/users_directory_panels.php';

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

    public function testTheAccountFormMarksExactlyWhatTheServerRefusesEmpty(): void
    {
        // portal/account.php ends the request; each of its three refusals is
        // checked at the rule it calls.
        $user = repo_fetch_one($this->db, "SELECT id, password FROM deploy_users WHERE auth_source = 'local' ORDER BY id LIMIT 1");
        self::assertNotNull($user, 'the suite needs a local portal user');
        self::assertFalse(change_own_password($this->db, (int) $user['id'], '', 'Never-Stored-123456!'), 'an empty current password');
        self::assertSame($user['password'], repo_fetch_one($this->db, 'SELECT password FROM deploy_users WHERE id = ?', 'i', [(int) $user['id']])['password'] ?? null);
        self::assertNotNull(password_policy_error('', password_policy_min_length($this->db), 'account.err_new_password_min'), 'an empty new password');
        $page = (string) file_get_contents(dirname(__DIR__, 2) . '/portal/account.php');
        self::assertStringContainsString('} elseif ($newPassword !== $confirmPassword) {', $page, 'an empty confirmation differs from an accepted password');

        self::assertSame(['current_password', 'new_password', 'confirm_password'], VIRTUSPHERE_FORM_REQUIRED_FIELDS['account_password']);
    }

    /** @return list<string> */
    private function refusedByDirectory(string $action): array
    {
        try {
            users_directory_handle_action($this->db, ['id' => 0], $action);
        } catch (ValidationException $exception) {
            $fields = array_keys($exception->errors());
            sort($fields);

            return $fields;
        }

        return [];
    }

    /** The AD tab as an administrator sees it. */
    private function directoryTab(): string
    {
        // The tab carries POST forms, whose CSRF field needs a session.
        if (session_status() !== PHP_SESSION_ACTIVE) {
            $_SESSION = [];
            session_start();
        }
        ob_start();
        try {
            users_render_directory($this->db, ['id' => 0, 'role' => VIRTUSPHERE_ROLE_ADMIN], []);
        } finally {
            $html = (string) ob_get_clean();
        }

        return $html;
    }

    public function testTheSavedDirectoryFormsMarkExactlyWhatTheServerRefusesEmpty(): void
    {
        self::assertNull(repo_directory_config($this->db), 'the suite leaves no AD configuration behind');
        // NF1: "leave empty to keep" has nothing to keep before the first save.
        $before = $this->directoryTab();
        foreach (['directory.password_keep', 'directory.ca_keep'] as $key) {
            self::assertStringNotContainsString(h(__t($key)), $before, $key);
        }
        self::assertStringContainsString(h(__t('directory.ca_no_private_key')), $before);
        preg_match_all('/aria-describedby="([^"]+)"/', $before, $described);
        foreach (explode(' ', implode(' ', $described[1])) as $id) {
            self::assertStringContainsString('id="' . $id . '"', $before, 'a description that is not rendered: ' . $id);
        }

        $this->db->begin_transaction();
        try {
            $secret = crypto_encrypt_secret('placeholder');
            $pem = self::certificate();
            $stmt = $this->db->prepare("INSERT INTO deploy_ad_config (id, enabled, revision, bind_upn, bind_secret_ciphertext, ca_certificate_pem) VALUES (1, 1, 1, 'svc@example.test', ?, ?)");
            $stmt->bind_param('ss', $secret, $pem);
            $stmt->execute();

            $saved = $this->directoryTab();
            foreach (['directory.password_keep', 'directory.ca_keep', 'directory.ca_no_private_key'] as $key) {
                self::assertStringContainsString(h(__t($key)), $saved, $key);
            }

            $_POST = array_fill_keys(['bind_upn', 'bind_password', 'ca_certificate_pem', 'user_search_base_dn', 'controller_id'], '') + ['expected_revision' => '1'];
            $expected = VIRTUSPHERE_FORM_REQUIRED_FIELDS['directory_config_update'];
            sort($expected);
            self::assertSame($expected, $this->refusedByDirectory('directory_save_config'), 'both errors in one answer');

            $_POST = ['host' => '', 'port' => ''];
            $expected = VIRTUSPHERE_FORM_REQUIRED_FIELDS['directory_controller'];
            sort($expected);
            self::assertSame($expected, $this->refusedByDirectory('directory_add_controller'));
            self::assertSame(1, (int) (repo_directory_config($this->db)['revision'] ?? 0), 'nothing was written');
        } finally {
            $this->db->rollback();
            // Should a refusal ever be missed, a nested transaction would have committed the row.
            $this->db->query("DELETE FROM deploy_ad_config WHERE id = 1 AND bind_upn IN ('', 'svc@example.test')");
        }
    }

    private static function certificate(): string
    {
        $key = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
        self::assertNotFalse($key);
        $request = openssl_csr_new(['commonName' => 'VirtuSphere PHPUnit CA'], $key);
        self::assertNotFalse($request);
        $certificate = openssl_csr_sign($request, null, $key, 1);
        self::assertNotFalse($certificate);
        openssl_x509_export($certificate, $pem);

        return $pem;
    }

    public function testThePasswordResetRefusesAnEmptyPassword(): void
    {
        $user = repo_fetch_one($this->db, "SELECT id FROM deploy_users WHERE auth_source = 'local' ORDER BY id LIMIT 1");
        self::assertNotNull($user, 'the suite needs a local portal user');
        $_POST = ['user_id' => (string) $user['id'], 'password' => ''];

        self::assertSame(VIRTUSPHERE_FORM_REQUIRED_FIELDS['user_reset_password'], $this->refused('reset_password'));
    }
}
