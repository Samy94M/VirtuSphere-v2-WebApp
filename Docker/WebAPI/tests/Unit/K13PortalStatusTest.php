<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/settings_page.php';
require_once dirname(__DIR__, 2) . '/lib/help_page.php';
require_once dirname(__DIR__, 2) . '/lib/forms.php';

final class K13PortalStatusTest extends TestCase
{
    /** The HTTPS panel with a certificate that ends so many seconds from now; null is an unreadable end date. */
    private static function httpsPanel(?int $secondsLeft): string
    {
        $httpsEnabled = $httpsListenerLive = $httpsRedirectEnabled = $httpsHstsEnabled = false;
        $httpsPort = '8443';
        $httpsMeta = ['subject' => 'qa', 'sans' => '', 'issuer' => 'qa', 'valid_from' => 1,
            'valid_to' => $secondsLeft === null ? 0 : 1_800_000_000 + $secondsLeft,
            // The rounding of https_cert_metadata().
            'days_remaining' => $secondsLeft === null ? 0 : (int) floor($secondsLeft / 86400),
            'fingerprint' => 'SHA256', 'thumbprint' => 'TESTSHA1'];
        ob_start();
        require dirname(__DIR__, 2) . '/lib/settings/https_panel.php';

        return (string) ob_get_clean();
    }

    public function testTheCertificateCardSaysExpiredOnlyAfterTheEndDate(): void
    {
        Lang::load('en');
        $day = 86400;
        $expired = h(__t('settings.https_meta_expired'));
        $cases = [
            'fine' => [(VIRTUSPHERE_HTTPS_CERT_EXPIRY_WARN_DAYS + 1) * $day, null],
            'soon' => [VIRTUSPHERE_HTTPS_CERT_EXPIRY_WARN_DAYS * $day, __t('settings.https_meta_expires_soon', ['days' => VIRTUSPHERE_HTTPS_CERT_EXPIRY_WARN_DAYS])],
            'one day' => [$day + 1, __t('settings.https_meta_expires_soon_one')],
            'last hour' => [3600, __t('settings.https_meta_expires_soon_zero')],
            'one second ago' => [-1, __t('settings.https_meta_expired')],
            'long ago' => [-100 * $day, __t('settings.https_meta_expired')],
            'unreadable end date' => [null, null],
        ];
        foreach ($cases as $name => [$secondsLeft, $sentence]) {
            $html = self::httpsPanel($secondsLeft);
            $badge = $sentence === __t('settings.https_meta_expired') ? 'badge-danger' : 'badge-warning';
            if ($sentence === null) {
                self::assertStringNotContainsString('badge-warning', $html, $name);
                self::assertStringNotContainsString($expired, $html, $name);
                continue;
            }
            self::assertStringContainsString($badge . '">' . h($sentence), $html, $name);
            self::assertSame($badge === 'badge-danger', str_contains($html, $expired), $name);
        }
    }

    public function testCertificateCardWarnsAboutPinnedConsumersBeforeOverwrite(): void
    {
        Lang::load('en');
        $html = self::httpsPanel(100 * 86400);
        self::assertStringContainsString('pinned MECM servers and client bundles', $html);
        self::assertStringContainsString('-CertThumbprint TESTSHA1', $html);
        // AW2 (AU10): the command is locked until the cutover, and the card says so right under it.
        self::assertMatchesRegularExpression(
            '~-CertThumbprint TESTSHA1 \.\.\.</code>\s*<p class="hint">' . preg_quote(h(__t('settings.https_pin_command_locked')), '~') . '</p>~',
            $html
        );
        self::assertStringContainsString('locked until the core/reporter cutover (MC01)', $html);
        self::assertMatchesRegularExpression('/data-confirm="[^"]*thumbprint changes/', $html);
    }

    public function testDeploymentProvidesTheFullTestEvidenceAtTheCredentialChoice(): void
    {
        $source = (string) file_get_contents(dirname(__DIR__, 2) . '/lib/deploy_queue_panel.php');
        self::assertStringContainsString('ansibleTestSnapshot', $source);
        self::assertStringContainsString('last_checked_at', $source);
        self::assertStringContainsString('ansible_test_now', $source);
    }

    public function testHttpRequestGetsAPlaintextWarning(): void
    {
        $source = (string) file_get_contents(dirname(__DIR__, 2) . '/portal/system_status.php');
        self::assertStringContainsString("!virtusphere_is_request_secure()", $source);
        self::assertStringContainsString("__t('system_status.http_plaintext')", $source);
    }
}
