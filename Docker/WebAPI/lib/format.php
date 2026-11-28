<?php

declare(strict_types=1);

/**
 * Portal-wide value formatters. Dependency-free on purpose: helpers here also run
 * from lib code that can be loaded before the portal bootstrap.
 */

/**
 * Human-readable byte size in binary units. Returns '' for null/negative, so a
 * caller can render an empty-value placeholder without a second null check.
 *
 * The decimal separator follows the display locale (R5/G36, user decision of
 * 28.11.2026): a comma in the German portal, a dot in the English one. Every
 * page formats through this function, so the same datastore reads the same on
 * every page of one locale. Raw values (data attributes, exports, inputs) never
 * pass through here and keep the dot (R34).
 *
 * No thousands separator either. A value can reach 1023.9 in its unit, and the
 * deploy page renders the same number twice: once from here and once from the
 * humanBytes() mirror in deploy_storage.js, which keeps the queue table live. "1,010.0 GB"
 * next to "1010.0 GB" would be the same cell disagreeing with itself.
 */
function virtusphere_human_bytes(?int $bytes): string
{
    if ($bytes === null || $bytes < 0) {
        return '';
    }
    $units = ['B', 'KB', 'MB', 'GB', 'TB'];
    $value = (float) $bytes;
    $unit = 0;
    while ($value >= 1024 && $unit < count($units) - 1) {
        $value /= 1024;
        $unit++;
    }

    return ($unit === 0 ? (string) (int) $value : number_format($value, 1, virtusphere_decimal_separator(), '')) . ' ' . $units[$unit];
}

/**
 * Locales whose portal display uses a decimal comma (R5/G36). deploy_storage.js
 * mirrors this list for its live cells (tests/Static/DeployStorageMirrorContractTest.php).
 */
const VIRTUSPHERE_DECIMAL_COMMA_LOCALES = ['de'];

/**
 * Decimal separator of the active display locale. Before the language bootstrap
 * (CLI, early lib code) there is no display locale and the dot stays.
 */
function virtusphere_decimal_separator(): string
{
    if (!class_exists('Lang', false) || !Lang::isLoaded()) {
        return '.';
    }

    return in_array(Lang::locale(), VIRTUSPHERE_DECIMAL_COMMA_LOCALES, true) ? ',' : '.';
}
