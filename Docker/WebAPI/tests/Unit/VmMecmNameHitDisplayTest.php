<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/portal_status_display.php';
require_once dirname(__DIR__, 2) . '/lib/vm_phase.php';
require_once dirname(__DIR__, 2) . '/lib/vm_phase_cells.php';

/**
 * AW4: the MECM name hit at the VM. One pure decision
 * (virtusphere_vm_mecm_name_hit_params()) feeds the finding and the deploy queue
 * warning: the own previous device after a reset is not named twice, more than
 * five devices say "and more", a device without MAC adds the Active Directory
 * hint, an old report names its time, and the finding links to the help.
 */
final class VmMecmNameHitDisplayTest extends TestCase
{
    private const NOW = 1_800_000_000;

    protected function tearDown(): void
    {
        Lang::load('de');
    }

    public function testNoHitAndTheOwnPreviousDeviceAloneShowNothing(): void
    {
        self::assertSame([], virtusphere_vm_mecm_name_hit_params(null, null, self::NOW));
        self::assertSame([], virtusphere_vm_mecm_name_hit_params(['device_count' => 1, 'devices' => [], 'observed_at' => ''], null, self::NOW));
        self::assertSame([], virtusphere_vm_mecm_name_hit_params($this->hit(1, [['16777001', true]]), '16777001', self::NOW));

        $withForeign = virtusphere_vm_mecm_name_hit_params($this->hit(2, [['16777001', true], ['16777009', false]]), '16777001', self::NOW);
        self::assertSame('16777001, 16777009', $withForeign['ids'], 'a second device is foreign; both are named');
        self::assertTrue($withForeign['without_mac']);

        $other = virtusphere_vm_mecm_name_hit_params($this->hit(1, [['16777002', true]]), '16777001', self::NOW);
        self::assertSame('16777002', $other['ids']);
        self::assertFalse($other['without_mac']);
    }

    public function testMoreDevicesThanNamedAndAnOldReport(): void
    {
        $devices = array_map(static fn (int $i): array => [(string) (16777000 + $i), true], range(1, 5));
        $params = virtusphere_vm_mecm_name_hit_params($this->hit(7, $devices, gmdate('Y-m-d H:i:s', self::NOW - VIRTUSPHERE_MECM_NAME_CHECK_AS_OF_AFTER_SECONDS)), null, self::NOW);
        self::assertSame(7, $params['count']);
        self::assertTrue($params['more']);
        self::assertTrue($params['as_of']);

        $young = virtusphere_vm_mecm_name_hit_params($this->hit(1, [['16777001', true]], gmdate('Y-m-d H:i:s', self::NOW - 60)), null, self::NOW);
        self::assertFalse($young['as_of']);
        $future = virtusphere_vm_mecm_name_hit_params($this->hit(1, [['16777001', true]], gmdate('Y-m-d H:i:s', self::NOW + 3600)), null, self::NOW);
        self::assertSame('', $future['observed_at'], 'a time from the future is not claimed');
    }

    public function testTheFindingStandsAfterTheOldDeviceAndLinksToTheHelp(): void
    {
        $vm = ['id' => 5, 'lifecycle_state' => 'not_deployed', 'mecm_sync_state' => 'not_ready', 'mecm_previous_id' => '16777001'];
        $only = virtusphere_vm_findings($vm, ['mecm_name_hit' => $this->hit(1, [['16777001', false]])], self::NOW);
        self::assertSame([VIRTUSPHERE_VM_FINDING_OLD_MECM_DEVICE], array_column($only, 'kind'), 'the own previous device is named once');

        $both = virtusphere_vm_findings($vm, ['mecm_name_hit' => $this->hit(1, [['16777009', false]])], self::NOW);
        self::assertSame([VIRTUSPHERE_VM_FINDING_OLD_MECM_DEVICE, VIRTUSPHERE_VM_FINDING_MECM_NAME_TAKEN], array_column($both, 'kind'));
        self::assertSame('warning', $both[1]['severity']);
        self::assertSame('help.php#help-mecm-name-check', vm_finding_href($both[1], 3, 5, []));

        self::assertSame([], virtusphere_vm_findings($vm, ['is_template' => true, 'mecm_name_hit' => $this->hit(1, [['16777009', false]])], self::NOW));
    }

    public function testTheSentenceNamesIdsTheAdHintAndTheTimeInBothLanguages(): void
    {
        foreach (['de', 'en'] as $locale) {
            Lang::load($locale);
            $observed = gmdate('Y-m-d H:i:s', self::NOW - VIRTUSPHERE_MECM_NAME_CHECK_AS_OF_AFTER_SECONDS - 60);
            $finding = virtusphere_vm_findings(['id' => 5], ['mecm_name_hit' => $this->hit(2, [['16777001', false], ['16777002', true]], $observed)], self::NOW)[0];
            $text = portal_vm_finding_text($finding);

            self::assertStringContainsString('16777001, 16777002', $text, $locale);
            self::assertStringContainsString('Active Directory', $text, $locale);
            self::assertStringContainsString(portal_format_datetime($observed), $text, $locale);
            self::assertSame(__t('status.finding_short_mecm_name_taken'), vm_finding_short_text($finding), $locale);

            $plain = portal_vm_finding_text(['kind' => VIRTUSPHERE_VM_FINDING_MECM_NAME_TAKEN, 'params' => ['ids' => '16777003', 'count' => 1], 'link' => []]);
            self::assertSame(__t('status.finding_mecm_name_taken', ['ids' => '16777003']), $plain, $locale);
            self::assertSame(__t('status.finding_mecm_name_taken_unknown'), portal_vm_finding_text(['kind' => VIRTUSPHERE_VM_FINDING_MECM_NAME_TAKEN, 'params' => [], 'link' => []]));
        }
    }

    /**
     * @param list<array{0:string,1:bool}> $devices
     * @return array{device_count:int,devices:list<array{resource_id:string,has_mac:bool}>,observed_at:string}
     */
    private function hit(int $count, array $devices, string $observedAt = ''): array
    {
        return [
            'device_count' => $count,
            'devices' => array_map(static fn (array $d): array => ['resource_id' => $d[0], 'has_mac' => $d[1]], $devices),
            'observed_at' => $observedAt === '' ? gmdate('Y-m-d H:i:s', self::NOW - 60) : $observedAt,
        ];
    }
}
