<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

/**
 * AU12 (HM-01): the gateway texts follow the client. New-VsClientNetworkPlan
 * rejects a plan with more than one default gateway and client_staticip.ps1
 * ends with an error, so no text may say that a further value is discarded.
 */
final class VmGatewayTextContractTest extends TestCase
{
    public function testTheClientRejectsMoreThanOneDefaultGateway(): void
    {
        $root = __DIR__ . '/../../../../Powershell-MECM/clients/';
        $common = (string) file_get_contents($root . 'VirtuSphere-Client-Common.ps1');
        $staticIp = (string) file_get_contents($root . 'client_staticip.ps1');
        self::assertMatchesRegularExpression('/if \(\$gatewayTargets\.Count -gt 1\) \{\s*\[void\]\$errors\.Add\(/', $common);
        self::assertMatchesRegularExpression('/if \(-not \$plan\.Valid\) \{[^}]*\{[^}]*\}.*?exit 1/s', $staticIp);
    }

    public function testHintAndHelpNameTheConsequenceInBothLocales(): void
    {
        $expected = [
            'de' => ['genau einer statischen Netzwerkkarte', 'bricht die IP-Umstellung im Client ab', 'keine statische Adresse', 'Client-Phasen', 'ohne Router', 'verworfen'],
            'en' => ['exactly one static network adapter', 'the IP change', 'no static address', 'Client phases', 'without a router', 'discarded'],
        ];
        foreach ($expected as $locale => $phrases) {
            $retired = array_pop($phrases);
            $edit = require __DIR__ . '/../../lang/' . $locale . '/vm_edit.php';
            $help = require __DIR__ . '/../../lang/' . $locale . '/help_missions.php';
            foreach (['gateway_hint' => (string) $edit['gateway_hint'], 'vm_steps_gateway' => (string) $help['vm_steps_gateway']] as $key => $text) {
                foreach ($phrases as $phrase) {
                    self::assertStringContainsString($phrase, $text, $locale . ' ' . $key);
                }
                self::assertStringNotContainsString($retired, $text, $locale . ' ' . $key);
            }
        }
    }
}
