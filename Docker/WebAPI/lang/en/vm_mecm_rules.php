<?php

declare(strict_types=1);

return [
    'heading' => 'Unmanaged memberships in MECM',
    'hint' => 'The device sync found these memberships in {mecm:collections}. VirtuSphere did not create them or could not confirm creating them, so it never removes them. Adopt a membership if VirtuSphere should manage it. A row stays until the device sync checks the {mecm:collection} again; an old date in "Last seen" means the membership may already be gone in MECM.',
    'th_collection' => '{mecm:Collection}',
    'th_type' => 'Kind',
    'th_seen' => 'Last seen',
    'th_wanted' => 'Wanted in the portal',
    'th_action' => 'Action',
    'type_os' => 'Operating system',
    'type_package' => 'Package',
    'type_mission' => 'Mission',
    'wanted_yes' => 'Yes',
    'wanted_no' => 'No',
    'adopt' => 'Adopt',
    'adopt_remove' => 'Adopt and remove',
    'confirm_adopt' => 'Adopt the membership in :name? VirtuSphere then manages it and removes it as soon as the portal no longer wants it.',
    'confirm_adopt_remove' => 'Adopt and remove from :name? The next sync removes the VM from :name; installed software stays.',
    'flash_adopted' => 'Membership in :name adopted. VirtuSphere manages it now.',
    'flash_adopted_remove' => 'Membership in :name adopted. The next sync removes the VM from :name (no uninstall).',
    'err_not_observed' => 'This membership is no longer known as unmanaged. The page shows the current state.',
    'err_already_owned' => 'VirtuSphere already manages this membership.',
    'err_template' => 'Templates have no memberships in MECM.',
];
