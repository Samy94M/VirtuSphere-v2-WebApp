# ADR-0018: Machine-API Rückkanal, Heartbeat & Wartungs-Worker

Date: 2026-07-07
Status: Accepted

## Context

Die MECM-Integration läuft über polling-basierte PowerShell-Skripte (Device-Sync,
Packages-Sync, Autoimporter auf dem SCCM-Server; getinfo/hostname/staticip/disks
auf den ausgerollten Clients). Die WebApp ist heute blind für den realen
Zustand dieser Integration:

- Client-Phasen melden ihren Status nur in die lokale Windows-Registry; der
  Deploy-Fortschritt einer VM ist im Portal nicht sichtbar.
- Stirbt eine Aufgabenplanung auf dem SCCM-Server (Boot-Fehlstart, Absturz,
  manuelles Beenden), fällt das erst auf, wenn Deployments liegen bleiben.
- Es gibt keinen Ort für periodische Wartungsjobs (Retention, aktive
  Erreichbarkeits-Prüfungen); Aufräumarbeiten hängen huckepack an Requests.

Betreiber sind wechselnde Admins ohne SCCM-/Docker-Tiefenwissen; Sichtbarkeit
mit Klartext-Diagnosen ist eine Kernanforderung. Wire-Kontrakte der
bestehenden Machine-Endpoints dürfen nicht verändert werden (ADR-0009,
ADR-0015).

## Decision

1. **Neuer Machine-Endpoint `mecm_report.php`** (eigene Datei nach dem Muster
   von `mecm_updateid.php`, POST-only, JSON):
   - `action=reportPhase`: Clients melden Phasen-Events
     (`getinfo|hostname|staticip|disks` × `started|finished|failed`) per MAC.
     Auth wie `getDeviceInfos` (IP-Allowlist oder MAC-Lookup).
   - `action=heartbeat`: die MECM-Sync-Skripte melden sich je Loop
     (`device-sync|packages-sync|autoimporter`). Auth: IP-Allowlist.
   - Optionaler Shared-Token-Header `X-VirtuSphere-Token`
     (Setting `machine_report_token`; nur geprüft, wenn gesetzt —
     Bestands-Skripte laufen unverändert). Gilt für `action=heartbeat` und das spätere `action=reportRun`
     (siehe Amendment 2026-07-08); `reportPhase` bleibt MAC-authentifiziert.
2. **Zwei neue Tabellen** statt Überladung von `deploy_vm_status_events`:
   `deploy_client_events` (FK auf `deploy_vms`, ON DELETE CASCADE) und
   `deploy_integration_heartbeats` (eine Upsert-Zeile je Quelle). Wertemengen
   als PHP-Konstanten, keine DB-ENUMs. Zeitstempel = Server-`NOW()`.
3. **Portal**: Statusseite `portal/system_status.php` (alle angemeldeten
   Nutzer, read-only) mit Staleness-Ampel je Quelle; Dashboard-Kachel mit
   Worst-Status; Client-Phasen-Panel in der VM-Detailansicht. Der damalige
   Lifecycle-Seiteneffekt von `getDeviceInfos` blieb zunächst unangetastet;
   `mecm_report.php` ruft nie `repo_set_vm_state` (statisch getestet).
4. **Wartungs-Worker** `lib/maintenance_worker.php` als zweiter Loop-Container
   (`maintenance-worker`, Muster `deploy-worker`): aktive
   TCP-Erreichbarkeits-Probe des MECM-Servers (Ziel automatisch aus dem
   letzten Heartbeat, übersteuerbar per Setting), Retention-Jobs
   (Client-Events, Logs, später Paket-Purge; Log-Aufbewahrungsfenster seit
   2026-07-11 nach Kategorie gestaffelt, siehe ADR-0026), Eigen-Heartbeat.
   DB-Zeilen statt
   Heartbeat-Dateien (bewusste Vereinfachung gegenüber dem Lager-Vorbild).
5. **IP-Allowlist wird im Portal pflegbar** (`deploy_accessToWebAPI`,
   Einstellungen, `system.config`) — Wire-Verhalten unverändert.
6. Neue Log-Kategorie `mecm` für Integrations-Audits; kein Tab-Umbau der
   Log-Seite.

## Consequences

- Deploy-Fortschritt und Integrationsgesundheit sind erstmals im Portal
  sichtbar; „Task tot" vs. „MECM-Server offline" ist per Heartbeat×Probe
  unterscheidbar und wird als Klartext-Handlung angezeigt.
- Bestehende Skripte funktionieren unverändert; neue Skript-Versionen senden
  zusätzlich Heartbeats/Phasen (Etappen 4/5).
- VM-Löschung entfernt die Phasen-Historie mit (CASCADE) — konsistent mit der
  Entscheidung, dass MECM der Single Point of Truth für das Geräte-Lebensende
  ist und die WebApp keine Verwaltungssuite wird.
- Ein separater Watchdog und dateibasierte Heartbeats (Lager-Muster) werden
  bewusst nicht übernommen; Selbstheilung der Scheduled Tasks passiert über
  Task-Scheduler-Trigger (Etappe 4), Sichtbarkeit über diese Heartbeats.
- Out of scope: Fern-Neustart der Tasks aus der WebApp (WinRM), Tombstone-/
  Auto-Cleanup in SCCM, System-Hub mit Disk/TLS/OPcache-Karten.

## Amendment (2026-07-17): SFTP-Upload beschränkt, Cancel-Grenze festgeschrieben

Zwei bewusst offen gelassene AP6-Grenzen werden hier abgeschlossen, damit sie
nicht als stillschweigende Annahmen weiterleben:

- **SFTP-Upload-Timeout.** Der Upload der generierten Deploy-Artefakte
  (`ssh_sftp_upload_directory`) hatte nur einen 15-s-Connect-Timeout, danach
  keinen. Ein nach dem Login stockender Transfer hätte den Worker unbegrenzt
  blockiert, dieselbe Form wie der früher ungebremste Exec-Pfad. Neu: ein
  Per-Operation-Read-Timeout (`VIRTUSPHERE_SFTP_OP_TIMEOUT_SECONDS`, 120 s) und
  ein Wall-Clock-Deckel über das gesamte Verzeichnis
  (`VIRTUSPHERE_SFTP_TOTAL_TIMEOUT_SECONDS`, 300 s), vor jeder Datei geprüft.
  Beide sind knapp, weil die Dateien wenige KB groß sind.

- **Cancel-Granularität.** Ein Cancel wird ausschließlich an Schrittgrenzen
  geehrt (`deploy_worker_assert_not_cancelled` zwischen Preflight, Upload und
  jedem Playbook), nie mitten in einem laufenden `ansible-playbook`. Das
  Abschießen eines create/powercycle mitten im Lauf hinterließe die ESXi-Seite
  in undefiniertem Zustand (halb geklonte VM, Power-Operation unbekannten
  Ausgangs), über den kein Folgeschritt mehr korrekt entscheiden könnte. Die
  Obergrenze für einen einzelnen hängenden Schritt ist der Transport-Timeout
  (Idle/Total); Cancel ist kooperativ an den Nähten. Stirbt der Worker nach dem
  Cancel, bevor sein Catch die VMs markiert, räumt der Konvergenz-Sweep (L4)
  die in `deploying` zurückgebliebenen VMs auf.

## Amendment (2026-07-08)

Der Token-Header wird nur noch für die Serverkanäle erzwungen: `action=heartbeat` und
seit dem Nachtrag zu `reportRun` (unten) auch `action=reportRun`. `action=reportPhase`
authentifiziert ausschließlich über IP-Allowlist bzw. bekannte MAC (wie oben unter
Punkt 1 für reportPhase ohnehin vorgesehen) und verlangt nie einen Token.

Grund: Der Rückkanal-Token muss so nur einmalig auf dem langlebigen SCCM-Server
provisioniert werden (Installer). Die ausgerollten Clients melden ihre Phasen
einmalig während OSD und sind flüchtig; ein Token auf ihnen hätte reinen
Anzeige-Datenverkehr geschützt, aber echten Provisionierungsaufwand erzeugt (ohne
Provisionierung hätten die Client-Phasen bei gesetztem Token 401 bekommen). Die
Wire-Form der Endpoints bleibt unverändert; es ändert sich nur, wann ein `401`
zurückkommt. Der Client-Token-Code (`Get-VsReportToken`, `X-VirtuSphere-Token`) wurde
aus den Phasen-Skripten entfernt.

## Amendment (2026-07-23): Systemstatus und explizites MECM-Prüfziel

`portal/system_status.php` bleibt aus Kompatibilitätsgründen die URL, heißt in
Navigation, Überschrift und Hilfe aber **Systemstatus**. Die Aussage „read-only"
in Entscheidung 3 beschreibt den Reportkanal und dessen VM-Lebenszyklus-Grenze,
nicht jede Bedienmöglichkeit der Seite: berechtigte Benutzer dürfen dort sichere
Diagnose- oder Reparaturaktionen wie eine einmalige TCP-Prüfung, einen
ESXi-Inventarauftrag oder eine bestätigte VLAN-Neuzuweisung auslösen.
`mecm_report.php` bleibt trotzdem strikt display-only und ruft weiterhin nie
`repo_set_vm_state()` auf.

## Amendment (2026-08-09): expliziter Client-Ready-ACK bleibt außerhalb

ADR-0019/E3 macht `getDeviceInfos` seiteneffektfrei. Der verbindliche
Client-Ready-POST lebt in `mecm_client_ack.php`, nicht als weitere Report-Action:
er schreibt den Lifecycle und gehört deshalb ausdrücklich nicht in diesen
anzeigenden Kanal. `reportPhase` bleibt best effort; nur der getrennte ACK ist
für `client_getinfo` erfolgskritisch und idempotent wiederholbar.

Die bisher implizite Eingabe „leerer MECM-Host = automatisch" wird im Formular
durch `probe_mode=auto|manual` sichtbar gemacht. Aus Kompatibilitätsgründen bleibt
die Speicherung unverändert: leer bedeutet automatisch, ein Host manuell. Der
Automatikmodus verwendet die Absender-IP des letzten Device-Sync-Heartbeats; der
manuelle Modus verlangt DNS, IPv4 oder IPv6. Ein gemeinsamer Probe-Helfer ist die
SSoT für Ziel, Validierung, IPv6-Socket-URI, Timeout und Fehlerkategorien. Das
Ergebnis liegt versioniert und redigiert in `last_detail`; Migration
`0024_mecm_probe_detail_context` erweitert dafür nur die vorhandene Spalte.

Der Systemstatus trennt MECM-Synchronisation und den Netzwerkpfad. Der
Maintenance-Worker ist ein interner Dienst und beeinflusst den MECM-Gesamtzustand
nicht mehr. Dashboard und Systemstatus lesen denselben request-synchronen
Health-Snapshot. Keine Machine-API- oder PowerShell-Wire-Form ändert sich.

## Amendment (2026-07-23): TCP-445-Probe abgelöst durch Ergebnisberichte und Site-Health

Dieses Amendment löst ausdrücklich die TCP-Probe-Hälfte von **Entscheidung 4**
sowie die Probe-, „Netzwerkpfad"- und `probe_mode`-Teile des unmittelbar
vorstehenden Amendments (2026-07-23, „Systemstatus und explizites MECM-Prüfziel")
ab. Die übrigen Aussagen beider bleiben gültig: Der Reportkanal ist strikt
display-only und ruft nie `repo_set_vm_state()`, der Maintenance-Worker ist ein
interner Dienst ohne Einfluss auf den MECM-Gesamtzustand, `system_status.php`
heißt in der Bedienung Systemstatus, und berechtigte Diagnose-/Reparaturaktionen
(ESXi-Inventarauftrag, VLAN-Neuzuweisung) bleiben erlaubt.

**Warum.** Eine erfolgreiche TCP-Verbindung auf Port 445 (direktes SMB über TCP)
beweist weder MECM-Anmeldung noch SMS Provider, WMI, Aufgabenplanung, Katalog-Sync
oder Autoimporter; Port 445 allein ist kein MECM-Gesundheitsnachweis. Der
offizielle zusammengefasste Site-Zustand steht stattdessen über den SMS Provider
in `SMS_SummarizerSiteStatus.Status` bereit und entspricht Microsofts eigenem
Beispielcode.

**Was sich ändert.**

- Die aktive TCP-445-Probe entfällt vollständig; das Portal baut keine ausgehende
  Verbindung mehr zum MECM-Server auf. Es gibt kein MECM-Ziel, keinen Port und
  keinen `probe_mode` mehr in den Einstellungen, und keine Firewallfreigabe
  Portal → MECM:445 wird mehr benötigt.
- `mecm_report.php` erhält additiv `action=reportRun`; `action=heartbeat` und
  `action=reportPhase` bleiben unverändert. Die drei Sync-Aufgaben melden je Lauf
  `started`/`completed` mit einem Ergebnis (`ok`/`warning`/`fail`/`unknown`). Eine
  vierte Aufgabe „VirtuSphere MECM Site Health" meldet ausschließlich `completed`
  mit dem offiziellen Site-Zustand aus `SMS_SummarizerSiteStatus`: 0 = OK (grün),
  1 = Warnung (gelb), 2 = kritisch (rot), jeder andere Rohwert = unbekannt (grau).
- Migration `0025_mecm_result_reporting` erweitert `deploy_integration_heartbeats`
  additiv (u. a. `last_event`, `last_run_id`, `failure_streak`, `last_summary`);
  es gibt **keinen Backfill**. Bestandszeilen behalten `report_version=1`, ihre
  Alt-Zeitstempel heißen „zuletzt gesehen", nie „letzter Erfolg". Die alten
  Probe-Settings und die historische `mecm-server-probe`-Zeile werden für ein
  Rollback nicht gelöscht, aber von keinem aktuellen Leser mehr verwendet.

**Semantik (festgeschrieben).** `last_event` ist der alleinige Treiber der
Anzeige (Legacy vs. V2, laufend vs. abgeschlossen), nicht `report_version`. Ein
frischer V1-Heartbeat ist gelb „Legacy: Ergebnis nicht bestätigt", auch nach einem
Skript-Rollback. Der Client sendet sequenziell ohne Replay-Queue, deshalb ist die
Ankunftsreihenfolge die Wahrheit; jedes `completed` mit neuer `run_id` wird
übernommen, abgelehnt wird nur wegen Validierung oder Authentifizierung, nie wegen
Reihenfolge. Dedup greift einzig bei identischer `run_id` mit
`last_event='completed'` (idempotentes `200 {deduplicated:true}` ohne Zähler-
oder Zeitstempeländerung). Ein laufender Lauf behält den letzten Abschluss als
Badge und zeigt zusätzlich „läuft seit X"; stale greift erst nach
`max(3 × Intervall, 60 s, VIRTUSPHERE_RUN_GRACE_SECONDS = 600)` (seit dem Amendment
2026-11-04 das Doppelte der zuletzt gemeldeten Laufdauer, falls das größer ist; dieser Anteil ist gedeckelt). Providerfehler
sind grau (unbekannt); Rot ist exklusiv dem MECM-bestätigten kritischen Status 2
vorbehalten. `failure_streak` zählt nur aufeinanderfolgende `fail`-Abschlüsse.
Provider, Site-Code und Berichtsintervall (`MECM_ProviderMachine`,
`SiteHealthIntervalSeconds`) sind Registry-owned in
`HKLM:\SOFTWARE\VirtuSphere\MECM`, keine Portal-Settings. Keine Machine-API- oder
PowerShell-Wire-Form der Bestandsendpunkte ändert sich.

## Amendment (2026-08-26, Etappe 10C): the no-spam rule survives the audit rewrite

Point 6 above introduced the `mecm` category and, with it, the rule that a
heartbeat is telemetry and never an audit row. Etappe 10C restructured every
audit producer in the product, which is exactly the kind of change that quietly
converts a rule into a former rule, so it is restated here with the mechanism
that now carries it.

**No wire change.** `heartbeat`, `reportPhase` and `reportRun` keep their
payloads, their status codes, their token gate and their display-only semantics.
Nothing in this amendment touches the endpoints' contract with the PowerShell
scripts.

**Still no audit row per report.** A successful `heartbeat` and a successful
`reportRun` write nothing to `deploy_logs`. The three sync tasks report on an
interval, so one line per report would bury every real event under thousands of
routine ones. The two branches are read directly by
`AuditProducerContractTest::testNormalHeartbeatsAndRunReportsProduceNoAuditRow`,
which fails the build the moment either grows a producer. `reportRun` may audit
exactly one thing, and only under its own ratchet: the one-time switch from
legacy heartbeats to V2 result reports (`mecm.reporter_upgraded`, result
`recovered`), which fires at most once per source.

**The throttle is structured now.** `machine_api_audit_warning()` no longer
accepts a tag, a message or a category; it takes an event code, an object, a
result, a typed context and a throttle scope, and resolves category and
description through the registry. The throttle key is
(category, event code, scope), the scope is normally the client IP, and the
count of what was swallowed travels in the context as `suppressed_count`
alongside `throttle_seconds` rather than only inside a sentence. A reader that
has to parse prose to learn how many events a line stands for is back at the
free-text audit this replaced.

Two scopes are deliberately not the IP. The client-event cap
(`mecm.client_event_cap_reached`) is scoped per VM, because deploy VMs can
share an address and one VM at its cap must not silence the first cap of
another. The MAC callback rejection is scoped per job for the same reason.

**A refusal is counted by its event, not by its category.** `machine_api` also
holds `machine_api.callback_rejected` and `machine_api.internal_failure`, and
neither says anything about the IP allowlist.
`repo_recent_machine_api_denials()` now matches `machine_api.access_denied`
exactly. Before that, an Ansible callback that raced a cancelled job appeared on
the System status as a refused machine access, and the operator was told to add
a host to an allowlist it was already on. Historical rows carry no event code
and are deliberately not guessed at from their text: a stale legacy row must not
be able to claim a refusal happened in the last day.

**A recovery is announced once per incident window, at most.** The maintenance
worker audits an integration transition only when the state actually changes,
and the benign ok/legacy flutter of a script rollout stays unlogged. Its
category now comes from the registry's closed source map instead of from
"maintenance, or else `mecm`": the first non-MECM source added under the old
rule would have filed its outage in the tab an operator opens to read MECM sync.

## Amendment (2026-08-27, Etappe 10D): local log-sink health stays local

The PowerShell server and client packages now make a temporarily unavailable
file sink visible with one local `Write-Warning` per outage and one local
recovery message. That state is intentionally not another report-channel event:
it does not call `heartbeat`, `reportPhase` or `reportRun`, and the WebAPI does
not create an audit row for it. Otherwise a broken disk or ACL would multiply
network traffic and audit volume at exactly the point where local diagnostics
are already degraded.

The existing report payloads, authentication, status codes, deduplication and
display-only lifecycle boundary are unchanged. A per-process correlation ID is
only an additive `X-VirtuSphere-Correlation` request header on paths that already
send a request. It is diagnostic metadata, not authentication, and it never
causes a request of its own. Pester pins the legacy heartbeat JSON and the
client phase/ready-ACK JSON independently from that header; the audit contract
continues to pin that routine heartbeat and `reportRun` traffic is audit-free.

## Amendment (2026-09-07): exact site identity and bounded timing

The site-health task now reports only the exact `MECM_SiteCode` persisted by
the installer. A missing configured code, no exact row, duplicate exact rows or
an unreadable status is `unknown`; no visible namespace, PSDrive or first row is
allowed to stand in for the configured site. Only raw status 2 is red.

All four PowerShell loops compute and clamp their duration before converting it
to the report contract's integer. A clock step backwards yields zero and a run
longer than the one-day wire bound yields the bound, so the diagnostic path
cannot overflow while reporting the original fault. The interval remains a
cadence setting plus the run time, not a promise of exact wall-clock spacing.

## Amendment (2026-11-03, MX1): per-VM device-sync causes

`mecm_report.php?action=reportDeviceCauses` is a fourth server report, separate
from `reportRun`. `reportRun` stays unchanged: its validator ignores unknown
fields, so a cause list there would be dropped silently by an older portal and
the script could not tell "delivered" from "discarded". The new action is
token-gated like `heartbeat` and `reportRun`, uses the `server_report` IP gate
(role `mecm_server`) and its own 64-KiB body bound, and accepts only a closed V1
body: `schema_version`, a 32-hex `run_id`, `complete` and at most 500 entries
`{vm_id, rollout_revision, code}`, one per VM, each code from the 23 device
codes in `lib/device_sync_cause_constants.php`. The response repeats
`schema_version`, `run_id` and `complete` and counts `accepted`, `stale` and
`unknown_vm`, plus `deduplicated` when the report changed nothing.

`deploy_vm_sync_causes` holds one row per VM, written only by
`lib/repo/vm_sync_causes.php` in one transaction. `complete = true` is the
producer's explicit statement that the report is the whole set after a full
pass, so the rows of other runs are removed with it; `complete = false` only
upserts. Arrival order is truth, as for `reportRun`. Rows expire seven days
after their last observation through the maintenance retention. Like every
routine report it writes no audit row; the fence decides per entry (ADR-0043
Amendment 2). Portal first: an older portal answers the new script with 400 or
413, and the script pauses its reports instead of turning every run yellow.

## Amendment (2026-11-04, AI1): run grace follows the last measured duration

The fixed run grace `max(3 × interval, 60 s, VIRTUSPHERE_RUN_GRACE_SECONDS = 600)`
was shorter than a normal autoimporter scan on the target (906 to 1181 s for
23 folders at a 60 s interval). Every scan turned red after 10 minutes and yellow
again on completion; the maintenance worker logged both transitions, about 160
`integration.state_changed` rows a day in an 11/7-minute rhythm.

A started run is now overdue only after
`max(3 × interval, 60 s, RUN_GRACE, VIRTUSPHERE_RUN_DURATION_GRACE_FACTOR × last completed duration)`,
owned by `virtusphere_run_grace_seconds()` in `lib/status_evidence.php`. The duration is
the `duration_ms` the reporter already sends with `completed`; a `started` report
keeps it, so it is the previous run's length. No per-source number exists, and no
wire field changes. The duration part is capped at
`VIRTUSPHERE_RUN_DURATION_GRACE_MAX_SECONDS` (6 h), so one run that hung and
still completed late cannot hide the next hang for most of a day. Without a
reported duration only the fixed floors apply. Beyond the grace a run ages out
exactly as before: the danger threshold decides between yellow and red.

## Amendment (2026-11-09, MSB): the portal reads the MECM site verdict by part type

**Why.** The site card showed MECM's summarized status 2 with the reporter
liveness words of `heartbeat_badge()`, "Ausgefallen"/"Down" (and "Verzögert"
for status 1), and said nothing about *what* MECM rated critical. On the target
site the whole MECM area was red while distribution points, the distribution
manager and AD system discovery were critical and cloud/service connection parts
had warnings. The user ruled out a list of known systems: the answer has to work
on any site without configuration. The user rates the distribution manager and the
package transfer manager as core parts (without them no content reaches a DP),
so that site stays red, now
with its cause named on the card; the way back to green is repairing or
removing the DPs, and MECM resets its component counts at midnight.

**Wire (additive).** A completed `mecm-site-health` report may carry a
top-level `site_parts` object: `roles` (`SMS_SiteSystemSummarizer.Role`) and
`components` (`SMS_ComponentSummarizer.ComponentName`, tally interval of the
console view "Since 12:00:00 AM") as lists of `{name, status, count}` with
status 1 or 2, at most `VIRTUSPHERE_SITE_PART_MAX_ENTRIES` per list, plus
`omitted` for rows the reporter could not send. Names match
`VIRTUSPHERE_SITE_PART_NAME_PATTERN` (letters, digits, space, `_`, `-`; no dot,
backslash or at sign), so no FQDN, path or account fits; server names and MECM
message texts are never read into the report. A top-level field rather than a
summary key on purpose: an older portal ignores unknown top-level fields (the
reason MX1 needed its own action) but rejects unknown summary keys. Here a
dropped object is harmless, because the old portal simply shows the MECM
verdict, so the new reporter keeps working against it. This portal validates
the object strictly (`Invalid site_parts`, 400; any other source is refused)
and stores it inside `last_summary`; no migration. The outcome/category
binding of the site source is unchanged: the reporter still sends MECM's raw
verdict.

**Assessment (display only).** `lib/mecm_site_assessment.php` holds the one
type table (`VIRTUSPHERE_MECM_SITE_PART_TYPES`): each known role and component
type is a core part or supporting. MECM ok, warning and unknown stay as they
are. MECM critical becomes "limited" (yellow, "Eingeschränkt"/"Degraded") only
when the list is complete (`omitted = 0`), at least one part is critical and
every critical part is a supporting type; an unclassified type, a core part, a
cut list, a missing list or a critical verdict without a critical part keep
"critical" (red). The portal therefore never rates a site better than MECM
without knowing every critical part, and never worse than MECM. A new type is
one table row; the reasons and sources per row are in
`docs/register/2026-11-09-MSB.md`. Types the sources do not settle (for
example `SMS Site System`, `SMS Component Server`) stay unclassified. Service
connection point and cloud components (`SMS_SERVICE_CONNECTOR`,
`SMS_CLOUDCONNECTION`) are supporting: in an air gap they show as degraded and
are never hidden.

**Words.** The site state has its own badge, `mecm_site_badge()`: OK,
Warnung/Warning, Eingeschränkt/Degraded, Kritisch/Critical, Unbekannt/Unknown.
The reporter axis stays separate ("Überfällig"/"Overdue", stale evidence
"Veraltet"/"Stale"). The card adds one line with the counts per kind and a
table of the affected types with their class; what MECM itself reported
("MECM meldet kritisch") stays next to the badge. The group heading and the
Dashboard tile use the same words; the MECM card of the overview strip shows
the worse of integration and site in that group's own words (on equal rank the
integration). In the worst-of roll-ups "limited" ranks as
a warning. This supersedes the sentence "Rot ist exklusiv dem MECM-bestätigten
kritischen Status 2 vorbehalten" of the 2026-07-23 amendment in one direction
only: red still requires raw status 2, but raw status 2 is no longer always red.

**Rollout.** Portal first is not required: either order works. The portal
change shows the new words at once; the counts appear after
`install-VirtuSphere-MECM.ps1 -Upgrade -ServerOnly` brings
`site-health/1.1`.

## Amendment (2026-11-11, SY2): one status vocabulary for every source

The words of the MSB amendment move into the portal-wide status vocabulary
(`lib/status_vocabulary.php`, `docs/ai/reference/portal.md` R59). The verdicts
and thresholds of this ADR do not change; only their words, icons and ranks do.

- The site state keeps its five domain words (OK, Warnung/Warning,
  Eingeschränkt/Limited, Kritisch/Critical, Unbekannt/Unknown). The English
  word for "limited" is now "Limited", the same as in every other area.
- The reporter axis speaks reporter words: an overdue site report is
  "Warnung"/"Warning" (no own word "Überfällig"), stale evidence stays
  "Veraltet"/"Stale", a reporter that never reported is "Keine Daten"/"No data".
  The reporter fact on the card and the internal-services rows use the liveness
  mapping (`heartbeat_badge($state, 'liveness')`): fresh is "Aktuell"/"Current",
  a fail or the danger threshold is "Nicht erreichbar"/"Unreachable".
- Sync result rows use the domain words: `danger` is "Kritisch", `warning`,
  `missing` and `legacy` are "Warnung" (the legend still explains missing and
  legacy), `unknown` is "Keine Daten".
- The MECM card of the System status overview shows two lines, "Datenfluss"
  (worst sync row) and "Standort" (site verdict), like the Dashboard tile,
  instead of the worse of both. Only the headline over the cards takes the worse
  one (`system_status_mecm_overview_tone()`, the integration on equal rank).
- Tones rank on the shared scale through `status_tone_rank()`, which maps each
  tone to the token it stands for: "limited" ranks with "missing", above
  "warning" and below "critical", so a limited site outranks a delayed sync in
  every worst-of roll-up. `virtusphere_heartbeat_state_rank()` itself stays
  token-only.

## Note (2026-11-29): names that changed since

- The report token is stored as `machine_report_token_hash` (SHA-256); a setting
  `machine_report_token` does not exist.
- `deploy_worker_assert_not_cancelled()` no longer exists. Cancellation at step
  boundaries is owned by ADR-0033.
