<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/lang.php';
require_once dirname(__DIR__, 2) . '/lib/vm_edit_form.php';

/**
 * DA1 question 3 (29.11.2026): the editor shows the name the client's hostname
 * phase would set, so it removes the illegal characters first and cuts to the
 * NetBIOS length afterwards, as Powershell-MECM/clients/client_hostname.ps1 does.
 */
final class MecmHostnamePreviewTest extends TestCase
{
    protected function setUp(): void
    {
        Lang::load('de');
    }

    #[DataProvider('names')]
    public function testThePreviewCleansBeforeItCuts(string $hostname, string $expected): void
    {
        self::assertSame($expected, mecm_rollout_client_hostname_preview($hostname));
    }

    /** @return array<string,array{0:string,1:string}> */
    public static function names(): array
    {
        return [
            'characters removed before position 15' => ['srv_test.lan-server01', 'srvtestlan-serv'],
            'only too long' => ['ABCDEFGHIJKLMNOPQRST', 'ABCDEFGHIJKLMNO'],
            'only illegal characters in a short name' => ['srv_01', 'srv01'],
            'the client keeps a trailing hyphen' => ['srv-01-', 'srv-01-'],
            'nothing usable' => ['___...', ''],
        ];
    }

    public function testTheClientCleansBeforeItCuts(): void
    {
        $client = (string) file_get_contents(dirname(__DIR__, 4) . '/Powershell-MECM/clients/client_hostname.ps1');
        $clean = strpos($client, "-replace '[^a-zA-Z0-9\\-]'");
        $cut = strpos($client, 'Substring(0, ' . VIRTUSPHERE_MECM_ROLLOUT_HOSTNAME_MAX_LENGTH . ')');
        self::assertIsInt($clean, 'the client cleans the name with another rule now');
        self::assertIsInt($cut, 'the client cuts the name to another length now');
        self::assertLessThan($cut, $clean);
    }

    public function testTheEditorRendersThePreviewAndItsOwnSentenceWhenNothingIsLeft(): void
    {
        self::assertStringContainsString(
            h(__t('vm_edit.hostname_legacy_warning', ['preview' => 'srvtestlan-serv'])),
            $this->renderedIdentityFields('srv_test.lan-server01')
        );
        $unusable = $this->renderedIdentityFields('___...');
        self::assertStringContainsString(h(__t('vm_edit.hostname_legacy_unusable')), $unusable);
        self::assertStringNotContainsString(h(__t('vm_edit.hostname_legacy_warning', ['preview' => ''])), $unusable);
        self::assertStringNotContainsString('field-error', $this->renderedIdentityFields('SRV-01'));
    }

    private function renderedIdentityFields(string $hostname): string
    {
        ob_start();
        vm_edit_identity_fields(['vm_name' => 'VM1', 'vm_hostname' => $hostname], VIRTUSPHERE_VM_EDIT_MODES[0], true, []);

        return (string) ob_get_clean();
    }
}
