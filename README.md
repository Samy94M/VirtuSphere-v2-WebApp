# VirtuSphere

## Web-App-Migration

VirtuSphere ist eine LAN-interne, server-gerenderte PHP-Web-App; die frühere Desktop-App ist entfernt (ADR-0035). Die technische Basis: Docker Compose mit `.env`, PHP 8.4, MySQL 8.4, nginx HTTP-first, zentrale PHP-Helfer unter `Docker/WebAPI/lib/`, Healthcheck `Docker/WebAPI/portal/health.php`, Migrationsrunner `Docker/WebAPI/lib/migrate.php`, Composer/phpseclib sowie ADR-/Agenten-Doku.

## Einstieg nach Aufgabe

Für einen neuen Betreiber ist die Lesereihenfolge bewusst betrieblich, nicht nach Repository-Architektur sortiert:

1. [Go-live](docs/operations/go-live.md): erste produktive Inbetriebnahme und Reihenfolge der Entscheidungen.
2. [Störungsdiagnose](docs/operations/troubleshooting.md): vom Symptom zur Portal-Seite, Protokollkategorie und ersten Maßnahme.
3. [Bereitstellungskette](docs/operations/deploy-chain.md): Übergaben und Rückkanäle von Portal über Ansible/ESXi und MECM bis zum Client. Die [Ablauf-Landkarte](docs/operations/flows.md) verlinkt die Teilabläufe: [Bereitstellungsmodi und Playbooks](docs/operations/deploy-flows.md), [Systemstatus-Prüfungen](docs/operations/system-status-checks.md), [Verbindungen und Vertrauensanker](docs/operations/trust-flows.md), [Lebenszyklus einer VM](docs/operations/vm-lifecycle.md), [Machine-API](docs/operations/machine-api-flows.md), [Clientabläufe](docs/operations/client-flows.md) und [Wartungsdienst](docs/operations/maintenance-flows.md).
4. [Glossar](docs/GLOSSARY.md): Statusstufen, Auftragszustände, MECM-Provenienz, VM-Identität und Korrelations-ID.

Danach führen die spezialisierten Betriebshandbücher weiter:

- [Installation mit Netzzugang](docs/INSTALLATION-ANLEITUNG.md); für einen luftspaltgetrennten Produktionshost stattdessen [Offline-Installation](docs/operations/offline-install.md). Eine laufende Installation auf einen neueren Stand bringen: [Update-Runbook](docs/operations/update.md), Schritt für Schritt mit Rückweg. Die zulässigen Update-/Rückkehrkombinationen, die es umsetzt, stehen in [Upgrade und Recovery](docs/operations/upgrade-recovery.md).
- [ESXi-Inventar](docs/operations/esxi-inventory.md), [automatischer Ansible-Volltest](docs/operations/ansible-full-test.md), [MECM-Integration](docs/operations/mecm-integration.md) mit den [Abläufen der MECM-Serveraufgaben](docs/operations/mecm-scheduled-tasks.md) und den [MECM-Handproben](docs/operations/mecm-hand-checks.md), [Active Directory über LDAPS](docs/operations/active-directory.md), [VM-Fortschrittsbeobachtung](docs/operations/vm-progress-observation.md), [HTTPS](docs/operations/https.md), [Laufzeitprotokolle](docs/operations/logging.md), [Backup/Restore](docs/operations/backup.md) und [APP_KEY wechseln](docs/operations/app-key-rotation.md).
- [Deployment- und Supportmatrix](docs/DEPLOYMENT.md), [QA-Bedienung](docs/QA.md), [Qualitätsgates](docs/QUALITY-GATES.md) und [Pre-Ship-Checkliste](PRE-SHIP-CHECKLIST.md).

Für Entwicklung und Architektur folgen erst danach [AGENTS.md](AGENTS.md), [GROK.md](GROK.md) und der [ADR-Index](docs/adr/README.md); die Versionsprüfung bei gleichzeitigen VM- und Missionsänderungen beschreibt [Edit concurrency](docs/ai/reference/edit-concurrency.md). Die lokale Konfiguration beginnt mit `.env.example`; `.env` selbst ist bewusst ignoriert. Abgeschlossene Änderungen stehen im [Changelog](docs/CHANGELOG.md).

## Funktionsumfang der Web-App

Das Portal ist server-gerendert (PHP, kein JS-Build, kein CDN) und zweisprachig: Deutsch ist Standard, Englisch die zweite Sprache (ADR-0014). Der aktuelle Stand deckt ab:

- Missions- und VM-Verwaltung: Infrastrukturvorlagen anlegen, kopieren, bearbeiten und löschen; Sammellöschung und MECM-ID-Reset auf der VM-Liste; CPU-/RAM-Hot-Add-Optionen.
- Zwei Namen je VM, klar getrennt: der „VM-Name in ESXi" identifiziert die Maschine im Portal und auf dem Host, der „Windows-Hostname" wird der Gerätename in MECM. Für den laufenden Rollout ist er eingefroren; aktiviert wird ein neuer Name ausschließlich durch „MECM-ID zurücksetzen" (ADR-0043).
- Bereitstellung: geplante und gestaffelte Aufträge mit portalseitiger Zeitzone (ADR-0022), Auftragsprotokoll und Statusverfolgung.
- ESXi-Inventar: von ESXi geführter Portgruppenkatalog, Inventarabruf mit Abweichungsbericht und geführter Neuzuordnung der Portgruppen (ADR-0023) sowie Autostart-Policy (ADR-0025).
- Integrationen: MECM-, Ansible- und Machine-API-Anbindung mit Lebenszeichen, Meldekanal und Ampel-Statusanzeige auf der Seite „Systemstatus"; die Kataloge für OS und Pakete sind MECM-geführt und im Portal schreibgeschützt (ADR-0020).
- Betrieb und Sicherheit: RBAC, Sitzungen und CSRF, zentrale CSP-/Security-Header, persistente Protokolle mit Kategorienfilter und Aufbewahrungsfenstern (ADR-0026), Backup/Restore (ADR-0017) sowie HTTPS komplett im Portal konfigurierbar: Zertifikats-Upload (PFX/PEM), Listener-, Redirect- und HSTS-Schalter (ADR-0027). Die Maschinenkette kann TLS mitgehen: MECM-Aufgaben und Installer verhandeln TLS 1.2, ein selbstsigniertes Zertifikat wird über einen hinterlegten Fingerabdruck vertraut statt durch abgeschaltete Prüfung, und der MAC-Rückruf des Ansible-Hosts prüft ebenso (`docs/operations/https.md`). HTTP bleibt der LAN-Standard.

## Status und offene Punkte

- Der frühere Desktop-Client und seine Token-API sind physisch entfernt (E3 angenommen, ADR-0035); die entfernten Pfade antworten per Wire-Contract mit 404. Die Machine-API (`mecm-*`, `db_importMAC.php`) bleibt wire-kompatibel.
- Offen: rein visuelles Frontend-Design-Handoff und ein frischer Clean-Checkout-Setup-Probelauf als Beleg für das Release.
- Abgeschlossene Arbeitsstände werden ausschließlich im Changelog geführt (bis zum Release als Datei je Paket unter `docs/changelog.d/`, danach in `docs/CHANGELOG.md`), nicht hier.

## Lizenz

Dieses Projekt ist unter der MIT-Lizenz lizenziert.

## Autoren

- Warex: Grundstein und Projektgründung.
- Samy94M: Weiterentwicklung, inklusive der Migration zur Web-App.
