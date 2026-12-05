# VirtuSphere MECM-Integration – PowerShell

> MC01-Übergang: Der Clientinstaller ist vor jedem Content-/MECM-Write
> gesperrt. Alte `-WebApi`-/`-ContentShare`-Clientaufrufe weiter unten sind
> historisch und derzeit nicht ausführbar. Common besitzt keinen DNS-/IP-
> Fallback mehr; bestehende Client-/MECM-Stände brauchen einen getrennten,
> freigegebenen Cutover. Auch der Serverinstaller ist vor allen Writes
> gesperrt: Er würde sonst Reporter/Common V2 allein in Paketvorlagen
> veröffentlichen, während Core V1 noch auf Clients liegt. Ausnahme seit
> 15.10.2026: `-Upgrade -ServerOnly` tauscht nur Serverskripte und Aufgaben und
> lässt die Paketvorlage unverändert (siehe „Reines Serverupdate“).

Diese Skripte verbinden den MECM-Server mit der VirtuSphere-WebApp. Sie
laufen als geplante Aufgaben auf dem MECM-Server (`mecm/`) bzw. werden über das
MECM-Software-Center auf die PXE-installierten Clients verteilt (`clients/`).

`removeOldVersion: "true"` fordert die automatische Entfernung ersetzter
Altversionen an. Der Autoimporter plant und revalidiert dafür eindeutigen
numerischen Zielstand, stabile IDs, VirtuSphere-Ownership, fehlende Referenzen
sowie einen von MECM angenommenen Ersatzauftrag mit sichtbar begonnener
Verteilung und Deployment. Danach entfernt er alte Deployments,
Applications und Collections in dieser Reihenfolge. Der DP-Stand ist
keine Voraussetzung.
Freie oder doppelte Versionsstrings, parallele Quellversionen und Altobjekte
ohne Marker bleiben erhalten. Ein Portal-Retirement ist kein MECM-Löschauftrag.
Eine gesperrte, mehrdeutige oder nicht numerisch ordnungsfähige Quellauswahl
klassifiziert nur strikt belegbar ältere Bestände; sie erzeugt weder eine
Altklassifikation für höhere oder gleichwertige Bestände noch eine Löschung.

`retire-VirtuSphere-LegacyGetInfo.ps1` baut die manuell angelegten
Altanwendungen `client_getinfo` und `client_getinfo_2.1` bis Retire zurück:
ohne `-Apply` nur ein lesender Bericht mit Plan-ID, danach getrennt die Stufen
`DisableDeployments` und `Retire`, jede einzeln bestätigt, neu gelesen,
journalisiert und zurückgelesen. Es löscht nichts. Ablauf und Voraussetzungen
stehen in `docs/operations/mecm-integration.md` im Abschnitt zu den
Altanwendungen unter „Client-Anwendungen“.

`survey-VirtuSphere-MecmSite.ps1` ist eine rein lesende Standort-Erhebung für
MC02 und MC03 (Modul `mecm\VirtuSphere-SiteSurvey.ps1`). Es läuft auf jeder
MECM-Site, auch ohne VirtuSphere-Registry, und gibt einen JSON-Bericht auf
stdout aus. Es wird nicht installiert und von keiner Aufgabe aufgerufen; der
Server-Installer kopiert das Modul nur wie alle Dateien unter `mecm\` mit.
Aufruf und Auswertung stehen in `docs/operations/mecm-integration.md` im
Abschnitt „Standort-Erhebung“.

`install-VirtuSphere-Clients.ps1` liest vor jedem anderen Schritt den
MC02-Preflight (`mecm\VirtuSphere-ClientPreflight.ps1`, `-ValidateOnly` endet
dort). Er prüft vier Punkte mit Standortdaten: deckt die RBAC-Sicht des
Aufrufers (eigene SID und Gruppen) die Bereiche der Zielanwendungen und die
Zielsammlungen ab (`rbac_scope`), zeigen `PackagesBase` und `ContentShare` über
die Freigabe dieses Rechners auf dasselbe Verzeichnis (`source_mapping`), was
verweist siteweit von außerhalb der Clientkette auf die Zielanwendungen
(`references`), und folgen die Deployments der Core-Regel Q1 (`deployment_policy`:
verwaltetes Core-Deployment blockierend, manuelle Deployments nur Warnung,
dazu parallele Versionen einer Phase, Wartungsfenster und Maximum Runtime).
Jede Prüfung liefert Zeilen mit `pass`, `fail`, `warn` oder `unknown` und Grund;
`CanApply` bleibt bis zum Cutover (MC03) `false`. Dasselbe Modul hält die
Lesehelfer, die Erhebung und Altanwendungs-Rückbau mitbenutzen (WQL-Quoting,
UNC-Zuordnung, eigene SIDs, Application Groups). Details in
`docs/operations/mecm-integration.md`, Abschnitt „Client-Preflight“.

JSON wird explizit als UTF-8-`byte[]` gesendet. Die beiden ausgelieferten
Server-/Client-Helper geben das Array als ein einziges Funktionsobjekt zurück,
damit PowerShell es nicht zu `object[]` entpackt und die HTTP-Bindung den
Binärpfad verwendet. Bei HTTPS bedeutet ein leerer Fingerabdruck normale
PKI-Prüfung; ein gesetzter Abdruck ist
nur die enge Vertrauensausnahme für genau dieses selbstsignierte Zertifikat.
Ein allgemeiner Accept-all-Pfad existiert nicht. Die Paketpfadprüfung arbeitet
mit SIDs und erkennt deshalb dieselben breiten Schreibrechte auf deutschem und
englischem Windows.

Alle umgebungsspezifischen Werte der **Server-Skripte** (Adresse der WebApp,
Pfade, Site-Code) kommen aus der Registry
`HKLM:\SOFTWARE\VirtuSphere\MECM` und stehen **nicht** im Server-Code. Diese
Registry schreibt der Server-Installer. Die separat verteilten Client-Skripte
verwenden nur den vollständigen Bootstrap beziehungsweise den veröffentlichten,
hashgebundenen nativen Registry-/Snapshot-Satz.

## Erstinstallation auf dem MECM-Server (3 Schritte)

Derzeit gesperrt (MC01): Der Aufruf in Schritt 2 bricht bis zum
Core-/Reporter-Cutover mit der MC01-Meldung ab; die Schritte gelten erst danach.
Lauffähig ist bis dahin nur das reine Serverupdate (siehe unten).

Die vollständig chronologische Anleitung für wechselndes Adminpersonal steht im
Abschnitt **„Admin-Runbook: MECM erstmals anbinden“** in
[`docs/operations/mecm-integration.md`](../docs/operations/mecm-integration.md).
Sie enthält die Variante ohne DNS, die Ermittlung von DP-Gruppe und Freigaben,
beide Installer und die Abnahmecheckliste.

1. Dieses Verzeichnis auf den MECM-Server kopieren, PowerShell **als
   Administrator** öffnen.
2. Installer ausführen (Adresse und UNC-Freigabe anpassen):

   ```powershell
   .\install-VirtuSphere-MECM.ps1 -WebApi virtusphere.lan:8021 `
       -PackagesShare \\MECM-01\VirtuSphere\Packages\files
   ```

   Optionaler Report-Token (vorher im Portal unter *Einstellungen →
   Machine-API → Report-Token (optional)* generieren): den Installer **ohne** `-ReportToken` starten,
   dann fragt er den Token verdeckt ab (`Read-Host -AsSecureString`) und schreibt
   ihn in die nur für Administratoren lesbare Registry. Den Token nicht als
   Klartext-Argument übergeben, da er sonst in der PowerShell-History und
   Prozessliste sichtbar bleibt. Ein Re-Run **ohne** `-ReportToken` behält den
   eingestellten Token; **entfernt** wird er durch `-ReportToken ''`, also den
   ausdrücklich leer übergebenen Parameter. Alle drei Ausgänge (behalten,
   ersetzt, gelöscht) stehen im Tageslog, die Löschung als WARN-Zeile, nie der
   Wert selbst.
3. Im Portal unter *Einstellungen → Machine-API → IP-Freigaben* die IP des
   MECM-Servers mit der Rolle *MECM-Server* freigeben, dann den *Systemstatus* beobachten – die
   Quellen Devices Sync, Packages Sync, Package Import und Site Health sollten
   auf „OK“ springen.

Ist noch kein DNS-Eintrag verfügbar, darf der Server-Installer vorläufig eine
feste IP als `-WebApi '<WEBAPP-IP>:8021'` erhalten. Vor dem Client-Installer muss
diese Adresse künftig über die geschützte Standortkonfiguration in das
`bootstrap.json` gelangen. Der aktuelle Clientinstaller ist für Apply gesperrt;
ein erneuter Aufruf mit `-WebApi` ist kein Migrationspfad. Die spätere
Umstellung gehört in den gesonderten Cutover des Admin-Runbooks.

Der Installer ist idempotent: erneutes Ausführen aktualisiert Konfiguration und
Skripte. Die vier Intervalle und `MECM_ProviderMachine` behalten dabei ihren
eingestellten Wert, wenn der jeweilige Parameter nicht angegeben wird; ein
Skript-Update setzt einen getunten Takt also nicht auf den Standard zurück.

## Update einer vorhandenen MECM-Installation

Einen neuen, zusammengehörigen `Powershell-MECM`-Quellstand in ein frisches
Stagingverzeichnis entpacken und in dessen Wurzel als Administrator ausführen.
Bis zum Core-/Reporter-Cutover (MC01) ist `-Upgrade` ohne `-ServerOnly`
gesperrt; bis dahin gilt der Aufruf aus „Reines Serverupdate“:

```powershell
.\install-VirtuSphere-MECM.ps1 -Upgrade -ServerOnly
```

Der Upgrade-Modus übernimmt WebAPI, Schema, Zertifikatfingerabdruck,
Paketwurzel/-freigabe, DP-Gruppe, Provider, Report-Token und alle vier
Intervalle aus `HKLM:\SOFTWARE\VirtuSphere\MECM`. Er fragt keinen Token ab und
akzeptiert aufgrund seines eigenen Parametersatzes keine
Konfigurationsänderungen. Fehlt die vorhandene Registry-Konfiguration oder einer
der beiden Pflichtwerte `VirtuSphere_WebAPI`/`PackagesShare`, bricht er vor der
Transaktion ab. Eine beabsichtigte Konfigurationsänderung verwendet nach dem
Cutover den normalen Erstinstallations-/Re-Run-Aufruf mit `-WebApi` und
`-PackagesShare`; derzeit ist er gesperrt (MC01), auch die vier Intervalle
lassen sich bis dahin nicht mit dem Installer ändern.

Der gleiche Mutex-, Staging-, Hash-, Aufgabenstopp-, Verifikations- und
Rollbackpfad bleibt aktiv. Ein erfolgreiches Update endet mit Exit-Code 0; die
Tageslogs liegen unter `%ProgramFiles%\VirtuSphere\Logs`.

### Reines Serverupdate

Bis zum Core-/Reporter-Cutover ist nur dieser Aufruf freigegeben:

```powershell
.\install-VirtuSphere-MECM.ps1 -Upgrade -ServerOnly
```

Er tauscht die Dateien aus `mecm/` und registriert die vier Aufgaben neu,
lässt `<PackagesRoot>\Package_Vorlage` aber unverändert. Vor jedem Write prüft
er die vorhandene Vorlage wie der Autoimporter. Zulässig sind ein vollständiger
`reporting\current.json`-Satz oder eine Altvorlage ganz ohne `reporting`; für
die Altvorlage gleicht der Autoimporter bis zum Cutover nur `install.ps1` ab.
Ein unvollständiger Satz bricht ab. Ablauf und Rückweg:
`docs/operations/mecm-integration.md`, Abschnitt 4b.

Jedes Paket aus `git archive` trägt Commit und Datum in `BUILD.json`. Der
Installer schreibt daraus `manifest.json` (SHA-256 jeder Serverdatei) ins
Installationsverzeichnis, den Build in die Registry und in die
Aufgabenbeschreibung. Die Aufgaben melden ihn mit ihrer Kennung, etwa
`device-sync/2.2+53ba24a`; `-abw` heißt, eine Datei weicht vom Manifest ab
(Abschnitt 4c).

`Common`, Autoimporter und Installer tragen zusätzlich denselben
MECM-Serververtrag. Das Upgrade vergleicht ihn im Staging und nochmals im
aktivierten Livebestand. Meldet ein bereits laufender Autoimporter eine
unbekannte Common-Funktion wie `Get-VsPackageRetainedNames`, wurde zuvor nur ein
Teil des Pakets ersetzt. Nicht die einzelne Datei nachkopieren: immer den
vollständigen neuen `Powershell-MECM`-Baum mit `-Upgrade -ServerOnly` installieren. Ein
unpassender Stand endet danach sofort mit einer eindeutigen Vertragsmeldung,
statt erst nach einem langen Paketscan an der ersten neuen Funktion zu scheitern.

**Ergebnis beider Installer.** Sie unterscheiden zwei Klassen von Meldung. Ein
**Blocker** (`!!`) heißt, dass die Gesamtabnahme des Laufs fehlgeschlagen ist. Er
besagt nicht pauschal, dass vorher keinerlei lokale oder MECM-seitige Änderung
erfolgte; Tageslog und vorherige Meldungen zeigen den erreichten Stand. Eine
Aufgabe läuft nicht, das Portal antwortet nicht oder mit 403, die Freigabe zeigt
nicht auf den Paketpfad, oder eine Application, ihr
Content oder die Vorlage fehlt. Die Schlusszeile nennt dann die Zahl der offenen
Punkte, und der Prozess endet mit Exit-Code 1. Beim Client-Installer werden immer
alle veröffentlichten Client-Contentmanifeste geprüft, im Preflight nach der
Site-Initialisierung und nur lesend. Fehlt eines, ist es nicht vollständig lesbar
oder weicht es ab, meldet der Preflight es als Befund; Apply bleibt blockiert, und
der Lauf ändert nichts. Erst
nach Korrektur von Freigabepfad, Leserechten oder Inhalt darf der Installer erneut
gestartet werden. Ein **Hinweis** (`~~`) berührt das Ergebnis nicht: die
DP-Gruppe darf legitim erst nach der Installation entstehen,
DNS löst auf dem MECM-Server anders auf als im Deploy-VLAN, der Paketordner ist
für Benutzer beschreibbar (eine ACL-Entscheidung), der Site-Health-Provider
ist nicht abfragbar (das heißt „nicht abfragbar“, nicht „Site krank“), oder ein
Tageslog ist im 40-Sekunden-Fenster des Installers noch nicht aktualisiert (bei
langem Takt normal; später Tageslog und Systemstatus prüfen). Die
Abhängigkeitskette der Client-Apps wird bei jedem Re-Run geprüft; ein
fehlender verwalteter Deployment Type oder eine nicht eindeutig nachweisbare
notwendige Abhängigkeit ist ein Blocker. Ohne
offene Punkte endet der Installer mit 0. Beide Klassen stehen zusätzlich im
Tageslog unter `Logs`, weil das Konsolenfenster den Feierabend nicht überlebt.

## Die vier geplanten Aufgaben (MECM-Server)

| Aufgabe | Skript | Zweck | Intervall |
|---|---|---|---|
| VirtuSphere MECM Devices Sync | `mecm_new-device-sync.ps1` | VMs aus VirtuSphere nach MECM importieren, Collections zuweisen, ResourceID zurückmelden | 10 s |
| VirtuSphere MECM Packages Sync | `mecm_Packages-TaskSeq-sync.ps1` | Paket-/Task-Sequence-Katalog an die WebApp melden | 60 s |
| VirtuSphere MECM Package Import | `mecm_autoimporter.ps1` | aus `config.json`-Ordnern MECM-Applications erzeugen | 60 s |
| VirtuSphere MECM Site Health | `mecm_site-health.ps1` | offiziellen MECM-Site-Zustand aus `SMS_SummarizerSiteStatus` melden | 300 s |

Alle vier laufen als `NT AUTHORITY\SYSTEM`, höchste Rechte, ohne Profil
(`-NoProfile`), Doppelstart-Schutz `MultipleInstances IgnoreNew`, **ohne
Laufzeitlimit** (`PT0S`, Endlosschleifen) und mit Auto-Neustart bei Absturz.

Den Ablauf jeder Aufgabe als Diagramm zeigt
[MECM-Serveraufgaben: Abläufe](../docs/operations/mecm-scheduled-tasks.md);
die Abschnitte unten erklären die Gründe hinter den einzelnen Schritten.

Jede Aufgabe hat **zwei** Trigger: `AtStartup` und eine stündliche
Wiederholung. Mit dem Systemstart allein war eine Aufgabe nach ihren drei
Neustartversuchen bis zum nächsten Reboot tot, und ein MECM-Server bootet
selten: der Ausfall sah aus wie eine stille Integration. `IgnoreNew` sorgt
dafür, dass der stündliche Trigger nichts tut, solange die Aufgabe läuft. Der
Installer deaktiviert ihre Trigger, beendet laufende Aufgaben, bevor er die
Skripte ersetzt, und registriert und startet sie danach neu. Ein Fehler beim
Deaktivieren oder Stoppen bricht den Austausch sichtbar und fail-closed ab.

Upgrade und Re-Run halten dafür einen gemeinsamen Rollbackkontext. Ein globaler
Mutex verhindert konkurrierende Installer; der Installationspfad muss exakt das
lokale, reparse-freie `%ProgramFiles%\VirtuSphere\mecm` sein. Vor dem ersten
Write sichert der Installer alle Registrywerte samt Typ und ACL sowie XML und
Laufzustand der vier eigenen Aufgaben. Der alte vollständige Dateisatz bleibt
bis nach Registrierung, Start, Verifikation und Abschlussmarker erhalten. Bei
einem Fehler werden zunächst alle eventuell neuen Aufgabenprozesse beendet,
dann Dateien und Registry und zuletzt die vorherigen Taskdefinitionen
wiederhergestellt. Zuvor laufende alte Aufgaben werden nur neu gestartet, wenn
Prozessende, Datei- und Registry-Rollback vollständig belegt sind; andernfalls
bleiben schon stillgelegte Aufgaben deaktiviert. Ein Fehler vor dem Stilllegen
lässt die Aufgaben unberührt. Ursache und unvollständiger Teil stehen in der
Fehlermeldung und im Setup-Tageslog.

Die Intervalle sind Registry-owned (Installerparameter, nach dem Cutover
einstellbar, derzeit gesperrt (MC01); Spalte oben = Standard)
und je Aufgabe auf 5/10/30/60 s bis 3600 s begrenzt; die Spanne steht in
`$script:VsIntervalBounds` (`mecm\VirtuSphere-Common.ps1`), der Installer
spiegelt sie in `ValidateRange`. Ein Wert außerhalb wird beim Start geklemmt
**und protokolliert**: die Aufgabe darf nie in einem anderen Takt laufen als in
dem, den sie meldet und den der Systemstatus als geltend anzeigt. Ein Re-Run des
Installers ohne den jeweiligen Parameter behält den eingestellten Wert.

Die Aufgaben Devices Sync, Packages Sync und Package Import melden je Lauf einen **Ergebnisbericht** an
`mecm_report.php?action=reportRun`: `started` vor der Arbeit, `completed` im
`finally` mit Ergebnis (`ok`/`warning`/`fail`/`unknown`) und quellenspezifischen
Zählern. Die Site-Health-Aufgabe sendet nur `completed`. Der Systemstatus kann
aus diesen Meldungen keinen laufenden oder gestoppten Prozess direkt beweisen.
Die Autoimporter-Karte trennt den neutralen Laufzustand vom letzten Scanergebnis
und den Verteilhinweisen dieses Abschlusses. Dauer und Zähler bleiben dem
abgeschlossenen Scan zugeordnet. Ohne vollständige DP-Zahlen pro Paket zeigt
das Portal keine DP-Quote; fehlende oder gekürzte Hinweise bestätigen keinen
Verteilerfolg. Details erklärt die Hilfe auf der Systemstatus-Seite.
Ein Alt-Skript, das nur Heartbeats sendet, liefert keinen belegten Laufzustand
oder Abschluss. Die Funktion `Send-VsHeartbeat` ist aus `VirtuSphere-Common.ps1`
entfernt; die aktuellen Skripte senden ausschließlich `reportRun`.
Ein späterer Legacy-Heartbeat verwirft die Zuordnung eines früheren Abschlusses:
sein Empfang setzt weder Ergebnis, Zeitpunkt, Zähler noch Detail dieses
Abschlusses fort.

**Logs:** `%ProgramFiles%\VirtuSphere\Logs\yyyy-MM-dd_<komponente>.log`.
Server und Clients verwenden denselben versionierten Sechs-Feld-Vertrag:
`ISO-8601 | LEVEL | Komponente | Kontext | Nachricht | Korrelations-ID`, die
Level `DEBUG`/`INFO`/`WARN`/`ERROR`, UTF-8-sichere Grenzen, Redigierung benannter
Secrets und 30 Tage Aufbewahrung. Eine Korrelations-ID gilt für genau einen
PowerShell-Prozess und wird als reiner Diagnoseheader an die WebApp gegeben. Ein
nicht vertrauenswuerdiger Logtext wird zuerst von ANSI-/OSC-Terminalsequenzen
bereinigt und erst danach redigiert; dadurch kann eine Escape-Sequenz einen
bekannten Secret-Schluessel nicht in zwei scheinbar harmlose Teile zerlegen.
Die Zusage gilt fuer die dokumentierten benannten Header-, Parameter- und
Schluesselformen, nicht fuer unbeschriftete Geheimnisse in beliebigem Freitext.
Logger schreiben Diagnosen nicht auf den Success-Stream; datengebende Helfer
liefern dort deshalb nur ihren Fachwert. Ein
nicht schreibbarer Log-Sink stoppt die Aufgabe nicht: lokal erscheint höchstens
eine Warnung pro Störung und eine Meldung bei Erholung. Das erzeugt weder einen
zusätzlichen Heartbeat noch einen Auditeintrag. Site Health schreibt
`yyyy-MM-dd_site-health.log`.

## Architektur und Funktionsweise

### Common-Fassade und versioniertes Loggingmodul

`VirtuSphere-Common.ps1` läuft **nie selbst** und hat keine eigene geplante
Aufgabe. Es ist eine reine Funktionsbibliothek, die jedes Sync-Skript in der
ersten Zeile per Dot-Sourcing in den eigenen Scope lädt:

```powershell
. "$PSScriptRoot\VirtuSphere-Common.ps1"
```

Das wirkt, als stünde der Inhalt von Common direkt im aufrufenden Skript.
Danach sind dort alle Hilfsfunktionen verfügbar. Wichtig für das mentale
Modell: Jede der vier Aufgaben ist ein **eigener PowerShell-Prozess** mit
einer **eigenen Kopie** von Common; die Prozesse teilen zur Laufzeit keinen
Zustand (jeder hat z. B. seine eigene Log-Komponente und Korrelations-ID).

Die Loggingdomäne liegt getrennt in `mecm\VirtuSphere-Logging.ps1`; Common lädt
dieses lokale Modul und verlangt exakt dessen Vertragsversion. Fehlt die Datei
oder passt ihre Version nicht, bricht das Serverpaket vor dem ersten Sync hart
und verständlich ab. Der Installer staged und prüft alle Serverdateien per
SHA-256 und liest die deklarierten Vertragsversionen per AST, ohne die
zustandsbehafteten Stagingdateien auszuführen. Erst danach deaktiviert und
beendet er die laufenden Aufgaben und tauscht Loggingmodul, Laufzeitskripte und
Common-Fassade als einen Paketsatz aus.

Dieser Satz bildet zusammen mit dem Registry- und Taskzustand eine
Installertransaktion: Bis zum Abschlussmarker bleibt der vollständige Altstand
verfügbar. Ein Rollback startet alte Aufgaben erst wieder, nachdem neue Prozesse
beendet und Dateien sowie Registry vollständig wiederhergestellt wurden.

Common stellt bereit:

| Funktion | Zweck |
|---|---|
| `Get-VsConfig` | liest die komplette Konfiguration aus `HKLM:\SOFTWARE\VirtuSphere\MECM`; liefert `$null`, wenn sie fehlt |
| `Initialize-VsLog` / `Write-VsLog` | von `VirtuSphere-Logging.ps1` bereitgestellter Tageslogvertrag; tägliche, pro gemeinsamem Marker gesperrte Aufräumprüfung nach 30 Tagen; Log-Fehler stoppen nie den Hauptprozess |
| `Invoke-VsApi` / `Get-VsApiBaseUrl` | HTTP-Aufrufe an die WebApp; `Get-VsApiBaseUrl` ist die **einzige** Schema-Stelle der Server-Skripte und liest `Scheme` aus der Registry (Default `http`, LAN-Projektziel). Der Body geht über `ConvertTo-Json -InputObject`, damit eine Liste **immer** ein JSON-Array bleibt: über die Pipeline packt PS 5.1 eine einelementige Liste aus, und `mecm_packages.php` beantwortet das dauerhaft mit 400. `ConvertTo-VsUtf8JsonBytes` emittiert sein `byte[]` als ein Objekt, damit die Funktionsausgabe nicht zu `object[]` wird und `Invoke-RestMethod` wirklich den Binärbody bindet. |
| `Get-VsErrorDetail` / `Get-VsErrorStatusCode` | lesen den **Antwort-Body** einer fehlgeschlagenen Anfrage. `Invoke-RestMethod` wirft in PS 5.1 bei 4xx/5xx und verwirft den Body dabei — genau dort steht aber die JSON-Envelope der WebApp (`{"error":"..."}`). Ohne diese Helfer sagt das Log nur `(400) Bad Request`, nie den Grund |
| `Resolve-VsInterval` | löst das konfigurierte Intervall **einmal** auf, für den Sleep und den Report: Untergrenze je Aufgabe aus `$script:VsIntervalBounds`, Obergrenze aus dem Wire-Contract, und eine WARN-Zeile, wenn geklemmt wurde. Die Statusseite färbt die Zeile nach dem *gemeldeten* Takt, also darf keine Aufgabe in einem anderen laufen |
| `New-VsRunId` / `Send-VsRunReport` | Ergebnisbericht an `mecm_report.php?action=reportRun`: eigene `run_id` je Lauf, `started`/`completed`, Ergebnis, Fehlerkategorie, quellenspezifisches Summary; zentrale Detail-Redaction und Byte-Kürzung vor dem Versand. Ein fehlgeschlagener Bericht bricht den eigentlichen Lauf nie ab; Zustellfehler werden lokal gedrosselt protokolliert |
| `Get-VsProviderMachine` / `Get-VsMecmSiteHealth` | SMS-Provider ermitteln (Installerparameter → Registry `MECM_ProviderMachine` → lokale WMI-Erkennung → CMSite-PSDrive → Computername) und `SMS_SummarizerSiteStatus` per CIM für exakt den konfigurierten Site-Code abfragen; fehlende, mehrdeutige oder unlesbare Zeilen sind `unknown`, die reine Statusabbildung bleibt `0→ok`, `1→warning`, `2→fail`, sonst `unknown` (ohne MECM per Pester testbar) |
| `ConvertTo-VsNormalizedMac` | MAC kanonisch: Großbuchstaben, Doppelpunkte; verhindert falsche Konfliktmeldungen zwischen ESXi- und MECM-Schreibweisen. **Existiert dreimal** (hier, im Client-Common, als `virtusphere_normalize_mac()` in PHP) — die drei laufen auf drei Maschinen und teilen sich keine Datei, aber `Docker/WebAPI/tests/fixtures/mac-vectors.json` als gemeinsame Wahrheit: wer eine ändert, ohne die anderen nachzuziehen, bricht den Build (ADR-0029) |
| `Read-VsPackageConfig` / `Get-VsSupersededNamePattern` | `config.json` eines Paketordners lesen und validieren; `Get-VsSupersededNamePattern` (Muster `^Name-<version>$`) ist ungenutzt, die Bereinigung entscheidet über `Get-VsPackageRetainedNames` und `Get-VsPackageRetirementPlan`. Liegen hier und nicht im Autoimporter, weil der eine Endlosschleife ist und dort kein Test hinkommt |
| `Get-VsSiteCode` / `Initialize-VsCmSite` | Site-Code dreistufig ermitteln (WMI-Namespace → CMSite-PSDrive → Registry-Fallback), ConfigurationManager-Modul laden, ins Site-Drive wechseln |

Außerdem ist Common die SSoT für den MECM-Ordnernamen
`VirtuSphere_Applications` (`$script:VsApplicationsFolderName`): der
Packages-Sync **liest** diesen Ordner, der Autoimporter **befüllt** ihn.
Weil beide dieselbe Variable nutzen, können die Namen nicht auseinanderlaufen.

### Struktur in der MECM-Konsole

Die Skripte legen ihre Objekte in festen Ordnern ab, damit VirtuSphere-Objekte
von manuell gepflegten MECM-Objekten getrennt bleiben:

```
Assets and Compliance
└── Device Collections
    ├── VirtuSphere_OS            <- Devices Sync: je Task Sequence eine
    │                                 gleichnamige Collection (Betriebssysteme)
    ├── VirtuSphere_Missions      <- Devices Sync: je Mission eine Collection
    └── VirtuSphere_Applications  <- Autoimporter: je Paket eine Collection
                                      "Name-Version"; der Packages Sync liest
                                      GENAU diesen Ordner als Katalogquelle

Software Library
└── Application Management
    └── Applications
        └── VirtuSphere_Applications  <- Autoimporter: die Applications
                                          "Name-Version" selbst
```

Voraussetzung für die Ordner-Automatik: Die Cmdlets `Get-CMFolder` und
`New-CMFolder` gibt es erst ab der MECM-Konsole **Version 2111**. Auf
älteren Konsolen müssen die Ordner manuell angelegt werden.

Wer legt was an:

- Die Ordner `VirtuSphere_OS` und `VirtuSphere_Missions` erstellt der
  **Devices Sync** bei Bedarf selbst.
- Die beiden `VirtuSphere_Applications`-Ordner (Collections und Applications)
  legt der **Autoimporter** bei Bedarf selbst an (Self-Healing, nach jeder
  Site-Initialisierung geprüft). Warnt der Packages Sync trotzdem dauerhaft
  mit dem Sende-Guard, läuft der Autoimporter-Task nicht oder die
  Ordner-Anlage schlägt fehl (siehe Autoimporter-Log).
- Die Devices selbst importiert der Devices Sync in **"All Systems"** und
  weist sie den Collections per Direct-Membership-Regel zu; einen eigenen
  Geräte-Ordner gibt es nicht.
- Deployments (Required auf die eigene Paket-Collection, optional Available
  auf `DeployTo`) erzeugt der Autoimporter; sie erscheinen wie üblich an der
  Application bzw. Collection, nicht in einem eigenen Ordner.

Wichtig: Paket-Collections, die **außerhalb** von `VirtuSphere_Applications`
liegen, tauchen nicht im Portal-Katalog auf; manuell in den Ordner verschobene
Collections dagegen schon.

### Devices Sync (`mecm_new-device-sync.ps1`, alle 10 s)

Synchronisiert VMs aus der VirtuSphere-Datenbank nach MECM. Ablauf je Scan:

1. Geräteliste per `GET /mecm-api.php?action=getDeviceList` laden. Bei
   0 Devices sofort schlafen; die teuren MECM-Vollabfragen entfallen, der
   10-Sekunden-Normalfall ist damit fast kostenlos.
2. MECM-Daten **einmal pro Scan** cachen: `New-VsMecmDeviceIndex` baut drei
   Multimaps nach ResourceID, normalisiertem Namen und **jeder** normalisierten
   MAC. Eine Hashtabelle mit dem Anzeigenamen als Einzelschlüssel ist verboten
   (Etappe 14D): sie löste Duplikate still nach „last wins" auf, und welcher von
   zwei gleichnamigen Datensätzen gewann, entschied die Reihenfolge der
   Providerantwort. Eine Mehrdeutigkeit muss ein Fehler bleiben und darf keine
   Auswahlheuristik werden. Die MACs eines Geräts zerlegt
   `ConvertTo-VsNormalizedMacList`: `Get-CMDevice -Fast` liefert sie als einen
   Text mit Komma, `SMS_R_System.MACAddresses` als Liste.
3. Ordner `VirtuSphere_OS` und `VirtuSphere_Missions` sicherstellen; für jede
   Task Sequence eine gleichnamige Collection im OS-Ordner anlegen.
4. Je Device:
   - PXE-MAC aus der einen Netzwerkkarte auf der WDS-Portgruppe der Mission
     ermitteln (exakter Vergleich, dieselbe Regel wie im Portal). Keine oder
     mehrere Karten sind eine Sperre (`mac_missing`, `pxe_nic_ambiguous`): die VM
     bleibt in der Warteschlange. Gesperrte VMs werden nur bei geänderter
     Portalzeile oder alle 5 Minuten erneut geprüft; die ERROR-Zeile steht nur
     beim Wechsel des Sperrgrunds, unverändert gibt es alle 5 Minuten eine
     INFO-Zeile.
   - Mission-Collection bei Bedarf anlegen.
   - **Identität auflösen** (`Resolve-VsDeviceIdentity`, rein und ohne
     Providerzugriff, damit Pester jeden Zweig fahren kann). Die Reihenfolge ist
     die Aussage: Eine gebundene ResourceID gilt allein, und ein davon
     abweichender **Anzeigename ist ausdrücklich kein Fehler** (Windows und
     Discovery dürfen umbenennen; kein Reimport, kein Rename, keine Warnung alle
     zehn Sekunden). Ohne Bindung blockiert ein noch vorhandenes
     Vorgängergerät; danach wird genau ein Objekt übernommen, wenn Name **und**
     MAC gemeinsam eindeutig darauf zeigen. Jeder andere Ausgang ist ein
     geschlossener Fehlercode, zählt einen Fehlschlag und lässt die VM in der
     Warteschlange. Das passiert **vor** jeder Mitgliedschaftsmutation.
   - Neues Device per `Import-CMComputerInformation -ComputerName <Rolloutname>`
     in "All Systems" importieren; importiert wird der Windows-Hostname aus dem
     Wire-Feld `vm_hostname`, nicht der ESXi-Name. Danach wird **nicht** nach
     Fehlertext geraten, sondern Name und MAC werden erneut eindeutig gelesen
     (kein `-MergeIfExist`, kein Name-only-Fallback).
   - ResourceID beschaffen: Nach dem Import werden Name und MAC erneut
     eindeutig gelesen (Lesefehler des Providers sind ein MECM-Ausfall, kein
     „noch nicht sichtbar"). Fehlt die ResourceID danach, bleibt die VM bis zum
     nächsten Scan in der Warteschlange; eine Freigabe per `Approve-CMDevice`
     gibt es nicht.
   - Direct-Membership-Regeln für OS-, Paket- und Mission-Collections setzen.
     Vor jedem Remote-Write wird ein lokaler Journal-Intent dauerhaft
     gespeichert. Nur ein bestätigtes Remote-Ergebnis des aktuellen Rollouts
     wird idempotent ans Portal nachgemeldet. Ein beim Absturz offener Intent,
     ein Eintrag nach fehlgeschlagenem Aufruf und ein Eintrag einer anderen
     Revision oder ResourceID werden im nächsten Lauf aus der gelesenen
     Mitgliedschaft geklärt und aus dem Journal genommen, ohne eine
     vorhandene Regel zu adoptieren und ohne etwas zu melden; danach plant der
     Lauf neu (ADR-0034 Amendment 9). Gesperrt bleibt die VM nur, solange die
     Mitgliedschaft nicht lesbar ist oder das alte MECM-Gerät die Regel noch
     trägt.
     Einträge einer im Portal gelöschten VM (ADR-0034 Amendment 10): Lehnt das
     Portal einen Replay mit 404 und genau `{"error":"Unknown VM id"}` ab,
     verlassen alle Einträge dieser VM das Journal, je Eintrag eine Logzeile
     „Journaleintrag entfernt, VM im Portal geloescht“. Für VMs, die
     `getDeviceList` nicht mehr liefert, liest der Sync höchstens einmal je
     Stunde und für höchstens fünf VMs die Mitgliedschaft in MECM (Amendment
     11): Ohne Regel verlässt der Eintrag das Journal. Ein bestätigtes Add
     meldet er nur nach, solange die Regel am Gerät des Eintrags besteht; auf
     409 klärt er die Einträge ebenfalls aus MECM. Besteht eine Regel ohne
     bestätigtes Add, bleibt der Eintrag mit WARN-Zeile; die Regel entfernt
     VirtuSphere nie. Ein anderes 404, 5xx, ein Transportfehler und eine nicht
     lesbare Mitgliedschaft entfernen nichts.
     Beschädigte Journale werden unverändert quarantiniert; vorhandene
     `membership-journal.json.quarantine.*.json` sperren auch spätere Starts.
     Ein neues Hauptjournal hebt diese Grenze nicht auf. Vor dem Entfernen
     der Quarantäne sind Evidenz und Logs zu sichern und die Operationen mit
     aktueller Rolloutrevision, ResourceID und exakter CollectionID in MECM
     und Portal abzugleichen; die Ownership-Entscheidung ist festzuhalten.
   - Provenienz und ResourceID per `POST /mecm_updateid.php` zurückmelden,
     beides mit `rollout_revision`. Antwortet das Portal mit 409, arbeitet
     dieser Scan mit einem veralteten Rollout: eigener Code
     `stale_rollout_revision`, kein Transportfehler, kein Handgriff nötig.
     Bestätigte Journaleinträge tragen dann die alte Revision; der nächste
     Scan klärt sie aus der gelesenen Mitgliedschaft (ohne Nachmeldung der
     Provenienz) und läuft mit der aktuellen Revision durch.
5. Collection-Updates gesammelt anstoßen (einmal je geänderter Collection).
6. Nach dem Laufbericht zwei reine Anzeigemeldungen an `mecm_report.php`, mit
   Token und IP-Freigabe wie `reportRun`: die Ursache je VM
   (`reportDeviceCauses`) und die Regeln ohne Provenienz
   (`reportUnownedMemberships`). Scheitern sie, bleibt das Laufergebnis gleich.
7. Ab `device-sync/2.3` die Namensprüfung vor der Bereitstellung, alle 15
   Minuten oder bei geänderter Liste: `getNameCheckList` lesen, die
   Windows-Hostnamen der noch nicht gebundenen VMs gegen die MECM-Geräte
   prüfen (`Get-VsNameCheckHit`) und die Treffer über `reportNameCheck`
   melden. Sie schreibt nichts in MECM; lehnt das Portal ab, ruht nur sie 15
   Minuten. Details: `docs/operations/mecm-integration.md`, Abschnitt
   „Namensprüfung vor der Bereitstellung“.

### Packages Sync (`mecm_Packages-TaskSeq-sync.ps1`, alle 60 s)

Meldet den verfügbaren Software-Katalog an die WebApp:

- Quelle: Device Collections im Ordner `VirtuSphere_Applications` (= Pakete,
  per WMI-Query) plus alle Task Sequences (= Betriebssysteme).
- **Sende-Guard:** Liefert WMI den Ordner nicht oder ist der Payload leer,
  wird **nicht** gesendet. Ein leerer Payload würde den Katalog serverseitig
  zurückziehen.
- **Change-Detection:** SHA256-Hash über den sortierten JSON-Payload;
  gesendet wird nur bei Änderung, zusätzlich ein erzwungener Voll-Sync pro
  Stunde.
- Versand per `POST /mecm_packages.php`. Antwortet die WebApp mit **409**
  (Schutzschwelle: zu viele Einträge würden retired), wird laut gewarnt und
  der Hash nicht aktualisiert, damit der nächste Durchlauf erneut sendet.

### Autoimporter (`mecm_autoimporter.ps1`, alle 60 s)

Erzeugt aus Paketordnern automatisch MECM-Applications, mit
`generateOwnDeviceColletion: "true"` auch -Collections und -Deployments (siehe
unten). Quelle: `<PackagesRoot>\files\<Paket>\config.json`,
ContentLocation: `<PackagesShare>\<Paket>` (UNC aus der Registry).

- **Ordner-Self-Healing:** Nach jeder Site-Initialisierung stellt der
  Autoimporter sicher, dass die beiden `VirtuSphere_Applications`-Ordner
  (Applications und Device Collections) existieren, und legt sie sonst an.
- **Change-Detection:** SHA-256-Manifest des Paketdateibaums einschließlich
  der Vorlage. Ausgenommen sind die im Manifesthelper ausdrücklich
  ausgefilterten temporären Dateien. Geänderte Nutzlast unter derselben
  Version ändert in MECM nichts (AV-R01): Warnung `package_version_not_raised`,
  wirksam erst mit einer höheren `version`. Seit AL1 (09.11.2026) merkt sich
  der Autoimporter die Hashes im laufenden Prozess je Datei (voller Pfad,
  Größe, Änderungszeit und NTFS-ChangeTime) und liest nur neue oder geänderte
  Dateien. Die ChangeTime verrät auch eine Datei, deren Änderungszeit ein
  Kopierwerkzeug zurückgesetzt hat. Nach einem Neustart der Aufgabe hasht der
  erste Lauf einmal alles; jeder Eintrag verfällt nach 12 bis 24 Stunden.
- **DP-Verteilung ist Sache von MECM (AV2, ADR-0034 Amendment 7 und 12):** Je
  neuer Version fordert der Autoimporter höchstens eine Erstverteilung an. Gleiche Manifeste lösen keinen
  weiteren Auftrag aus, auch nicht bei Verteilfehlern. Der Auftrag ist nur an
  Manifest und Application-Identität gebunden (`ContentRequests`); vor dem
  Aufruf steht ein Intent, nach dem Aufruf `requested`. Ein stehender Intent
  wird nur wiederholt, wenn MECM ihn nachweislich nicht angenommen hat.
- **Deployment unabhängig vom DP-Stand:** Die eigene Collection mit dem
  Required-Deployment (nur bei `generateOwnDeviceColletion: "true"`) und das
  Available-Deployment an die Collection aus `DeployTo` (nur wenn gesetzt und
  vorhanden, siehe unten) werden unabhängig vom DP-Stand idempotent
  nachgezogen. Offline, ersetzte
  oder entfernte DPs, laufende Kopien und Verteilfehler sind Hinweise
  (`package_content_failed`, `package_content_in_progress`), kein offener
  Punkt: Der Lauf bleibt `ok` und merkt den Manifest-Stamp. Geräte können das
  Paket verwenden, sobald der ihnen zugeordnete DP den Inhalt anbietet. Eine
  fehlende DP-Gruppe oder ein von MECM nicht angenommener Aufruf meldet
  `package_content_request_failed`. Hat die DP-Gruppe keine Verteilungspunkte,
  meldet der Autoimporter `package_content_group_empty`.
- **Neu angelegte Application gleichen Namens** (der gespeicherte Auftrag nennt
  eine andere Identität): Mit VirtuSphere-Marker oder im Ordner
  `VirtuSphere_Applications` wird sie neu gebunden, bei gleichem Manifest ohne
  Auftrag, wenn MECM sie schon verteilt. Eine fremde Application
  erhält weder Content noch Deployment (`package_definition_drift`). Der
  frühere Trackingbestand unter `ContentTracking` wird beim ersten Lauf
  übernommen und nie verändert.
- **Validierung:** `ProjectName` und `version` sind nichtleere JSON-Zeichenketten,
  keine Zahlen, Listen oder Objekte. Wildcards und Rand-Leerraum sind ungültig;
  die Version enthält keinen Leerraum oder Bindestrich. Bindestriche im
  Projektnamen sind erlaubt. Werte werden nie still normalisiert. Ungültiges
  JSON oder `InstallationBehaviorType` wird ebenfalls protokolliert und
  übersprungen. `"0.2"` ist gültig, `0.2` und `"0.1-final"` sind ungültig.
  Eine neue Application entsteht nur für eine `version` aus Zahlen und Punkten
  ohne führende Null, die höher ist als jede vorhandene Version desselben
  Produkts (`package_version_invalid`, `package_version_not_higher`). Bestehendes
  `"0.1b"` bleibt importiert, aber nicht numerisch bereinigbar.
- Je Paket (`Name-Version`):
  - **Alt-Versionen** (bei `removeOldVersion: "true"`): Der Autoimporter liest
    alle Objekte `Name-*` und entscheidet über einen Plan
    (`Get-VsPackageRetirementPlan`), welche Versionen ersetzt sind; nach einem
    unmittelbar revalidierten Plan werden sie automatisch entfernt. Zuerst verschwinden ihre Deployments, danach
    Applications und Collections. Name und Ordner allein beweisen weder Eigentum
    noch Ersatzbereitschaft. Parallele Quellversionen und höhere Versionen sind
    keine Löschkandidaten; numerisch gleiche Quellen wie `1` und `1.0` blockieren
    eine eindeutige Zielauswahl. Fehlendes Eigentum, Referenzen, ein noch nicht
    von MECM angenommener Ersatzauftrag oder eine noch nicht sichtbare
    Verteilung melden `package_cleanup_failed` und sperren die Entfernung.
    Ein angenommener Ersatzauftrag mit geprüftem Deployment genügt
    dagegen auch bei null erfolgreichen DPs; 100 Prozent Verteilerfolg sind
    nicht erforderlich.
    Kann die optionale Collection-/Application-Inventur nicht vollständig
    gelesen werden, bleibt ihre Cleanup-Aussage unbekannt. Daraus folgt keine
    Bereinigungsentscheidung; Content und unabhängige Pakete laufen bei eigener
    tragfähiger Identitäts- und Providerevidenz weiter.
  - **Application anlegen** (falls neu) mit Script-Deployment-Type:
    Install-Kommando
    `powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File "install.ps1"`
    (Schalter aus `$script:VsPowerShellArgs`),
    Registry-Detection unter `SOFTWARE\VirtuSphere\Packages\Name-Version`
    (HKCU bei `InstallForUser`, sonst HKLM; dieselbe Richtung wie
    `Package_Vorlage\install.ps1`). **Kein `UninstallCommand`:** ein Paket ist
    definiert als „führe diese Skripte aus“, und dazu gibt es keine allgemeine
    Umkehrung; der frühere Wert `cmd.exe /s` entfernte nichts und meldete
    trotzdem Erfolg.
  - **Collection + Deployment idempotent nachziehen** (bei
    `generateOwnDeviceColletion: "true"`): läuft auch für bestehende Apps und
    heilt frühere Teilfehler (App vorhanden, Collection/Deployment fehlt).
    Lässt sich die Collection nicht anlegen, ist das ein offener Punkt
    (`collection_missing`) und der Deployment-Versuch entfällt, damit die
    Ursache nicht als `package_deploy_failed` erscheint.
  - **Content-Verteilung unabhängig von der eigenen Collection:** Der
    Distribution-Pfad läuft auch bei
    `generateOwnDeviceColletion: "false"`. Er fordert je Manifest höchstens
    einen Auftrag an und liest danach nur das Aggregat von
    `Get-CMDistributionStatus` als Hinweis. Unlesbare Identität oder
    Verteilstand meldet `package_content_unknown` und autorisiert keine blinde
    erneute Verteilung.
  - Optionales Available-Deployment an die Collection aus `DeployTo`. Vorher
    prüft der Autoimporter exakt mit `Get-CMCollection -Name` (Device- oder
    User-Collection), ob es sie gibt. Fehlt sie, ist das ein offener Punkt
    `package_deployto_missing` mit Collection-Name, ohne Deployment-Versuch;
    mehrere gleichnamige Collections sind `package_deployto_ambiguous`, die
    eigene Collection des Pakets ist `package_deployto_invalid`. Scheitert das
    Deployment an einer vorhandenen Collection, bleibt es `package_deploy_failed`.
  - Jedes Paket hat einen eigenen Fehlerrahmen: Ein unerwarteter MECM-Fehler in
    einem Paket ist dessen offener Punkt `package_scan_failed`, solange MECM
    antwortet, und die übrigen Pakete laufen weiter.
- Offene Punkte halten den Datei-Stamp nicht zurück: Sie stehen je Paket in
  einer Wiederholliste, werden in jedem Lauf gemeldet und mit Abstand allein
  wiederholt (vorübergehend ab dem Takt, verdoppelt bis eine Stunde; nur in MECM
  behebbar nach einer Stunde; nur per Dateiänderung behebbar nie, etwa ungültige
  `config.json`, doppelter Quellordner und Versionsbefunde, weil die Änderung
  ohnehin einen Vollscan auslöst).

### Site Health (`mecm_site-health.ps1`, alle 300 s)

Meldet den offiziellen, zusammengefassten MECM-Site-Zustand an die WebApp, ohne
dass das Portal MECM selbst ansprechen muss (der frühere TCP-445-Check im Portal
ist entfernt, ADR-0018 Amendment 2026-07-23):

- Fragt über den SMS Provider `SMS_SummarizerSiteStatus` für den Site-Code aus
  dem Registry-Wert `MECM_SiteCode` ab (vom Installer nur beim Erkennen der Site
  geschrieben); fehlt er, lautet das Ergebnis `unknown`.
  Die Abfrage läuft per CIM, ein ConfigurationManager-Modul wird nicht geladen.
  Die Provider-Ermittlung liest höchstens ein bereits vorhandenes
  CMSite-Laufwerk.
- Reine Statusabbildung: `0` = OK, `1` = Warnung, `2` = kritisch, jeder andere
  Rohwert = unbekannt. Sendet ausschließlich `completed`-Berichte, kein
  `started`. Die Farbe bestimmt das Portal: Status 2 ist rot, außer die
  mitgesendeten Teile zeigen vollständig, dass nur unterstützende Rollen oder
  Komponenten kritisch sind (dann gelb „Eingeschränkt“).
- Providerfehler (nicht erreichbar, Zugriff verweigert, Abfrage fehlgeschlagen)
  werden als `unknown` (grau) gemeldet; Rot setzt immer den von MECM bestätigten
  Status 2 voraus. `provider_unreachable` erst nach zwei aufeinanderfolgenden
  Fehlversuchen, damit ein MECM-Reboot nicht sofort einen Fehler ins Portal
  schreibt.
- Bei Warnung oder kritisch (ab `site-health/1.1`) zählt die Aufgabe zusätzlich,
  welche Standortsystemrollen (`SMS_SiteSystemSummarizer`) und Komponenten
  (`SMS_ComponentSummarizer`, Konsolenansicht „Since 12:00:00 AM“) MECM so
  bewertet, je Typname und Status, ohne Servernamen und Meldungstexte, und
  sendet das als `site_parts`. Ob ein Teil Kern oder unterstützend ist,
  entscheidet allein das Portal (`lib/mecm_site_assessment.php`); sind nur
  unterstützende Teile kritisch, zeigt es „Eingeschränkt“ (gelb) statt
  „Kritisch“ (ADR-0018 Amendment 2026-11-09). Scheitert diese Detailabfrage,
  steht eine WARN-Zeile im Tageslog und das Urteil geht unverändert raus.

**Provider und Intervall (Registry, `HKLM:\SOFTWARE\VirtuSphere\MECM`):**
Die beiden Installerparameter gehören zum Parametersatz Install und wirken erst
nach dem Cutover (MC01).

- `MECM_ProviderMachine`: SMS-Provider-Rechner (Installerparameter
  `-ProviderMachine`). Leer lassen, wenn der Provider lokal auf dem Site-Server
  liegt; die Aufgabe ermittelt ihn dann selbst. Die geplanten Aufgaben arbeiten
  über den Provider auf dem Site-Server (gemessen: lokaler Provider); dieser Wert
  wird nur für die Site-Health-Abfrage und die Referenzprüfung alter Collections
  gelesen.
- `SiteHealthIntervalSeconds`: Berichtsintervall (Installerparameter
  `-SiteHealthIntervalSeconds`), Standard 300, erlaubt 60–3600.

**Berechtigungen (Remote-Provider):** Die Aufgaben sprechen den Provider auf dem
Site-Server an. Nur wenn `MECM_ProviderMachine` auf einen anderen Rechner zeigt,
gilt Folgendes für die Site-Health-Abfrage und die Referenzprüfung alter Collections.
Das Computerkonto des Site-Servers ist standardmäßig Mitglied der SMS-Admins-Gruppe
auf jedem Provider; liegt der Provider lokal und läuft die Aufgabe als SYSTEM, ist
keine Zusatzkonfiguration nötig. Liegt der Provider entfernt, braucht das
Computerkonto die Provider-Berechtigung, und der
Transport muss erreichbar sein: `Get-CimInstance -ComputerName` nutzt WinRM/WSMan,
klassisches WMI braucht DCOM (RPC 135 plus dynamische Ports, Remote Activation). Ein
fehlendes Recht wird als `provider_access_denied` (grau) gemeldet, nicht als „MECM
kritisch".

### Gemeinsame Robustheits-Muster

Alle vier Dienste teilen dieselbe Überlebensstrategie:

- **Warten statt sterben:** Fehlt beim Start die Registry-Konfiguration (oder
  beim Autoimporter der `PackagesShare`), wartet das Skript in einer
  60-Sekunden-Schleife statt mit `exit 1` abzubrechen. Sonst wären die
  Taskplaner-Neustarts nach Minuten aufgebraucht und der Task bis zum Reboot
  tot.
- **Ergebnisbericht je Durchlauf:** Devices Sync, Packages Sync und Package Import senden `started`/`completed`,
  die Site-Health-Aufgabe nur `completed`; das macht tote Tasks und fachliche
  Fehlschläge auf der Portal-Seite *Systemstatus* sichtbar, ohne den Lauf je
  auszubremsen. Ein fehlgeschlagener Bericht bricht den Lauf nie ab.
- **Backoff und Site-Drive-Recovery:** durchgängiges try/catch. Devices und
  Packages Sync verwerfen das Site-Drive nach 3 Fehlern in Folge, der
  Autoimporter schon beim ersten Fehler; beide initialisieren es im nächsten
  Durchlauf neu (fängt WMI-/Drive-Hänger ab). Site Health nutzt kein Site-Drive
  und zählt Provider-Fehler in zwei Stufen.
- **Change-Detection vor Arbeit:** Sendungen und nachgelagerte Mutationen werden
  bei unverändertem, bestätigtem Stand vermieden. Die Skripte können dafür
  weiterhin vollständige lokale Inhaltsmanifeste lesen; eine konkrete
  Leerlaufdauer ist ohne vergleichbare Standortmessung nicht zugesagt.
- Der Devices Sync löst zusätzlich alle 100 Durchläufe eine Garbage
  Collection aus, um Speicherwachstum im Dauerbetrieb zu begrenzen.

## Paket hinzufügen (Autoimporter)

1. Unter `<PackagesRoot>\files\<Paketname>\` einen Ordner mit `config.json` und
   den Installationsdateien ablegen.
2. Der Autoimporter erkennt die Änderung (SHA-256-Manifest der Dateien) und legt automatisch
   die Application an, mit `generateOwnDeviceColletion: "true"` auch Collection
   (`Name-Version`) und Deployment. Ohne dieses Feld erscheint das Paket nicht im
   Portal.

**Konvention:** Die **Version darf keinen Bindestrich enthalten** (die WebApp
splittet `Name-Version` am letzten Bindestrich).

`config.json` (Pflichtfelder für den Autoimporter: `ProjectName`, `version` und `ErrorAction` mit `Stop` oder `Continue`; die Paketvorlage `install.ps1` bricht ohne gültiges `ErrorAction` auf jedem Client mit Exit-Code 1 ab, deshalb importiert der Autoimporter ein solches Paket gar nicht):

```json
{
  "ProjectName": "Firefox",
  "version": "115.0",
  "ErrorAction": "Stop",
  "removeOldVersion": "true",
  "generateOwnDeviceColletion": "true",
  "InstallationBehaviorType": "InstallForSystem",
  "DeployTo": ""
}
```

Ordner ohne `ProjectName`/`version` oder mit fehlendem bzw. ungültigem
`ErrorAction` werden übersprungen und protokolliert; sie zählen als offener Punkt
(`package_config_invalid`) und werden nicht importiert. Ein Ordner ohne jede
Datei ist kein Paket und kein offener Punkt. `version`
darf keinen Bindestrich enthalten (der Katalog trennt `Name-Version` am letzten
Bindestrich). `ErrorAction` (`Stop`/`Continue`, ohne Unterschied bei Groß- und
Kleinschreibung) steuert die paketeigene `install.ps1`. `DeployTo` leer lassen
oder genau einen vorhandenen Collection-Namen als Zeichenkette eintragen (ohne
Randleerraum und ohne `*`, `?`, `[`, `]`); dorthin entsteht ein
Available-Deployment. Eine Liste, eine Zahl oder ein solcher Name macht die
`config.json` ungültig (`package_config_invalid`). Gibt es die Collection nicht,
meldet der Autoimporter `package_deployto_missing`, bis sie existiert.

`InstallationBehaviorType` kennt genau zwei Werte, `InstallForSystem` und
`InstallForUser`; Groß-/Kleinschreibung spielt keine Rolle. Fehlt das Feld oder
ist es leer, gilt `InstallForSystem`. Ein anderer Wert ist ein Tippfehler und
kein Wunsch: der Ordner wird übersprungen (`package_config_invalid`, die
Meldung nennt Ordner und Wert), das Paket verschwindet nicht, bekommt aber
keine Aktualisierung mehr, bis die Datei stimmt. Der Wert entscheidet auf
beiden Seiten dieselbe Frage, die Detection-Klausel in MECM und den
Registry-Zweig in `Package_Vorlage\install.ps1`; SSoT ist
`$script:VsInstallationBehaviorTypes` in `VirtuSphere-Common.ps1`, die Vorlage
führt das Literal gespiegelt, weil sie allein in den Paketordner kopiert wird.

Die Vorlage prüft `config.json`, **bevor** das erste Teilskript läuft: fehlende
Datei, kaputtes JSON oder fehlendes `ProjectName`/`version` beenden sie mit
Exit-Code 1 und einer Meldung, die Pfad und Grund nennt. Vorher lief sie mit
einer leeren Konfiguration weiter, schrieb nach `…\Packages\-` und startete
trotzdem alle Teilskripte als SYSTEM; MECM fing das erst über die nicht
erfüllte Detection ab, also nach der Ausführung.

`config.json` wird als UTF-8 gelesen, mit oder ohne Byte-Order-Mark. Vorlage und
Server lesen gleich, und es gibt keinen ANSI-Ausweichweg: eine im Editor als
ANSI gespeicherte Datei verliert ihre Umlaute. Beim Speichern UTF-8 wählen.

Ein ausdrücklich erneut gestartetes `install.ps1` überspringt Teilskripte nur
bei einem Erfolgsmarker mit genau ihrem aktuellen SHA-256. Sobald ein
Teilskript erneut laufen muss, entfernt die Vorlage vor seinem Start den
alten Gesamtmarker `Version`. Scheitert das Lesen oder Entfernen, startet
dieses Teilskript nicht. Fehler und 1641 lassen die Detection aus; nach 1641
setzt erst ein vollständiger Folgelauf den Gesamtmarker wieder. Bereits
erfolgreiche unveränderte Teilskripte bleiben dabei übersprungen. Ein Aufruf
mit ausschließlich passenden Hashmarkern invalidiert die Detection nicht.
Das ist keine automatische MECM-Reparatur bei bereits positiver Detection:
Der Einstieg ist der ausdrückliche erneute Aufruf des Wrappers im Paketordner
im vorgesehenen Installationskontext; reguläre Inhaltsänderungen erhalten
weiterhin eine neue Paketversion.

Ihr Exit-Code folgt einer Rangfolge: **Fehler (1) → 1641 (Neustart eingeleitet)
→ 3010 (Neustart nötig) → 0**. Ein Fehlschlag gewinnt, sonst meldete ein Paket
„bitte neu starten“ statt „hat nicht funktioniert“; 1641 gewinnt gegen 3010,
weil der Neustart dort schon läuft und MECM sonst einen zweiten plant. Als
Erfolg gelten `0`, `1707`, `3010` und `1641` (`$successExitCodes`, genau einmal
im Quelltext). Ein übersprungenes Teilskript liefert keinen Code und fordert
damit auch keinen Neustart mehr an. Der Deployment-Type steht auf
`RebootBehavior = BasedOnExitCode`, 3010 und 1641 stehen in der
MECM-Standardtabelle als Neustart-Erfolg. Damit ist die beabsichtigte
MECM-Klassifikation konfiguriert; der tatsächliche Neustart und die Fortsetzung
einer Task Sequence bleiben im jeweiligen MECM-/Client-Standort abzunehmen.

Teilskripte startet die Vorlage mit
`-NoProfile -ExecutionPolicy Bypass -NonInteractive` (dieselben Schalter wie
`$script:VsPowerShellArgs`, hier als Literal, weil die Vorlage einzeln in den
Paketordner kopiert wird). Ein Teilskript, das interaktiv liest (`Read-Host`,
eine Bestätigung), bekommt dadurch einen Fehler statt eines Hängers, der die
Bereitstellung blockiert, bis MECM sie abbricht. Bestehende Deployment-Types
behalten ihre alte Kommandozeile: Autoimporter und Clients-Installer setzen
`InstallCommand` nur beim Anlegen. Wer die neue Zeile rückwirkend will, löscht
die App einmal in der Konsole.

> **Hinweis Paketvorlage:** Die Standard-`install.ps1`, eine
> `config.json`-Blaupause und das versionierte Reporter-Lieferbundle liefert der Installer nach
> `<PackagesRoot>\Package_Vorlage`. Nur bei der Neuanlage einer Version gleicht der
> Autoimporter die paketeigene `install.ps1` mit der Vorlage ab und übernimmt die in
> `reporting\current.json` ausgewählte, vollständig gehashte Generation (AV-R04).
> Bestehende Versionen mit älterer Vorlage bleiben unverändert und erscheinen nur
> als Hinweiszeile im Log, weil eine Vorlagenänderung keine Neuverteilung auslösen
> darf. SSoT ist der Repo-Ordner
> `Package_Vorlage/` für den Wrapper; Common, Client-Logging, Reporteradapter
> und Prozesshost stammen dagegen ausschließlich aus `clients/`. Keine
> generierten Kopien unter `Package_Vorlage/reporting` einchecken. Der Serverinstaller staged und
> hasht den vollständigen Vorlagenbaum auf dem Paketdateisystem, aktiviert ihn
> mit Sicherung und nimmt ihn bei einem späteren Installationsfehler in denselben
> Rollback auf. Ein unvollständig bestätigter Rollback lässt die Aufgaben
> deaktiviert. Reale Datei-, ACL- und Datenträgerfehler bleiben Lababnahme.

### Paketdiagnose: lokale Laufprotokolle und Reporter-Lieferung

Jeder gültig konfigurierte Wrapper-Aufruf erzeugt eine gemeinsame Run-ID und
bestmöglich zwei UTF-8-Protokolle mit demselben UTC-/GUID-Stamm:
`wrapper_<stamm>.log` für Inventur, RUN, OK/SKIP/FAIL und Abschluss sowie
`reporting_<stamm>.log` für den getrennten Kommunikationspfad. Sie liegen pro
exakter Paketname-/Versionsidentität unter
`%ProgramData%\VirtuSphere\Logs\PackageWrapper\<sha256>` (Systeminstallation)
beziehungsweise `%LOCALAPPDATA%\VirtuSphere\Logs\PackageWrapper\<sha256>`
(Benutzerinstallation). Beide Pfade und die Run-ID stehen am Anfang und Ende
der Konsole. Ein Ausfall einer Senke stoppt weder die andere Senke noch die
Paketinstallation.

Der Wrapper behält normalerweise die fünf neuesten Durchlaufgruppen, also je
Gruppe beide Partnerdateien. Gesperrte/aktive oder nicht sicher prüfbare Gruppen
werden ausgelassen; deshalb können vorübergehend mehr als fünf Gruppen liegen.
Die Ausgabe tatsächlich ausgeführter Teilskripte bleibt in den bisherigen
einzelnen Dateien direkt unter der Logwurzel, und eigene Protokolle der
Teilskripte bleiben deren Verantwortung. Für den MECM-Installationsaufruf und
die Erkennung helfen zusätzlich `AppEnforce.log` und `AppDiscovery.log`. Ein
erfolgreicher Wrapper-Aufruf bestätigt keine späteren Arbeiten einer geplanten
Aufgabe.

Für Systeminstallationen liegt der verwaltete Unterordner `PackageWrapper` mit
geschützter ACL unter `%ProgramData%\VirtuSphere\Logs`: nur SYSTEM und
Administratoren haben Zugriff, Benutzer keinen. Die gemeinsame Logwurzel wird
dabei nicht umgebaut; ein von `%ProgramData%` geerbtes Benutzerrecht auf ihr ist
zulässig, ein ausdrücklich gesetztes wird abgelehnt und schaltet die Wrapper-Logs
ab.

**Paketlauf-Reporting:** Der
Serverinstaller erzeugt aus den vier kanonischen Clientquellen eine
inhaltsadressierte Reporter-Generation mit vollständigem Manifest und
Wrapperbindung. Der Autoimporter berücksichtigt diesen gesamten Satz im
Änderungsstempel, stellt die Generation vor dem Wrapper bereit und schaltet den
kleinen Deskriptor zuletzt um. Paket-`config.json`, `powershell/` und ältere
Reporter-Generationen bleiben unangetastet. Der Wrapper (`install.ps1`) startet
den Reporter je Lauf als überwachten Prozess mit festem Zeitbudget und meldet
`started`, `step_result` und `completed` über
`mecm_report.php?action=reportPackageRun` an das Portal. Treten dabei Probleme
auf, wird der Reporter mit einem protokollierten Grund deaktiviert; der
Paketlauf selbst geht weiter. Die Portaldiagnose (Seiten für Paketberichte und
Paketlauf) zeigt Ergebnisse, Empfangszeit und kopierbare Client-Logpfade. Das
Portal ruft dabei
keine Dateien vom Client ab. Eine fehlende Rückmeldung beweist weder einen
Installationsfehler noch einen Verbindungsfehler.

Die beschlossene Auslegungsgröße, lokale und serverseitige Aufbewahrung,
Randfälle und Abnahmekriterien stehen im
[Paketdiagnoseplan, Abschnitt 18](../docs/audits/2026-09-13-package-wrapper-logging-plan.md#18-beschlossene-planungsgröße-und-dokumentationsabgleich).
Diese Planung ist keine bereits gemessene Leistungs- oder Lieferzusage.

## Client-Skripte (`clients/`)

Werden als MECM-Anwendungen auf die Clients verteilt; Reihenfolge über
Anwendungsabhängigkeiten. Heute ausgerollt ist der alte Graph `client_getinfo`
→ `client_hostname` → `client_staticip` → Disk-Schritt. Der MC01-Zielgraph
`client_getInfos` → `client_hostname` → `client_VMDisksOnline` →
`client_staticip` ist im Packaging verdrahtet, aber noch nicht freigegeben
(Installer gesperrt). Details in `clients/README.md`.
V23 trennt das read-only `getDeviceInfos` vom verbindlichen, idempotenten
`mecm_client_ack.php`-POST. Beide verwenden denselben Schema-Schalter (`Scheme`
der Standortdatei, Pflichtwert ohne Default); mit `http` funktionieren sie ohne
CA, Zertifikat oder Thumbprint.

`client_staticip` setzt beide Modi, die das Portal kennt: `static` konfiguriert
Adresse, Präfix, optional genau ein Gateway und bei nichtleerem Soll die DNS-
Server; leeres statisches DNS erhält den vorhandenen Stand. `dhcp` schaltet die
Karte auf DHCP und setzt die DNS-Server auf automatische Ermittlung zurück; eine
zuvor von VirtuSphere statisch gesetzte Adresse und Default-Route entfernt es
zusätzlich. Vor dem ersten Write müssen alle Soll-MACs eindeutig auf
aktive Adapter zeigen; doppelte MACs/Namen, fehlende oder Down-Adapter,
ungültige IPv4-Werte und mehrere Gateways blockieren den ganzen Plan. IPv4-
Adresse und Default-Route werden nur entfernt, wenn der vorherige erfolgreiche
Lauf ihre Eigentümerschaft dokumentiert; IPv6 und fremde Werte bleiben erhalten.
Der statische Zweig liest DHCP-Zustand, Adresse, Route und DNS nach, der
DHCP-Zweig den DHCP-Zustand. `Tentative` hat im statischen Zweig ein
15-Sekunden-Limit, `Duplicate`/`Invalid` scheitern. Ein Modus, den das Skript
nicht kennt, ist ein benannter Fehlschlag. Das Detail des Laufs nennt die Verteilung
(`applied=3 (static=2 dhcp=1)`), damit die Portalkarte mehr zeigt als eine Zahl.
Die Modusnamen gehören `VIRTUSPHERE_INTERFACE_MODES` in
`Docker/WebAPI/lib/defaults.php`; ein Pester-Test hält die beiden
PowerShell-Literale dagegen.

`client_VMDisksOnline.ps1` trennt die aktuelle Offline-Auswahl von offenen eigenen
Operationen. Für eine neue Offline-RAW-Platte wird vor `Set-Disk` ein
versioniertes Registry-Journal mit stabiler Storage-Identität und erwarteter
Größe geschrieben. Ein Retry findet diesen Eintrag unabhängig von Disknummer
und Onlinezustand wieder, gleicht Disk, GPT-Basic-Data-Partition,
Laufwerksbuchstabe, NTFS und das erwartete Label mit der tatsächlichen
Storageansicht ab und setzt nur eindeutige eigene Arbeit fort. Unbekannte
online-RAW-Platten werden nicht adoptiert oder formatiert. Vorhandene GPT-/MBR-
Datenplatten werden online geschaltet, nie formatiert oder umpartitioniert.
Boot-/System-, Cluster-, größenlose oder mehrdeutige Datenträger sind benannte
Fehler. Einen Schreibschutz (SAN-Richtlinie) hebt die Phase vor dem
Onlineschalten auf; nur ein Schreibschutz, der danach bleibt, ist ein Fehler. Eine VM
ohne Zusatzplatte bleibt dagegen ein ausdrücklich optionaler Erfolgsfall. Neue
Datenplatten erhalten ihren Portalnamen als Bezeichnung (DN1); bestehende
Datenplatten werden nie umbenannt. Trägt die Systemplatte im Portal einen
eigenen Namen (`label_custom`), setzt ein eigener Block nach den Datenplatten
ihn als Bezeichnung des Windows-Laufwerks auf `%SystemDrive%` (DN2), nur bei
Abweichung, mit Nachlesen und einmal je Rolloutrevision; ohne eigenen Namen
bleibt die Bezeichnung der Task Sequence, ein Fehlschlag ist eine Warnung
(`system=skip:<Grund>`). Ablauf und Gründe: `docs/operations/client-flows.md`.

`client_hostname` kürzt und bereinigt den Namen nach den NetBIOS-Regeln und
**meldet die Abweichung, bricht aber nicht ab**: die verbindliche Prüfung sitzt
im Portal, das die Regeln bei jeder neuen VM und jeder Hostnamensänderung
erzwingt. Erreichbar ist der Bereinigungszweig nur noch für Altzeilen, die
seitdem niemand angefasst hat, und ihre lockere Regel lässt ihnen das Portal
bewusst. Ein Lauf meldet dadurch genau ein terminales Ereignis; vorher meldete
derselbe Durchgang `failed` und danach `finished`, und was das Portal anzeigte,
hing davon ab, welche Meldung zuletzt ankam. Welcher Name gewünscht war und
welcher gesetzt wurde, steht im Detail dieser einen Meldung und als WARN-Zeile
im Log. Ergibt die Bereinigung einen leeren Namen, ist das ein benannter
Fehlschlag mit `failed` und Exit-Code 1, weil es dann tatsächlich keinen
setzbaren Namen gibt.

Fehlerursachen der Clientphasen: Blockiert der Bootstrap in `client_getInfos`
(Konfigurationsdrift, ungültige Konfiguration, fehlendes Manifest), steht die
Ursache als ERROR im Phasenlog, und der Lauf endet mit Exit-Code 1. Eine
Phasenmeldung ohne erreichbares Portal hinterlässt eine WARN-Zeile im Clientlog.
Das Clientlog begrenzt jede Tageslogdatei auf 10 MiB und rotiert in numerierte
Nachbarn wie das Serverlog. Diese Änderungen wirken erst mit dem Clientcutover,
also mit neuem Clientpaket und neuer Paketvorlage.

## Bekannte Punkte / Wartung

- **Boundary Group vs. DP Group:** `mecm_autoimporter.ps1` verteilt Content an
  die in der Registry hinterlegte **Distribution-Point-Gruppe** (`DpGroupName`).
  Diese Gruppe muss in MECM existieren. Die frühere Skriptversion pflegte
  fälschlich eine gleichnamige *Boundary Group* – dieser Automatismus wurde
  entfernt; die DP-Gruppe wird bewusst manuell in MECM verwaltet.
- **Gerät außer Betrieb nehmen:** MECM ist die maßgebliche Quelle. Nicht mehr
  genutzte Geräte werden **in der MECM-Konsole** gelöscht (siehe
  `docs/operations/mecm-integration.md`).
- **Sync hängt?** Im Portal den *Systemstatus* öffnen; dort steht je
  Quelle eine Klartext-Handlungsanweisung. Hängt der Task, zuerst die laufende
  Instanz beenden (Aufgabenplanung: *Beenden*, oder `Stop-ScheduledTask`) und
  dann starten. Ein Start, solange die Instanz noch läuft, verwirft die Einstellung
  `IgnoreNew` still.
