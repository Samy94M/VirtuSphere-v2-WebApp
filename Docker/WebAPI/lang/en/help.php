<?php

declare(strict_types=1);

return [
    'title' => 'Help',
    'tabs_label' => 'Help topics',
    'toc_label' => 'Contents of this tab',
    'tab_overview' => 'Overview',
    'tab_missions' => 'Missions and VMs',
    'tab_deploy' => 'Deploy',
    'tab_packages' => 'Catalog',
    'tab_system_status' => 'System status and logs',
    'tab_credentials' => 'Credentials',
    'tab_users' => 'Roles and users',
    'tab_settings' => 'Settings',
    'tab_stack' => 'Architecture',
    // AU8: search, contents and printing of the help page.
    'search_label' => 'Search help',
    'search_placeholder' => 'cancel job',
    'search_results_one' => ':count match',
    'search_results_many' => ':count matches',
    'search_none' => 'No matches for ":query".',
    // HL2: limit per tab, controls at the open hit.
    'search_all' => 'Show all :count matches in this tab',
    'search_back' => 'Back to the matches',
    'search_next' => 'Next match',
    // Search words, never shown: groups separated by semicolons, words by commas.
    // A reader who types another tool's word finds the portal's word.
    'search_synonyms' => 'task, job; VLAN, port group; protocol, log',
    'toc_top' => 'Back to top',
    'toc_print' => 'Print this tab',
    // HL2: head line of the printout (invisible on screen).
    'toc_print_head' => 'VirtuSphere Help',
    'toc_print_version' => 'Version :version',
    // HL1: skip link past the table of contents into the text of the tab.
    'toc_skip' => 'Skip table of contents',
    // HL1: one text for a jump target that does not exist and one the role may
    // not see, so the page does not tell what other roles see.
    'link_target_missing' => 'The linked section does not exist or is not visible for your role.',
    'code_path' => 'Path',
    // AU8: jump links from portal pages to their help section.
    'link_vm_phase' => 'Help with phase, finding and badges',
    'link_log_texts' => 'Help with reading the log texts',
    'link_package_reports' => 'Help with reading package reports',
    'link_status_host' => 'Help with host and backup',
    'link_status_directory' => 'Help with the AD status',
    'link_status_esxi' => 'Help with the ESXi inventory',
    'link_status_deploy' => 'Help with the deploy service',
    'link_deploy_job_states' => 'Help with the states of a job',
    'link_deploy_modes' => 'Help with the deploy modes',
    'link_deploy_cancel' => 'Help with canceling a job',
    'link_deploy_retry' => 'Help with running a job again',
];
