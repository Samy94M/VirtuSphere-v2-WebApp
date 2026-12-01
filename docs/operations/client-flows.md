# Clientabläufe

Auf einer frisch installierten Windows-VM laufen zwei Arten VirtuSphere-Code, beide als MECM-Anwendungen: die vier Clientanwendungen, die die VM ans Portal anbinden, umbenennen, ihre Datenträger bereitstellen und ihr Netz setzen, und der Paketwrapper `install.ps1`, der jedes Softwarepaket ausführt und seinen Lauf über den Paketreporter meldet. Die Skripte liegen unter `Powershell-MECM/clients/` und `Powershell-MECM/Package_Vorlage/`. Was das Portal mit den Meldungen tut, zeigen die [Abläufe der Machine-API](machine-api-flows.md); wie eine VM dadurch ihre Phase wechselt, steht im [Lebenszyklus einer VM](vm-lifecycle.md). Einstieg: [Abläufe](flows.md).

Die Diagramme beschreiben den Code im Repository. Welcher Stand an einem Standort ausgerollt ist, entscheidet der Core-/Reporter-Cutover in der [MECM-Integration](mecm-integration.md); bis dahin kann dort noch der alte Graph laufen, in der Reihenfolge getinfo, hostname, staticip, disks; der neue Graph ist nicht ausgerollt. Wer Reihenfolge, Erkennung oder Meldungen eines Skripts ändert, zieht dieses Dokument im selben Commit nach; `VirtuSphere.ClientFlowsDoc.Tests.ps1` leitet Anwendungen, Abhängigkeiten, Erkennungswerte und Phasen aus dem Code ab.

## Anwendungen und Reihenfolge

Die vier Clientanwendungen stehen als Datentabelle in `Get-VsClientAppSpecs` (`Powershell-MECM/mecm/VirtuSphere-ClientPackaging.ps1`). MECM führt sie über Anwendungsabhängigkeiten in dieser Reihenfolge aus; nur `client_staticip` wird verteilt, die drei anderen sind seine Abhängigkeiten. Eine Anwendung gilt als installiert, wenn ihr Erkennungswert in `HKLM` steht; das Skript schreibt ihn selbst und nur bei Erfolg.

```mermaid
flowchart TD
    client_getInfos["client_getInfos"] --> client_hostname["client_hostname"]
    client_hostname --> client_VMDisksOnline["client_VMDisksOnline"]
    client_VMDisksOnline --> client_staticip["client_staticip"]
    classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
    class client_getInfos,client_hostname,client_VMDisksOnline,client_staticip step;
```

| Anwendung | Rolle | Hängt ab von | Erkennung (Schlüssel, Wert, Inhalt) |
|---|---|---|---|
| `client_getInfos` | `internal_dependency` | – | `SOFTWARE\VirtuSphere`, `SetupState` = `complete` |
| `client_hostname` | `internal_dependency` | `client_getInfos` | `SOFTWARE\VirtuSphere\HostnameUpdate`, `Status` = `Erfolgreich` oder `Uebersprungen` |
| `client_VMDisksOnline` | `internal_dependency` | `client_hostname` | `SOFTWARE\VirtuSphere\VMDiskManagement`, `VMDisksOnlineStatus` = `Success` |
| `client_staticip` | `deployable_entry` | `client_VMDisksOnline` | `SOFTWARE\VirtuSphere\staticip`, `installed` = `1` |

Alle vier laufen höchstens 15 Minuten und melden MECM 0 als Erfolg, 1641 und 3010 als Erfolg mit Neustart; jeder andere Code ist ein Fehlschlag, den MECM wiederholt. Von den Skripten liefert nur `client_hostname` 1641, die übrigen enden mit 0 oder 1.

## client_getInfos

Bindet die VM ans Portal: liest die Adresse des Portals aus `bootstrap.json`, holt die Daten der VM über ihre MAC-Adresse und veröffentlicht sie als Registrysatz, den die Folgephasen und der Paketreporter lesen. Erst der bestätigte Client-Ready-ACK macht die Anwendung „installiert“.

```mermaid
flowchart TD
    boot{"bootstrap.json gültig und Registrysatz leer (wird geschrieben) oder gleich?"} -->|nein| silent["Exit 1 ohne Phasenmeldung, Grund im Clientlog"]
    boot -->|ja| clear["SetupState entfernen"]
    clear --> api{"Portal-Health in bis zu drei Versuchen erreicht?"}
    api -->|nein| silent
    api -->|ja| mac{"getDeviceInfos kennt eine MAC dieser VM? (auch eine 403-Abweisung der IP-Freigabe endet hier)"}
    mac -->|nein| silent
    mac -->|ja| check{"Antwort vollständig: Namen, Revision, Generationen, 1 bis 16 eindeutige Netzwerkkarten?"}
    check -->|nein| failed_schema["getinfo failed, Exit 1"]
    check -->|ja| publish["Registrysatz vorbereiten, nachlesen, als ActiveSnapshot veröffentlichen"]
    publish --> ack{"mecm_client_ack.php bestätigt?"}
    ack -->|nein oder Fehler| failed_ack["SetupState entfernen, getinfo failed, Exit 1; MECM wiederholt"]
    ack -->|ja| done["SetupState = complete, alte Sätze löschen, getinfo finished, Exit 0"]
    classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
    classDef decision fill:#fff7ed,stroke:#9a3412,color:#0f172a;
    classDef blocked fill:#fef2f2,stroke:#b91c1c,color:#0f172a;
    class clear,publish,done step;
    class boot,api,mac,check,ack decision;
    class silent,failed_schema,failed_ack blocked;
```

`Initialize-VsClientBootstrap` schreibt die Portaladresse nur, wenn der Registrysatz noch leer ist, und unter einer maschinenweiten Sperre; ein gleicher Satz bleibt, ein abweichender, halber oder ungültiger blockiert ohne Mischung und ohne DNS- oder IP-Ersatz. `Resolve-VsApi` prüft genau eine Adresse und nimmt nur eine Antwort im Health-Schema des Portals an. Jede MAC wird bis zu dreimal abgefragt, mit zehn Sekunden Pause nach einem Fehler. Bevor die VM bekannt ist, gibt es keine MAC, unter der eine Phasenmeldung ankäme; die ersten drei Abbrüche stehen deshalb nur im Clientlog. Der ACK (`Confirm-VsClientReady`) ist die einzige verbindliche Meldung der Kette; er kann beim Portal angekommen sein, obwohl seine Antwort verloren ging, und der Wiederholungslauf trifft dann auf den Duplikatzweig des Portals.

## client_hostname

Benennt Windows nach dem eingefrorenen Rollout-Hostnamen um.

```mermaid
flowchart TD
    domain{"Computer in einer Domäne?"} -->|ja| skipped["Erkennung Uebersprungen, Exit 0, keine Meldung"]
    domain -->|nein| wait{"vm_hostname binnen 60 s im veröffentlichten Satz?"}
    wait -->|nein| stop_wait["Exit 1, keine Erkennung, keine Meldung"]
    wait -->|ja| clean{"Nach Bereinigung auf a-z, A-Z, 0-9 und Bindestrich, höchstens 15 Zeichen, noch ein Name übrig?"}
    clean -->|nein| failed_empty["Erkennung Fehler, hostname failed, Exit 1"]
    clean -->|ja| same{"Heißt Windows schon so?"}
    same -->|ja| already["Erkennung Erfolgreich, hostname finished, Exit 0"]
    same -->|nein| rename["hostname started, umbenennen, Erkennung Erfolgreich, hostname finished"]
    rename --> reboot["Neustart in 60 s einplanen, Exit 1641"]
    rename -.->|Fehler beim Umbenennen| failed_rename["hostname failed, Exit 1; die alte Erkennung bleibt"]
    classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
    classDef decision fill:#fff7ed,stroke:#9a3412,color:#0f172a;
    classDef blocked fill:#fef2f2,stroke:#b91c1c,color:#0f172a;
    class skipped,already,rename,reboot step;
    class domain,wait,clean,same decision;
    class stop_wait,failed_empty,failed_rename blocked;
```

`Set-MecmDetection` schreibt den Erkennungswert. `Uebersprungen` ist ein zweiter Erfolgswert, damit ein Domänencomputer nicht endlos wiederholt wird. Ein Name, den die Bereinigung verändert hat, wird mit Hinweis im Detail verwendet und ist kein Fehler. Die Meldung `finished` geht vor dem Neustart ab; ob sie ankommt, entscheidet das Netz.

## client_VMDisksOnline

Bringt zusätzliche Datenträger online und richtet leere ein. Trägt der Systemdatenträger im Portal einen eigenen Namen, erhält das Windows-Laufwerk ihn als Bezeichnung (DN2). Ohne zusätzliche Datenträger und ohne eigenen Systemnamen ist nichts zu tun, und auch das ist ein Erfolg.

```mermaid
flowchart TD
    lock{"Sperre des Datenträgerlaufs frei?"} -->|nein| failed_lock["disks failed, Exit 1"]
    lock -->|ja| running["disks started, Status Running"]
    running --> blockers{"Ein Datenträger unsicher: Boot oder System, Cluster, Größe 0, unbekannter online stehender RAW-Datenträger, ohne stabile Identität, mehrdeutig, oder ein offenes Journal passt nicht?"}
    blockers -->|ja| failed_block["Status Error, disks failed, Exit 1; nichts formatiert"]
    blockers -->|nein| resume["Offene eigene Vorgänge mit der Bezeichnung aus ihrem Journal fortsetzen"]
    resume --> label["Neuer leerer Offline-Datenträger: Bezeichnung bestimmen. Einmal je Lauf SCSI-Adressen und die Liste der Datenträger aus getDeviceInfos lesen; Portalname bei passendem SCSI-Target und passender Größe, sonst VM_Disk_n mit Grund"]
    label --> offline["Schreibschutz der SAN-Richtlinie aufheben. Offline und leer: Vorgang mit der Bezeichnung im Journal anlegen, online, GPT, Partition, NTFS. Offline mit Daten: nur online schalten, nie umbenennen"]
    offline --> sys_marker{"Windows-Laufwerk: für diese Rollout-Revision schon benannt?"}
    sys_marker -->|ja| sys_kept["system=kept; Bezeichnung bleibt, auch eine von Hand geänderte"]
    sys_marker -->|nein| sys_portal{"Liste der Datenträger aus getDeviceInfos (aus dem Lauf oder neu gelesen): Position 0 mit label_custom wahr?"}
    sys_portal -->|"label_custom falsch"| sys_kept
    sys_portal -->|"Feld fehlt oder Portal unklar"| sys_skip["system=skip:Grund, WARN; Bezeichnung der Task Sequence bleibt"]
    sys_portal -->|ja| sys_target{"Volume auf SystemDrive mit Boot-Partition der einen Bootplatte, NTFS, Bootplatte auf SCSI-Target 0, Label gültig?"}
    sys_target -->|nein| sys_skip
    sys_target -->|ja| sys_set["Bezeichnung lesen; nur bei Abweichung setzen und nachlesen; Rollout-Revision am Statusschlüssel merken. Größenabweichung nur WARN"]
    sys_set -->|gesetzt| sys_renamed["system=renamed"]
    sys_set -->|schon gleich| sys_kept
    sys_set -.->|Fehler| sys_skip
    sys_kept --> success["Status Success mit Zählern und system-Token, bei neuen Datenträgern named und default mit Gründen, disks finished, Exit 0"]
    sys_renamed --> success
    sys_skip --> success
    offline -.->|Fehler| failed_run["Status Error, disks failed, Exit 1; ein abgebrochener Lauf hinterlässt Error statt Running"]
    classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
    classDef decision fill:#fff7ed,stroke:#9a3412,color:#0f172a;
    classDef blocked fill:#fef2f2,stroke:#b91c1c,color:#0f172a;
    class running,resume,label,offline,sys_kept,sys_set,sys_renamed,sys_skip,success step;
    class lock,blockers,sys_marker,sys_portal,sys_target decision;
    class failed_lock,failed_block,failed_run blocked;
```

Jeder Vorgang an einem leeren Datenträger steht vorher in einem Journal unter `SOFTWARE\VirtuSphere\VMDiskManagement\Operations` und durchläuft die Schritte `intent`, `online`, `initialized`, `partitioned`, `formatted`, `complete`; nach jedem Schritt wird der Ist-Zustand zurückgelesen (`Invoke-OwnedRawDiskOperation`). Ein abgebrochener Lauf setzt beim nächsten Versuch an derselben Stelle fort. Ein Datenträger mit Daten wird nie formatiert, ein schon online stehender leerer ohne eigenes Journal ebenfalls nicht.

**Bezeichnung eines neuen Datenträgers (DN1).** Ein neuer leerer Datenträger für Daten bekommt den Namen, den er im VM-Editor trägt, als Laufwerksbezeichnung. Das Playbook zum Anlegen legt alle Datenträger an einem SCSI-Controller an, den Datenträger an Listenposition p auf Unit p (Unit 7 gehört dem Controller, ab Position 7 also p+1; ab Position 15 gibt es keine Unit und damit keinen Namen). `getDeviceInfos` liefert dazu je Datenträger im Portal `scsi_unit`, `size_gb` und die schon bereinigte `volume_label` (`lib/vm_disk_layout.php`). Das Skript fragt mit MAC-Adresse und Rollout-Revision des veröffentlichten Satzes und nimmt den Namen nur, wenn alle Datenträger an einem Controller mit LUN 0 hängen, die Bootplatte auf Target 0 liegt, das `SCSITargetId` des Datenträgers genau einem Datenträger im Portal entspricht und dessen Größe aufs Byte passt. Sonst bleibt `VM_Disk_<Nummer>`, und das Log, `LastResult` und das Detail der Meldung `finished` nennen den Grund: `rollout_mismatch`, `portal_unreachable`, `portal_without_disk_names`, `disk_list_invalid`, `scsi_layout_unknown`, `no_portal_disk`, `size_mismatch`, `no_usable_name` oder `label_invalid`. Die Phase bleibt erfolgreich. Die Bezeichnung steht ab dem Schritt `intent` im Journal; eine Wiederaufnahme fragt das Portal nicht erneut. Ein schon eingerichteter Datenträger für Daten wird nie umbenannt. Weicht die Bezeichnung vom Namen ab (gekürzt, Zeichen ersetzt, leeres Feld mit Vorgabenamen oder kein verwendbares Zeichen), zeigt der VM-Editor sie direkt am Namensfeld des Datenträgers.

**Bezeichnung des Windows-Laufwerks (DN2).** Trägt der Systemdatenträger (erster Datenträger im VM-Editor) einen eigenen Namen, setzt das Skript ihn nach den Datenträgern für Daten als Bezeichnung des Windows-Laufwerks, auch auf einer VM ohne zusätzlichen Datenträger. Ein leeres Feld lässt die Bezeichnung der Task Sequence stehen; der Editor zeigt dafür nur den Platzhalter „Windows“. Die Altvorgabe „System“ und Vorgabenamen wie „Disk 2“ zählen am Systemdatenträger als leer. `getDeviceInfos` kennzeichnet einen eigenen Namen mit `label_custom`; fehlt das Feld (älteres Portal), benennt der Client nie um.

Ziel ist nur das Volume auf `%SystemDrive%`, dessen Partition die Boot-Partition der einen Bootplatte ist; die Bootplatte muss auf SCSI-Target 0 liegen. Eine EFI-, System-Reserved- oder Recovery-Partition trifft der Block nie, und er formatiert und partitioniert nicht. Die Bezeichnung wird gelesen, nur bei Abweichung gesetzt und nachgelesen; danach steht die Rollout-Revision als `SystemVolumeLabelRevision` unter `SOFTWARE\VirtuSphere\VMDiskManagement`. Ein Wiederlauf derselben Revision fasst das Laufwerk nicht mehr an, auch nicht nach einer Änderung von Hand; eine Neuinstallation (neue Revision) benennt es wieder. Eine Portalgröße, die nach dem Anlegen geändert wurde, ist nur eine Warnung.

Das Ergebnis steht als `system=renamed`, `system=kept` oder `system=skip:<Grund>` im Detail der Meldung `finished` und in `LastResult`; Gründe sind `portal_without_system_label`, `no_portal_disk`, `scsi_layout_unknown`, `system_volume_unknown`, `system_label_failed` sowie die Gründe der Portalabfrage und Labelprüfung oben. Ein Fehlschlag ist eine Warnung, die Phase bleibt erfolgreich. Ohne Arbeit an Datenträgern und ohne Umbenennung des Windows-Laufwerks lautet das Detail `optional: no disk work required system=<Ergebnis>`; hat nur das Windows-Laufwerk einen neuen Namen bekommen, lautet es `resumed=0 new=0 existing=0 system=renamed`.

Das gilt nur für Windows-Gäste; andere Gäste führen den Client nicht aus. Dafür spiegelt `portal/assets/vm-disk-label.js` die Regel aus `lib/vm_disk_layout.php`; beide prüfen dieselben Testvektoren (`Docker/WebAPI/tests/fixtures/disk-label-vectors.json`), also auch Emoji an der Grenze von 32 UTF-16-Zeichen.

## client_staticip

Setzt die Netzwerkkarten nach dem veröffentlichten Satz: statische Adresse oder DHCP, Name der Karte nach der Portgruppe.

```mermaid
flowchart TD
    snapshot{"Veröffentlichter Satz mit Netzwerkkarten vorhanden?"} -->|nein| stop_snapshot["installed = 0, Exit 1, keine Meldung"]
    snapshot -->|ja| plan["Plan aus Soll und vorhandenen Karten, ohne Änderung"]
    plan --> started["staticip started, vor jeder Netzänderung"]
    started --> valid{"Plan gültig: jede Soll-MAC genau einmal, Adressen, Maske, Gateway, DNS, Karte aktiv, höchstens ein Gateway?"}
    valid -->|nein| failed_plan["installed = 0, staticip failed, Exit 1; nichts geändert"]
    valid -->|ja| apply["Je Karte anwenden: umbenennen, statisch oder DHCP, nachprüfen; bei Fehler nur diese Karte zurückrollen und weiter"]
    apply --> all{"Alle Karten angewendet, keine gescheitert?"}
    all -->|ja| ok["installed = 1, staticip finished, Exit 0"]
    all -->|nein| failed_partial["installed = 0, staticip failed, Exit 1"]
    classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
    classDef decision fill:#fff7ed,stroke:#9a3412,color:#0f172a;
    classDef blocked fill:#fef2f2,stroke:#b91c1c,color:#0f172a;
    class plan,started,apply,ok step;
    class snapshot,valid,all decision;
    class stop_snapshot,failed_plan,failed_partial blocked;
```

`New-VsClientNetworkPlan` prüft alles, bevor eine Karte angefasst wird. Was das Skript selbst gesetzt hat, merkt es je MAC unter `SOFTWARE\VirtuSphere\staticip\Managed` und entfernt beim nächsten Lauf nur diese eigenen Adressen und Routen. Bei einer statischen Karte lässt ein leeres DNS-Soll die vorhandenen Server stehen; eine Karte im Modus DHCP erhält ihre DNS-Server immer vom DHCP-Server zurück. Die neue Adresse kann die Verbindung zum Portal trennen; `started` geht deshalb vor der Umstellung ab, `finished` ist ein Versuch. Die vNIC wechselt keine ESXi-Portgruppe.

## Phasenmeldungen

Die Clientanwendungen melden ihren Stand mit `Send-VsPhase` an `mecm_report.php?action=reportPhase`: eine Phase, ein Ereignis `started`, `finished` oder `failed`, ein kurzes Detail. Jede Meldung ist ein einzelner Versuch mit fünf Sekunden Frist; scheitert sie, steht das im Clientlog und das Skript läuft weiter. Ohne MAC aus dem veröffentlichten Satz oder einer aktiven Karte (`Get-VsReportMac`) wird nichts gemeldet. Die Meldungen sind Anzeige, kein Beleg; verbindlich ist allein der Client-Ready-ACK.

| Phase | Skript | `started` | `finished` | `failed` |
|---|---|---|---|---|
| `getinfo` | `client_getInfos` | nach dem MAC-Treffer | nach dem ACK | ungültige Antwort, Schreib- oder ACK-Fehler |
| `hostname` | `client_hostname` | nur vor einem Umbenennen | Name schon richtig oder umbenannt, vor dem Neustart | leerer Name nach Bereinigung, Fehler |
| `disks` | `client_VMDisksOnline` | nach der Sperre | Erfolg, auch ohne Arbeit | Sperre belegt, unsicherer Datenträger, Fehler |
| `staticip` | `client_staticip` | vor der Netzänderung | alle Karten angewendet | ungültiger Plan, eine Karte gescheitert |

## Clientlog

MECM-Serverskripte und Clientanwendungen schreiben denselben Logvertrag (`mecm/VirtuSphere-Logging.ps1`, `clients/VirtuSphere-Client-Logging.ps1`): Tagesdateien `yyyy-MM-dd_<komponente>.log` mit sechs Feldern, getrennt durch ` | `: ISO-8601-Zeit, Level, Komponente, Kontext, Nachricht, Korrelations-ID. Ablage und Aufbewahrung stehen in der [Installationsanleitung](../INSTALLATION-ANLEITUNG.md). Eine Nachricht ist auf 3072 Byte, die ganze Zeile auf 4096 Byte begrenzt; gekürzt wird an einer Zeichengrenze, Unicode bleibt vollständig. Terminalsequenzen werden vor der Schwärzung entfernt, damit sie einen bekannten benannten Secret-Schlüssel nicht aufteilen können. Unbeschriftete Geheimnisse in freiem Text erkennt die Schwärzung nicht zuverlässig.

Die Korrelations-ID entsteht einmal je Prozesslauf und geht als reiner Diagnoseheader an das Portal; sie authentisiert nichts. Ist das lokale Dateilog gestört, läuft die Aufgabe weiter und warnt je Störung einmal lokal und einmal bei Erholung; daraus entstehen weder Lebenszeichen noch Audit-Einträge.

## Paketwrapper

`install.ps1` ist der Einstieg jedes Softwarepakets. Er führt die Teilskripte unter `powershell\` in Namensreihenfolge aus, merkt sich je Skript den Hash seines letzten Erfolgs und setzt den Erkennungswert des Pakets nur, wenn alle Teilskripte durchliefen. Gesteuert wird er von `config.json`: `ProjectName` und `version` bilden den Registrypfad `Software\VirtuSphere\Packages\<ProjectName>-<version>`, `ErrorAction` (`Stop` oder `Continue`) entscheidet über den Abbruch nach einem Fehler, `InstallationBehaviorType` `InstallForUser` legt Registry und Logs beim Benutzer statt beim System ab. Ein leerer `InstallationBehaviorType` heißt `InstallForSystem`; ein anderer Wert bricht wie im Autoimporter ab, bevor Registry, Log oder ein Teilskript etwas tun.

```mermaid
flowchart TD
    config{"config.json lesbar, ProjectName, version, ErrorAction und InstallationBehaviorType gültig?"} -->|nein| stop_config["Exit 1 vor jedem Teilskript, ohne Bericht"]
    config -->|ja| scripts{"Teilskripte vorhanden?"}
    scripts -->|nein| failed_empty["Bericht failed, Exit 1"]
    scripts -->|ja| hash{"Hash des nächsten Skripts gleich seinem letzten Erfolg?"}
    hash -->|ja, überspringen| more{"Weitere Skripte?"}
    hash -->|nein| run["Erkennungswert Version entfernen, Skript als eigenen Prozess starten, Ergebnis mit Hash speichern"]
    run --> rc{"Exitcode?"}
    rc -->|0, 1707 oder 3010| more
    rc -->|anderer, ErrorAction Continue| more
    rc -->|anderer, ErrorAction Stop| failed_stop["Bericht failed, Exit 1"]
    rc -->|1641| restart["Schleife endet ohne Erkennungswert: Exit 1641, nach einem früheren Fehler Exit 1; die restlichen Skripte folgen im nächsten Lauf"]
    more -->|ja| hash
    more -->|nein| final["Ohne Fehler Version schreiben; Exit 1 nach einem Fehler, sonst 3010 bei Neustartwunsch, sonst 0"]
    classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
    classDef decision fill:#fff7ed,stroke:#9a3412,color:#0f172a;
    classDef blocked fill:#fef2f2,stroke:#b91c1c,color:#0f172a;
    class run,restart,final step;
    class config,scripts,hash,more,rc decision;
    class stop_config,failed_empty,failed_stop blocked;
```

Der Wrapper entfernt den Erkennungswert vor jedem Teilskript, das wirklich läuft; scheitert das Entfernen oder das Speichern des Ergebnisses, endet er mit Exit 1. Ein übersprungenes Skript fordert einen früheren Neustart nicht erneut an. Bei mehreren Ergebnissen gilt die Rangfolge Fehler vor 1641 vor 3010 vor 0, damit ein gescheitertes Paket nicht als „bitte neu starten“ erscheint. Die Logwurzel ist `%ProgramData%\VirtuSphere\Logs`, bei `InstallForUser` `%LOCALAPPDATA%\VirtuSphere\Logs`; die Gesamtlogs des Wrappers liegen darunter in `PackageWrapper\<Paketkennung>`, bei Systeminstallationen mit geschützter ACL (SYSTEM und Administratoren). Eine unsichere Logwurzel schaltet nur diese Wrapper-Logs ab. `DeployTo`, `generateOwnDeviceColletion` und `removeOldVersion` liest der Autoimporter, nicht der Wrapper.

## Paketreporter

Der Paketreporter meldet einen Paketlauf als Diagnose an `mecm_report.php?action=reportPackageRun`: ein Ereignis `started`, eines je Teilskript und eines zum Abschluss. Er ändert nie das Ergebnis der Installation; sein aktives Zeitbudget beträgt zehn Sekunden je Lauf, und eine Überschreitung steht im Reporting-Log. Ohne vollständigen Reporter-Satz in der Paketvorlage (Altvorlage bis zum Cutover) meldet der Wrapper nichts, der Grund `bundle_unavailable` gilt, und die Installation läuft unverändert.

```mermaid
flowchart TD
    start["Wrapper startet den Reporter (Start-VsPackageReporterForRun)"] --> bundle{"Reporterdateien gegen Manifest und Hash geprüft?"}
    bundle -->|nein| off["Bericht für diesen Lauf aus, Grund im Reporting-Log; Installation läuft weiter"]
    bundle -->|ja| host{"Reporterprozess binnen Frist bereit?"}
    host -->|nein| off
    host -->|ja| identity{"Veröffentlichter Clientsatz mit Identität und Portaladresse vorhanden?"}
    identity -->|nein| off
    identity -->|ja| send["Ereignisse started, je Teilskript, completed über eine benannte Pipe an den Reporterprozess"]
    send --> http{"Antwort 200 mit genau der erwarteten Bestätigung?"}
    http -->|ja| confirmed["Bestätigt oder als Duplikat bestätigt"]
    http -->|nein, 429 oder 503 mit Retry-After| back["Bis zur genannten Zeit nichts senden; nicht gesendete Ereignisse der Teilskripte (auch nach erschöpftem Zeitbudget) zählt payload_omitted_count im Abschluss"]
    http -->|nein, sonst| lost["Nicht bestätigt; Grund im Reporting-Log (report_attempt), zählt nicht in payload_omitted_count"]
    classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
    classDef decision fill:#fff7ed,stroke:#9a3412,color:#0f172a;
    classDef blocked fill:#fef2f2,stroke:#b91c1c,color:#0f172a;
    class start,send,confirmed step;
    class bundle,host,identity,http decision;
    class off,back,lost blocked;
```

Der Reporter besteht aus einer reinen Bibliothek ohne Ein- und Ausgabe (`VirtuSphere-Package-Reporter.ps1`), die die Ereignisse baut und Antworten prüft (`Resolve-VsPackageReportAcknowledgement`), und einem eigenen Prozess (`VirtuSphere-Package-ReporterHost.ps1`, `Start-VsPackageReportPipeWorker`), der sendet (`Invoke-VsPackageReportHttp`). Jedes Ereignis hat genau einen Versuch mit höchstens zwei Sekunden Frist; es gibt keine Wiederholung und keine Pause. Gesendet wird ohne Weiterleitung, Proxy und Anmeldedaten; bei HTTPS mit hinterlegtem Fingerabdruck gilt nur dieses Zertifikat. Den Lauf ordnet das Portal über die MACs und die Generationen des veröffentlichten Satzes genau einer VM zu; was es prüft und speichert, steht im [Berichtskanal](machine-api-flows.md#berichtskanal).
