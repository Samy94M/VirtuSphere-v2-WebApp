<?php

declare(strict_types=1);

return [
    // Only when something is actionable (Etappe 13R). All three axes are in
    // the sentence, because 'working' and 'pausing after the current job' can
    // both hold and the hint would otherwise show the wrong half.
    'service_attention' => 'Deploy service: :parts.',
    'service_attention_link' => 'Open the deploy service on System status',
    'title' => 'Dashboard',
    'key_metrics' => 'Key metrics',
    'kpi_missions' => 'Missions',
    'kpi_templates' => 'Templates',
    'kpi_vms' => 'VMs in missions',
    'kpi_mecm_pending' => 'MECM pending',
    'kpi_vm_attention' => 'VM check due',
    'kpi_system_status' => 'MECM system status',
    'kpi_integration' => 'Integration',
    'kpi_mecm_site' => 'MECM {mecm:site}',
    'kpi_hypervisor' => 'Hypervisor',
    'kpi_active_deploys' => 'Active deploys',
    'recent_missions' => 'Recent missions',
    'all_missions' => 'All missions',
    'create_mission' => 'Create mission',
    'empty' => 'No missions found.',
    'backup_banner_title' => 'Backup notice:',
    'backup_banner_failed' => 'The last backup failed. Check the backup log and the schedule (cron or systemd timer).',
    'backup_banner_stale' => 'The expected backup run did not happen, grace window included. Is the schedule (cron or systemd timer) running on the portal server?',
    'backup_banner_disk_low' => 'Low free space on the backup volume. Check backup retention or disk space.',
    'backup_banner_unknown' => 'No backup status available. The backup script has never run, or the host status directory is not mounted into the portal.',
    'backup_banner_link' => 'Open backup settings',
];
