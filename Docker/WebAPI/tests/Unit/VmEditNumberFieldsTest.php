<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once dirname(__DIR__, 2) . '/lib/request.php';
require_once dirname(__DIR__, 2) . '/lib/vm_edit_form.php';
require_once dirname(__DIR__, 2) . '/lib/repo/vms.php';

/**
 * NF1: the VM editor refuses a number it cannot read. An emptied disk size was
 * saved as 1 GB and an unreadable autostart delay as "inherit", both without a
 * word; the form sends with formnovalidate, so the browser stops neither.
 */
final class VmEditNumberFieldsTest extends TestCase
{
    private const DISK = ['disk_name' => '', 'disk_size' => '60', 'disk_type' => 'thin'];

    private const POST = [
        'vm_ram' => '4096', 'vm_ram_unit' => 'mb', 'vm_cpu' => '2',
        'autostart_start_delay' => '', 'autostart_stop_delay' => '',
        'disks' => [self::DISK],
    ];

    /** @return array<string, string> */
    private static function errors(callable $read): array
    {
        try {
            $read();
        } catch (ValidationException $exception) {
            return $exception->errors();
        }

        return [];
    }

    /** @return iterable<string, array{string, string}> size and the catalog key of the refusal */
    public static function unreadableSizes(): iterable
    {
        yield 'empty' => ['', 'validate.required'];
        yield 'blank' => ['  ', 'validate.required'];
        yield 'with a unit' => ['50 GB', 'validate.integer'];
        yield 'a fraction' => ['0.5', 'validate.integer'];
        yield 'zero' => ['0', 'validate.range'];
        yield 'negative' => ['-5', 'validate.range'];
        yield 'too large' => [(string) (VIRTUSPHERE_VM_LIMITS['disk_size_gb_max'] + 1), 'validate.range'];
    }

    #[DataProvider('unreadableSizes')]
    public function testAnUnreadableDiskSizeIsRefusedAtItsField(string $size, string $key): void
    {
        $expected = validator_text($key, match ($key) {
            'validate.required' => ':field is required.',
            'validate.integer' => ':field must be an integer.',
            default => ':field must be between :min and :max.',
        }, [
            'field' => validator_label('disk_size', 'Disk size'),
            'min' => VIRTUSPHERE_VM_LIMITS['disk_size_gb_min'],
            'max' => VIRTUSPHERE_VM_LIMITS['disk_size_gb_max'],
        ]);

        self::assertSame(
            ['disks.0.disk_size' => $expected],
            self::errors(static fn () => vm_parse_disks([['disk_size' => $size] + self::DISK]))
        );
        // A named data disk behind a good system disk: the position follows the row.
        self::assertSame(
            ['disks.1.disk_size' => $expected],
            self::errors(static fn () => vm_parse_disks([self::DISK, ['disk_name' => 'Daten', 'disk_size' => $size, 'disk_type' => 'thin']]))
        );
    }

    public function testEveryUnreadableDiskSizeIsNamedAndTheFirstRowIsNeverDropped(): void
    {
        $errors = self::errors(static fn () => vm_parse_disks([
            ['disk_size' => ''] + self::DISK,
            ['disk_name' => 'Daten', 'disk_size' => 'x', 'disk_type' => 'thin'],
        ]));

        self::assertSame(['disks.0.disk_size', 'disks.1.disk_size'], array_keys($errors));
    }

    public function testAnEmptyRowBehindTheFirstIsStillDropped(): void
    {
        $parsed = vm_parse_disks([self::DISK, ['disk_name' => '', 'disk_size' => '', 'disk_type' => 'thin']]);

        self::assertSame([['disk_name' => '', 'disk_size' => 60, 'disk_type' => 'thin']], $parsed);
        self::assertSame(vm_default_disks(), vm_parse_disks([]), 'no rows at all keep the default disk');
    }

    /** @return iterable<string, array{string}> */
    public static function unreadableDelays(): iterable
    {
        yield 'text' => ['abc'];
        yield 'with a unit' => ['30 s'];
        yield 'a fraction' => ['1.5'];
        yield 'negative' => ['-5'];
        yield 'too large' => [(string) (VIRTUSPHERE_AUTOSTART_DELAY_MAX + 1)];
    }

    #[DataProvider('unreadableDelays')]
    public function testAnUnreadableDelayIsRefusedAndStaysAsTyped(string $delay): void
    {
        foreach (['autostart_start_delay', 'autostart_stop_delay'] as $field) {
            $errors = self::errors(static fn () => vm_edit_submitted_values([$field => $delay] + self::POST));
            self::assertSame([$field], array_keys($errors));
            self::assertSame($delay, vm_edit_delay_input_value([$field => $delay], $field));
        }
    }

    public function testAnEmptyDelayInheritsAndAReadableOneIsShown(): void
    {
        self::assertSame([], self::errors(static fn () => vm_edit_submitted_values(self::POST)));
        self::assertSame('', vm_edit_submitted_values(self::POST)['autostart_start_delay']);

        $field = 'autostart_start_delay';
        self::assertSame('', vm_edit_delay_input_value([], $field));
        self::assertSame('', vm_edit_delay_input_value([$field => ''], $field));
        self::assertSame('', vm_edit_delay_input_value([$field => VIRTUSPHERE_AUTOSTART_DELAY_INHERIT], $field));
        self::assertSame('0', vm_edit_delay_input_value([$field => '0'], $field));
        self::assertSame('120', vm_edit_delay_input_value([$field => 120], $field));
    }

    public function testEveryUnreadableNumberIsRefusedTogether(): void
    {
        $post = ['vm_ram' => '', 'vm_cpu' => '', 'autostart_stop_delay' => 'x', 'disks' => [['disk_size' => ''] + self::DISK]] + self::POST;

        self::assertSame(
            ['vm_ram', 'vm_cpu', 'autostart_stop_delay', 'disks.0.disk_size'],
            array_keys(self::errors(static fn () => vm_edit_submitted_values($post)))
        );
        // The comparison of a conflict reads the same POST and keeps what was typed.
        self::assertSame('x', vm_edit_submitted_values($post, false)['autostart_stop_delay']);
    }

    public function testASingleRefusalSpeaksForItself(): void
    {
        try {
            vm_edit_submitted_values(['vm_cpu' => ''] + self::POST);
            self::fail('an empty CPU field must be refused');
        } catch (ValidationException $exception) {
            self::assertSame(__t('validate.required', ['field' => __t('vm_edit.label_cpu')]), $exception->getMessage());
        }
    }

    public function testTheDiskRowShowsItsErrorAtTheSizeField(): void
    {
        ob_start();
        render_disk_row(['disk_name' => '', 'disk_size' => '50 GB', 'disk_type' => 'thin'], 0, true, false, 'wrong size');
        $html = (string) ob_get_clean();

        self::assertMatchesRegularExpression('/<input name="disks\[0\]\[disk_size\]"[^>]* aria-invalid="true"[^>]* value="50 GB"/', $html);
        self::assertStringContainsString('wrong size', $html);
        self::assertStringContainsString('inputmode="numeric"', $html);
        self::assertStringNotContainsString('type="number"', $html);
    }
}
