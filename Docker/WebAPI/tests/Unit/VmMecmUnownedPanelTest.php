<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/layout.php';
require_once dirname(__DIR__, 2) . '/lib/vm_mecm_unowned.php';

/**
 * The VM editor's section of MECM rules without provenance (TS1-K8, user
 * decisions K8-2 and K8-4, danger button as G24): a wanted rule is adopted with a
 * plain confirm; an unwanted one is adopted for removal behind the danger dialog
 * whose question names the collection; without vms.write there is no button.
 */
final class VmMecmUnownedPanelTest extends TestCase
{
    private const QUERY = 'mission_id=4&vm_id=9';

    protected function tearDown(): void
    {
        Lang::load('de');
    }

    public function testAWantedRuleIsAdoptedWithAPlainConfirmThatNamesIt(): void
    {
        foreach (['de', 'en'] as $locale) {
            Lang::load($locale);
            $html = $this->render([$this->rule('VSO00001', 'OS-A', 'os')], ["os\0OS-A" => true]);

            self::assertStringContainsString('action="vm_mecm_rule_adopt.php?' . h(self::QUERY) . '"', $html);
            self::assertStringContainsString('<input type="hidden" name="action" value="' . VIRTUSPHERE_VM_MECM_ADOPT_ACTION . '">', $html);
            self::assertStringContainsString('name="' . VIRTUSPHERE_VM_MECM_ADOPT_FIELD . '" value="VSO00001"', $html);
            self::assertStringContainsString('data-confirm="' . h(__t('vm_mecm_rules.confirm_adopt', ['name' => 'OS-A'])) . '"', $html);
            self::assertStringContainsString('OS-A', __t('vm_mecm_rules.confirm_adopt', ['name' => 'OS-A']), $locale . ': the question names the collection');
            self::assertStringNotContainsString('button-danger', $html, $locale . ': nothing leaves MECM for a wanted rule');
            self::assertStringContainsString(h(__t('vm_mecm_rules.wanted_yes')), $html);
        }
    }

    public function testAnUnwantedRuleIsAdoptedForRemovalBehindTheDangerDialog(): void
    {
        foreach (['de', 'en'] as $locale) {
            Lang::load($locale);
            $html = $this->render([$this->rule('VSO00002', 'OS-OLD', 'os')], ["os\0OS-A" => true]);

            preg_match_all('/<button\b[^>]*>/', $html, $buttons);
            self::assertCount(1, $buttons[0]);
            $button = $buttons[0][0];
            self::assertStringContainsString('class="button button-danger"', $button, 'G24: the row shows the danger variant, the dialog fills it');
            self::assertStringContainsString('type="submit"', $button);
            self::assertStringContainsString('data-confirm="' . h(__t('vm_mecm_rules.confirm_adopt_remove', ['name' => 'OS-OLD'])) . '"', $button);
            self::assertStringContainsString('OS-OLD', __t('vm_mecm_rules.confirm_adopt_remove', ['name' => 'OS-OLD']), $locale);
            self::assertStringContainsString(h(__t('vm_mecm_rules.wanted_no')), $html);
        }
    }

    public function testWithoutWritePermissionTheSectionHasNoActionColumnAndNoForm(): void
    {
        $html = $this->render([$this->rule('VSO00002', 'OS-OLD', 'os')], [], false);

        self::assertStringContainsString('id="mecm-unowned"', $html);
        self::assertStringNotContainsString('<form', $html);
        self::assertStringNotContainsString('<button', $html);
        self::assertStringNotContainsString(h(__t('vm_mecm_rules.th_action')), $html);
    }

    public function testTheTypeIsMatchedWithTheNameSoAnEqualNameOfAnotherTypeIsNotWanted(): void
    {
        $html = $this->render([$this->rule('VSP00001', 'OS-A', 'package')], ["os\0OS-A" => true]);

        self::assertStringContainsString('button-danger', $html);
    }

    public function testCollectionValuesAreEscapedEverywhere(): void
    {
        $name = '<b>"&\'x';
        $html = $this->render([$this->rule('VS<"1', $name, 'mission')], []);

        self::assertStringNotContainsString('<b>', $html);
        self::assertStringNotContainsString('VS<"1', $html);
        self::assertStringContainsString(h($name), $html);
        self::assertStringContainsString('value="' . h('VS<"1') . '"', $html);
    }

    public function testEveryShownWordComesFromTheCatalogInBothLocales(): void
    {
        foreach (['de', 'en'] as $locale) {
            Lang::load($locale);
            foreach (['heading', 'hint', 'th_collection', 'th_type', 'th_seen', 'th_wanted', 'th_action', 'type_os', 'type_package', 'type_mission', 'wanted_yes', 'wanted_no', 'adopt', 'adopt_remove'] as $key) {
                self::assertNotSame('vm_mecm_rules.' . $key, __t('vm_mecm_rules.' . $key), "{$locale}: {$key}");
            }
            $html = $this->render([$this->rule('VSO00001', 'OS-A', 'os'), $this->rule('VSM00001', 'M1', 'mission')], ["os\0OS-A" => true]);
            self::assertStringContainsString(h(__t('vm_mecm_rules.type_os')), $html);
            self::assertStringContainsString(h(__t('vm_mecm_rules.type_mission')), $html);
            self::assertStringNotContainsString('vm_mecm_rules.', $html, $locale . ': no raw key');
        }
    }

    /**
     * @param list<array{collection_id:string,collection_name:string,collection_type:string,observed_at:string}> $rules
     * @param array<string,true> $desired
     */
    private function render(array $rules, array $desired, bool $canWrite = true): string
    {
        return vm_mecm_unowned_panel_markup($rules, $desired, $canWrite, self::QUERY, '<input type="hidden" name="csrf_token" value="t">');
    }

    /** @return array{collection_id:string,collection_name:string,collection_type:string,observed_at:string} */
    private function rule(string $id, string $name, string $type): array
    {
        return ['collection_id' => $id, 'collection_name' => $name, 'collection_type' => $type, 'observed_at' => '2026-11-28 10:00:00'];
    }
}
