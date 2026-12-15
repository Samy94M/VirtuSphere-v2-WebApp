# ADR-0034: MECM-Provenienz und sichere Reconciliation

Status: accepted (2026-07-27). Entscheidungen 1-3 der Härtungskampagne 2026-07,
präzisiert durch Amendment 4 / Auditentscheidung D-01.

## Amendment 13 (15.12.2026): Kandidatenregel der Altversionsbereinigung, Ersetzung und Application-Gruppen (AV3, AV4)

Präzisiert den Plan aus Amendment 6 an zwei Stellen.

**Kandidaten (AV3).** Name und Version trennen sich am letzten Bindestrich,
eine Version enthält keinen. Zu einem Paket gehört deshalb nur ein Name aus
Paketname, Bindestrich und einem Rest ohne weiteren Bindestrich.
`Firefox-ESR-115` ist das Paket `Firefox-ESR`, kein Objekt von `Firefox`: Es
ist weder Kandidat noch Sperre und bleibt unberührt. Ein Rest ohne Bindestrich,
der keine Version ist, sperrt weiter (`candidate_version_unsupported`). Das
grenzt ein Objekt eines anderen Pakets von einem „unklaren oder fremden
Objekt“ dieses Pakets ab.

**Referenzen (AV4).** Der vollständige Referenzscan umfasst auch die Ersetzung
(Supersedence) in beiden Richtungen und die Mitgliedschaft in einer
Application-Gruppe. Eine Kandidaten-Application, die eine andere ersetzt oder
von einer anderen ersetzt wird (`IsSuperseding`, `IsSuperseded` genau `True`),
sperrt mit `application_supersedence_present:<Name>`; ein Wert außer `True`
oder `False` oder ein fehlendes Feld macht den Scan unbrauchbar (Abbruch,
`package_cleanup_failed`). Ein Mitglied einer Application-Gruppe sperrt mit
`application_group_member:<Name>`. Ist eine Gruppendefinition nicht lesbar,
scheitert das Lesen der Gruppen oder ist die Identität der Application
(`ModelName`) nicht auswertbar, sperrt der Kandidat mit
`application_group_scan_unknown:<Name>`. Die Gruppen liest derselbe Leser wie
die Legacy-Bereinigung (`Read-VsApplicationGroupMembership` mit
`Get-VsApplicationLogicalName`); der Autoimporter lädt ihn nur für diesen Scan
in einem eigenen Bereich. Die Codes stehen im Planhash, also bricht die
Revalidierung ab, wenn ein solcher Bezug zwischen den beiden Lesungen
entsteht.

Begründung: Die Zähler `NumberOfDependentDTs` und `NumberOfDependentTS`
beschreibt Microsoft nur für Abhängigkeiten; ob sie eine Ersetzung mitzählen,
ist nicht belegt. Das Entfernen eines Gruppenmitglieds verweigert MECM ab
Version 2111 selbst, eine Ersetzung nennt die Doku nicht als Löschsperre. Ohne
die Prüfung bliebe ein Teilzustand (Deployments entfernt, Application nicht)
oder eine gebrochene Ersetzung. Die Legacy-Bereinigung sperrt in beiden Fällen
schon (`legacy_supersedence_present`, `legacy_application_group_member`).
Quellen und Messung: `docs/register/2026-12-15-AV4.md`.

## Amendment 12 (28.11.2026): Contentauftrag nur für eine neue Version (AV-R01, MECM-B)

Der Autoimporter fordert je neuer Version höchstens eine Erstverteilung an;
einen Updateauftrag (`Update-CMDistributionPoint`) stellt er nicht mehr. Weicht
das Manifest einer vorhandenen Version vom angenommenen ab, ist die Entscheidung
`frozen` (`package_version_not_raised`): kein Auftrag, kein MECM-Write,
Collection und Deployments bleiben, wie sie sind. Ein von `autoimporter/2.4`
angenommener Updateauftrag gilt als Stand der Version (`baseline_adopted`), ein
Manifest nach alter Sortierung als derselbe Inhalt (`order_migrated`).
Amendment 7 (DP-Zustände sind Hinweise) und die Eigentumsprüfung bei neu
angelegter Application bleiben.

## Amendment 11 (28.11.2026): Regeln ohne Provenienz sichtbar machen und ausdrücklich übernehmen; Waisen aus MECM klären (TS1-K8)

Anlass: Amendment 9 lässt eine Regel ohne Provenienz in MECM stehen
(`preserve_manual`), etwa nach `add_present_unowned`. Fiel ihre Collection
später aus dem Portalwunsch, war sie nur noch im Device-Sync-Log zu sehen, und
VirtuSphere entfernte sie nie. Die Übernahme im Portal (Etappe 9 der
Entscheidung) gab es nicht. Amendment 10 ließ außerdem Einträge einer
gelöschten VM ohne bestätigtes Add für immer im Journal.

Regel, Bericht: Der Device-Sync meldet je VM, deren Mitgliedschaft er
vollständig gelesen hat, die geprobten CollectionIDs (gewünschte und eigene)
und darunter die gewünschten, vorhandenen Regeln ohne Provenienz über
`mecm_report.php?action=reportUnownedMemberships` (Schema 1, geschlossen,
Grenzen in `lib/mecm_unowned_report.php`). Das sind Anzeigedaten: Zaun je
Eintrag wie `reportDeviceCauses` (ADR-0043 Amendment 2), eine abgelehnte Zeile
wird als `stale` oder `unknown_vm` gezählt, nie 409; kein Schreiben in
`deploy_vms`, kein Audit je Bericht, kein Eigentum. Das Portal hält die
Beobachtung je VM und CollectionID unter der aktuellen Rolloutrevision fest
(`deploy_vm_mecm_unowned_rules`, Migration 0074), löscht sie nur für geprobte
CollectionIDs, die nicht mehr ohne Provenienz vorhanden sind, und verwirft sie
beim Revisionswechsel (Reset). Eine nicht mehr geprobte Beobachtung bleibt mit
ihrem Datum stehen (Nutzer K8-4).

Regel, Übernahme: Im VM-Editor, Abschnitt „Nicht verwaltete
Mitgliedschaften“ (nur dort, K8-3), erklärt ein Mensch mit `vms.write` eine
beobachtete Regel ausdrücklich zur eigenen. Das Portal schreibt sie unter
Missions- und VM-Sperre mit Herkunft `explicitly_adopted` und Akteur
`user:<id>` in die Provenienz, entfernt die Beobachtung und schreibt das
Audit-Ereignis `vm.mecm_state_changed` (Aktion `adopted_mecm_rule`), alles in
einer Transaktion. Abgelehnt wird mit festem Grund: nicht beobachtet (auch bei
anderer Schreibweise der ID oder alter Revision), schon eigen, VM fehlt.
Danach gilt die Regel für Plan und Sync wie eine eigene: weiterhin gewünscht
heißt behalten; nicht mehr gewünscht heißt, der nächste Sync entfernt sie;
fehlt sie in MECM, gilt Amendment 4. Wird der Portal-Plan dadurch nicht leer,
reiht das Portal die VM sofort ein wie beim Speichern (AV-R12, Nutzer K8-2);
eine nicht mehr gewünschte Regel wird nur nach der Frage „Übernehmen und aus
<Collection> entfernen?“ übernommen.

Regel, Waisen-Durchgang (Nutzer 28.11.2026, „Aus MECM lesen“): Der stündliche
Durchgang aus Amendment 10 liest für eine VM außerhalb von `getDeviceList` die
Mitgliedschaft in MECM, je Eintrag für dessen eigene CollectionID und
ResourceID (`Clear-VsOrphanJournalEntriesFromMecm`, Device-Sync).

| Lage | Ergebnis |
|---|---|
| kein bestätigtes Add, Regel fehlt | Eintrag entfernt, INFO-Zeile (`no_confirmed_add`) |
| bestätigtes Add, Regel fehlt am Gerät des Eintrags (ResourceID-Prüfung) | nichts gemeldet, Einträge der VM aus MECM geklärt (`resource_check`) |
| bestätigtes Add, Regel vorhanden | gemeldet wie in Amendment 10 |
| Meldung mit 409 abgelehnt (dauerhaft, alte Revision) | Einträge der VM aus MECM geklärt (`portal_409`) |
| bei einer dieser Klärungen: Regel vorhanden | Eintrag bleibt, WARN-Zeile mit Handgriff: Zuordnung in der MECM-Konsole prüfen und, wenn nicht mehr gebraucht, dort entfernen |
| Mitgliedschaft nicht lesbar | Eintrag und die folgenden Einträge bleiben, der Durchgang endet, der nächste liest erneut |

Alle geklärten Einträge einer VM verlassen das Journal in einer atomaren
Ersetzung. Der Leser öffnet die MECM-Site erst, wenn er gebraucht wird; ohne
Site ist jeder Zustand nicht lesbar.

Kernsätze:

- Präsenz begründet weiterhin kein Eigentum. Weder Sync noch Bericht noch
  Waisen-Durchgang übernehmen etwas; die Übernahme ist nur die Portal-Aktion
  eines Menschen.
- Eine nicht übernommene Regel wird nie entfernt, auch nicht im
  Waisen-Durchgang. Die Sicherheitsregel „remove nur owned ∧ present ∧
  ¬desired“ bleibt wörtlich.
- Der Bericht ist für den Sync folgenlos: Ein abgelehnter oder verlorener
  Bericht ändert weder Outcome noch Ursachen noch Journal. Auf 400, 404 und 413
  ruht der Sender 15 Minuten mit einer Hinweiszeile (altes Portal).
- Sichtbar ist nur, was der Sync geprobt hat. Eine Regel, die nie gewünscht
  war, bleibt unsichtbar und unberührt.
- Der Waisen-Durchgang meldet nur, was Amendment 10 meldet, und schreibt nie
  in MECM.

Präzisierungen: Der Satz aus Amendment 9, die Übernahme im Portal gebe es
nicht, ist damit erledigt. Der offene Rest aus Amendment 10 (Einträge einer
gelöschten VM ohne bestätigtes Add) ist geklärt, soweit MECM keine Regel hält;
hält MECM eine, bleibt der Eintrag bis zum Handgriff.
Unverändert: `reportMembership`, `updateDevice`, `getDeviceList`,
`reportDeviceCauses`, Ursachenvokabular, Journalschema 1, Zustände, Bounds,
Quarantäne, Instanzsperre, Common-Vertragsnummer. Register:
`docs/register/2026-11-28-TS1-K8.md`.

## Amendment 10 (28.11.2026): Einträge gelöschter VMs und eine Journalrevision (TS1-K7)

Anlass: Folgepaket d) aus Amendment 9. Der Replay lief nur für VMs aus
`getDeviceList`. Eine im Portal gelöschte VM steht dort nie wieder; ihre
Einträge blieben für immer im Journal, bis zu dessen Grenze (1000 Einträge,
1 MiB), ab der jeder mutierende Lauf gesperrt ist. Ein Replay, den das Portal
mit 404 ablehnte, machte den Eintrag `uncertain`; die Klärung aus Amendment 9
lief für die gelöschte VM aber nie mehr.

Regel: Eindeutig ist nur ein 404 mit genau der Envelope, mit der
`mecm_updateid.php` eine unbekannte VM ablehnt (`{"error":"Unknown VM id"}`,
`Test-VsPortalUnknownVm` im Journalmodul). Dann ist die VM im Portal gelöscht,
und alle ihre Einträge verlassen das Journal in einer atomaren Ersetzung
(`Remove-VsUnknownVmJournalEntries`), je Eintrag eine Logzeile mit Grund,
Zustand, Collection, Revision und ResourceID. Ein 404 mit anderem oder ohne
Body, 409, 5xx, eine 2xx-Antwort ohne `success` und ein Transportfehler
entfernen nie etwas.

| Lage | Ergebnis |
|---|---|
| Replay einer VM aus `getDeviceList`, eindeutiges 404 | alle Einträge der VM entfernt, kein Plan für die VM, keine Ursache |
| Replay einer VM aus `getDeviceList`, sonstiges 404 oder 409 | wie Amendment 9: `uncertain`, `membership_operation_uncertain` |
| VM nicht in `getDeviceList`, bestätigtes Add vorhanden | dieses Add wird wie beim Replay gemeldet (eigene Revision, eine Mitgliedschaft) |
| davon Antwort `success` | Add quittiert und entfernt, mit einem bestätigten Remove derselben CollectionID, Revision und ResourceID |
| davon eindeutiges 404 | alle Einträge der VM entfernt |
| davon jede andere Antwort | nichts geändert, der nächste Durchgang fragt erneut |
| VM nicht in `getDeviceList`, kein bestätigtes Add | nichts gemeldet, Einträge bleiben, WARN-Zeile |

Der Durchgang für VMs außerhalb der Liste (`Invoke-VsOrphanJournalReplay`)
läuft höchstens einmal je Stunde und fragt höchstens fünf VMs, fortlaufend
nach der zuletzt gefragten, damit eine VM mit dauerhafter 409 die anderen nicht
verdrängt. Er läuft auch im Leerlauf, nur nach einer vollständig gelesenen
Geräteliste. Eine Ablehnung des Portals ist dort eine WARN-Zeile; ein
Durchgang, der das Journal nicht lesen oder schreiben konnte, zählt als
Datenwarnung des Laufs (ohne neuen Ursachencode) und beendet ihn nie. Ein
Fehler ohne HTTP-Status beendet den Durchgang.

Kernsätze:

- Nur ein eindeutiges 404 der VM entfernt Einträge, und es entfernt alle
  Einträge dieser VM. Eine gelöschte VM hält keine Provenienz mehr.
- Das Entfernen berührt keine MECM-Regel und meldet nichts. Die Regeln am
  MECM-Gerät einer gelöschten VM bleiben, wie sie sind.
- Gemeldet wird außerhalb der Liste nur ein bestätigtes Add, wie es der Replay
  meldet; der Revisionszaun des Portals entscheidet. Ein `intent`- oder
  `uncertain`-Eintrag wird nie gemeldet (Amendment 3 und 4: Präsenz begründet
  kein Eigentum), ein bestätigtes Remove nicht ohne die Abwesenheitsprüfung des
  Replays.
- Anlegen, Replay und Klärung verwenden dieselbe Journalrevision
  (`Get-VsJournalRevision`). Der Rückfall auf 1 bleibt und ist im Helfer
  begründet: das Journal nimmt nur Revisionen ab 1 an, und das Portal liest eine
  fehlende Revision als 1. Mit dem heutigen Portal greift er nicht.

Präzisierung zu Amendment 9: „404 und 409 bleiben `uncertain`“ gilt weiter für
jedes 404, das nicht eindeutig ist. Offen bleiben Einträge einer gelöschten VM
ohne bestätigtes Add (nur `intent`, `uncertain` oder bestätigtes Remove): sie
werden ohne Meldung ans Portal nicht als gelöscht erkannt. Entschieden ist
(Nutzer 28.11.2026), sie aus der gelesenen MECM-Mitgliedschaft zu klären; das
folgt in einem eigenen Paket.
Unverändert: Wire-Verträge, Ursachenvokabular, Journalschema 1, Zustände,
Bounds, Quarantäne, Instanzsperre, Laufzusammenfassung. Register:
`docs/register/2026-11-28-MECM-A.md`.

## Amendment 9 (26.11.2026): Klärung ungeklärter Journaleinträge (TS1-K5)

Anlass: Befund K12 der Text-Ist-Soll-Prüfung TS1. Kein Code führte einen
Eintrag des Membership-Journals aus `uncertain` heraus. Ein beim Absturz
verbliebener `intent`, ein Eintrag nach geworfenem Cmdlet, ein Eintrag einer
alten Rolloutrevision oder anderen ResourceID und ein Replay mit 404/409
sperrten die VM im Device-Sync dauerhaft, obwohl Doku und Katalog „der nächste
Lauf konvergiert“ zusagten. Aufheben ließ sich das nur durch Handedit der
Journaldatei.

Regel: Klärungskandidat ist jeder Eintrag einer VM, der `intent` oder
`uncertain` ist oder dessen Rolloutrevision oder ResourceID vom aktuellen Lauf
abweicht, auch ein `remote_confirmed`-Rest nach einer 409. Ein bestätigter
Eintrag des aktuellen Rollouts ist kein Kandidat und wird wie bisher replayt.
Vor dem Replay entscheidet `Get-VsJournalClearance` (Common, rein) je Kandidat,
`Clear-VsUncertainJournalEntries` (Device-Sync) liest und entfernt:

| Lage | Ergebnis |
|---|---|
| andere ResourceID, altes Gerät nicht mehr im MECM-Bestand des Scans | geklärt, ohne Lesen (`resource_changed`) |
| Collection existiert nicht mehr (AV-F03) | geklärt, ohne Lesen (`collection_gone`) |
| Mitgliedschaft nicht lesbar | gesperrt, Ursache `membership_query_failed` |
| andere ResourceID, altes Gerät besteht noch und trägt die Regel | gesperrt, Ursache `previous_resource_present` |
| andere ResourceID, altes Gerät ohne die Regel | geklärt (`resource_changed`) |
| Add, Regel fehlt | geklärt (`add_not_applied`) |
| Add, Regel vorhanden | geklärt ohne Eigentum (`add_present_unowned`, WARN) |
| Remove, Regel fehlt | geklärt (`remove_applied_or_gone`) |
| Remove, Regel vorhanden | geklärt (`remove_not_applied`) |

Gelesen wird die exakte CollectionID für die aktuelle ResourceID, bei
abweichender ResourceID für die alte. Alle geklärten Einträge einer VM verlassen
das Journal in einer atomaren Ersetzung; danach plant der Lauf aus Portal
(desired, owned) und Live-Bestand neu und schreibt jede Mutation wieder zuerst
als frischen `intent`. Die Annahme zur abweichenden ResourceID ist im Code
belegt: ohne Bindung sperrt `Resolve-VsDeviceIdentity` ein noch vorhandenes
Vorgängergerät als `previous_resource_present`, bevor der Replay erreicht wird;
für den Restfall eines noch vorhandenen, aber nicht mehr zugeordneten alten
Geräts gilt die vierte Zeile.

Kernsätze:

- Ein Eintrag im Zustand `intent` oder `uncertain` oder mit abweichender
  Revision oder ResourceID wird im nächsten Lauf aus der erfolgreich gelesenen
  Mitgliedschaft geklärt und aus dem Journal genommen.
- Klären begründet weder Eigentum noch Adoption und meldet nichts ans Portal.
  Eigentum entsteht nur durch ein bestätigtes Remote-Ergebnis des aktuellen
  Rollouts. Präsenz begründet weiterhin kein Eigentum (Amendment 3).
- Ein nicht lesbarer Bestand und eine Regel am noch vorhandenen alten Gerät
  halten den Eintrag gesperrt. Eine zeitbasierte Löschung gibt es weiterhin
  nicht.
- Ein Transportfehler beim Replay ist `membership_report_failed`; der Eintrag
  bleibt `remote_confirmed` für den nächsten Replay. 404 und 409 bleiben
  `uncertain` mit `membership_operation_uncertain` und werden im Folgelauf
  geklärt.

Präzisierungen: „weder Adoption noch erneuter Remote-Write“ aus Amendment 3
gilt für den ungeklärten Eintrag selbst; der Klärungslauf plant danach neu und
schreibt nur, was der Plan aus Portal und Live-Bestand ergibt. Die
„dokumentierte manuelle Ownership-Entscheidung“ aus Amendment 4 betrifft nur
noch Quarantäne, ein nicht schreibbares Journal und den Restfall am alten
Gerät. Ein isolierter Remove, der beim Replay nicht als abwesend bestätigt ist,
bleibt `uncertain` (Amendment 4) und wird im Folgelauf geklärt.

Folge: Ein bestätigtes Add, dessen Meldung eine 409 oder ein Revisionswechsel
verwarf, verliert seine Provenienz. Die Regel bleibt in MECM unbeansprucht
(`preserve_manual`); VirtuSphere beansprucht sie nicht und entfernt sie auch
bei einem späteren OS- oder Paketwechsel nicht. Ist die Zuordnung nicht mehr
gewünscht, entfernt der Bediener sie in der MECM-Konsole von Hand, sonst bleibt
sie stehen. Die WARN-Zeile im Device-Sync-Log nennt Operation, Collection und
Revision. Die Übernahme im Portal, die die Entscheidung dieses ADR nennt
(Etappe 9), gibt es heute nicht; vorhanden ist nur die Herkunft
`explicitly_adopted` im Schema, kein Schreiber und keine Anzeige (überholt seit
Amendment 11: Übernahme und Anzeige gibt es im VM-Editor).
Unverändert: Wire-Verträge (`reportMembership`, `reportDeviceCauses`), das
Ursachenvokabular, Journalschema 1, Zustände, Bounds, Quarantäne und
Instanzsperre. Verwaiste Einträge gelöschter VMs räumt dieser Nachtrag nicht ab.
Register: `docs/register/2026-11-26-TS1-K5.md`.

## Amendment 8 (10.11.2026): Wiederholliste statt zurückgehaltenem Stamp, DeployTo-Prüfung, Fehlerrahmen je Paket (AR1)

Ersetzt die Regel, dass ein offener Punkt des Autoimporters den Manifest-Stamp
zurückhält (B7, Amendment 5). Anlass: Audit vom 09.11.2026, Funde F-1, F-3, F-4
und F-16. Elf dauerhaft fehlende `DeployTo`-Collections erzwangen jede Minute
einen Vollscan mit allen MECM-Abfragen je Paket, ein Fehler in einem Paket
brach den ganzen Scan ab und meldete `mecm_unavailable`, obwohl MECM antwortete,
und `DeployTo` wurde weder geprüft noch auf Existenz gelesen.

Der Autoimporter merkt den Stamp nach jedem vollständigen Paketdurchlauf. Jedes
Paket mit offenen Punkten steht mit seinen Ursachen in einer prozessinternen
Wiederholliste und wird allein erneut bearbeitet, wenn sein Termin fällig ist:
vorübergehende Ursachen nach dem Takt, dann mit doppeltem Abstand bis eine
Stunde; Ursachen, die nur eine Änderung in MECM behebt, nach einer Stunde;
Ursachen, die nur eine Dateiänderung behebt, nicht, weil die Dateiänderung
einen Vollscan auslöst. Jeder Lauf meldet alle offenen Punkte der Liste; ein
offener Punkt wird also nicht unsichtbar, auch wenn kein Scan läuft. Behoben
ist er erst, wenn sein Paket ohne Ursache durchläuft.

Jedes Paket hat einen eigenen Fehlerrahmen. Ein MECM-Fehler darin ist der offene
Punkt `package_scan_failed` dieses Pakets, solange der Provider antwortet
(`Get-CMSite`); nur ein Quellzustand (`source_changing`) oder ein Provider, der
nicht mehr antwortet, beendet den Lauf wie bisher. `DeployTo` folgt der Regel
von `ProjectName`/`version` (Zeichenkette ohne Randleerraum und Wildcards) und
wird vor jedem Deployment exakt in MECM gelesen; fehlende, mehrdeutige und auf
die eigene Collection zeigende Ziele haben eigene Ursachen
(`package_deployto_missing`, `package_deployto_ambiguous`,
`package_deployto_invalid`). Lesefehler werden nicht mehr per
`SilentlyContinue` als „kein Deployment“ gelesen.

Unverändert: DP-Zustände bleiben Hinweise (Amendment 7), das Manifest umfasst
weiter die ganze `config.json` (Nutzerentscheid 09.11.2026), Wire-Vertrag,
Summary-Schlüssel und Kategorien bleiben gleich; die neuen Codes nimmt jedes
Portal an, weil `detail` Freitext ist. Common-Vertrag 4, `autoimporter/2.4`.
Register: `docs/register/2026-11-10-AR1.md`.

## Amendment 7 (04.11.2026, Updateauftrag durch Amendment 12 ersetzt): DP-Verteilung nur anfordern und anzeigen (AV2)

Ersetzt die DP-Grenzen aus Amendment 5 und 6 sowie die Verteilwahrheit (B7),
soweit sie Kopiernachweise, DP-Zielmengen und Contentidentitäten verlangen.
Nutzerentscheidung vom 04.11.2026: VirtuSphere und die Serverskripte lesen die
Pakete aus MECM, zeigen sie an und machen sie zuweisbar; die Verteilung an die
Distribution Points ist Sache von MECM.

Der Autoimporter bindet einen Contentauftrag nur noch an das Dateimanifest und
die Application-Identität (ModelName, PackageID). Je neuem Manifest fordert er
höchstens einen von MECM angenommenen Auftrag an: die Erstverteilung an die
DP-Gruppe, wenn MECM noch kein Ziel kennt, sonst `Update-CMDistributionPoint`.
Vor dem Aufruf steht ein Intent; ein nicht bestätigter Aufruf wird nur
wiederholt, wenn MECM ihn nachweislich nicht angenommen hat (Update: die
DT-ContentId ist unverändert; Erstverteilung: kein Ziel sichtbar). Danach liest
er nur das Aggregat von `Get-CMDistributionStatus`. `failed` und
`in_progress` sind Hinweise im Laufdetail, keine offenen Punkte: Sie halten
weder Collection, Deployments, Bereinigung, Dateistand noch Ampel auf. Ruhige
Läufe melden die Hinweise weiter und lesen ihren Stand höchstens alle
30 Minuten neu, ohne Abgleich (AV-R07).

Entfallen sind Kopiernachweise je DP (`LastCopied`), der Vergleich gespeicherter
DP-Zielmengen, DP-Löschzustände und die Bindung an eine ContentId als Sperre.
Ein ersetzter oder entfernter DP, ein von Hand angestoßenes Contentupdate und ein
neu angelegter Deployment Type sperren nichts mehr. Die Bereinigung über
`removeOldVersion` setzt nur einen angenommenen Auftrag für die aktuelle
Identität, eine sichtbar begonnene Verteilung und das geprüfte Deployment
voraus.

Bestehen bleiben: keine Doppelanlage (Anlage nur nach exakter Namenssuche),
Mehrdeutigkeit als Fehler (zwei Applications oder Deployment Types gleichen
Namens, fremder Deployment Type), keine Übernahme einer namensgleich neu
angelegten Application ohne Marker außerhalb von `VirtuSphere_Applications`
(Amendment 1) und keine Auftragsschleife. Eine eigene neu angelegte Application
wird neu gebunden; bei gleichem Manifest ohne Auftrag, wenn MECM sie schon
verteilt, sonst mit genau einer Erstverteilung. Neu angelegt erkennt der
Autoimporter nur an einem gespeicherten Auftrag mit anderer Identität. Ohne
gespeicherten Auftrag verwendet er eine vorhandene namensgleiche Application wie
vor AV2 ohne Eigentumsprüfung weiter; eine solche Prüfung ist nicht Teil dieses
Amendments.

Das Trackingschema 3 liegt unter `HKLM:\SOFTWARE\VirtuSphere\MECM\ContentRequests`.
Der Schema-1/2-Bestand unter `ContentTracking` wird nur gelesen und übernommen
(Manifest und Identität, nie die alte DP-Baseline) und bleibt unverändert, damit
ein Rückweg auf eine ältere Serverversion seinen Stand vorfindet. Der
Common-Vertrag steigt auf 3, der Autoimporter meldet `autoimporter/2.3`. Neuer
Ursachencode `package_content_request_failed` (DP-Gruppe fehlt oder MECM hat den
Auftrag nicht angenommen); `package_content_failed` bezeichnet nur noch einen
gemeldeten DP-Fehler. Plan und Messung:
[AV2-Plan](../audits/2026-11-04-av2-dp-check-relaxation-plan.md).

## Amendment 6 (15.09.2026, DP-Grenzen durch Amendment 7 ersetzt): Retirement wartet nicht auf 100 Prozent der DPs

Der von `removeOldVersion=true` angeforderte automatische Retirement-Plan verwendet dieselbe
Ersatzbereitschaft wie das Deployment: Der Contentauftrag muss bestätigt und an
eine eindeutige Deployment-Type-/Contentidentität gebunden sein, die bekannte
DP-Zielprojektion darf keinen Zielverlust oder Löschzustand enthalten und das
Ersatz-Deployment muss geprüft vorhanden sein. `failed` oder `in_progress` auf
einzelnen oder allen DPs bleibt dabei ein sichtbarer Verteilbefund, blockiert den
Retirement-Plan aber nicht. Ein erfolgreicher DP oder 100 Prozent
Verteilerfolg sind keine Voraussetzung.

Ein noch ungebundener Intent, ein unbestätigter Aufruf, unbekannte
Content-/Zielidentität, Zielverlust und Löschzustände bleiben fail-closed. Der
Plan behält außerdem die unabhängigen Schutzgrenzen: eindeutige numerische
Zielversion, exakte Ownership-Marker, vollständiger Referenzscan, referenzfreie
Kandidaten, erneute Prüfung und identischer Planhash unmittelbar vor der ersten
Löschung. Der Autoimporter erhebt den Plan unmittelbar zweimal und führt ihn nur
bei identischem Hash aus; Deployment, Application und Collection sind explizite
Einheiten in dieser Reihenfolge. Das Retirement-Plan-Schema steigt auf 3;
Schema-1/2-Pläne sind unter der automatischen Semantik ungültig.

## Amendment 5 (15.09.2026, DP-Grenzen durch Amendment 7 ersetzt): Deploymentfreigabe nach bestätigtem Contentauftrag

Auftragsannahme, Deploymentfreigabe und vollständiger Verteilnachweis sind drei
getrennte Grenzen. Sobald `Start-CMContentDistribution` oder
`Update-CMDistributionPoint` erfolgreich zurückgekehrt ist und der Autoimporter
den Auftrag als bestätigt gespeichert hat, zieht er die eigene Collection, das
Required-Deployment und ein konfiguriertes Available-Deployment idempotent nach.
Dafür ist kein bereits erfolgreich kopierter DP erforderlich. Die Zuweisung
bleibt damit auch erhalten, wenn alle DPs vorübergehend offline sind; Geräte
können das Paket anwenden, sobald der ihnen zugeordnete DP den Inhalt anbietet.

Der Verteilnachweis wird dadurch nicht abgeschwächt. `failed` und `in_progress`
bleiben offene Punkte, verhindern den Manifest-Stamp und bleiben im Portal
sichtbar. Vollständig verteilt ist der Stand weiterhin erst nach dem neueren
erfolgreichen Kopiernachweis aller gebundenen Ziele. Eine fehlende DP-Gruppe,
ein nicht bestätigter MECM-Aufruf, unbekannte Application-/Deployment-Type- oder
Contentidentität, eine unvollständige beziehungsweise widersprüchliche
Zielprojektion, Zielverlust und DP-Löschzustände bleiben vor nachgelagerten
Mutationen fail-closed. Der Autoimporter entfernt nur die über
`removeOldVersion=true` angeforderten und vollständig belegten Altobjekte; für
ein unverändertes Manifest stößt er keine blinde Redistribution an.

## Amendment 2 (07.09.2026): schemagetreue Verteilung und konservative Membership-Leser

Der Device-Sync behandelt eine Direct-Membership-Abfrage nun als dreiwertig:
`present`, `absent` oder `unknown`. Ein Providerfehler ist `unknown` und blockiert
alle Membership-Mutationen sowie den Provenienzrückzug der betroffenen VM. Ein
leeres, erfolgreich gelesenes Ergebnis bleibt dagegen `absent`. Collectionnamen
werden ordinal und nur bei eindeutiger Auflösung verwendet; mehrere exakte
Treffer oder derselbe gewünschte Name mit widersprüchlichen Typen blockieren.

Ein Remove übernimmt ID, Namen und Typ aus der autoritativen Provenienzzeile,
nicht aus der typfreien Live-Beobachtung. Der vollständige Add-/Remove-Plan wird
vor dem ersten MECM-Write auf meldbare Namen, IDs und Typen validiert. Der
Transport- und Crashvertrag zwischen MECM-Write und Portal-ACK bleibt davon
unberührt und wird erst mit dem separaten Journal-Amendment aus A04 ersetzt.

`Get-VsContentDistributionState` adressiert den eindeutig gelesenen
Application-Datensatz über `Get-CMDistributionStatus -InputObject`. Es wertet
die tatsächlichen Zähler `Targeted`, `NumberSuccess`, `NumberErrors`,
`NumberInProgress`, `NumberUnknown` und `SourceVersion` aus. Fehlende oder
ungültige Identität beziehungsweise Schemainformation ist `unknown`; nur ein
vollständig klassifizierter, fehlerfreier Stand ist `succeeded`. Die bestehende
Grenze bleibt: diese Abfrage ist ein globales Application-Aggregat und kein
Beweis für eine einzelne DP-Gruppe.

## Amendment 3 (07.09.2026): lokales Membership-Journal

Jede vom Device-Sync beabsichtigte Add-/Remove-Mutation erhält vor dem
MECM-Write einen dauerhaften `intent`-Eintrag. Sein stabiler Schlüssel bindet
VM, Rolloutrevision, ResourceID, CollectionID, Typ und Operation. Erst nach
erfolgreicher Rückkehr des MECM-Cmdlets wechselt er zu `remote_confirmed`.
Dieser Zustand darf idempotent an `reportMembership` replayt werden und wird
erst nach einer 200-Antwort entfernt. Der bestehende Endpoint bleibt dabei
unverändert: Fence und Provenienzwrites sind bereits transaktional, identische
Adds/Removes idempotent.

Ein beim Neustart verbliebener `intent` ist ausdrücklich `uncertain`. Der
aktuelle Live-Bestand beweist nicht, ob genau dieser Prozess die Regel schrieb;
deshalb erfolgen weder Adoption noch erneuter Remote-Write noch ResourceID-
Registrierung. Alte Revisionen, andere ResourceIDs sowie 404/409 beim Replay
werden ebenfalls ungeklärt gehalten. Unlesbare Dateien werden unter eindeutigem
Quarantänenamen erhalten und blockieren den mutierenden Lauf. Kapazitäts- oder
Schreibfehler blockieren vor dem Remote-Write. Ungeklärte Evidenz besitzt keine
zeitbasierte automatische Löschung.

Das versionierte JSON liegt neben den installierten Servermodulen, enthält
keine Secrets und erbt deren geschützte Program-Files-ACL. Eine exklusive,
prozesslang gehaltene Dateisperre verhindert zwei mutierende Device-Sync-
Instanzen. `VirtuSphere-MembershipJournal.ps1` besitzt Schema, Bounds,
Validierung, atomare Ersetzung und Quarantäne; Caller leiten diese Regeln nicht
neu ab.

## Amendment 4 (09.09.2026): dauerhafte Journalgrenze und Wiederherstellung

Vorhandene Quarantänedateien sperren auch weitere Prozessstarts und ein
ersetztes Hauptjournal. Das Journal verwendet explizites, verlustfreies UTF-8;
ungültige Bytes bleiben als ungeklärte Evidenz erhalten. Die Freigabe verlangt
eine dokumentierte manuelle Ownership-Entscheidung, keine zeitbasierte Löschung.

Auditentscheidung D-01 präzisiert verfallene Provenienz: Eine weiterhin
ausdrücklich im Portal gewünschte eigene Membership wird unter aktueller
Rolloutrevision wiederhergestellt. Der pure Plan darf `add` und `stale_owned`
für dasselbe Ziel enthalten, weil beide den Zustand vor dem Apply beschreiben.
Nach einem bestätigten Add unter derselben exakten CollectionID bleibt die
Provenienz erhalten. Eine neue CollectionID unter gleichem Namen ersetzt
dagegen nicht die alte Identität; deren verfallene Provenienz wird separat
zurückgezogen. Ein nicht bestätigtes Add erlaubt keinen solchen Rückzug.
Fremde/manuelle Regeln werden weiterhin weder adoptiert noch entfernt.

Eine externe Entfernung soll dauerhaft gelten, indem die Zuweisung im Portal
ausdrücklich aufgehoben beziehungsweise die Ownership freigegeben wird.
Die Reihenfolge widersprüchlicher Add-/Remove-Berichte ist keine fachliche
Entscheidung über den Portalwunsch. Die bestehenden Revisions-, ResourceID-
und CollectionID-Grenzen bleiben verbindlich.

Beim Replay eines alten bestätigten Add-/Remove-Paars für dieselbe VM,
Rolloutrevision, ResourceID und CollectionID wird das Add gemeldet und nach
dessen ACK das gesamte Paar in
einer atomaren Journalersetzung quittiert. So erzeugt ein Abbruch zwischen
lokalen Löschungen keinen einzelnen veralteten Remove-Eintrag. Ein isolierter
Remove wird nur bei erfolgreich gelesener aktueller Abwesenheit replayt;
`present` oder `unknown` hält ihn dauerhaft als `uncertain` zur Klärung fest.
Live-Präsenz begründet dabei keine Adoption oder neue Ownership.

## Kontext

Der Device-Sync legt Direct-Membership-Regeln an (OS-, Paket-, Missions-
Collections) und war rein additiv. Nichts hielt fest, welche Regeln VirtuSphere
gehören: ein OS-Wechsel A→B ließ die Regel in A stehen (die VM wäre in beiden
Task-Sequence-Collections gelandet), ein abgewähltes Paket blieb zugewiesen,
und ein Entfernen war nie beweisbar sicher, weil es eine von Hand in der
MECM-Konsole angelegte Regel hätte treffen können. Der alte Pester-Vertrag
verbot deshalb jedes Remove; die Übertragen-Aktion versprach im Portaltext
sogar „bestehende Mitgliedschaften werden nie entfernt".

## Entscheidung

- **Provenienz je Regel** (`deploy_vm_mecm_rules`, Migration 0033): vm_id,
  CollectionID, Name, Typ (os|package|mission), Herkunft (`created` |
  `explicitly_adopted`), Akteur, Zeit. Nur created/adopted gilt als
  VirtuSphere-owned. Bestehendes wird **nie still adoptiert**; Adoption ist
  eine ausdrückliche Portal-Aktion mit menschlichem Akteur (Etappe 9), das
  Skript kann sie nicht melden.
- **Der Plan ist eine pure Funktion** über desired (Portalwunsch), owned
  (Provenienz) und present (MECM-Stand): add / preserve / preserve_manual /
  remove / stale_owned / foreign. PHP (`lib/mecm_plan.php`) und PowerShell
  (`Get-VsMembershipPlan`) implementieren die identische Abbildung und laufen
  dieselben Vektoren (`tests/fixtures/mecm-plan-vectors.json`). Die eine
  Sicherheitsregel: **remove enthält nur owned ∧ present ∧ ¬desired**. Eine
  Hand-Regel hat keine Provenienzzeile und ist konstruktionsbedingt
  unantastbar (preserve_manual/foreign werden nie angefasst).
- **OS-Wechsel A→B entfernt die eigene Regel in A und fügt B hinzu; abgewählte
  Pakete werden abgeglichen** (Entscheidung 2). **Ein OS-Wechsel startet keine
  Installation** (Entscheidung 3): die Deployments bleiben Available/PXE,
  installiert wird nur beim separat ausgelösten PXE-Boot.
- **VM-Löschen bleibt rein lokal** (Entscheidung 1): die Provenienz stirbt mit
  der VM (CASCADE), die MECM-Regeln bleiben stehen, es gibt keine
  MECM-Bereinigung und keinen Nachlauf. Die Hilfe sagt das ausdrücklich.
- **Verfallene Provenienz** (Regel von Hand in MECM entfernt) wird gemäß
  Amendment 4 behandelt: Ein weiterhin gewünschtes eigenes Ziel wird
  wiederhergestellt; ein nicht mehr gewünschtes Ziel wird zurückgezogen.
  MECM bleibt die Wahrheit über den aktuellen Live-Bestand.
- **Wire additiv:** `getDeviceList` führt je Gerät `owned_collections`;
  `mecm_updateid.php?action=reportMembership` nimmt die angewandten
  added/removed-Änderungen idempotent und atomar entgegen (404 für unbekannte
  VMs, ganzer Report abgelehnt bei einem fehlerhaften Eintrag). Der Sync
  meldet **vor** der ResourceID, die das Gerät aus der Warteschlange nimmt;
  ein verlorener Report hinterlässt höchstens eine überzählige eigene
  Provenienzzeile, die der nächste Lauf als stale zurückzieht - nie eine
  entfernte Hand-Regel.
- **Preview mit Revision:** Der VM-Editor zeigt vor der Übertragung die
  Portalsicht des Plans (Adds, eigene Removes), und der POST trägt eine
  Assignment-Revision (Hash über desired+owned, reihenfolgeunabhängig). Ändern
  sich die Zuweisungen zwischen Vorschau und Bestätigung, wird abgelehnt.
  Seit AV-R12 (19.10.2026, Nachtrag in ADR-0020) gibt es weder Vorschau noch
  eigenen Übertragungsknopf: Das Speichern einer registrierten VM reiht sie unter
  der Missionssperre ein, wenn der Plan nicht leer ist, und die Speichermeldung
  nennt Adds und Removes. Die Revision bleibt für die Planberechnung.
- **Verteilwahrheit (B7):** `Get-VsContentDistributionState` ist mehrwertig
  (not_started|in_progress|succeeded|failed|unknown), liest `NumberErrors`,
  adressiert per CI_ID, wo das Objekt vorliegt, und nur `succeeded` erlaubt
  dem Autoimporter, den Stamp zu merken. Der Stamp umfasst das
  Vorlagen-install.ps1; der DeployTo-Fehlschlag zählt als offener Punkt.
  Benannte Grenze: eine `failed`-Verteilung wird nicht blind neu angestoßen
  (Redistribution je DP ist ohne MECM-Testumgebung nicht prüfbar); der Punkt
  bleibt sichtbar, bis die Konsole neu verteilt.

## Konsequenzen

- Der Pester-Vertrag „kein Skript entfernt Mitgliedschaften" ist bewusst neu
  geschnitten: drei Skripte bleiben remove-frei, der Device-Sync hat genau
  eine Remove-Stelle, und die muss den Plan-Bucket konsumieren (Positiv-,
  Negativ- und Zero-Match-Pins).
- Zwei neue Ursachen-Codes im geschlossenen Vokabular für die Reconciliation
  (`collection_remove_failed`, `membership_report_failed`) und zwei für die
  Verteilwahrheit (`package_content_in_progress`, `package_content_unknown`).
- B11-Rest und B12 sind Teil der Etappe: der Statusverlauf hat Leser und
  Retention (Migration 0032), Update-Hinweis und Relink teilen die
  Versionswahl (`catalog_pick_highest_version`). Seit AV-R08 (ADR-0020,
  Nachtrag 2026-10-15) gilt der Relink nur noch für Vorlagen-VMs.
- Das MECM-Hardware-Gate bleibt ausdrücklich offen: OS-Wechsel A→B mit
  überlebender Hand-Regel, wiederholter Device-Sync idempotent, Verteilung
  erfolgreich/in Arbeit/fehlgeschlagen korrekt gemeldet (Air-Gap-Checkliste).

## Amendment 1 (2026-09-07, durch Amendment 6 ersetzt): kein namensbasierter Autoimporter-Cleanup

Diese frühere Entscheidung ist für die Autorisierungsfrage ersetzt:
`removeOldVersion=true` ist jetzt die ausdrückliche Löschanforderung. Unverändert
gültig bleibt, dass ein Name oder Paketordner allein weder Eigentum noch
Ersatzbereitschaft beweist. Der Autoimporter benötigt einen unmittelbar vor der
Ausführung erneut validierten Plan mit stabilen IDs, Ownership, vollständigen
Referenzabfragen und Ersatznachweis. Portal-Retirement und MECM-Löschung bleiben
getrennte Vorgänge.

## Amendment 4 (2026-09-07): versionierter, revalidierter Bereinigungsplan

Die Bereinigungsplanung liest zuerst alle Paketquellen und gruppiert sie mit
ordinalem Produktnamen. Für Löschentscheidungen gilt absichtlich eine engere
Versionssprache als im Portal: nur kanonische, nichtnegative, punktgetrennte
Dezimalfolgen werden segmentweise geordnet. Dadurch gilt `1.10 > 1.9` und
`10 > 2`, ohne Integerüberlauf. Freie, doppelte oder nicht interpretierbare
Versionen blockieren. Das Portal darf solche Altwerte weiterhin über seine
breitere `version_compare`-Semantik anzeigen; Anzeige und destruktive Freigabe
haben nicht dieselbe Fachbedeutung.

Neue Autoimporter-Applications und -Collections tragen je einen exakten,
versionierten Ownership-Marker. Ein Name, ein Ordner oder ein Altbestand ohne
Marker wird niemals nachträglich als Eigentum angenommen. Weiterhin in der
Quelle liegende Versionen und vorhandene höhere Versionen bleiben erhalten.
`Get-VsPackageRetirementPlan` verlangt für den eindeutigen Ersatz genau einen
Deployment Type, einen bestätigten und gebundenen Contentauftrag, sichere
Zielevidenz und ein geprüftes Deployment, aber keinen vollständigen
DP-Verteilerfolg. Kandidaten brauchen stabile CI- bzw.
Collection-IDs, den passenden Marker und dürfen keine Referenz besitzen.

Der Plan besitzt einen SHA-256-Fingerabdruck über seine kanonische Form und
führt alte Application-Deployments vor Applications und Collections.
`Invoke-VsPackageRetirementPlan` akzeptiert nur einen unmittelbar erneut
erhobenen Plan mit identischem Fingerabdruck und bricht beim ersten
Einzelfehler mit einem expliziten Ergebnis ab. Der Autoimporter ruft diesen
Executor automatisch auf, wenn mindestens eine Paketquelle des Produkts
`removeOldVersion=true` verlangt und der eindeutige höchste Quellstand als
Ersatz belegt ist. Portal-Retirement löst diesen MECM-Vorgang nicht aus.
