# Security-Testmatrix: OWASP ASVS 5.0 Level 2 + WSTG

Version 2 (2026-08-09, Härtungskampagne Etappen 9–10; seitdem fortgeschrieben, zuletzt mit SEC1 bis SEC3). Diese Matrix ist der versionierte
Vertrag, WELCHE Sicherheitszusagen das Projekt prüft, WO der Beweis liegt und
was offen ist. Sie behauptet nichts, wofür kein Test, Gate oder dokumentierter
manueller Schritt existiert. Statuswerte: **automatisiert** (läuft in einer
Lane), **manuell** (dokumentierter Abnahme-Schritt), **offen** (gebucht, mit
Etappe), **n. a.** (mit Begründung).

Scope-Anker: LAN-only-Portal ohne Self-Service-Registrierung, ohne OAuth/SSO,
ohne Zahlungs-/Mandantenlogik. ASVS-Kapitel zu Föderation, Mobile/WebRTC und
GraphQL sind n. a. (Funktionalität existiert nicht).

## V2/V6 Authentifizierung

| Zusage | Status | Beweis |
|---|---|---|
| Passwort-Policy konfigurierbar, Minimum serverseitig erzwungen | automatisiert | `PasswordPolicyTest`, `users.php`-Handler; E2E `crud-users.spec.js` (create/reset erzwingen Policy-Länge) |
| Kein Klartext-Passwort in DB (password_hash/PASSWORD_DEFAULT) | automatisiert | `crud-users.spec.js` (Hash-Wechsel-Beweis), Repo-Grep-Verbot roher Passwortspalten (GROK Forbidden Patterns) |
| Lockout: lokale Sperre je Name und Quell-IP, AD-Name je Name über alle IPs (SEC3, C-04c), Zähler nur mit Namensschlüssel (HMAC) + IP-weite Drossel (15 min) + nginx-Drossel nur auf `login.php` (5 r/s, Burst 20, SEC1) | automatisiert | `AuthAuditTest` (Integration, login_attempt/ip_locked-Pfade, andere Adresse bleibt frei, kein Name im Zähler); `DirectoryAuthStateTest` (AD-Budget über IPs); `HttpsConfigTest` (Drossel in beiden nginx-Blöcken, nur Login); Entsperr-Flow E2E `crud-users.spec.js` clear_lock |
| Erstanmeldung erzwingt Passwortwechsel | automatisiert | `crud-users.spec.js` (must_change_password nach create/reset) |
| Generische Fehlermeldung bei Login-Fehlschlag (kein User-Enumeration-Orakel), auch beim Fehlversuch, der die Sperre auslöst, und bei gleicher Vergleichszeit (SEC1) | automatisiert | `AuthAuditTest` (`testTheLimitAnswersAlikeForAKnownAndAnUnknownName`), `AuthBlindHashTest` (Blind-Hash mit Kosten von `PASSWORD_DEFAULT`), `PhaseCContractTest` (generische Envelope) |
| Credential-Rotation des kompromittierten Alt-Kontos (functions.psm1-Fund) | erledigt (28.11.2026) | Betreiberangabe vom 29.11.2026: Konto entfernt, Passwort nirgends sonst in Gebrauch (`docs/operations/go-live.md`, Schritt 0); Historie dokumentiert in `.gitleaks.toml` |

## V3 Session-Management

| Zusage | Status | Beweis |
|---|---|---|
| Session-ID-Rotation beim Login (Fixation) | automatisiert | `session.use_strict_mode` + `session_regenerate_id` gepinnt durch `SessionHardeningContractTest`; Browser-Beweis der Rotation E2E `session-security.spec.js` (gepflanzte ID wird beim Login ersetzt) |
| Keine Sessiondatei für anonyme Anfragen (Speicherflut, SEC2 C-02) | automatisiert + gemessen | Bootstrap setzt nur fort, legt nie an; leere Sitzung wird sofort verworfen; Anmeldeformular mit signiertem Double-Submit-Token statt Sessiontoken (`lib/login_csrf.php`, `LoginCsrfTest`, `SessionHardeningContractTest::testAnonymousRequestsOpenNoSession`, E2E `session-security.spec.js`); gemessen 04.11.2026: 20 Formulare, 20 erfundene Cookies, 3 Fehlversuche je 0 Dateien, Anmeldung 1, Abmeldung 0 |
| Cookie-Flags HttpOnly/SameSite=Strict/use_only_cookies/kein trans_sid | automatisiert | `SessionHardeningContractTest` (INI-Ebene) + Bootstrap-Cookie-Params |
| Secure-Flag dynamisch ab TLS | automatisiert | ADR-0027-Pfad, `HttpsConfigTest` |
| Session-Datei überlebt die längste konfigurierbare Sitzung (gc_maxlifetime) | automatisiert | `SessionHardeningContractTest` (Konstante gegen INI) |
| Serverseitiger Ablauf (session_expires_at), Verlängerung via session_ping | automatisiert | Settings-Wert E2E `settings-flow.spec.js`; erzwungener Re-Login nach Ablauf E2E `session-security.spec.js` (Session-Datei gealtert, kein Client-Timer) |
| CSRF-Token sessiongebunden (Anmeldeformular: an sein Cookie gebunden, HMAC unter APP_KEY, SameSite=Strict), POST ohne/mit fremdem Token abgelehnt | automatisiert | E2E `rbac-csrf.spec.js` (400 + unversehrte DB-Zeile), `PortalPostGuardContractTest` (jede Seite läuft durch den Guard) |
| Logout invalidiert serverseitig (Back-Button zeigt nichts Geschütztes) | automatisiert | E2E `session-security.spec.js` (destroy + Clear-Site-Data; direkter GET 302, Back+Reload landet am Login) |

## V4 Access Control

| Zusage | Status | Beweis |
|---|---|---|
| Sichtbarkeit == Handler-Berechtigung (statisch) | automatisiert | `PermissionParityTest` |
| Direkter POST mit unberechtigter Rolle wird abgelehnt (403), keine Writes | automatisiert | E2E `rbac-csrf.spec.js` (users.manage, catalog.write) |
| Anonymer POST landet am Login (302), keine Writes | automatisiert | E2E `rbac-csrf.spec.js` |
| Seiten-403 je Rolle (users/settings/logs für user-Rolle) | automatisiert | E2E `health-matrix.spec.js` (denied-Matrix) |
| IDOR: IDs werden gegen Mission/Besitzer-Scope geprüft (vm_id∈mission, job∈mission) | automatisiert | Repo-Guards (`repo_reset_vm_mecm_id`, `db_importMAC` 409-Pfad) + `MacImportCallbackTest`; Portal-Handler mit Scope-Checks |
| Machine-API: IP-Allowlist; optionaler Token nur für den Report-Rückkanal; frühere Desktop-Token-Pfade bleiben 404 | automatisiert | `MachineApiWireTest`, `MachineApiDenialTraceTest`, Restore-Drill-Smoke; ADR-0035 |
| ESXi-Schreibzugriffe binden Name an Instance-UUID; ein fremder Namenszwilling blockiert, bis er auf ESXi umbenannt oder gelöscht oder die Portal-VM gelöscht ist; es gibt keine Übernahme, ein nachgebauter `adopt_vm`-POST ändert nichts; nur der eigene Create bindet, auch als Ersatz einer extern gelöschten gebundenen VM (IDR-P02) | automatisiert | `AnsibleVmIdentityContractTest`, `VmIdentityCollisionTest`, `DeployCreateReplacementTest`, `MacImportCallbackTest`, E2E `deploy-actions.spec.js`; ADR-0036 mit Nachtrag WM-E2a |

## V5 Input-Validierung / Injection

| Zusage | Status | Beweis |
|---|---|---|
| SQL nur über Prepared Statements | automatisiert | GROK Forbidden Patterns + contract-reviewer; PHPStan-Lane |
| Feld-Validierungsmatrix (Länge, Format, Unicode, Grenzen) | automatisiert | `ValidatorRulesTest`, `DomainInputPatternTest`; feindliche Wertematrix je Render-Kontext E2E `field-roundtrip.spec.js` |
| YAML-Injection: Benutzerwerte bleiben Skalare, nie Struktur | automatisiert | `AnsibleServerlistYamlSafetyTest` + `yaml-roundtrip`-Gate (semantischer Parser-Beweis mit feindlicher Golden-Mission) |
| Kommando-/SSH-Injection: Benutzertext erreicht Remote-Ausführung nur als YAML-Skalar in Dateien, nie im Kommando | automatisiert | `AnsibleServerlistYamlSafetyTest` + `AnsibleStepMarkerTest` (Kommandoketten-Kontrakt), `AnsiblePlaybookHygieneContractTest` |
| Upload-Validierung: Zertifikat (PEM/Größe/Schlüssel-Match), Mission-Import (JSON/Tiefe/Version/Größe/TTL, Feldvalidierung im Dry-Run und erneut im Schreibpfad) | automatisiert | `HttpsConfigTest` (Parser + Fixtures) + E2E `https-flow.spec.js` (Nicht-PEM-Ablehnung), `mission-transfer.spec.js` (Nicht-JSON-Ablehnung), `MissionTransferRoundTripTest`, `MissionImportPreviewErrorContractTest` |
| Mission-Import Strukturvalidierung: Listenform per `array_is_list()`, bekannte Feldlisten als einzige Projektion, unbekannte Felder (MAC, IDs, Laufzeitstatus) wirkungslos, kaputte Form mit Position gemeldet statt still gecastet | automatisiert | `MissionTransferDocumentTest`, `MissionImportShapeContractTest` (Vorschau-Zählung gleich Schreibmenge, blockiertes Dokument schreibt nichts) |
| Mission-Import Uploadgrenzen: `MAX_FILE_SIZE` als Frueherkennung, serverseitige Größenprüfung gegen die Konstante, geordnete Puffer App < PHP-Upload < POST < nginx (beide nginx-Quellen gleich) | automatisiert | `MissionImportUploadLimitContractTest` (positiv, negativ und Zero-Match belegt), Laufzeitbeleg per `ini_get` im neu gebauten Container (`docs/QA.md`) |
| Mission-Import Sitzungsisolation: ein aktiver Handoff je Sitzung, Token-Mismatch löscht fremden Zustand nie, exakte TTL-Grenze, korrupter Zustand still bereinigt | automatisiert | `MissionImportPortalTest` (reine Statusfunktion), `MissionImportPreviewErrorContractTest` (jeder Status an einen sichtbaren Ausgang und an seine Löschregel gepinnt), E2E `mission-transfer.spec.js` |
| Mission-Import Fehlerausgabe: erwartbare Datei-/Namens-/TTL-Fehler lokalisiert und ohne Protokollzeile, unerwartete Fehler nur als Referenz plus genau eine Serverdiagnose ohne Payload, Token, Dateiname oder Temp-Pfad | automatisiert | `MissionImportPortalTest` (Sentinel-Prüfung der Logzeile), `MissionImportPreviewErrorContractTest` (Trennung erwartet/unerwartet, Argumentform der Diagnoseaufrufe) |
| XSS: kontextgerechtes Escaping, CSP mit Nonce, keine Inline-Handler | automatisiert | `lint-csp-patterns`-Gate, E2E `health-matrix.spec.js` (keine CSP-Violations), `field-roundtrip.spec.js` (Script-Payload bleibt Text) |
| Log-Injection: CR/LF-Kollaps + Längenbegrenzung vor Audit-Zeilen | automatisiert | `audit_snippet()` + `AuditEventsTest` |
| CSV-Formel-Injection im heruntergeladenen Artefakt erneut geprüft | automatisiert | `PortalCsvExportTest` (Guard isoliert) + E2E `csv-injection.spec.js` (jeder Formel-Lead im heruntergeladenen VM-CSV neutralisiert) |

## V7/V8 Krypto & Datenschutz

| Zusage | Status | Beweis |
|---|---|---|
| Credentials at rest: libsodium mit APP_KEY; falscher Schlüssel scheitert erwartbar | automatisiert | Restore-Drill (`tests/tools/restore-drill-probe.php`: Entschlüsselung mit richtigem, Scheitern mit falschem APP_KEY) |
| Secrets nie im Klartext zurückgerendert (value leer/maskiert) | automatisiert | `credentials.php`-Markup + E2E-CRUD (Editor zeigt Platzhalter) |
| TLS: Admin-Upload-Flow, HSTS-Toggle, Redirect-Guards | automatisiert | ADR-0027-Tests + E2E `https-flow.spec.js` |
| ESXi-TLS: neue Zugänge strikt; Bestandszugänge sichtbar Legacy; Aktivierung erst nach echtem Zertifikatstest, kein stiller Fallback | automatisiert + manuell | `EsxiTrustModeTest`, `EsxiTrustModeIntegrationTest`, E2E `crud-credential.spec.js`; echter Hostwechsel in `PRE-SHIP-CHECKLIST.md` |
| Private-Key-Dateirechte 0600 vor Sichtbarkeit | automatisiert | `https_write_material` + `HttpsConfigTest`; Restore-Drill prüft Rechte im Config-Archiv |

## V10/V14 Fehlerbehandlung, Logging, Konfiguration

| Zusage | Status | Beweis |
|---|---|---|
| Generische Fehlerseiten/-envelopes ohne Stacktrace/SQLSTATE; Details unter `VIRTUSPHERE_DEBUG` nur für CLI und Loopback-Clients (SEC2 C-13) | automatisiert | `PhaseCContractTest`, `MachineApiErrorShapeContractTest`, `DebugLoopbackTest`; Fault-Beweis TESTPLAN 4.3 |
| Keine exakten Komponentenversionen nach außen (X-Powered-By, Server, health.php) | automatisiert | `VersionExposureContractTest` (Fast) + `health-contract`-Gate (Laufzeit) |
| Security-Header auch auf nginx-eigenen Antworten (403/404) | automatisiert | Header-Maps in `default.conf`; `health-contract`-Gate (nginx -t + Exposure) |
| Interna nicht erreichbar (/lib,/vendor,/tests,/logs → 403) | automatisiert | `health-contract`-Gate (/tests=403) + nginx deny-Regeln |
| Audit-Log für Auth-, Rechte- und CSRF-Ereignisse | automatisiert | `portal_guard_post`/`portal_forbid` + `AuditEventsTest`; E2E-Ablehnungen erzeugen Audit-Zeilen |
| Eine 16-stellige Korrelations-ID verbindet Portal-/Machine-API-/Worker-/PowerShell-Ereignisse und wird vor Ausgabe redigiert | automatisiert | `CorrelationIdTest`, `CorrelationTraceTest`, `ExceptionTraceRedactionTest`, Pester `VirtuSphere.RunReport.Tests.ps1` |
| Secret-Scan über volle Git-Historie, null unerklärte Funde | automatisiert | `secret-scan`-Gate (Release-Lane), Allowlist-Vertrag `.gitleaks.toml` |
| Dependency-/Image-CVE-Gates, SBOM, Digest-Pins | automatisiert | composer audit (Fast); `sbom`- und `image-cve`-Gates (Release-Lane, Trivy/Syft mit befristeten Ausnahmen in `.trivyignore.yaml`) |
| Container-Härtung gepinnt (read_only, cap_drop, no-new-privileges, Dienste ohne Capability nicht als root: beide Worker uid 33, SEC2 C-06) | automatisiert | Compose gesetzt; `compose-hardening`-Gate in allen Lanes (`scripts/check-compose-hardening.ps1`, `[compose.worker-user]`) |
| PHP-FPM sperrt Prozessstart, `mail`, `phpinfo` und Quelltextausgabe (`disable_functions` im Pool, CLI-Worker unberührt, SEC2 C-11) | automatisiert + gemessen | `FpmDisabledFunctionsContractTest` (FPM-Einstiegspunkte und ihre Closure abgeleitet, Laufzeitpakete aus `composer.lock`); gemessen 04.11.2026: FPM `Call to undefined function exec()`, CLI unverändert |

## WSTG-Zuordnung (Kurzindex)

| WSTG-Bereich | Abdeckung |
|---|---|
| ATHN (Authentication) | V2-Zeilen oben; Drossel-/Lockout-Tests, generische Fehler |
| SESS (Session) | V3-Zeilen; CSRF-Laufzeitmatrix `rbac-csrf.spec.js` |
| ATHZ (Authorization) | V4-Zeilen; `PermissionParityTest` + Laufzeit-403-Matrix |
| INPV (Input Validation) | V5-Zeilen; YAML/SQL/XSS/Log-Injection-Beweise |
| CRYP (Cryptography) | V7-Zeilen; libsodium + TLS-Flow |
| ERRH (Error Handling) | V10-Zeilen; PhaseC-Contract |
| CONF (Configuration) | Versionsoffenlegung, deny-Regeln, Secret-Scan, Compose-Härtung und Digest-Pins |
| BUSL (Business Logic) | Deploy-Statusmaschine (ADR-0030/0033), VM-Identität ohne Übernahme (ADR-0036, Nachtrag WM-E2a), Idempotenz-/409-Beweise `MacImportCallbackTest` |
| CLNT (Client-side) | CSP-Nonce-Contract, keine Inline-Handler, `health-matrix` Konsolen-/CSP-Scan |

## Pflege

Eine neue Sicherheitszusage bekommt eine Zeile MIT Beweisort, bevor sie
behauptet wird; ein neuer offener Punkt nennt die Etappe, die ihn schuldet.
Historische Läufe/Zahlen gehören in QA-Artefakte, nicht hierher.
