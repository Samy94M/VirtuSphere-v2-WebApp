<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/deploy_create_constants.php';
require_once dirname(__DIR__, 2) . '/lib/deploy_create_progress_findings.php';
require_once dirname(__DIR__, 2) . '/lib/deploy_create_release_existing.php';
require_once dirname(__DIR__, 2) . '/lib/audit_event_definitions.php';
require_once dirname(__DIR__, 2) . '/lib/audit_vocabulary_lists.php';

/**
 * AU5, draft test 16: the closed vocabulary of the release as existing stays
 * closed. The code is a failure an operator wrote, never an automatic retry;
 * every refusal has its sentence in both page catalogs and its word in the
 * audit vocabulary; the event has its label.
 */
final class DeployCreateReleaseExistingContractTest extends TestCase
{
    public function testTheReleaseCodeIsAStoredFailureAndNeverRetriedAutomatically(): void
    {
        self::assertContains(VIRTUSPHERE_CREATE_ERROR_OPERATOR_RELEASED_EXISTING, VIRTUSPHERE_CREATE_ERROR_CODES);
        self::assertNotContains(VIRTUSPHERE_CREATE_ERROR_OPERATOR_RELEASED_EXISTING, VIRTUSPHERE_CREATE_AUTO_RETRYABLE_ERROR_CODES);
        self::assertSame(
            'deploy.create_progress_reason_operator_released_existing',
            VIRTUSPHERE_CREATE_ERROR_REASON_KEYS[VIRTUSPHERE_CREATE_ERROR_OPERATOR_RELEASED_EXISTING]
        );
    }

    public function testEveryRefusalOfBothReleasesHasItsSentenceInBothLocales(): void
    {
        foreach (['de', 'en'] as $locale) {
            /** @var array<string,string> $catalog */
            $catalog = require dirname(__DIR__, 2) . '/lang/' . $locale . '/deploy.php';
            foreach ([...VIRTUSPHERE_CREATE_RELEASE_BLOCKERS, ...VIRTUSPHERE_CREATE_RELEASE_EXISTING_BLOCKERS] as $code) {
                self::assertArrayHasKey('create_release_blocker_' . $code, $catalog, $locale . ': ' . $code);
            }
            $declared = array_values(array_filter(
                array_keys($catalog),
                static fn (string $key): bool => str_starts_with($key, 'create_release_blocker_existing_')
            ));
            sort($declared);
            $expected = array_map(static fn (string $code): string => 'create_release_blocker_' . $code, VIRTUSPHERE_CREATE_RELEASE_EXISTING_BLOCKERS);
            sort($expected);
            self::assertSame($expected, $declared, $locale . ': a sentence without a code, or a code without a sentence');
        }
    }

    public function testTheTwoListsAreDisjointAndTheAuditKnowsBoth(): void
    {
        self::assertSame([], array_values(array_intersect(VIRTUSPHERE_CREATE_RELEASE_BLOCKERS, VIRTUSPHERE_CREATE_RELEASE_EXISTING_BLOCKERS)));
        self::assertSame([], array_values(array_diff(VIRTUSPHERE_CREATE_RELEASE_NOT_CREATED_ONLY_BLOCKERS, VIRTUSPHERE_CREATE_RELEASE_BLOCKERS)));
        self::assertSame([], array_values(array_diff(VIRTUSPHERE_CREATE_RELEASE_INVENTORY_FRESHNESS_BLOCKERS, VIRTUSPHERE_CREATE_RELEASE_BLOCKERS)));
        $vocabulary = audit_code_vocabularies()['create_blocker'];
        foreach (VIRTUSPHERE_CREATE_RELEASE_EXISTING_BLOCKERS as $code) {
            self::assertContains($code, $vocabulary);
        }
    }

    public function testTheEventIsDefinedAndLabelled(): void
    {
        self::assertArrayHasKey(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_CREATE_RELEASED_EXISTING, audit_event_registry());
        foreach (['de', 'en'] as $locale) {
            /** @var array<string,string> $logs */
            $logs = require dirname(__DIR__, 2) . '/lang/' . $locale . '/logs.php';
            self::assertArrayHasKey('eventcode_deploy_create_released_existing', $logs, $locale);
        }
    }
}
