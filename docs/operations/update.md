# System aktualisieren (Update-Runbook)

Dieses Runbook bringt eine **laufende** VirtuSphere-Installation auf einen neueren
Stand. Es ist für Administratoren geschrieben, die das System nicht täglich
betreuen: Jeder Schritt sagt, was er tut, was danach zu sehen sein muss und wann
anzuhalten ist. Es gilt für jede Installation, ob mit oder ohne Internetzugang,
ob der Code aus Git oder aus einem Archiv kommt.

Nicht hier: die **Erstinstallation**. Dafür gelten
[Installationsanleitung](../INSTALLATION-ANLEITUNG.md) (Host mit Netz),
[Offline-Installation](offline-install.md) (Host ohne Netz) und danach
[Go-Live](go-live.md). Welche Kombinationen aus altem und neuem Stand zulässig
sind und warum, steht in [Upgrade und Recovery](upgrade-recovery.md); dieses
Runbook setzt genau diesen Vertrag in Befehle um.

## Begriffe

| Begriff | Bedeutung |
|---|---|
| Docker-Host | der Linux-Rechner mit Portal, Datenbank und den beiden Diensten (Docker Compose) |
| Ansible-Host | der Linux-Rechner, auf dem die Playbooks gegen ESXi laufen; kann derselbe Rechner sein |
| MECM-Server | der Windows-Server mit den vier VirtuSphere-Aufgaben in der Aufgabenplanung |
| Projektordner | das Verzeichnis mit `docker-compose.yml` auf dem Docker-Host. In den Befehlen steht dafür `/opt/VirtuSphere-v2-WebApp`; auf einem anderen Host den eigenen Pfad einsetzen |
| Betriebskonto | das Linux-Konto, unter dem Sie Docker-Befehle ausführen und dem der Projektordner gehört (nicht `root`) |
| Release | ein ausgelieferter Stand mit Release-Nummer `JJJJ.MM.N` aus genau einem Git-Commit. Die Nummer steht in `Docker/WebAPI/lib/VERSION`, im Portal unter Einstellungen > Version und im Offline-Bundle in `provenance.json`; den Commit nennt `git log -1` oder `provenance.json` |
| Offline-Bundle | das Paket aus `scripts/build-offline-bundle.sh` mit fertigen Images, Quellarchiv, Prüfsummen und `verify.sh` |
| Wartungsfenster | die Zeit, in der Portal und Dienste gestoppt sind; Aufträge laufen in dieser Zeit nicht |

## Welcher Weg passt zu meinem Host?

Zwei Fragen entscheiden, welche Varianten der Blöcke unten gelten:

| Frage | Variante | Kennzeichen |
|---|---|---|
| Woher kommt der Code? | **Git mit Remote**: `git fetch` erreicht das Repository | `git remote -v` zeigt eine erreichbare Adresse |
| | **Git ohne Remote**: der Code kommt als `git bundle` | Host ohne Zugang zum Repository; oft ein interner Git-Server dazwischen |
| | **Archiv**: der Code kommt als `source.tar.gz` aus dem Offline-Bundle | im Projektordner gibt es kein `.git` |
| Woher kommen die Images? | **Laden** aus dem Offline-Bundle | Host ohne Internet, kein Bauen möglich |
| | **Bauen** auf dem Host (`docker compose build`) | Host mit Internet, Basis-Images erreichbar |

Auf einem Host **ohne** Internet nie bauen: Die Basis-Images sind per Digest
gepinnt und liegen nicht im Bundle. `Docker/scripts/setup.sh` baut und ist nur
für die Erstinstallation gedacht, nicht für ein Update (es startet die neuen
Dienste vor der Migration).

## Grundregeln, die bei jedem Update gelten

1. **Nichts im Projektordner mit `sudo` entpacken oder bearbeiten.** Der
   Projektordner gehört dem Betriebskonto. Wer dort mit `sudo` entpackt, legt
   Dateien als `root` an, und das nächste Update scheitert daran. Ausnahmen sind
   nur `Docker/WebAPI/logs` (Modus 0777, Inhalt gehört uid 33),
   `Docker/WebAPI/var` (nur wo der überwachte Prozess genutzt wird, gehört uid 33),
   `Docker/mysql/mysql-data` (gehört dem
   MySQL-Container), `Docker/backups` (gehört `root`, weil der Backup-Zeitplan
   als `root` läuft) sowie `Docker/nginx/ssl` und `Docker/nginx/conf.d`, die bei
   eingerichtetem HTTPS uid 33 gehören ([HTTPS](https.md)). Diese Ordner nie dem
   Betriebskonto zurückgeben.
2. **Immer neu erzeugen, nie nur neu starten.** `docker compose up -d --no-build
   --force-recreate --wait` übernimmt Images, `.env` und Compose-Datei.
   `docker compose restart` behält die alten Container, und ein Neustart nur von
   `php` liefert HTTP 502, weil nginx die alte Adresse des PHP-Containers hält.
3. **Vor dem Austausch der Images die laufenden sichern.** Laden wie Bauen hängen
   den Namen eines Images auf das neue Image um. Ohne Backup findet der
   Rückweg das alte Image nicht mehr.
4. **Erst Backup und Restore-Test, dann alles andere.** Migrationen laufen nur
   vorwärts; das geprüfte Backup ist der einzige Rückweg.
5. **Integrationen erst nach Portal und Schema.** MECM-Skripte, Ansible-Host und
   Runner folgen dem Portal, nie umgekehrt.
6. **Bei einer unerwarteten Ausgabe anhalten.** Unter jedem Block steht, was zu
   sehen sein muss. Weicht es ab: nicht weitermachen, nicht improvisieren, erst
   klären.

## Schritt 0: Was ändert dieses Release?

Vor jedem Update klären, was das neue Release mitbringt. Am einfachsten auf einem
Rechner mit dem Git-Repository; `ALT` ist der laufende, `NEU` der Ziel-Commit:

```bash
ALT=<laufender-commit>
NEU=<ziel-commit>
git log --oneline "$ALT..$NEU" | wc -l
git diff --stat "$ALT" "$NEU" -- Docker/php Docker/mysql Docker/nginx Docker/phpmyadmin docker-compose.yml
git diff "$ALT" "$NEU" -- .env.example
git diff --name-status "$ALT" "$NEU" -- Docker/WebAPI/lib/migrations
git diff --stat "$ALT" "$NEU" -- Powershell-MECM Ansible/requirements.yml Ansible/host-cleanup Ansible/runner Docker/qa-ansible/requirements.txt
```

Was die Ausgaben bedeuten:

| Ausgabe | Folge für das Update |
|---|---|
| Änderungen unter `Docker/php`, `Docker/mysql`, `Docker/nginx` oder an `image:`-Zeilen in `docker-compose.yml` | neue Images nötig (laden oder bauen); ein reines `git pull` reicht nicht |
| neue Schlüssel in `.env.example` | vor dem Start in die `.env` des Hosts übernehmen |
| ein neues Netz im Block `networks:` von `docker-compose.yml` (zuletzt `front`, C-07) | vor dem ersten `up` in der Override pinnen ([Go-Live](go-live.md), Schritt 1a.2), sonst bekommt es ein Subnetz aus Dockers Standardbereich; Prüfschritt in 3.6 |
| neue Dateien unter `Docker/WebAPI/lib/migrations` | Wartungsfenster mit Backup und Restore-Test; die Rückkehrklasse jeder Migration steht in [Upgrade und Recovery](upgrade-recovery.md), Abschnitt „Migrationsklassen“. Steht eine neue Migration dort in keiner Klasse, gilt sie als Klasse C |
| Änderungen unter `Powershell-MECM` | Schritt 4 (MECM) beachten; erst prüfen, ob der Installer dieses Stands überhaupt freigegeben ist |
| Änderungen an `Ansible/requirements.yml`, `Ansible/host-cleanup`, `Ansible/runner` oder `Docker/qa-ansible/requirements.txt` | Schritt 4 (Ansible-Host). Aus der letzten Datei leitet das Offline-Bundle die Wheel-Pins des Hosts ab (ansible-core, pyvmomi, requests); eine neue ansible-core-Version erreicht den Host nur über das neue Bundle |

Das Ergebnis kurz notieren (Commits, neue Images ja oder nein, neue `.env`-Schlüssel,
neue Migrationen mit Klasse, MECM-Teil, einmalige Aufgaben). Die Notiz gehört zur
Releaseidentität aus [Upgrade und Recovery](upgrade-recovery.md#releaseidentität).

## Schritt 1: Bestandsaufnahme (ändert nichts)

Auf dem Docker-Host als Betriebskonto:

```bash
cd /opt/VirtuSphere-v2-WebApp
git log -1 --oneline                  # nur bei Git: der laufende Commit
git status --short                    # nur bei Git: muss leer sein
docker compose ps
docker image ls
docker compose exec -T php php /var/www/html/lib/migrate.php --check
df -h /opt /var/lib/docker
sh scripts/install-backup-schedule.sh --show
find . -path ./.git -prune -o -path ./Docker/mysql/mysql-data -prune -o -path ./Docker/backups -prune -o -path ./Docker/nginx/ssl -prune -o -path ./Docker/nginx/conf.d -prune -o -type d ! -writable -print 2>/dev/null
```

Erwartet:

- `git status --short` ist leer. Stehen dort nur Dateien unter
  `Docker/WebAPI/vendor/`, stammen sie aus einem früher entpackten
  `vendor.tar.gz`; das Verzeichnis ist versioniert und wird in Schritt 3.5 auf den
  Git-Stand zurückgesetzt. Alles andere erst klären.
- Alle Dienste laufen und sind `healthy`; `migrate.php --check` endet mit `check: ok`.
- Freier Platz für die neuen Images (das Bundle nennt die Größe; großzügig das
  Doppelte einplanen).
- `--show` zeigt einen Backup-Zeitplan. Es liest nur `/etc/cron.d`; fehlt er dort,
  einen systemd-Timer (`systemctl list-timers virtusphere-backup.timer`) und
  `sudo crontab -l` prüfen. Läuft auch dort keiner, gibt es kein automatisches
  Backup: nach dem Update einrichten ([Backup](backup.md), „Zeitplan einrichten“).
- Die `find`-Zeile gibt nichts aus. Nennt sie Ordner, gehören diese nicht dem
  Betriebskonto, und Git oder das Entpacken würden dort scheitern. Nur diese
  Ordner zurückgeben, zum Beispiel
  `sudo chown -R "$(id -un)":"$(id -gn)" Docker/WebAPI/vendor`, nie den ganzen
  Projektordner (die Ausnahmen aus den Grundregeln müssen bleiben).

Außerdem die `docker-compose.override.yml` des Hosts ansehen und sichern, falls
es sie gibt. Sie beschreibt nur diesen Host (Subnetz, Proxy-Variablen,
Healthcheck). Jeder Eintrag darin muss zur neuen `docker-compose.yml` passen; ein
Mount oder Dienst, den das neue Release entfernt hat, gehört dort heraus. Pinnt
sie das Subnetz von `default`, braucht jedes neue Netz des Release ebenfalls
einen Pin, bevor es zum ersten Mal entsteht (siehe „Netztrennung“ unter 3.5).

## Schritt 2: Release bereitstellen (kein Ausfall)

### 2.1 Offline-Bundle prüfen (nur bei Bundle)

Das Bundle in ein eigenes Verzeichnis außerhalb des Projektordners legen, zum
Beispiel `/home/<betriebskonto>/release-<commit>`. Das Bundle des **laufenden**
Release nicht löschen: Es ist der Rückweg und der Vergleichsstand für Archiv-Updates.

```bash
cd /pfad/zum/bundle
sh verify.sh
grep '"commit"' provenance.json
```

Erwartet: `verify.sh` endet mit `OK: Bundle vollstaendig offline verifiziert.`,
`provenance.json` nennt den Ziel-Commit. Bricht `verify.sh` ab, ist die
Übertragung unvollständig: neu übertragen.

### 2.2 Code bereitstellen

**Git mit Remote:** jetzt nur holen, noch nicht zusammenführen.

```bash
cd /opt/VirtuSphere-v2-WebApp
git fetch origin
git log --oneline -1 origin/main      # Ziel-Commit
```

**Git ohne Remote:** Auf dem Entwicklungsrechner ein Delta-Bundle erzeugen. Die
Spitze muss ein **Branch** sein, der auf dem Ziel-Commit steht, sonst kann der
Host ihn nicht unter einem Namen holen:

```bash
git checkout main && git pull --ff-only
git bundle create vs.bundle <laufender-commit>..main
git bundle list-heads vs.bundle       # muss refs/heads/main mit dem Ziel-Commit zeigen
```

Das Bundle auf den Host bringen (Datei, nie den Repository-Ordner per `scp -r`
kopieren: ein abgebrochener Ordner sieht vollständig aus). Gibt es einen internen
Git-Server, das Bundle in einem eigenen Klon dorthin schieben; der Projektordner
bleibt dabei unberührt:

```bash
git clone <interner-git-server>/VirtuSphere-v2-WebApp.git /home/<betriebskonto>/vs-transfer
cd /home/<betriebskonto>/vs-transfer
git bundle verify /pfad/zu/vs.bundle
git fetch /pfad/zu/vs.bundle main
git merge --ff-only FETCH_HEAD
git push origin main
```

`git bundle verify` muss in einem Repository laufen. Meldet es „Repository lacks
these prerequisite commits“, steht der Klon nicht auf dem laufenden Commit: abbrechen.
Ohne internen Git-Server holt der Projektordner das Bundle in Schritt 3.5 direkt.

**Archiv:** Das neue Quellarchiv liegt im Bundle (`source.tar.gz`). Für Schritt 3.5
die Dateiliste des alten und des neuen Archivs vergleichen; Dateien, die nur im
alten Release existieren, müssen nach dem Entpacken entfernt werden, sonst läuft
alter Code neben neuem:

```bash
tar -tzf /pfad/zum/alten/bundle/source.tar.gz | sort > /home/<betriebskonto>/release-alt.lst
tar -tzf /pfad/zum/bundle/source.tar.gz | sort > /home/<betriebskonto>/release-neu.lst
comm -23 /home/<betriebskonto>/release-alt.lst /home/<betriebskonto>/release-neu.lst
```

### 2.3 Images bereitstellen

Die Images werden erst im Wartungsfenster getauscht (Schritt 3.3 und 3.4), weil
der Restore-Test vorher noch mit den laufenden Images arbeitet.

Bringt das Release Migrationen mit, den Migrations-Probelauf vorab fahren
([Backup](backup.md), „Migrations-Probelauf mit dem neuen Stand“): neuer Stand
als eigener Klon, zum Beispiel der Transfer-Klon aus 2.2, mit
`sudo VIRTUSPHERE_RESTORE_BACKUP_DIR=/opt/VirtuSphere-v2-WebApp/Docker/backups sh scripts/restore_test.sh`.
Rot heißt: Rollout nicht ansetzen. Sind die Backups verschlüsselt, läuft dieser
Aufruf nicht auf dem Docker-Host: siehe
[Update bei verschlüsselten Backups](#update-bei-verschlüsselten-backups).

## Schritt 3: Wartungsfenster

### 3.1 Aufträge anhalten

Im Portal unter **Systemstatus > Bereitstellungsdienst** „Nach aktuellem Auftrag
pausieren“ wählen oder auf dem Docker-Host denselben Schritt per Befehl ausführen
(unten). Offene, laufende, abbrechende und `uncertain` Aufträge notieren.
Laufende Aufträge bis zu ihrem Ende laufen lassen; einen Auftrag mit unklarem
Ausgang nicht abbrechen und nicht neu einreihen. Eingereihte Aufträge dürfen
stehen bleiben; sie starten erst nach dem Fortsetzen in Schritt 3.9. Erst weiter,
wenn kein Auftrag mehr läuft oder abbricht.

**Per Befehl.** Der Befehl gehört zum laufenden Stand: Er wirkt erst in einem
Wartungsfenster, in dem der noch laufende alte Release ihn schon enthält (ab dem
ersten Release mit diesem Absatz im CHANGELOG, Paket CP1). Fehlt die Datei, den
Schritt im Portal ausführen.

```bash
cd /opt/VirtuSphere-v2-WebApp
docker compose exec -T php php /var/www/html/lib/deploy_claims.php --pause --actor=<Benutzer-ID> --wait; echo "exit $?"
```

- `--actor=<Benutzer-ID>` ist Pflicht und nennt den Portalbenutzer, der pausiert
  (Spalte ID unter **Benutzer**). Er muss aktiv sein und die Berechtigung haben,
  die auch der Knopf im Systemstatus verlangt (`system.config`, heute die Rolle
  Administrator); sonst ändert der Befehl nichts (Exit 2). Die Pause schreibt
  dieselbe Zeile unter **Protokolle** wie der Knopf, mit dem Zusatz „über die
  Kommandozeile“, und der Systemstatus nennt diesen Benutzer als den, der
  pausiert hat. Ein zweiter Aufruf ändert nichts und schreibt keine Zeile.
- Der Befehl meldet den erreichten Zustand (`paused`, oder
  `pause_after_current`, solange ein Auftrag läuft) und die IDs der laufenden und
  abbrechenden Aufträge, danach die Lage: laufende, abbrechende und eingereihte
  Aufträge, Aufträge mit `uncertain` Einheiten und als letzte Zeile das Urteil.
- `--wait` wartet bis zu 900 Sekunden, bis kein Auftrag mehr läuft oder abbricht,
  und meldet jede Änderung, sonst einmal je Minute; `--wait=<Sekunden>` setzt die
  Frist (höchstens 86400). Strg+C beendet das Warten und ändert nichts.
- `--status` statt `--pause --actor=…` liest nur, mit derselben Ausgabe und
  denselben Exitcodes, auch mit `--wait`.

| Exit | Bedeutung |
|---|---|
| 0 | `verdict: READY`: Der Dienst nimmt keine Aufträge an, keiner läuft oder bricht ab. |
| 1 | `verdict: WAIT`: Die Annahme ist angehalten, aber ein Auftrag läuft oder bricht noch ab (auch: `--wait` ist abgelaufen). |
| 2 | Aufruf falsch oder `--actor` abgelehnt; nichts geändert. |
| 3 | `verdict: NOT PAUSED`: Der Dienst nimmt Aufträge an. |
| anderer | Fehler, Meldung auf STDERR (etwa Datenbank nicht erreichbar). |

Stehen beim Pausieren nur eingereihte Aufträge an, geht die Annahme sofort auf
„Nimmt keine Aufträge an“. Ein Stand vor CP1 lässt sie in diesem Fall auf
„Pausiert nach dem aktuellen Auftrag“ (`pause_after_current`) stehen: Diesen
Zustand beendet erst das Ende eines Auftrags, und solange keiner läuft, endet
keiner. Da im Wartungsfenster noch der alte Stand pausiert, kann das beim ersten
Update auf einen Stand mit CP1 noch vorkommen. Der Dienst nimmt auch dann keinen
Auftrag an; der Befehl meldet Exit 0 mit einem Hinweis. Fortsetzen gibt es nur
im Portal (Schritt 3.9), weil dort vorher die Prüfung im Browser steht.

### 3.2 Backup und Restore-Test

Ist im Portal ein Backup-Zertifikat hinterlegt (`Docker/backups` enthält dann
`.cms`-Dateien), läuft der Restore-Test nicht auf diesem Host: `backup.sh` hier
ausführen, danach weiter in
[Update bei verschlüsselten Backups](#update-bei-verschlüsselten-backups).

Noch mit dem laufenden Stand. Beide Skripte mit `sudo`, weil `Docker/backups`
`root` gehört und Dump und Konfigurationsarchiv nur für `root` lesbar sind:

```bash
cd /opt/VirtuSphere-v2-WebApp
sudo sh scripts/backup.sh
sudo sh scripts/restore_test.sh
```

Erwartet: `backup.sh` endet mit `Backup OK`, der Restore-Test zählt bis
`[11/11] pass drill-record` hoch und meldet „Restore-Drill OK“ mit dem
Zeitstempel des eben geschriebenen Backups. **Ohne grünen Restore-Test kein Update.**
Den Zeitstempel notieren; er ist der Rückweg. Die Zeile `Restore-Drill Nachweis`
heißt, dass Systemstatus und Backup-Karte diesen Restore-Test zeigen; einen eigenen
Beleg-Aufruf gibt es nicht mehr.

Das Portal bleibt bis zum Stopp in Schritt 3.5 offen. Was dort nach diesem Backup
gespeichert wird, fehlt nach einem Restore; die Benutzer vorher bitten, nichts mehr
zu bearbeiten.

Der Restore-Test läuft im Vordergrund der SSH-Sitzung. Sein Wegwerf-Netz hat ein festes
Subnetz, und vorher prüft er, dass es keine Route und keine bestehende
Verbindung des Hosts überdeckt, also auch nicht die eigene SSH-Sitzung
([Backup](backup.md), „Subnetz des Drills“). Endet er mit
`[restore.subnet-conflict]`, ist nichts angelegt: ein freies Subnetz wählen und
den Restore-Test mit `sudo VIRTUSPHERE_RESTORE_SUBNET=<freies-/24> sh scripts/restore_test.sh`
wiederholen. Dasselbe Argument gilt dann für den Probelauf in 2.3 und 3.6a.

### 3.3 Laufende Images sichern

Für jeden laufenden Container wird das Image, auf dem er gerade läuft, unter einem
zusätzlichen Namen gesichert und in einer Liste festgehalten. Der Block nimmt das
Image des Containers, nicht den Namen. Er ist deshalb wiederholbar, auch nach dem
Laden der neuen Images, solange die Container noch nicht neu erzeugt sind (also bis
vor Schritt 3.7); danach würde er die neuen Images als „vorher“ eintragen. Nach dem
Quellwechsel in Schritt 3.5 nennt `HEAD` schon den neuen Commit: dann die `ALT`-Zeile
durch `ALT=<alter commit>` ersetzen. `-a`
erfasst auch die in Schritt 3.5 gestoppten Container:

```bash
cd /opt/VirtuSphere-v2-WebApp
ALT=$(git rev-parse --short HEAD 2>/dev/null || echo vorher)
LISTE="$HOME/virtusphere-images-$ALT.txt"
for c in $(docker compose ps -a -q); do
  ref=$(docker inspect --format '{{.Config.Image}}' "$c")
  id=$(docker inspect --format '{{.Image}}' "$c")
  docker tag "$id" "${ref%%:*}:vorher-$ALT"
  echo "$ref $id" >> "$LISTE"
done
sort -u "$LISTE"
echo "Liste: $LISTE"
```

Erwartet: je Image eine Zeile mit Name und `sha256:`-ID, zuletzt der Pfad der
Liste. Diesen Pfad notieren, der Rückweg braucht ihn. `docker image ls` zeigt
zusätzlich die Namen mit `vorher-<commit>`.

### 3.4 Neue Images bereitstellen

**Laden (Bundle):**

```bash
cd /pfad/zum/bundle
for f in images/*.tar.gz; do gunzip -c "$f" | docker load; done
docker image ls
```

Erwartet: je Archiv `Loaded image: …`. Meldet `docker load`, dass ein vorhandener
Name umbenannt wird, ist das der Fall aus Schritt 3.3 und erwartet. Jedes Image
hat danach Namen und Tag; `<none>:<none>` darf nicht erscheinen. **Kein
`docker image prune`**: es entfernt die Rückweg-Images. Das optionale
phpMyAdmin unter `tools/` wird hier nicht geladen (siehe Schritt 4).

**Bauen (Host mit Internet):** Gebaut wird aus dem neuen Quellstand, also nach
Schritt 3.5 und vor Schritt 3.6: `docker compose build --no-cache`.

### 3.5 Hintergrunddienste und Webserver stoppen, Quellen umstellen

Erst die Dienste stoppen, dann den Code tauschen. Der Webserver bleibt bis nach
der Migration aus, damit niemand das Portal mit halb neuem Stand benutzt.

Vorher die Prüfung aus Schritt 3.1 wiederholen: Im Portal unter **Systemstatus >
Bereitstellungsdienst** steht die Auftragsannahme auf „Nimmt keine Aufträge an“
(„Pausiert nach dem aktuellen Auftrag“ nur, wenn ein Stand vor CP1 über bloß
eingereihten Aufträgen pausiert hat, siehe 3.1), und kein Auftrag ist mehr
laufend oder abbrechend. Per
Befehl: `docker compose exec -T php php /var/www/html/lib/deploy_claims.php --status`
endet mit Exit 0 (`verdict: READY`). Läuft noch einer, den Stopp nicht ausführen. Ein Stopp
beendet einen laufenden Auftrag nicht: der Bereitstellungsdienst führt ihn weiter, und erst nach
der Frist von 600 Sekunden (`stop_grace_period` in `docker-compose.yml`) beendet
Docker den Worker hart, mitten in einem Playbook.

```bash
cd /opt/VirtuSphere-v2-WebApp
docker compose stop deploy-worker maintenance-worker webserver
```

Danach je nach Variante:

**Git mit Remote oder über einen internen Git-Server:**

```bash
git checkout -- Docker/WebAPI/vendor  # nur nötig, wenn Schritt 1 dort Änderungen zeigte
git status --short                    # leer
git pull --ff-only
```

**Git ohne Remote, Bundle direkt:**

```bash
git bundle verify /pfad/zu/vs.bundle
git fetch /pfad/zu/vs.bundle main
git merge --ff-only FETCH_HEAD
```

**Archiv:** als Betriebskonto über den Projektordner entpacken, die
Produktionsabhängigkeiten darüberlegen und dann die Dateien entfernen, die nur
das alte Release hatte (Listen aus Schritt 2.2). `.env`,
`docker-compose.override.yml` und die Datenverzeichnisse liegen nicht im Archiv
und bleiben:

```bash
tar -xzf /pfad/zum/bundle/source.tar.gz -C /opt/VirtuSphere-v2-WebApp
tar -xzf /pfad/zum/bundle/deps/vendor.tar.gz -C /opt/VirtuSphere-v2-WebApp/Docker/WebAPI
cd /opt/VirtuSphere-v2-WebApp
comm -23 /home/<betriebskonto>/release-alt.lst /home/<betriebskonto>/release-neu.lst | grep -v '/$' > /home/<betriebskonto>/release-entfernen.lst
cat /home/<betriebskonto>/release-entfernen.lst
xargs -d '\n' -a /home/<betriebskonto>/release-entfernen.lst rm -f --
```

Die Liste vor dem Löschen ansehen: Sie darf nur Produktdateien nennen
(`Docker/WebAPI/…`, `Ansible/…`, `scripts/…`, `docs/…`), nie `.env`, die
Override-Datei oder Datenverzeichnisse; die liegen ohnehin nicht im Archiv.

Bei Git **nicht** `deps/vendor.tar.gz` entpacken: `vendor/` ist versioniert und
kommt mit dem Pull. Das Archiv würde den Git-Stand verändern und das nächste
Update blockieren.

**Worker ohne root (ab dem Release mit SEC2, C-06).** Beide Worker laufen ab
diesem Stand als uid 33 (`user: "33:33"`), wie der PHP-Pool. Was ein älterer
Worker als `root` angelegt hat, gehört weiter `root`. Solange die Dienste gestoppt
sind, einmal übertragen:

```bash
sudo chown -R 33:33 Docker/WebAPI/logs
[ -d Docker/WebAPI/var ] && sudo chown -R 33:33 Docker/WebAPI/var
sudo find Docker/WebAPI/logs Docker/WebAPI/var -not -user 33 2>/dev/null
```

Erwartet: die letzte Zeile gibt nichts aus. Für `logs/` ist der Schritt Hygiene:
Die Logdateien sind ohnehin für alle schreibbar, und die Logrotation öffnet eine
alte `root`-Sperrdatei auch lesend. Für `var/deploy-supervisor` ist er Pflicht,
wo der überwachte Prozess (`docker-compose.supervisor.yml`) läuft: Sein Zustand
ist `0700`/`0600`, ein Supervisor unter uid 33 kann einen `root`-Zustand nicht
lesen und startet dann bewusst keinen Worker (ADR-0042, „fail closed“). Ohne
`var/` ist jetzt nichts zu tun; ein Worker als uid 33 kann es aber nicht selbst
anlegen. Wer später auf den Supervisor wechselt, legt es vorher an wie beim
Go-live: `sudo install -d -o 33 -g 33 -m 0700 Docker/WebAPI/var`. Der Modus
0777 von `logs/` bleibt.

**Netztrennung (ab dem Release mit C-07).** Der Webserver hängt nur noch am
neuen Netz `front`, PHP an `front` und `default`; Datenbank, Worker und
phpMyAdmin bleiben an `default`. Das erste `up` in Schritt 3.7 legt `front` an.
Pinnt die Override das Subnetz von `default`, braucht `front` vorher ein eigenes
freies Subnetz, sonst wählt Docker eines aus `172.x`, und liegt die SSH-Adresse
darin, friert die Sitzung ein. Solange der Stack gestoppt ist, in der
`docker-compose.override.yml` unter `networks:` neben `default` ergänzen:

```yaml
  front:
    ipam:
      config:
        - subnet: <freies-/24-fuer-front>
```

Das Subnetz darf sich weder mit dem von `default` noch mit dem Netz überschneiden,
aus dem SSH kommt. Belegt wird der Pin in Schritt 3.6. Ein Host ohne Override
(Docker Desktop, Testrechner) braucht nichts.

### 3.6 Neuen Stand prüfen

```bash
cd /opt/VirtuSphere-v2-WebApp
git log -1 --oneline                  # nur bei Git: Ziel-Commit
git status --short                    # nur bei Git: leer
docker compose config --quiet; echo "config exit=$?"
grep -o '^[A-Z_]*=' .env.example | sort > /home/<betriebskonto>/env-vorlage.lst
grep -o '^[A-Z_]*=' .env | sort > /home/<betriebskonto>/env-host.lst
comm -23 /home/<betriebskonto>/env-vorlage.lst /home/<betriebskonto>/env-host.lst
```

Erwartet: `config exit=0` ohne jede Warnung. Die letzte Zeile nennt Schlüssel,
die in der Vorlage stehen, aber in der `.env` des Hosts fehlen. Jeden davon
bewusst setzen; eine Warnung „variable is not set“ von `config` ist ein Abbruch,
denn Compose setzt den Wert sonst still leer.

Auf einem Host mit Override zusätzlich, noch vor jedem `up`:

```bash
sh scripts/check-compose-network-pins.sh; echo "pins exit=$?"
```

Erwartet: je Netz eine Zeile `gepinnt=ja` (mindestens `default` und `front`),
dann `OK` und `pins exit=0`. Eine Zeile `gepinnt=nein` ist ein Abbruch vor 3.7:
den Pin für dieses Netz in der Override ergänzen (Go-Live, Schritt 1a.2) und den
Block wiederholen. Wer den überwachten Bereitstellungsprozess nutzt, gibt dem
Skript dieselben `-f`-Dateien wie dem Start.

### 3.6a Migrations-Probelauf

Bei verschlüsselten Backups läuft auch dieser Schritt auf dem Schlüsselrechner:
[Update bei verschlüsselten Backups](#update-bei-verschlüsselten-backups), Punkt 4.

Noch vor jeder Schemaänderung läuft derselbe Restore-Test wie in Schritt 3.2, jetzt mit
dem neuen Quellstand und den neuen Images. Er spielt das Backup aus 3.2 in eine
Wegwerf-Datenbank, wendet dort alle offenen Migrationen an und vergleicht das
Schema mit dem neuen `struktur.sql`. Der laufende MySQL bleibt unberührt; der
Restore-Test braucht daneben etwa 0,5 GiB RAM und Platz für eine Kopie der
Datenbank, beides ist nach dem Lauf wieder frei.

```bash
cd /opt/VirtuSphere-v2-WebApp
sudo sh scripts/restore_test.sh
```

Erwartet: Der Restore-Test zählt bis `[11/11] pass drill-record` und meldet
„Restore-Drill OK“ mit dem Zeitstempel aus Schritt 3.2. Die Zeile `Restore-Drill Quelle` nennt
den Ziel-Commit aus Schritt 3.6, ohne `(Arbeitsbaum geaendert)`. Die Zeile
`Restore-Drill Images` nennt die eben geladenen Image-IDs (beim Bundle gegen
`images.txt`). Jede offene Migration erscheint als `applied`.

**Rot ist ein Abbruch vor 3.7.** Das Schema ist noch unverändert: zurück wie
unter „Wenn etwas schiefgeht“, Fall vor der Migration. Die Ausgabe des Restore-Tests
aufheben; sie ist der Befund für die Entwicklung. Exitcode 2 (fehlende
Voraussetzung) ist ebenfalls kein Freigabegrund.

Lief der Probelauf schon vorab mit diesem Release grün ([Backup](backup.md),
„Migrations-Probelauf mit dem neuen Stand“), bleibt dieser Lauf trotzdem: Er
prüft den Datenstand des Fensters und die neuen Images.

### 3.7 Datenbank und PHP neu erzeugen, dann migrieren

Erst nach grünem Probelauf (3.6a). Zuerst nur MySQL und PHP mit den neuen Images. So läuft die Migration mit neuem
Code im neuen Image, und ein Startproblem des neuen MySQL-Images zeigt sich vor
jeder Schemaänderung:

```bash
docker compose up -d --no-build --force-recreate --wait mysql php
docker compose exec -T php php /var/www/html/lib/migrate.php --check
```

Erwartet: beide `Healthy`; `--check` meldet `env ok`, `database ok`,
`data preflight ok` und die offenen Migrationen. Ein roter Daten-Preflight ist ein
Abbruch (siehe „Wenn etwas schiefgeht“, Fall vor der Migration).

Erst jetzt migrieren, **genau einmal**:

```bash
docker compose exec -T php php /var/www/html/lib/migrate.php
docker compose exec -T php php /var/www/html/lib/migrate.php --check
```

Erwartet: jede offene Migration `applied`, danach `pending=0` und `check: ok`.
Bricht die Migration mit einem Fehler ab: **nicht erneut starten**. Dann gilt
[Upgrade und Recovery](upgrade-recovery.md#unterbrechung-und-rückkehr).

### 3.8 Ganzen Stack erzeugen

```bash
docker compose up -d --no-build --force-recreate --wait
docker compose ps
IP=$(sed -n 's/^APP_BIND_IP=//p' .env)
PORT=$(sed -n 's/^WEB_HTTP_PORT=//p' .env)
curl -s -o /dev/null -w 'login %{http_code}' "http://$IP:$PORT/portal/login.php"; echo
curl -s "http://$IP:$PORT/portal/health.php"; echo
```

Erwartet: alle Dienste `healthy` auf den neuen Images, `login 200`, `health.php`
mit `"status":"ok"` und `"db":"ok"`. Adresse und Port kommen aus der `.env`:
Bindet der Webserver an eine LAN-Adresse, antwortet `localhost` nicht
([Go-Live](go-live.md), `APP_BIND_IP`).

### 3.9 Prüfen und freigeben

1. Im Browser anmelden, alte Tabs neu laden (alte Formulare werden sonst abgelehnt).
2. Systemstatus ansehen: keine neuen roten Bereiche. Neue Hinweise lesen; sie
   nennen oft eine einmalige Aufgabe des Release (Schritt 5).
3. Einen lesenden Integrationsweg auslösen: ESXi „Inventarabruf starten“ je
   Zugang, beim Ansible-Zugang „Volltest“.
4. **Einstellungen > Version** ansehen: Das Portal nennt die Nummer des neuen
   Release, die Datenbank „passt“. Die MECM-Zeilen passen erst nach Schritt 4 und dem
   nächsten Lauf jeder MECM-Aufgabe, die Ansible-Zeile nach dem Test aus Punkt 3.
5. Erst danach unter **Systemstatus > Bereitstellungsdienst** „Fortsetzen“.
6. Ein Backup mit dem neuen Skript: `sudo sh scripts/backup.sh`.

## Update bei verschlüsselten Backups

Gilt, wenn im Portal ein Backup-Zertifikat hinterlegt ist
([Backup](backup.md), „Verschlüsselung“). Der Restore-Test muss das jüngste Backup
entschlüsseln und endet ohne privaten Schlüssel mit `[restore.key-missing]` und
Exitcode 2. **Der private Schlüssel kommt nie auf den Docker-Host**, auch nicht
vorübergehend. Deshalb laufen die Restore-Tests aus 2.3, 3.2 und 3.6a auf dem
Rechner, auf dem der Schlüssel liegt (hier: Schlüsselrechner).

Der Schlüsselrechner braucht:

- Docker, `openssl`, `sha256sum`; auf Linux außerdem `ip` und `ss` (iproute2);
- den laufenden und den neuen Quellstand als zwei eigene Ordner (Klon oder
  entpacktes Archiv);
- die Images beider Releases (aus den Offline-Bundles; `docker load` hängt die
  Namen um, deshalb immer nur die des Laufs laden, der ansteht);
- ein leeres Verzeichnis für das Backup, hier `<pruefverzeichnis>`.

Das Skript liest den Anwendungscode aus dem Ordner, in dem es liegt, und wählt im
Backupverzeichnis den jüngsten Dump. Es gehört deshalb immer nur ein Backup in
`<pruefverzeichnis>`.

1. **Backup schreiben** (Docker-Host, Schritt 3.2): `sudo sh scripts/backup.sh`,
   erwartet `Backup OK`. Zeitstempel notieren; er ist der Rückweg.
2. **Die drei Dateien dieses Zeitstempels** (`db-<ts>.sql.gz.cms`,
   `config-<ts>.tar.gz.cms`, `manifest-<ts>.sha256`) in das leere
   `<pruefverzeichnis>` kopieren. Sie bleiben verschlüsselt. Das ist der Weg für
   genau diesen Restore-Test, keine zweite Backup-Kopie.
3. **Restore-Test des laufenden Stands** (statt `restore_test.sh` in 3.2), mit den
   Images des laufenden Release:

   ```bash
   cd <ordner-laufender-stand>
   sudo VIRTUSPHERE_RESTORE_BACKUP_DIR=<pruefverzeichnis> VIRTUSPHERE_BACKUP_PRIVATE_KEY=<pfad-zum-privaten-schluessel> sh scripts/restore_test.sh
   ```

   Erwartet: `[11/11] pass drill-record` und „Restore-Drill OK“ mit dem Zeitstempel
   aus Punkt 1. **Ohne grünen Restore-Test kein Update.**
4. **Migrations-Probelauf** (statt 3.6a, und ebenso für den Vorablauf aus 2.3 mit
   einem älteren Backup): die Images des neuen Release laden und denselben Befehl
   in `<ordner-neuer-stand>` ausführen. Der Lauf braucht nur Backup, Quellstand und
   Images, nicht den Docker-Host; er kann deshalb direkt nach Punkt 3 laufen und muss
   vor Schritt 3.7 grün sein. Erwartet: wie in 3.6a. Die Zeile `Restore-Drill Quelle`
   nennt den Ziel-Commit; bei einem Archiv ohne Git steht dort „unbekannt“, dann den
   Commit aus `provenance.json` dazuschreiben. Die Image-IDs der Zeile
   `Restore-Drill Images` müssen die auf dem Docker-Host geladenen sein
   (`docker image ls --no-trunc`, beim Bundle gegen `images.txt`).
5. **Beleg festhalten.** Das Skript schreibt seinen Beleg nach
   `<pruefverzeichnis>/status/`, nicht auf den Docker-Host. Systemstatus und
   Backup-Karte zeigen diesen Restore-Test deshalb nicht. Die Ausgabe beider Läufe
   (Zeitstempel, Commit, Image-IDs, `Restore-Drill OK`, Exitcode) gehört ins
   Rollout-Protokoll; sie ist der Beleg.
6. **Aufräumen.** `<pruefverzeichnis>` nach dem Update löschen. Entschlüsselte
   Archive liegen nur im Arbeitsverzeichnis des Skripts, das sein Cleanup entfernt.

Der Ablauf auf einem echten Schlüsselrechner ist noch nicht geprüft; die Schritte
folgen dem Skript.

## Schritt 4: Integrationen nachziehen

**Ansible-Host.** Nur wenn Schritt 0 Änderungen unter `Ansible/requirements.yml`,
`Ansible/host-cleanup`, `Ansible/runner` oder `Docker/qa-ansible/requirements.txt` zeigte:

- neue Python-Pakete und Collections offline aus dem Bundle installieren
  ([Offline-Installation](offline-install.md), Schritt 3, Abschnitt „Auf dem
  Ansible-Host“);
- den Aufräum-Timer neu installieren (der Befehl ist wiederholbar):
  `sudo sh Ansible/host-cleanup/install-secret-cleanup.sh <ansible-konto>`. Das
  `<ansible-konto>` ist der **Benutzername des Ansible-Zugangs** im Portal
  (Zugangsdaten, Spalte Benutzername), nicht das eigene Anmeldekonto;
- der Runner ist kein In-place-Update ([Offline-Installation](offline-install.md), Schritt 4).

**MECM-Server.** Zuerst prüfen, ob der Installer dieses Stands freigegeben ist:

```bash
grep -n "throw 'MC01" Powershell-MECM/install-VirtuSphere-MECM.ps1 Powershell-MECM/install-VirtuSphere-Clients.ps1
```

Jede Ausgabezeile ist eine Sperre des genannten Installers: Er bricht vor jeder
Änderung ab. Dann bleiben die vorhandenen Skripte und Aufgaben unverändert in
Betrieb: Das neue Portal nimmt ihre Meldungen weiter an, neue MECM-Funktionen
bleiben aus, bis ein freigegebenes Release kommt. Die Skripte **nicht** von Hand
auf den MECM-Server kopieren; damit würde genau diese Sperre umgangen.
Ausnahme: Nennt die Zeile des Serverinstallers `-Upgrade -ServerOnly`, ist genau
dieses reine Serverupdate freigegeben ([MECM-Integration](mecm-integration.md),
Abschnitt 4b). Es tauscht Serverskripte und Aufgaben und lässt die Paketvorlage
unverändert. Ist der Installer ganz freigegeben, gilt
[MECM-Integration](mecm-integration.md), Abschnitt „Admin-Runbook“. In beiden
Fällen erst jetzt, nach Portal und Schema.

**phpMyAdmin** (nur wenn genutzt): aus dem entpackten Bundle
`sh tools/install.sh /opt/VirtuSphere-v2-WebApp`. Ohne Pfadangabe sucht das
Skript das Projekt im Bundle-Ordner, also an der Stelle einer Neuinstallation.

## Schritt 5: Einmalige Aufgaben nach dem Update

Manche Releases verlangen einmalig eine Handlung. Sie stehen in den Hinweisen des
Systemstatus, auf der Seite Zugangsdaten und in Schritt 0. Wiederkehrende Beispiele:

| Hinweis | Was zu tun ist |
|---|---|
| Ansible-Zugang „Vorläufig angeheftet, Bestätigung offen“ | Host-Schlüssel am Ansible-Host messen und bestätigen, siehe [Verbindungen und Vertrauensanker](trust-flows.md), Abschnitt „Betrieb“ |
| „Einträge ohne Rolle“ bei den IP-Freigaben | jedem Eintrag seine Rolle geben ([Go-Live](go-live.md), Schritt 4.4) |
| „Backups unverschlüsselt“ | optional ein Zertifikat hinterlegen ([Backup](backup.md), „Verschlüsselung“) |
| Volltest meldet fehlenden Aufräum-Timer | Timer installieren wie in Schritt 4 |

## Wenn etwas schiefgeht

**Vor der Migration** (bis einschließlich `migrate.php --check` in Schritt 3.7) ist
das Schema unverändert. Zurück auf den alten Stand:

```bash
cd /opt/VirtuSphere-v2-WebApp
LISTE=<pfad-der-liste-aus-schritt-3.3>
git checkout --detach <laufender-commit>          # bei Git
while read ref id; do docker tag "$id" "$ref"; done < "$LISTE"
docker compose up -d --no-build --force-recreate --wait
```

Erwartet: alle Dienste `healthy` auf den alten Image-IDs
(`docker inspect --format '{{.Image}}' $(docker compose ps -q)` gegen die Liste).
Der Projektordner steht danach ohne Branch auf dem alten Commit. Vor dem nächsten
Update zuerst `git checkout main`, sonst lehnt `git pull --ff-only` in Schritt 3.5
ab.

Führt der Rückweg auf einen Stand mit Workern als `root` zurück (vor SEC2) und
läuft dort der überwachte Prozess, vor dem Start `sudo chown -R 0:0
Docker/WebAPI/var/deploy-supervisor`: Auch `root` ohne Capabilities liest den
`0700`-Zustand von uid 33 nicht. In `logs/` zusätzlich `sudo chmod 0666
Docker/WebAPI/logs/.rotation.lock`, falls die Datei nicht schon `0666` ist (der
neue Stand setzt das bei der ersten Logrotation selbst, der alte öffnet sie nur
schreibend).

Führt der Rückweg auf einen Stand vor der Netztrennung (C-07) zurück, zuerst,
noch mit dem neuen Quellstand, den Stack samt Netzen abbauen, dann wie oben
zurück:

```bash
cd /opt/VirtuSphere-v2-WebApp
docker compose --profile tools down
```

Danach den Eintrag `front` aus der `docker-compose.override.yml` nehmen, den alten
Quellstand und die alten Images wie oben zurückholen und vor dem `up`
`sh scripts/check-compose-network-pins.sh` laufen lassen, falls der alte Stand das
Skript schon hat (sonst `docker compose config --quiet`). Erwartet: nur noch
`default`, `gepinnt=ja`. `down` stoppt auch MySQL; das ist im Rückweg gewollt,
weil erst danach das Netz `front` verschwindet. Ohne `--profile tools` hält ein
gestartetes phpMyAdmin `default` fest.

Bei einem Archiv statt `git checkout` das alte `source.tar.gz` (und sein
`deps/vendor.tar.gz`) wie in Schritt 3.5 über den Projektordner entpacken und die
nur im neuen Release vorhandenen Dateien entfernen (`comm -13` statt `comm -23`).
Das gilt, solange kein neuer externer Vorgang begonnen hat.

**Ab dem Start der Migration** führt der Rückweg nur über den Restore des Backups
aus Schritt 3.2, zusammen mit `.env`, Override und dem alten Quellstand. Zuerst
den alten Quellstand und die alten Images wie oben zurückholen, dann den Restore
nach dem [Backup-Runbook](backup.md) **dieses alten Stands** ausführen (Abschnitt
„Echter Restore“); ältere Stände kennen nicht alle Schritte des neuen Runbooks.

| Symptom | Ursache | Maßnahme |
|---|---|---|
| `git pull` oder `git checkout` meldet „Permission denied“ | Ordner im Projekt gehören `root` (früher mit `sudo` entpackt) | Schritt 1, `find`-Zeile; nur die genannten Ordner dem Betriebskonto zurückgeben |
| `git pull` meldet „local changes would be overwritten“ | Dateien unter `Docker/WebAPI/vendor` stammen aus einem entpackten `vendor.tar.gz` | `git checkout -- Docker/WebAPI/vendor`, dann erneut |
| `docker compose config` warnt „variable is not set“ | ein neuer Schlüssel fehlt in `.env` | Schritt 3.6, Schlüssel setzen |
| MySQL startet nach dem Neuerzeugen nicht | Startprüfung der Datenbankpasswörter (zu kurz oder Vorlagenwert) | `docker compose logs mysql`; Passwortwechsel ist ein eigener Vorgang ([Go-Live](go-live.md), Schritt 3a) |
| Portal antwortet mit 502 | nur `php` neu gestartet, nginx hält die alte Adresse | `docker compose up -d --no-build --force-recreate --wait` |
| SSH-Sitzung friert beim `up` ein | ein Netz ohne Pin bekam ein Subnetz aus `172.x`, in dem die SSH-Adresse liegt | neu verbinden, `docker compose --profile tools down`, Pin in der Override ergänzen, Prüfschritt aus 3.6, neu hoch |
| `check-compose-network-pins.sh` meldet `gepinnt=nein` | Override pinnt nicht jedes Netz (nach C-07 fehlt oft `front`) | Pin ergänzen wie unter 3.5, „Netztrennung“; erst dann `up` |
| Restore-Test rot | Backup unvollständig oder Restore-Weg gestört | anhalten; ohne grünen Restore-Test kein Update |
| Restore-Test endet mit `[restore.subnet-conflict]` oder `[restore.network-create]` | das Vorgabe-Subnetz des Restore-Tests liegt in einem Netz des Hosts, einer bestehenden Verbindung oder einem Docker-Netz | nichts angelegt; mit `sudo VIRTUSPHERE_RESTORE_SUBNET=<freies-/24> sh scripts/restore_test.sh` wiederholen ([Backup](backup.md), „Subnetz des Drills“) |
| Restore-Test endet mit `[restore.record-not-written]` | Restore-Test bestanden, Belegzeile unter `Docker/backups/status` nicht schreibbar | Rechte des Statusverzeichnisses prüfen und den Restore-Test wiederholen; bis dahin zeigt das Portal den Restore-Test als unbekannt |
| Migrations-Probelauf (3.6a) rot | eine Migration scheitert an diesen Daten oder das Schema weicht ab | vor 3.7 abbrechen, Rückweg vor der Migration; Restore-Test-Ausgabe an die Entwicklung |

## Nach dem Update festhalten

Für die nächste Person, die dieses System betreut: Release-Nummer und Ziel-Commit, Zeitstempel des
Backups aus Schritt 3.2, Liste der gesicherten Images aus Schritt 3.3, neue
`.env`-Schlüssel, erledigte und offene einmalige Aufgaben sowie den Stand des
MECM-Teils. Die vollständige Liste der Angaben steht in
[Upgrade und Recovery](upgrade-recovery.md#releaseidentität).

## Am Terminal arbeiten

- Befehle Block für Block ausführen und die Ausgabe mit dem „Erwartet“ darunter
  vergleichen, bevor der nächste Block kommt.
- Werte in spitzen Klammern (`<laufender-commit>`) vor dem Ausführen ersetzen,
  samt Klammern; die Shell liest `<` und `>` sonst als Umleitung.
- Ausgaben nicht zurück in das Terminal einfügen; Zeilen wie `[1/9] RUN …` würden
  sonst als Befehle ausgeführt.
- Manche Kopierwege setzen vor `~`, `*` oder `_` einen Backslash. Dann scheitern
  Pfade mit `~` und Muster mit `*`. Volle Pfade wie `/home/<betriebskonto>/…`
  sind robuster als `~`.
