# MECM-Handproben

Prüfungen der Skripte unter `Powershell-MECM/`, die kein Test beweisen kann, weil sie eine echte Test-VM oder die MECM-Konsole brauchen. Bis 01.12.2026 standen sie als dauerhaft übersprungene Fälle im Härtungsregister 2026-08. Eine Handprobe ist hier erst erledigt, wenn jemand Datum und Ergebnis einträgt; ein grüner Testlauf erledigt keine.

Die Laborabnahmen einzelner Pakete stehen in der [MECM-Integration](mecm-integration.md).

| Nr. | Anlass | Schritte | Erwartet | Stand |
|---|---|---|---|---|
| HP-1 (E9) | `client_staticip.ps1` geändert oder neu verteilt | Test-VM mit statischer Adresse ausrollen, im Portal auf DHCP stellen, Phase „Statische IP“ erneut laufen lassen | Karte steht auf DHCP, alte Adresse und alte Standardroute sind weg, DNS kommt vom DHCP-Server, die Phase meldet `dhcp=1` | offen |
| HP-2 (E3) | nach dem Rollout einer Vorlagen- oder Autoimporter-Version | In der Konsole je Altpaket den Deployment-Type öffnen: Installationsverhalten und Erkennungsregel (HKLM oder HKCU) vergleichen | Beide passen zusammen. Der Autoimporter setzt das Installationsverhalten nur beim Anlegen; eine falsch angelegte App einmal löschen, der nächste Lauf legt sie neu an | offen |
| HP-3 (E7) | nach dem Rollout einer Autoimporter-Version | In der Konsole je Altpaket die Installationszeile des Deployment-Types lesen | `powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File "install.ps1"`. Bestehende Deployment-Types behalten ihre alte Zeile; wer die neue will, löscht die App einmal | offen |

## Ohne Maschine erledigt

| Nr. | Punkt | Beleg |
|---|---|---|
| E11.6 | Einrückung im Autoimporter | 01.12.2026 am Syntaxbaum geprüft: Jede Anweisung steht vier Zeichen tiefer als ihr Block |
| E11.11 | Verwaister Kommentarblock über `Get-VsMembershipPlan` | 01.12.2026 am Quelltext geprüft: Der Block steht über `Add-VsRunCause`, den er beschreibt |
