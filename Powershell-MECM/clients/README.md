# VirtuSphere Client-Skripte

> MC01-Übergang im Arbeitsbaum (27.09.2026): Die Einstiegsskripte heißen jetzt
> `client_getInfos.ps1` und `client_VMDisksOnline.ps1`. Der statische Zielgraph
> lautet `client_getInfos → client_hostname → client_VMDisksOnline → client_staticip`;
> allein `client_staticip` ist der künftige deploybare Einstieg. Der bisherige
> mutierende Clientinstaller ist vor Content-/MECM-Writes gesperrt. Common
> akzeptiert jetzt nur einen vollständigen Bootstrap oder den veröffentlichten,
> hashgebundenen Registry-/Snapshot-Satz. Bestehende MECM-Objekte bleiben
> unberührt; alte Clients brauchen einen gesonderten Migrations-/Repairauftrag.

Diese Skripte laufen auf den per PXE frisch installierten Windows-Clients und
werden über das MECM-Software-Center als Anwendungen verteilt. Sie teilen sich
`VirtuSphere-Client-Common.ps1` (Adressfindung und Rückkanal) sowie das lokal
mitgelieferte, versionierte `VirtuSphere-Client-Logging.ps1`.

## Reihenfolge (über MECM-Anwendungsabhängigkeiten)

```
client_getInfos  →  client_hostname  →  client_VMDisksOnline  →  client_staticip
```

- **client_getInfos** installiert die Basisdaten in die Registry
  (`HKLM:\SOFTWARE\VirtuSphere`). `client_staticip` ist der einzige geplante
  deploybare Einstieg; die drei vorherigen Phasen sind interne Abhängigkeiten.
  Das ist der lokale Zielvertrag, noch kein freigegebener MECM-Cutover.

## Adressfindung und Commit

`client_getInfos` verlangt ein vollständiges, gültiges `bootstrap.json` mit
`Schema`, `WebAPI`, `Scheme` und `CertThumbprint`. Schema 2 trägt zusätzlich die
`BundleId` des ausgelieferten Contentsatzes (64 Kleinbuchstaben-Hexzeichen);
sie ist reine Herkunftsangabe und geht nicht in den `ConfigHash` ein. Ein
Schema 1 mit `BundleId`, ein Schema 2 ohne gültige `BundleId` und jedes
weitere Feld blockieren vor dem ersten Registryschreiben. Ist der native Satz vollständig
leer, schreibt Common die Werte unter einer maschinenweiten Sperre, liest sie
zurück und bindet sie mit `ConfigSchemaVersion`, `ConfigHash` und
`ConfigCommittedAtUtc`. Der aktuelle `getInfos`-Prozess darf genau diesen
validierten Satz für seine API-Aufrufe verwenden. Scheitert der Lauf danach an
WebAPI, MAC-Treffer oder ACK, verwendet der MECM-Wiederholungslauf denselben
vorbereiteten Satz weiter. Erst nach veröffentlichtem
Snapshot, bestätigtem Client-Ready-ACK und `SetupState=complete` dürfen
Folgephasen und Paketreporter die Registry-Adresse verwenden.

Ein gültiger bestehender Satz mit gleichem Hash bleibt unverändert. Ein
abweichender, partieller oder ungültiger Satz blockiert; es gibt weder
Feldmischung noch eingebauten DNS-/IP-Fallback. Ein Standortwechsel braucht
einen getrennt freigegebenen Migrations-/Repairauftrag, nicht einen
Installerparameter. Der mutierende Installer ist bis zum geordneten Cutover
gesperrt.

Die Adressprobe akzeptiert nur das VirtuSphere-Health-Schema. JSON-POSTs sind
explizite UTF-8-Bytes. Ein leerer HTTPS-Fingerabdruck nutzt normale PKI; ein
gesetzter ist nur die enge Ausnahme für genau dieses Zertifikat. Bei HTTP
darf kein Fingerabdruck gesetzt sein. Das Admin-Runbook steht unter
[`docs/operations/mecm-integration.md`](../../docs/operations/mecm-integration.md).

## Rückkanal

Die Skripte können `started`, `finished` oder `failed` an die WebApp
(`mecm_report.php`) senden, damit ihr letzter gemeldeter Stand im Portal an der
VM sichtbar wird. Das ist keine lückenlose Sequenz: frühe Abbrüche und fachliche
Skip-Pfade können einzelne Events auslassen, und jeder POST hat nur einen
best-effort-Sendeversuch. `staticip` versucht `started` **vor** der
IP-Umstellung; die neue IP- oder Subnetzkonfiguration kann danach die
Portalverbindung unterbrechen. Das Skript verschiebt die vNIC nicht in eine
andere ESXi-Portgruppe. Bei einer echten Umbenennung versucht `hostname` bei
vorhandener Report-MAC `finished` **vor** dem Reboot zu melden; Domain-Skip und
bereits passender Name brauchen keinen Rename-Reboot. Fehlende Telemetrie
blockiert die Fachaktion nicht und belegt weder Erfolg noch Fehler.

Davon getrennt ist der verbindliche Client-Ready-ACK von `client_getInfos`:
Basisfelder und Interfaces werden zunächst unter einem neuen, versionierten
`Snapshots`-Schlüssel vorbereitet und vollständig nachgelesen. Erst der finale
`ActiveSnapshot`-Zeiger veröffentlicht diesen Satz für die Folgephasen. Danach sendet V23 die MAC
per POST an `mecm_client_ack.php`. Erst das setzt die VM auf 5/5; erst die
bestätigte Antwort setzt lokal `SetupState=complete`. Damit hinterlässt auch ein
harter Abbruch während des POSTs keinen falschen MECM-Erkennungsstatus; der
Server dedupliziert einen bereits angekommenen POST.

Seit Etappe 14D (ADR-0043, ADR-0019-Amendment 3) trägt der ACK zusätzlich die
`rollout_revision` aus derselben `getDeviceInfos`-Antwort, die der Lauf gerade
gelesen und geschrieben hat. Ohne sie könnte der Client eines Rollouts, der
zwischenzeitlich zurückgesetzt wurde, den Lebenszyklus des neuen abschließen;
der Server prüft sie unter demselben VM-Lock wie seinen Write und antwortet
sonst mit 409 ohne Seiteneffekt. Der Wert ist reine Korrelation: `client_getInfos`
whitelistet und speichert ihn, `Confirm-VsClientReady` schickt ihn zurück, und
**kein** Skript der Kette entscheidet anhand seines Werts. Ein Clientpaket von
vor dem Cutover sendet das Feld gar nicht, statt eine `0` zu erfinden; der Server
nimmt das ausschließlich für Revision 1 ohne Tombstone an.

Ebenfalls seit 14D ist `vm_hostname` in der Antwort der **eingefrorene
Rolloutname**, nicht der aktuelle Portal-Sollwert. `client_hostname.ps1` bleibt
unverändert: Es benennt Windows nach dem, was in der Registry steht, und das ist
genau der Name, unter dem MECM das Gerät importiert hat. Haben Import und Task
Sequence ihn bereits angewandt, endet die Phase ohne Rename-Reboot.

Die Client-Phasen authentifizieren sich über ihre bereits bekannte MAC; sie senden
keinen Report-Token (der Token gilt nur für die Meldungen der Server-Aufgaben:
`reportRun`, `reportDeviceCauses` und `reportUnownedMemberships`).

Alle URLs — einschließlich des ACK — laufen durch `Get-VsApiUrl`. `Scheme`
ist Pflichtwert (`http` oder `https`), kein im Client eingebauter Default.

## MECM-Anwendungsdefinitionen

| Skript | Erkennungsregel (Registry) | Wert | Exit-Codes |
|---|---|---|---|
| client_getInfos | `HKLM:\SOFTWARE\VirtuSphere\SetupState` | `complete` | 0 = ok, 1 = Fehler |
| client_hostname | `HKLM:\SOFTWARE\VirtuSphere\HostnameUpdate\Status` | `Erfolgreich`/`Uebersprungen` | 0, 1641 (Neustart), 1 |
| client_VMDisksOnline | `HKLM:\SOFTWARE\VirtuSphere\VMDiskManagement\VMDisksOnlineStatus` | `Success` | 0 = ok, 1 = Fehler |
| client_staticip | `HKLM:\SOFTWARE\VirtuSphere\staticip\installed` | `1` | 0 = ok, 1 = Fehler |

Programm-Befehlszeile jeweils:
`powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File "<skript>.ps1"`
(`Get-VsPowerShellCommandLine` in `VirtuSphere-Common.ps1`),
als System ausführen, Administratorrechte erforderlich. Für `client_hostname`
prüfen, dass der Rückgabecode **1641** als Neustart-Code gilt (MECM-Standardtabelle,
kein Eingriff nötig).
Maximale Laufzeit (Maximum Runtime) jeder Phase: **15 Minuten**. Das Programm
läuft als 64-Bit-Prozess; die Option „Als 32-Bit-Prozess auf 64-Bit-Clients
ausführen" bleibt aus. Beide Werte stammen aus `Get-VsClientAppSpecs`; eine
abweichende oder nicht lesbare Laufzeit und eine 32-Bit-Ausführung meldet der
Preflight als Deployment-Type-Drift.

### Anlegen per Skript (derzeit gesperrt)

Der frühere `install-VirtuSphere-Clients.ps1` (im `Powershell-MECM`-Wurzelordner) legte diese
vier Applikationen im Konsolen-Ordner `VirtuSphere_Core` an, **falls sie fehlen**
(Self-Healing), stellt je Ordner das
Client-Skript **plus** `VirtuSphere-Client-Common.ps1` **plus**
`VirtuSphere-Client-Logging.ps1` sowie das nicht geheime Bootstrapmanifest bereit, ersetzt diesen Satz beim Upgrade
als einen SHA-256-geprüften Paketsatz per atomarem Verzeichnis-Swap und rollt bei
einem Aktivierungsfehler den vollständigen Altstand zurück. Das vollständige
Pfad-/Längen-/SHA-256-Manifest jedes lokalen Ordners muss am tatsächlichen
`ContentShare` identisch lesbar sein; eine alte gleichnamige Datei reicht nicht.
Der Installer prüft alle veröffentlichten Clientordner im Preflight (nach der
Site-Initialisierung, nur lesend) und meldet ein fehlendes, nicht vollständig
lesbares oder abweichendes Manifest als Befund; Apply bleibt blockiert. In diesem Lauf werden keine Applications,
Deployment Types, Dependencies oder Contentverteilungen geändert. Freigabepfad,
Leserechte beziehungsweise Inhalt korrigieren und den Installer danach erneut
starten.
Bei jedem Re-Run wurden Eigentumsmarker und zuvor auch der unsichere Legacy-Ordnernachweis,
genau ein verwalteter Deployment Type, Detection, Systemkontext, Rebootverhalten,
Maximum Runtime, 64-Bit-Ausführung, die Standard-Returncodes und jede Dependency bis zum wirklichen Ziel-DT geprüft.
Fehlende eigene Teile werden ergänzt. Gleichnamige fremde, zusätzliche,
mehrdeutige oder manuell abweichende Definitionen bleiben unverändert und sind
Blocker; der Name allein gilt nie als Eigentumsnachweis. Danach verteilt der
Installer den Content an die angegebene DP-Gruppe.
Es legt **kein** Deployment an eine Collection an — das entscheidet der Admin.

Der Aufruf mit Einzelparametern ist entfernt. Der gegenwärtige Installer liest
die geschützte Standortdatei und blockiert Apply vor Content-/MECM-Writes, bis
MC02/MC03 den sicheren Preflight und Cutover liefern.

Die Erkennungswerte oben sind die SSoT: sie stehen als Datentabelle in
`mecm\VirtuSphere-ClientPackaging.ps1` und werden von einem Pester-Contract-Test
gegen den Quelltext der Client-Skripte geprüft (weicht die Tabelle von dem ab, was
ein Skript in die Registry schreibt, gilt die App nie als installiert). Der
WebAPI-Name wird **nicht** in die Common-ps1 gestempelt. Der Installer erzeugt
`bootstrap.json`; es füllt nur bei der Erstinstallation fehlende Registrywerte
und bleibt danach kein konkurrierender Laufzeitleser.

**Logs:** `C:\Program Files\VirtuSphere\Logs\yyyy-MM-dd_<phase>.log` mit
`ISO-8601 | LEVEL | Komponente | Kontext | Nachricht | Korrelations-ID`. Dieser
Vertrag, seine UTF-8-sicheren Grenzen, Secret-Redigierung, Level und 30 Tage
Aufbewahrung sind gespiegelt zum Servermodul und durch Pester gepinnt. Eine
Terminalsequenz wird vor der Redigierung entfernt, damit sie einen bekannten
Secret-Schluessel nicht aufteilen kann. Erkannt werden dokumentierte benannte
Header-, Parameter- und Schluesselformen; unbeschrifteter Freitext kann nicht
pauschal als Secret erkannt werden. Der Logger schreibt auf den Host-/
Informationspfad und laesst Stream 1 fuer strukturierte Rueckgaben frei. Eine
Korrelations-ID gilt pro Prozess und reist bei Phasenmeldung und Client-Ready-ACK
nur als additiver Diagnoseheader; der JSON-Body bleibt unverändert. Ein defekter
Dateisink stoppt die Phase nicht und meldet lokal höchstens einmal die Störung
sowie einmal die Erholung. Daraus entstehen keine weiteren Portalaufrufe.

## Wichtige Verhaltensdetails

- **client_getInfos** schreibt jeden Lauf in einen neuen Snapshot; leere oder
  entfernte optionale Werte können deshalb nicht aus einem Vorlauf überleben.
  `client_hostname`, `client_staticip` und der Phasen-MAC-Leser akzeptieren nur
  den vollständig publizierten aktiven Snapshot zusammen mit
  `SetupState=complete`. Das Skript bestätigt Client-Ready explizit. Den
  Erfolgs-Marker `SetupState=complete` setzt es erst nach dem ACK. So kann eine
  neu ausgerollte VM mit weniger NICs
  keine veraltete Netzconfig erben, und Folgephasen starten nie mit halben oder
  serverseitig unbestätigten Daten.
- **client_staticip** validiert vor dem ersten Netzwerk-Write die vollständige
  Sollmenge: jede normalisierte MAC muss genau einen aktiven kabelgebundenen
  Adapter treffen, Namen dürfen nicht kollidieren und höchstens ein statisches
  Interface darf ein Default-Gateway vorgeben. Bereits passende Werte bleiben
  unverändert; entfernt werden ausschließlich IPv4-Adresse und Default-Route,
  die ein früherer erfolgreicher VirtuSphere-Lauf mit MAC und Präfix
  dokumentiert hat. IPv6 und fremde manuelle Werte bleiben erhalten. Leeres DNS
  bei `static` bedeutet „bestehenden DNS-Stand erhalten“, bei `dhcp` werden die
  DNS-Server auf automatische Ermittlung zurückgesetzt. `Tentative` wird
  höchstens 15 Sekunden abgewartet, `Duplicate`/`Invalid` sind Fehler. Ein
  Rückfall greift nur auf Änderungen dieses Laufs und überschreibt keine
  zwischenzeitliche Fremdänderung. Portal-Erreichbarkeit und lokal bestätigte
  IP-Konfiguration bleiben getrennte Aussagen.
- Nur **Workgroup**-Computer werden umbenannt; Domain-Computer überspringt
  `client_hostname`.
- **client_VMDisksOnline** schaltet vorhandene GPT-/MBR-Datenplatten nur online und
  formatiert sie nie. Vor der ersten Änderung einer neuen Offline-RAW-Platte
  schreibt es unter
  `HKLM:\SOFTWARE\VirtuSphere\VMDiskManagement\Operations` ein versioniertes
  Eigentumsjournal aus stabiler `UniqueId`, ersatzweise nur aus der vollständigen
  Kombination Seriennummer, LocationPath und Größe. Nach Abbruch oder Neustart
  wird die Operation auch bei geänderter Disknummer und bereits online
  befindlicher Platte fortgesetzt. Das Skript liest nach Online, GPT,
  Partition, Laufwerksbuchstabe und NTFS-Volume jeweils den tatsächlichen Stand
  nach. Unbekannte online-RAW-Platten, mehrdeutige Identitäten, abweichende
  Größen, fremde Partitionen sowie Boot-/System-, Cluster- und größenlose
  Platten blockieren die Phase ohne Formatierung. Windows Server legt neue
  VMDKs nach seiner SAN-Richtlinie (`OfflineShared`, `OfflineAll`) offline und
  schreibgeschützt an; das Skript hebt den Schreibschutz einer solchen
  Offline-Platte vor dem Onlineschalten auf und liest ihn danach nach. Nur wenn weder
  eine offene eigene Operation noch eine Zusatzplatte existiert und das
  Windows-Laufwerk nicht umbenannt wurde, lautet das Detail
  `optional: no disk work required system=<Ergebnis>` (erfolgreicher Leerlauf). Ein exklusiver
  Prozesslock verhindert zwei parallele Storage-Läufe. Eine neue Platte bekommt
  ihren Namen aus dem VM-Editor als Laufwerksbezeichnung, wenn ihr SCSI-Target
  und ihre Größe eindeutig zu einer Portalplatte passen (Feld `disks` von
  `getDeviceInfos`); sonst bleibt `VM_Disk_<Nummer>` mit einem Grund im Detail
  (DN1, `docs/operations/client-flows.md`). Bestehende Datenplatten werden nie
  umbenannt. Trägt die Systemplatte im VM-Editor einen eigenen Namen
  (`label_custom` in `getDeviceInfos`), erhält das Windows-Laufwerk auf
  `%SystemDrive%` ihn danach als Bezeichnung (DN2): vorher lesen, nur bei
  Abweichung setzen, nachlesen, Rolloutrevision als
  `SystemVolumeLabelRevision` am Schlüssel `VMDiskManagement` merken. Ein leeres
  Feld, die Altvorgabe „System“ und ein Portal ohne `label_custom` lassen die
  Bezeichnung der Task Sequence stehen. Das Detail nennt
  `system=renamed|kept|skip:<Grund>`; ein Fehlschlag ist eine Warnung, die Phase
  bleibt erfolgreich. Ein geändertes Skript braucht ein neu gebautes und
  verteiltes Paket `client_VMDisksOnline`.
