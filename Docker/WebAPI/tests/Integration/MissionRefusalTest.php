<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/db.php';
require_once dirname(__DIR__, 2) . '/lib/repo/missions.php';
require_once dirname(__DIR__, 2) . '/lib/mission_details_page.php';

/**
 * NB-B: a refused mission save names every error in one answer and writes
 * nothing, also when one of the errors is known to the database only.
 */
final class MissionRefusalTest extends TestCase
{
    private const PREFIX = 'phpunit_missionrefusal_';

    private ?mysqli $db = null;

    protected function setUp(): void
    {
        try {
            $this->db = db(true);
        } catch (Throwable $exception) {
            self::markTestSkipped('Database not reachable: ' . $exception->getMessage());
        }
        $this->cleanupTestRows();
    }

    protected function tearDown(): void
    {
        if ($this->db !== null) {
            $this->cleanupTestRows();
        }
    }

    private function cleanupTestRows(): void
    {
        $pattern = '%' . self::PREFIX . '%';
        foreach ([
            'DELETE FROM deploy_vms WHERE mission_id IN (SELECT id FROM deploy_missions WHERE mission_name LIKE ?)',
            'DELETE FROM deploy_missions WHERE mission_name LIKE ?',
        ] as $sql) {
            $stmt = $this->db->prepare($sql);
            $stmt->bind_param('s', $pattern);
            $stmt->execute();
        }
    }

    private function mission(string $suffix): int
    {
        return repo_create_mission($this->db, [
            'mission_name' => self::PREFIX . $suffix,
            'hypervisor_datastorage' => 'ds1',
            'domain' => 'corp.example.com',
        ], true);
    }

    /** @return array<string, string> */
    private static function refused(callable $save): array
    {
        try {
            $save();
        } catch (ValidationException $exception) {
            return $exception->errors();
        }
        self::fail('the save was not refused');
    }

    private function rows(): int
    {
        return (int) repo_scalar($this->db, 'SELECT COUNT(*) FROM deploy_missions WHERE mission_name LIKE ?', 's', ['%' . self::PREFIX . '%']);
    }

    public function testCreateNamesEveryProblemOfTheNameAndWritesNothing(): void
    {
        $name = self::PREFIX . 'a b' . str_repeat('x', 255);
        $errors = self::refused(fn () => repo_create_mission($this->db, ['mission_name' => $name]));

        self::assertSame(['mission_name'], array_keys($errors));
        $label = __t('validate.field_mission_name');
        self::assertSame(
            __t('validate.max_length', ['field' => $label, 'max' => 255]) . ' ' . __t('validate.name_no_spaces', ['field' => $label]),
            $errors['mission_name']
        );
        self::assertSame(0, $this->rows());
    }

    public function testATemplateCreateNamesEveryProblemToo(): void
    {
        $name = VIRTUSPHERE_TEMPLATE_PREFIX . self::PREFIX . 'a b' . str_repeat('x', 255);
        $errors = self::refused(fn () => repo_create_mission($this->db, ['mission_name' => $name]));

        self::assertStringContainsString(__t('validate.name_no_spaces', ['field' => __t('validate.field_template_name')]), $errors['mission_name']);
        self::assertStringContainsString('255', $errors['mission_name']);
        self::assertSame(0, $this->rows());
    }

    public function testUpdateNamesATakenNameTogetherWithTheOtherFieldsAndWritesNothing(): void
    {
        $this->mission('taken');
        $missionId = $this->mission('mine');
        $before = repo_get_mission($this->db, $missionId);

        $errors = self::refused(fn () => repo_update_mission_checked($this->db, $missionId, [
            'mission_name' => self::PREFIX . 'taken',
            'hypervisor_datastorage' => '',
            'domain' => 'nodot',
            'autostart_stop_delay' => '1e',
            'mission_notes' => 'must not be stored',
        ], (string) $before['edit_version'], true, true));

        self::assertSame(['mission_name', 'hypervisor_datastorage', 'domain', 'autostart_stop_delay'], array_keys($errors));
        self::assertSame(__t('validate.name_taken', ['field' => __t('validate.field_mission_name')]), $errors['mission_name']);
        self::assertSame($before, repo_get_mission($this->db, $missionId));
    }

    public function testTheRenameLockIsNamedTogetherWithTheOtherFields(): void
    {
        $missionId = $this->mission('locked');
        $vm = self::PREFIX . 'vm';
        $state = VIRTUSPHERE_MECM_SYNC_REGISTERED;
        $stmt = $this->db->prepare('INSERT INTO deploy_vms (mission_id, vm_name, vm_hostname, mecm_sync_state) VALUES (?, ?, ?, ?)');
        $stmt->bind_param('isss', $missionId, $vm, $vm, $state);
        $stmt->execute();
        $before = repo_get_mission($this->db, $missionId);

        $errors = self::refused(fn () => repo_update_mission_checked($this->db, $missionId, [
            'mission_name' => self::PREFIX . 'renamed',
            'domain' => '',
        ], (string) $before['edit_version'], true, true));

        self::assertSame(['mission_name', 'domain'], array_keys($errors));
        self::assertSame(__t('validate.mission_rename_mecm_locked'), $errors['mission_name']);
        self::assertSame($before, repo_get_mission($this->db, $missionId));
    }

    public function testAStaleVersionIsStillRefusedBeforeAnyFieldError(): void
    {
        $missionId = $this->mission('stale');
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage(__t('validate.mission_stale'));
        repo_update_mission_checked($this->db, $missionId, ['domain' => ''], '999', true, true);
    }
}
