# Active Directory über LDAPS

VirtuSphere kann ausdrücklich importierte AD-DS-Konten über LDAPS anmelden. Die
Rolle, Aktivierung und Zulassung eines Kontos bleiben im Portal. Es gibt weder
automatische Provisionierung noch Gruppen-Mapping, lokales Ersatzpasswort oder
unverschlüsseltes LDAP.

## Voraussetzungen und Freigabegrenze

- Das Portal läuft mit aktiviertem HTTPS und HTTP-zu-HTTPS-Umleitung.
- Mindestens ein aktiver lokaler Administrator bleibt als Notzugang erhalten.
- Jeder Domänencontroller ist über einen FQDN erreichbar, der im Zertifikat
  enthalten ist. Der Standardport ist 636.
- Das hinterlegte CA-Bundle enthält die vollständige Vertrauenskette. Private
  Schlüssel und zusätzlicher Text werden abgewiesen.
- Das Suchkonto darf die benötigten Benutzerattribute und RootDSE lesen. Es
  benötigt keine administrativen Rechte. Pflicht sind unter anderem
  `objectGUID`, `userPrincipalName`, `userAccountControl` und `pwdLastSet`;
  fehlt eines davon oder ist es unlesbar, lehnt das Portal den Eintrag als
  `invalid_response` ab. Das berechnete Attribut
  `msDS-User-Account-Control-Computed` liefert die Kontosperre; fehlt es, gilt
  das Konto nur als nicht gesperrt erkannt.
- Die Sperrschwelle der AD-Kennwortrichtlinie passt zur Drossel des Portals:
  `5 × aufgerundet(Beobachtungsfenster / 15 min)` muss kleiner sein als die
  Schwelle (5 Fehlversuche je Name im 15-Minuten-Fenster des Portals). Sonst
  kann das Portal mit Fehleingaben ein AD-Konto sperren. Gate 0B prüft das in
  Schritt D7.
- Die Prüfungen aus
  `docs/audits/2026-08-13-ldaps-target-ad-validation-protocol.md` sind für jeden
  Ziel-DC dokumentiert. Vorher ist die Funktion nicht für Produktion freigegeben.
  Die nur lesende TLS-Probe dazu ist `scripts/gate0b-tls-probe.php`.

Die aktuelle Ausbaustufe prüft Zertifikatskette, Servernamen, Gültigkeitszeit,
Server-Auth-Eignung und TLS ab Version 1.2. Sie lädt zur Laufzeit keine OCSP-
oder CRL-Daten. Deshalb gehören rechtzeitige Zertifikatsrotation und kurze,
kontrollierte Zertifikatslaufzeiten zum Betriebskonzept.

## Einrichtung

1. Unter **Benutzer > Active Directory** Suchkonto als UPN, Passwort, CA-Bundle
   und optional die eingeschränkte Benutzer-Suchbasis speichern.
2. Einen beschreibbaren Domänencontroller mit seinem Zertifikats-FQDN
   hinzufügen, testen und aktivieren. RODCs werden nicht unterstützt.
3. Weitere Controller in gewünschter Priorität hinzufügen und ebenfalls testen.
4. Benutzer suchen, einzeln importieren, Rolle wählen und Aktiv-Status prüfen.
5. Die Verzeichnisanmeldung aktivieren. Der Server prüft HTTPS, Umleitung,
   lokalen Notfalladmin und mindestens einen für die aktuelle Revision
   freigegebenen Controller erneut.

Jede Änderung an Suchkonto, Passwort, CA oder Suchbasis erzeugt eine neue
Konfigurationsrevision. Frühere Controllerprüfungen gelten dann nicht mehr.
Ein Suchkonto-Passwort mit Nullzeichen oder über der Längengrenze
(`VIRTUSPHERE_DIRECTORY_PASSWORD_MAX_BYTES`) weist das Formular ab.

## Anmeldung

AD-Konten melden sich mit ihrem UPN (`name@domäne`) an; die Anmeldeseite zeigt
diesen Hinweis unter dem Namensfeld, sobald die AD-Anmeldung verfügbar ist.
Ein Name ohne UPN-Form, ein leeres Passwort, ein Passwort mit Nullzeichen oder
über der Längengrenze endet vor jedem DC-Kontakt und ohne Zählerstand mit
„ungültig“. So erreicht keine offensichtlich unbrauchbare Eingabe den DC und
dessen Fehlversuchszähler.

Lehnt der DC das Benutzerpasswort ab, sieht der Benutzer immer dieselbe
Meldung. Das Sicherheitsprotokoll nennt zusätzlich den typisierten Grund aus
dem AD-Unterschlüssel: Anmeldedaten ungültig, Passwort abgelaufen, Passwort
muss geändert werden, Konto gesperrt, deaktiviert, abgelaufen oder außerhalb
der Anmeldezeiten. Den Diagnosetext des DCs speichert das Portal nie; es
liest nur den Unterschlüssel daraus.

## Betrieb und Störungen

Der Systemstatus zeigt Aktivierung, Revision, Anzahl einsatzbereiter Controller,
den letzten erfolgreichen Kontakt sowie pro Controller Priorität, letzten Test,
letzten Erfolg, Zertifikatsablauf und einen Zustand: OK, Warnung (Zertifikat
läuft bald ab), Kritisch, Veraltet oder Keine Daten (nicht aktiv oder für die
aktuelle Revision nicht getestet). Die Gesamtanzeige heißt Deaktiviert bei
ausgeschalteter AD-Anmeldung; Kritisch ohne einsatzbereiten Controller, bei
abgewiesenem Suchkonto oder wenn alle einsatzbereiten Controller Kritisch
sind; OK nur, wenn alle einsatzbereiten Controller OK sind und kein
aktivierter Controller für die aktuelle Revision ungetestet ist; in jedem
anderen Fall Eingeschränkt (zum Beispiel bei veralteten Controllern oder einem
noch ungetesteten aktivierten Controller). Ohne gespeicherte Konfiguration
erscheint der Bereich nicht. Die Hilfe (Systemstatus-Tab) erklärt dieselbe
Legende. Detailereignisse stehen im
Sicherheitsprotokoll in der Kategorie `directory`; Secrets, Benutzerpasswörter,
DNs und rohe LDAP-Fehler werden dort nicht gespeichert.

Den Zertifikatsablauf je Controller schreibt jeder manuelle Test. Zusätzlich
liest das Portal das Zertifikat nach einem erfolgreichen Verzeichniskontakt
(Anmeldung, Sitzungsprüfung oder Suche) höchstens einmal am Tag je Controller
und Revision über einen eigenen TLS-Handshake neu. Ein erneuertes
DC-Zertifikat erscheint dadurch spätestens am Folgetag mit dem neuen Ablauf.
Liegt der gespeicherte Ablauf in der Vergangenheit, gab es danach aber einen
erfolgreichen Kontakt, hat der DC offensichtlich ein neues Zertifikat: Der
Controller steht dann auf „Veraltet“ statt „Kritisch“, bis der nächste Test
oder Lesevorgang den neuen Wert liefert. Ein Ablauf nach dem 19.01.2038
wird als dieses Datum gespeichert und angezeigt (Grenze der Datenbankspalte);
die Ablaufwarnung kommt dadurch höchstens zu früh.

Eine technische Störung (Verbindung, TLS, Timeout) darf auf den nächsten
priorisierten Controller ausweichen. Jede Antwortwartezeit ist durch die
verbleibende Frist der Anfrage begrenzt; ein DC, der nach einem
TLS-1.2-Handshake schweigt, kostet höchstens diese Frist und gilt dann als
`timeout`. Nach einem TLS-1.3-Handshake greift diese Frist in libldap nicht:
Ein solcher DC hält die Anfrage bis zur FPM-Grenze von 300 s (unten; im
Release 2026.11.8 enthalten, auf Systemen mit älterem `php`-Image erst nach
dem Update), ohne Wechsel zum nächsten Controller. Gemessen im QA-Netz: mit TLS 1.2 Ende nach 3,0 s bei 3 s Frist,
mit TLS 1.3 kein Ende. Ursache: Nach dem TLS-1.3-Handshake wecken die
Session-Tickets des Servers das Warten in libldap, danach liest libldap
blockierend (OpenLDAP 2.6 `libraries/libldap/result.c`; PHP 8.4 ruft Bind und
Suche ohne eigene Frist auf, php-src `ext/ldap/ldap.c`). Das ist ein seltener
Fehlerfall (DC-Dienst hängt bei offener Verbindung); TLS 1.3 bleibt nach
Nutzerentscheid vom 09.11.2026 erlaubt. Eine
abgewiesene Benutzeranmeldung wird nicht gegen weitere Controller wiederholt.
Wird stattdessen das Suchkonto abgewiesen, öffnet sich der revisionsweite
Circuit Breaker, damit das Konto nicht durch automatische Wiederholungen
gesperrt wird. Der Systemstatus nennt dann den Grund: Passwort falsch,
Passwort abgelaufen oder muss geändert werden, Konto deaktiviert oder
abgelaufen, Konto gesperrt. Den Grund im AD beheben, das Passwort
gegebenenfalls neu speichern und einen Controller manuell erfolgreich testen,
um automatische Versuche wieder freizugeben. Ein Suchkonto mit ablaufendem
Passwort braucht deshalb einen Wechseltermin im Betriebsplan.

Als harte Obergrenze beendet PHP-FPM jede Portalanfrage nach 300 s
(`request_terminate_timeout`, gleich dem `fastcgi_read_timeout` von nginx).
Anfragen über 30 s meldet FPM mit Skriptnamen im Containerlog
(`docker compose logs php`, Meldung „executing too slow“). Eine eigene
Slowlog-Datei unter `logs/` gibt es nicht, weil der FPM-Master ohne
Dateirechte-Übersteuerung und ohne ptrace läuft; deshalb enthält die Meldung
auch keinen Backtrace. Die Grenze ist im `php`-Image des Release 2026.11.8
enthalten; ein System mit älterem Image hat sie erst nach dem Update. Ein sehr langsamer Client beim Herunterladen eines großen
vollständigen Auftragsprotokolls kann sie ebenfalls erreichen; der Download bricht dann ab.

## Sitzungsprüfung

Bestehende AD-Sitzungen werden regelmäßig
(`VIRTUSPHERE_DIRECTORY_SESSION_RECHECK_SECONDS`) über die unveränderliche
`objectGUID` mit dem Suchkonto geprüft. Bei jeder Anmeldung merkt sich die
Sitzung `pwdLastSet`; ältere Sitzungen ohne diesen Wert übernehmen ihn bei der
ersten erfolgreichen Prüfung. Das Ergebnis aktualisiert zuerst die lokalen
Kontodaten und entscheidet dann:

```mermaid
flowchart TD
  accTitle: Sitzungsprüfung einer AD-Sitzung
  accDescr: Jede Anfrage prüft zuerst das lokale Portalkonto. Fällig ist danach eine Prüfung über das Suchkonto; deaktiviert, gesperrt, geändertes Passwort oder unbekannte GUID beenden die Sitzung, ein technischer Ausfall nutzt nur die Schonfrist.
  A[Anfrage mit AD-Sitzung] --> L{Portalkonto aktiv?}
  L -->|nein| E1[Sitzung beendet: Portalkonto deaktiviert]
  L -->|ja| I{AD-Anmeldung eingeschaltet?}
  I -->|nein| E2[Sitzung beendet: AD-Anmeldung ausgeschaltet]
  I -->|ja| D{Prüfung fällig?}
  D -->|nein| OK[Anfrage läuft weiter]
  D -->|ja| S[Konto per GUID mit dem Suchkonto lesen]
  S --> R{Ergebnis}
  R -->|technischer Ausfall| G{Schonfrist seit letztem Erfolg offen?}
  G -->|ja| OK
  G -->|nein| E3[Sitzung beendet: AD nicht erreichbar]
  R -->|GUID nicht gefunden| E4[Sitzung beendet: Konto nicht gefunden]
  R -->|gelesen| C[Lokale Kontodaten aktualisieren]
  C --> X{AD-Zustand}
  X -->|deaktiviert| E5[Sitzung beendet: AD-Konto deaktiviert]
  X -->|gesperrt| E6[Sitzung beendet: AD-Konto gesperrt]
  X -->|pwdLastSet geändert| E7[Sitzung beendet: Passwort geändert]
  X -->|unverändert| N[Zeitpunkt der Prüfung merken] --> OK
  classDef step fill:#eef2ff,stroke:#475569,color:#0f172a;
  classDef decision fill:#fff7ed,stroke:#9a3412,color:#0f172a;
  classDef blocked fill:#fef2f2,stroke:#b91c1c,color:#0f172a;
  class A,S,C,N,OK step;
  class L,I,D,R,G,X decision;
  class E1,E2,E3,E4,E5,E6,E7 blocked;
```

Jedes Sitzungsende schreibt `auth.session_ended` mit typisiertem Grund ins
Sicherheitsprotokoll und zerstört die Sitzung. Ein lokal deaktiviertes
Portalkonto verliert seine Sitzung sofort und endgültig; eine spätere
Reaktivierung belebt sie nicht wieder. Kurze technische Ausfälle nutzen die
begrenzte Schonfrist (`VIRTUSPHERE_DIRECTORY_SESSION_GRACE_SECONDS`) ab der
letzten erfolgreichen Prüfung.

## Zertifikatsrotation

Das neue CA-Bundle zuerst mit Überlappung der alten und neuen Vertrauenskette
speichern. Danach jeden Controller in bereits laufenden PHP-FPM-Workern testen.
Erst wenn Paralleltests und Negativfälle aus dem Ziel-AD-Protokoll grün sind,
alte CA-Zertifikate aus dem Bundle entfernen. Die abgeleiteten CA-Dateien liegen
nur im geschützten PHP-Laufzeitverzeichnis und sind kein Backupbestandteil.

Erneuert der AD-Betrieb nur ein DC-Zertifikat bei gleicher CA, genügt danach
**Verbindung testen** für diesen Controller; ohne Test zeigt der Systemstatus
den neuen Ablauf spätestens nach dem täglichen Lesen (siehe oben).

## Restore

Nach einem Restore muss einmal

```sh
docker compose exec -T php php /var/www/html/lib/directory_restore_converge.php
```

laufen. Der Schritt deaktiviert die AD-Anmeldung, erhöht die Revision und macht
alle früheren Controllerfreigaben unwirksam. Danach Konfiguration, CA,
Zielumgebung und HTTPS prüfen, Controller neu testen und AD bewusst wieder
aktivieren. `scripts/restore_test.sh` belegt diesen Schritt im isolierten Restore-Test.
Der vollständige Restore-Ablauf in `backup.md` führt ihn vor dem Webserverstart
aus und rotiert anschließend separat die Paketbericht-Annahmegeneration.
