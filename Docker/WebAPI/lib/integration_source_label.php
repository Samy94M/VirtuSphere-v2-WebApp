<?php

declare(strict_types=1);

require_once __DIR__ . '/constants.php';
require_once __DIR__ . '/lang.php';

/**
 * The name of a reporting channel (an integration heartbeat source), one owner for
 * the portal pages and the audit presenter. Apart from lib/layout_presenters.php,
 * because the presenter also runs in the workers and must not load the page helpers.
 */

/** The catalog key of a source's name, null for a source without one. */
function integration_source_label_key(string $source): ?string
{
    return match ($source) {
        VIRTUSPHERE_INTEGRATION_SOURCE_DEVICE_SYNC => 'system_status.source_device_sync',
        VIRTUSPHERE_INTEGRATION_SOURCE_PACKAGES_SYNC => 'system_status.source_packages_sync',
        VIRTUSPHERE_INTEGRATION_SOURCE_AUTOIMPORTER => 'system_status.source_autoimporter',
        VIRTUSPHERE_INTEGRATION_SOURCE_SITE_HEALTH => 'system_status.source_mecm_site_health',
        VIRTUSPHERE_INTEGRATION_SOURCE_MAINTENANCE => 'system_status.source_maintenance_worker',
        VIRTUSPHERE_INTEGRATION_SOURCE_DEPLOY_WORKER => 'system_status.source_deploy_worker',
        default => null,
    };
}

/** The name in the display language; an unknown source shows as written. */
function integration_source_label(string $source): string
{
    $key = integration_source_label_key($source);

    return $key === null ? $source : __t($key);
}
