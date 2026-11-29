# Bereitstellungskette

Dieses Runbook beschreibt jeden Sprung einer vollständigen Bereitstellung: Wer löst ihn aus, welcher Beleg bleibt zurück, wie kommt das Ergebnis zurück und welche Fehler sind zuerst zu erwarten. Eine gemeinsame Korrelations-ID verbindet Portal-Anfrage, Auftrag, Dienst-, Maschinen- und Auditzeilen.

## Kette im Überblick

| Sprung | Auslöser | Belastbarer Beleg | Rückkanal | Häufigste Fehler |
|---|---|---|---|---|
| Portal → Datenbank-Warteschlange | Administrator reiht einen Auftrag ein | Auftrag erscheint mit Modus, Mission, Zeitpunkt und Status `queued` | Portal liest denselben Datensatz | Fehlende Zugangsdaten/API-Basis-URL, unvollständige Mission, Identitätskonflikt, bereits aktiver Missionsauftrag |
| Warteschlange → Bereitstellungsdienst | Bereitstellungsdienst beansprucht den nächsten fälligen Auftrag per Ownership-CAS | Status `running`, Worker-ID, Lock und Lebenszeichen; `started_at` einmalig beim ersten Claim (K18); Auftragsprotokoll beginnt, bei einem geplanten Auftrag ab der Verspätungsschwelle mit der Verspätung in der Claim-Zeile | Bereitstellungsdienst schreibt Lebenszeichen, Protokoll und Endstatus in die Datenbank | Bereitstellungsdienst ungesund, geplanter Zeitpunkt nicht erreicht, verlorener Besitz, verwaister Auftrag |
| Bereitstellungsdienst → Ansible-Host | Bereitstellungsdienst erzeugt Inventar/Variablen, überträgt sie per SFTP und startet per SSH | Auftragsprotokoll nennt Vorprüfung, Schrittmarker, typisierte Budget-/SFTP-Ursache und Remote-Ausgabe | SSH-Exitcode je Playbook-Schritt und gestreamte, vereinigte Ansible-Ausgabe | DNS/Port, SSH-Authentisierung, fehlende Toolchain, SFTP-Subsystem/Rechte, VirtuSphere-Zeitbudget, falsche Portal-API-Basis-URL |
| Ansible-Host → ESXi | Playbook ruft `community.vmware` mit Zugang, Trust-Modus und VM-Identität auf | Schrittmarker sowie Ansible-Taskergebnis; vor Mutationen Name+Instance-UUID | Modulresultat zurück an Ansible/Bereitstellungsdienst | Zertifikat/CA, Berechtigung oder Lizenz, Datacenter/Datastore, fremde namensgleiche VM |
| ESXi/Ansible → MAC-Übernahme | Export-Schritt sammelt MOID, Instance-UUID und MAC-Adressen | Auftragsprotokoll zeigt Uploadversuch und API-Antwort | `db_importMAC.php` schreibt nur zum passenden `mission_id`/`job_id` und laufenden beziehungsweise abbrechenden Auftrag | IP-Freigaben, HTTP/TLS-Pin, fehlende `job_id`, Identitäts- oder MAC-Konflikt |
| Portal → MECM Device-Sync | Geplante MECM-Aufgabe liest Geräte mit bekannter PXE-MAC (Netzwerkkarte auf der WDS-Portgruppe) und importiert sie unter dem eingefrorenen **Rolloutnamen** (`vm_hostname` auf der Leitung, nicht `vm_name`) | Systemstatus zeigt Start/Abschluss und Ursachen; Kategorie `mecm` | `mecm_updateid.php` meldet ResourceID und Provenienz der Collection-Mitgliedschaften, beides mit der Rollout-Revision | MECM-Provider, fehlende Collection, doppelte MAC, ResourceID fehlt, Rückreport abgelehnt, Identität nicht auflösbar, veraltete Rollout-Revision (409) |
| MECM → PXE-VM | Collection/Task Sequence ist bereit und VM startet | MECM-Status plus Portalstufe 4/5 | Windows-Client meldet Phasen an `mecm_report.php` | Verteilung noch nicht erfolgreich, falsche Task Sequence, PXE-/Netzproblem |
| Windows-Client → Portal | Client-Phasen versuchen `started`, `finished` oder `failed` anhand der MAC-Adresse best effort zu melden | **VM bearbeiten → Client-Phasen** mit dem letzten eingetroffenen Event; fehlende Events sind kein Fachbeleg | Report-Endpoint speichert ausschließlich Telemetrie; keine Lifecycle-Schreibabkürzung und keine Outbox | API nicht erreichbar, Zertifikatswechsel/Pin, kein passender Adapter oder Datenträger |

Was Device-Sync, Paket-Sync und Autoimporter auf dem MECM-Server Schritt für Schritt tun, zeigen die Diagramme in [MECM-Serveraufgaben: Abläufe](mecm-scheduled-tasks.md). Bereitstellungsmodi, Bereitstellungsdienst und jedes Playbook zeigt [Bereitstellung: Abläufe](deploy-flows.md), die Prüfungen hinter den Karten des Systemstatus [Systemstatus: Prüfungen](system-status-checks.md).

## Aktiver Transport und vorbereiteter Durable Runner

Der aktive Produktpfad ist die in der Tabelle beschriebene direkte
SSH-/SFTP-Kette. Daneben liegt ein offline installierbares,
geschlossenes Protokoll unter `Ansible/runner/`: genau ein erlaubter
Playbook-Schritt, eine aus Auftrag/Attempt/Step/Run-Token abgeleitete systemd-Unit,
gehashte Artefakte und atomare `started.json`-, `heartbeat.json`- und
`result.json`-Marker. Freie Shell-Kommandos und unbekannte Felder werden
abgewiesen; ein begonnener oder fertiger Handle wird nie erneut gestartet.

Diese Basis ist nicht mit einer Aktivierung gleichzusetzen. Ohne importierte,
passende 8R-S-Standortbelege ist kein Produktivauftrag an den neuen Launcher
verdrahtet und es gibt keinen stillen Fallback von einem Remote-Modus auf die
Legacy-Kette. Linger, User-Bus, cgroup-Enforcement, Kapazitätsgrenzen, reale
Faults und Rückbau bleiben am echten Air-Gap-/Ansible-/ESXi-Ziel nachzuweisen.
Anlegen und Full laufen im aktiven direkten `legacy_v1`-Pfad als eine
persistente Einheit je VM. Der vorbereitete Durable Runner bleibt davon
unberührt und nicht aktiviert.

Migration 0042 bereitet dafür nur persistente Identität und Fencing vor. Die
Runtime-Generation wird einmal zufällig erzeugt; Lease, Epoch, Jobtoken,
Ausführungsvertrag, Remotehandle und Recoveryzustände besitzen getrennte
Felder. Die globale Claim-Pause und jede Zugangs-/Moduszeile starten
fail-closed. Der aktive Bereitstellungsdienst liest davon nur, was das Fencing
seines Claims braucht (Runtime-Generation, Lease-Epoch, Claim-Pause), und
schreibt jeden Auftrag als `legacy`; er läuft damit auf dem direkten Pfad
(`lib/repo/deploy_job_worker.php`). Das Umschalten von
Claim, Bereinigung verwaister Aufträge und Recovery ist ein gemeinsames späteres 8R-S-Fenster und darf
nicht stückweise erfolgen.

Der vorbereitete Inventarconsumer besitzt bereits die vollständige lokale
Zustandsgrenze: Prepare, persistente Identität, Launchbeobachtung, Reattach,
Resultat-SHA, transaktionaler Logoffset, Reconciliation und Cleanup. Jeder
Write prüft Worker-ID, Lock-Token, Lease-Epoch und Runtime-Generation. Ein
veralteter Fence, fremdes Protokolldokument oder übersprungener Logoffset wird
`manual_required`; daraus entsteht weder Erfolg noch ein zweiter Launch.
Cleanup bleibt bis zu terminalem Controller und belegter Reconciliation
gesperrt. Diese Bibliothek ist im aktiven Bereitstellungsdienst nicht required und daher kein
neuer Transportpfad.

Daneben liegt nur die spätere Recoveryentscheidung vor. Sie klassifiziert
stale Remotebelege, kann eine idempotente Recoveryanforderung speichern und
liefert eine remote-sichere Kandidatenabfrage für den späteren Abschluss verwaister VMs. Aktive,
verlorene, fremde oder manuell zu prüfende Läufe bleiben aktiv und Cleanup ist
verboten. Diese Module sind weder in der Bereinigung verwaister Aufträge noch im Wartungsdienst
required. Bereinigung verwaister Aufträge, Recoveryconsumer und Abschluss verwaister VMs dürfen erst gemeinsam im
8R-S-Fenster wechseln; bis dahin gilt unverändert die bestehende Legacy-Bereinigung verwaister Aufträge.

Die späteren Stepgrenzen für Export, Start, Autostart und Ein- und Ausschalten
beschreibt `lib/remote_step_policy.php`. Die Registry übernimmt
die Reihenfolge aus `ansible_playbooks_for_mode()`: Ein- und Ausschalten bleibt deshalb
zwei getrennte Steps aus Ein- und Ausschalten und Export. Export reconciliert über die
auftragsgebundene MAC-Übernahme und notfalls eine read-only Live-Inventarisierung;
Start über UUID/MOID, Powerstate und aktive Task; Autostart über materialisierte
Soll- und Livepolicy samt HA-/Lizenzgate. Ein- und Ausschalten darf nur an einer belegten
per-VM-Phase fortsetzen, nie die gesamte Gruppe wiederholen. Runtimebudgets
bleiben mit `site_acceptance_required` markiert und werden nicht lokal geraten.
Die Datei besitzt keinen Aktivierungswriter und keinen Aufrufer im Bereitstellungsdienst. Auch
diese Grundlage ändert daher den unten beschriebenen Legacy-Produktpfad nicht.

## Netzwerk-/MAC-Preflight

`lib/vm_network_contract.php` ist die pure SSoT für Netzwerkkarten-Issues,
Fingerabdruck, WDS/PXE-Verdict und die aus der Playbookfolge abgeleitete
Modusmatrix. `lib/repo/vm_network.php` materialisiert einen ausgewählten Scope
in konstanter Queryzahl. Eine leere VM-Auswahl ohne Formularmarker (interne
Aufrufer) bedeutet alle VMs der Mission; im Formular sperrt eine ausdrücklich
leere Auswahl. Ein Retry prüft ausschließlich seinen neu berechneten
tatsächlichen Scope.

| Befund | Anlegen / Full / Ein- und Ausschalten / Export | Start / Autostart |
|---|---|---|
| Portgruppe nach äußerer Trimmung leer oder innerhalb einer VM exakt doppelt | blockiert vor Queue beziehungsweise Remote | sichtbare Warnung, nicht blockierend |
| spezielle WDS-PXE-Karte fehlt, weicht nur in Case ab oder ist mehrfach vorhanden | Full, Ein- und Ausschalten und Export blockieren; das Anlegen warnt | sichtbare Warnung, nicht blockierend |

Die allgemeine Regel und die spezielle WDS-Regel sind bewusst getrennt: Eine
anzulegende VM mit leerer oder exakt doppelter Portgruppe ist ungültig und blockiert, auch
wenn das Anlegen allein wegen einer fehlenden WDS-Karte nur warnen würde. `Daten`
und `DATEN` bleiben zwei operative ESXi-Namen. Ein Case-ähnlicher Wert ist
Diagnose, nie ein erfolgreicher Match.

Writer sperren die Mission und weisen eine Netzwerkänderung zurück, solange ein
Auftrag `running` oder `cancelling` ist. Ein unverändertes ungültiges
Legacy-Bundle darf bei einer unabhängigen Feldänderung erhalten bleiben; sobald
das Bundle verändert wird, muss es gültig sein. Speichern, Klonen, Import,
Missionstransfer und geführte Portgruppen-Neuzuweisung verwenden denselben Fingerabdruck
und dieselbe Prüfung.

Queue und Staffelung führen Missionslock, Scopematerialisierung, allgemeine
Netzwerkprüfung, WDS-Prüfung und Inserts in einer Transaktion aus. Ein Blocker
erzeugt auch bei einer Staffelung null Auftragszeilen. Nach dem Claim prüft der
Bereitstellungsdienst denselben Scope erneut und schreibt bei einem Blocker ein strukturiertes
`kind=network_preflight`-Ergebnis mit Abschlussgrund
`configuration_blocked`, bevor SFTP, SSH oder ESXi erreicht werden. Das
Auftragsprotokoll zeigt die Prüfung je VM mit dem kanonischen
`[n/total]`-Fortschritt. Der getrennte Resultatvertrag trägt `version=1`,
`outcome=failed`, Modus, Counts und ausschließlich die betroffenen VMs mit
geschlossenen Issue-Codes. Nach einer Korrektur wird er beim Retry nicht als
beschädigtes MAC-Resultat behandelt; der aktuelle Scope wird vollständig neu
geprüft.

Kann eine explizit eingereihte VM-ID nach einer erlaubten Änderung vor dem
Claim nicht mehr materialisiert werden, bleibt sie als sortierter
`missing_vm_ids`-Beleg im Sollscope und blockiert vor Zugangsdaten- oder
Remotezugriff. Sie erhält keinen erfundenen Netzwerk-Issue-Code. Resultat und
`failed/configuration_blocked` werden atomar veröffentlicht. Gewinnt ein
gleichzeitiger Abbruch, endet der Auftrag ohne Vorprüfungsresultat als
`cancelled`; der Abschlussdetailtext bestätigt, dass kein Remote-Schritt lief.

Die MAC-Übernahme akzeptiert nur den aktuellen exportfähigen Auftrag und dessen
Attempt/Generation. Unter der Lockreihenfolge Mission, Auftrag, Runtimeidentität,
gegebenenfalls Remote-Exporthandle, VM und Netzwerkkarten muss exakt eine WDS-Karte
mit gültiger MAC passen. Eine VM ohne gespeicherte ResourceID wird
`deployed/pending`. Bei gespeicherter ResourceID vergleicht die MAC-Übernahme die
MAC-Adressen aller zugeordneten Karten nur mit den gespeicherten Werten
(WM-E1). Gleiche MACs ergeben `success` mit `updated_interfaces=0`; das Portal
zeigt die VM als „unverändert“. Der Bereitstellungsdienst überspringt für diese gebundenen
VMs bereits die Markierung `deploying` in Modi mit MAC-Ergebnis. MAC-Übernahme und
Abschluss bewahren Lebenszyklus, MECM-Zustand, Pickup-Merker `updated`, Pending-
und Installationszeitstempel, Hypervisoridentität und Statusereignisse. Eine
zuvor nicht angebotene VM wird deshalb nicht erneut vom Devices Sync abgeholt;
eine bereits vorgemerkte Übertragung bleibt vorgemerkt.
Eine leere gespeicherte MAC heißt „noch nicht bekannt“, nicht „geändert“
(Nutzerentscheidung K3 (b), 05.10.2026). Das betrifft den Ersatz einer
gebundenen VM durch Anlegen, der die MACs verwirft, und eine später ergänzte
Karte. Die MAC-Übernahme schreibt nur diese MACs und lässt Lebenszyklus,
MECM-Zustand, Legacy-Status, Pickup-Merker, Zeitstempel und
Hypervisoridentität unverändert. Die VM zählt zu den erfolgreichen,
`updated_interfaces` nennt die geschriebenen Karten. In derselben Transaktion
schreibt die MAC-Übernahme je VM eine Systemzeile ins Auftragsprotokoll. Aus ihr zeigt
das Auftragsergebnis den DE/EN-Hinweis „MAC-Adresse erstmals übernommen“ mit dem Rat,
bei einem Ersatz das Gerät in MECM zu löschen und die MECM-ID zurückzusetzen.
Ein V2-Feld kommt dafür nicht hinzu. Nach der Protokollaufbewahrung entfällt der
Hinweis, die VM steht dann als „erfolgreich“ da. Weil dann eine MAC
gespeichert ist, gelingt „MECM-ID zurücksetzen“ (Sperre `no_mac`), und der
nächste Export importiert ungebunden.
Eine abweichende, nicht leere gespeicherte MAC ergibt `bound_mac_changed` und
ein fehlgeschlagenes VM-Ergebnis, ohne MAC oder ResourceID zu überschreiben.
Das Format zählt nicht: Gespeicherte und gemeldete MAC werden normalisiert
verglichen. Der reguläre Abschluss des Bereitstellungsdienstes konvergiert die fehlgeschlagene VM
nach `failed/deploy_failed`. Sie verliert damit `registered` und
`os_installed` und mit ihnen die Umbenennungssperre; MECM-ID und gespeicherte
MAC bleiben. Ein Abbruch folgt derselben K15-Journalregel: bestätigte Exportversuche scheitern nur ihre eigene VM, unberührte markierte VMs erhalten beide Vorzustände zurück, und erfolgreiche MAC-IDs bleiben geschützt. Der DE/EN-Hinweis erklärt, dass MECM noch die alte
MAC kennt, und nennt die Reihenfolge: altes Gerät in der MECM-Konsole löschen,
MECM-ID zurücksetzen, Auftrag erneut ausführen; mit `vms.write` verlinkt er den
VM-Editor. Solange die VM gebunden ist und ihre gespeicherte MAC weiter von der
im Ergebnis gemeldeten abweicht, sperrt `bound_mac_changed` die Wiederholung als
Identitätsbefund (K24): `deploy_retry_blockers()` fragt dasselbe Prädikat
`virtusphere_bound_mac_conflict()` wie die MAC-Übernahme, gegen den aktuellen Zustand.
Nach dem Zurücksetzen oder einer MAC-Korrektur fällt die Sperre von selbst weg.
Version 2 des
Ergebnisses speichert per-VM-WDS-Belege und den semantischen
Callback-Fingerabdruck; V1 bleibt historisch lesbar. Ein identischer zweiter
Callback ist nur während desselben aktiven Laufs 200 ohne Domainwrite,
abweichende oder terminale Wiederholungen sind 409. Der Fingerabdruck enthält die
erwarteten VM-IDs und die normalisierten semantischen Zeilen mit Multiplizität;
reine Reihenfolge und diagnostischer Freitext sind bedeutungslos. Der Retry
zeigt sämtliche gleichzeitig bestehenden Befunde in der Reihenfolge
Remotebelege, Anlegen-Einheiten des Quellauftrags, Identität, Netzwerk, externe
Voraussetzung (ein gar nicht lesbares Ergebnis meldet sich als Identitätsbefund
schon vor den Anlegen-Einheiten) und wiederholt ein
Teilergebnis nur im aktuellen fehlgeschlagenen Export-Scope.

Eine Änderung der Missions-WDS-Portgruppe passt keine VM-Karte automatisch an.
Sie bleibt bei nur eingereihten Aufträgen erlaubt, wird aber während
`running`/`cancelling` unter demselben Missions-/Auftragslock mit einem Link auf das
aktive Auftragsprotokoll abgewiesen.

Anlegen und Full laufen je VM im aktiven direkten `legacy_v1`-Pfad; der
separate Durable Runner bleibt dabei inaktiv.

## Zwei Ansible-Belege, zwei Aussagen

Der Systemstatus hält den **Volltest** und den letzten **vom Bereitstellungsdienst bearbeiteten Missionsauftrag** absichtlich getrennt. Als bearbeitet gilt dabei nur ein Auftrag, den ein Bereitstellungsdienst mindestens einmal übernommen hat (`attempts > 0`); ein aus der Warteschlange abgebrochener Auftrag war nie in Ausführung und erscheint dort nicht. Der Volltest prüft aus dem Portal heraus SSH, die vollständige Toolchain, einen echten SFTP-Transfer sowie, bei konfigurierter API-Basis-URL, Portal-Erreichbarkeit und IP-Freigaben. Er läuft manuell oder automatisch nach dem Intervall unter Einstellungen → Kataloge und Inventar. Ablauf und Randfälle stehen unter [Automatischer Ansible-Volltest](ansible-full-test.md). Ist er älter als `VIRTUSPHERE_ANSIBLE_PREFLIGHT_STALE_AFTER_DAYS` Tage oder, falls größer, als das doppelte Prüfintervall, heißt sein Zustand deshalb „Veraltet“ (`lib/status.php`): kein bekannter Fehler, aber auch kein aktueller Gesamtbeleg. Ein bekannter Fehlschlag altert nicht ins Neutrale.

Jeder Volltest gehört zu einer monotonen Konfigurationsrevision und
Testgeneration. Zugang und verschlüsseltes Passwort werden vor dem externen Lauf
aus demselben Datenbankstand materialisiert; während SSH/SFTP bleibt keine
Datenbanksperre offen. Das Ergebnis wird anschließend nur gespeichert, wenn
Typ, Revision und Generation noch übereinstimmen. Eine Passwortrotation, ein
Typwechsel, eine Löschung oder ein neuerer paralleler Test kann einen älteren
Abschluss daher nicht dem aktuellen Zugang zuordnen. Vor Migration 0052
gespeicherte Ergebnisse besitzen diesen Beleg nicht und erscheinen bis zum
erneuten Test als unbekannt.

Ergebniszeile und typisierter Audit sind ein gemeinsamer Datenbankabschluss.
Der Auditcontext enthält bei jedem Volltest das boolesche Feld
`evidence_stored`. Ein überholter Abschluss erhält `false`, Ausgang
`discarded` und Auditresultat `warning`; er überschreibt keinen Status. Das
Portal zeigt dafür nur den lokalisierten Hinweis zum verworfenen Ergebnis und
keine technische Diagnose aus dem inzwischen überholten Lauf.

Der Missionsbeleg wird direkt aus `deploy_jobs` gelesen: neuester terminaler Auftrag je `credential_ansible_id`, nur mit Mission; `queued`, `running`, `cancelling` und missionslose Inventaraufträge zählen nicht. Sein Status, Zeitpunkt und Auftragsprotokoll belegen den tatsächlich gelaufenen Modus. Ein erfolgreicher Start- oder Shutdown-Auftrag belegt beispielsweise weder SFTP-Neuaufbau noch MAC-Rückkanal und färbt daher die Volltest-Ampel nicht grün. Bei Zeitgleichheit entscheidet die höhere Auftrags-ID. Es gibt keine zweite Statuskopie und kein zusätzliches Laufzeitprotokoll.

„Volltest jetzt starten“ im Systemstatus verwendet denselben CSRF-/RBAC-geschützten Handler wie die Seite Zugangsdaten. Das Ergebnis aktualisiert `deploy_ansible_preflight_state` und schreibt genau eine Auditzeile in **Protokolle → Sicherheit**, Kategorie `credentials`; **Prüfprotokolle öffnen** führt dorthin. Missionsausgabe bleibt ausschließlich in `deploy_job_logs`, erreichbar über den direkten Link am Missionsbeleg.

## SSH-/SFTP-Budgets und Fehlerherkunft

Ein technischer Text allein entscheidet nicht, ob ein VirtuSphere-Budget abgelaufen ist. Nur `SshTransportBudgetExceeded` belegt diese Ursache; eine gewöhnliche `RuntimeException` mit demselben Wortlaut bleibt ein gewöhnlicher Transportfehler. `SftpTransportFailed` trennt Subsystem-, Pfad-, Rechte- und Übertragungsfehler davon, `SshTransportConfigurationException` lokale Voraussetzungen. Missions- und Inventarpfad behalten diese Typen bis zu ihrer jeweiligen Fehlerbehandlung. `DeployWorkerCancelled` ist ein eigener Abbruchtyp und wird vor dem Transport-Catch weitergeworfen.

Was von diesen Typen nicht erkannt wird, geht durch die eine gemeinsame Funktion `ansible_connection_error_category()` (`lib/connection_errors.php`): sie qualifiziert das generische Ergebnis von `connection_error_category()` als Ansible-Host-Ursache, bevor der Bereitstellungsdienst im Inventarauftrag (SSH-/Transport-Phase) oder der synchrone Volltest die Kategorie speichert. Eine abgelehnte Anmeldung, ein DNS-Fehler oder eine verweigerte Verbindung auf dieser Strecke landen deshalb als `ansible_auth`/`ansible_dns`/`ansible_unreachable`, nie als das generische `auth`/`dns`/`unreachable`, das dieselbe Zeile wie einen ESXi-Fund aussehen ließe. Weder `ansible_auth` noch `ansible_authz` pausieren einen ESXi-Zugang: nur der exakte Code `auth` einer echten ESXi-/vCenter-Antwort tut das (`docs/operations/esxi-inventory.md`).

Diese Qualifizierung nimmt keinen fremden Fall mit: Ein Datenbankfehler, den der DB-Kanal nicht mehr auffangen kann, wird vor jeder Phasenauswertung als `worker` erkannt, weil seine Phase nichts über seine Herkunft aussagt. Ebenso bleibt eine lokale Transport-Fehlkonfiguration phasenunabhängig `config`. Der technische Text im Auftragsprotokoll unterscheidet die Fälle, und das Containerlog trägt die Zustandszeile des Kanals.

Das SFTP-Gesamtbudget beginnt nach erfolgreicher Anmeldung und läuft auf einer monotonen Uhr. Jede entfernte Operation erhält höchstens ihr Einzelbudget, kurz vor dem Gesamtende aber nur die verbleibende Zeit. Geprüft wird unmittelbar vor und nach `is_dir`, `mkdir`, Upload, Probe-Schreiben und Probe-Löschen sowie vor dem erfolgreichen Rücksprung. `false` und Exceptions werden zuerst gegen den unveränderten phpseclib-Timeoutzustand geprüft; erst danach findet der äußere `finally`-Disconnect statt. Eine Datenbank- oder Logger-Exception läuft außerhalb dieses Guards weiter zum Bereitstellungsdienst und wird nicht als SFTP ausgegeben.

## Playbook-Schritte, Abbruchgrenze und gespeicherte Ausgabe

Jeder Playbook-Schritt eines Modus ist ein eigener entfernter Befehl. So gibt es zwischen den Playbooks eine Grenze, an der ein Abbruch greift; eine einzige `a && b`-Kette hätte keine. Vor jedem Schritt und nach jedem beendeten Schritt entscheidet derselbe Ownership-Helper in einer kurzen Transaktion anhand von `id`, `locked_by` und `status`, ob ein weiterer Schritt startet. Für den Operator gilt dadurch genau: Der gerade laufende Schritt kann seine Änderungen auf ESXi vollständig ausführen, danach startet kein weiterer.

Der Abschluss selbst läuft in einer Transaktion mit gesperrter Zeile und eigenem Besitz. Gewinnt eine Abbruchanforderung das Rennen mit dem letzten Schritt, sieht der Abschluss unter der Zeilensperre `cancelling` und bestätigt `cancelled` und hält im begrenzten Abschlussdetail fest, dass die Arbeit des laufenden Schritts ausgeführt wurde. Die bereits angenommene Anforderung bleibt die einzige Abbruchzeile im technischen Protokoll. Gewinnt der Abschluss, kann ein späterer Abbruch-POST den fertigen Auftrag nicht mehr verändern.

Aufräumen auf dem Ansible-Host: Jeder Modusschritt aus `ansible_remote_steps()` trägt einen Trap auf HUP/INT/TERM (die Anlegen-Steueraufrufe bewusst nicht: ihr Verzeichnis ist der einzige Beleg zu einer VM mit offenem Ausgang), der das Arbeitsverzeichnis samt `accounts.yml` entfernt, wenn seine entfernte Shell beendet wird (Verbindungsabbruch, Kill). Ein `EXIT`-Trap ist ausgeschlossen, weil er nach dem ersten Schritt zuschlagen würde. Nach einer beendeten Reihe löscht der Bereitstellungsdienst das Verzeichnis zusätzlich selbst; hat ein Schritt nicht zurückgemeldet (Abbruch mitten im Playbook, gestörter Transport), lässt er das Verzeichnis bewusst stehen und schreibt das ins Protokoll, statt unter einem laufenden Playbook zu löschen. Die Zugangsdatei `accounts.yml` entfernt der Bereitstellungsdienst dagegen bei jedem Auftragsende, auch in diesem Fall. Das ist zulässig, obwohl Ansible `vars_files` nicht einmal beim Start liest, sondern vor jedem Task neu: Fehlt die Datei, sind ihre Werte ab dem nächsten Task undefiniert, auch im `always`. Ein Playbook, dessen lesender SSH-Kanal weg ist, endet aber an seiner nächsten Ausgabe, der Bereitstellungsdienst löscht erst nach dem Ende seines eigenen Kanals, und nach ADR-0042 läuft nur ein Bereitstellungsdienst. Beides misst das Gate `ansible-vars-files-lifetime` im gepinnten QA-Image. Als gelöscht gilt die Datei nur bei Exit 0 und der Rückmeldung des Löschbefehls, die „entfernt“ oder „war nicht mehr vorhanden“ sagt. Scheitert das Entfernen (Host nicht erreichbar, Bereitstellungsdienst beendet, Datenbank nicht verfügbar), bleibt ein Merkeintrag mit dem Ziel der Datei (Host, Port, angehefteter Hostschlüssel): Der nächste Auftrag mit demselben Ansible-Zugang entfernt die Datei nach dessen Host-Vorprüfung, aber nur, solange der Zugang noch auf dieses Ziel zeigt, und schreibt dazu eine Auditzeile „Zugangsdatei nachträglich bereinigt“ mit Host und Ergebnis. Zeigt der Zugang inzwischen auf einen anderen Host, bleibt der Eintrag ohne Auditzeile stehen und jeder Kontakt nennt ihn im Fehlerprotokoll des Bereitstellungsdienstes. Das Portal verhindert diese Umstellung (ADR-0046): Ein Zugang mit offenen Einträgen lässt sich weder löschen noch auf ein anderes Ziel, einen anderen Port oder einen anderen Host-Schlüssel umstellen. Ein bestandener Volltest räumt Einträge seines Ziels ebenfalls auf. Offene Einträge meldet der Systemstatus, nach 24 Stunden und bei einem gelöschten oder umgestellten Zugang sofort. Ein Administrator kann ihre Entfernung mit Begründung bestätigen. Der Aufräum-Timer auf dem Host entfernt zusätzlich `accounts.yml`-Dateien, die älter als 24 Stunden sind und in Auftragsordnern des Ansible-Kontos liegen; er schließt aber selbst keinen Eintrag. Eine Statusabfrage einer Anlegen-Einheit außerhalb des laufenden Auftrags lädt die Datei erneut hoch, hält ihren Eintrag mit einer Frist vor dem Nachholen anderer Aufträge geschützt und entfernt die Datei danach wieder; einen Aufrufer dafür gibt es in dieser Version noch nicht.

Gespeicherte Ausgabe: Jede Zeile läuft vor der Persistenz durch genau eine Stelle. Sie erzwingt gültiges UTF-8, entfernt ANSI- und andere Steuersequenzen (Tabulator bleibt), redigiert die Zugangsdaten des Auftrags in Klartext- und URL-Form und begrenzt Zeilenlänge sowie Gesamtvolumen je Auftrag; jede Kappungsart wird genau einmal je Auftrag als eigene Zeile benannt. Eine erreichte Grenze beendet weder Playbook noch Lebenszeichen. Die gespeicherte Quelle heißt für neue Zeilen `ansible` (die vereinigte Remote-Ausgabe, denn der entfernte Befehl leitet mit `2>&1` um) oder `worker_error` (Befund des Bereitstellungsdienstes); `system` bleibt die Schrittmeldung des Bereitstellungsdienstes. Die alten Werte `stdout`/`stderr` bleiben lesbar und werden im Portal als dieselbe Ansible-Ausgabe dargestellt: Sie waren nie zwei Kanäle.

Der Abschlusszustand und seine terminalen Belege werden in derselben Datenbanktransaktion geschrieben. Erfolg, Teilergebnis und Fehlschlag erhalten dabei ihre Abschlusszeile. Beim laufenden Abbruch wurde die eine unveränderliche Abbruchzeile bereits beim Wechsel auf `cancelling` geschrieben; Bestätigung durch Bereitstellungsdienst oder Bereinigung verwaister Aufträge ergänzt nur `cancelled_at` und den strukturierten Abschlussgrund. Ein normaler Schreiber sperrt zuvor den Auftrag und lehnt jede weitere Zeile nach einem terminalen Zustand ab.

Der Leser öffnet am tatsächlichen Ende: eine innere absteigende Auswahl nimmt die neuesten Zeilen, die äußere Sortierung zeigt sie wieder aufsteigend. Vorwärts wird ausschließlich mit `after_seq`, rückwärts mit `before_seq` gelesen; `has_more` verwendet eine zusätzliche Belegzeile. Der Browser stoppt erst bei terminalem Auftrag und zugleich vollständig drainiertem Snapshot. Seine Tabelle bleibt auf ein dokumentiertes Fenster begrenzt. „Ältere Zeilen laden“ wechselt sichtbar in ein historisches Fenster und erhält den Scrollanker; Neuladen kehrt zum Live-Ende zurück. „Vollständiges Auftragsprotokoll“ streamt alle noch aufbewahrten, bereits redigierten Zeilen als NDJSON in Reihenfolge und besitzt keine eigene Schattenaufbewahrung.

## Datenbankausfall, während ein Auftrag läuft

Das Playbook läuft auf dem Ansible-Host, nicht im Bereitstellungsdienst. Auftragsprotokoll und Lebenszeichen sind ein Nebenkanal dieses Laufs, und ein Nebenkanal darf den Lauf nicht beenden: der Remote-Exitcode ist das Einzige, was über die bereits erzeugten VMs noch zu erfahren ist. Ein Datenbankausfall schließt den SSH-Stream deshalb nicht.

Der Bereitstellungsdienst führt jeden Schreibzugriff eines laufenden Auftrags über einen Kanal, der die aktuell gültige Verbindung besitzt; die Callbacks fragen ihn bei jedem Zugriff nach dem Handle, statt eine Verbindung festzuhalten, die nach einem Reconnect tot wäre. Beobachtbar wird die Störung so:

- Genau eine redigierte Zustandszeile je Störung im Containerlog (`docker compose logs deploy-worker`). Sie sagt ausdrücklich, dass der entfernte Lauf weiterläuft.
- Fertige, bereits redigierte Protokollzeilen werden in einer größenbegrenzten FIFO gehalten (`VIRTUSPHERE_DEPLOY_DB_CHANNEL_SPOOL_MAX_LINES`). Nach der Rückkehr steht im Auftragsprotokoll zuerst eine SYSTEM-Zeile mit Ausfalldauer, Anzahl der gepufferten Zeilen und, falls die Grenze griff, der Anzahl der ältesten verworfenen Zeilen. Danach folgen die gepufferten Zeilen in ihrer ursprünglichen Reihenfolge.
- Ein Reconnect wird höchstens einmal je Tick und nur bei fälligem Backoff versucht, damit das Lesen des SSH-Streams nicht stehen bleibt. Das dateibasierte Container-Lebenszeichen bleibt währenddessen aktuell, denn ein Bereitstellungsdienst, der einen Ausfall aussitzt, ist gesund.
- Nach dem Reconnect ist die Reihenfolge fest: zuerst Ownership, dann Auftragslebenszeichen, dann die Spool. Gehört der Auftrag inzwischen jemand anderem, wird der entfernte Lauf beendet, ohne ein Ergebnis zu schreiben; die gepufferten Zeilen werden verworfen, weil sie zu einem Lauf gehören, dessen Abschluss bereits ein anderer veröffentlicht hat.

Endet der Remote-Befehl während der Störung, existiert sein Exitcode zunächst nur im Workerprozess. Der Loop-Worker wartet begrenzt auf die Datenbank, prüft die Ownership und finalisiert genau einmal. `deploy_worker.php --once` bleibt begrenzt und meldet auf STDERR ausdrücklich, dass dieser Ausgang nicht persistiert werden konnte und der Auftrag beansprucht bleibt. Missions- und Inventaraufträge verwenden denselben Kanal; es gibt keinen zweiten Reconnectpfad mit abweichendem Verhalten.

## Wie der Bereitstellungsdienst beendet und neu gestartet wird

Der Dienst kann in zwei Prozessformen laufen, und welche gilt, steht auf der
Systemstatus-Karte unter „Prozessform" (ADR-0042). Standard ist die einfache
Form: der Arbeitsprozess ist der Hauptprozess seines Containers. In der
beaufsichtigten Form hält eine Aufsicht genau einen Arbeitsprozess als Kind.

**Ein Stoppsignal wird beantwortet.** Ohne eigenen Handler wäre das nicht so,
und der Grund ist eine Kombination aus zwei einzeln harmlosen Tatsachen. Erstens
ignoriert ein Prozess, der PID 1 ist, jedes Signal, für das er keinen eigenen
Handler installiert hat; der Kernel wendet dort keine Standardaktionen an.
Zweitens erbt dieser Container vom PHP-FPM-Basisimage `STOPSIGNAL SIGQUIT`, weil
php-fpm damit sauber herunterfährt. Ohne Handler käme SIGQUIT an, niemand hörte zu, und
`docker stop` endete nach der vollen Frist im SIGKILL mit Exitcode 137. Dann
könnte der Bereitstellungsdienst weder eine letzte Zeile schreiben noch seinen Besitz
abgeben, und ein laufendes Playbook liefe auf dem Ansible-Host weiter. Alle
drei Schleifenprozesse installieren deshalb den gemeinsamen Handler aus
`lib/worker_stop_signal.php`. Eine Laufzeitzusage für alle drei Prozesse ist
das nicht. Insbesondere kann ein bereits laufender
mysqli-Aufruf die Reaktion begrenzen, bis der Aufruf zurückkehrt. Die getrennt
beobachteten Exit-137-Fälle eines PHP-Containers belegen für sich keine Ursache
im Bereitstellungsdienst.

Die Zusage dabei ist bewusst bescheiden: Sobald ein **untätiger** Prozess die
Stopanforderung beobachtet, beendet er sich sauber; seine Pausen zwischen zwei
Versuchen sind dafür unterbrechbar. Ein bereits laufender Systemaufruf kann den
Beobachtungszeitpunkt begrenzen. Ein Prozess **mitten in einem Auftrag** merkt
sich die Anforderung und arbeitet weiter, denn das Playbook verändert ESXi auf
einem anderen Host und kein Signal an diesen Prozess hält das auf. Er schreibt
dafür eine Zeile ins Containerlog.

**Die Aufsicht startet nie einen zweiten Arbeitsprozess**, bevor das Ende des
alten bestätigt ist, und bestätigt heißt hier `waitpid`, nicht „wir haben ein
Signal geschickt". Ein einzelnes ausgebliebenes Lebenszeichen zählt nicht; erst
mehrere bestätigte gelten als Befund. Danach folgt eine feste Reihe: auffordern,
Frist abwarten, hart beenden, Frist abwarten, aufgeben. Aufgeben heißt
ausdrücklich aufgeben: ein Prozess, der ein hartes Beenden überlebt, ist ein
Kernelzustand, und Ersatz für ihn wäre ein zweiter Ausführer derselben Arbeit.

**Ein Datenbankausfall löst keinen Neustart aus.** Ein Arbeitsprozess, der einen
Ausfall aussitzt, ist gesund; das ist ausdrücklich so entschieden
und der Grund, warum der Bereitstellungsdienst überhaupt einen Datenbankkanal hat. Die Aufsicht
entscheidet deshalb ausschließlich anhand der Lebenszeichendatei des Prozesses
und nie anhand der Datenbank. Sie veröffentlicht ihren Zustand best effort in die
Datenbank, weil das Portal in einem anderen Container läuft und diese Datei gar
nicht lesen kann. Verliert nur diese Veröffentlichung ihre mysqli-Verbindung,
verwirft sie den Handle, wartet gedrosselt und verbindet sich neu. Der laufende
Kindprozess und seine PID bleiben dabei dieselben; ein DB-Wert fließt weiterhin
nicht in die Lebensentscheidung ein.

Das Neustartfenster, der Zähler, die Abkühlfrist und der nächste Versuch liegen
als begrenztes JSON unter `Docker/WebAPI/var/deploy-supervisor`. Dieses
gitignorierte Verzeichnis liegt im bind-gemounteten WebAPI-Baum; `/tmp` ist
tmpfs und eignet sich dafür nicht. Verzeichnis und Dateien sind restriktiv und
gehören uid 33, unter der beide Dienste seit SEC2 laufen (ein Zustand eines
älteren `root`-Bereitstellungsdienstes wird beim Update übergeben, [Update](update.md),
„Worker ohne root“). Fehlt `var/`, kann uid 33 es im Host-Baum nicht selbst
anlegen; vor dem ersten Wechsel deshalb `sudo install -d -o 33 -g 33 -m 0700
Docker/WebAPI/var` wie beim [Go-live](go-live.md). Ein
separates exklusives, nicht blockierendes Lock bleibt über die gesamte Laufzeit
auf demselben Inode, während JSON im selben Verzeichnis atomar ersetzt wird.
Vor jedem Kindstart ist der vollständige Zustand dauerhaft reserviert. Schlägt
das Schreiben fehl, bleibt ein Ersatzstart gesperrt; die Beobachtung und ein aus
lokalen Prozessbelegen nötiger Stop oder Reap laufen weiter.

Findet eine neu gestartete Aufsicht einen gespeicherten Zustand `running` oder
`stopping`, besitzt sie keinen lokalen Prozesshandle und damit keinen
`waitpid`-Beleg für das Ende des alten Kindes. Auch PID 1 belegt keinen neuen
PID-Namespace. Die reservierte Ausführung wird deshalb gegen das Restartbudget
gerechnet und der Zustand bleibt `manual`, bis ein Administrator das Ende des
alten Prozesses außerhalb dieser Automatik geklärt hat. Ein gespeicherter PID
wird nie als Besitzbeleg übernommen. Auch ein geordneter Stop der neuen
Aufsicht löscht diese Sperre nicht.

Beim Start und beim untätigen Wiederverbinden prüfen Bereitstellungs- und
Wartungsdienste den gemeinsamen Stopstatus vor jeder Verbindung und nach einem
zurückgekehrten Verbindungsaufruf. Die Pausen zwischen Fehlversuchen laufen über
`worker_idle_wait()`, das bei einem Stop früher zurückkehrt. `worker_database_connect()`
liefert dann `null`, und beide Aufrufer beenden sich vor jeder weiteren DB-Nutzung. `--once` bleibt auf drei Versuche begrenzt.
Ein bereits laufender Datenbank-Verbindungsaufruf kann nicht durch den Helfer
abgebrochen werden; die Reaktion folgt dann erst nach seiner Rückkehr. Ein
aktiver Bereitstellungsschritt behält unverändert die Regel, seine aktuelle Arbeit bis
zur sicheren Grenze zu Ende zu führen.

Der Wechsel zwischen den Formen ist ein auditiertes Wartungsfenster und passiert
nie von selbst. `lib/deploy_supervisor_switch.php --check` nennt alle offenen
Voraussetzungen auf einmal; `--to=supervisor_v1` schaltet um und schreibt genau
eine Auditzeile, die Ablehnung eingeschlossen. Danach wird der Container mit
`docker-compose.supervisor.yml` gestartet, das Kommando und Healthcheck gemeinsam
umstellt. Solange die laufende Prozessform nicht zum gespeicherten Vertrag passt,
meldet der Dienst sich absichtlich als beeinträchtigt statt einen Zustand zu
raten.

Die Systemstatus-Karte bewertet Verfügbarkeit, Auftragsannahme und
Recoverybedarf als getrennte Achsen. Sie liest alle aktiven Aufträge: normaler
Bereitstellungsdienst-Besitz, legitimes Warten auf Recovery und inkonsistenter Besitz bleiben
unterschieden. Recoveryzählungen deduplizieren auf Auftragsebene und binden
Remotehandles an aktuellen Attempt und aktuelle Generation; terminale
ungeklärte Anlegen-Einheiten bleiben unabhängig davon sichtbar. Falllisten sind
begrenzt, ihre vollständigen Zähler nicht. Auftragslebenszeichen und
Dienstlebenszeichen werden getrennt angezeigt. Eine wiederholte Pause ohne echten
Zustandswechsel erzeugt keine neue Auditbehauptung; der transaktionale Writer
liefert Zustand und tatsächlichen Auftragskontext gemeinsam.

## Ein Auftrag, den die Bereinigung verwaister Aufträge beendet hat

Steht als Abschlussgrund `stale_heartbeat`, kam über das Fenster `VIRTUSPHERE_DEPLOY_STALE_AFTER_SECONDS` kein Lebenszeichen an. Ein laufender Auftrag einer Mission endet dann mit dem Status `outcome_unknown` („Ausgang unbekannt“), nicht `failed`: Die Bereinigung beobachtet Stille, nie den Remote-Lauf, und weiß deshalb nicht, ob die Playbook-Folge vorher mit Exitcode 0 endete (WK-04/WK-07 A, Migration 0065). Badge und Auditzeile `deploy.outcome` sind eine Warnung, kein Fehlschlag. Der Auftrag lässt sich wiederholen; die Bestätigung nennt zuerst, was vorher zu prüfen ist, und alle Sperren für offene Remote-Ausführungen, ungeklärte Anlegen-Einheiten, Identität und Netz gelten unverändert. Kein Schritt setzt den alten Auftrag nachträglich auf Erfolg oder Fehlschlag. Ein automatischer Inventarabruf ohne Mission liest nur und endet weiter als `failed`; Aufträge, die vor 0065 beendet wurden, behalten `failed`. Dieselbe redigierte Diagnose steht im Abschlussgrund und zusätzlich im letzten Fehler für die Zeit nach der Protokollaufbewahrung; das Portal zeigt „Letzter Fehler“ nur bei `failed`. Ein abbrechender Auftrag konvergiert dagegen mit `cancel_converged` zu `cancelled` und schreibt niemals einen letzten Fehler. Die begrenzte Detailmeldung nennt ausschließlich Beobachtbares: Auftrags-ID, Alter des letzten Lebenszeichens gegen dieses Limit, wer den Lock hielt und den daraus folgenden Übergang.

Eine Ursache steht dort bewusst nicht. Ein ausbleibendes Lebenszeichen belegt, dass niemand geschrieben hat, nicht warum. Der Bereitstellungsdienst hängt einen ausdrücklich getrennten zweiten Satz an: ob sich in diesem Moment ein Bereitstellungsdienst über seine Statuszeile meldet. Das ist eine Aussage über jetzt, nicht über den Prozess, der den Auftrag hielt, denn ein Neustart erzeugt eine frische Statuszeile. „Meldet sich" belegt deshalb nicht, dass der damalige Besitzer überlebt hat, und „meldet sich nicht" nicht, dass er gestorben ist.

Zuerst das Auftragsprotokoll und das Containerlog lesen, dann handeln: eine Zustandszeile des DB-Kanals im Containerlog erklärt die Stille ohne toten Bereitstellungsdienst, und der Lauf auf dem Ansible-Host kann noch aktiv sein. Ein Neustart des Dienstes ist keine Standardmaßnahme, sondern die Folge eines Befundes.

Ein Prozess, der selbst gerade erst verbunden ist, urteilt bei der Bereinigung nicht: sie kann in dieser Zeit einen toten Dienst nicht von ihrer eigenen Blindheit unterscheiden. Nach einem Neustart eines Bereitstellungsdienstes oder einem Datenbankausfall bleibt ein verwaister Auftrag deshalb bis zu `VIRTUSPHERE_DEPLOY_REAP_OBSERVER_GRACE_SECONDS` stehen, bevor er beendet wird; das Containerlog zeigt diesen Holdoff einmal je Verbindung. War der Prozess durchgehend verbunden, entsteht keine Verzögerung. `deploy_worker.php --once` verbindet und reapt sofort, liegt damit immer im eigenen Grace-Fenster und beendet deshalb bewusst nie einen fremden Auftrag; ein erzwungenes Reaping bräuchte einen eigenen benannten Operatorschalter.

## Ein Auftrag nach abgebrochener Verbindung zum Ansible-Host

Steht als Abschlussgrund `ansible_connection_lost`, hat der Bereitstellungsdienst selbst den Auftrag beendet: Seine SSH-Verbindung zum Ansible-Host brach ab, während ein Playbook-Schritt lief (U-01, Migration 0071). Der Status ist ebenfalls `outcome_unknown`, denn ob der Schritt auf dem Host fertig wurde, weiß der Bereitstellungsdienst nicht. Gemessen am 01.11.2026: Bei einem Netzausfall ohne Rückmeldung meldet der Keepalive den Verlust erst nach der TCP-Wiederholungsgrenze des Portal-Hosts, und der Schritt lief auf dem Ansible-Host trotzdem fertig; beendet sshd dagegen die Sitzung, endet meist auch das Playbook. Das technische Detail nennt den Schritt und die Meldung von phpseclib. Die VMs werden wie bei einem Fehler behandelt (unberührte zurück, angefasste `failed` mit MECM-Wert `deploy_failed`, belegte MAC-Übernahmen bleiben), und eine Wiederholung setzt nie am Schritt fort, sondern plant wie bei jedem Auftrag mit unbekanntem Ausgang, mit dem Warnsatz vor der Bestätigung. Prüfen Sie vorher auf dem Ansible-Host, ob dort noch ein `ansible-playbook` des Auftrags läuft, und in vCenter oder auf dem ESXi-Host die letzten Aufgaben der VMs.

Nicht jeder Verbindungsfehler führt hierher. Ein Verlust in der Host-Vorprüfung, beim SFTP-Upload, in einem Anlegen-Steuerungsaufruf (die Anlegen-Einheit entscheidet selbst, im Zweifel `uncertain`) oder in einem Inventarabruf bleibt `failed`. Ebenso ein abgelaufenes Leerlauf- oder Gesamtbudget (`timeout`), auch wenn die Ursache ein Netzausfall war: Stille ist von einem hängenden Playbook nicht zu unterscheiden. Ein Kanalende ohne Exitstatus (der Remote-Prozess wurde per Signal beendet) bleibt `execution_failed`.

## Vor jeder Mutation: VM-Identität

Der VM-Name ist nur die Suche, nicht der Identitätsbeleg. Portal und Playbooks verwenden die gespeicherte Instance-UUID; die MOID ist der aktuelle Hostgriff und darf sich nach erneuter Registrierung ändern. Eine unbekannte namensgleiche VM blockiert, bis sie auf ESXi umbenannt oder gelöscht oder die Portal-VM gelöscht ist; eine Übernahme gibt es nicht (WM-E2a).

## Ergebnis je VM beim Anlegen

Ein Auftrag, dessen Modus das Anlegen-Playbook ausführt (`create` und `full`), löst seine VM-Auswahl schon beim Einreihen auf und legt in derselben Transaktion je VM eine dauerhafte Zeile in `deploy_create_vm_results` an. Eine leere Auswahl bedeutet damit nie „alle, später entschieden": eine nach dem Einreihen angelegte VM kann einen wartenden Auftrag nicht still erweitern, und bei einem geplanten Start liegen zwischen beiden Zeitpunkten Stunden.

Position und Gesamtzahl folgen ausschließlich `vm_name, id`. Position 7 bezeichnet dadurch in Portal, Protokoll und Wiederholung dieselbe VM. Jede Zeile trägt ihren eigenen Zustand (`pending`, `prepared`, `running`, `succeeded`, `failed`, `uncertain`, `skipped`); `uncertain` ist ausdrücklich kein weicheres `failed`, sondern der Zustand, in dem VirtuSphere den Ausgang nicht kennt, und er hält den Auftrag an, statt mit der nächsten VM weiterzumachen.

Was diese Zeile bewusst NICHT besitzt: das Async-Verzeichnis, die Cleanup-Zähler und den Cleanup-Backoff. Die gehören dem generischen Remote-Handle, an das die Zeile über `remote_execution_id` gebunden ist; eine zweite Kopie hätte die Frage „darf dieses Verzeichnis schon entfernt werden" zwei Eigentümern gegeben.

Ältere Aufträge ohne solche Zeilen bleiben unverändert lesbar. Ein Auftrag ohne materialisierte Zeilen wird mit einer Anweisung abgelehnt, statt still über einen zweiten Pfad zu laufen: Ein Sammel-Playbook gibt es nicht, weil ein zweiter Pfad zum Anlegen ein zweiter Beleg wäre (ADR-0041).

## Der Einzel-VM-Vertrag beim Anlegen

Jeder Modusschritt und jeder Anlegen-Steueraufruf startet `ansible-playbook` mit `PYTHONUNBUFFERED=1` (`lib/ansible_command_modes.php`, `lib/ansible_command_create.php`); der Inventarabruf setzt die Variable nicht. Python puffert seinen stdout blockweise, sobald er kein Terminal ist, und der Bereitstellungsdienst liest über eine SSH-Pipe: ohne das stehen die Ergebniszeilen einer langen Schleife bis zum Prozessende im Puffer. Dann meldete das Protokoll „keine Ausgabe seit …“ über einer Arbeit, die auf ESXi weiterläuft.

Für das Anlegen je VM liegen vier Steuerplaybooks bereit. `createVMPrepare` prüft eine einzelne VM read-only, `createVMLaunch` wiederholt diese Prüfung, vergleicht sie mit dem gespeicherten Ergebnis und startet dann genau einen `vmware_guest`-Aufruf mit `async` und `poll: 0`, `createVMStatus` fragt genau eine Job-ID einmal ab, `createVMCleanup` entfernt gezielt deren Statusdatei. Die Auswahl erfolgt über `portal_vm_id` aus der Serverlist; der Name bleibt Anzeige und ESXi-Suchadresse. Die gemeinsame Identitätsprüfung liegt genau einmal in `create_identity_check_tasks.yml`.

Der einzige maschinenlesbare Rückkanal ist eine Zeile je Steueraufruf:

```text
::virtusphere-create:: v1 <base64url ohne Padding>
```

`emit_create_result.py` erzeugt sie aus einer lokalen Resultatdatei, `lib/ansible_create_protocol.php` liest sie. Beide Seiten kennen dieselben sechs Ereignisse mit exakt denselben Feldern; ein fehlender, doppelter, zu großer oder widersprüchlicher Marker ist ein Protokollfehler und wird nie aus gewöhnlichen Ansible-Zeilen rekonstruiert.

Zwei gemessene Eigenschaften stehen hinter dem Entwurf. Erstens antwortet `async_status` auf eine verschwundene Job-ID mit `finished: true` und, wenn der Aufruf sein Scheitern unterdrückt, mit `failed: false`; ein verlorener Job sähe damit aus wie ein fertiger. Das Status-Playbook entscheidet deshalb an der Anwesenheit der Statusdatei und nicht an der Meldung des Moduls. Zweitens verlangt die gepinnte `community.vmware` einen Mindest-`ansible-core`; die Vorprüfung vergleicht die installierte Collection mit dem Pin und den installierten Kern mit dem, was diese Collection selbst fordert. Ein Host mit der aus dem Vorfall gemeldeten Kernversion fällt dort mit genau diesem Satz auf, statt bei jedem ESXi-Modul unerklärt zu scheitern.

## Wie der Bereitstellungsdienst eine VM anlegt

Der Bereitstellungsdienst arbeitet im Missionsauftrag die materialisierten Zeilen selbst ab, eine nach der anderen. Vor dem ersten Start prüft er die Menge als Ganzes: fortlaufende Positionen, gleiches `total` in jeder Zeile, keine VM doppelt, keine Zeile ohne VM. Danach gilt für jede Einheit dieselbe Folge aus vier Steuerplaybooks: `createVMPrepare` liest den Ist-Zustand read-only, `createVMLaunch` wiederholt diese Prüfung, vergleicht sie mit dem gespeicherten Prepare-Ergebnis und startet dann genau einen `vmware_guest`-Aufruf asynchron, `createVMStatus` fragt dessen Job-ID ab, `createVMCleanup` entfernt deren Statusdatei.

Die nächste VM startet ausschließlich dann, wenn keine Zeile mehr `prepared`, `running` oder `uncertain` ist, und diese Antwort kommt aus den Zeilen, nicht aus dem Gedächtnis des Prozesses. Ein neu gestarteter Bereitstellungsdienst liest deshalb denselben Zustand. Eine unklare Einheit hält den Auftrag immer an; sie ist der einzige Zustand, in dem VirtuSphere den Ausgang auf ESXi nicht kennt, und die nächste VM zu starten hieße, diese Unkenntnis zu überschreiben.

Das Async-Verzeichnis wird nicht zusätzlich gespeichert, sondern aus dem ohnehin deterministischen Arbeitsverzeichnis des Auftrags abgeleitet: `<Arbeitsverzeichnis>/create.vm.<Position>/async` (ab dem zweiten Versuch `create.vm.<Position>.attempt<n>/async`). Dadurch findet ein neu gestarteter Bereitstellungsdienst dieselbe Job-ID ohne zweite Kopie in der Datenbank. Das Gesamtbudget der Anlegen-Strecke ist kein eigener Wert, sondern das SSH-Gesamtbudget; es läuft ab `deploy_jobs.create_started_at` und wird per `COALESCE` genau einmal gesetzt, also nicht durch einen Wiederaufnahmelauf zurückgedreht.

Eine feste Wartezeit nach dem Anlegen gibt es nicht. Jede Einheit wird bis zum Ende gepollt und ihre Live-Identität zurückgelesen; das ist der Beleg, den eine blinde Wartezeit nur ersetzen könnte.

Nach jedem Erfolg bindet **eine** Transaktion die Identität: Auftrag, Ergebniszeile und VM gesperrt, eine leere UUID wird gebunden, eine gleiche UUID frischt nur die MOID auf. Eine abweichende UUID ist nur dann zulässig, wenn die Vorbereitung genau diese gespeicherte UUID live als fehlend nachgewiesen hat (`replaced_instance_uuid`) und das Modul eine neue VM angelegt hat (IDR-P02): Dann übernimmt das Portal die neue Instanz, rotiert die Berichtsgeneration und verwirft die importierten MACs; MECM bleibt ein Schritt für die Bedienperson (altes Gerät löschen, neue MAC importieren lassen, „MECM-ID zurücksetzen“). Jeder gebundene Schreibweg (Anlegen-Erfolg und MAC-Export mit nachgewiesener UUID) hält dabei fest, über welchen ESXi-Zugang und gegen welches Zugangsziel die Identität belegt wurde (`vm_bound_credential_id`, `vm_bound_esxi_host`, Migration 0061); daraus kommt die Host-Warnung vor einem Anlegen auf einem anderen Host (K17, FM-E1). Jede andere abweichende UUID schreibt nichts. Existiert die gebundene VM unter anderem Namen weiter, lehnt die Vorbereitung mit `identity_bound_vm_renamed` ab. Das Anlegen löscht nie eine VM. Eine Belegkombination außerhalb dieser Regeln ist `identity_result_invalid` und damit ein Fehler, keine Auslegung.

Im Auftragsprotokoll erscheint je Einheit eine technische, nicht übersetzte SYSTEM-Zeile:

```text
[7/15] RUN create Backup-12345
[7/15] POLL create Backup-12345
[7/15] DONE create Backup-12345 created
Create summary: total=15 created=14 updated=0 unchanged=0 skipped=0 failed=1 uncertain=0 not_started=0
```

`RUN`, `POLL`, `RETRY`, `DONE`, `FAIL` und `HOLD` sind die Verben; `RETRY` bedeutet, dass die Einheit nach einem Modulfehler erneut versucht wird, `HOLD`, dass diese Einheit den Auftrag angehalten hat. Die Schlüssel der Zusammenfassung bleiben technisch, weil ein Operator sie greppt; die sichtbaren Zähler im Portal kommen aus denselben Zeilen über die Sprachkataloge.

Der Abschluss folgt einer festen Matrix: alles erfolgreich oder übersprungen ergibt `succeeded`, mindestens eine erfolgreiche oder übersprungene Einheit ergibt `partial`, keine ergibt `failed` (`deploy_worker_create_job_status()`). `partial` ist hier eine echte Kategorie und keine gerundete Niederlage: Ein Auftrag, der vierzehn von fünfzehn VMs angelegt hat, hat den Zielhost verändert. Ein erfolgreicher Auftrag, der nur anlegt, stellt den fachlichen Lebenszyklus aus dem gespeicherten Vorzustand wieder her. Bei Fehler oder Abbruch entscheidet für jede VM der K15-Beleg: nicht begonnene Einheiten werden wiederhergestellt, bekannte mutierende Einheiten fehlgeschlagen geführt, und ungeklärte Starts bleiben offen. Ein `full`-Auftrag nutzt dieselbe Regel für Anlegen und die Folgeschritte.

Die Bereinigung verwaister Aufträge schließt `prepared` ohne gespeicherte Startabsicht beim Anlegen als nachweislich nicht gestartet ab; `prepared` mit Startabsicht, `running` und `uncertain` bleiben ungeklärt. Parallel konvergiert sie VM-Zustände nur anhand des aktuellen, exakt zugeordneten Journals. Ein stehengelassenes `running` wäre die Behauptung eines Polls, den niemand mehr ausführt.

Die Protokollaufbewahrung nimmt einen Auftrag aus, solange eine seiner Einheiten `prepared`, `running` oder `uncertain` ist (ZB-05). Die Fernausgabe einer ungeklärten Einheit steht nur im Auftragsprotokoll; sie bleibt erhalten, bis die Einheit freigegeben ist, und altert danach wie jedes andere Protokoll.

Die Anlegen-Karte zählt weiterhin ausschließlich diese Ergebniszeilen. Unter den
Zählern ordnet sie gespeicherte Fehler zusätzlich fachlich ein, ohne den
technischen Code zu verstecken: entfernter Modulfehler, ungeklärte Beobachtung,
ungültige Ergebnisbelege und Identitätskollision sind verschiedene Ursachen.
Ein lokaler Konfigurationsfehler entsteht bereits vor der entfernten Einheit und
steht deshalb im strukturierten Auftragsabschluss, nicht als erfundener
VM-Fehler in der Anlegen-Karte. Eine übernommene Identität ändert nur die aktuelle
Bindung der Portal-VM; eine ungeklärte Einheit und ihre Retry-Sperre bleiben
unverändert.

## Historische Ergebnisse beim Anlegen lesend bewerten

Die Korrektur des Async-Statusvertrags wirkt nur für neue Abfragen. Bereits
gespeicherte Ergebnisse werden deshalb vor jeder Wiederholung zunächst lesend
inventarisiert. Der folgende Befehl verändert weder Auftrag noch VM und stößt
keinen entfernten Lauf an:

```powershell
docker compose exec php php /var/www/html/lib/create_history_review_cli.php --job-id=123
```

Ohne `--job-id` werden alle bekannten Verdachtsformen ausgegeben. Mit
`--before=2026-09-08T12:00:00Z` lässt sich die Liste zusätzlich auf Einheiten
vor einem bekannten UTC-Rolloutzeitpunkt begrenzen. Der JSON-Bericht enthält
Fehlercode und gespeichertes Ergebnis, Prepare-Belege, aktuelle gespeicherte
Identität, Ausführungszeiten sowie den noch vorhandenen Datensatz des gebundenen
Remotehandles. `possible_created_recorded_failed` bezeichnet eine Einheit, bei
der eine neue VM trotz `identity_result_invalid` vorhanden sein könnte.
`possible_module_failure_recorded_unchanged` bezeichnet einen ebenso
mehrdeutigen Erfolg: `unchanged` kann korrekt sein, konnte vor der Reparatur aber
auch einen terminalen Modulfehler verdecken.

Jeder Treffer bleibt ausdrücklich `suspect_only`. Zuerst Auftragsprotokoll und
Remotebelege sichern, dann einen erfolgreichen VM-Inventarabruf für genau die
Zugangsdaten des Auftrags ausführen und Name, MOID sowie Instance-UUID im ESXi
Host Client abgleichen. Dieses neue Inventar belegt nur aktuelle Existenz und
Identität. Es belegt weder das damalige Modulergebnis noch die vollständige
Konvergenz von CPU, RAM, Datenträgern oder Netzwerken. Identitätsübernahme ändert diese
Beleggrenze nicht und hebt eine ungeklärte Anlegen-Einheit nicht auf.

Aus dem Bericht folgt daher keine SQL-Korrektur, kein automatischer Retry und
kein Löschen. Ein nach frischem, zeitlich passendem Inventar nachweislich nicht
vorhandenes Objekt kann ausschließlich über die bereits dokumentierte,
bestätigte Freigabe einer `uncertain`-Einheit behandelt werden. Eine positive
Auflösung einer vorhandenen ungeklärten VM benötigt dagegen den gesonderten,
noch nicht beschlossenen Recoveryvertrag.

## Abbruch und Teilfehler

Ein laufender Abbruch wechselt zuerst auf `cancelling`. Der Auftrag bleibt aktiv und blockiert Löschen oder einen zweiten Missionsauftrag, bis der Bereitstellungsdienst `cancelled` bestätigt oder die Bereinigung verwaister Aufträge einen toten Bereitstellungsdienst sicher konvergiert. Eine MAC-Übernahme zum noch abbrechenden, korrekt zugeordneten Auftrag wird angenommen; nach `cancelled` wird sie abgelehnt und hinterlässt eine sichtbare Spur.

`cancel_requested_at` und `cancel_requested_by` halten unveränderlich die erste normale Anforderung; `cancelled_at` ist der bestätigte Endzeitpunkt. Ein Gruppenabbruch füllt dieselben Felder nur für noch wartende Slots und lässt den laufenden Slot unangetastet. Das Portal joint den Benutzer nur für die Anzeige; nach Kontolöschung bleibt die historische ID sichtbar. `last_error` ist ausschließlich der redigierte Fallback eines echten `failed`-Auftrags. Ergebnis, Abschlussgrund und Abbruch werden zentral aus Status, versioniertem Resultat und diesen Metadaten gerendert.

Mehrere VM-Ergebnisse werden nicht zu einem falschen Gesamterfolg verdichtet. Das Auftragsprotokoll und die Ergebnisdaten unterscheiden erfolgreiche, fehlgeschlagene und nicht ausgeführte Teilziele. Ein Wiederholungsauftrag übernimmt nur den dafür vorgesehenen Umfang.

## Diagnose

Vom Symptom aus führt die [Störungsdiagnose](troubleshooting.md) zur richtigen Portal-Seite, Protokoll-Kategorie und ersten Maßnahme. Die Supportgrenzen für Standalone ESXi und vCenter stehen in der [Deployment-Matrix](../DEPLOYMENT.md); die Begriffe der Kette stehen im [Glossar](../GLOSSARY.md).

## Vorzustand und ESXi-Arbeitsversuch je VM (K15)

Migration 0060 legt `deploy_job_vm_states` an. Jede Zeile gehört genau zu einem
Auftrag und einer VM; ihre dauerhafte `id` bestimmt den jüngsten Auftrags-/VM-Eigentümer
für den Abschluss verwaister VMs. `lifecycle_before` und `mecm_before` werden einmal gespeichert; nur Migration 0070 hat darin `failed` in `deploy_failed` umbenannt.
`marked_deploying` hält fest, ob der Bereitstellungsdienst diese VM in `deploying` gesetzt hat;
`esxi_touched` und `touch_phase` halten einen bestätigten Zugriffversuch fest.
`create_launch_intent` schließt die Lücke zwischen dem Beginn eines Starts beim Anlegen
und dem Speichern seiner Async-ID. Es gibt keine Rückfüllung für alte Aufträge.

`start` und `autostart` schreiben Lifecycle und MECM nie. Bei den übrigen Modi
stellen Fehler, Abbruch, Bereinigung verwaister Aufträge und Abschluss verwaister VMs eine markierte, nicht angefasste VM auf
beide gespeicherten Vorzustände zurück. Eine bestätigte, genau dieser VM
zugeordnete ESXi-Arbeit führt nur diese VM zu `failed/deploy_failed` (Lebenszyklus `failed`, MECM-Achse `deploy_failed`). Dazu zählt ein
dauerhaft zugelassener Zugriffversuch, nicht nur eine bestätigte Änderung.
Erfolgreiche VM-IDs aus der MAC-Übernahme bleiben unangetastet. Der Abschluss verwaister VMs wählt
den jüngsten Journalbesitzer nach `id` und schreibt nur, wenn dessen
Ausführungsgeneration noch aktuell ist. Fehlt das Journal, wird ein historischer
Schaden nicht geraten oder automatisch korrigiert.

Ein- und Ausschalten und Export speichern die per-VM Zulassung synchron vor der ersten
`vmware_guest_info`-Abfrage. Jede VM erhält sie erst unmittelbar vor ihrer
eigenen Abfrage; es gibt keine Sammelrunde über die Auswahl. Ohne exakt passende
Antwort startet diese Abfrage nicht. Der MAC-Reporter verwendet denselben
API-Basis-URL-, TLS-Fingerabdruck- und transienten Retry-Eigentümer wie der Callback.
Beim Export bleibt ein Abfragefehler ein Fehler der einzelnen VM; beim
Ein- und Ausschalten beendet er den Schritt vor der nächsten VM.

Das Anlegen ist ebenfalls pro VM belegt. `pending` oder `prepared` ohne Startabsicht
belegt eine nicht gestartete Einheit. `prepared` mit Startabsicht enthält die
Crashlücke vor einer gespeicherten Async-ID; `running` und `uncertain` belegen
keinen bekannten Abschluss. Diese Zustände bleiben ungeklärt. Eine gestartete
Async-Einheit mit bestätigtem mutierendem Fehler kann nur ihre eigene VM
fehlgeschlagen setzen. `unchanged` und `skipped` stellen den Vorzustand her.

## Ein- und Ausschalten je VM

Das Ein- und Ausschalten beendet für jede geeignete VM Einschalten, Sekundenpause und
hartes Ausschalten, bevor die nächste VM beginnt. Die Sekunden gelten je VM;
Befehlslaufzeiten kommen hinzu. Das Protokoll meldet Position und VM vor und nach dem
Zyklus. Bei Ein-/Ausschaltfehlern endet die Folge; eine unklare Einschaltantwort
berechtigt nicht zum blinden Ausschalten. Bereits laufende oder suspendierte
VMs und VMs mit bekannter WDS-MAC bleiben ausgenommen.

Die Gesamtzeit wächst mit der Zahl der Zyklen. Das bestehende SSH-Gesamtbudget
bleibt wirksam; bei großen Auswahlen und langen Pausen kleinere Aufträge planen.
Ein Prozessabbruch kann das Cleanup verhindern. Betroffene Instance-UUID am
ESXi Host Client prüfen; ein Wiederholen ist kein Beleg des alten Ausgangs.
