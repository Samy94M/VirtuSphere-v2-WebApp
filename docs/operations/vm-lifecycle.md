# Lebenszyklus einer VM

Eine VM trägt drei gespeicherte Werte: den Lebenszyklus (`lifecycle_state`), den MECM-Sync (`mecm_sync_state`) und den Stufenwert x/5 (`vm_status`), den die MECM-Schnittstelle liest. Die Phase, die VM-Liste, VM-Übersicht und VM-Editor zeigen, wird beim Lesen aus diesen Werten und weiteren Belegen abgeleitet (`Docker/WebAPI/lib/vm_phase.php`, Referenz R56 in [`docs/ai/reference/portal.md`](../ai/reference/portal.md)); sie wird nicht gespeichert und nicht übertragen. Dieses Dokument zeichnet die Phasen und die beiden Achsen mit ihren Schreibern. Die Portalhilfe zeigt denselben Weg im Abschnitt „Der Weg einer VM“ (Hilfe, Reiter „Missionen und VMs“). Einstieg: [Abläufe](flows.md); die Gesamtkette steht in der [Bereitstellungskette](deploy-chain.md).

## Der Weg einer VM

Eine Phase wird nur für einen Beleg vergeben, der angekommen ist (ADR-0038). Geprüft wird von der höchsten Phase abwärts; es gilt die erste, deren Regel zutrifft. Eine VM kann deshalb Phasen überspringen, etwa wenn der MAC-Export die Bindung und die MAC-Adresse in einem Schritt liefert. Ein fehlgeschlagener Auftrag setzt die Phase nicht zurück; er erscheint als Befund „Auftrag fehlgeschlagen“. Vorlagen-VMs zeigen „Vorlage“ und keinen Befund, weil ihre Mission nie bereitgestellt wird.

```mermaid
flowchart TD
    created[Angelegt] -->|Auftrag markiert die VM| in_progress[In Arbeit]
    in_progress -->|Anlegen oder MAC-Export bindet die VM| on_esxi[Auf ESXi]
    on_esxi -->|MAC-Rückruf des Ansible-Hosts| mac_known[MAC bekannt]
    mac_known -->|Device-Sync meldet die ResourceID| handed_to_mecm[An MECM übergeben]
    handed_to_mecm -->|Client-Ready-ACK| windows_reports[Windows meldet sich]
    windows_reports -->|alle Client-Phasen abgeschlossen| client_done[Client fertig]
    handed_to_mecm -.->|MECM-ID zurücksetzen| mac_known
    windows_reports -.->|MECM-ID zurücksetzen| mac_known
    client_done -.->|MECM-ID zurücksetzen| mac_known
    classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
    class created,in_progress,on_esxi,mac_known,handed_to_mecm,windows_reports,client_done step;
```

Gestrichelt: Rücksprung durch „MECM-ID zurücksetzen“. Scheitert ein Auftrag oder wird er abgebrochen, behält die VM die Phase ihres letzten Belegs: Der Bereitstellungsdienst setzt dann nur die beiden Achsen (Abschnitt „Lebenszyklus“), und hinter dieser Marke lesen die Regeln 4 bis 7 die gespeicherte Stufe (Tabelle unten). Eine fehlgeschlagene VM steht deshalb etwa in „An MECM übergeben“ mit dem Befund „Auftrag fehlgeschlagen“; phasenabhängige Befunde wie „Ausgeschaltet“ können daneben erscheinen, wenn ein frisches Inventar das belegt. Eine VM ohne gespeicherten Beleg ab `3/5 Deployed` fällt auf die Bindung: gebunden „Auf ESXi“, sonst „Angelegt“, während eines Auftrags „In Arbeit“.

| Nr. | Phase | Regel (erste zutreffende von oben) | Beleg und Schreiber |
|---|---|---|---|
| 7 | Client fertig | Regel 6 trifft zu, und jede Client-Phase hat als letztes Ereignis `finished` | Clientereignisse (`Docker/WebAPI/mecm_report.php`, Aktion `reportPhase`, best effort) |
| 6 | Windows meldet sich | Lebenszyklus `os_installed`; hinter einer Arbeitermarke auch die gespeicherte Stufe `5/5 OS Installed` | Client-Ready-ACK (`Docker/WebAPI/mecm_client_ack.php`) |
| 5 | An MECM übergeben | Lebenszyklus `os_installing` oder MECM `registered`; hinter einer Arbeitermarke auch die gespeicherte Stufe `4/5 OS Installing` | Device-Sync mit ResourceID (`Docker/WebAPI/mecm_updateid.php`) |
| 4 | MAC bekannt | Lebenszyklus `deployed` oder MECM `pending`; hinter einer Arbeitermarke auch die gespeicherte Stufe `3/5 Deployed` | MAC-Übernahme (`Docker/WebAPI/db_importMAC.php`) oder „MECM-ID zurücksetzen“ |
| 3 | Auf ESXi | Instance-UUID gebunden | Anlegen-Erfolgscommit oder MAC-Export |
| 2 | In Arbeit | Lebenszyklus `deploying` | Bereitstellungsdienst-Markierung beim Start eines Auftrags |
| 1 | Angelegt | alles andere | Anlegen, Import, Kopie aus einer Vorlage |

Die Regeln 4 bis 6 sind dieselben Prädikate, aus denen die Machine-API den Stufenwert berechnet (`virtusphere_legacy_status_from_states()`). Hinter einer Arbeitermarke (Lebenszyklus `deploying` oder `failed`, beide vom Bereitstellungsdienst gesetzt) gilt zusätzlich die gespeicherte Stufe `vm_status` als letzter Beleg, also das gespeicherte Ergebnis derselben Prädikate (`Docker/WebAPI/lib/vm_phase_evidence.php`, ADR-0008 Amendment 1): Der Bereitstellungsdienst schreibt `vm_status` beim Markieren und beim Fehler nie, und jeder Schreiber eines Belegs schreibt die Stufe zusammen mit dem Lebenszyklus (Abschnitt „Stufenwert x/5“). `1/5`, `2/5` und unbekannte Werte sind kein Beleg; ohne Arbeitermarke entscheidet die gespeicherte Stufe nichts. Die Sortierung nach Phase rechnet dieselbe Regel in SQL (`virtusphere_vm_phase_sql()`).

In Phase 5 läuft die Beobachtung der OS-Installation. Ihre Uhr ist kein Zustand und verschiebt keine Phase: Sie startet von selbst, sobald die VM registriert ist und ein Einschaltbeleg vorliegt (ein Auftrag hat den Startschritt beendet, oder ein frisches ESXi-Inventar zeigt die VM eingeschaltet). Ohne Beleg zeigt die VM den Befund „Einschaltbeleg fehlt“. Regel, Auslöser und der Fall nach „MECM-ID zurücksetzen“ stehen in [VM-Fortschrittsbeobachtung](vm-progress-observation.md#automatischer-start-der-beobachtung).

## Lebenszyklus

Der Lebenszyklus wird nur vorwärts überschrieben, wenn eine MAC-Übernahme kommt: Device-Sync und Client-Ready-ACK lassen einen späteren Zustand stehen (`repo_set_vm_state_forward()`). Der Bereitstellungsdienst markiert eine VM beim Start eines Auftrags aus jedem Zustand außer `deploying`; eine VM mit ResourceID bleibt in einem Modus mit MAC-Ergebnis unmarkiert (`virtusphere_vm_is_mecm_bound()`). Was ein Auftrag angefasst hat, hält das Journal je Auftrag und VM fest (`deploy_job_vm_states`). Endet der Auftrag erfolgreich ohne MAC-Ergebnis, stellt der Bereitstellungsdienst den Vorzustand einer markierten VM wieder her. Fehler und Abbruch entscheidet dieselbe Journalregel je VM (`deploy_worker_apply_locked_vm_journal()`): Hat der Ansible-Host den ESXi-Zugriff auf die VM angemeldet oder gibt es einen ESXi-Async-Job, setzt der Bereitstellungsdienst den Lebenszyklus auf „Fehlgeschlagen“ und die MECM-Achse auf `deploy_failed`, auch beim Abbruch und auch bei einer VM, die er nicht markiert hat; hat der Auftrag sie nicht berührt, stellt er den Vorzustand wieder her, auch beim Fehler; ist der Ausgang eines Anlegens unklar, bleibt sie unverändert mit dem Befund „Anlegen ungeklärt“. Die Phase bleibt in allen Fällen beim letzten Beleg (Abschnitt „Der Weg einer VM“). Dieselbe Regel wenden die Bereinigung verwaister Aufträge und der Abschluss verwaister VMs des Wartungsdienstes an, Letzterer auf eine VM, die nach dem Ende ihres Auftrags noch `deploying` steht. `initializing` hat keinen Schreiber; der Wert bleibt im Katalog, damit ein alter Datensatz einen Namen hat.

```mermaid
flowchart TD
    initializing[In Vorbereitung]
    ready[Bereit] -->|Bereitstellungsdienst markiert die VM, aus jedem Zustand außer Wird bereitgestellt| deploying[Wird bereitgestellt]
    deploying -.->|Erfolg ohne MAC-Ergebnis, oder Fehler oder Abbruch ohne ESXi-Zugriff: Vorzustand, also der Zustand vor der Markierung| ready
    deploying -->|Fehler oder Abbruch nach ESXi-Zugriff| failed[Fehlgeschlagen]
    failed -->|neuer Auftrag| deploying
    deploying -->|MAC-Rückruf| deployed[Bereitgestellt]
    deployed -->|Device-Sync meldet die ResourceID| os_installing[Betriebssystem wird installiert]
    os_installing -->|Client-Ready-ACK| os_installed[Betriebssystem installiert]
    deployed -->|Client-Ready-ACK vor dem Device-Sync| os_installed
    os_installed -.->|MECM-ID zurücksetzen| deployed
    os_installing -.->|MECM-ID zurücksetzen| deployed
    failed -.->|MECM-ID zurücksetzen| deployed
    deployed -->|Fehler oder Abbruch nach ESXi-Zugriff, auch ohne Markierung| failed
    os_installing -->|Fehler oder Abbruch nach ESXi-Zugriff, auch ohne Markierung| failed
    os_installed -->|Fehler oder Abbruch nach ESXi-Zugriff, auch ohne Markierung| failed
    classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
    classDef blocked fill:#fef2f2,stroke:#b91c1c,color:#0f172a;
    class initializing,ready,deploying,deployed,os_installing,os_installed step;
    class failed blocked;
```

Die MAC-Übernahme schreibt `deployed` nur für eine VM ohne ResourceID; eine schon gebundene VM behält ihren Zustand. „MECM-ID zurücksetzen“ setzt eine VM aus jedem Zustand auf `deployed` und den MECM-Sync auf `pending`; abgelehnt wird es für Vorlagen, bei laufendem Auftrag, ohne MAC und ohne gültigen Windows-Hostnamen. Nur wenn die VM schon auf MECM wartet (MECM-Sync `pending`, ohne ResourceID und mit dem gewünschten Namen), ändert der Klick nichts; eine VM in „Fehlgeschlagen“ oder „MECM-Sync offen nach Fehler“ setzt er auch ohne ResourceID zurück.

## MECM-Sync

Die MECM-Achse sagt, wie weit die Übergabe an MECM ist. `registered` schreibt allein der Device-Sync; der Client-Ready-ACK lässt die Achse unverändert (VT-E1 C, ADR-0019 Amendment 4). Ein Fehler oder Abbruch nach ESXi-Zugriff (Journalregel im Abschnitt „Lebenszyklus“) setzt die Achse aus jedem Zustand auf `deploy_failed`, Portalbeschriftung „MECM-Sync offen nach Fehler“: Der MECM-Sync ist nicht gescheitert, er lief nie. Die Machine-API liefert den Wert unter dem Namen `failed` aus (ADR-0019 Amendment 5). Einen MECM-seitigen Fehlerwert gibt es nicht.

```mermaid
flowchart TD
    not_ready[Noch nicht bereit] -->|MAC-Rückruf| pending[Wartet auf MECM]
    pending -->|Device-Sync meldet die ResourceID| registered[In MECM registriert]
    registered -.->|MECM-ID zurücksetzen| pending
    not_ready -->|Fehler oder Abbruch nach ESXi-Zugriff| deploy_failed[MECM-Sync offen nach Fehler]
    pending -->|Fehler oder Abbruch nach ESXi-Zugriff| deploy_failed
    registered -->|Fehler oder Abbruch nach ESXi-Zugriff| deploy_failed
    deploy_failed -->|MAC-Rückruf oder MECM-ID zurücksetzen| pending
    classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
    classDef blocked fill:#fef2f2,stroke:#b91c1c,color:#0f172a;
    class not_ready,pending,registered step;
    class deploy_failed blocked;
```

## Stufenwert x/5

Der Stufenwert hat zwei Quellen. Gespeichert schreiben ihn nur die Schreiber in der zweiten Spalte; die Übergänge des Bereitstellungsdienstes (markieren, Vorzustand, Fehler) ändern nur die beiden Achsen und lassen den gespeicherten Wert stehen. Die Machine-API berechnet den Wert, den der Device-Sync liest, bei jeder Abfrage aus den beiden Achsen (`Docker/WebAPI/mecm-api.php`, `virtusphere_legacy_status_from_states()`). Deshalb zeigt das Portal (Tooltip der Phase, Block „Technisch“ im VM-Editor) für eine VM in Arbeit oder nach einem Fehler den gespeicherten Wert, die Leitung dagegen 1/5. Denselben gespeicherten Wert liest die Phase hinter einer Arbeitermarke als letzten Beleg (Abschnitt „Der Weg einer VM“); Leitung und gespeicherter Wert bleiben dabei unverändert.

| Stufenwert | Gespeichert von | Auf der Leitung, wenn |
|---|---|---|
| `1/5 Initializing` | nie | keine der folgenden Regeln zutrifft (Lebenszyklus `initializing`, `deploying` oder `failed` ohne MECM `pending` oder `registered`) |
| `2/5 Registered` | Anlegen, Import, Kopie aus einer Vorlage | Lebenszyklus `ready` ohne MECM `pending` oder `registered` |
| `3/5 Deployed` | MAC-Übernahme, „MECM-ID zurücksetzen“ | Lebenszyklus `deployed` oder MECM `pending` |
| `4/5 OS Installing` | Device-Sync | Lebenszyklus `os_installing` oder MECM `registered` |
| `5/5 OS Installed` | Client-Ready-ACK | Lebenszyklus `os_installed` |

Die Begriffe stehen im [Glossar](../GLOSSARY.md#vm-statusstufen).
