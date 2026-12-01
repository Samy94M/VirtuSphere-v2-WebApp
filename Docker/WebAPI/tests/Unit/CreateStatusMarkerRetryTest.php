<?php

declare(strict_types=1);

namespace {
    use CreateStatusMarkerRetryProbe\Probe;
    use PHPUnit\Framework\Attributes\DataProvider;
    use PHPUnit\Framework\TestCase;

    require_once dirname(__DIR__, 2) . '/lib/deploy_worker_create.php';
    require_once dirname(__DIR__, 2) . '/lib/deploy_log_severity.php';

    /**
     * AU4: a Status call that ends without a usable marker asks the same async
     * job id again, up to VIRTUSPHERE_CREATE_STATUS_MAX_RETRIES times, before
     * the unit becomes uncertain.
     *
     * The poll loop, the control call, the marker protocol, the terminal write
     * decision and the success path run as unchanged product function bodies;
     * spies stand at the SSH, database and sleep boundary (the
     * CreateHostIdentityRejection pattern). Every poll is one scripted remote
     * answer, so a call the script does not name fails the test.
     */
    final class CreateStatusMarkerRetryTest extends TestCase
    {
        private const JID = '1234.5';

        protected function setUp(): void
        {
            static $loaded = false;
            if (!$loaded) {
                $code = 'namespace CreateStatusMarkerRetryProbe; use \\SshHostIdentityRejected; use \\RuntimeException; use \\CreateMarkerProtocolException; use \\DeployWorkerStepTrace;';
                foreach (['poll_unit', 'control_call', 'finish_unit', 'terminate_unit', 'remaining_seconds'] as $suffix) {
                    $reflection = new ReflectionFunction('deploy_worker_create_' . $suffix);
                    $path = $reflection->getFileName();
                    self::assertIsString($path);
                    $lines = file($path);
                    self::assertIsArray($lines);
                    $code .= implode('', array_slice($lines, $reflection->getStartLine() - 1, $reflection->getEndLine() - $reflection->getStartLine() + 1));
                }
                eval($code);
                $loaded = true;
            }
            Probe::reset();
        }

        public function testOneAnswerWithoutAMarkerThenSuccessIsTheNormalSuccess(): void
        {
            Probe::$answers = [self::broken('503 Service Unavailable'), self::succeeded()];

            self::assertSame(['stop' => false, 'reason' => null], $this->poll());
            self::assertSame([['moid' => '42', 'instance_uuid' => 'fixture-uuid', 'changed' => true]], Probe::$commits);
            self::assertSame([], Probe::$transitions, 'nothing became uncertain on the way');
            self::assertSame([5], Probe::$sleeps);
            self::assertSame(1, Probe::$cleanups);
            // The line names the cause of the broken call, and only then the
            // success follows.
            self::assertCount(2, Probe::$logs);
            self::assertSame(
                '[1/2] POLL create VM-1 status without a usable marker; asking the same async job id again, retry 1 of 3 in 5 s: '
                . 'The control call produced no create marker. (control call exit code 2)'
                . ' Cause: TASK [Live-Inventar lesen] fatal: [localhost]: FAILED!: Module failed: 503 Service Unavailable',
                Probe::$logs[0]
            );
            self::assertSame('[1/2] DONE create VM-1 created', Probe::$logs[1]);
        }

        public function testEveryRetryAsksTheSameJobIdOverTheReadOnlyStatusPlaybook(): void
        {
            Probe::$answers = [self::broken('one'), self::broken('two'), self::broken('three'), self::succeeded()];

            self::assertSame(['stop' => false, 'reason' => null], $this->poll());
            self::assertCount(4, Probe::$commands);
            self::assertCount(1, array_unique(Probe::$commands), 'a retry is the same control call, byte for byte');
            self::assertStringContainsString("ansible-playbook '" . VIRTUSPHERE_CREATE_PLAYBOOK_STATUS . "'", Probe::$commands[0]);
            self::assertStringContainsString('"vs_async_jid":"' . self::JID . '"', Probe::$commands[0]);
            self::assertSame(VIRTUSPHERE_CREATE_RETRY_PAUSES_SECONDS, Probe::$sleeps);
        }

        public function testNoMarkerUpToTheLimitIsUncertainWithTheLastCause(): void
        {
            Probe::$answers = [self::broken('one'), self::broken('two'), self::broken('three'), self::broken('the last one')];

            self::assertSame(['stop' => true, 'reason' => 'protocol_error'], $this->poll());
            self::assertCount(VIRTUSPHERE_CREATE_STATUS_MAX_RETRIES + 1, Probe::$commands);
            self::assertSame(VIRTUSPHERE_CREATE_RETRY_PAUSES_SECONDS, Probe::$sleeps, 'no pause after the last call');
            self::assertCount(1, Probe::$transitions);
            self::assertSame(['from' => 'running', 'to' => 'uncertain', 'code' => 'protocol_error'], array_slice(Probe::$transitions[0], 0, 3));
            self::assertStringStartsWith('The status of this VM could not be read: The control call produced no create marker.', Probe::$transitions[0]['detail']);
            self::assertStringEndsWith('Module failed: the last one', Probe::$transitions[0]['detail']);
            self::assertSame(0, Probe::$cleanups, 'the async state of an uncertain unit is the only evidence');
            $polls = array_values(array_filter(Probe::$logs, static fn (string $line): bool => str_contains($line, ' POLL ')));
            self::assertCount(VIRTUSPHERE_CREATE_STATUS_MAX_RETRIES, $polls);
            foreach (['one', 'two', 'three'] as $index => $cause) {
                self::assertStringContainsString('retry ' . ($index + 1) . ' of 3 in ' . VIRTUSPHERE_CREATE_RETRY_PAUSES_SECONDS[$index] . ' s: ', $polls[$index]);
                self::assertStringEndsWith('Module failed: ' . $cause, $polls[$index]);
            }
            self::assertStringContainsString(' HOLD create VM-1 protocol_error: ', Probe::$logs[3]);
        }

        public function testAnAnswerWithAMarkerStartsTheCountAgain(): void
        {
            $broken = self::broken('503 Service Unavailable');
            Probe::$answers = [$broken, $broken, $broken, self::running(), $broken, $broken, $broken, self::succeeded()];

            self::assertSame(['stop' => false, 'reason' => null], $this->poll());
            self::assertSame(
                [...VIRTUSPHERE_CREATE_RETRY_PAUSES_SECONDS, VIRTUSPHERE_CREATE_POLL_INTERVAL_SECONDS, ...VIRTUSPHERE_CREATE_RETRY_PAUSES_SECONDS],
                Probe::$sleeps
            );
        }

        public function testATransportLossNeitherCountsNorStartsTheCountAgain(): void
        {
            $broken = self::broken('503 Service Unavailable');
            Probe::$answers = [$broken, $broken, 'transport', $broken, 'transport', $broken];

            self::assertSame(['stop' => true, 'reason' => 'protocol_error'], $this->poll());
            self::assertSame([5, 15, VIRTUSPHERE_CREATE_TRANSPORT_BACKOFF_MIN_SECONDS, 45, VIRTUSPHERE_CREATE_TRANSPORT_BACKOFF_MIN_SECONDS], Probe::$sleeps);
        }

        public function testABudgetSpentDuringTheRetryIsAJobTimeout(): void
        {
            Probe::$answers = [self::broken('503 Service Unavailable')];
            Probe::$clock += deploy_create_total_budget_seconds() - VIRTUSPHERE_CREATE_RETRY_PAUSES_SECONDS[0];

            self::assertSame(['stop' => true, 'reason' => 'job_timeout'], $this->poll());
            self::assertCount(1, Probe::$commands, 'no call after the budget');
            self::assertSame(['from' => 'running', 'to' => 'uncertain', 'code' => 'job_timeout'], array_slice(Probe::$transitions[0], 0, 3));
        }

        public function testACancelDuringTheRetryObservesTheVmToItsEnd(): void
        {
            Probe::$ownerships = ['ours', 'cancelling', 'cancelling'];
            Probe::$answers = [self::broken('one'), self::broken('two'), self::succeeded()];

            self::assertSame(['stop' => true, 'reason' => 'cancelled'], $this->poll());
            self::assertCount(1, Probe::$commits, 'the outcome is stored before the stop is honoured');
            self::assertSame([], Probe::$transitions);
            self::assertCount(1, array_filter(Probe::$logs, static fn (string $line): bool => str_contains($line, 'cancel requested; this VM is observed to its end')));
        }

        public function testACancelledRetryThatNeverAnswersStaysUncertain(): void
        {
            Probe::$ownerships = ['ours', 'cancelling', 'cancelling', 'cancelling'];
            Probe::$answers = [self::broken('one'), self::broken('two'), self::broken('three'), self::broken('four')];

            self::assertSame(['stop' => true, 'reason' => 'protocol_error'], $this->poll());
            self::assertSame('uncertain', Probe::$transitions[0]['to']);
        }

        public function testALostJobEndsTheRetryWithoutAVerdict(): void
        {
            Probe::$ownerships = ['ours', 'lost'];
            Probe::$answers = [self::broken('one')];

            self::assertSame(['stop' => true, 'reason' => 'ownership_lost'], $this->poll());
            self::assertCount(1, Probe::$commands);
            self::assertSame([], Probe::$transitions);
        }

        public function testOwnershipLostInTheDatabaseOutageStopsBeforeTheRetry(): void
        {
            Probe::$lostOnSettle = true;
            Probe::$answers = [self::broken('one')];

            self::assertSame(['stop' => true, 'reason' => 'ownership_lost'], $this->poll());
            self::assertCount(1, Probe::$commands);
            self::assertSame([], Probe::$sleeps);
            self::assertSame([], Probe::$logs);
            self::assertSame([], Probe::$transitions);
        }

        public function testTheCauseIsRedactedAndStillReadsAsAnErrorLine(): void
        {
            $broken = self::broken('token fixture-secret refused');
            Probe::$answers = [$broken, $broken, $broken, $broken];

            $this->poll();
            $stored = [...Probe::$logs, Probe::$transitions[0]['detail']];
            self::assertCount(5, $stored);
            foreach ($stored as $text) {
                self::assertStringContainsString('Cause: TASK [Live-Inventar lesen]', $text);
                self::assertStringNotContainsString('fixture-secret', $text);
            }
            // Deliberate: the retry line quotes the host's failure, so the
            // "errors only" filter shows it next to the Ansible line it repeats.
            self::assertSame(VIRTUSPHERE_DEPLOY_LOG_SEVERITY_FATAL, deploy_log_line_severity(Probe::$logs[0]));
        }

        #[DataProvider('rejectedCodes')]
        public function testARejectedMarkerIsNeverAskedAgain(string $code): void
        {
            Probe::$answers = [self::marker([
                'event' => 'rejected', 'portal_vm_id' => 101, 'vm_name' => 'VM-1', 'error_code' => $code, 'error' => 'fixture finding',
            ])];

            self::assertSame(['stop' => true, 'reason' => $code], $this->poll());
            self::assertCount(1, Probe::$commands);
            self::assertSame([], Probe::$sleeps);
            self::assertSame(['from' => 'running', 'to' => 'uncertain', 'code' => $code], array_slice(Probe::$transitions[0], 0, 3));
        }

        /** @return iterable<string, array{string}> the codes createVMStatus writes into a rejected marker */
        public static function rejectedCodes(): iterable
        {
            $playbook = (string) file_get_contents(dirname(__DIR__, 4) . '/Ansible/' . VIRTUSPHERE_CREATE_PLAYBOOK_STATUS);
            preg_match_all("/'error_code':(.*)/", $playbook, $lines);
            preg_match_all("/'([a-z_]+)'/", implode("\n", $lines[1]), $codes);
            // An `error_code` expression also compares states; only a closed
            // code is one of the values it can write.
            foreach (array_unique(array_intersect($codes[1], VIRTUSPHERE_CREATE_ERROR_CODES)) as $code) {
                yield $code => [$code];
            }
        }

        public function testADeniedHostIdentityDuringTheRetryIsNotAskedAgain(): void
        {
            Probe::$answers = [self::broken('one'), 'host'];

            self::assertSame(['stop' => true, 'reason' => 'host_identity_rejected'], $this->poll());
            self::assertCount(2, Probe::$commands);
            self::assertSame('uncertain', Probe::$transitions[0]['to']);
        }

        /** @return array{stop:bool,reason:?string} */
        private function poll(): array
        {
            $poll = self::loaded('CreateStatusMarkerRetryProbe\\deploy_worker_create_poll_unit');
            $verdict = $poll(
                new \CreateStatusMarkerRetryProbe\DeployWorkerDbChannel(),
                ['id' => 7],
                ['worker_id' => 'fixture', 'lock_token' => str_repeat('a', 32), 'worker_epoch' => 1],
                ['job_id' => 7, 'vm_id' => 101, 'vm_name' => 'VM-1', 'position' => 1, 'total' => 2, 'attempt' => 1,
                    'status' => 'running', 'existed_before' => 0, 'async_jid' => self::JID],
                ['credential' => [], 'secret' => 'fixture', 'secrets' => ['fixture-secret'], 'remote_dir' => '/tmp/fixture-job',
                    'create_started_at' => gmdate('Y-m-d H:i:s', Probe::START), 'options' => []]
            );
            self::assertSame([], Probe::$answers, 'every scripted answer was asked for');

            return $verdict;
        }

        private static function loaded(string $name): Closure
        {
            if (!is_callable($name)) {
                self::fail('The reflected product function is not loaded: ' . $name);
            }

            return Closure::fromCallable($name);
        }

        /** What a Status call prints when its one identity read fails: no marker. */
        private static function broken(string $message): string
        {
            return "TASK [Live-Inventar lesen] ***\n"
                . '[ERROR]: Task failed: Module failed: ' . $message . "\n"
                . 'fatal: [localhost]: FAILED! => {"changed": false, "msg": "' . $message . "\"}\n"
                . "PLAY RECAP ***\n";
        }

        private static function running(): string
        {
            return self::marker(['event' => 'running', 'portal_vm_id' => 101, 'async_jid' => self::JID]);
        }

        private static function succeeded(): string
        {
            return self::marker([
                'event' => 'succeeded', 'portal_vm_id' => 101, 'vm_name' => 'VM-1', 'async_jid' => self::JID,
                'changed' => true, 'moid' => '42', 'instance_uuid' => 'fixture-uuid', 'power_state' => 'poweredOff',
            ]);
        }

        /** @param array<string, mixed> $payload */
        private static function marker(array $payload): string
        {
            return VIRTUSPHERE_CREATE_MARKER_PREFIX . ' v' . VIRTUSPHERE_CREATE_PROTOCOL_VERSION . ' '
                . rtrim(strtr(base64_encode(json_encode($payload, JSON_THROW_ON_ERROR)), '+/', '-_'), '=') . "\n";
        }
    }
}

namespace CreateStatusMarkerRetryProbe {
    final class Probe
    {
        public const START = 1_800_000_000;
        public static int $clock = self::START;
        /** @var list<string> remote output per call; 'transport' and 'host' throw */
        public static array $answers = [];
        /** @var list<string> one per loop round, 'ours' once the list is used up */
        public static array $ownerships = [];
        /** @var list<string> */
        public static array $commands = [];
        /** @var list<int> */
        public static array $sleeps = [];
        /** @var list<string> */
        public static array $logs = [];
        /** @var list<array{from:string,to:string,code:string,detail:string}> */
        public static array $transitions = [];
        /** @var list<array{moid:string,instance_uuid:string,changed:bool}> */
        public static array $commits = [];
        public static int $cleanups = 0;
        /** the recovered channel finds the job taken over */
        public static bool $lostOnSettle = false;
        public static bool $settled = false;

        public static function reset(): void
        {
            self::$clock = self::START;
            self::$answers = self::$ownerships = self::$commands = self::$sleeps = self::$logs = self::$transitions = self::$commits = [];
            self::$cleanups = 0;
            self::$lostOnSettle = self::$settled = false;
        }
    }

    final class DeployWorkerDbChannel
    {
        public function connection(): \stdClass { return new \stdClass(); }
        public function tick(): void { }
        public function log(string $type, string $message): void { Probe::$logs[] = $message; }
        public function hasLostOwnership(): bool { return Probe::$settled && Probe::$lostOnSettle; }
        public function redact(string $text): string { return $text; }
    }

    function time(): int { return Probe::$clock; }
    function ssh_execute_command(array $credential, string $secret, string $command, callable $onChunk, ...$rest): int
    {
        Probe::$commands[] = $command;
        $answer = array_shift(Probe::$answers);
        if ($answer === null) {
            throw new \LogicException('The worker asked once more than the script answers.');
        }
        if ($answer === 'transport') {
            throw new \RuntimeException('fixture transport lost');
        }
        if ($answer === 'host') {
            throw new \SshHostIdentityRejected('mismatch');
        }
        $onChunk($answer);

        return str_starts_with($answer, VIRTUSPHERE_CREATE_MARKER_PREFIX) ? 0 : 2;
    }
    function deploy_worker_log_stream_chunk($channel, string $stream, string &$buffer, string $chunk, ?callable $onLine = null): void
    {
        foreach (explode("\n", $chunk) as $line) {
            if ($line !== '' && $onLine !== null) {
                $onLine($line);
            }
        }
    }
    function deploy_worker_log_stream_flush(...$args): void { }
    function deploy_worker_settle_db_channel(...$args): void { Probe::$settled = true; }
    function deploy_worker_create_ownership(...$args): string { return array_shift(Probe::$ownerships) ?? 'ours'; }
    function deploy_worker_create_sleep($channel, array $context, int $seconds): void
    {
        Probe::$sleeps[] = $seconds;
        Probe::$clock += $seconds;
    }
    function deploy_worker_create_cleanup_async(...$args): void { ++Probe::$cleanups; }
    function repo_deploy_create_touch_running(...$args): bool { return true; }
    function repo_deploy_create_commit_success($db, int $jobId, int $position, bool $existedBefore, bool $changed, string $moid, string $uuid, array $fence): array
    {
        Probe::$commits[] = ['moid' => $moid, 'instance_uuid' => $uuid, 'changed' => $changed];

        return ['committed' => true, 'replayed' => false, 'outcome' => 'created', 'error_code' => null];
    }
    function repo_deploy_create_transition($db, int $jobId, int $position, string $from, string $to, array $fields, array $fence): bool
    {
        Probe::$transitions[] = ['from' => $from, 'to' => $to, 'code' => (string) $fields['error_code'], 'detail' => (string) $fields['error_detail']];

        return true;
    }
}
