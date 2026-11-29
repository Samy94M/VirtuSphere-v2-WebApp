# ESXi-Inventar (read-only)

Das Portal liest in regelmäßigen Abständen read-only aus den registrierten ESXi-Zugängen: Datacenter, Datastores (mit Kapazität/frei), Portgruppen (Standard und Distributed) sowie Host-Kapazität (RAM, CPU-Kerne, Modell). Die Werte sind Snapshots vom letzten Abruf, kein Live-Monitoring (ADR-0023). ESXi ist die Quelle, der Cache im Portal nur ein Spiegel: er speist Anzeige und Warnungen, blockiert aber nie eine Bereitstellung.

Den Ablauf des Abrufplaybooks zeigt [Bereitstellung: Abläufe](deploy-flows.md#inventoryesxi), die Ampel und die übrigen Inventarprüfungen des Systemstatus [Systemstatus: Prüfungen](system-status-checks.md#esxi-inventar).

## Wie es läuft

- Ein Systemauftrag im Modus `inventory` (missionslos) fährt das read-only Playbook `Ansible/inventoryESXi_playbook.yml` über den vorhandenen Bereitstellungsdienst; nur `community.vmware`-`*_info`/`*_facts`-Module, keine Änderungen am Host.
- Der Wartungsdienst reiht je ESXi-Zugang einen Abruf ein, wenn der letzte Erfolg älter als das Intervall ist (Einstellung `esxi_inventory_interval_hours`, Standard 6, 0 = aus).
- Nach dem Anlegen/Ändern eines ESXi-Zugangs wird sofort abgerufen; im Systemstatus gibt es einen manuellen Refresh (Recht `deploy.run`). „Inventarabruf starten" auf der Seite Zugangsdaten stößt denselben Abruf an (siehe unten).
- „Alle aktualisieren" überspringt auth-pausierte Zugänge (Kontosperren-Schutz) und weist die Anzahl im Hinweis aus. Einen pausierten Zugang gezielt neu versuchen: sein eigener Knopf „Inventarabruf starten“ (bewusster Einzel-Retry) oder den Zugang speichern (hebt die Pause auf). Vor dem Einzel-Retry steht auf der Karte die Warnung aus „Abgelehnte Anmeldung und Kontosperre“. Der Hinweis schlüsselt auch „bereits in der Warteschlange" auf und nennt bei fehlendem/mehrdeutigem Ansible-Zugang den Grund samt Einstellungs-Verweis.
- Nach jedem Endzustand eines create- oder full-Auftrags wird automatisch ein Abruf für den genutzten ESXi-Zugang eingereiht, sobald eine Anlegen-Einheit eine dauerhaft gespeicherte Ansible-Job-ID besitzt. Das gilt auch bei Fehler, Abbruch und unklarem VM-Ergebnis. Ein Auftrag ohne Launch sowie ein reines Ein- und Ausschalten oder ein reiner MAC-Export lösen keinen Abruf aus. Zusätzlich reiht jeder Auftrag, dessen Startschritt gelaufen ist, einen Abruf ein, solange die Anmeldung des Zugangs nicht pausiert ist. Der vorhandene Systemauftrag-Writer verhindert Dopplungen; ein Einreihungsfehler verändert die abgeschlossene Bereitstellung nicht.
- Ein Zugang, der noch nie erfolgreich war (falscher Host, fehlende Rechte), wird nicht bei jedem Prüf-Zyklus neu versucht, sondern erst nach Ablauf des Intervalls (Sperre auf den letzten Versuch, nicht nur den letzten Erfolg). Auth-Fehler pausieren den Auto-Abruf ganz.
- Anzeige im Systemstatus, Abschnitt „ESXi-Inventar": je Zugang zunächst eine kompakte Karte mit Zustand, Objektzahlen, den Zeitpunkten von Versuch und Erfolg, der Taktzeile darunter (welche Gründe sie nennt, steht in der Tabelle der Gründe weiter unten) und einem offenen Auftrag. Fähigkeits-Marken erscheinen nur, wenn der Abruf welche gemeldet hat. Tabellen und Kapazitäten werden erst über „Inventardetails öffnen" für genau diese Karte geladen.
- Jeder Abruf ist ein Systemauftrag. Beendete Systemaufträge werden nach 30 Tagen samt Ausgabe entfernt, denn sie tauchen in keiner Liste auf und ihr bleibendes Ergebnis ist die Ampel. Laufende und eingereihte Aufträge werden nie angefasst.

## Setup-Reihenfolge

1. Unter Zugangsdaten ein ESXi-Konto anlegen (Read-only-Rechte genügen für das Inventar, siehe unten) und den Host per `https://` eintragen. Der Zertifikatstyp legt den Trust-Modus fest: vorausgewählt ist „Ohne Zertifikatsprüfung“ (`legacy_insecure`); mit CA-Bundle oder Serverzertifikat ist ein Zertifikat Pflicht und der Zugang startet strikt.
2. Zertifikat im ESXi Host Client oder Browser als PEM exportieren. Ein CA-Bundle ist bei einer internen PKI die robuste Wahl; ein einzelnes Serverzertifikat bindet genau dieses Zertifikat und muss nach dessen Erneuerung ersetzt werden.
3. Zertifikatstyp wählen, Zertifikat einfügen und speichern; jedes Speichern startet einen Inventarabruf. Bei einem Zugang ohne Prüfung ist dieser Abruf der strikte Test, der Modus bleibt bis zur getrennten Aktivierung unverändert; erst ein Erfolg schaltet sie frei, und die Aktivierung startet wieder einen Abruf. Bei genau einem Ansible-Zugang wird er automatisch verwendet; bei mehreren unter Einstellungen → Kataloge und Inventar einen auswählen.
4. Ersten Abruf abwarten. Der Systemstatus zeigt Versuch und Ergebnis; offene Aufträge sowie der letzte beendete Abruf führen direkt in ihr Auftragsprotokoll.
5. Erst danach greift der ESXi-owned Portgruppen-Katalog (Rollout-Vorbedingung): Portgruppen erscheinen als Auswahl, `vlans.php` wird read-only.

## Benötigte ESXi-Rechte

Drei Profile. Für das reine Inventar genügt das erste; die Bereitstellung von VMs braucht zusätzlich das zweite, der Modus `autostart` das dritte.

| Profil | Wofür | Rechte (Kurzform) |
|---|---|---|
| Inventar (read-only) | Datacenter, Datastores, Portgruppen, Host-Facts, Produkt/Lizenz lesen | Read-only-Rolle auf den betroffenen Objekten (Datacenter, Datastore, Netzwerk/Portgruppe, Host) genügt |
| Bereitstellung (Playbooks) | VMs anlegen, Storage belegen, Netzwerk zuweisen, Power-Ops | VM anlegen/registrieren, Datastore-Platz belegen, Netzwerk/Portgruppe zuweisen, Power On/Off (Ein- und Ausschalten), Gast-/Konfigurationsänderungen für Disks/Netzwerkkarten |
| Autostart (Modus `autostart`) | Autostart-Liste des Hosts schreiben | Host-Konfiguration ändern (Autostart-Manager). Zusätzlich zum Bereitstellungsprofil. |

Die exakten Privilegien-Bezeichner werden bei der Umsetzung gegen die community.vmware-Moduldoku und den produktiven Host verifiziert. Voraussetzung für Bereitstellung und Autostart: keine Free-ESXi-Lizenz (community.vmware braucht die API-Schreibzugriff-Lizenzstufe; durch die funktionierenden create-Playbooks faktisch belegt). Reicht ein Recht nicht, erscheint im Portal die Fehlerkategorie „unzureichende Berechtigungen" (`authz`).

## Fehlerbilder: Cache bleibt erhalten; nur ESXi-Auth pausiert die Automatik

| Kategorie | Bedeutung | Maßnahme |
|---|---|---|
| `dns` | Hostname nicht auflösbar | Hostnamen im Zugang prüfen; DNS/Suchdomäne des Portal-Containers prüfen |
| `unreachable` | Host aus oder nicht erreichbar | Netzwerk und Host prüfen; Auto-Retry beim nächsten Intervall; alter Cache bleibt |
| `host_error` | Host hat geantwortet, sein Verwaltungsdienst aber mit einem Fehler (HTTP 5xx, auch „is down or is not a VIM server“) | Kurzer Aussetzer: bei eingeschalteter Automatik genau ein Nachlauf nach wenigen Minuten, danach wieder das Intervall; bleibt es, hostd und Speicher auf dem Host prüfen; alter Cache bleibt, keine Pause |
| `certificate` | ESXi-Zertifikat konnte nicht verifiziert werden oder fehlt im strikten Modus | Hostnamen, Gültigkeit und gespeichertes CA-Bundle bzw. Serverzertifikat prüfen; danach strikten Test wiederholen |
| `tls` | TLS-Handshake außerhalb der Zertifikatsprüfung gescheitert | HTTPS-Port, TLS-Version und Gegenstelle prüfen |
| `auth` | Anmeldung abgelehnt: falscher Benutzer, falsches oder abgelaufenes Passwort | Zugang korrigieren; **Auto-Abruf pausiert** bis zur Änderung (Kontosperren-Schutz), kein Auto-Retry; vor einem Einzel-Retry „Abgelehnte Anmeldung und Kontosperre“ lesen |
| `authz` | Rechte reichen nicht | ESXi-Rolle des Kontos erweitern (Profil oben) |
| `ansible_dns` | Ansible-Hostname nicht auflösbar | Ansible-Hostname sowie DNS/Suchdomäne des Portal-Containers prüfen |
| `ansible_unreachable` | Verbindung zum Ansible-Host kam nicht zustande | Netzwerk, Firewall und SSH-Port zwischen Portal und Ansible-Host prüfen |
| `ansible_auth` | Anmeldung am Ansible-Host abgelehnt | Ansible-Zugang und SSH-Anmeldeverfahren prüfen; der ESXi-Zugang pausiert nicht |
| `ansible_host_identity` | Host-Schlüssel unbestätigt, abweichend oder nicht dauerhaft prüfbar; Anmeldung gesperrt | [SSH-/SFTP-Vertrauensanker](trust-flows.md#ssh-und-sftp-zum-ansible-host) unabhängig vergleichen und ausdrücklich bestätigen; der ESXi-Zugang pausiert nicht |
| `ansible_authz` | Ansible-Sitzung oder entfernte Aktion nicht erlaubt | Rechte der Ansible-Sitzung und der betroffenen Aktion prüfen; der ESXi-Zugang pausiert nicht |
| `ansible_preflight` | Ansible-Host erreichbar, Toolchain-Vorprüfung fehlgeschlagen | Im Auftragsprotokoll die fehlgeschlagene Komponente nachsehen und den Host vervollständigen |
| `ansible_config` | Playbook, Modul, Collection, Controller-Abhängigkeit oder Rechteerhöhung auf dem Ansible-Host unvollständig | Ansible-Installation, Collections, Python-Abhängigkeiten und die become-Konfiguration prüfen |
| `ansible_sftp` | SFTP-Subsystem oder Dateiübertragung fehlgeschlagen | Zielpfad, Rechte, freien Speicher und SFTP-Subsystem auf dem Ansible-Host prüfen |
| `ansible_timeout` | VirtuSphere-SSH-/SFTP-Zeitbudget nach aufgebauter Verbindung überschritten | Auftragsprotokoll auf einen stillstehenden Schritt prüfen; dies ist kein ESXi-Timeout |
| `ansible_transport` | Sonstiger SSH-/Transportfehler zum Ansible-Host | SSH-Dienst, Transportweg und technischen Text im Auftragsprotokoll prüfen |
| `http` | Nur lesbarer Legacy-Wert eines älteren Abrufs | Einen neuen Abruf starten; kein Lauf schreibt diesen Code |
| `ssh` | Nur lesbarer Legacy-Wert eines älteren Abrufs ohne Herkunftstrennung; kein Producer schreibt ihn | Einen neuen Abruf starten; das Auftragsprotokoll des alten Abrufs nennt die tatsächliche Ursache |
| `worker` | Bereitstellungsdienst- oder Datenbankfehler | Bereitstellungsdienst, Datenbankverbindung und Auftragsprotokoll prüfen |
| `parse` | Marker, Ausgabe oder Ergebnisvertrag unerwartet | Technischen Text im Auftragsprotokoll prüfen |
| `config` | Portal-/Auftragskonfiguration vor dem entfernten Lauf unvollständig | Portal- und Auftragskonfiguration prüfen; Ansible-Voraussetzungen haben eigene Codes |

Die Kategorien sind die SSoT-Liste `VIRTUSPHERE_INVENTORY_ERROR_CATEGORIES` in `lib/inventory_error_constants.php`; der bestehende Require-Pfad `lib/deploy_constants.php` lädt sie mit. Nur der exakte Code `auth` pausiert einen ESXi-Zugang; insbesondere `ansible_auth` und `ansible_authz` tun das nicht. `http` bleibt ausschließlich für lesbaren Altbestand erhalten. Die typisierten Producer schreiben SFTP-Budgetüberschreitungen als `ansible_timeout`, andere SFTP-Fehler als `ansible_sftp` und lokale SSH-/SFTP-Voraussetzungen als `config`; dazu gehören auch ein fehlender wirksamer Ansible-Quellpfad und eine fehlende, unlesbare oder nicht eindeutig gepinnte `requirements.yml`. Diese Prüfung läuft vor jeder SSH-/SFTP-Operation und liest dieselbe Quelle wie der Playbook-Upload. Gewöhnliche Exceptions mit ähnlich klingendem Text werden nicht in einen Budgettyp umgedeutet. Die eine gemeinsame Funktion `ansible_connection_error_category()` (`lib/connection_errors.php`) qualifiziert jeden generischen Befund als Ansible-Host-Ursache, bevor der Bereitstellungsdienst im Inventarauftrag (SSH-/Transport-Phase) oder der Volltest ihn speichert: eine abgelehnte Anmeldung, ein DNS-Fehler oder eine verweigerte Verbindung auf diesem Weg landen als `ansible_auth`/`ansible_dns`/`ansible_unreachable`, nie als das generische `auth`/`dns`/`unreachable`, das dieselbe Zeile wie einen ESXi-Fund aussehen ließe. `ssh` hat keinen Schreiber: Der Preflight-Exitcode setzt `ansible_preflight`, weil eine fehlgeschlagene Vorprüfung eine Komponente **auf** dem Ansible-Host benennt und nicht die Verbindung zu ihm. Bestehende Altzeilen bleiben lesbar. Es gilt die verbindliche Reihenfolge aus Abschnitt 3 des Masterplans: Ein `mysqli_sql_exception` bleibt phasenunabhängig `worker`, weil ein Datenbankausfall keine Aussage über den entfernten Host ist; eine lokale Transport-Fehlkonfiguration bleibt phasenunabhängig `config`; ein Zeitbudget wird nur auf den drei Wegen zum Ansible-Host zu `ansible_timeout`; und die eigene Phase des Uploads sagt einen sonst generischen Transportbefund als `ansible_sftp`.

### Abgelehnte Anmeldung und Kontosperre

Ansible gibt den Fehlertyp der vSphere-API nicht weiter, nur Text. Als abgelehnte Anmeldung (`auth`) gilt deshalb eine Fehlerzeile mit dem Präfix, das die Module selbst voranstellen: „Unable to log on“. Es steht auch vor einem abgelaufenen Passwort und vor einem unbekannten Servertext. Daneben zählen die belegten Servertexte „Cannot complete login“ und „incorrect user name or password“ sowie der Fault-Name `InvalidLogin`. Das Wort „authentication“ in einer Fehlerzeile, etwa von einem Proxy, pausiert nicht. Eine Fehlerzeile zu fehlenden Rechten bei der Anmeldung („required permissions to log on“) ist `authz` und pausiert ebenfalls nicht. Prüfung und Belege: ADR-0023, Nachtrag 8.

Ein pausierter Zugang zeigt auf seiner Karte im Systemstatus und in seiner Zeile unter Zugangsdaten zwei Hinweise:

- **Vor dem Einzelabruf Benutzername und Passwort prüfen.** Ein weiterer Fehlversuch kann das ESXi-Konto sperren. Der Standard von ESXi ist eine Sperre von 15 Minuten nach 5 Fehlversuchen (`Security.AccountLockFailures`, `Security.AccountUnlockTime`). Diese Warnung sieht, wer den Knopf „Inventarabruf starten“ hat.
- **ESXi zählt alle Fehlversuche des Kontos.** Der Zähler gehört dem Konto auf dem Host, nicht dem Portal. Nach einer Passwortänderung müssen deshalb auch andere Dienste mit diesem Konto das neue Passwort kennen; ein einziger Dienst mit altem Passwort kann das Konto sperren, obwohl der Abruf im Portal pausiert.

Der Takt allein sperrt das Konto nicht: Ein Abruf mit falschem Passwort bricht an der ersten Abfrage ab und ist ein Fehlversuch, danach pausiert der Zugang. Bei einem Konto aus einem Verzeichnis oder aus vCenter SSO gilt die Sperrgrenze des Verzeichnisses, nicht die des Hosts.

Die Zustandszeile speichert nur die Kategorie und den Verweis auf den verursachenden Systemauftrag. Das technische Original steht ausschließlich in `deploy_job_logs` des noch aufbewahrten `deploy_jobs`-Auftrags. Die Inventarkarte rendert keine persistierte Detailspalte, und `Docker/WebAPI/logs/error.log` erhält keine zweite Kopie dieses Inventarfehlers. Der Auftragsprotokoll-Link ist deshalb bewusst an `deploy.run` und die Aufbewahrung des Auftrags gebunden.

Für unqualifizierten Altbestand gibt es keinen sicheren Backfill: Die gespeicherte Kategorie beweist nicht mehr, auf welcher Seite des früher zusammengefassten Wegs der Fehler entstand. Ein gezielter erfolgreicher Einzelabruf ersetzt die Kategorie und hebt eine Fehlpause auf. Alternativ hebt ein bewusster Einzel-Retry oder das erneute Speichern des ESXi-Zugangs die historische Pause auf; die Automatik allein überspringt einen pausierten Zugang weiterhin. `last_error_category` bleibt der knappe dauerhafte Befund. Wird der Systemauftrag nach seiner Aufbewahrungsfrist gelöscht, setzt `ON DELETE SET NULL` nur `last_job_id` zurück. Es gibt bewusst keine zweite Detailkopie in `last_error_detail`: Eine solche Spiegelung bräuchte die gemeinsame Redigierung beider Passwörter, das Löschen bei Erfolg und eine ausdrücklich beschlossene längere Aufbewahrung.

Ein Datenbankfehler, den der DB-Kanal des Bereitstellungsdienstes nicht mehr auffangen kann, trägt auch dann `worker`, wenn er den Bereitstellungsdienst mitten in einer Transportphase trifft; der technische Text im Auftragsprotokoll zeigt die `mysqli`-Meldung, und das Containerlog des Workers trägt zusätzlich seine Zustandszeile zum Ausfall.

Der Fehlerhinweis der Inventarkarte trägt bis zu zwei Links, und die beiden sind bewusst verschieden gebunden:

| Link | Erscheint bei | Bedingung |
|---|---|---|
| „Ansible-Status öffnen" | jeder Kategorie, die `inventory_error_is_ansible()` erfüllt | keine zusätzliche Berechtigung; das Ziel ist der Abschnitt `#ansible` derselben, bereits autorisierten Seite und wird über `system_status_url(VIRTUSPHERE_SYSTEM_STATUS_ANCHOR_ANSIBLE)` gebaut, nie als handgeschriebenes Fragment |
| „Auftragsprotokoll des Fehlversuchs öffnen" | jeder Kategorie | `deploy.run` **und** ein noch aufbewahrter Auftrag; sonst der Hinweis, einen neuen Abruf zu starten |

Beide stehen in der gemeinsamen `.alert-actions`-Zeile unter dem Satz und sind, wenn beide erscheinen, durch einen Mittelpunkt getrennt: nebeneinander und beide unterstrichen liest man sie sonst als einen einzigen langen Link.

Der Grund dafür: Ein `ansible_*`-Code benennt eine Störung auf einer Maschine, die diese Karte gar nicht zeigt, während Volltest und Zugangsdaten-Aktion im Abschnitt „Ansible-Host" weiterhin an `credentials.manage` hängen. Der erklärende Satz selbst bleibt für jeden Betrachter sichtbar; ihn zu verstecken hinterließe ein Warn-Badge ohne genannten Grund. Der synchrone Volltest auf der Seite Zugangsdaten liefert dieselben `ansible_*`-Kategorien, zeigt sein redigiertes technisches Detail aber direkt im Flash: Ein manueller Test schreibt kein Auftragsprotokoll, auf das er verweisen könnte.

Ampel je Zugang: Sie zeigt **nur die Gesundheit des Abrufs**. `warning` bei fehlgeschlagenem letztem Abruf oder noch nie erfolgreichem Zugang; `danger` bei Fehlerserie ab `VIRTUSPHERE_ESXI_INVENTORY_FAILURE_STREAK_DANGER` (aktuell 3) oder Auth-Pause. Ein veralteter Erfolg ist `stale` (grau): älter als `VIRTUSPHERE_ESXI_INVENTORY_STALE_FACTOR` x Intervall (aktuell 2x), bei Intervall 0 älter als `VIRTUSPHERE_ESXI_INVENTORY_STALE_AFTER_DAYS` (aktuell 7 Tage). Die Automatik auszuschalten verlängert einen Beleg nicht unbegrenzt. Ampel und Host-Eigenschaften nutzen denselben Frische-Owner; unlesbare oder zu weit künftige Erfolgszeitstempel ergeben keinen Erfolgsbeleg. Veraltet hat denselben Rang wie unbekannt. Hilfe und Legende interpolieren die Konstanten.

Dieselbe Ampel erscheint an drei Stellen und wird aus demselben Health-Snapshot berechnet: auf der ESXi-Karte im Systemstatus, als Zeiger-Badge auf der Seite Zugangsdaten und als Dashboard-Kachel „Hypervisor". Host-Eigenschaften (kostenlose Lizenz, HA-Cluster, Wartungsmodus) färben diese Ampel nicht; sie sind eigene Badges und werden bei der Bereitstellung über die Vorprüfung (ADR-0025) durchgesetzt, nicht über die Ampelfarbe.

Was die Ampel nicht beantwortet, steht als Taktzeile darunter: auf der Seite Zugangsdaten und auf der Inventarkarte im Systemstatus nennt jede Zeile unter Badge und Zeitpunkt, ob sich der Wert von allein erneuert. Badge über Zeitstempel heißt im Portal sonst überall „letzte Abfrage", und gepollt wird nur ESXi. Vier Dinge halten diesen Abruf an, und jedes muss die Zeile auf beiden Seiten beim Namen nennen, sonst ist sie dieselbe stille Behauptung an neuer Stelle:

| Grund | Reichweite | Zeile sagt | Wartungsdienst |
|---|---|---|---|
| Intervall 0 | alle Zugänge | kein automatischer Abruf (Intervall 0) | reiht nichts ein |
| Kein auflösbarer Ansible-Zugang (keiner, mehrere ohne Auswahl, Auswahl gelöscht) | alle Zugänge | kein automatischer Abruf, kein Ansible-Zugang gewählt | reiht nichts ein |
| Bereitstellungsdienst läuft nicht | alle Zugänge | kein automatischer Abruf, der Bereitstellungsdienst läuft nicht | reiht den Abruf trotzdem ein; er wartet, bis der Bereitstellungsdienst wieder läuft |
| Anmeldung pausiert | dieser Zugang | Anmeldung pausiert, kein automatischer Abruf | reiht für diesen Zugang nichts ein |

Die Reihenfolge ist die, in der ein Betreiber sie beheben muss, nicht die der Prüfung: „pausiert" zu melden, während das Intervall auf 0 steht, verspräche, dass das Aufheben der Pause den Zyklus startet. Der zweite Fall ist der stillste: ohne Ansible-Host wird kein Abruf eingereiht und nicht einmal ein Versuch gestempelt, der Zeitstempel friert also ein, während die Einstellung weiter sechs Stunden liest.

Wer prüft und wer anzeigt, entscheidet dabei nicht getrennt: `esxi_inventory_automation_blocker()` (`lib/esxi_automation.php`, Werteliste `VIRTUSPHERE_ESXI_AUTOMATION_BLOCKERS`) ist die Bedingung, auf die der Wartungsdienst überspringt und aus der die Zeile ihren Satz macht. Den Zustand des Bereitstellungsdienstes übergeben ihr nur die Anzeigen; der Wartungsdienst fragt ohne ihn und reiht deshalb auch bei stehendem Bereitstellungsdienst ein. Ein weiterer Grund, der nur im Dienst ergänzt würde, hätte die Zeile sonst wieder einen Zyklus versprechen lassen, den es nicht gibt; die Zuordnung Grund → Satz ist ein `match` ohne Default und wird gegen die Werteliste getestet, bricht also im Build und nicht auf der Seite.

## Grüner Abruf, trotzdem eine 0

Ein Abruf ist kein einzelner Vorgang, sondern mehrere getrennte Abfragen: Datacenter, Datastores, Standard-Portgruppen, Distributed-Portgruppen, Host-Daten und VM-Namen samt MOID und Instance-UUID für den Kollisionsschutz. Nur die erste ist der Verbindungstest; bleibt eine der übrigen ohne Ergebnis, läuft der Abruf trotzdem sauber zu Ende. Die Karte zeigt für sichtbare Inventararten dann eine 0 und die Ampel bleibt grün, denn die Ampel beantwortet ausschließlich, ob der Abruf gelaufen ist. Eine 0 neben gefüllten Zahlen ist also kein Widerspruch, sondern der Hinweis, genau eine Abfrage nachzusehen.

Woher die einzelnen Zahlen kommen und was eine 0 dort bedeutet:

| Zahl auf der Karte | Wird gelesen von | 0 heißt üblicherweise |
|---|---|---|
| Datacenter, Datastores | Host oder vCenter, je nach Zugang | Selten. Meist darf das ESXi-Konto die Objekte nicht sehen; scheitert die Datacenter-Abfrage ganz, ist der Abruf rot statt grün |
| Portgruppen (Standard) | dem ESXi-Host selbst | Zugang zeigt auf ein vCenter statt auf den Host, oder der Portalstand ist älter als der Portgruppen-Fix (siehe Changelog) |
| Portgruppen (Distributed) | nur vom vCenter | Normalfall an einem einzelnen ESXi-Host: dort gibt es keine Distributed-Portgruppen |
| Hosts | dem ESXi-Host selbst | Zugang zeigt auf ein vCenter statt auf den Host |

Nachsehen muss man dafür nichts raten: **jeder Abruf protokolliert selbst, welche seiner Abfragen geantwortet hat.** Im Auftragsprotokoll (Systemstatus, Auftrag der jeweiligen Karte) steht direkt unter den Zahlen eine Zeile `Inventory queries:`. Sie hat genau zwei Formen:

```
Inventory queries: all 8 answered.
Inventory queries: 7 of 8 answered, 1 without an answer - networks_standard rejected (one of the following is required: cluster_name, esxi_hostname)
```

Die erste Form heißt: alle Zahlen sind belastbar, eine 0 ist dann eine echte 0. Die zweite nennt jede stumme Abfrage beim Namen und in zwei Worten den Grund. Scheitern mehrere Abfragen an derselben Ursache, was bei einem falschen Zugang oder einer unpassenden Modulversion der Normalfall ist, stehen sie gemeinsam vor einer Meldung (`datastores, hosts rejected (...)`), statt dieselbe Meldung mehrfach zu wiederholen:

| Wort | Bedeutung | Was zu tun ist |
|---|---|---|
| `answered` | Die Abfrage lief und hat geantwortet, auch wenn die Antwort leer war | Nichts. Eine 0 bedeutet hier wirklich „gibt es nicht"; der Cache übernimmt sie dann auch (siehe unten) |
| `rejected` | Die Abfrage wurde abgelehnt, oft bevor sie ESXi überhaupt erreicht hat | Die Meldung in Klammern lesen; sie stammt wörtlich vom Ansible-Modul und steht ausführlich weiter oben im selben Auftragsprotokoll |
| `skipped` | Das Playbook hatte nichts zu fragen, etwa Distributed-Portgruppen ohne bekanntes Datacenter | In der Regel nichts. Erwartet man hier Daten, zuerst die Abfrage darüber prüfen, von der sie abhängt |

Die Namen in der Zeile sind die Abfragen, nicht die Kartenzahlen. Welche es gibt und was sie speisen (die Zeile selbst nennt ihre Gesamtzahl, hier steht bewusst keine zweite):

| Abfrage | Speist |
|---|---|
| `datacenters` | die Zahl „Datacenter"; zugleich der Verbindungstest des Abrufs |
| `datastores` | die Zahl „Datastores" samt Kapazität und freiem Speicher |
| `networks_standard`, `networks_dvs` | gemeinsam die Zahl „Portgruppen" und den Portgruppen-Katalog |
| `hosts` | die Zahl „Hosts" samt RAM, Kernen und Uhrabweichung |
| `vms` | den nicht als Kartenzahl angezeigten Namens-/MOID-/Instance-UUID-Spiegel für die Kollisionsprüfung |
| `about`, `host_runtime` | die Hinweise zum Host (Produkt, Lizenz, HA-Cluster, Wartungsmodus), keine Kartenzahl |

Eine Zeile ohne `Inventory queries:` stammt aus einem Abruf, der älter ist als dieser Bericht; sie behauptet bewusst nichts über Vollständigkeit.

Für das Inventar ist ein Zugang **auf den ESXi-Host selbst** der geprüfte und empfohlene Weg; ein vCenter-Zugang liefert Datacenter und Datastores, aber weder Standard-Portgruppen noch Host-Daten.

Ein leeres Teilergebnis ist seit dem per-Query-Bericht zwei verschiedene Dinge, und der Cache behandelt sie verschieden:

- Haben **alle** Abfragen einer Art geantwortet (bei Portgruppen: beide) und die Antwort ist leer, dann ist die 0 belastbar: der Cache **löscht** die Art für diesen Zugang. Das Auftragsprotokoll sagt es wörtlich (`network: cleared (host reports none, 2 removed)`); alte Zeilen stehen zu lassen hieße, Portgruppen anzuzeigen, die der Host verloren hat.
- Wurde eine Abfrage abgelehnt oder übersprungen, beweist die leere Liste nichts: die vorhandenen Zeilen bleiben eingefroren stehen (`kept (empty result, not authoritative)`), ihre Frische wird **nicht** erneuert. In den Inventardetails trägt jede Art dafür ihren eigenen Stand („Stand: …"); eine eingefrorene Art zeigt dort ein älteres Datum als der letzte Erfolg der Karte, und genau das ist die Wahrheit.
- Ein Abruf ohne den per-Query-Bericht (älteres Playbook) entscheidet nie autoritativ: leer heißt dort weiterhin „Bestand behalten".

Zusätzlich bilanziert jede erfolgreiche Abholung ihre Normalisierung (`Inventory normalization: …`): wie viele rohe Modul-Einträge ankamen und wie viele davon verwertbar waren. Ein Eintrag, dessen Form nicht mehr passt, sah vorher exakt aus wie ein Host, der weniger hat. Der Portgruppen-Katalog zieht Portgruppen unverändert erst zurück, wenn ein Abruf sie nachweislich nicht mehr meldet (Retire, nie Delete).

## „Inventarabruf starten" bei ESXi ist ein echter Auftrag

Das Portal spricht ESXi **nie** direkt an. „Inventarabruf starten" auf der Seite Zugangsdaten hebt bei einem ESXi-Zugang die Auth-Pause auf und reiht denselben read-only Abruf ein, den auch das Speichern auslöst: über den Ansible-Host, per pyVmomi/SOAP gegen `/sdk`. `validate_certs` und der Trust-Pfad werden ausschließlich aus dem gespeicherten Modus erzeugt. Damit läuft genau der Weg, den eine Bereitstellung nimmt.

Konsequenzen für den Betrieb:

- **`strict` (bei gewähltem Zertifikatstyp):** `validate_certs: true`; `SSL_CERT_FILE` und `REQUESTS_CA_BUNDLE` zeigen auf das pro Auftrag hochgeladene `esxi-trust.pem`. Ohne gespeichertes Zertifikat stoppt die Konfiguration ausdrücklich mit `certificate`, bevor YAML-Parsing oder eine Hostantwort als Ursache erscheinen kann.
- **`legacy_insecure` („Ohne Zertifikatsprüfung“, Vorauswahl für neue Zugänge, ausdrücklich sichtbar):** `validate_certs: false`. HTTPS verschlüsselt zwar, beweist aber nicht die Identität des Hosts; ein Angreifer im LAN könnte sich als ESXi ausgeben und das ESXi-Konto abgreifen. Jeder ESXi-Zugang, der schon vor dem Trust-Modus angelegt war (Migration 0037), trägt diesen Modus, damit kein bestehender Ablauf überraschend blockiert; neue Zugänge erhalten ihn durch die Auswahl „Ohne Zertifikatsprüfung“ (ADR-0037, Nachtrag 14.10.2026).
- **Gestufte Umstellung:** Zertifikat speichern (startet den strikten Test) → nach Erfolg getrennt „Strikten Modus aktivieren“. Host, Benutzer, Passwort oder Zertifikat zu ändern verwirft den Testbeleg. Der Rückweg ist die Auswahl „Ohne Zertifikatsprüfung“ im Bearbeiten-Formular: Sie fragt vorher nach, entfernt das gespeicherte Zertifikat und wird protokolliert (`trust_mode_changed`).
- **Die Meldung und der Befund haben getrennte Aufgaben.** Der Flash unterscheidet eingereiht, bereits offen oder fehlende/uneindeutige Ansible-Auswahl. Der dauerhafte Befund steht im Systemstatus; eingereihte und laufende Aufträge sowie der letzte beendete Abruf sind dort direkt verlinkt. Auch ein erfolgreicher Abruf behält den Link, damit Teilabfragen und Nullwerte prüfbar bleiben.
- **Das Auftragsprotokoll bleibt die technische Wahrheit.** `deploy_esxi_inventory_state.last_job_id` merkt sich nur, welcher Auftrag den dauerhaften Befund erzeugt hat; Status und Ausgabe bleiben in `deploy_jobs` und `deploy_job_logs`. Der Fremdschlüssel verwendet `ON DELETE SET NULL`: löscht die Aufbewahrung den 30 Tage alten Systemauftrag, zeigt ein alter Fehler einen verständlichen Hinweis statt eines toten Links. Ein neuer Abruf erzeugt wieder einen exakten Verweis.
- **Ein Ansible-Zugang wird weiterhin sofort geprüft** (SSH-Anmeldung plus alle weiteren Prüfungen des Volltests), denn dieser Weg läuft aus dem Portal heraus. Der Volltest hat einen eigenen konfigurierbaren Zeitplan, unabhängig vom Inventarabruf; siehe [Automatischer Ansible-Volltest](ansible-full-test.md). Unabhängig davon altert sein Ergebnis: Ein bestandener oder eingeschränkt bestandener Test wechselt nach Ablauf des Gültigkeitsfensters (mindestens `VIRTUSPHERE_ANSIBLE_PREFLIGHT_STALE_AFTER_DAYS` Tage, bei langem Intervall das Doppelte des Intervalls) auf „Veraltet". Das meldet keinen Defekt, sagt aber auch nicht mehr, dass heute alle Prüfpfade funktionieren. Ein Fehlschlag altert nie; ein bekannter Defekt darf nicht ins Neutrale verschwinden. Der Systemstatus zeigt daneben den letzten vom Bereitstellungsdienst bearbeiteten Missionsauftrag mit Ausgang, Zeit und Auftragsprotokoll. Er stammt direkt aus `deploy_jobs`, belegt nur seinen ausgeführten Modus und erneuert den Volltest nicht; ein nie übernommener Auftrag (`attempts = 0`) und missionslose Inventaraufträge bleiben außen vor, letztere stehen auf der ESXi-Zeile.

Historisch prüfte der Test `{host}:{port}/rest/appliance/system/version` mit PHPs strikter Zertifikatsprüfung. Beides war falsch: der Pfad gehört zur Management-API der vCenter Server Appliance und fehlt auf einem einzelnen ESXi (HTTP 404 trotz korrekter Zugangsdaten), und die Prüfung lehnte das ab Werk selbstsignierte Host-Zertifikat ab, das der Betrieb akzeptiert. Der Test meldete also rot bei völlig gesunden Zugängen. Dieser Weg ist entfernt (ADR-0023, drittes Amendment).

## Was der Host kann: Capability-Hinweise

Nach jedem **erfolgreichen** Abruf merkt sich das Portal je Zugang, was der Host ist und was er gerade tut: `api_type` (direkt am Host oder über vCenter), Produkt und Version, Lizenzname, ob es eine kostenlose Lizenz ist, ob der Host in einem vSphere-HA-Cluster liegt und ob er im Wartungsmodus ist.

Das sind **keine Fehlerkategorien**. Die Tabelle oben beschreibt einen Abruf, der gescheitert ist; diese Angaben beschreiben einen Host, dessen Abruf geklappt hat. Ein Zugang kann grün leuchten und trotzdem einen Hinweis tragen.

| Hinweis | Badge | Bedeutung | Auswirkung |
|---|---|---|---|
| Kostenlose Lizenz | gelb | Die kostenlose ESXi-Lizenz (auch 8.0 U3e) hat nur eine lesende API. | Inventar läuft. Ein aktueller Befund sperrt jeden schreibenden Modus beim Einreihen und erneut im Bereitstellungsdienst; nur MAC-Export und Inventarabruf bleiben möglich. Ein veralteter Befund warnt nur. |
| HA-Cluster | gelb | Der Host gehört zu einem vSphere-HA-Cluster. | ESXi schaltet dort den Autostart ab. Der Autostart-Schritt wird übersprungen (im Modus `full`) beziehungsweise der Auftrag abgelehnt (im Modus `autostart`). |
| Wartungsmodus | grau/blau | Vorübergehender Zustand des Hosts. | Nur Information, keine Fehlkonfiguration. |
| ESXi-Version | kein eigenes Badge | Produkt und Version stehen auf der ESXi-Karte („VMware ESXi 7.0.3“). | Aus der aktuellen Version leitet der Bereitstellungsdienst die Hardwareversion neuer VMs ab (7.0: 17 bis 8.0 Update 2: 21). Eine aktuelle Version unter 7.0 sperrt `create` und `full`; eine VM, deren Guest OS die Version noch nicht kennt, ebenfalls. Ein veralteter Befund sperrt nicht, dann wählt ESXi die Version (ADR-0023 Nachtrag 7). |

**Unbekannt heißt unbekannt.** Ist eine Angabe nicht bekannt (nie abgerufen, alter Cache, Modul liefert das Feld nicht), erscheint gar kein Hinweis. Sie wird nie als „ist in Ordnung" gelesen: eine Ablehnung aus einer **Fähigkeit dieses Hosts** (kostenlose Lizenz, HA-Cluster) setzt immer eine Angabe aus einem **frischen** erfolgreichen Abruf voraus. Veraltete oder fehlende Angaben warnen dort nur und lassen den Auftrag laufen, denn ESXi bleibt die Autorität (Cache-blockiert-nie-Regel).

Genau **eine** Ablehnung gehorcht dieser Frische-Regel nicht, und das ist beabsichtigt: das **Datacenter**. Das ist keine Aussage über den Host, sondern ein Pflichtfeld der erzeugten `serverlist.yml`, für das der Cache nur die Standardquelle ist. Lässt die Mission es leer und meldet der gewählte Zugang nicht genau eines (noch kein Abruf, oder mehrere), wird der Auftrag abgelehnt, statt mit leerem Wert zu laufen. Die Unterscheidung steht in ADR-0023, Nachtrag 4. Ein Datacenter, das die Mission **trägt**, fragt den Cache gar nicht; ein Wert, den der Cache nicht kennt, ist immer nur eine Warnung.

**Verifikation der Capability-Feldpfade am produktiven Host (einmalig nach Rollout):** Inventarabruf starten, im Auftragsprotokoll die Zeile `ESXi capabilities: product=... api=... license=...` lesen und mit der Karte im Systemstatus vergleichen. Stimmt ein Feldpfad nicht, bleibt der Wert leer und es erscheint kein Hinweis; kaputtgehen kann nichts.

Dabei gleich drei Anzeigen mitprüfen, die dieselben Facts lesen und bisher nur gegen eingespielte Testdaten belegt sind:

- **Endpunktzeile auf der ESXi-Karte** („über vCenter · VMware ESXi 8.0.2"). Sie erwartet `about.apiType` mit genau `VirtualCenter` oder `HostAgent`; jeder andere Wert wird bewusst nicht geraten, dann nennt die Zeile nur die Version. `SystemStatusHostFactsTest` pinnt diese Zuordnung.
- **Kernanzahl je Host-Zeile** unter „Inventardetails öffnen" (`ansible_processor_cores`, ersatzweise `hardware_num_cpu_cores`).
- **Uhrabweichung** ebendort. Sie erscheint nur, wenn die Facts eine Host-Zeit liefern (`ansible_host_date_time_epoch`) **und** die Abweichung `VIRTUSPHERE_ESXI_CLOCK_SKEW_WARN_SECONDS` erreicht. Bleibt sie auf einem Host mit bekannt verstellter Uhr aus, fehlt der Fact, nicht die Abweichung.

Auch hier gilt durchgehend: fehlender Fact heißt keine Anzeige, nie eine erfundene Zahl.

**Bewusste Grenze: `connectionState` wird nicht abgefragt.** Diese vCenter-Eigenschaft beschreibt, ob ein Host aus Sicht seines vCenters verbunden ist (`connected`/`disconnected`/`notResponding`). Auf dem unterstützten Bereitstellungsweg, direkt gegen den Standalone-Host, ist sie ohne Aussage: erreicht der Abruf den Host, ist er verbunden, erreicht er ihn nicht, meldet die Fehlerkategorie das präziser. Auf dem read-only vCenter-Inventarweg hieße das: ein im vCenter als getrennt geführter Host fällt hier nur dadurch auf, dass seine Abfragen leer oder abgelehnt ausfallen, nicht durch einen eigenen Hinweis. Wer diesen Zustand überwachen will, tut das im vCenter selbst.

## Autostart auf dem ESXi-Host

Ausführlich in ADR-0025. Kurz für den Betrieb:

- Die Mission trägt die **Standardwerte des Hosts** (Start-/Stoppverzögerung, Aktion beim Herunterfahren, Warten auf den VMware-Tools-Heartbeat), jede VM optional einen **eigenen Wert**. Ein leeres Verzögerungsfeld an der VM bedeutet „erbt von der Mission". `0` bedeutet „ohne Wartezeit" und ist etwas anderes.
- Die **Reihenfolge** ergibt sich aus den Startverzögerungen, nicht aus einer Nummer. Grund: ein offener Fehler in `community.vmware` lehnt jede Startreihenfolge über 1 ab.
- Der Modus `autostart` schreibt die Richtlinie. Ein Häkchen zurückzunehmen und den Modus erneut zu fahren entfernt den Eintrag der VM wieder. Nur VMs, die im Auftrag ausgewählt sind, werden geschrieben.
- Der Autostart-Schalter des **Hosts** wird nie ausgeschaltet, nur eingeschaltet: auf einem Host können VMs mehrerer Missionen liegen. Teilen sich mehrere Missionen einen Host, gewinnt die zuletzt geschriebene Mission dessen Standardwerte. Deshalb die Verzögerungen je VM überschreibbar.
- `guestShutdown` und „auf Heartbeat warten" brauchen die **VMware Tools** im Gast. Fehlen sie, verstreicht die Stoppverzögerung und die VM wird hart ausgeschaltet.

## Offline-/Datenschutz-Garantie

- Fehlgeschlagene Abrufe (unreachable/auth/authz) sind nie ein Abwesenheitsbeleg; ohne frischen Erfolgslauf wird nichts retired. Der Katalog friert auf dem letzten guten Stand ein.
- „Frischer Erfolgslauf" heißt: eine Zustandszeile mit `last_status = 'ok'` **und** einem `last_success_at`-Zeitstempel (`repo_esxi_inventory_has_fresh_success()`). Das Statuswort allein genügt nicht, denn eine Zeile kann `ok` tragen, ohne dass je ein Abruf durchgelaufen ist (Backfill, von Hand gesetzt). Eine solche Zeile darf das Stilllegen nicht scharfschalten.
- Ein Erfolgslauf mit 0 Ergebnissen für eine Kategorie behält den Bestand (Leer-Ergebnis-Guard).
- Das Ersetzen der Cache-Zeilen eines Zugangs ist DELETE plus INSERT und läuft in einer Transaktion (`repo_transaction()`). Ein Abbruch mitten drin darf den leeren Zwischenstand nie committen: der Sync liest genau diese Tabelle als Anwesenheitsbeleg und würde die Portgruppen des Hosts stilllegen. Der Sync selbst liest Beleg und Katalog in derselben Transaktion, entscheidet also nicht gegen einen Stand, den ein paralleler Abruf schon ersetzt hat.
- Missions- und VM-Felder sind Name-Strings und werden vom Sync nie angefasst; das Löschen eines Zugangs entfernt nur Cache-Zeilen.

## ESXi-Uhrabweichung (Diagnose)

Sofern die Host-Facts eine Host-Zeit liefern, zeigt die Host-Zeile unter „Inventardetails öffnen" (Systemstatus) eine Uhrabweichung zum Pull-Zeitpunkt an, sobald sie `VIRTUSPHERE_ESXI_CLOCK_SKEW_WARN_SECONDS` erreicht; darunter wird nichts gezeigt, weil ein paar Sekunden normal sind. Dieselbe Konstante interpoliert die Hilfe in ihre Erklärung, Text und Verhalten können nicht auseinanderlaufen. Das ist eine Diagnose, keine Live-Uhr: eine stark verstellte ESXi-Uhr kann den Domänenbeitritt frisch erzeugter VMs (Kerberos, ±5 min) brechen. Behebung über NTP auf dem ESXi-Host, nicht im Portal.

## Datacenter und Datastore: Mission als Standard, VM als Ausnahme

Beide Felder sind harte Auswahlfelder aus dem Inventar. Beim Datastore trägt jede Option den freien Speicher des letzten Abrufs; der gespeicherte Wert bleibt der reine Name. Ein gespeicherter Wert, den das Inventar nicht kennt, bleibt als eigene Option mit dem Zusatz „nicht im aktuellen Inventar" wählbar und geht nie verloren; die Auswahl vergleicht dabei exakt, alle Warnlogik case-insensitiv.

Freitext erscheint nur noch, solange das Inventar einer Art leer ist: dann gibt es nichts anzubieten, und ein reines Dropdown würde handlungsunfähig machen. Sobald Namen im Cache liegen, kommen neue Werte über einen Inventarabruf hinzu. Ein Wert, der nur auf einem noch nie abgerufenen Zugang existiert, ist bis zu dessen erstem Abruf nicht wählbar; das ist ein bewusster Kompromiss. Die Machine-API und der Missions-Import akzeptieren weiterhin beliebige Zeichenketten. Ein Wert außerhalb des Inventars wird nachträglich als Abweichung gemeldet, nicht vorab verhindert.

Auflösung je VM bei der Bereitstellung:

| Feld | 1. Wahl | 2. Wahl | 3. Wahl |
|---|---|---|---|
| Datacenter | VM-Wert | Missionswert | das einzige Datacenter des gewählten ESXi-Zugangs |
| Datastore | VM-Wert | Missionswert | keine, der Missionswert ist Pflicht |

**Der Datastore der Mission bleibt Pflicht.** Ein Host hat fast immer mehrere, und das Ansible-Modul
hat dafür keinen Standardwert. Das **Datacenter der Mission darf dagegen leer bleiben**: ein
einzelner ESXi-Host kennt genau ein (implizites) `ha-datacenter`, das erst beim Bereitstellen
feststeht, weil dort der Zielhost gewählt wird. Beim Einreihen eines Auftrags wird geprüft, ob sich
der Wert auflösen lässt; ist er es nicht, wird der Auftrag abgelehnt:

| Lage beim Einreihen | Ergebnis |
|---|---|
| Mission hat ein Datacenter | wird verwendet, das Inventar wird nicht befragt |
| Mission leer, Zugang meldet genau eines | wird übernommen |
| Mission leer, Zugang hat noch kein Inventar | Ablehnung: Inventar aktualisieren oder Wert setzen |
| Mission leer, Zugang meldet mehrere (vCenter) | Ablehnung: die Kandidaten werden genannt |

Ändert sich der Cache zwischen Einreihen und Lauf, prüft der Bereitstellungsdienst erneut und lässt den Auftrag
sichtbar scheitern, statt in ein geratenes Datacenter zu bereitstellen. Bestandsmissionen behalten
ihren gespeicherten Wert; er wird nicht automatisch geleert.

Zwei weitere Eigenheiten:

- **Der Datastore-Override wirkt nur beim Anlegen der VM.** Nur `createVMLaunch-ESXi_playbook.yml` liest `datastore_name`; Ein- und Ausschalten, Start und Export lesen ausschließlich `datacenter_name`. Eine bereits angelegte VM zieht durch eine Änderung nicht um.
- **Pro Disk ist ein eigener Datastore derzeit nicht möglich.** Der Top-Level-Parameter `datastore` von `community.vmware.vmware_guest` überstimmt laut Moduldoku `disk[].datastore` und lässt ihn ignorieren; genau diesen Parameter setzt das create-Playbook. Ein Feld dafür wäre wirkungslos. Voraussetzung für eine Umsetzung wäre ein Playbook-Umbau plus Verifikation gegen den produktiven Host.

Die Mission speichert keinen Zugang; der Zielhost wird erst bei der Bereitstellung gewählt. Die Auswahlliste ist deshalb eine Vereinigung über alle Zugänge. Gruppiert wird nach dem **Risiko**, nicht nach der Herkunft: Die Frage am Feld lautet nicht „wer hat den Wert gemeldet", sondern „übersteht dieser Wert die Host-Wahl, die ich später treffe". Jeder Name steht in genau einer Gruppe:

- **Auf allen ESXi-Zugängen vorhanden**: der Wert übersteht jede Host-Wahl.
- **Nur auf einigen Zugängen** (mehr als einer, aber nicht alle): die Gruppe nennt die betroffenen Zugänge.
- **Nur auf `<Zugang>`**: die Gruppe nennt Name und Adresse des einen Zugangs. Wer hier wählt, legt die spätere Host-Wahl fest.

Gezählt werden nur Zugänge mit mindestens einem erfolgreichen Abruf (`last_success_at`), dieselbe Belegregel wie im Portgruppen-Präsenzbericht. Ein Zugang, der erfolgreich abgerufen hat und tatsächlich keinen Datastore meldet, bleibt im Nenner; sonst würden die Datastores der übrigen Hosts als „überall vorhanden" gelten, während ein ganzer Host fehlt. Gibt es noch keinen einzigen erfolgreichen Abruf, wird nichts als „auf allen" ausgewiesen. Melden alle dasselbe, entsteht genau eine Gruppe und die Liste bleibt flach.

Vorbelegung und das Ausblenden des Feldes „Datacenter" (in Mission und VM-Editor) hängen weiterhin allein an **exakt**: alle Zugänge melden dieselben Namen **und** jeder eingerichtete Zugang hat mindestens einmal erfolgreich abgerufen. Die Gruppierung entscheidet nur die Darstellung; beide Fragen sind verschieden und dürfen nicht zusammenfallen. Ein nie abgerufener Zugang kann nicht belegen, was er hat; dann bleibt das Feld sichtbar, es wird nichts vorbelegt, und der Hinweis am Feld verlinkt auf die Systemstatus-Karte des betroffenen Zugangs. Ein ausgeblendetes Feld sendet seinen Wert weiter über ein verstecktes Eingabefeld, sonst würde Speichern eine bestehende Abweichung löschen.

Der freie Speicher in den Datastore-Optionen folgt dem **schlechtesten meldenden Host**: der kleinste gemeldete Wert, weil der Zielhost noch nicht feststeht. Meldet auch nur einer der Hosts den Datastore als in Wartung oder nicht erreichbar, steht statt einer Zahl der Zusatz „Wartung", und die Bewertung bleibt offen.

Beide Editoren zeigen dieselben Hinweise unter den Feldern, abgeleitet aus dem, was tatsächlich gerendert wird: Ist die Liste flach, wird keine Gruppierung behauptet; ist kein Abruf offen, erscheint gar kein Hinweis.

## Speicherbedarf beim Bereitstellen

Die Bereitstellungsseite zeigt nach der Missionsauswahl, wie viel Plattenplatz der Auftrag je Ziel-Datastore belegt: die Summe der **provisionierten** Datenträgergrößen der angehakten VMs, gruppiert über dieselbe Auflösung, die auch das Playbook bekommt (VM-Override, sonst Missionswert). Eine VM ohne Datenträger-Zeilen zählt mit dem Standarddatenträger, der auch tatsächlich angelegt würde.

Nach Wahl des ESXi-Zugangs wird der Bedarf dem gecachten `free_bytes` dieses Zugangs gegenübergestellt und je Zeile als ausreichend oder voraussichtlich zu klein bewertet. Ist beim Laden der Seite bereits ein Zugang gewählt (etwa nach einem Missionswechsel oder einem Validierungsfehler), rendert der Server diese Zellen sofort mit; JavaScript aktualisiert sie danach. Dieselbe Tabelle steht serverseitig auch in der Zeitplan-Vorschau. Beide Wege sind damit ohne JavaScript verbindlich.

Die Anzeige ist **warnend, nie blockierend** (Cache-blockiert-nie-Regel): fehlt der Zugang, der Datastore oder der Wert, lautet die Bewertung „keine Angabe". Die Zahlen sind so alt wie der letzte Abruf, und Thin-Datenträger belegen anfangs weniger als ihre provisionierte Größe.

**Fehlender Wert heißt überall „unbekannt", nie 0.** Ein `free_bytes` von SQL NULL ist eine Lücke im Cache und keine Zahl. Alle drei Anzeigen (Inventardetail im Systemstatus, Speicherbedarf beim Bereitstellen, Beschriftung der Auswahlliste) lesen denselben Helfer `esxi_datastore_usable_free_bytes()`; vorher zeigte das Inventardetail dieselbe NULL als „0 B frei" neben einer vollen Kapazität, während die Bereitstellungstabelle sie korrekt als „keine Angabe" führte.

**Wartungsmodus und Erreichbarkeit.** Das Playbook liefert je Datastore auch `accessible` und `maintenanceMode`; beide landen als Zusatzdaten in `deploy_esxi_inventory.meta_json`, ohne Schemaänderung (dieselbe Art Zusatzdaten wie bei Netzwerken und Hosts). Beide sind dreiwertig: Ein Feld, das der Abruf nicht liefert, gilt als **unbekannt** und nie als „gesund"; umgekehrt zieht ein unbekannter Zustand keine vorhandene Zahl zurück. Ein Datastore in Wartung wird in den Auswahllisten gekennzeichnet und im Systemstatus mit einer Marke versehen; sein freier Speicher gilt als unbekannt statt als verfügbar, sodass die Bewertung offen bleibt statt Platz zu versprechen.

**Jeder Abruf protokolliert seine Health-Felder.** Im Auftragsprotokoll steht direkt unter der Zeile `Inventory queries:` die Zeile `Datastore health:`. Sie nennt, für wie viele Datastores Erreichbarkeit und Wartungsmodus überhaupt ankamen, und danach namentlich die in Wartung oder nicht erreichbar. Auch der gute Fall wird geschrieben, aus demselben Grund wie bei den Abfragen: Eine Flotte ohne Wartung und ein Feldpfad, den der Abruf nicht mehr trifft, sähen sonst identisch aus.

## Abweichungen und Portgruppen-Neuzuweisung

Eine Abweichung wird je Objektart nur dann ermittelt, wenn jeder konfigurierte
ESXi-Zugang einen qualifizierten Semantik-2-Namensstand für diese Art besitzt.
Eine bestätigte leere Menge ist dabei ein vollständiger Negativbeleg; eine
abgelehnte, übersprungene oder nie qualifizierte Abfrage ist keiner. Ein später
fehlgeschlagener Abruf erhält den älteren Namensstand als historische Diagnose,
macht ihn aber nicht aktuell. Der Systemstatus nennt deshalb pro Art aktuellen,
historischen oder nicht auswertbaren Beleg samt letzter Beobachtung. Fehlende
Belege erzeugen weder eine Abweichung noch eine Bereitstellungsfreigabe.

Geprüft werden Missionen (Datacenter, Datastore, WDS-Portgruppe), Vorlagen,
VM-Overrides und VM-Netzwerkkarten. Der vollständige Befund wird einmal
ermittelt; die Oberfläche filtert ihn nach Mission, Vorlage, VM oder Art und
zeigt höchstens 50 Einträge pro Seite. Gesamtzahl, Filter und
Inventarauswahl bleiben in der URL erhalten. Der Bericht ist warnend und
ersetzt keine zielgebundene Bereitstellungsprüfung.

| Symptom | Wahrscheinliche Ursache | Maßnahme |
|---|---|---|
| Wert als „nicht im aktuellen Inventar" markiert | ESXi-Objekt umbenannt/entfernt, oder Cache veraltet | Frische prüfen (Stand-Angabe); Wert auf ESXi verifizieren, dann „Inventarabruf starten" |
| Portgruppe fehlt im Auswahlfeld | Portgruppe existiert nicht (mehr) auf ESXi oder wurde retired | Auf ESXi prüfen; nach Anlage „Inventarabruf starten"; gespeicherter Wert bleibt bis dahin wählbar |
| Portgruppe auf ESXi umbenannt | Erscheint als „alt retired, neu aktiv" (Rename nicht von Löschen unterscheidbar) | Geführte Massen-Neuzuweisung nutzen (siehe unten) |

**Geführte Portgruppen-Massen-Neuzuweisung** (Systemstatus, Rechte `missions.write` +
`vms.write`) bewahrt den exakten Rohwert einschließlich Case, Unicode und
Rand-Leerzeichen. Zuerst zeigt eine read-only Vorschau den vollständigen Scope:
Missionen, Vorlagen, VMs, Netzwerkkarten und aktive Konfliktaufträge. Die
Bestätigung ist an einen versionierten Fingerabdruck dieses Scopes einschließlich
Netzwerkbundles und MACs gebunden. Im Write werden Zielaktivität und Scope unter
der bestehenden Reihenfolge Mission → aktiver Auftrag → VM → Netzwerkkarte erneut
gesperrt und geprüft. Jede Abweichung verlangt eine neue Vorschau; ohne
Übereinstimmung erfolgt kein Teilwrite. Die Transaktion ändert ausschließlich
Portal-Datensätze und schreibt erst danach den aggregierten Audit-Eintrag.

## Teilpräsenz und VLAN-IDs im Katalog (Mehr-Host-Betrieb)

Der Portgruppen-Katalog beantwortet je Portgruppe zwei Fragen in getrennten Spalten:

- **„Auf ESXi" (Präsenz):** „auf allen Y Hosts" (grau, kein Handlungsbedarf) oder „auf X von Y Hosts" (gelb) mit den **fehlenden** Hosts. Y zählt nur Zugänge mit mindestens einem erfolgreichen Abruf; ein nie abgerufener Zugang kann Ab- oder Anwesenheit nicht beweisen. Eine Bereitstellung auf einen fehlenden Host würde die Portgruppe nicht finden; die Bereitstellungsseite warnt dafür live bei der Host-Auswahl (nicht blockierend).
- **„VLAN-ID":** vergleicht die IDs gleichnamiger Portgruppen über die Hosts. Einheitlich = graue Info „ID n"; unterschiedlich = rotes Badge mit Aufschlüsselung je ID und Host (gleicher Name, anderes Netz: wahrscheinliche Fehlkonfiguration auf einem der Hosts). Trunk-/Bereichs-Portgruppen werden nicht verglichen und neutral ausgewiesen; Zeilen ohne ID-Daten (Cache von vor dieser Funktion) zeigen einen Platzhalter bis zum nächsten Abruf.

**Verifikation der VLAN-ID-Felder am produktiven Host (einmalig nach Rollout):** manuellen Inventory-Refresh auslösen, im Auftragsprotokoll „Inventory updated ... network: N items" prüfen und auf der Portgruppen-Seite kontrollieren, ob IDs erscheinen. Das Playbook liefert die rohen Portgruppen-Objekte der `*_info`-Module; die Feldauswertung liegt im PHP-Parser. Die beiden Modulfamilien legen die ID unterschiedlich ab: Standard-Portgruppen führen `portgroup` und `vlan_id` direkt, Distributed-Portgruppen `portgroup_name` und einen Block `vlan_info` mit `vlan_id` und Trunk-Kennzeichen. Stimmen Feldpfade nicht, bleiben die Listen leer, der Empty-Guard hält den Bestand und nur die ID-Spalte bleibt stumm; kaputtgehen kann nichts.

Distributed-Portgruppen werden für das erste gemeldete Datacenter abgerufen und sind mangels DVS in der Testumgebung nicht gegen echte Daten verifiziert.

## Exakte Namen und kindweise Namensbelege

Seit Migration 0046 sind Datacenter-, Datastore- und Portgruppennamen operative
Rohwerte mit binärer Kollation. Case, innere Leerzeichen und unterstützte
Unicode-Zeichen bleiben erhalten. `Daten` und `DATEN` sind deshalb verschiedene
Ziele. Ein case-gefalteter Diagnosekey darf ähnliche Werte als Warnung zeigen,
beweist aber weder Vorhandensein noch Kapazität und darf nie einen Bereitstellungs- oder
MAC-Erfolg auswählen.

Leere oder nur aus Leerzeichen bestehende Namen, NUL, Unicode Cc/Cf/Cs,
ungültiges UTF-8 und überlange Werte sind nicht operative Namen. Ein vollständig
ungültiger Marker lässt den Pull fehlschlagen. Andere Randwerte bleiben im
Systemstatus als unsupported sichtbar, werden aber aus Pickern, Katalogbeweisen,
Speicherbewertung und Datacenter-Ableitung ausgeschlossen.

Der Inventarzustand führt Namenssemantik und Belege getrennt je Kind:

- Semantik 2 bedeutet, dass genau dieses Kind vollständig beantwortet und vom
  exakten Writer geschrieben wurde. Ein erfolgreiches Datastore-Kind wertet
  beispielsweise kein fehlgeschlagenes Datacenter-Kind auf.
- `kind_freshness_json` hält den letzten positiven Stand auch für
  answered-empty. `kind_observation_json` hält daneben den letzten Versuch und
  dessen Ausgang. Ein späterer Fehler darf den älteren Beleg weder löschen
  noch auffrischen.
- Portgruppen-Retirement bleibt eingefroren, bis jeder relevante Zugang
  Semantik-2-Belege besitzt. Ein Altreader darf Case-Varianten niemals
  zusammenfalten.

Ein leeres Missions-Datacenter wird nur abgeleitet, wenn der gewählte Zugang
genau einen unterstützten Semantik-2-Rohnamen mit positiven Belegen bis
einschließlich 172800 Sekunden Alter liefert. Zero-Match, mehrere Werte,
unsupported, zukünftige Zeit oder ältere Belege blockieren mit einer
konkreten Konfigurationsursache. Ein explizit gespeicherter Missionswert
umgeht diese Ableitung. Der Request verwendet für alle Altersentscheidungen
dieselbe Zeitprobe; ein normaler Inventarabweichungshinweis bleibt warn-only.
