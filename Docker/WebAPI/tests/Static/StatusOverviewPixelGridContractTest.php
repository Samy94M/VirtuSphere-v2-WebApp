<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

/**
 * SY3-c: the blocks status.css owns at the top of the System status page keep
 * whole-pixel line heights.
 *
 * The body's 15px x 1.45 is 21.75px. It put the overview cards on quarter
 * pixels (107.75 and 79.75px, the strip 199.5px, measured in Chromium), and an
 * element screenshot of a box on quarter pixels is cropped differently whenever
 * the content above it changes: the cards seemed to move by one pixel in the
 * reviewed images (SY3, 14.11.2026). A relative or unitless line height here
 * brings the fraction back.
 */
final class StatusOverviewPixelGridContractTest extends TestCase
{
    private const SHEET = __DIR__ . '/../../portal/assets/css/status.css';

    /** @return iterable<string, array{string}> */
    public static function selectors(): iterable
    {
        yield 'generated line' => ['.status-generated'];
        yield 'headline' => ['.status-headline'];
        yield 'card label' => ['.status-overview-label'];
        // SYS1 Nachtrag: a section notice that only some contexts show moved the
        // autoimporter row by 65.5px onto another fraction.
        yield 'section notice' => ['.status-section > .alert'];
    }

    #[\PHPUnit\Framework\Attributes\DataProvider('selectors')]
    public function testTheBlockHasAWholePixelLineHeight(string $selector): void
    {
        $css = (string) file_get_contents(self::SHEET);
        $found = preg_match('/^' . preg_quote($selector, '/') . '\s*\{([^}]*)\}/m', $css, $rule);
        self::assertSame(1, $found, sprintf('status.css must declare %s as its own rule', $selector));
        self::assertMatchesRegularExpression(
            '/^\s*line-height:\s*[1-9][0-9]*px;\s*$/m',
            $rule[1],
            sprintf('%s needs a whole-pixel line height, or the overview lands on quarter pixels again', $selector)
        );
    }
}
