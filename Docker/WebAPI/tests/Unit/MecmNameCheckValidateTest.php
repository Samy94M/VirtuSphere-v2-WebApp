<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/mecm_name_check.php';

/**
 * AW4: the closed V1 schema of `mecm_report.php?action=reportNameCheck`. Every
 * refusal is 400 with one token of VIRTUSPHERE_MECM_NAME_CHECK_ERRORS; a valid
 * report comes back normalised.
 */
final class MecmNameCheckValidateTest extends TestCase
{
    private const RUN = '0123456789abcdef0123456789abcdef';

    public function testAValidReportComesBackNormalised(): void
    {
        $result = mecm_name_check_validate($this->report([
            $this->hit(12, 3, 'Backup-12345', 1, [[16777001, false]]),
            $this->hit(13, 1, 'FILES-1', 7, [[16777002, true], [16777003, true], [16777004, false], [16777005, true], [4294967295, true]]),
        ]));

        self::assertArrayHasKey('report', $result);
        self::assertSame(self::RUN, $result['report']['run_id']);
        self::assertTrue($result['report']['complete']);
        self::assertSame(12, $result['report']['hits'][0]['vm_id']);
        self::assertSame('Backup-12345', $result['report']['hits'][0]['vm_hostname']);
        self::assertSame([['resource_id' => 16777001, 'has_mac' => false]], $result['report']['hits'][0]['devices']);
        self::assertSame(7, $result['report']['hits'][1]['device_count']);
        self::assertCount(5, $result['report']['hits'][1]['devices']);
    }

    public function testAnEmptyCompleteReportIsValid(): void
    {
        self::assertSame([], mecm_name_check_validate($this->report([]))['report']['hits'] ?? null);
    }

    /** @return iterable<string, array{0: array<string,mixed>, 1: string}> */
    public static function refusals(): iterable
    {
        $base = ['schema_version' => 1, 'run_id' => self::RUN, 'complete' => true, 'hits' => []];
        $hit = ['vm_id' => 12, 'rollout_revision' => 3, 'vm_hostname' => 'Backup-12345', 'device_count' => 1, 'devices' => [['resource_id' => 16777001, 'has_mac' => false]]];
        $with = static fn (array $hits): array => ['hits' => $hits] + $base;
        $hitWith = static fn (array $change): array => $with([array_replace($hit, $change)]);

        yield 'unknown top-level field' => [$base + ['extra' => 1], 'unknown_field'];
        yield 'missing hits' => [array_diff_key($base, ['hits' => true]), 'missing_field'];
        yield 'schema 2' => [['schema_version' => 2] + $base, 'unsupported_schema'];
        yield 'schema as string' => [['schema_version' => '1'] + $base, 'unsupported_schema'];
        yield 'short run id' => [['run_id' => 'abc'] + $base, 'invalid_run_id'];
        yield 'complete as int' => [['complete' => 1] + $base, 'invalid_complete'];
        yield 'hits as object' => [$with(['a' => $hit]), 'invalid_hits'];
        yield 'too many hits' => [$with(array_map(static fn (int $i): array => ['vm_id' => $i] + $hit, range(1, VIRTUSPHERE_MECM_NAME_CHECK_MAX_ENTRIES + 1))), 'too_many_hits'];
        yield 'hit as list' => [$with([[12, 3]]), 'invalid_hit'];
        yield 'hit with extra field' => [$with([$hit + ['name' => 'X']]), 'invalid_hit'];
        yield 'vm id as string' => [$hitWith(['vm_id' => '12']), 'invalid_vm_id'];
        yield 'vm id zero' => [$hitWith(['vm_id' => 0]), 'invalid_vm_id'];
        yield 'revision zero' => [$hitWith(['rollout_revision' => 0]), 'invalid_rollout_revision'];
        yield 'hostname with dot' => [$hitWith(['vm_hostname' => 'host.local']), 'invalid_vm_hostname'];
        yield 'hostname too long' => [$hitWith(['vm_hostname' => 'ABCDEFGHIJKLMNOP']), 'invalid_vm_hostname'];
        yield 'hostname with spaces' => [$hitWith(['vm_hostname' => ' Backup-12345']), 'invalid_vm_hostname'];
        yield 'device count zero' => [$hitWith(['device_count' => 0]), 'invalid_device_count'];
        yield 'device count as string' => [$hitWith(['device_count' => '1']), 'invalid_device_count'];
        yield 'fewer devices than counted' => [$hitWith(['device_count' => 2]), 'invalid_devices'];
        yield 'more devices than counted' => [$hitWith(['devices' => [['resource_id' => 1, 'has_mac' => true], ['resource_id' => 2, 'has_mac' => true]]]), 'invalid_devices'];
        yield 'six devices for six' => [$hitWith(['device_count' => 6, 'devices' => array_map(static fn (int $i): array => ['resource_id' => $i, 'has_mac' => true], range(1, 6))]), 'invalid_devices'];
        yield 'resource id too big' => [$hitWith(['devices' => [['resource_id' => 4294967296, 'has_mac' => true]]]), 'invalid_device'];
        yield 'resource id as string' => [$hitWith(['devices' => [['resource_id' => '16777001', 'has_mac' => true]]]), 'invalid_device'];
        yield 'has_mac as int' => [$hitWith(['devices' => [['resource_id' => 16777001, 'has_mac' => 1]]]), 'invalid_device'];
        yield 'device with a name' => [$hitWith(['devices' => [['resource_id' => 16777001, 'has_mac' => true, 'name' => 'X']]]), 'invalid_device'];
        yield 'same device twice' => [$hitWith(['device_count' => 2, 'devices' => [['resource_id' => 7, 'has_mac' => true], ['resource_id' => 7, 'has_mac' => false]]]), 'duplicate_resource_id'];
        yield 'same vm twice' => [$with([$hit, $hit]), 'duplicate_vm_id'];
    }

    /** @param array<string,mixed> $data */
    #[DataProvider('refusals')]
    public function testEachRefusalHasItsClosedToken(array $data, string $token): void
    {
        self::assertContains($token, VIRTUSPHERE_MECM_NAME_CHECK_ERRORS);
        self::assertSame(['error' => $token, 'status' => 400], mecm_name_check_validate($data));
    }

    public function testEveryTokenIsReachable(): void
    {
        $used = array_values(array_unique(array_map(static fn (array $case): string => $case[1], iterator_to_array(self::refusals()))));
        sort($used);
        $declared = VIRTUSPHERE_MECM_NAME_CHECK_ERRORS;
        sort($declared);

        self::assertSame($declared, $used);
    }

    /**
     * @param list<array<string,mixed>> $hits
     * @return array<string,mixed>
     */
    private function report(array $hits): array
    {
        return ['schema_version' => 1, 'run_id' => self::RUN, 'complete' => true, 'hits' => $hits];
    }

    /**
     * @param list<array{0:int,1:bool}> $devices
     * @return array<string,mixed>
     */
    private function hit(int $vmId, int $revision, string $hostname, int $count, array $devices): array
    {
        return [
            'vm_id' => $vmId,
            'rollout_revision' => $revision,
            'vm_hostname' => $hostname,
            'device_count' => $count,
            'devices' => array_map(static fn (array $d): array => ['resource_id' => $d[0], 'has_mac' => $d[1]], $devices),
        ];
    }
}
