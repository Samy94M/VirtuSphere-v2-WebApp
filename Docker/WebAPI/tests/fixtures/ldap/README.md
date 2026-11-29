# LDAP-Hermetik-Fixtures

Wegwerf-Testzertifikate für den hermetischen LDAPS-Fixture-Stack
(`Docker/ldap-fixture`, `Docker/qa/docker-compose.qa.yml`). Gleiche Konvention
wie `tests/fixtures/https/`: `.txt`-Endung, damit kein Deploy-Tooling sie als
echtes Material einsammelt, `.key.txt` in `.gitleaks.toml` allowlisted.

Jede Datei isoliert genau eine gebrochene TLS-Eigenschaft gegenüber der
Basislinie (`root-a` = vertrauenswürdig), damit ein Testfall nie zwei
Fehlerursachen gleichzeitig beweist:

| Datei | Rolle | Aussteller | CN / SAN | Eigenschaft |
|---|---|---|---|---|
| `root-a.*` | dc1, vertrauenswürdige Root | selbstsigniert | `dc1.vs-ldap.test` | Basislinie: gültig, korrekter Name, vertraut |
| `dc2.*` | dc2 (zweiter Controller) | root-a | `dc2.vs-ldap.test` | gültig, korrekter Name, von root-a signiert |
| `root-b.*` | dc-unknown-ca | selbstsigniert | `dc-unknown-ca.vs-ldap.test` | korrekter Name, aber NICHT im Bundle (unbekannte CA) |
| `expired.*` | dc-expired | root-a | `expired.vs-ldap.test` | von root-a signiert, aber `notBefore`/`notAfter` fest auf 2020-01-01/2021-01-01 (unabhängig vom Systemdatum abgelaufen) |
| `wrongname.*` | dc-wrongname | root-a | `unexpected.vs-ldap.test` | von root-a signiert und gültig, aber Servername (`dc-wrongname.vs-ldap.test`) weicht vom SAN ab |
| `root-c.*` | dc-rotated | selbstsigniert | `dc-rotated.vs-ldap.test` | zweite, unabhängige Root für den CA-Rotationstest (überlappendes Bundle root-a+root-c, dann Cutover) |
| `noeku.*` | dc-noeku (N1a) | root-a | `dc-noeku.vs-ldap.test` | von root-a signiert, gültig, korrekter Name, aber `extendedKeyUsage=clientAuth` ohne serverAuth |
| `tls11.*` | dc-tls11 (N1a) | root-a | `dc-tls11.vs-ldap.test` | gültig und vertraut; die Rolle `tls-legacy` spricht damit höchstens TLS 1.1 |
| `silent.*` | dc-silent (N1a) | root-a | `dc-silent.vs-ldap.test` | gültig und vertraut; die Rolle `tls-silent` schließt TLS ab und antwortet danach nie |

Neu erzeugen (nur bei Bedarf, z.B. nach Ablauf der 20-Jahres-Gültigkeit der
langlebigen Zertifikate): `openssl req -x509 -newkey rsa:2048 -nodes -days
7300 -subj "/CN=<name>" -addext "subjectAltName=DNS:<name>"` für die Roots,
`openssl x509 -req -CA root-a.crt.txt -CAkey root-a.key.txt -CAcreateserial`
für die von root-a signierten Blätter (`noeku`, `tls11`, `silent` am
09.11.2026 so erzeugt, mit `-days 7300`, `subjectAltName=DNS:<name>`,
`basicConstraints=CA:FALSE` und bei `noeku` zusätzlich
`extendedKeyUsage=clientAuth` in der `-extfile`). `expired.*` braucht `openssl ca` mit
expliziten `-startdate`/`-enddate` (ASN1 GENERALIZEDTIME), da `openssl x509
-req` keine Datumsflaggen kennt; die festen Vergangenheitswerte machen das
Zertifikat unabhängig vom Build-Zeitpunkt reproduzierbar abgelaufen.
