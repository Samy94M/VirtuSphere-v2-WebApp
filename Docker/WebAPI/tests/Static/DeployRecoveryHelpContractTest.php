<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

/** Keeps retry guidance tied to the evidence the deploy path actually owns. */
final class DeployRecoveryHelpContractTest extends TestCase
{
    private const REQUIRED = [
        // AU5: an existing VM now has its own release; the boundary is that the
        // two releases follow the inventory and that nothing is deleted as repair.
        'de' => [
            '„Als nicht angelegt freigeben“, wenn die VM auf dem Host fehlt, und „Als vorhanden freigeben“, wenn sie dort steht',
            'Löschen Sie eine vorhandene VM nicht als allgemeine Reparatur',
            'erfolgreicher VM-Inventarabruf',
            'neuer als Auftrag und Einheit',
            'Recent Tasks',
        ],
        'en' => [
            '"Release as not created" when the VM is missing on the host, and "Release as existing" when it is there',
            'Do not delete an existing VM as a general repair',
            'successful VM inventory pull',
            'newer than both the job and the unit',
            'Recent Tasks',
        ],
    ];

    public function testBothRealCatalogsCarryTheWholeRecoveryBoundary(): void
    {
        foreach (self::REQUIRED as $locale => $_) {
            self::assertSame([], $this->validate($this->catalogText($locale), $locale));
        }
    }

    public function testEveryClauseAndAZeroMatchAreEffective(): void
    {
        foreach (self::REQUIRED as $locale => $needles) {
            $text = $this->catalogText($locale);
            self::assertNotSame([], $this->validate('', $locale), $locale . ' zero-match fixture unexpectedly passed.');
            foreach ($needles as $needle) {
                $mutated = str_replace($needle, '', $text);
                self::assertNotSame($text, $mutated, $locale . ' fixture did not remove ' . $needle);
                self::assertNotSame([], $this->validate($mutated, $locale), $locale . ' passed without ' . $needle);
            }
        }
    }

    /**
     * AU5 fix M1: the way out of `existing_stored_uuid_differs` deletes a VM on
     * the host. It holds only for the IDR-P02 replacement (the stored UUID is no
     * longer in the inventory); when the bound VM was renamed, the namesake is a
     * foreign VM. So every clause that says to delete the new VM must carry that
     * condition itself, and the other case must be named with its own guidance.
     */
    private const REPLACEMENT_WAY_OUT = [
        'de' => [
            'delete' => 'löschen Sie die neue VM',
            'condition' => 'Steht die gespeicherte Instance-UUID nicht mehr im Inventar',
            'renamed' => [
                'Steht die gespeicherte Instance-UUID dagegen noch unter einem anderen Namen im Inventar, ist die gebundene VM umbenannt',
                'Löschen Sie dann keine der beiden VMs',
                '„VM-Identität und Namenskollision“',
                // AU15 (AU5 review F5): the next step after renaming back.
                'Starten Sie anschließend einen Inventarabruf. Danach prüft das Auftragsprotokoll die Freigabe neu',
            ],
        ],
        'en' => [
            'delete' => 'delete the new VM',
            'condition' => 'If the stored instance UUID is no longer in the inventory',
            'renamed' => [
                'If the stored instance UUID is instead still in the inventory under another name, the bound VM was renamed',
                'Then delete neither of the two VMs',
                '"VM identity and name collision"',
                'Then start an inventory pull. The job log then checks the release again',
            ],
        ],
    ];

    public function testTheDeletionOfTheNewVmIsBoundToTheReplacementCase(): void
    {
        foreach (array_keys(self::REPLACEMENT_WAY_OUT) as $locale) {
            self::assertSame([], $this->wayOutErrors($this->wayOutText($locale), $locale));
        }
    }

    public function testTheWayOutCheckRejectsTheUnconditionalWording(): void
    {
        foreach (self::REPLACEMENT_WAY_OUT as $locale => $needles) {
            $text = $this->wayOutText($locale);
            // The wording before the fix: the deletion without its condition.
            $unconditional = str_replace($needles['condition'], 'Sonst', $text);
            self::assertNotSame($text, $unconditional);
            self::assertNotSame([], $this->wayOutErrors($unconditional, $locale), $locale . ' passed without the condition.');
            foreach ($needles['renamed'] as $needle) {
                $mutated = str_replace($needle, '', $text);
                self::assertNotSame($text, $mutated, $locale . ' fixture did not remove ' . $needle);
                self::assertNotSame([], $this->wayOutErrors($mutated, $locale), $locale . ' passed without ' . $needle);
            }
            self::assertNotSame([], $this->wayOutErrors('', $locale), $locale . ' zero-match fixture unexpectedly passed.');
        }
    }

    /** @return list<string> */
    private function wayOutErrors(string $text, string $locale): array
    {
        $needles = self::REPLACEMENT_WAY_OUT[$locale];
        $errors = [];
        $deletions = 0;
        // One clause is one sentence; the condition must stand in the sentence
        // that deletes, not somewhere else in the paragraph.
        foreach (preg_split('/(?<=[.;])\s+/u', $text) ?: [] as $sentence) {
            if (!str_contains($sentence, $needles['delete'])) {
                continue;
            }
            $deletions++;
            if (!str_contains($sentence, $needles['condition'])) {
                $errors[] = $locale . ' deletes the new VM without the replacement condition: ' . $sentence;
            }
        }
        if ($deletions === 0) {
            $errors[] = $locale . ' names no way out for the replacement case.';
        }
        foreach ($needles['renamed'] as $needle) {
            if (!str_contains($text, $needle)) {
                $errors[] = $locale . ' misses the renamed-VM case: ' . $needle;
            }
        }

        return $errors;
    }

    private function wayOutText(string $locale): string
    {
        $catalog = require dirname(__DIR__, 2) . '/lang/' . $locale . '/help_deploy.php';
        self::assertIsArray($catalog);
        self::assertIsString($catalog['create_progress_p3_c'] ?? null);

        return $catalog['create_progress_p3_c'];
    }

    /** @return array<int, string> */
    private function validate(string $text, string $locale): array
    {
        $errors = [];
        foreach (self::REQUIRED[$locale] ?? [] as $needle) {
            if (!str_contains($text, $needle)) {
                $errors[] = $locale . ' recovery guidance is missing: ' . $needle;
            }
        }

        return $errors;
    }

    private function catalogText(string $locale): string
    {
        $catalog = require dirname(__DIR__, 2) . '/lang/' . $locale . '/help_deploy.php';
        self::assertIsArray($catalog);
        // PR-R6 split both paragraphs at a sentence boundary; the help renders
        // each paragraph as its key followed by the `_b` part, so the guidance
        // is read from the whole paragraph.
        $parts = [];
        foreach (['deploy_identity_p2', 'deploy_identity_p2_b', 'create_progress_p3', 'create_progress_p3_b'] as $key) {
            self::assertArrayHasKey($key, $catalog);
            self::assertIsString($catalog[$key]);
            $parts[] = $catalog[$key];
        }

        return implode(' ', $parts);
    }
}
