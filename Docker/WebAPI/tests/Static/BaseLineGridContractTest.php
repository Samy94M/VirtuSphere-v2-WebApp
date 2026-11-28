<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

/**
 * SY3-c (PORTAL-B): the body line is a whole pixel. 15px x 1.45 was 21.75px, so
 * any block of body lines sat on quarter pixels and an element screenshot
 * rounded it differently whenever the content above it changed. The line height
 * stays unitless (so other font sizes keep their proportion) and is written as
 * the ratio of whole pixels to the body font size, which this test multiplies out.
 */
final class BaseLineGridContractTest extends TestCase
{
    private const SHEET = __DIR__ . '/../../portal/assets/css/base.css';

    public function testTheBodyLineHeightIsAWholePixel(): void
    {
        $css = (string) file_get_contents(self::SHEET);
        self::assertSame(1, preg_match('/^body\s*\{([^}]*)\}/m', $css, $rule), 'base.css must declare body as its own rule');
        self::assertSame(1, preg_match('/^\s*font-size:\s*([0-9]+)px;\s*$/m', $rule[1], $font), 'body needs a pixel font size');
        self::assertSame(
            1,
            preg_match('/^\s*line-height:\s*calc\(\s*([0-9]+)\s*\/\s*([0-9]+)\s*\);\s*$/m', $rule[1], $line),
            'body line-height must be calc(<whole px> / <font px>), unitless'
        );
        self::assertSame($font[1], $line[2], 'the ratio divides by the body font size, so the product is whole');
        self::assertGreaterThan((int) $font[1], (int) $line[1]);
    }
}
