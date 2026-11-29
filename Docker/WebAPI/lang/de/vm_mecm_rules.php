<?php

declare(strict_types=1);

return [
    'heading' => 'Nicht verwaltete Mitgliedschaften in MECM',
    'hint' => 'Der Device-Sync hat diese Mitgliedschaften in {mecm:collections} vorgefunden. VirtuSphere hat sie nicht angelegt oder die Anlage nicht bestätigt und entfernt sie deshalb nie. Übernehmen Sie eine Mitgliedschaft, wenn VirtuSphere sie verwalten soll. Eine Zeile bleibt stehen, bis der Device-Sync die {mecm:collection} wieder prüft; liegt „Zuletzt gesehen“ weit zurück, fehlt die Mitgliedschaft in MECM möglicherweise schon.',
    'th_collection' => '{mecm:Collection}',
    'th_type' => 'Art',
    'th_seen' => 'Zuletzt gesehen',
    'th_wanted' => 'Im Portal gewünscht',
    'th_action' => 'Aktion',
    'type_os' => 'Betriebssystem',
    'type_package' => 'Paket',
    'type_mission' => 'Mission',
    'wanted_yes' => 'Ja',
    'wanted_no' => 'Nein',
    'adopt' => 'Übernehmen',
    'adopt_remove' => 'Übernehmen und entfernen',
    'confirm_adopt' => 'Mitgliedschaft in :name übernehmen? VirtuSphere verwaltet sie danach und entfernt sie, sobald sie im Portal nicht mehr gewünscht ist.',
    'confirm_adopt_remove' => 'Übernehmen und aus :name entfernen? Der nächste Sync entfernt die VM aus :name; installierte Software bleibt.',
    'flash_adopted' => 'Mitgliedschaft in :name übernommen. VirtuSphere verwaltet sie jetzt.',
    'flash_adopted_remove' => 'Mitgliedschaft in :name übernommen. Der nächste Sync entfernt die VM aus :name (keine Deinstallation).',
    'err_not_observed' => 'Diese Mitgliedschaft steht nicht mehr in der Liste der nicht verwalteten Mitgliedschaften. Die Seite zeigt den aktuellen Stand.',
    'err_already_owned' => 'VirtuSphere verwaltet diese Mitgliedschaft bereits.',
    'err_template' => 'Vorlagen haben keine Mitgliedschaften in MECM.',
];
