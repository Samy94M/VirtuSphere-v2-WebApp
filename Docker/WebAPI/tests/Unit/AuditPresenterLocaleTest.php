<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/audit_presenter.php';

/**
 * The German rendering of the audit sentences (lang/de/audit_log.php). The English
 * rendering is pinned by AuditPresenterGoldenTest; this file proves that every golden
 * row also renders in German without a gap, and that the catalogs agree.
 */
final class AuditPresenterLocaleTest extends TestCase
{
    /** @return list<array{id:string,event:string,object_type:string,object_id:?string,result:string,context:array<string,mixed>}> */
    private function cases(): array
    {
        $cases = require dirname(__DIR__) . '/fixtures/audit_presenter_cases.php';
        self::assertIsArray($cases);
        self::assertNotEmpty($cases, 'zero-match: the case fixture must hold cases');

        return $cases;
    }

    /** @return list<string> */
    private function placeholderWords(string $text): array
    {
        preg_match_all('/:[a-z][a-z0-9_]*/', $text, $matches);
        // A set, not a sequence: German word order may place the values differently.
        $words = array_values(array_unique($matches[0]));
        sort($words, SORT_STRING);

        return $words;
    }

    private function render(array $case, string $locale): string
    {
        return audit_event_description($case['event'], $case['object_type'], $case['object_id'], $case['result'], $case['context'], $locale);
    }

    public function testEveryGoldenCaseRendersInGermanWithoutAGap(): void
    {
        foreach ($this->cases() as $case) {
            $en = $this->render($case, 'en');
            $de = $this->render($case, 'de');

            self::assertNotSame('', $de, $case['id']);
            self::assertStringNotContainsString('audit_log.', $de, $case['id'] . ': a key is missing from the German catalog');
            self::assertStringNotContainsString("\u{2014}", $de, $case['id'] . ': an em dash in German prose');
            self::assertStringNotContainsString("\u{2013}", $de, $case['id'] . ': an en dash in German prose');
            // A placeholder that was not filled shows its name, and the English text of the
            // same row has that name filled in. Values appear in both, so only a leftover
            // placeholder can be in the German text alone.
            self::assertSame(
                [],
                array_values(array_diff($this->placeholderWords($de), $this->placeholderWords($en))),
                $case['id'] . ': a placeholder was not filled in: ' . $de
            );
        }
    }

    public function testTheGermanSentencesReadAsGermanForRepresentativeRows(): void
    {
        self::assertSame(
            'Anmeldung erfolgreich (Active Directory, Controller 3)',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_AUTH_LOGIN, 'user', '42', VIRTUSPHERE_AUDIT_RESULT_SUCCESS, ['source' => 'active_directory', 'controller_id' => 3], 'de')
        );
        self::assertSame(
            'Anmeldung abgewiesen für Benutzer „jörg.müller“: ungültige Anmeldedaten',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_AUTH_LOGIN, 'user', '42', VIRTUSPHERE_AUDIT_RESULT_DENIED, ['source' => 'local', 'reason' => 'invalid credentials', 'username' => 'jörg.müller'], 'de')
        );
        self::assertSame(
            'Anmeldung abgewiesen für eine Eingabe ohne passendes Konto (9 Zeichen): ungültige Anmeldedaten',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_AUTH_LOGIN, 'user', null, VIRTUSPHERE_AUDIT_RESULT_DENIED, ['source' => 'local', 'reason' => 'invalid credentials', 'username_length' => 9], 'de')
        );
        self::assertSame(
            'VM mit ID 99 („srv-sql-01“) in Mission 12 (cpu, memory) geändert',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_VM_CHANGED, 'vm', '99', VIRTUSPHERE_AUDIT_RESULT_SUCCESS, ['action' => 'updated', 'mission_id' => 12, 'name' => 'srv-sql-01', 'changes' => 'cpu, memory'], 'de')
        );
        self::assertSame(
            'Bereitstellungsauftrag mit ID 812 (Mission 12, Modus Vollständige Kette): fehlgeschlagen: ESXi host unreachable: timeout after 300 s',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_OUTCOME, 'deploy_job', '812', VIRTUSPHERE_AUDIT_RESULT_FAILURE, ['mission_id' => 12, 'mode' => 'full', 'status' => 'failed', 'reason' => 'ESXi host unreachable: timeout after 300 s'], 'de')
        );
        self::assertSame(
            'Bereitstellungsauftrag mit ID 813 (Mission 12, Modus VMs starten): Ausgang unbekannt: von der Bereinigung verwaister Aufträge nach veraltetem Lebenszeichen beendet',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_OUTCOME, 'deploy_job', '813', VIRTUSPHERE_AUDIT_RESULT_WARNING, ['mission_id' => 12, 'mode' => 'start', 'status' => 'outcome_unknown', 'reason' => 'stale_heartbeat'], 'de')
        );
        self::assertSame(
            'MAC-Rückmeldung für Auftrag mit ID 77 abgewiesen: veraltete Generation',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_MACHINE_API_CALLBACK_REJECTED, 'deploy_job', '77', VIRTUSPHERE_AUDIT_RESULT_DENIED, ['reason_code' => 'callback_generation_mismatch'], 'de')
        );
        self::assertSame(
            'Sitzung beendet: Active Directory nicht erreichbar',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_AUTH_SESSION_ENDED, 'user', '42', VIRTUSPHERE_AUDIT_RESULT_DENIED, ['reason' => 'directory_unavailable'], 'de')
        );
        self::assertSame(
            'Sitzung beendet: Zeitüberschreitung',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_AUTH_SESSION_ENDED, 'user', '42', VIRTUSPHERE_AUDIT_RESULT_DENIED, ['reason' => 'timeout'], 'de')
        );
        self::assertSame(
            'Zugang mit ID 5 geprüft: Anmeldung am Ansible-Host abgelehnt',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_CREDENTIAL_TESTED, 'credential', '5', VIRTUSPHERE_AUDIT_RESULT_FAILURE, ['outcome' => 'ansible_auth', 'evidence_stored' => true], 'de')
        );
        self::assertSame(
            'Integration mecm_sync: Zustand in Ordnung, jetzt Warnung',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_INTEGRATION_STATE, 'integration_source', 'mecm_sync', VIRTUSPHERE_AUDIT_RESULT_WARNING, ['old_state' => 'ok', 'new_state' => 'warning'], 'de')
        );
        self::assertSame(
            'Einstellung „Anzeige-Zeitzone“ geändert: Europe/Berlin -> UTC',
            audit_event_description(VIRTUSPHERE_AUDIT_EVENT_SETTINGS_CHANGED, 'setting', 'portal_timezone', VIRTUSPHERE_AUDIT_RESULT_SUCCESS, ['action' => 'updated', 'old_value' => 'Europe/Berlin', 'new_value' => 'UTC'], 'de')
        );
    }

    /** NF2: the German reader gets the channel name of the System status page, the stored sentence keeps the source. */
    public function testAnIntegrationRowNamesItsChannelAsTheSystemStatusPageDoes(): void
    {
        $status = require dirname(__DIR__, 2) . '/lang/de/system_status.php';
        $render = static fn (string $source, string $locale): string => audit_event_description(VIRTUSPHERE_AUDIT_EVENT_INTEGRATION_STATE, 'integration_source', $source, VIRTUSPHERE_AUDIT_RESULT_WARNING, ['old_state' => 'ok', 'new_state' => 'stale'], $locale);
        $upgraded = static fn (string $source, string $locale): string => audit_event_description(VIRTUSPHERE_AUDIT_EVENT_MECM_REPORTER_UPGRADED, 'integration_source', $source, VIRTUSPHERE_AUDIT_RESULT_RECOVERED, ['report_version' => 2], $locale);
        foreach (VIRTUSPHERE_INTEGRATION_SOURCES as $source) {
            $key = (string) integration_source_label_key($source);
            self::assertStringStartsWith('system_status.source_', $key, $source . ': no name');
            $name = (string) ($status[substr($key, strlen('system_status.'))] ?? '');
            self::assertNotSame('', $name, $key);
            self::assertSame('Integration ' . $name . ': Zustand in Ordnung, jetzt veraltet', $render($source, 'de'));
            self::assertSame('[maintenance-worker] integration ' . $source . ' state ok -> stale', $render($source, 'en'));
            self::assertSame($name, integration_source_label($source), 'the page and the log differ');
            self::assertSame('Melder ' . $name . ' von Legacy-Heartbeats auf V2-Ergebnismeldungen umgestellt', $upgraded($source, 'de'));
            self::assertSame('reporter ' . $source . ' switched from legacy heartbeats to V2 result reports', $upgraded($source, 'en'));
        }
        self::assertSame('Integration some-future-worker: Zustand in Ordnung, jetzt veraltet', $render('some-future-worker', 'de'), 'an unknown source stays visible');
        self::assertSame('Melder some-future-worker von Legacy-Heartbeats auf V2-Ergebnismeldungen umgestellt', $upgraded('some-future-worker', 'de'), 'an unknown source stays visible');
    }

    /** NF2: the process shape reads as words with its token; the stored sentence keeps the token alone. */
    public function testASupervisorSwitchNamesTheProcessShape(): void
    {
        $render = static fn (string $result, array $context, string $locale): string => audit_event_description(VIRTUSPHERE_AUDIT_EVENT_DEPLOY_SUPERVISOR_CONTRACT, 'system', null, $result, $context, $locale);
        $switched = ['previous_contract' => VIRTUSPHERE_SUPERVISOR_CONTRACT_WORKER, 'target_contract' => VIRTUSPHERE_SUPERVISOR_CONTRACT_SUPERVISOR];
        self::assertSame('Prozessform des Bereitstellungsdienstes umgestellt: vorher ein Prozess (worker_v1), jetzt überwachter Prozess (supervisor_v1)', $render(VIRTUSPHERE_AUDIT_RESULT_SUCCESS, $switched, 'de'));
        self::assertSame('switched the deploy process contract from worker_v1 to supervisor_v1', $render(VIRTUSPHERE_AUDIT_RESULT_SUCCESS, $switched, 'en'));
        $refused = ['target_contract' => VIRTUSPHERE_SUPERVISOR_CONTRACT_SUPERVISOR, 'blocker' => 'switch_not_drained'];
        self::assertSame('Umstellung der Prozessform des Bereitstellungsdienstes abgelehnt (Ziel: überwachter Prozess (supervisor_v1)): Aufträge laufen noch', $render(VIRTUSPHERE_AUDIT_RESULT_FAILURE, $refused, 'de'));
        self::assertStringContainsString('vorher unbekannt, jetzt future_v9', $render(VIRTUSPHERE_AUDIT_RESULT_SUCCESS, ['target_contract' => 'future_v9'], 'de'), 'an unknown contract stays visible');
    }

    public function testTheEnglishDefaultIsTheStoredSentence(): void
    {
        $case = $this->cases()[0];

        self::assertSame(
            audit_event_description($case['event'], $case['object_type'], $case['object_id'], $case['result'], $case['context']),
            $this->render($case, 'en'),
            'the writers rely on the default locale being English'
        );
    }

    public function testAnUnknownLocaleRendersTheDefaultLocale(): void
    {
        $case = $this->cases()[0];

        self::assertSame($this->render($case, 'de'), $this->render($case, 'fr'));
    }

    public function testACodeLabelIsLocalizedOnlyForAClosedWord(): void
    {
        self::assertSame('Konto ist gesperrt', audit_code_label('de', 'login_reason', 'account is locked'));
        self::assertSame('account is locked', audit_code_label('en', 'login_reason', 'account is locked'), 'English shows the stored word');
        self::assertSame('Konto ist gesperrt', audit_code_label('fr', 'login_reason', 'account is locked'), 'an unknown locale renders the default locale');
        self::assertSame('ESXi host unreachable: timeout', audit_code_label('de', 'deploy_reason', 'ESXi host unreachable: timeout'), 'free text shows as written');
        self::assertSame('legacy_word', audit_code_label('de', 'login_reason', 'legacy_word'), 'an unknown word shows as written');
        self::assertSame('account is locked', audit_code_label('de', 'no_such_field', 'account is locked'), 'the word is looked up in its own field only');
        self::assertSame('', audit_code_label('de', 'login_reason', ''));
        self::assertSame('code_login_reason_account_is_locked', audit_code_key('login_reason', 'account is locked'));
        self::assertSame('code_inventory_automation_reason_authentication_failure_save_the_credential_to_resume', audit_code_key('inventory_automation_reason', 'authentication failure; save the credential to resume'));
    }

    public function testTheGermanAndEnglishCatalogsHaveTheSameKeysAndPlaceholders(): void
    {
        $en = require dirname(__DIR__, 2) . '/lang/en/audit_log.php';
        $de = require dirname(__DIR__, 2) . '/lang/de/audit_log.php';

        $enKeys = array_keys($en);
        $deKeys = array_keys($de);
        sort($enKeys, SORT_STRING);
        sort($deKeys, SORT_STRING);
        self::assertSame($enKeys, $deKeys, 'the German and English key sets differ');
        foreach ($en as $key => $text) {
            self::assertSame(
                $this->placeholderWords((string) $text),
                $this->placeholderWords((string) $de[$key]),
                $key . ': the placeholders differ between DE and EN'
            );
        }
    }

    public function testEveryActionTokenTheCodeWritesHasALabelInBothLocales(): void
    {
        $en = require dirname(__DIR__, 2) . '/lang/en/audit_log.php';
        $de = require dirname(__DIR__, 2) . '/lang/de/audit_log.php';

        $tokens = $this->actionTokensWrittenByTheCode();
        self::assertNotEmpty($tokens, 'zero-match: the scan found no action tokens');
        foreach ($tokens as $token) {
            self::assertArrayHasKey('action_' . $token, $en, $token . ' has no English label');
            self::assertArrayHasKey('action_' . $token, $de, $token . ' has no German label');
            self::assertSame($token, $en['action_' . $token], $token . ': the English label is the token itself');
        }
    }

    /**
     * Every literal action token that a writer puts into an audit context: a quoted
     * value after 'action' =>, both arms of a ternary there, and the VM MECM action
     * constants. Derived from the sources, so a new writer cannot add a token that is
     * shown untranslated without this test failing.
     *
     * @return list<string>
     */
    private function actionTokensWrittenByTheCode(): array
    {
        $root = dirname(__DIR__, 2);
        $files = array_merge(
            glob($root . '/lib/*.php') ?: [],
            glob($root . '/lib/*/*.php') ?: [],
            glob($root . '/portal/*.php') ?: [],
            glob($root . '/*.php') ?: []
        );
        $tokens = [];
        foreach ($files as $file) {
            $source = (string) file_get_contents($file);
            preg_match_all("/'action' => '([a-z][a-z0-9_]*)'/", $source, $literal);
            preg_match_all("/'action' => [^?\\n]*\\?\\s*'([a-z][a-z0-9_]*)'\\s*:\\s*'([a-z][a-z0-9_]*)'/", $source, $ternary);
            preg_match_all("/const VIRTUSPHERE_VM_MECM_ACTION_[A-Z_]+ = '([a-z_]+)';/", $source, $constant);
            $tokens = [...$tokens, ...$literal[1], ...$ternary[1], ...$ternary[2], ...$constant[1]];
        }

        return array_values(array_unique($tokens));
    }
}
