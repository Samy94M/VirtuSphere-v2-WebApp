# Glossar

Dieses Glossar verwendet die Begriffe so, wie Portal, Machine-API, Ansible und MECM sie verwenden. Anzeigen dürfen übersetzt werden; Wire-Felder und die fünf Legacy-Statusstrings bleiben unverändert.

## VM-Statusstufen

Der Stufenwert x/5 (`vm_status`) ist das Wire-Feld der Machine-API für MECM. Er hat zwei Quellen: die gespeicherte Spalte, die nur die unten genannten Schreiber setzen, und den Wert, den die Machine-API bei jeder Abfrage aus Lebenszyklus und MECM-Sync berechnet (`virtusphere_legacy_status_from_states()`). Die Übergänge des Bereitstellungsdienstes (markieren, Vorzustand, Fehler) ändern nur die beiden Achsen. Das Portal zeigt den gespeicherten Wert als Tooltip der Phase und im Block „Technisch“ des VM-Editors; der Device-Sync liest den berechneten. Die Abläufe zeichnet [Lebenszyklus einer VM](operations/vm-lifecycle.md).

- **1/5 Initializing:** wird nie gespeichert. Die Machine-API liefert ihn, wenn keine spätere Stufe zutrifft (Lebenszyklus `initializing`, `deploying` oder `failed` ohne MECM `pending` oder `registered`); das Portal zeigt für dieselbe VM den gespeicherten Wert, etwa 2/5.
- **2/5 Registered:** gespeichert beim Anlegen, beim Import und beim Kopieren aus einer Vorlage. Der Portal-Datensatz existiert; auf ESXi muss noch keine VM vorhanden sein.
- **3/5 Deployed:** gespeichert, wenn der scoped MAC-Rückruf des Ansible-Hosts angenommen wurde oder „MECM-ID zurücksetzen“ die VM neu vorgemerkt hat. MECM hat noch keine ResourceID bestätigt.
- **4/5 OS Installing:** gespeichert, wenn der MECM Device-Sync ResourceID und Zuordnung zurückgemeldet hat. Die VM kann per PXE in die Task Sequence gehen.
- **5/5 OS Installed:** gespeichert, wenn `client_getinfo` seine Registry-Daten vollständig geschrieben und den Client-Ready-ACK bestätigt bekommen hat. Das belegt nicht, dass Hostname, statische IP und Datenträgerphasen bereits beendet sind; dafür gelten die Client-Phasen im VM-Editor.

### Phasen

Die Phase (Spalte in VM-Liste und VM-Übersicht, Abzeichen im VM-Editor) wird beim Lesen abgeleitet und nie gespeichert oder übertragen. Geprüft wird von oben nach unten; es gilt die erste Phase, deren Beleg vorliegt. Ein fehlgeschlagener Auftrag setzt die Phase nicht zurück, sondern erscheint als Befund.

| Phase | Gilt, wenn | Stufenwert auf der Leitung |
|---|---|---|
| Client fertig | Lebenszyklus `os_installed` und jede Client-Phase hat zuletzt `finished` gemeldet | 5/5 |
| Windows meldet sich | Lebenszyklus `os_installed` | 5/5 |
| An MECM übergeben | Lebenszyklus `os_installing` oder MECM `registered` | 4/5 |
| MAC bekannt | Lebenszyklus `deployed` oder MECM `pending` | 3/5 |
| Auf ESXi | Instance-UUID gebunden | 2/5, nach einem Fehler 1/5 |
| In Arbeit | Lebenszyklus `deploying` | 1/5 |
| Angelegt | alles andere | 2/5, nach einem Fehler 1/5 |
| Vorlage | VM einer Vorlagen-Mission | wird nicht übertragen |

## Auftragsstatus

- **queued:** gespeichert und bereit beziehungsweise für einen späteren Zeitpunkt geplant.
- **running:** vom Bereitstellungsdienst mit Sperre und Lebenszeichen beansprucht.
- **cancelling:** Abbruch angefordert; der Bereitstellungsdienst muss noch einen sicheren Schrittpunkt bestätigen. Der Auftrag gilt weiterhin als aktiv.
- **cancelled:** Abbruch abgeschlossen; spätere Rückrufe werden abgelehnt.
- **succeeded:** alle für den Modus erforderlichen Schritte sind erfolgreich abgeschlossen.
- **partial:** mindestens ein Ziel war erfolgreich und mindestens eines nicht; die Einzelergebnisse sind maßgeblich.
- **failed:** der Auftrag konnte seinen erforderlichen Umfang nicht erfolgreich abschließen.
- **outcome_unknown:** (Anzeige „Ausgang unbekannt“) der Auftrag ist beendet, ohne dass bekannt ist, was der Lauf auf dem Ansible-Host bewirkt hat, etwa nach ausgebliebenem Lebenszeichen oder abgerissener SSH-Verbindung. Vor einer Wiederholung die VMs am Host prüfen (siehe [Störungsdiagnose](operations/troubleshooting.md)).

## Portal-Server

- **Portal-Server:** der Rechner, auf dem das Portal läuft (englisch „portal server“), mit Docker-Stack, Backup-Skripten und Systemuhr. Das Wort gilt in Portal, Hilfe und Doku; nicht „Docker-Host“, „Docker host“ oder „portal host“. Andere Rechner behalten ihren Namen: Ansible-Host, ESXi-Host, MECM-Server.

## MECM und Provenienz

- **Collection:** MECM-Sammlung. VirtuSphere verwendet unter anderem Missions-, Betriebssystem- und Paket-Collections.
- **ResourceID:** MECM-interne numerische Gerätekennung. Sie wird nach dem Import an das Portal zurückgemeldet.
- **Rolloutname (Snapshot):** der Windows-Hostname, den VirtuSphere genau diesem Rollout an MECM und den PXE-Client liefert (`mecm_rollout_hostname`). Er friert mit der ersten Bindung ein und ist weder ein behaupteter Live-Name von Windows noch ein Rücklesewert aus MECM.
- **Rollout-Revision:** monotoner Zähler je VM, den jede mutierende Rückmeldung dieses Rollouts trägt. Eine veraltete oder zukünftige Revision wird ohne Seiteneffekt mit 409 abgewiesen; eine fehlende erst, sobald die VM zurückgesetzt wurde (Revision über 1) oder einen Tombstone trägt.
- **Tombstone:** die beim Reset aufbewahrte vorherige ResourceID (`mecm_previous_id`). Sie hält die nächste Übergabe fail-closed, bis der Administrator das alte Gerät in MECM gelöscht hat; VirtuSphere löscht dort nie.
- **Hostname-Claim:** Zeile in `deploy_vm_hostname_claims`, die einen normalisierten Rolloutnamen genau einer Nicht-Vorlagen-VM zuordnet. Eine VM darf ihren eingefrorenen und ihren neuen Namen gleichzeitig halten.
- **owned:** eine Regel oder Collection ist durch VirtuSphere angelegt oder ausdrücklich adoptiert und darf deshalb innerhalb eines bestätigten Reconciliation-Plans verändert werden.
- **manual:** außerhalb von VirtuSphere angelegt. Eine Regel ohne gespeicherte Provenienz gilt immer als manuell. Solche Regeln werden angezeigt beziehungsweise bewahrt, aber nie still übernommen oder entfernt.
- **Provenienz:** gespeicherter Beleg aus Ziel, Typ, MECM-ID, Herkunft, Akteur und Zeitpunkt. Nur dieser Beleg erlaubt eine automatische Entfernung eigener veralteter Regeln.
- **Reconciliation:** Vergleich von gewünschtem Zustand, eigener Provenienz und tatsächlich vorhandenem MECM-Zustand. Das Ergebnis ist ein Plan aus Hinzufügen, Entfernen, Bewahren und Konflikten.

## Ansible-Belege

- **Manueller Volltest:** auf Klick ausgeführter Gesamttest des gespeicherten Ansible-Zugangs: SSH, Toolchain, SFTP und, sofern konfiguriert, der Aufruf des Portals samt IP-Freigaben. Er wird durch Missionsaufträge nicht erneuert.
- **Veraltet (Ansible-Volltest):** der letzte bestandene oder eingeschränkt bestandene Volltest liegt außerhalb des Gültigkeitsfensters (mindestens `VIRTUSPHERE_ANSIBLE_PREFLIGHT_STALE_AFTER_DAYS` Tage, bei langem Intervall das Doppelte des Intervalls). Das meldet keinen Defekt; der aktuelle Gesamtzustand ist unbekannt. Ein bekannter Fehlschlag bleibt dagegen rot. Nach dem Bearbeiten eines Ansible-Zugangs steht „Keine Daten“, bis ein neuer Volltest vorliegt.
- **Letzter vom Bereitstellungsdienst bearbeiteter Missionsauftrag:** jüngster terminaler, einer Mission zugeordneter Auftrag des Ansible-Zugangs, den der Bereitstellungsdienst mindestens einmal übernommen hat (`attempts > 0`). Er belegt nur den ausgeführten Modus und verweist auf dessen Auftragsprotokoll; missionslose Inventaraufträge, laufende Aufträge und ein vor dem Start aus der Warteschlange abgebrochener Auftrag zählen nicht. Genannt werden der ausgeführte Modus und der **aktuelle** Missionsname, kein Namensschnappschuss des Laufs: nach einer Umbenennung steht dort der neue Name.

## ESXi-Identität und Diagnose

- **MOID:** Managed Object ID; aktueller Griff eines vSphere-Inventarobjekts. Sie kann sich bei erneuter Registrierung ändern und ist allein kein dauerhafter Beleg der Identität.
- **Instance-UUID:** dauerhafte VM-Identität, die vor jeder ESXi-Mutation zusammen mit dem Namen geprüft wird.
- **Adoption (VM):** ausdrücklich bestätigte Übernahme einer vorhandenen VM-Identität. Das Portal bietet sie nicht an; eine namensgleiche fremde VM blockiert, alte Auditzeilen dazu bleiben lesbar.
- **Korrelations-ID:** durchgängige Kennung für eine Portal-Anfrage oder einen Auftrag. Sie verbindet Fehlermeldung, Auftragsprotokoll, Maschinenrückruf und Auditzeile.
- **Trust-Modus `strict`:** ESXi-Zertifikat wird gegen ein CA-Bundle oder ein hinterlegtes Serverzertifikat geprüft.
- **Trust-Modus `legacy_insecure`:** Zertifikatsprüfung ist ausdrücklich abgeschaltet (Anzeige „Ohne Zertifikatsprüfung“). Der Modus gilt für Bestandszugänge, ist für neue Zugänge vorausgewählt und im Portal gekennzeichnet; er ist kein stiller Fallback.

Die Betriebswege stehen in [Go-live](operations/go-live.md), [Störungsdiagnose](operations/troubleshooting.md) und [Bereitstellungskette](operations/deploy-chain.md).
