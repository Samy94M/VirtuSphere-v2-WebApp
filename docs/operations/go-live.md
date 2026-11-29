# Go-Live-Runbook: Erstinbetriebnahme

Für eine geplante Active-Directory-Aktivierung gelten zusätzlich das
Betriebshandbuch `docs/operations/active-directory.md` und der zwingende
Zielsystemnachweis in
`docs/audits/2026-08-13-ldaps-target-ad-validation-protocol.md`. Ohne diesen
Nachweis bleibt die Verzeichnisanmeldung deaktiviert.

Dieses Dokument führt die **erste** produktive Inbetriebnahme der VirtuSphere-WebApp
auf dem Ubuntu-Host durch. Zielgruppe sind Administratoren ohne tiefes Docker- oder
MECM-Vorwissen. Es ist von oben nach unten abarbeitbar (Abhängigkeitsreihenfolge).

## Wegweiser: Docker-Host und Ansible-Host

Die Installation betrifft zwei Rollen. Der **Docker-Host** trägt Portal,
Datenbank und Worker. Der **Ansible-Host** führt die Playbooks gegen ESXi aus und
meldet die MACs an das Portal zurück. Beide Rollen können auf derselben
Ubuntu-Maschine liegen; dann gelten alle Zeilen für diese eine Maschine. Jeder
Schritt steht genau einmal in einem Runbook. Diese Tabelle sagt nur, wo.

| Nr. | Host | Was | Ohne Internet (Produktion) | Mit Internet (Test, Entwicklung) |
|---|---|---|---|---|
| 1 | Docker-Host | Code, Images, `.env`, Stack starten, Migrationen | [Offline-Installation](offline-install.md) Schritt 1 bis 3 und 5 bis 7; kommt der Code über den internen Gitea, stattdessen hier Schritt 1 und 2 | [Installationsanleitung](../INSTALLATION-ANLEITUNG.md) mit `Docker/scripts/setup.sh` |
| 2 | Docker-Host | Log-Rechte, Docker-Subnetz, Proxy-Variablen | [Schritt 1a](#schritt-1a-stolpersteine-auf-einem-echten-linux-host) | [Schritt 1a](#schritt-1a-stolpersteine-auf-einem-echten-linux-host), sobald es ein echter Linux-Host ist |
| 3 | Ansible-Host | dediziertes Konto, Schreibrechte, Netzwege zu ESXi und Portal | [Ansible-Host vorbereiten](#ansible-host-vorbereiten-vor-schritt-4) | wie links |
| 4 | Ansible-Host | Python-Pakete und Collections | [Offline-Installation](offline-install.md) Schritt 3 (Abschnitt „Auf dem Ansible-Host“) und Schritt 4 | `pip` und `ansible-galaxy` aus der Tabelle in [Ansible-Host vorbereiten](#ansible-host-vorbereiten-vor-schritt-4) |
| 5 | Docker-Host | Backup, erstes Admin-Konto, Portal im Browser, IP-Freigaben | hier Schritt 3 und 4 | wie links |
| 6 | Portal | Ansible-Zugang anlegen und „Volltest“ starten | [Ansible-Host vorbereiten](#ansible-host-vorbereiten-vor-schritt-4), Absatz zum Volltest | wie links |
| 7 | beide | ein echter `create`-Auftrag vor der Freigabe | [Create-Rauchtest](#create-rauchtest-vor-der-produktivfreigabe) | wie links |

Schritt 0 gilt vor allen Zeilen. Die Zeilen 1 bis 2 (Docker-Host) und 3 bis 4
(Ansible-Host) hängen nicht voneinander ab und können parallel laufen. Auf einem
Linux-Host gehört Schritt 1a vor den ersten Stack-Start (Schritt 1, Punkt 3). Zeile 5
braucht einen laufenden Stack, Zeile 6 beide Hosts. Fehlt die Ansible-Host-IP in
der Freigabe-Liste aus Schritt 4.4 (IP-Freigaben), endet die Prüfung in Zeile 6 als Warnung mit
genau dieser IP. Danach geht es mit MECM in Schritt 5 weiter. Ein späteres
Update einer laufenden Installation folgt dem [Update-Runbook](update.md), nicht
dieser Tabelle.

## Schritt 0: Kompromittiertes Alt-Credential rotieren (einmalig, vor allem anderen)

Bis zum 2026-07-13 lag im Repository eine Datei `functions.psm1` mit einem **Klartext-MySQL-Passwort** (festes Konto und fester Host, `SslMode=none`). Die Datei war toter WinForms-Code, von nirgends aufgerufen, und ist gelöscht.

Das Passwort bleibt trotzdem kompromittiert: Die Datei stammt aus dem **Initial-Commit**, ein `git rm` entfernt sie also nicht aus der Historie, und jeder mit Repo-Zugriff kann sie weiterhin auslesen.

- [ ] Existiert das in der Datei genannte Konto auf dem dort genannten MySQL-Host noch? Wenn ja: **löschen** oder Passwort rotieren.
- [ ] Prüfen, ob dieses Passwort anderswo wiederverwendet wurde (der Wert steht in der Git-Historie, `git log -p -- functions.psm1`).
- [ ] Erst danach ist die Frage erledigt. Ein Repo-Rewrite (`filter-repo`) ist nur sinnvoll, wenn das Repo den Kunden je verlässt; die Rotation ist in jedem Fall Pflicht.

## Wichtig vorab: „committet" heißt nicht „verifiziert"

Der Anwendungskern (Portal, Deploy-Worker, Ansible-Anbindung) und die
MECM-Integration sind gegen den lokalen Docker-Stack sowie in einer
Erstinbetriebnahme des Stacks auf dem Produktionshost geprüft. Die
PowerShell-Skripte (`Powershell-MECM/`) durchlaufen Parser-Check **und**
Pester-Verhaltenstests (`VirtuSphere.RunReport.Tests.ps1`, Integration-Lane),
wurden aber **nie auf einem echten MECM-Server oder Client ausgeführt**: die
MECM-Cmdlets selbst sind offline nur als Argumentliste prüfbar. Dieses Runbook
ist daher zugleich Inbetriebnahme **und** erste echte Verifikation der
Maschinenkette.

| Ebene | Stand | Erste echte Abnahme in |
|---|---|---|
| PHP-Code und alle Migrationen | lokal und auf dem Prod-Host grün | Schritt 1–2 |
| MECM-Rückkanal, Ergebnisberichte, Statusseite | lokal grün | Schritt 5 |
| Paket-Pipeline (Autoimporter/Sync) | lokal grün | Schritt 6 |
| PowerShell MECM-Server-Skripte | Parser- und Pester-geprüft, nie gegen echtes MECM | Schritt 5 |
| PowerShell Client-Skripte | Parser- und Pester-geprüft, nie auf echtem Client | Schritt 7 |

## Was NICHT aus `git pull` kommt

Fast alles läuft zur Deploy-Zeit auf dem Host. Nur wenige Dinge liegen außerhalb
des Repos und müssen separat bereitstehen:

| Gebraucht | Wann | Herkunft |
|---|---|---|
| `.env`-Secrets (`APP_KEY`, `DB_PASS`, `MYSQL_ROOT_PASSWORD`) | sofort beim Stack-Start (Schritt 1) | am Host erzeugen (gitignored) |
| SSH-/Konsolenzugang zum Ubuntu-Host | sofort | Infrastruktur |
| MECM-Server-IP | Schritt 4 (ins Portal tippen) | bekannt sein |
| IP des Ansible-Hosts | Schritt 4 (ins Portal tippen) | bekannt sein |
| DNS-Eintrag `virtusphere.lan` oder dokumentierter IP-Fallback | erst Schritt 7 (Client-Rollout) | Netz-Admin; befristete IP-Variante im MECM-Admin-Runbook |
| Report-Token (optional) | Schritt 5 | im Portal generiert |

`APP_KEY`, `DB_PASS` und `MYSQL_ROOT_PASSWORD` kommen bewusst nicht per `git pull`
mit. EnvBoot prüft die beiden App-Secrets; der MySQL-Bootstrap prüft Root- und
App-DB-Passwort vor dem Serverstart. PHP und Worker erhalten das Rootpasswort
nicht.

## Ansible-Host vorbereiten (vor Schritt 4)

Der Ansible-Host ist der Linux-Host, auf dem `ansible-playbook` gegen ESXi läuft;
das Portal spricht ESXi nie direkt an, sondern immer über diesen Host (Inventar-
Abruf und Deploy). Er kann dieselbe Ubuntu-Maschine wie der Docker-Stack sein.

Nötig ist ein **dediziertes, unprivilegiertes Konto** (kein sudo/root): das Portal
meldet sich per SSH/SFTP an, lädt die Playbooks pro Auftrag nach
`/tmp/virtusphere-job-*`, führt sie aus und räumt wieder auf. Die Playbooks laufen
gegen `localhost` und rufen nur die ESXi-API; lokale Adminrechte braucht das Konto
nicht. Dieses Konto trägst du im Portal als **Ansible-Zugang** ein (Zugangsdaten).

Dieser Zugang und die **API-Basis-URL** unter Einstellungen sind keine
Alternativen: Der Zugang liefert SSH/SFTP zum Ausführungs-Host, die URL dessen
Rückweg zur WebApp; ein Deploy verwendet beides gemeinsam. Ein im Portal
gespeicherter URL-Wert hat Vorrang vor `APP_PUBLIC_BASE_URL` aus der `.env`.
Nach einem Zurücksetzen gilt die `.env` wieder, und fehlt auch sie, starten keine
Deploy-Jobs. Unter **Einstellungen → Bereitstellung** wird ein Portalwert im
URL-Feld mit dem direkt danebenstehenden Knopf gespeichert. Beispiele und
Verbindungstest sind dort aufklappbar; **Auf .env-Fallback zurücksetzen** ist nur
bei einem gespeicherten Portalwert sichtbar und entfernt ihn. Die Übersicht
**Wirksame Bereitstellungskonfiguration** zeigt den wirksamen Wert samt Quelle; der
Ansible-Zugang selbst wird beim Einreihen des Auftrags ausgewählt.

**`.env` wirkt erst nach einer Neuerzeugung der Container.** Die Werte aus der
`.env` übernimmt Compose beim Erzeugen eines Containers in dessen Umgebung
(`environment:`-Interpolation, kein `env_file`). PHP-FPM, Deploy-Worker und
Wartungsprozess (samt Aufsichtsprozess) sehen eine geänderte `.env` deshalb erst
nach der Neuerzeugung; ein `restart` genügt nicht. Wer `APP_PUBLIC_BASE_URL` in
der `.env` ändert, schreibt mit dem alten Container-Stand weiter die alte Adresse
in die Auftragsdateien, und der MAC-Rückruf geht dorthin. Deshalb nach jeder
`.env`-Änderung wie in Schritt 3a neu erzeugen und den Webserver neu starten
(`docker compose up -d --force-recreate --no-deps php deploy-worker maintenance-worker`,
danach `docker compose restart webserver`). Bei der Supervisor-Form stehen alle
Compose-Dateien ausgeschrieben im Befehl, weil Compose mit einem `-f` die
`docker-compose.override.yml` nicht mehr von selbst lädt (ohne Override-Datei
entfällt das mittlere `-f`):
`docker compose -f docker-compose.yml -f docker-compose.override.yml -f docker-compose.supervisor.yml up -d --force-recreate --no-deps php deploy-worker maintenance-worker`.
Einfacher ist, die API-Basis-URL nur im
Portal zu pflegen: Der Portalwert gilt ohne Neustart für alle Prozesse.

Auf dem Host installieren und bereitstellen. Die `pip`- und
`ansible-galaxy`-Befehle in der Tabelle brauchen Internet; ohne Internet kommen
dieselben gepinnten Pakete aus dem Offline-Bundle
([Offline-Installation](offline-install.md) Schritt 3 und 4). Konto, Rechte und
Netzwege gelten in beiden Fällen.

| Braucht | Warum |
|---|---|
| SSH-Login für das Konto, Schreibrecht in `~` und `/tmp` | Job-Arbeitsverzeichnis unter `/tmp/virtusphere-job-*` |
| `ansible-playbook` (ansible-core) und `python3` | führt die Playbooks aus |
| Python-Modul `pyvmomi` | vSphere-Anbindung (`pip install pyvmomi`) |
| Python-Modul `requests` | jedes `community.vmware`-Modul importiert es (`pip install requests`); `pyvmomi` bringt es nicht mit, und ohne es scheitert **jeder** Playbook-Aufruf beim Import, bevor er ein Argument liest |
| Collection `community.vmware` **in exakt der gepinnten Version** | die `vmware_guest`-Module (`ansible-galaxy collection install -r Ansible/requirements.yml`). Die Version steht ausschließlich in dieser Datei; der Preflight vergleicht die installierte Collection damit und lehnt eine andere ab, statt sie stillschweigend zu benutzen |
| `ansible-core` mindestens in der Version, die diese Collection selbst fordert | Der Preflight liest den Wert aus der installierten Collection (`meta/runtime.yml`) statt ihn zu wiederholen und meldet einen zu alten Kern mit genau diesem Satz. Ohne diese Prüfung scheitert stattdessen jedes ESXi-Modul ohne erkennbaren Grund; genau so sah der Vorfall vom 13.08.2026 auf dem Kundenhost aus |
| Schreibrecht im Heimatverzeichnis des Kontos und ein `/tmp`, das einen Worker-Neustart überlebt | Beim Anlegen der VMs legt jeder Auftrag unter seinem Arbeitsverzeichnis je VM ein eigenes Async-Verzeichnis (`create.vm.<Position>/async`, Modus 0700) an. Dort liegt die Job-ID des laufenden `vmware_guest`-Aufrufs; sie ist der einzige Weg, nach einem Verbindungsabbruch denselben Lauf weiterzuverfolgen statt eine zweite VM zu erzeugen. Ein `/tmp`, das je Sitzung neu eingehängt wird, zerstört genau diesen Beweis |
| Ausgehend zu ESXi (Port 443) | die vmware_guest-Aufrufe |
| Ausgehend zurück zum Portal (API-Basis-URL, z. B. Port 8021) | `upload_mac_list.py` meldet die MACs an `db_importMAC.php` |

**Aufräum-Timer (einmalig als root, empfohlen).** Bleibt nach einem abgebrochenen Auftrag eine `accounts.yml` mit dem ESXi-Passwort auf dem Host liegen, entfernt sie der nächste Auftrag oder Zugangstest desselben Zugangs, solange dieser auf dasselbe Ziel zeigt. Der Timer sichert Dateien, die kein solcher Kontakt mehr erreicht. Er entfernt nur `accounts.yml` unter `/tmp/virtusphere-job-*`, die älter als 24 Stunden ist, dem Ansible-Konto gehört und in einem Auftragsordner liegt, der ebenfalls diesem Konto gehört. Den Schutz laufender Aufträge übernimmt das Alter von 24 Stunden. Die Sperre des Auftragsordners schließt nur einen zweiten Lauf des Skripts aus, solange die Auftragsbefehle ihre Ordner nicht selbst sperren. Ein Administrator richtet ihn einmal aus dem entpackten Offline-Bundle ein:

```bash
sudo sh virtusphere/Ansible/host-cleanup/install-secret-cleanup.sh <ansible-konto>
```

`<ansible-konto>` ist das Linux-Konto, mit dem sich der Ansible-Zugang anmeldet: im Portal unter **Zugangsdaten** in der Zeile des Ansible-Zugangs, Spalte Benutzername. Es ist nicht das eigene Anmeldekonto am Host; ein falsches Konto installiert den Timer für Ordner, die nie entstehen. Auf einem Host mit Git-Checkout liegt das Skript unter `Ansible/host-cleanup/` im Projektordner, auf einem eigenen Ansible-Host im entpackten `source.tar.gz` des Bundles. Die Installation braucht kein Netz und kein Paket und lässt sich wiederholen, auch um das Konto zu korrigieren; ein Root-Konto lehnt sie ab. Status: `systemctl status virtusphere-secret-cleanup.timer`; Ausgaben: `journalctl -t virtusphere-secret-cleanup`. Fehlt der Timer, nennt der Zugangstest das als Hinweis. Der Befehl ist auf Ubuntu 24.04 im Labor noch nicht geprüft.

„Volltest" beim Ansible-Zugang prüft genau das (SSH-Login mit
SFTP-Schreibtest, `ansible-playbook`, `python3`, `pyvmomi`, `requests`,
`community.vmware` samt gepinnter Version, ansible-core-Untergrenze und
0700-Async-Verzeichnis) und benennt bei
einem Fehler die fehlende Komponente. Bei gesetzter API-Basis-URL prüft er
zusätzlich den Rückweg: die Portal-Erreichbarkeit vom Host aus und ob die
Host-IP in der Freigabe-Liste unter Einstellungen → Machine-API → IP-Freigaben steht; fehlt die Freigabe, warnt das
Ergebnis inklusive der IP, die freizugeben ist (Schritt 4.4). Die eigentlichen vSphere-Rechte liegen im
**separaten ESXi-Zugang** (VM anlegen/schalten/auslesen; eine freie ESXi-Lizenz
erlaubt keine Schreibzugriffe, das meldet der Systemstatus als Warnung).

**Host-Schlüssel bestätigen.** Der Fingerabdruck des Ansible-Hosts wird im Portal unter **Zugangsdaten** in der Zeile unter dem Ansible-Zugang mit **Geprüften Host-Schlüssel bestätigen** bestätigt, nachdem er auf dem Host selbst verglichen wurde. Auf dem Ansible-Host liefert `sh virtusphere/Ansible/host-identity/virtusphere-host-identity.sh` je öffentlichem Host-Schlüssel die Zeile, die das Feld akzeptiert; sie wird kopiert, nicht abgetippt. Ablauf, Abweichung und zweite Bestätigung beschreibt [Verbindungen und Vertrauensanker](trust-flows.md#betrieb).

Der Systemstatus benennt diesen Nachweis als **Volltest**. Nach dem
Gültigkeitsfenster steht dort „Veraltet“: Das ist kein gemeldeter Fehler,
sondern fehlender aktueller Gesamtnachweis. Der letzte vom Worker bearbeitete
Missionsauftrag steht mit Ausgang, Zeit und direktem Jobprotokoll getrennt
daneben und erneuert den Volltest nicht, weil sein Modus nur einen Teil der
Prüfkette ausgeführt haben kann. Ein Auftrag, der vor dem Start aus der
Warteschlange abgebrochen wurde, erscheint dort nicht. Der Volltest lässt sich direkt in derselben Zeile erneut
starten; sein Audit bleibt unter Protokolle → Sicherheit, Kategorie
`credentials`.

### Stoppverhalten einmal messen

Ein Container, der sein Stoppsignal nicht beantwortet, wird nach der Frist hart
gekillt, und beim Deploy-Worker bedeutet das: mitten in einem Playbook, ohne
letzte Protokollzeile und ohne Freigabe des Auftragsbesitzes. Ein Prozess als
PID 1 ignoriert jedes Signal ohne eigenen Handler, und dieses Image erbt
`STOPSIGNAL SIGQUIT`; deshalb einmal belegen, dass der Worker antwortet:

```bash
time docker compose stop deploy-worker
docker inspect --format '{{.State.ExitCode}}' "$(docker compose ps -q deploy-worker)"
```

Erwartet wird ein Bruchteil einer Sekunde und Exitcode 0. Dauert es die volle
Frist und steht dort 137, wurde das Kommando in eine Shell verpackt (dann ist die
Shell PID 1) oder dem Image fehlt `pcntl`.

### Create-Rauchtest vor der Produktivfreigabe

Der Volltest belegt Zugang und Umgebung, nicht das Anlegen einer VM. Vor der
Freigabe deshalb einmal einen echten `create`-Auftrag über eine Wegwerf-Mission
fahren und dabei drei Dinge belegen, nicht annehmen:

1. **Der Fortschritt kommt laufend an.** Im Auftragsprotokoll muss je VM eine
   Zeile `[n/total] RUN|POLL|DONE create <Name>` erscheinen, und zwar während der
   Auftrag läuft, nicht erst an seinem Ende. Erscheint alles gesammelt am Schluss,
   ist die Ausgabe wieder gepuffert; dann nicht die Zeitbudgets erhöhen, sondern
   die Ursache suchen.
2. **Eine lange Platte ist der interessante Fall.** Mindestens eine VM mit Eager
   Zeroed Thick in einer Größe, deren Anlegen deutlich über der Leerlaufgrenze
   liegt. Der Auftrag darf dabei nicht abbrechen, weil er weiterhin regelmäßig
   nachfragt.
3. **Der Host bleibt sauber.** Nach dem Auftrag auf dem Ansible-Host prüfen, dass
   unter `/tmp/virtusphere-job-*` nichts von diesem Auftrag zurückbleibt.
   Bleibt etwas liegen, sagt das Protokoll auch, warum: Ein Schritt, der nie
   zurückgemeldet hat, wird bewusst nicht aufgeräumt, weil unter einem laufenden
   Playbook zu löschen genau den Beweis zerstört, um den es geht.

Danach die Wegwerf-VMs gezielt und einzeln am Host entfernen, niemals über ein
Namenspräfix.

---

## Schritt 1: Stack hochfahren

1. Repo auf den Ubuntu-Host holen (Branch `main`), als Betriebskonto und ohne
   `sudo`. Erreicht der Host das Git-Repository nicht, kommt der Code als Bundle,
   siehe „Code auf den Host bringen“ am Ende dieses Dokuments.
2. `.env` anlegen, und zwar als **Kopie von `.env.example`**, nicht von Hand
   getippt. Jeden Schlüssel der Vorlage stehen lassen: `docker compose` bricht
   beim Parsen ab, wenn einer fehlt, den es ohne Vorgabewert einsetzt.

   | Schlüssel | Was zu tun ist |
   |---|---|
   | `APP_ENV` | auf dem vorgesehenen Betriebswert lassen; kein Secret, aber Teil der expliziten PHP-/Workerumgebung |
   | `APP_KEY`, `DB_PASS`, `MYSQL_ROOT_PASSWORD` | starke, eigene Werte; EnvBoot prüft die App-Secrets, der MySQL-Bootstrap beide DB-Passwörter vor dem Serverstart |
   | `APP_BIND_IP` | siehe unten, der am leichtesten übersehene Wert |
   | `WEB_HTTP_PORT` | `8021` bestätigen (die Portadresse des Portals) |
   | `WEB_HTTPS_PORT`, `PMA_PORT` | stehen lassen; ohne sie startet der Stack nicht, auch wenn HTTPS noch aus ist und phpMyAdmin nicht läuft. `PMA_PORT` ist der Port, auf dem phpMyAdmin **auf dem Host** erreichbar ist, nicht der Datenbankport |
   | `DB_NAME`, `DB_USER`, `DB_HOST`, `DB_PORT` | unverändert übernehmen; MySQL legt die Datenbank daraus an |
   | `APP_PUBLIC_BASE_URL` | auf den echten Hostnamen oder die IP setzen, siehe unten |

   **`APP_BIND_IP` ist der Schritt, der am leichtesten übersehen wird.** Der
   Vorlagenwert ist `127.0.0.1`, und damit bindet der Webserver ausschließlich an
   das Loopback-Interface: der Stack ist vollständig gesund, jede hostlokale
   Probe (`curl http://127.0.0.1:8021/portal/health.php`) antwortet, und aus dem
   LAN ist das Portal trotzdem nicht erreichbar. EnvBoot prüft diesen Wert als
   einzigen nicht, weil jeder Wert technisch gültig ist. Für den produktiven
   Betrieb also die LAN-Adresse des Hosts eintragen (oder `0.0.0.0` für alle
   Interfaces) und in Schritt 4 von einem **anderen** Rechner aus prüfen.

   `APP_PUBLIC_BASE_URL` trägt in der Vorlage den
   Beispielhostnamen `virtusphere.lan`. Dieser Name ist nicht dekorativ: der
   Ansible-Host baut daraus seine Rückrufadresse für die MAC-Meldung. Er muss im
   DNS des Deploy-Netzes auflösbar sein, sonst läuft der Deploy sauber durch und
   die MAC-Adressen kommen nie an. Wenn kein DNS-Eintrag existiert, hier die IP
   eintragen.

   Das erste Admin-Konto entsteht in Schritt 4.1, **nach** den Migrationen. Wer
   `SEED_ADMIN_USER` und `SEED_ADMIN_PASSWORD` schon hier in die `.env` schreibt,
   bekommt es von `Docker/scripts/setup.sh` gleich mit angelegt. Das Skript
   streicht `SEED_ADMIN_PASSWORD` danach aus der `.env` und erzeugt den Stack neu,
   damit das Passwort weder in der Datei noch in der PHP-Umgebung bleibt; auf
   einem Produktionshost ist der Weg in Schritt 4.1 trotzdem der bessere, weil das
   Passwort dort gar nicht erst in eine Datei kommt.

3. Auf einem Linux-Host zuerst Schritt 1a ausführen. Dann den Stack starten und
   **alle fünf** Container prüfen, besonders den `maintenance-worker`:

   ```bash
   docker compose up -d
   docker compose ps
   # erwartet laufend: php, mysql, webserver, deploy-worker, maintenance-worker
   ```

   Fehlt `maintenance-worker`, ist die Compose-Datei veraltet (`git pull`
   nachziehen).

## Schritt 1a: Stolpersteine auf einem echten Linux-Host

Auf Docker Desktop (Entwicklung) treten diese drei nicht auf, auf einem nackten
Linux-Host schon. Der Fix lebt in einer lokalen `docker-compose.override.yml`
(gitignored, nicht im Repo) plus einem `chmod`; ohne ihn startet der Stack nicht
oder die SSH-Sitzung friert ein. Die Override-Datei ist ab ihrem ersten Bestehen
Teil des Config-Archivs von `scripts/backup.sh`, denn ein Restore ohne sie bringt
genau diesen Host nicht hoch. Der `chmod` ist es **nicht**: Verzeichnisrechte sind
Hostzustand, den kein Archiv trägt, und deshalb steht er in
`docs/operations/backup.md` als Restore-Schritt.

1. **Bind-Mount-Rechte.** `Docker/WebAPI/logs` muss für PHP und beide Worker,
   alle als uid 33, schreibbar sein. Gehört es nur dem SSH-User, crash-loopen PHP
   und Worker (`Log directory is not writable`). Vor dem Start `chmod 0777` auf
   dieses Verzeichnis. Wer den überwachten Bereitstellungsprozess nutzt
   (`docker-compose.supervisor.yml`), legt zusätzlich `Docker/WebAPI/var`
   an und übergibt es uid 33 (`sudo install -d -o 33 -g 33 -m 0700
   Docker/WebAPI/var`). nginx schreibt Access-/Error-Ausgaben in stdout/stderr; dafür
   gibt es keinen schreibbaren Host-Logmount mehr. Docker Desktop umgeht
   Bind-Mount-Rechte über seine VM, ein Linux-Host nicht. Dieselbe
   uid-33-Eigentümerschaft gilt für alles, was der PHP-Container dort anlegt: zum
   Lesen einer solchen Datei vom SSH-User aus braucht es `sudo cat`.
2. **Docker-Default-Subnetz.** `docker compose up` legt jedes Netz des Stacks
   mit einem Subnetz aus Dockers Standardbereich (`172.x`) an. Liegt die IP, über
   die du per SSH verbunden bist, in einem dieser Bereiche, routet der Host die
   Antwortpakete in die Docker-Bridge und die SSH-Sitzung friert ein. Der Stack
   hat zwei Netze: `default` (Datenbank, PHP, Worker, phpMyAdmin) und `front`
   (nur Webserver und PHP, Netztrennung C-07). In der Override für **beide** je
   ein eigenes, unbenutztes Subnetz pinnen, zum Beispiel:

   ```yaml
   networks:
     default:
       ipam:
         config:
           - subnet: <freies-/24-fuer-default>
     front:
       ipam:
         config:
           - subnet: <freies-/24-fuer-front>
   ```

   Die Platzhalter durch zwei freie private /24 ersetzen, die das LAN nicht
   nutzt. Die beiden Subnetze dürfen sich nicht überschneiden und keines darf das
   Netz enthalten, aus dem SSH kommt. Vor jedem `up` belegt
   `sh scripts/check-compose-network-pins.sh`, dass jedes Netz der wirksamen
   Konfiguration gepinnt ist: erwartet `gepinnt=ja` für `default` und `front`
   und am Ende `OK`. Das Skript nennt nur Netznamen, nie ein Subnetz. Recovery bei
   bereits eingefrorener Sitzung: neu verbinden, `docker compose --profile tools down`
   (entfernt die Netze; ohne das Profil hält ein gestartetes phpMyAdmin
   `default` fest), Override ergänzen, Prüfschritt, neu hoch.
3. **Proxy-Variablen im Container.** Injiziert der Docker-Client
   (`~/.docker/config.json`) einen `HTTP_PROXY`, erben ihn alle Container. Der
   nginx-Healthcheck-`wget` schickt seinen Loopback-Aufruf dann durch den Proxy
   (`502`, webserver dauerhaft unhealthy, obwohl das Portal per `curl` mit `302`
   antwortet); und Deploy-Worker → ESXi/MECM/Ansible (LAN!) liefen fälschlich
   über den Proxy. In der Override die vier Proxy-Variablen
   (`HTTP_PROXY`/`HTTPS_PROXY` groß und klein) je Service leeren und den
   webserver-Healthcheck-Test auf `wget -Y off` setzen.

Start-Reihenfolge, die funktioniert: PHP-Log-`chmod`, Override anlegen,
`sh scripts/check-compose-network-pins.sh` (Exit 0),
`docker compose up -d --force-recreate --wait`, dann Schritt 2.

Restrisiko der Netztrennung: phpMyAdmin liegt mit PHP im Netz `default` und
erreicht damit weiter den FPM-Port. Der Webserver erreicht dagegen nur PHP,
weder MySQL noch die Worker.

## Schritt 2: Migrationen gegen die frische Produktions-DB

Dies ist der am höchsten eingeschätzte ungetestete Pfad (`struktur.sql` und
`migrate.php` müssen zur selben Zielform konvergieren).

Die Befehle laufen im Projektverzeichnis (dort liegt die `docker-compose.yml`);
`docker compose exec` ist unabhängig vom Containernamen, der am Ordnernamen hängt.

```bash
docker compose exec -T php php /var/www/html/lib/migrate.php --status
docker compose exec -T php php /var/www/html/lib/migrate.php        # falls offen
docker compose exec -T php php /var/www/html/lib/migrate.php --check # muss sauber melden
```

Erwartet: `--check` meldet `migrations pending=0` und keine Drift. Die Anzahl
steht hier bewusst nicht: sie wächst mit jeder Migration, und eine Zahl im
Runbook lässt eine korrekte Installation falsch aussehen. Der Befehl ist die
Aussage. (Auf ansible-host am 2026-07-22 einmal produktiv bestätigt.)

## Schritt 3: Backup einrichten (vor dem ersten echten Datenbestand)

Backup/Restore folgt ADR-0017. Der Dump enthält die komplette
Anwendungsdatenbank (`--databases`, nicht `--all-databases`); neue Tabellen sind
damit automatisch mitgesichert.

```bash
sudo sh scripts/install-backup-schedule.sh     # täglicher Zeitplan, läuft als root
sudo sh scripts/backup.sh                      # Erstsicherung, Ablage/Runbook siehe docs/operations/backup.md
sh scripts/install-backup-schedule.sh --show   # Zeitplan steht
```

Beide mit `sudo`: Der Zeitplan läuft als `root`, und `Docker/backups` gehört
danach `root`; jeder spätere Lauf von Hand braucht deshalb ebenfalls `sudo`. Ohne
Zeitplan gibt es kein automatisches Backup, auch wenn die Erstsicherung gelungen
ist; die Backup-Karte unter Einstellungen zeigt beim Zeitplan dann „Nicht gemeldet“.

Verschlüsselung: Zertifikat im Portal hinterlegen (Einstellungen > System >
Backup) und optional seinen SHA-256-Fingerabdruck als
`VIRTUSPHERE_BACKUP_RECIPIENT_SHA256` in `.env` festschreiben. Danach
`sudo sh scripts/backup.sh` von Hand laufen lassen; die Statuszeile zeigt
`encrypted` gleich `true` und als `recipient_sha256` denselben Fingerabdruck
(`docs/operations/backup.md`, Abschnitt „Verschlüsselung“).

Restore-Probe (`sudo sh scripts/restore_test.sh`) mindestens einmal ausführen,
bevor produktive Daten entstehen. Ist das Backup verschlüsselt, läuft die Probe auf
einem Rechner mit dem privaten Schlüssel (`VIRTUSPHERE_BACKUP_PRIVATE_KEY`,
[Backup](backup.md)).

## Schritt 3a: DB-Anwendungskonto rotieren (bei Bedarf)

Eine Passwortrotation braucht ein Wartungsfenster und ein aktuelles Backup.
Das kurze Fenster zwischen DB-Änderung und Container-Neustart liefert
erwartungsgemäß HTTP 503; deshalb die folgenden Schritte ohne Pause ausführen:

1. Interaktiv in MySQL anmelden und das Anwendungskonto ändern:
   `ALTER USER '<DB_USER>'@'%' IDENTIFIED BY '<neues Passwort>';`
2. `DB_PASS` in der produktiven `.env` sofort auf denselben Wert setzen.
3. Die DB-Clients mit der neuen Umgebung neu erzeugen:

   ```bash
   docker compose up -d --force-recreate --no-deps php deploy-worker maintenance-worker
   docker compose restart webserver
   ```

   Der Webserver-Neustart ist erforderlich: nginx löst den Namen des neu
   erzeugten PHP-Containers beim eigenen Start auf; ohne Neustart kann trotz
   gesundem PHP-Container ein HTTP 502 zurückbleiben.
4. Mit `docker compose ps`, `health.php`,
   `docker compose exec -T php php /var/www/html/lib/migrate.php --check`
   und den Container-Logs prüfen.
5. Beim Rollback Passwort und `.env` in umgekehrter Reihenfolge zurücksetzen
   und anschließend dieselben Container erneut erzeugen bzw. neu starten.

## Schritt 4: Admin & Portal-Grundfunktion

1. **Erstes Admin-Konto anlegen.** Eine frische Datenbank enthält **keinen**
   Benutzer, und das Portal legt von sich aus keinen an: ohne diesen Schritt gibt
   es niemanden, der sich anmelden kann. Es gibt genau zwei Wege, und bei beiden
   setzt du das Passwort selbst.

   ```bash
   read -rs ADMIN_PW && printf '%s\n' "$ADMIN_PW" | docker compose exec -T php \
     php /var/www/html/lib/seed.php admin admin@example.lan
   ```

   `read -rs` fragt das Passwort verdeckt ab, Enter beendet die Eingabe. `seed.php`
   liest es von STDIN, es steht also weder in der Befehlszeile noch in der
   Shell-Historie. Das zweite Argument ist die E-Mail-Adresse des Kontos.

   Der zweite Weg: `SEED_ADMIN_USER` und `SEED_ADMIN_PASSWORD` in der `.env`
   setzen (in `.env.example` als Kommentar vorbereitet), dann legt
   `Docker/scripts/setup.sh` das Konto beim Hochfahren mit an; ohne beide Werte
   überspringt es den Schritt mit einer Meldung. Nach dem Anlegen streicht es
   `SEED_ADMIN_PASSWORD` aus der `.env` und erzeugt den Stack neu. Auf einem
   Produktionshost ist der `docker compose exec`-Weg trotzdem der bessere, weil das
   Passwort dort gar nicht erst in eine Datei kommt.

   Beide Wege legen **genau ein** Konto an, Rolle `admin`, mit
   `must_change_password=1`: die erste Anmeldung erzwingt ein neues Passwort, das
   gesetzte gilt also nur für diesen einen Login. Existiert schon ein Benutzer,
   meldet `seed.php` „users already exist" und ändert nichts, der Aufruf ist also
   gefahrlos wiederholbar und kann kein bestehendes Passwort überschreiben.
2. **Portal im Browser öffnen:** `http://<APP_BIND_IP oder Hostname>:<WEB_HTTP_PORT>/`,
   mit den Vorlagenwerten also `http://virtusphere.lan:8021/`. Die Wurzel leitet
   auf die Anmeldung um. **Von einem anderen Rechner aus prüfen**, nicht per
   `curl` auf dem Host: eine hostlokale Probe beantwortet nicht die Frage, ob
   `APP_BIND_IP` aus dem LAN erreichbar ist (Schritt 1.2). Bleibt die Verbindung
   aus, während `docker compose ps` alles gesund zeigt und `curl` auf dem Host
   antwortet, ist genau dieser Wert die Ursache.
3. **Portal-Smoke-Test** (rein WebApp, noch ohne MECM) als vollständigen
   Admin-Klickpfad ausführen: Erstanmeldung und Passwortwechsel → Dashboard →
   Portal-Hilfe → Zugangsdaten → Einstellungen/Bereitstellung → Kataloge und
   Inventar → Mission anlegen → VM anlegen → Paket verknüpfen → Deploy-Liste →
   Systemstatus → Logs. Damit sind Navigation, Sessions, CSRF, RBAC und i18n
   einmal produktiv bestätigt. Die kontextsensitive Portal-Hilfe erklärt die
   Bedienung; die Betriebs-Runbooks liegen im Projektordner auf dem Server.
4. **IP-Freigaben füllen** (Einstellungen → Machine-API → IP-Freigaben). Die Maschinen-
   Schnittstelle ist per Allowlist gesperrt: MECM- und Ansible-Zugriffe von einer
   nicht freigegebenen IP bekommen **403**, ohne dass im Portal etwas kaputt aussieht.
   Eine frische Datenbank kennt keinen Eintrag. Eine migrierte Bestands-DB
   behält ihre Einträge ohne Rolle; einen Eintrag `127.0.0.1` aus früheren
   Installationen in den Einstellungen löschen, er gehört zu keinem Host. Eintragen:

   | IP und Rolle | Wofür | Sonst |
   |---|---|---|
   | MECM-Server, Rolle MECM-Server | `mecm-api.php?action=getDeviceList`, `mecm_packages.php`, `mecm_updateid.php`, `mecm_report.php` (Heartbeat, Laufberichte) | Device-Sync, Paket-Sync, MECM-IDs und Heartbeats bleiben aus |
   | Ansible-Host, Rolle Ansible-Host | `db_importMAC.php` (`upload_mac_list.py` meldet die MACs zurück), `deploy_vm_touch.php` | Deploy läuft, aber keine MAC kommt an, damit keine MECM-Übergabe |
   | Client-VMs, die Paketberichte senden, Rolle Client | `mecm_report.php?action=reportPackageRun` (der Paketwrapper meldet jeden Paketlauf) | Paketberichte kommen nicht an (403); Konfiguration, Phasen und Bestätigung laufen über die MAC weiter |

   Die ausgerollten Client-VMs brauchen für Konfiguration, Phasenmeldungen und
   Bestätigung **keinen** Eintrag: `mecm-api.php?action=getDeviceInfos`,
   `mecm_report.php?action=reportPhase` und `mecm_client_ack.php` lassen dafür
   alternativ eine im Portal bekannte MAC-Adresse als Ausweis gelten. Paketberichte
   gelten nur per IP, daher die Client-Zeile oben. Ob der Ansible-Host-Eintrag stimmt, beweist der Zugangstest
   („Volltest" beim Ansible-Zugang): fehlt er, endet die Prüfung als Warnung mit der
   IP, die hier einzutragen ist. Jeder Eintrag erreicht nur die Endpunkte seiner Rolle (K20); Einträge ohne Rolle aus einem älteren Stand gelten bis zur Zuordnung für alle Endpunkte und werden im Systemstatus gezählt.
5. **HTTP vs. HTTPS** entscheiden: Start ist HTTP-first im LAN; HTTPS läuft
   später über den Admin-Config-Flow (ADR-0012, Runbook
   `docs/operations/https.md`).

## Schritt 5: MECM-Server anbinden (erster echter Funktionstest)

Vorher prüfen, ob der MECM-Installer dieses Stands freigegeben ist:
`grep -n "throw 'MC01" Powershell-MECM/install-VirtuSphere-MECM.ps1`. Zeigt die
Ausgabe eine Zeile, bricht die Erstinstallation vor jeder Änderung ab; dann ist
dieser Schritt auf diesem Stand nicht ausführbar, und der Grund steht am
Anfang von [MECM-Integration](mecm-integration.md). Portal und Ansible-Kette
funktionieren ohne MECM weiter.

1. **Installer auf dem MECM-Server** ausführen:
   `Powershell-MECM/install-VirtuSphere-MECM.ps1`. Er schreibt die Registry
   `HKLM:\SOFTWARE\VirtuSphere\MECM` (Vererbung aus, Vollzugriff nur SYSTEM und
   Administratoren), legt Ordner an, kopiert die Skripte und registriert die vier
   selbstheilenden Aufgaben (Devices Sync, Packages Sync, Package Import, Site
   Health; alle SYSTEM, je zwei Trigger (AtStartup und stündliche Wiederholung), `MultipleInstances IgnoreNew`,
   `ExecutionTimeLimit=PT0S`). Provider und Site-Health-Intervall
   (`MECM_ProviderMachine`, `SiteHealthIntervalSeconds`) sind Registry-Werte, keine
   Portal-Einstellungen. Die von oben nach unten ausführbare Anleitung für
   DNS-/IP-Variante, Freigaben, DP-Gruppe, Server- und Client-Installer steht im
   Abschnitt „Admin-Runbook: MECM erstmals anbinden“ in
   `docs/operations/mecm-integration.md`; technische Details stehen zusätzlich in
   `Powershell-MECM/README.md`.
2. **MECM-Server-IP im Portal freischalten**, falls in Schritt 4 nicht schon
   geschehen: Einstellungen → Machine-API → IP-Freigaben. Der Installer meldet 403 mit genau
   diesem Hinweis, falls vergessen.
3. **Optional: Report-Token** im Portal generieren (Einmal-Anzeige). Den Installer
   ohne `-ReportToken` starten, dann fragt er ihn verdeckt ab (nicht als Klartext-
   Argument übergeben). Ohne Token laufen die Skripte ungehindert. Der Token betrifft
   nur die Server-Berichte (`heartbeat`/`reportRun`); die Client-Phasen brauchen ihn
   nicht (Auth per bekannter MAC), er muss also nicht auf die ausgerollten VMs.
   Absicherung: `docs/operations/mecm-integration.md`
   (Abschnitt „Absicherung des ReportToken").
4. **Verifikation Systemstatus** (Portal → Systemstatus): Alle vier Aufgaben laufen
   als SYSTEM und melden. Die drei Sync-Quellen zeigen `started`/`completed` mit
   korrekten Zählern (Untergruppe „VirtuSphere-MECM-Integration"), die Site-Health-
   Aufgabe zeigt den Standortzustand korrekt (Untergruppe „MECM-Site-Status":
   OK, Warnung, „Eingeschränkt“ wenn nur unterstützende Teile kritisch sind,
   sonst „Kritisch“, mit den betroffenen Rollen und Komponenten). Es
   wird **kein** MECM-Ziel als Prüfziel ins Portal getippt und **kein** grüner
   Netzwerkpfad erwartet: das Portal spricht MECM nicht aktiv an. Gegenproben:
   - Provider-Zugriff verweigern oder falschen Provider setzen: MECM-Site wird grau
     (Providerfehler), **nicht** „MECM kritisch".
   - Einen Sync-Task beenden: nur die Integration wird stale/rot, MECM-Site bleibt
     unberührt.
   - Site-Health-Task beenden: nur MECM-Site wird gelb („Warnung“) oder grau
     („Veraltet“), nie rot; die Integration bleibt grün.

   Das ist die erste echte Abnahme von Rückkanal, Wartungsdienst und MECM-Anbindung.

> **Rollout-Reihenfolge (der Zwischenzustand ist erwartet):** Zuerst Portal und
> Migration `0025_mecm_result_reporting` deployen (der Maintenance-Worker wird dabei
> neu erzeugt, damit kein alter Probe-Code weiterläuft), dann den aktualisierten
> Installer ausführen. Zwischen Portal-Deploy und Installer-Lauf akzeptiert das
> Portal noch alte Heartbeats und zeigt die betroffenen Sync-Quellen gelb als
> „Alte Skriptversion: Ergebnis nicht bestätigt". Erst nach Bestätigung der vier V2-Quellen und
> der getrennten Badges eine eventuell vorhandene Firewallfreigabe
> Portal → MECM:445 entfernen. Nicht „neue Skripte zuerst": ein altes Portal kennt
> `reportRun` nicht und lehnt die Berichte mit HTTP 400 ab.

## Schritt 6: Paket-Pipeline (hier liegt das Datenverlust-Risiko)

1. **Autoimporter + Packages-Sync live** beobachten: `config.json`-Ordner
   (`D:\VirtuSphere\Packages\files`) → Katalog füllt sich in `deploy_packages`.
   Wildcard-Fix und `WhetherOrNotUserLoggedOn` werden hier erstmals real getestet.
   Eine neue Application entsteht nur für eine `version` aus Zahlen und Punkten, die
   höher ist als jede vorhandene desselben Produkts. Geänderte Dateien bei gleicher
   `version` ändern nichts in MECM; der Systemstatus meldet „Dateien geändert, Version
   nicht angehoben“.
2. **Schutzschwelle** gegen die reale Kataloggröße prüfen (Default 30 %, Portal →
   Einstellungen → Paket-Sync-Schutzschwelle) und bei Bedarf anpassen.
3. **Retire statt Löschen** einmal bewusst provozieren (`version` in der
   `config.json` anheben) und
   prüfen, dass VM-Zuweisungen erhalten bleiben und nicht umgehängt werden, der
   VM-Editor „Update verfügbar“ zeigt, Vorlagen-VMs der neuen Version gefolgt
   sind und das Log „Zurückgezogene Paketversion weiter zugewiesen“ enthält.
4. **ACL der Content-Ordner prüfen (Abnahmepunkt, nicht nur Warnung).** Sowohl die
   paketeigene `install.ps1` (Paket-Pipeline) als auch die vier Client-Skripte
   laufen als SYSTEM mit `-ExecutionPolicy Bypass` aus ihrer ContentLocation. Ist
   einer der Content-Ordner für normale Benutzer beschreibbar, ist das
   Codeausführung als SYSTEM auf jedem Client. Betrifft **beide** Bereiche:
   - Paket-Pipeline: `D:\VirtuSphere\Packages\files`
   - Client-Content: `D:\VirtuSphere\Base\Packages`

   Beide Installer *warnen* nur (sie fassen DP-Freigaben nicht automatisch an); die
   Härtung ist ein manueller Go-live-Schritt. Schreibrechte auf Administratoren und
   SYSTEM begrenzen, `Users`/`Authenticated Users`/`Everyone` höchstens auf Lesen,
   und mit `icacls` gegenprüfen, dass keiner dieser drei ein `(W)`/`(M)`/`(F)` hat:

   ```
   icacls "D:\VirtuSphere\Packages\files"
   icacls "D:\VirtuSphere\Base\Packages"
   ```

   Ist `D:\VirtuSphere` eine Freigabe, gilt effektiv die restriktivere der beiden
   ACL-Ebenen (Freigabe *und* NTFS): eine „Everyone: Vollzugriff"-Freigabe ist
   unkritisch, solange NTFS normale Benutzer auf Lesen beschränkt.

## Schritt 7: Client-Deployment (erster echter Funktionstest)

1. **DNS-Eintrag** `virtusphere.lan` → Ubuntu-Host-IP im Deploy-Netz muss
   existieren (sonst greift nur die hartkodierte IP-Fallback-Stufe).
2. **Eine Test-VM durch alle vier Phasen** ausrollen
   (heute ausgerollt: `getinfo → hostname → staticip → disks`) und die Einträge
   im Abschnitt „Client-Phasen (Bereitstellungsfortschritt)“ auf „VM bearbeiten“ mitverfolgen. Der Zielgraph
   `client_getInfos → client_hostname → client_VMDisksOnline → client_staticip` ist
   im Packaging verdrahtet, aber noch nicht freigegeben; die Portal-Anzeige bleibt
   bei `getinfo`, `hostname`, `staticip`, `disks`.
3. Dabei real bestätigen: staticip-Idempotenz (ein Re-Run bricht nicht
   ab), ehrlicher Erfolgsstatus, getinfo-Stale-Registry-Bereinigung,
   Set-VMDisksOnline-try/finally.

## Schritt 8: Datenqualität gegen echten Bestand

Reale VM-/Missionsnamen und MAC-Adressen gegen die neuen Regeln prüfen:
NetBIOS-Hostname ≤15 Zeichen (Bestandsschutz greift), globale VM-Namen-
Eindeutigkeit, MAC-Kanonisierung und Dubletten-Guard. Prüfen, ob Bestandsdaten
Warnungen auslösen, und diese bereinigen.

Vor der Freigabe kommt der Netzwerk-/MAC-Bestandsnachweis hinzu:

1. Backup und Restore-Check ausführen, alle Writer und externen MECM-Aufgaben
   drainieren beziehungsweise pausieren und Migration 0046 nur im gemeinsamen
   Wartungsfenster anwenden. Vorher/nachher Zeilenzahlen, DDL-Eigenschaften,
   freien Datenbankplatz und `migrate.php --check` dokumentieren.
2. Jeden ESXi-Zugang neu inventarisieren. Je Datacenter, Datastore und
   Portgruppe getrennt Semantik 2, positive Evidenz oder answered-empty sowie
   den letzten Versuch im Systemstatus prüfen. Ein Gesamterfolg ersetzt keinen
   fehlgeschlagenen Kindnachweis.
3. Das read-only Bestandsaudit über denselben Netzwerkowner ausführen. Es nennt
   Mission, VM, exakten VLAN-Namen und Interface-IDs, aber keine MAC, IP oder
   Zugangsdaten. Leere beziehungsweise exakt doppelte Namen und case-ähnliche
   WDS-Werte fachlich klären; nichts automatisch umschreiben.
4. Im isolierten QA-Stack einen gültigen Zwei-NIC-Canary und einen
   Duplicate-Canary ausführen. Beim negativen Fall müssen Queue und Worker null
   Uploads, null SSH und null Jobzeilen einer gestaffelten Gruppe belegen.
5. Am autorisierten Standort nur die fachlich bestätigte betroffene VM mit dem
   berechneten Export-Retry-Scope canaryen. Kein Create oder Powercycle der
   ganzen Mission. Identischer aktiver Zweitcallback muss 200/no-op,
   abweichender oder terminaler Zweitcallback 409 ohne Domainwrite liefern.

Bei einem fehlenden Standortzugang wird dieser reale Canary nicht simuliert und
nicht als grün eingetragen. Die lokale Revision bleibt dann vollständig
fail-closed.

## Code auf den Host bringen

Dieser Abschnitt betrifft nur die **erste** Übertragung des Codes. Jedes spätere
Release folgt dem [Update-Runbook](update.md): Dort stehen Reihenfolge,
Backup, Image-Sicherung und Rückweg, die ein einfaches `git pull` mit Neustart
nicht abdeckt. Der verbindliche Kompatibilitätsvertrag steht in
[Upgrade und Recovery](upgrade-recovery.md).

Der Projektordner gehört dem Betriebskonto. Nichts darin mit `sudo` klonen oder
entpacken: Dateien, die `root` gehören, lassen das nächste Update scheitern.

**Host erreicht das Git-Repository:** direkt klonen.

```bash
git clone <repository-url> /opt/VirtuSphere-v2-WebApp
```

**Host erreicht das Git-Repository nicht:** Der Code kommt als `git bundle`,
nie als per `scp -r` kopierter Repository-Ordner: Ein abgebrochener
Verzeichnisbaum sieht vollständig aus, und Git legt seine Packs schreibgeschützt
an, sodass ein zweiter Versuch genau an der Objektdatenbank scheitert. Auf der
Entwicklungsmaschine bündeln; `HEAD` muss mit ins Bundle, sonst klont es ohne
Branch und mit leerem Arbeitsbaum:

```bash
git bundle create virtusphere-main.bundle HEAD main
git bundle verify virtusphere-main.bundle
```

Gibt es im Netz des Hosts einen internen Git-Server, das Bundle zuerst dorthin
spiegeln und den Projektordner von dort klonen; spätere Releases kommen dann als
kleines Delta-Bundle über denselben Weg ([Update-Runbook](update.md),
Schritt 2.2). `git clone` setzt `origin` auf die Bundle-Datei, deshalb
`set-url` statt `remote add`:

```bash
git clone /pfad/zu/virtusphere-main.bundle /home/<betriebskonto>/vs-transfer
cd /home/<betriebskonto>/vs-transfer
git remote set-url origin <interner-git-server>/VirtuSphere-v2-WebApp.git
git push origin main
git clone <interner-git-server>/VirtuSphere-v2-WebApp.git /opt/VirtuSphere-v2-WebApp
```

Ohne internen Git-Server direkt aus dem Bundle klonen und danach `origin`
entfernen oder auf den künftigen Transportweg setzen.

Der Anwendungscode liegt per Bind-Mount im Container
(`./Docker/WebAPI:/var/www/html`). Ein Pull ist deshalb sofort wirksam, auch bei
laufenden Workern und ohne die Images, die ein neues Release vielleicht
verlangt. Genau deshalb gehört jedes spätere Pull in das Wartungsfenster des
Update-Runbooks.

Ändert ein Release den Machine-API-Vertrag, gilt die Reihenfolge: erst Portal und
Migration, dann die Skripte auf den Integrationsservern. Ein altes Portal lehnt
neue Aktionen mit HTTP 400 ab, ein neues Portal nimmt alte Meldungen weiter an.

## Offene Entscheidungen & Restrisiken

| Punkt | Status |
|---|---|
| Alt-Credential aus der Git-Historie (Schritt 0) | **muss rotiert werden**, unabhängig vom Löschen der Datei |
| Admin-Passwort (Schritt 4) | Entscheidung des Betreibers |
| PowerShell (MECM-Server und Clients) | Restrisiko deutlich gesunken (ADR-0029: PSScriptAnalyzer + Pester in CI, MAC-Kanonisierung sprachübergreifend gepinnt), aber der erste echte MECM-Lauf bleibt die Bewährungsprobe: Collections, Task Sequences und WMI sind weiter ungetestet |
| Portal auf HTTPS umstellen | Die PS-Skripte unterstützen es (`Scheme`-Registry-Wert, `-Scheme`-Parameter im Installer). Wer HTTP **abschaltet**, muss den Wert auf `https` setzen, sonst steht die MECM-Integration und die PXE-Client-Kette still |
| Frische-DB-Migration (Schritt 2) | zweithöchstes Risiko: Konvergenz nie produktiv gelaufen |
| Deploy-Worker/Ansible gegen echtes ESXi | Teil des ungetesteten Kerns, nicht nur MECM |
| Paket-Schwellwert 30 % | gegen reale Kataloggröße bestätigen (Schritt 6) |

## Verweise

- Betrieb der MECM-Integration im Detail: `docs/operations/mecm-integration.md`
- Backup/Restore: `docs/operations/backup.md`
- MECM-Server-Skripte & Aufgaben: `Powershell-MECM/README.md`
- Client-Anwendungen: `Powershell-MECM/clients/README.md`

Der Ansible-Volltest kann zusätzlich automatisch laufen. Intervall, Aktivierung und Diagnose: [Automatischer Ansible-Volltest](ansible-full-test.md).
