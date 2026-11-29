# Installationsanleitung

Diese Anleitung beschreibt die Installation und den Betrieb der VirtuSphere PHP-Web-App auf Ubuntu mit Docker. Der Stack startet bewusst über HTTP; HTTPS wird anschließend im Portal aktiviert (Abschnitt „HTTPS“), ohne den grundlegenden Ablauf zu ändern.

Dieser Weg braucht Internet, weil `setup.sh` die Images baut. Für einen Produktionshost ohne Internet gilt stattdessen die [Offline-Installation](operations/offline-install.md). Welcher Schritt auf den Docker-Host und welcher auf den Ansible-Host gehört, zeigt der [Wegweiser im Go-Live-Runbook](operations/go-live.md#wegweiser-docker-host-und-ansible-host).

## Begriffe kurz erklärt

- Ubuntu: Linux-Serverbetriebssystem, auf dem Docker läuft.
- Docker Engine: Dienst, der Container startet.
- Docker Compose: Werkzeug, das mehrere Container zusammen startet, zum Beispiel nginx, PHP und MySQL.
- Image: Vorlage für einen Container.
- Container: laufender Dienst aus einem Image.
- `.env`: lokale Konfigurationsdatei mit Secrets und Ports. Diese Datei wird nicht in Git committed.
- `APP_KEY`: geheimer Schlüssel für serverseitige Verschlüsselung, zum Beispiel Zugangsdaten.
- Migration: PHP-Skript, das die Datenbankstruktur auf den erwarteten Stand bringt.
- Seed: optionales Anlegen eines ersten Administrators.
- ESXi: Hypervisor, auf dem VirtuSphere VMs erzeugt.
- MECM: Microsoft Endpoint Configuration Manager; die Machine-API bleibt während der Migration kompatibel.
- Ansible-Host: Linux-Host, auf dem `ansible-playbook` gegen ESXi ausgeführt wird. Er kann mit dem Portal-Host identisch sein.

## Funktionsumfang

Die Installation stellt den gehärteten Stack aus Portal und Hintergrunddiensten bereit:

- `/index.php` leitet auf `/portal/login.php`.
- Unsichere Alt- und Test-Endpunkte (`testdata.php`, `db_cleanup.php`, `upgradeMysqlLatest.php`, `mecm_api_old.php`, `portal/createUser.php`, `portal/create_user.php`, `portal/TESTintern.php`) sind aus dem WebAPI-Webroot entfernt.
- nginx blockiert direkte URL-Zugriffe auf interne Pfade wie `lib/`, `vendor/`, `logs/`, `var/`, `tests/` sowie Composer-/Lock-Dateien.
- `migrate.php --check` prüft EnvBoot, Datenbank, Daten-Preflight und ausstehende Migrationen ohne Schemaänderung.
- `/portal/health.php` meldet DB, Log-Schreibbarkeit und den Status des Bereitstellungsdienstes als JSON.
- VM-Speicherpfade validieren Namen, OS, RAM/CPU, Datenträger, Netzwerkkarten, DNS und MAC-Adresse serverseitig.
- Zugänge validieren Typ, Name, Host/URL, Port, Benutzername, Passwortpflicht und doppelte Namen je Typ.
- Missionen validieren Pflichtfelder, Längen, Dubletten und fehlende IDs backendseitig; Betriebssysteme, Portgruppen und Pakete kommen aus MECM und ESXi und werden nur angezeigt.
- Bereitstellungsaufträge werden vor dem Einreihen auf Benutzer, Mission, mindestens eine VM und vollständige ESXi-/Ansible-Zugänge geprüft. Datacenter und Datastore werden nur für Modi verlangt, die einen Standort lesen; der Modus `autostart` schreibt allein die Startreihenfolge des Hosts und kommt ohne beide aus.
- Login schützt zusätzlich gegen viele Fehlversuche von derselben IP.

Das Portal ergänzt dazu Sticky-Formulare mit Fehlern pro Feld, Suche und IP-Filter auf der Seite „Protokolle“ sowie die Benutzeridentität in der Topbar. Die funktionale und visuelle Basis ist umgesetzt und wird durch die Portal-Vertragstests abgesichert.

Die Machine-API verwendet weiterhin die dokumentierten Legacy-Drahtverträge. Die frühere Desktop-Token-API ist entfernt (ADR-0035); der optionale Report-Token schützt ausschließlich den Rückkanal. Release-Belege werden pro Version nach `PRE-SHIP-CHECKLIST.md` erzeugt und nicht als dauerhafte Eigenschaft dieser Anleitung behauptet.

## Voraussetzungen

Auf dem Portal-Host müssen vorhanden sein:

- Docker Engine.
- Docker Compose Plugin (`docker compose ...`).
- `git`, falls der Code direkt aus einem Repository geholt wird.
- `openssl` für lokale Secret-Erzeugung.
- Schreibrechte im Repository für `.env`, `Docker/WebAPI/logs` und `Docker/mysql/mysql-data`.

Auf dem Ansible-Host müssen `python3`, `ansible-playbook` aus `ansible-core`, die Python-Module `pyvmomi` und `requests` sowie die Collection `community.vmware` vorhanden sein. Die Collection muss genau die in `Ansible/requirements.yml` gepinnte Version haben, und `ansible-core` muss mindestens die Version haben, die diese Collection selbst fordert; der Volltest des Ansible-Zugangs prüft beides und lehnt eine Abweichung ab, statt sie zu benutzen. Der dedizierte SSH-Benutzer benötigt Schreibrechte in seinem Home-Verzeichnis und unter `/tmp`; ausgehend müssen ESXi auf Port 443 und die konfigurierte Portal-API-Basis-URL erreichbar sein.

Beim Anlegen von VMs legt jeder Auftrag unter seinem Arbeitsverzeichnis je VM ein Async-Verzeichnis mit Modus 0700 an und speichert dort die Job-ID des laufenden Vorgangs. Dieses `/tmp` muss deshalb einen Neustart des Bereitstellungsdienstes überstehen; wird es je Sitzung neu eingehängt, kann ein unterbrochener Auftrag seinen eigenen Lauf nicht mehr wiederfinden.

Vor dem Air-Gap-Betrieb müssen benötigte Docker-Images, Composer-/Vendor-Inhalte und die Ansible-Toolchain bereits lokal vorhanden sein. Das Setup-Skript installiert keine Betriebssystempakete und lädt zur Laufzeit keine externen Pakete nach. Die lokale QA-Basis mit PHPUnit, Hook-Scan und Lang-Audit ist in `docs/QA.md` dokumentiert; Composer-Updates müssen `composer.lock` und passende `Docker/WebAPI/vendor`-Artefakte zusammenhalten.

## Frischer Checkout

Beispiel mit Git:

```bash
git clone <repository-url> VirtuSphere-v2-WebApp
cd VirtuSphere-v2-WebApp
```

Den Checkout als das Konto anlegen, das den Projektordner später betreibt, nicht mit `sudo`: Dateien, die `root` gehören, lassen spätere Updates scheitern.

Hat der Server keinen Internetzugriff, gilt diese Anleitung nicht. Dann kommen Code und fertige Images aus dem Offline-Bundle, siehe [Offline-Installation](operations/offline-install.md). Einen vorbereiteten Projektordner per `scp -r` oder Datei-Kopie zu übertragen ist kein sicherer Weg: Ein abgebrochener Ordner sieht vollständig aus, und es fehlen Images, die auf dem Server nicht gebaut werden können.

## Konfiguration mit `.env`

Schneller Standardweg:

```bash
cp .env.example .env
sed -i "s#^APP_KEY=.*#APP_KEY=base64:$(openssl rand -base64 32)#" .env
sed -i "s#^DB_PASS=.*#DB_PASS=$(openssl rand -base64 32)#" .env
sed -i "s#^MYSQL_ROOT_PASSWORD=.*#MYSQL_ROOT_PASSWORD=$(openssl rand -base64 32)#" .env
```

Optional für den ersten Administrator vor dem Setup diese Werte in `.env` setzen:

```bash
SEED_ADMIN_USER=admin
SEED_ADMIN_PASSWORD=<lange-zufaellige-passphrase>
SEED_ADMIN_EMAIL=admin@localhost
```

Ohne diese Werte wird kein Benutzer automatisch angelegt. Mit ihnen legt das Setup
das Konto an, streicht danach `SEED_ADMIN_PASSWORD` aus der `.env` und erzeugt den
Stack neu; das Passwort wird bei der ersten Anmeldung ohnehin geändert. Eine neu
angelegte `.env` bekommt den Modus 600.

## Setup starten

Auf einem echten Linux-Host zuerst [Go-Live, Schritt 1a](operations/go-live.md#schritt-1a-stolpersteine-auf-einem-echten-linux-host) ausführen (Log-Rechte, Subnetz-Pin), denn das Setup startet den Stack selbst.

```bash
Docker/scripts/setup.sh
```

Das Skript führt aus:

- `.env` anlegen, wenn sie fehlt, und dabei frische lokale Secrets (`APP_KEY`, `DB_PASS`, `MYSQL_ROOT_PASSWORD`) mit `openssl` erzeugen.
- Eine bereits vorhandene `.env` bleibt unverändert. EnvBoot prüft `APP_KEY` und das App-Datenbankpasswort; der MySQL-Bootstrap prüft sein Root- und App-Passwort, bevor der Server startet.
- Log- und Datenordner anlegen.
- `docker compose config --quiet` ausführen.
- Container bauen und starten.
- `migrate.php --check` ausführen.
- Migrationen anwenden.
- optional ersten Administrator seeden.

Erwartung: Das Skript endet ohne Fehler. Ist ein App-Secret zu schwach, bricht EnvBoot ab; ist ein MySQL-Bootstrap-Passwort zu schwach, bricht der MySQL-Container vor dem Serverstart ab.

`Docker/scripts/setup.sh` ist nur für die **Erstinstallation** gedacht. Auf einem laufenden System startet es die neuen Container vor der Migration und sichert weder Backup noch alte Images; für ein Update gilt der Abschnitt „Update“ unten.

## Manuelle Prüfungen

```bash
docker compose config --quiet
docker compose ps
docker compose exec -T php php /var/www/html/lib/migrate.php --check
docker compose exec -T php php /var/www/html/lib/migrate.php --status
curl -fsS http://127.0.0.1:8021/portal/health.php
```

Erwartung:

- `docker compose config --quiet` gibt nichts aus und endet mit Exit 0.
- `migrate.php --check` meldet Env, Datenbank, Daten-Preflight und Migrationen als ok.
- `health.php` liefert JSON mit `status: "ok"`, solange Logs und Dienstzustand gesund sind.

## Erster Administrator ohne Auto-Seed

Wenn kein Administrator per `.env` angelegt wurde:

```bash
read -rs ADMIN_PW && printf '%s\n' "$ADMIN_PW" | docker compose exec -T php php /var/www/html/lib/seed.php admin admin@localhost; unset ADMIN_PW
```

`read -rs` fragt eine lange, zufällige Passphrase verdeckt ab; `seed.php` liest sie von STDIN, sie steht also weder in der Befehlszeile noch in der Shell-Historie.

Danach im Browser öffnen:

```text
http://127.0.0.1:8021/portal/login.php
```

Bei Zugriff von einem anderen Rechner statt `127.0.0.1` die Server-IP verwenden, sofern `APP_BIND_IP` und Firewall das erlauben.

## Betriebsreihenfolge im Portal

1. Anmelden.
2. Unter `Einstellungen -> Bereitstellung` die API-Basis-URL prüfen. Entweder gilt `APP_PUBLIC_BASE_URL` aus der `.env`, oder im Portal wird ein vorrangiger Wert eingetragen und mit dem direkt danebenstehenden Knopf gespeichert. Die Übersicht "Wirksame Bereitstellungskonfiguration" zeigt Wert und Quelle. Beispiele und der Verbindungstest sind aufklappbar. "Auf .env-Fallback zurücksetzen" erscheint nur bei einem gespeicherten Portalwert und entfernt diesen.
3. Unter Zugangsdaten je einen ESXi- und einen Ansible-Zugang anlegen. Benutzername und Passwort des ESXi-Zugangs vor dem Speichern prüfen: Weitere Fehlversuche können das ESXi-Konto sperren. Der Ansible-Zugang ist ausschließlich der SSH/SFTP-Zugang zum Ansible-Host; die API-Basis-URL ist die separate Adresse für Rückmeldungen. Eine Bereitstellung verwendet beides gemeinsam.
4. Beim Ansible-Zugang den „Volltest“ ausführen; geprüft werden SSH-Login, Toolchain (ansible-playbook, python3, pyvmomi, requests, community.vmware), ein SFTP-Schreibtest in /tmp und, bei gesetzter API-Basis-URL, die Portal-Erreichbarkeit. Ein Fehler nennt die betroffene Komponente; Ergebnis und Zeitpunkt bleiben als **manueller Volltest** unter Zugangsdaten und im Abschnitt „Ansible-Host" des Systemstatus sichtbar. Nach dem Gültigkeitsfenster zeigt die Zeile „Veraltet“ (kein gemeldeter Fehler, aber kein heutiger Gesamtbeleg). Der letzte vom Bereitstellungsdienst bearbeitete Missionsauftrag wird dort mit Ausgang und Auftragsprotokoll getrennt angezeigt und erneuert den Volltest nicht; ein vor dem Start abgebrochener Auftrag erscheint dort nicht. Der Volltest kann direkt in dieser Statuszeile wiederholt werden. Nach dem Bearbeiten des Zugangs zählt sein Ergebnis nicht mehr (Status „Keine Daten“); danach erneut prüfen. Bei mehreren Ansible-Zugängen unter Einstellungen → Kataloge und Inventar den globalen Zugang für ESXi-Inventaraufträge wählen.
5. Prüfen, dass die Kataloge gefüllt sind: Betriebssysteme und Pakete kommen aus dem Paket-Sync von MECM, Portgruppen aus dem Inventarabruf der ESXi-Zugänge. Im Portal werden sie nur angezeigt.
6. Mission anlegen und Datacenter/Datastore sowie die exakte **WDS-Portgruppe (PXE)** setzen. Bleibt das Datacenter leer, muss der gewählte ESXi-Zugang genau einen unterstützten Semantik-2-Namen mit höchstens 48 Stunden altem positivem Beleg liefern; Details und letzter Abrufversuch stehen im Systemstatus.
7. Mindestens eine VM in der Mission anlegen. Jede Netzwerkkarte braucht einen nicht leeren exakten Portgruppennamen; derselbe Name darf innerhalb einer VM nur einmal vorkommen. Für MAC-Export muss genau eine Karte exakt der WDS-Portgruppe der Mission entsprechen. Groß-/Kleinschreibung wird nicht angeglichen.
8. Bereitstellungsauftrag einreihen.

Wenn ein Bereitstellungsauftrag nicht eingereiht werden kann, kommt der Fehler vor dem Bereitstellungsdienst zurück: fehlender Benutzer, Vorlagenmission, keine VMs oder unvollständige Zugänge werden backendseitig blockiert. Ein fehlendes Datacenter oder Datastore blockiert nur die Modi, die einen Standort lesen, nicht `autostart`; Portal und Backend prüfen dabei dieselbe Bedingung. Leere oder exakt doppelte allgemeine Portgruppen blockieren Anlegen, vollständige Kette, Ein- und Ausschalten und Export vor Remote-Arbeit, Start/Autostart warnen. Die spezielle WDS-Prüfung blockiert vollständige Kette, Ein- und Ausschalten und Export; Anlegen, Start und Autostart warnen allein deshalb. Der Bereitstellungsdienst prüft nach dem Beanspruchen erneut, bevor er hochlädt oder SSH öffnet.

## Logs und Fehlerreferenzen

Persistente Logs liegen hier:

```text
Docker/WebAPI/logs/error.log
Docker/WebAPI/logs/php-error.log
nginx access/error: docker compose logs webserver
MECM-Server: %ProgramFiles%\VirtuSphere\Logs\yyyy-MM-dd_<komponente>.log
Windows-Client: C:\Program Files\VirtuSphere\Logs\yyyy-MM-dd_<komponente>.log
```

Die beiden PowerShell-Pakete schreiben denselben Sechs-Feld-Vertrag
`ISO-8601 | LEVEL | Komponente | Kontext | Nachricht | Korrelations-ID` und
bewahren Tagesdateien 30 Tage auf. Server- und Client-Installer liefern ihr
jeweiliges Loggingmodul immer zusammen mit Common-Fassade und Laufzeitskript aus;
eine fehlende oder versionsfalsche Datei ist ein Installationsfehler. Ein lokaler
Sinkausfall unterbricht den fachlichen Lauf nicht und erzeugt keine zusätzlichen
Lebenszeichen oder Auditeinträge; die PowerShell-Konsole warnt einmal pro Störung
und einmal bei Erholung.

Bei einer Fehlerseite die angezeigte Referenz-ID kopieren und suchen:

```bash
grep '<referenz-id>' Docker/WebAPI/logs/error.log
```

Wenn PHP gar nicht erreicht wird, zuerst nginx prüfen:

```bash
docker compose logs --tail 100 webserver
```

## Wartung

Die Container laufen mit `restart: unless-stopped`. Nach einem Neustart des Hosts oder einem Absturz starten sie wieder, sofern sie zuvor nicht ausdrücklich gestoppt wurden. Der Bereitstellungsdienst hält zudem eine MySQL-Unterbrechung aus: Er verbindet sich mit Backoff neu, statt abzustürzen und Aufträge im Status `queued` hängen zu lassen. Ein Supervisor mit ungeklärtem altem Kind oder unlesbarem Restartbudget bleibt absichtlich im Zustand `manual` und startet keinen Ersatz; auch ein dauerhaft fehlerhafter Container braucht einen manuellen Eingriff (`docker compose ps` prüfen).

Jeder Dienst des Kernstacks hat einen Healthcheck (das optionale phpMyAdmin nicht): `docker compose ps` zeigt hinter dem Status `(healthy)`, und ein Start mit `docker compose up -d --wait` kehrt erst zurück, wenn die ganze Kette (MySQL, PHP-FPM, nginx, beide Hintergrunddienste) wirklich Anfragen annimmt. Zeigt ein Container `(unhealthy)`, nennt `docker inspect --format '{{json .State.Health}}' <container>` die letzten Prüfergebnisse.

### phpMyAdmin (optional)

phpMyAdmin ist ein reines Werkzeug für Administratoren und startet nicht mit dem Stack. Bei Bedarf:

```bash
docker compose --profile tools up -d phpmyadmin   # starten (nur 127.0.0.1:PMA_PORT)
docker compose --profile tools rm -sf phpmyadmin  # wieder entfernen
```

Läuft noch ein dauerhaft gestarteter phpMyAdmin-Container, bleibt er bei `docker compose down` stehen, weil der Befehl Profil-Dienste nicht anfasst. Einmalig mit `docker compose --profile tools rm -sf phpmyadmin` entfernen; danach gilt der On-Demand-Weg oben.

Migrationen erneut prüfen:

```bash
docker compose exec -T php php /var/www/html/lib/migrate.php --check
```

Migrationen anwenden:

```bash
docker compose exec -T php php /var/www/html/lib/migrate.php
```

Container stoppen:

```bash
docker compose --profile tools stop
```

Container und Netz entfernen, Daten aber behalten:

```bash
docker compose --profile tools down
```

Das Profil `tools` gehört in beide Befehle; ohne es bleibt ein bei Bedarf gestartetes phpMyAdmin stehen.

## Update

Ein neueres Release kommt nach dem [Update-Runbook](operations/update.md) auf eine laufende Installation, mit oder ohne Internetzugang. Es beschreibt Bestandsaufnahme, Backup und Restore-Test, das Sichern der laufenden Images, das Wartungsfenster und den Rückweg. Ein `git pull` mit anschließendem Neustart reicht nicht, sobald ein Release neue Images, neue `.env`-Schlüssel oder Migrationen mitbringt.

## Backup und Restore

Kanonisch sind die Skripte unter `scripts/` (`Docker/scripts/backup.sh` und `Docker/scripts/restore.sh` sind stillgelegt und brechen absichtlich mit einem Hinweis ab):

```bash
sudo sh scripts/install-backup-schedule.sh  # täglicher Zeitplan (läuft als root)
sudo sh scripts/backup.sh                   # DB-Dump, Konfigurationsarchiv und SHA-256-Manifest nach Docker/backups/
sudo sh scripts/restore_test.sh             # Restore-Test in einer Wegwerf-Umgebung (berührt den Stack nicht)
```

Auf einem Linux-Host mit `sudo`: Der Zeitplan läuft als `root`, `Docker/backups` gehört danach `root`, und Dump und Konfigurationsarchiv sind nur für `root` lesbar. Ist das Backup verschlüsselt, läuft der Restore-Test auf einem Rechner mit dem privaten Schlüssel (`VIRTUSPHERE_BACKUP_PRIVATE_KEY`).

Der Restore-Test verifiziert das Manifest, spielt den jüngsten Dump in einen Wegwerf-MySQL ein, lässt die Migrationen laufen, vergleicht das Schema gegen `struktur.sql`, prüft Invarianten und die Entschlüsselung der Zugangsdaten mit dem gesicherten `APP_KEY` und fährt einen App-Smoke (Health, Portal-Login, Machine-API). Der Ernstfall-Ablauf steht in `docs/operations/backup.md` (Disaster Recovery).

Wichtig: `.env` und `APP_KEY` sind für verschlüsselte Zugangsdaten kritisch. Ohne passenden `APP_KEY` können gespeicherte Passwörter nicht sinnvoll entschlüsselt werden; genau das belegt der Restore-Test in beide Richtungen. Den Schlüssel zu wechseln, mit dem Werkzeug zum Neuverschlüsseln, beschreibt [APP_KEY wechseln](operations/app-key-rotation.md).

Jeder Backup-Lauf schreibt zusätzlich eine Statuszeile nach `Docker/backups/status/backup-status.jsonl`. Nur dieses `status/`-Unterverzeichnis wird read-only in den `php`-Container gemountet (`./Docker/backups/status:/var/backups/virtusphere-status:ro`), damit das Portal auf der Einstellungen-Seite eine Backup-Karte und bei Problemen ein Dashboard-Banner anzeigt (ADR-0021). Die Dumps und das Konfigurationsarchiv (mit `.env`) werden nie gemountet. Nach dem ersten Start ohne Backup zeigt die Karte „Keine Daten“, bis `scripts/backup.sh` einmal gelaufen ist.

## HTTPS

HTTPS wird nach dem HTTP-Erststart im Portal konfiguriert (Einstellungen, Tab „HTTPS“: Zertifikats-Upload als PFX oder PEM plus Schalter für Listener, Umleitung und HSTS; ADR-0027). Ohne hochgeladenes Zertifikat und aktivierten Listener bleibt HTTP der wirksame Zustand.

Einmalige Host-Voraussetzungen: `WEB_HTTPS_PORT` in `.env` setzen (Vorlage `.env.example`) und `docker compose up -d` ausführen, damit Portmapping und Shared-Volume-Mounts entstehen. `Docker/nginx/ssl` und `Docker/nginx/conf.d` müssen für uid 33 (`www-data`) schreibbar sein, z. B. per `chown 33:33` auf dem Docker-Host. Ablauf, Erneuerung und Störungsbilder stehen in `docs/operations/https.md`. Die Machine-API wird nie umgeleitet; ihre Skripte können HTTPS und wechseln erst mit, wenn sie ausdrücklich umgestellt werden. Ein HTTPS-Zwang für die Machine-API bleibt eine eigene Entscheidung (ADR-0019, Kandidat 5).

## Air-Gap Hinweis

Das Setup-Skript setzt voraus, dass Docker, das Compose-Plugin, die benötigten Images und die im Repository vorhandenen Vendor-Dateien bereits verfügbar sind. Es führt keine Paketinstallation aus dem Internet aus. In einer abgeschotteten Umgebung müssen Images und Quellen vorab in die Umgebung gebracht und dort validiert werden; den vollständigen Weg mit Prüfsummen beschreibt die [Offline-Installation](operations/offline-install.md).

## Frontend-Wartung

Die funktionale und visuelle Portal-Basis ist umgesetzt. Für spätere Wartung von Optik und Layout sind besonders diese Stellen relevant:

- `Docker/WebAPI/lib/layout.php` (Navigation, Kopfzeile, Theme)
- `Docker/WebAPI/portal/settings.php` und `Docker/WebAPI/portal/assets/css/*` (Settings-Optik, Formularanordnung)

Backend-seitig sind `deploy_settings`, `APP_PUBLIC_BASE_URL` und die vorhandenen RBAC-/CSP-Helfer die relevanten Anschlussstellen. Neue Portal-POSTs müssen weiter CSRF nutzen, Sticky-Werte über `Docker/WebAPI/lib/forms.php` zurückspielen und dürfen keine Inline-Skripte oder Inline-Styles ohne Nonce einführen.
