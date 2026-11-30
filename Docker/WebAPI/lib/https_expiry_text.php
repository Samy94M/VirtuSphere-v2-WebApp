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

/**
 * Expiry facts of a certificate (https_cert_metadata()). The day count is
 * rounded down, so it is negative exactly when the end date has passed. A
 * certificate without a readable end date is neither expired nor expiring.
 *
 * @param array<string,mixed> $https
 * @return array{days: int, valid_to: int, expired: bool, expiring: bool}
 */
function https_expiry_facts(array $https): array
{
    $days = (int) ($https['days_remaining'] ?? 0);
    $validTo = (int) ($https['valid_to'] ?? 0);
    $expired = $validTo > 0 && $days < 0;

    return [
        'days' => $days,
        'valid_to' => $validTo,
        'expired' => $expired,
        'expiring' => $validTo > 0 && !$expired && $days <= VIRTUSPHERE_HTTPS_CERT_EXPIRY_WARN_DAYS,
    ];
}
