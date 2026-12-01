<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/db.php';
require_once dirname(__DIR__, 2) . '/lib/repo/missions.php';
require_once dirname(__DIR__, 2) . '/lib/mission_transfer.php';

/**
 * AU2 (K-02): every write path of a mission name refuses the PowerShell
 * wildcards, and a name stored before the rule keeps saving unchanged.
 */
final class MissionNameWildcardWriteTest extends TestCase
{
    private const PREFIX = 'phpunit_wildcard_';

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
        repo_execute($this->db, 'DELETE FROM deploy_missions WHERE mission_name LIKE ?', 's', ['%' . self::PREFIX . '%']);
    }

    /** @return iterable<string, array{string}> */
    public static function wildcards(): iterable
    {
        foreach (['*', '?', '[', ']'] as $character) {
            yield $character => [$character];
        }
    }

    /** A row from before the rule: no portal path writes such a name any more. */
    private function storedMission(string $name): int
    {
        repo_execute(
            $this->db,
            'INSERT INTO deploy_missions (mission_name, mission_status, hypervisor_datastorage, domain) VALUES (?, ?, ?, ?)',
            'ssss',
            [$name, VIRTUSPHERE_MISSION_STATUS_DEFAULT, 'ds1', 'corp.example.com']
        );

        return (int) $this->db->insert_id;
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

    /** @param array<string, mixed> $changes */
    private function update(int $missionId, array $changes): void
    {
        $row = repo_get_mission($this->db, $missionId);
        repo_update_mission_checked($this->db, $missionId, $changes, (string) $row['edit_version'], false, true);
    }

    /** @return list<string> */
    private function names(): array
    {
        $stmt = $this->db->prepare('SELECT mission_name FROM deploy_missions WHERE mission_name LIKE ? ORDER BY id');
        $pattern = '%' . self::PREFIX . '%';
        $stmt->bind_param('s', $pattern);
        $stmt->execute();

        return array_column(repo_fetch_all($stmt->get_result()), 'mission_name');
    }

    #[DataProvider('wildcards')]
    public function testEveryWritePathRefusesTheCharacterAndWritesNothing(string $character): void
    {
        $bad = self::PREFIX . 'a' . $character;
        $mission = self::PREFIX . 'mission';
        $template = VIRTUSPHERE_TEMPLATE_PREFIX . self::PREFIX . 'template';
        $missionId = repo_create_mission($this->db, ['mission_name' => $mission]);
        $templateId = repo_create_mission($this->db, ['mission_name' => $template]);
        $expected = ['mission_name' => __t('validate.name_no_wildcards')];

        self::assertSame($expected, self::refused(fn () => repo_create_mission($this->db, ['mission_name' => $bad])), 'create');
        self::assertSame($expected, self::refused(fn () => $this->update($missionId, ['mission_name' => $bad])), 'rename');
        self::assertSame($expected, self::refused(fn () => $this->update($templateId, ['mission_name' => VIRTUSPHERE_TEMPLATE_PREFIX . $bad])), 'rename of a template');
        self::assertSame($expected, self::refused(fn () => repo_clone_template_to_new_mission($this->db, $templateId, $bad, 0)), 'clone');
        self::assertSame($expected, self::refused(fn () => repo_save_mission_as_template($this->db, $missionId, $bad, 0)), 'save as template');

        self::assertSame([$mission, $template], $this->names());
    }

    #[DataProvider('wildcards')]
    public function testTheImportPreviewReportsTheCharacterAndTheWriteRefuses(string $character): void
    {
        $missionId = repo_create_mission($this->db, ['mission_name' => self::PREFIX . 'source']);
        $payload = mission_export_payload($this->db, $missionId);
        $bad = self::PREFIX . 'import' . $character;

        $report = mission_import($this->db, $payload, $bad, true);
        self::assertTrue($report['name_invalid']);
        self::assertTrue($report['blocked']);
        self::assertFalse($report['blocked_in_file'], 'the confirm form fixes a name');
        self::assertSame(__t('validate.mission_name_invalid'), $report['name_invalid_message']);

        try {
            mission_import($this->db, $payload, $bad, false);
            self::fail('the import was not refused');
        } catch (MissionTransferBlockedException) {
            self::assertSame([self::PREFIX . 'source'], $this->names());
        }
    }

    #[DataProvider('wildcards')]
    public function testAnUnchangedOlderNameKeepsSavingAndOnlyAChangeIsRefused(string $character): void
    {
        $old = self::PREFIX . 'old' . $character;
        $missionId = $this->storedMission($old);

        $this->update($missionId, ['mission_name' => $old, 'mission_notes' => 'edited']);
        $row = repo_get_mission($this->db, $missionId);
        self::assertSame($old, $row['mission_name']);
        self::assertSame('edited', $row['mission_notes']);

        $this->update($missionId, ['mission_notes' => 'without the name']);
        self::assertSame('without the name', repo_get_mission($this->db, $missionId)['mission_notes']);

        // A changed name is a new name, also when only its case changes.
        foreach ([$old . 'x', self::PREFIX . 'OLD' . $character] as $changed) {
            $errors = self::refused(fn () => $this->update($missionId, ['mission_name' => $changed, 'mission_notes' => 'lost']));
            self::assertSame(['mission_name' => __t('validate.name_no_wildcards')], $errors, $changed);
        }
        // The stored name of one row is no permission for another row.
        $otherId = repo_create_mission($this->db, ['mission_name' => self::PREFIX . 'other']);
        self::assertSame(__t('validate.name_no_wildcards'), self::refused(fn () => $this->update($otherId, ['mission_name' => $old]))['mission_name']);

        $this->update($missionId, ['mission_name' => self::PREFIX . 'clean']);
        self::assertSame([self::PREFIX . 'clean', self::PREFIX . 'other'], $this->names());
    }

    public function testAnUnchangedOlderNameIsNoErrorNextToAnotherFieldError(): void
    {
        $missionId = $this->storedMission(self::PREFIX . 'old[1]');

        self::assertSame(['domain'], array_keys(self::refused(fn () => $this->update($missionId, [
            'mission_name' => self::PREFIX . 'old[1]',
            'domain' => 'nodot',
        ]))));
    }

    public function testAnOlderTemplateNameStaysCloneableIntoACleanName(): void
    {
        $templateId = $this->storedMission(VIRTUSPHERE_TEMPLATE_PREFIX . self::PREFIX . 'old[1]');
        $result = repo_clone_template_to_new_mission($this->db, $templateId, self::PREFIX . 'clone', 0);

        self::assertSame(self::PREFIX . 'clone', repo_get_mission($this->db, $result['target_mission_id'])['mission_name']);
        // Dropping the template prefix is a rename, so the older wildcard goes with it.
        self::assertSame(
            ['mission_name' => __t('validate.name_no_wildcards')],
            self::refused(fn () => $this->update($templateId, ['mission_name' => self::PREFIX . 'old[1]']))
        );
    }
}
