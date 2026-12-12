<?php

declare(strict_types=1);

return [
    'title' => 'Hilfe',
    'tabs_label' => 'Hilfethemen',
    'toc_label' => 'Inhalt dieses Reiters',
    'tab_overview' => 'Überblick',
    'tab_missions' => 'Missionen und VMs',
    'tab_deploy' => 'Bereitstellung',
    'tab_packages' => 'Katalog',
    'tab_system_status' => 'Systemstatus und Protokolle',
    'tab_credentials' => 'Zugangsdaten',
    'tab_users' => 'Rollen und Benutzer',
    'tab_settings' => 'Einstellungen',
    'tab_stack' => 'Architektur',
    // AU8: Suche, Inhaltsverzeichnis und Druck der Hilfeseite.
    'search_label' => 'Hilfe durchsuchen',
    'search_placeholder' => 'Auftrag abbrechen',
    'search_results_one' => ':count Treffer',
    'search_results_many' => ':count Treffer',
    'search_none' => 'Keine Treffer für „:query“.',
    // HL2: Grenze je Reiter, Bedienelement am geöffneten Treffer.
    'search_all' => 'Alle :count Treffer in diesem Reiter zeigen',
    'search_back' => 'Zurück zur Trefferliste',
    'search_next' => 'Nächster Treffer',
    // Suchwörter, nie angezeigt: Gruppen durch Semikolon, Wörter durch Komma.
    // Wer das Wort eines anderen Werkzeugs tippt, findet das Wort des Portals.
    'search_synonyms' => 'Job, Auftrag; VLAN, Portgruppe; Log, Protokoll',
    'toc_top' => 'Nach oben',
    'toc_print' => 'Diesen Reiter drucken',
    // HL2: Kopfzeile des Ausdrucks (am Bildschirm unsichtbar).
    'toc_print_head' => 'VirtuSphere Hilfe',
    'toc_print_version' => 'Version :version',
    // HL1: Sprunglink über das Inhaltsverzeichnis in den Text des Reiters.
    'toc_skip' => 'Inhaltsverzeichnis überspringen',
    // HL1: Ein Text für ein Sprungziel, das es nicht gibt, und eines, das die
    // Rolle nicht sehen darf, damit die Seite nicht verrät, was andere sehen.
    'link_target_missing' => 'Der verlinkte Abschnitt ist nicht vorhanden oder für Ihre Rolle nicht sichtbar.',
    'code_path' => 'Pfad',
    // AU8: Sprunglinks von Portalseiten auf ihren Hilfeabschnitt.
    'link_vm_phase' => 'Hilfe zu Phase, Befund und Abzeichen',
    'link_log_texts' => 'Hilfe zum Lesen der Protokolltexte',
    'link_package_reports' => 'Hilfe zum Lesen der Paketberichte',
    'link_status_host' => 'Hilfe zu Host und Backup',
    'link_status_directory' => 'Hilfe zum AD-Status',
    'link_status_esxi' => 'Hilfe zum ESXi-Inventar',
    'link_status_deploy' => 'Hilfe zum Bereitstellungsdienst',
    'link_deploy_job_states' => 'Hilfe zu den Zuständen eines Auftrags',
    'link_deploy_modes' => 'Hilfe zu den Bereitstellungsmodi',
    'link_deploy_cancel' => 'Hilfe zum Abbrechen eines Auftrags',
    'link_deploy_retry' => 'Hilfe zum erneuten Ausführen',
];
