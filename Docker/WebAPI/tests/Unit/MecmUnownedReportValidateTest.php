<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once __DIR__ . '/../../lib/mecm_unowned_report.php';

/**
 * reportUnownedMemberships V1 (TS1-K8, ADR-0034 Amendment 11): closed schema,
 * strict types, bounds and the rule that only a probed collection can be
 * reported without provenance. Bodies are decoded from JSON text, so a numeric
 * string or a float arrives exactly as the wire would deliver it.
 */
final class MecmUnownedReportValidateTest extends TestCase
{
    private const RUN = '0123456789abcdef0123456789abcdef';

    public function testAValidReportIsNormalizedUnchanged(): void
    {
        $result = mecm_unowned_report_validate($this->decode(
            '{"schema_version":1,"run_id":"' . self::RUN . '","entries":['
            . '{"vm_id":7,"rollout_revision":3,"probed":["VSO00001","VSM00001","100"],'
            . '"unowned":[{"collection_id":"VSO00001","collection_name":"Windows 11 – Basis","type":"os"},'
            . '{"type":"package","collection_name":"100","collection_id":"100"}]},'
            . '{"unowned":[],"probed":[],"rollout_revision":1,"vm_id":2147483647}]}'
        ));

        self::assertSame(['report' => [
            'schema_version' => 1,
            'run_id' => self::RUN,
            'entries' => [
                [
                    'vm_id' => 7,
                    'rollout_revision' => 3,
                    'probed' => ['VSO00001', 'VSM00001', '100'],
                    'unowned' => [
                        ['collection_id' => 'VSO00001', 'collection_name' => 'Windows 11 – Basis', 'type' => 'os'],
                        ['collection_id' => '100', 'collection_name' => '100', 'type' => 'package'],
                    ],
                ],
                ['vm_id' => 2147483647, 'rollout_revision' => 1, 'probed' => [], 'unowned' => []],
            ],
        ]], $result);
    }

    public function testAnEmptyReportIsValid(): void
    {
        $result = mecm_unowned_report_validate($this->decode('{"schema_version":1,"run_id":"' . self::RUN . '","entries":[]}'));

        self::assertSame([], $result['report']['entries'] ?? null);
    }

    public function testTheBoundsAreInclusive(): void
    {
        $probed = array_map(static fn (int $i): string => sprintf('VSP%05d', $i), range(1, VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_PROBED));
        $entries = [];
        for ($vm = 1; $vm <= VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_ENTRIES; $vm++) {
            $entries[] = ['vm_id' => $vm, 'rollout_revision' => 1, 'probed' => $vm === 1 ? $probed : [], 'unowned' => []];
        }
        $result = mecm_unowned_report_validate(['schema_version' => 1, 'run_id' => self::RUN, 'entries' => $entries]);

        self::assertArrayHasKey('report', $result);
        self::assertCount(VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_PROBED, $result['report']['entries'][0]['probed']);
    }

    /** @return iterable<string,array{0:string,1:string}> */
    public static function refusals(): iterable
    {
        $run = '"run_id":"' . self::RUN . '"';
        $top = static fn (string $entries): string => '{"schema_version":1,' . $run . ',"entries":[' . $entries . ']}';
        $entry = static fn (string $probed, string $unowned, string $head = '"vm_id":7,"rollout_revision":3'): string
            => '{' . $head . ',"probed":[' . $probed . '],"unowned":[' . $unowned . ']}';
        $rule = static fn (string $id = '"VSO00001"', string $name = '"OS-A"', string $type = '"os"'): string
            => '{"collection_id":' . $id . ',"collection_name":' . $name . ',"type":' . $type . '}';

        yield 'unknown top-level field' => ['{"schema_version":1,' . $run . ',"entries":[],"complete":true}', 'unknown_field'];
        yield 'list body' => ['[1,2,3]', 'unknown_field'];
        yield 'missing entries' => ['{"schema_version":1,' . $run . '}', 'missing_field'];
        yield 'schema 2' => ['{"schema_version":2,' . $run . ',"entries":[]}', 'unsupported_schema'];
        yield 'schema as string' => ['{"schema_version":"1",' . $run . ',"entries":[]}', 'unsupported_schema'];
        yield 'schema as float' => ['{"schema_version":1.0,' . $run . ',"entries":[]}', 'unsupported_schema'];
        yield 'run id upper case' => ['{"schema_version":1,"run_id":"' . strtoupper(self::RUN) . '","entries":[]}', 'invalid_run_id'];
        yield 'run id trailing newline' => ['{"schema_version":1,"run_id":"' . self::RUN . '\n","entries":[]}', 'invalid_run_id'];
        yield 'entries as object' => ['{"schema_version":1,' . $run . ',"entries":{"a":1}}', 'invalid_entries'];
        yield 'entry as list' => [$top('[7,3]'), 'invalid_entry'];
        yield 'entry with extra field' => [$top('{"vm_id":7,"rollout_revision":3,"probed":[],"unowned":[],"owned":[]}'), 'invalid_entry'];
        yield 'entry without unowned' => [$top('{"vm_id":7,"rollout_revision":3,"probed":[]}'), 'invalid_entry'];
        yield 'vm id as numeric string' => [$top($entry('', '', '"vm_id":"7","rollout_revision":3')), 'invalid_vm_id'];
        yield 'vm id zero' => [$top($entry('', '', '"vm_id":0,"rollout_revision":3')), 'invalid_vm_id'];
        yield 'vm id beyond INT' => [$top($entry('', '', '"vm_id":2147483648,"rollout_revision":3')), 'invalid_vm_id'];
        yield 'revision as numeric string' => [$top($entry('', '', '"vm_id":7,"rollout_revision":"3"')), 'invalid_rollout_revision'];
        yield 'revision as float' => [$top($entry('', '', '"vm_id":7,"rollout_revision":3.0')), 'invalid_rollout_revision'];
        yield 'revision zero' => [$top($entry('', '', '"vm_id":7,"rollout_revision":0')), 'invalid_rollout_revision'];
        yield 'one vm twice' => [$top($entry('', '') . ',' . $entry('', '')), 'duplicate_vm_id'];
        yield 'probed as object' => [$top('{"vm_id":7,"rollout_revision":3,"probed":{"a":"VSO00001"},"unowned":[]}'), 'invalid_probed'];
        yield 'probed id with blank' => [$top($entry('"VSO 0001"', '')), 'invalid_collection_id'];
        yield 'probed id as integer' => [$top($entry('100', '')), 'invalid_collection_id'];
        yield 'probed id too long' => [$top($entry('"' . str_repeat('A', 17) . '"', '')), 'invalid_collection_id'];
        yield 'probed id empty' => [$top($entry('""', '')), 'invalid_collection_id'];
        yield 'probed id twice' => [$top($entry('"VSO00001","VSO00001"', '')), 'duplicate_collection_id'];
        yield 'unowned as object' => [$top('{"vm_id":7,"rollout_revision":3,"probed":[],"unowned":{"a":1}}'), 'invalid_unowned'];
        yield 'rule as list' => [$top($entry('"VSO00001"', '["VSO00001","OS-A","os"]')), 'invalid_rule'];
        yield 'rule with extra field' => [$top($entry('"VSO00001"', '{"collection_id":"VSO00001","collection_name":"OS-A","type":"os","origin":"created"}')), 'invalid_rule'];
        yield 'rule id invalid' => [$top($entry('"VSO00001"', $rule('"VSO 0001"'))), 'invalid_collection_id'];
        yield 'rule name empty' => [$top($entry('"VSO00001"', $rule(name: '""'))), 'invalid_rule'];
        yield 'rule name untrimmed' => [$top($entry('"VSO00001"', $rule(name: '" OS-A"'))), 'invalid_rule'];
        yield 'rule name with control character' => [$top($entry('"VSO00001"', $rule(name: '"OS\u0007A"'))), 'invalid_rule'];
        yield 'rule name too long' => [$top($entry('"VSO00001"', $rule(name: '"' . str_repeat('ä', 256) . '"'))), 'invalid_rule'];
        yield 'rule name as integer' => [$top($entry('"VSO00001"', $rule(name: '100'))), 'invalid_rule'];
        yield 'rule type unknown' => [$top($entry('"VSO00001"', $rule(type: '"driver"'))), 'invalid_rule'];
        yield 'rule type other case' => [$top($entry('"VSO00001"', $rule(type: '"OS"'))), 'invalid_rule'];
        yield 'rule outside probed' => [$top($entry('"VSM00001"', $rule())), 'unowned_not_probed'];
        yield 'rule in other spelling than probed' => [$top($entry('"vso00001"', $rule())), 'unowned_not_probed'];
        yield 'rule twice' => [$top($entry('"VSO00001"', $rule() . ',' . $rule())), 'duplicate_collection_id'];
    }

    #[DataProvider('refusals')]
    public function testARefusalNamesItsClosedToken(string $json, string $token): void
    {
        self::assertSame(['error' => $token, 'status' => 400], mecm_unowned_report_validate($this->decode($json)));
    }

    public function testTheCountBoundsRefuse(): void
    {
        $entries = [];
        for ($vm = 1; $vm <= VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_ENTRIES + 1; $vm++) {
            $entries[] = ['vm_id' => $vm, 'rollout_revision' => 1, 'probed' => [], 'unowned' => []];
        }
        self::assertSame('too_many_entries', mecm_unowned_report_validate(['schema_version' => 1, 'run_id' => self::RUN, 'entries' => $entries])['error'] ?? null);

        $probed = array_map(static fn (int $i): string => sprintf('VSP%05d', $i), range(1, VIRTUSPHERE_MECM_UNOWNED_REPORT_MAX_PROBED + 1));
        $entry = ['vm_id' => 1, 'rollout_revision' => 1, 'probed' => $probed, 'unowned' => []];
        self::assertSame('too_many_probed', mecm_unowned_report_validate(['schema_version' => 1, 'run_id' => self::RUN, 'entries' => [$entry]])['error'] ?? null);
    }

    /** Every closed token is reachable, and nothing outside the list is ever answered. */
    public function testTheRefusalCasesCoverExactlyTheClosedTokens(): void
    {
        $tokens = array_map(static fn (array $case): string => $case[1], iterator_to_array(self::refusals()));
        $tokens[] = 'too_many_entries';
        $tokens[] = 'too_many_probed';

        $covered = array_values(array_unique($tokens));
        sort($covered);
        $closed = VIRTUSPHERE_MECM_UNOWNED_REPORT_ERRORS;
        sort($closed);
        self::assertSame($closed, $covered);
    }

    /** @return array<mixed> */
    private function decode(string $json): array
    {
        $data = json_decode($json, true, 32, JSON_THROW_ON_ERROR);
        self::assertIsArray($data);

        return $data;
    }
}
