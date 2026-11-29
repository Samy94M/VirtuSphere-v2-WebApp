<?php

declare(strict_types=1);

require_once __DIR__ . '/lang.php';

/**
 * The warning sentence of a certificate inside the expiry window, with its own
 * form for one day and for less than a day (__t() substitutes but does not
 * pluralize). Shared by the HTTPS settings panel and the System status row.
 */
function https_expires_soon_text(int $days): string
{
    return match (true) {
        $days <= 0 => __t('settings.https_meta_expires_soon_zero'),
        $days === 1 => __t('settings.https_meta_expires_soon_one'),
        default => __t('settings.https_meta_expires_soon', ['days' => $days]),
    };
}
