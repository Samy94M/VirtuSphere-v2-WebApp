#!/bin/sh
# scripts/check-doc-semantics.sh — semantischer Doku-Check (AP9).
#
# check-doc-hygiene prueft Form (Marker, Budgets); dieser Check prueft Aussagen:
# Betriebsdoku darf keinen Ist-Stand behaupten, der beim naechsten Commit still
# veraltet. Die Fehlerklasse ist dieselbe wie bei check-bounds-sync: der Code
# laeuft weiter, nur die Doku luegt, und kein Test merkt es.
#
#   1. PRE-SHIP-CHECKLIST.md bleibt leere Vorlage: kein abgehakter Punkt,
#      kein datierter Nachweis. Nachweise gehoeren ins QA-Artefakt des Laufs.
#   2. Keine hartcodierten Test-/Spec-/Assertion-Zahlen in aktiver Doku.
#   3. Keine Migrations-Stands-/Anzahl-Behauptung (konkrete Migrationsnamen
#      als fachliche Referenz, z. B. "migration 0020", bleiben erlaubt).
#   4. Keine Lastmesswerte (ms/Requests/VUs) ausserhalb von tests/load/.
#   5. PHPStan-Level-Nennungen == level aus phpstan.neon.dist (lib, portal) oder,
#      als "level N for tests", aus phpstan-tests.neon.dist.
#   6. "MySQL x.y"-Nennungen == mysql-Image in docker-compose.yml.
#   7. "Node NN"-Nennungen == Hauptversion aus .node-version (VC1); ci.yml
#      liest dieselbe Datei und nennt keine eigene node-version.
#   8. Stillgelegte Backup-Pfade (Docker/scripts/backup|restore.sh) nur mit
#      Stilllegungs-Marker in derselben Zeile.
#   9. Aktive Doku und PowerShell verwenden nur die MECM-Terminologie.
#  10. "`VIRTUSPHERE_X` ... aktuell N"-Nennungen == numerischer Wert der
#      Konstante in lib/constants.php bzw. lib/deploy_constants.php.
#  11. Ein von aktiver Doku behaupteter Dateipfad braucht einen Erzeuger
#      ausserhalb von docs/ (die Erstpasswort-Datei, die nichts je schrieb).
#  12. Jeder .env.example-Schluessel, den compose ohne Vorgabewert interpoliert,
#      kommt im Go-Live-Runbook namentlich vor (APP_BIND_IP fehlte dort).
#
# Bewusst NICHT geprueft (datierte Dokumente, die einen Stand beschreiben
# sollen): docs/audits/, docs/CHANGELOG.md, docs/adr/ und seit B1 die Fragmente
# docs/changelog.d/ und docs/register/, die Teile von CHANGELOG und Register
# sind. Die Fragmente prueft scripts/check-doc-fragments.sh. Nicht maschinell
# pruefbar und daher Review-Sache bleiben: widerspruchsfreie Exitkriterien
# und die CI-Lane-Beschreibung gegen ci.yml.
#
# Aufrufer: .claude/hooks/session-start.sh (--quiet), scripts/check.ps1
# (Gate doc-semantics), scripts/test-guards.ps1 (Fixtures), manuell.
# VIRTUSPHERE_CHECK_ROOT uebersteuert das Repo-Root; die [doc-semantics.*]-IDs
# sind der stabile Diagnose-Vertrag.
set -eu
# Das echte Repo, unabhaengig von VIRTUSPHERE_CHECK_ROOT. Regel 11 braucht es:
# sie vergleicht, was die (in einer Fixture ggf. mutierte) Doku behauptet, gegen
# das, was der Baum wirklich enthaelt. Eine Doku-Fixture enthaelt keinen Code, und
# gegen sie waere jeder Pfad scheinbar verwaist.
real_root=$(cd "$(dirname "$0")/.." && pwd)
cd "${VIRTUSPHERE_CHECK_ROOT:-$(dirname "$0")/..}"

quiet=0
case "${1:-}" in
  --quiet|-q) quiet=1 ;;
  --ci|'') ;;
  --help|-h) echo "Usage: scripts/check-doc-semantics.sh [--quiet|--ci]"; exit 0 ;;
  *) echo "Unknown argument: $1" >&2; exit 2 ;;
esac

errors=0
fail() { # fail <id> <text>
  echo "FEHLER: [doc-semantics.$1] $2" >&2
  errors=$((errors + 1))
}

# --- Scope: aktive Doku (Kernliste muss existieren, sonst Zero-Match-Luege) ---
core_docs='README.md AGENTS.md GROK.md CLAUDE.md PRE-SHIP-CHECKLIST.md docs/QA.md docs/QUALITY-GATES.md docs/TESTPLAN.md docs/DEPLOYMENT.md docs/INSTALLATION-ANLEITUNG.md'
active_docs=''
for f in $core_docs; do
  if [ -f "$f" ]; then
    active_docs="$active_docs $f"
  else
    fail missing-file "$f nicht gefunden; der Check kann seinen Scope nicht abdecken."
  fi
done
for f in docs/operations/*.md docs/security/*.md; do
  [ -f "$f" ] && active_docs="$active_docs $f"
done

# --- Ein grep je Regel ueber alle aktiven Dokus (QL3 A2) -------------------------
#
# Bis 11.11.2026 lief jede Zeilenregel als eigene Prozesskette je Dokument: rund
# 20 Prozesse je Datei bei 36 Dateien. Unter Git Bash kostet jeder Prozessstart
# Millisekunden, die Summe war fast die ganze Laufzeit des Gates und jedes seiner
# Harness-Faelle. Jetzt liest ein grep alle Dateien einer Regel auf einmal. Er
# prueft den Zeilentext, gibt aber "datei:zeile:text" aus. Jede weitere Stufe,
# die diese Ausgabe filtert, verankert ihr Muster mit $doc_line hinter dem
# Praefix, damit es nur den Text trifft, nie Pfad oder Zeilennummer. Pfade im
# Scope enthalten keinen Doppelpunkt.
doc_line='^[^:]*:[0-9]+:.*'

# Liest Trefferzeilen "datei:zeile:text" von stdin, gibt sie auf stderr aus und
# nennt auf stdout jede Datei mit Treffer einmal, in der Reihenfolge des Scopes.
report_doc_hits() {
  hits=$(cat)
  [ -n "$hits" ] || return 0
  printf '%s\n' "$hits" >&2
  printf '%s\n' "$hits" | sed 's/:.*//' | uniq
}

# docs_matching <ERE>: Dateien des Scopes mit einer Zeile, deren Text <ERE> trifft.
docs_matching() {
  [ -n "$active_docs" ] || return 0
  # shellcheck disable=SC2086
  grep -nHE "$1" $active_docs 2>/dev/null | report_doc_hits
}

# --- 1. PRE-SHIP-CHECKLIST bleibt leere Vorlage --------------------------------
if [ -f PRE-SHIP-CHECKLIST.md ]; then
  if grep -nE '^\s*[-*] \[[xX]\]' PRE-SHIP-CHECKLIST.md >&2; then
    fail pre-ship-checked "PRE-SHIP-CHECKLIST.md enthaelt abgehakte Punkte; Nachweise gehoeren ins QA-Artefakt (check.ps1 -Json), die Checkliste bleibt Vorlage."
  fi
  if grep -nE '20[0-9]{2}-[0-9]{2}-[0-9]{2}' PRE-SHIP-CHECKLIST.md >&2; then
    fail pre-ship-metric "PRE-SHIP-CHECKLIST.md enthaelt datierte Nachweise; Datum und Messwert gehoeren ins QA-Artefakt des Laufs."
  fi
fi

# --- 2.-4. Zahlen, die still veralten ------------------------------------------
for f in $(docs_matching '\b[0-9]+ ?(PHPUnit-|Pester-|E2E-|Playwright-)?([Tt]ests?|[Tt]estdateien|[Ss]pecs?|[Aa]ssertions?)\b'); do
  fail test-count "$f nennt eine Testanzahl; Testzahlen gehoeren ausschliesslich in erzeugte QA-Artefakte."
done
for f in $(docs_matching '\bMigrationsstand [0-9]{4}|\b[0-9]+\+? (incremental |delta )*[Mm]igration(s|en)\b'); do
  fail migration-count "$f behauptet einen Migrationsstand/-umfang; der veraltet mit der naechsten Migration (konkrete Namen wie 'migration 0020' sind als fachliche Referenz erlaubt, ebenso die Anweisung, den Stand zu pruefen)."
done
for f in $(docs_matching '\b[0-9]+ ?ms\b|\b[0-9]+ [Rr]equests\b|\b[0-9]+ ?VUs\b'); do
  fail load-metric "$f enthaelt Lastmesswerte; Baselines und Schwellen leben ausschliesslich bei den Lasttests (tests/load/README.md)."
done

# --- 5. PHPStan-Level gegen die beiden Configs ----------------------------------
# Zwei Level seit PS7 (ADR-0015, Amendment 30.11.2026). Jede einzelne Nennung
# einer Zeile wird gebunden: "level N for `tests`" (deutsch "für") an die
# tests-Config, jede andere an die Config fuer lib und portal. So faellt auch
# eine Zeile auf, die beide Zahlen nennt und sie vertauscht.
stan_ssot='Docker/WebAPI/phpstan.neon.dist'
stan_tests_ssot='Docker/WebAPI/phpstan-tests.neon.dist'
stan_level_of() {
  [ -f "$1" ] && sed -n 's/^[[:space:]]*level:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$1" | head -n 1
}
stan_level=$(stan_level_of "$stan_ssot")
stan_tests_level=$(stan_level_of "$stan_tests_ssot")
if [ -z "$stan_level" ] || [ -z "$stan_tests_level" ]; then
  fail no-ssot "PHPStan-Level nicht aus $stan_ssot und $stan_tests_ssot lesbar; ohne SSoT kann keine Level-Nennung geprueft werden."
else
  # shellcheck disable=SC2086
  for f in $([ -n "$active_docs" ] && grep -inHE 'phpstan' $active_docs 2>/dev/null \
      | awk -v app="$stan_level" -v tests="$stan_tests_level" '
          {
            rest = $0
            sub(/^[^:]*:[0-9]+:/, "", rest)
            rest = tolower(rest)
            while (match(rest, /level [0-9]+/)) {
              level = substr(rest, RSTART + 6, RLENGTH - 6)
              rest = substr(rest, RSTART + RLENGTH)
              want = (rest ~ /^ (for|f[^ ]*r) `?tests/) ? tests : app
              if (level != want) { print; next }
            }
          }' | report_doc_hits); do
    fail phpstan-level "$f nennt ein anderes PHPStan-Level als $stan_ssot (level $stan_level) oder $stan_tests_ssot (level $stan_tests_level); an der Nennung fixen, nicht am SSoT."
  done
fi

# --- 6. MySQL-Version gegen docker-compose.yml ----------------------------------
# Compose referenziert das lokal gehaertete MySQL-Child-Image ueber einen festen
# Tag, der docker save/load ueberlebt; dessen Dockerfile pinnt die Upstream-Basis
# per Digest. Die sichtbare Produktlinie bleibt Teil des Tags. Das Muster matcht
# `mysql:` deshalb an beliebiger Stelle der image-Zeile; der Zero-Match-Zweig
# unten bleibt ein echter Befund.
mysql_ssot=$(sed -n 's/.*image:.*mysql:\([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' docker-compose.yml 2>/dev/null | head -n 1)
if [ -z "$mysql_ssot" ]; then
  fail no-ssot "MySQL-Version nicht aus docker-compose.yml lesbar; ohne SSoT kann keine Versionsnennung geprueft werden."
else
  # shellcheck disable=SC2086
  for f in $([ -n "$active_docs" ] && grep -nHE 'MySQL [0-9]+\.[0-9]+' $active_docs 2>/dev/null \
      | grep -vE "${doc_line}MySQL $mysql_ssot\b" | report_doc_hits); do
    fail mysql-version "$f nennt eine andere MySQL-Version als docker-compose.yml ($mysql_ssot)."
  done
fi

# --- 7. Node-Version gegen .node-version ----------------------------------------
# Eine Wahrheitsquelle (VC1): .node-version traegt die Hauptversion, ci.yml liest
# sie per node-version-file. Ein zweites Literal in ci.yml waere eine zweite
# Meinung, die still auseinanderlaufen kann.
node_ssot=$(sed -n 's/^[[:space:]]*\([0-9][0-9]*\)[[:space:]]*$/\1/p' .node-version 2>/dev/null | head -n 1)
if [ -z "$node_ssot" ]; then
  fail no-ssot "Node-Version nicht aus .node-version lesbar; ohne SSoT kann keine Versionsnennung geprueft werden."
else
  if grep -qE '^[[:space:]]*node-version:' .github/workflows/ci.yml 2>/dev/null; then
    fail node-ssot-split ".github/workflows/ci.yml nennt eine eigene node-version; setup-node liest node-version-file: '.node-version'."
  fi
  # shellcheck disable=SC2086
  for f in $([ -n "$active_docs" ] && grep -nHE '\bNode(\.js)? [0-9]+\b' $active_docs 2>/dev/null \
      | grep -vE "${doc_line}\bNode(\.js)? $node_ssot\b" | report_doc_hits); do
    fail node-version "$f nennt eine andere Node-Version als .node-version ($node_ssot)."
  done
fi

# --- 8. Stillgelegte Backup-Pfade nur mit Marker --------------------------------
# shellcheck disable=SC2086
for f in $([ -n "$active_docs" ] && grep -nHE 'Docker/scripts/(backup|restore)\.sh' $active_docs 2>/dev/null \
    | grep -viE "${doc_line}(stillgelegt|retired|hard-fail|brechen|bricht)" | report_doc_hits); do
  fail backup-path "$f referenziert Docker/scripts/backup.sh|restore.sh ohne Stilllegungs-Marker; kanonisch sind scripts/backup.sh + scripts/restore_test.sh (ADR-0017/E5)."
done

# --- 10. "`KONSTANTE` (aktuell N)" gegen den PHP-Wert ---------------------------
# Betriebsdoku nennt einen Schwellwert gern als "`VIRTUSPHERE_X` (aktuell 3)".
# Das ist die Doku-Variante der check-bounds-sync-Fehlerklasse: die Konstante
# wandert, der Satz laeuft weiter und liegt ab da falsch. Geprueft wird nur die
# Form, die den Namen mitliefert, also genau die Stellen, die einen Vergleich
# ueberhaupt zulassen; eine Zahl ohne Konstantennamen bleibt Review-Sache.
const_ssot_files='Docker/WebAPI/lib/constants.php Docker/WebAPI/lib/deploy_constants.php'
# grep -o statt sed s///: eine Zeile nennt oft zwei Konstanten ("... STALE_FACTOR
# ..., aktuell 2x); danger ab ... FAILURE_STREAK_DANGER (aktuell 3)"), und eine
# Substitution pro Zeile haette die erste stillschweigend uebergangen. Das
# `[^`]*` zwischen Name und Zahl kann keinen zweiten Namen ueberspringen, so
# dass jede Nennung an ihre eigene Zahl gebunden bleibt, mit oder ohne Klammer.
# Ein grep fuer alle Dateien (-H: "datei:nennung"); die Schleife nennt jede Datei
# mit Abweichung, uniq macht daraus einen Befund je Datei.
# shellcheck disable=SC2086
for f in $([ -n "$active_docs" ] && grep -oHE '`VIRTUSPHERE_[A-Z0-9_]+`[^`]*aktuell [0-9]+' $active_docs 2>/dev/null \
    | sed -E 's/^([^:]*):`([A-Z0-9_]+)`.*aktuell ([0-9]+)$/\1 \2 \3/' | while read -r doc name claimed; do
    actual=''
    for ssot in $const_ssot_files; do
      [ -f "$ssot" ] || continue
      value=$(sed -n "s/^const $name = \([0-9][0-9]*\);.*/\1/p" "$ssot" | head -n 1)
      [ -n "$value" ] && actual="$value"
    done
    if [ -z "$actual" ]; then
      echo "$doc nennt \`$name\` mit einem Ist-Wert, aber die Konstante ist in keinem SSoT-File numerisch auffindbar." >&2
      echo "$doc"
    elif [ "$actual" != "$claimed" ]; then
      echo "$doc behauptet $name = $claimed, tatsaechlich $actual." >&2
      echo "$doc"
    fi
  done | uniq); do
  fail const-mirror "$f nennt einen anderen Konstantenwert als der Code; an der Nennung fixen, nicht am SSoT."
done

# --- 11. Ein von aktiver Doku behaupteter Dateipfad braucht einen Erzeuger ------
#
# Das Go-Live-Runbook schickte den neuen Admin zu einer Erstpasswort-Datei unter
# Docker/WebAPI/logs/. Eine Suche ueber den ganzen Baum fand diesen Dateinamen
# ausschliesslich in der Doku: nichts im Repository schreibt die Datei je, eine
# frische Datenbank enthaelt keinen Benutzer, und das Portal legt keinen an. Der
# Admin am ersten Tag konnte sich nicht anmelden.
#
# Geprueft wird die Form, die eine Behauptung ueberhaupt nachpruefbar macht: ein
# Pfad mit Dateiendung in Backticks. Nennt ihn die Doku, muss ihn irgendetwas
# ausserhalb von docs/ erzeugen oder lesen (Code, Skript, Compose, Migration).
# Ein Pfad, der nur in Dokumentation existiert, IST der Befund.
doc_path_scope=''
for f in $active_docs; do
  [ -f "$f" ] && doc_path_scope="$doc_path_scope $f"
done
# Zeilen mit Entfernungs-Marker fallen vorher heraus (dieselbe Ausnahme wie bei
# Regel 8): "Phase D entfernt `portal/vorgaben.txt`" ist eine Loeschungsnotiz,
# keine Anweisung, und ein Erzeuger waere dort genau falsch.
# shellcheck disable=SC2086
path_pattern='`[A-Za-z0-9_./-]+/[A-Za-z0-9_-]+\.(txt|json|log|pem|pfx|sql|key|crt)`'
claimed_paths=$(grep -hE "$path_pattern" $doc_path_scope 2>/dev/null \
  | grep -viE 'entfern|removes|removed|geloescht|gel.scht|retired|stillgelegt|nicht mehr' \
  | grep -oE "$path_pattern" \
  | tr -d '`' | LC_ALL=C sort -u || true)
# Erzeuger sind nur versionierte Dateien. Ein Scan ueber den Arbeitsbaum las im
# Hauptbaum auch das gitignorierte qa-artifacts/ mit, dessen Audit-Notizen den
# Phantomnamen nennen, und meldete einen echten Phantompfad dort nicht
# (Release 2026.10.1, Befund G1). Was ignoriert ist, haengt vom Rechner ab.
# Ohne lesbare Dateiliste gibt es keinen belastbaren Scan, also rot statt still.
#
# Erzeuger/Leser: irgendeine Nennung ausserhalb von docs/. Auf dem Basisnamen,
# weil Code den Pfad selten als ganzen String traegt (er baut ihn aus einem
# Verzeichnis plus Dateinamen zusammen). *.log faellt heraus: eine Logzeile, die
# den Namen zufaellig enthaelt, ist kein Erzeuger. Ein Durchlauf fuer alle
# Basisnamen; gesammelt wird, welche davon irgendwo vorkommen.
#
# git grep statt git ls-files | xargs grep (QL3 A2): dieselbe Menge, die
# versionierten Dateien mit ihrem Inhalt im Arbeitsbaum, ohne die Ordner docs/,
# vendor/, node_modules/ und dist/ in jeder Tiefe und ohne *.log, aber in einem
# Prozess mit eigenen Threads statt einer Prozesskette ueber 4000 Dateien.
# Basisnamen per ${path##*/} statt basename, also ohne Prozess je Pfad.
found_bases=''
if [ -n "$claimed_paths" ]; then
  if git -C "$real_root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    set --
    for path in $claimed_paths; do set -- "$@" -e "${path##*/}"; done
    found_bases=$(git -C "$real_root" grep --no-color -ohIF "$@" -- . \
      ':(exclude,glob)**/docs/**' ':(exclude,glob)**/vendor/**' \
      ':(exclude,glob)**/node_modules/**' ':(exclude,glob)**/dist/**' \
      ':(exclude,glob)**/*.log' 2>/dev/null \
      | LC_ALL=C sort -u || true)
  else
    fail phantom-path "die versionierte Dateiliste von '$real_root' ist nicht lesbar (git ls-files); ohne sie laesst sich kein Erzeuger nachweisen."
    claimed_paths=''
  fi
fi
for path in $claimed_paths; do
  base=${path##*/}
  # Ganze Zeile von $found_bases, wie grep -qxF, ohne eigenen Prozess.
  case "
$found_bases
" in
    *"
$base
"*) base_found=1 ;;
    *) base_found=0 ;;
  esac
  if [ "$base_found" -eq 0 ]; then
    fail phantom-path "aktive Doku nennt '$path', aber nichts ausserhalb von docs/ erzeugt oder liest '$base'; ein Pfad, der nur in der Doku existiert, schickt den Leser ins Leere."
  fi
done

# --- 12. Jeder .env.example-Schluessel, den compose braucht, steht im Runbook ---
#
# `APP_BIND_IP` fehlte im .env-Schritt des Runbooks, und sein Vorlagenwert
# 127.0.0.1 macht das Portal im LAN unerreichbar, waehrend der Stack vollstaendig
# gesund ist und jede dokumentierte Probe hostlokal laeuft. EnvBoot prueft diesen
# Wert als einzigen nicht, weil jeder Wert technisch gueltig ist.
#
# Geprueft wird genau die Klasse, die den Start kaputt machen kann: ein Schluessel,
# den docker-compose.yml als ${NAME} OHNE Vorgabewert interpoliert. Fehlt er im
# Go-Live-Runbook, kann niemand ihn setzen, ohne die Compose-Datei zu lesen.
env_example='.env.example'
compose_file='docker-compose.yml'
runbook='docs/operations/go-live.md'
if [ -f "$env_example" ] && [ -f "$compose_file" ] && [ -f "$runbook" ]; then
  # ${NAME} ja, ${NAME:-default} und ${NAME-default} nein: mit Vorgabewert
  # startet der Stack auch ohne den Schluessel.
  interpolated=$(grep -ohE '\$\{[A-Z][A-Z0-9_]*\}' "$compose_file" | tr -d '${}' | LC_ALL=C sort -u)
  # Schluessel der Vorlage und Text des Runbooks einmal lesen; der Vergleich je
  # Schluessel laeuft dann ohne eigenen Prozess (QL3 A2). Dieselben Klassen wie
  # zuvor: "^#? *KEY=" in der Vorlage, KEY irgendwo im Runbook.
  env_keys=$(sed -n 's/^#\{0,1\} *\([A-Z][A-Z0-9_]*\)=.*/\1/p' "$env_example")
  runbook_text=$(cat "$runbook")
  for key in $interpolated; do
    case "
$env_keys
" in
      *"
$key
"*) ;;
      *) continue ;;
    esac
    case "$runbook_text" in
      *"$key"*) runbook_names_key=1 ;;
      *) runbook_names_key=0 ;;
    esac
    if [ "$runbook_names_key" -eq 0 ]; then
      fail env-key-unnamed "$key wird von $compose_file ohne Vorgabewert interpoliert und steht in $env_example, kommt aber in $runbook nicht vor; wer das Runbook abarbeitet, kann ihn nicht setzen."
    fi
  done
else
  fail no-ssot "$env_example, $compose_file oder $runbook fehlt; ohne alle drei ist die .env-Abdeckung nicht pruefbar."
fi

# --- 13. Migrationsstand auch in der Bereichsform -------------------------------
#
# Regel 4 faengt "Migrationsstand 0020" und "28 Migrationen", nicht aber die Form,
# in der ein Dokument den Umfang als Spanne behauptet ("Migrationen 0001-0028",
# "migrations 0001 bis 0028"). Die veraltet genauso mit der naechsten Migration,
# sieht aber wie eine fachliche Referenz aus, weil beide Enden konkrete Namen sind.
# Eine einzelne Nennung bleibt erlaubt, eine Spanne nicht.
for f in $(docs_matching '\b0[0-9]{3} ?(-|–|bis|to|\.\.\.?) ?0[0-9]{3}\b'); do
  fail migration-range "$f behauptet einen Migrationsumfang als Spanne; die veraltet mit der naechsten Migration. Eine einzelne Migration namentlich zu nennen bleibt erlaubt."
done

# --- 14. Deutsche Dokumente schreiben echte Umlaute -----------------------------
#
# Dieselbe Regel, die fuer den Portalkatalog schon gilt (ADR-0014): ue/ae/oe statt
# ü/ä/ö liest sich wie eine Kodierungsstoerung und ist in einem Dokument, das ein
# wechselnder Administrator unter Druck liest, genau die falsche Stelle fuer Zweifel
# am Text. Geprueft wird eine Wortliste statt eines Musters, weil "neue" und
# "Steuerung" legitim sind: nur Schreibweisen, die im Deutschen nie richtig sind.
#
# Code faellt vorher heraus (Zeilen gezaehlt, nicht geloescht, damit die
# Zeilennummer stimmt): ein Bezeichner in Backticks oder in einem Codeblock ist ein
# zitierter Wert, kein Prosatext. `client_hostname erkennt \`Uebersprungen\`` nennt
# ein String-Literal, das ein PowerShell-Skript wirklich so vergleicht; dort einen
# Umlaut zu erzwingen wuerde die Doku falsch machen.
umlaut_words='fuer|ueber|Ueber|waehrend|naechst|moeglich|Moeglich|koenn|Koenn|wuerde|Wuerde|gehoert|loesch|Loesch|oeffn|Oeffn|aender|Aender|Groesse|laeng|Laeng|pruef|Pruef|ausfuehr|Ausfuehr|zurueck|Zurueck|muess|Muess|Loesung|Schluessel|Verzoeger|maessig|gemaess|hoechst|spaeter|gueltig|Gueltig|erfuellt|Uebersicht|bestaetig|Bestaetig|zusaetzlich|Zusaetzlich|taeglich|urspruenglich|beruecksichtig|verfuegbar|Verfuegbar|noetig|Noetig|stoer|Stoer'
# Ein awk fuer alle Dateien: der Fence-Zustand beginnt je Datei neu (FNR == 1),
# jede Zeile kommt als "datei:zeile:prosa" mit ihrer echten Zeilennummer heraus.
# shellcheck disable=SC2086
for f in $([ -n "$active_docs" ] && awk 'FNR == 1 { fence = 0 }
    /^[[:space:]]*```/ { fence = !fence; print FILENAME ":" FNR ":"; next }
    { line = (fence ? "" : $0); gsub(/`[^`]*`/, "", line); print FILENAME ":" FNR ":" line }' $active_docs \
    | grep -E "${doc_line}\b($umlaut_words)" | report_doc_hits); do
  fail doc-ascii-umlaut "$f schreibt Umlaute als ue/ae/oe (Zeilennummern oben, Code ausgenommen); deutsche Dokumente benutzen echte Umlaute wie der Portalkatalog."
done

# --- 15. Hardware-Version der VM-Erstellung vs. Support-Matrix ------------------
#
# Bis 15.10.2026 verdrahtete das Create-Playbook `version: 21`. vmx-21 laesst sich
# erst ab ESXi 8.0 Update 2 erstellen; auf einem 7.0.3-Host schlug deshalb jede
# Erstellung mit "The operation is not supported on the object" fehl, obwohl das
# Portal die Hostversion kannte. Vor Juli 2026 setzte das Playbook gar keine
# Version, und ESXi waehlte selbst.
#
# Seit ADR-0023 Nachtrag 7 ist die SSoT die Tabelle
# VIRTUSPHERE_ESXI_CREATE_HARDWARE_VERSIONS in lib/esxi_create_compatibility.php:
# je vmx-Version die erste ESXi-Version, die sie erstellen kann. Die Regel leitet
# daraus ab, statt Zahlen zu listen:
#   - das Playbook darf keine Hardware-Version mehr verdrahten (hw-version-hardwired);
#   - jedes Tabellenpaar muss in den Matrixzeilen zur Erstellung als
#     "<Version>: vmx-<N>" stehen (hw-version-matrix), sonst verspricht die Doku
#     etwas anderes als der Worker tut;
#   - eine leere oder unlesbare Tabelle ist kein gruener Lauf (no-ssot).
create_playbook='Ansible/createVMLaunch-ESXi_playbook.yml'
hw_ssot='Docker/WebAPI/lib/esxi_create_compatibility.php'
matrix_doc='docs/DEPLOYMENT.md'
if [ -f "$create_playbook" ] && [ -f "$hw_ssot" ] && [ -f "$matrix_doc" ]; then
  if grep -nE '^[[:space:]]*version:[[:space:]]*[0-9]+[[:space:]]*$' "$create_playbook" >&2; then
    fail hw-version-hardwired "$create_playbook verdrahtet wieder eine hardware version (Zeile oben); sie kommt aus serverlist.yml (create_hardware_version), abgeleitet aus der gemeldeten ESXi-Version."
  fi
  hw_pairs=$(tr -d '\r' < "$hw_ssot" \
    | sed -n "s/^[[:space:]]*\['esxi' => '\([0-9][0-9]*\)\.\([0-9][0-9]*\)\.\([0-9][0-9]*\)', 'vmx' => \([0-9][0-9]*\)\],.*/\1.\2 \3 \4/p")
  if [ -z "$hw_pairs" ]; then
    fail no-ssot "$hw_ssot enthaelt keine lesbare VIRTUSPHERE_ESXI_CREATE_HARDWARE_VERSIONS-Zeile; Regel 15 kann die Support-Matrix nicht dagegen halten."
  else
    # Nur die Zeilen, die von der Erstellung reden: die allgemeine Zeile ueber
    # der Erstellung ist kein Beleg fuer eine Erstellungszusage.
    create_rows=$(grep -iE 'creating|hardware version' "$matrix_doc" || true)
    while read -r base update vmx; do
      [ -z "$base" ] && continue
      if [ "$update" -gt 0 ]; then label="$base Update $update"; else label="$base"; fi
      if ! printf '%s\n' "$create_rows" | grep -qF "$label: vmx-$vmx"; then
        fail hw-version-matrix "$hw_ssot erstellt ab ESXi $label mit vmx-$vmx, aber $matrix_doc nennt das Paar \"$label: vmx-$vmx\" nicht dort, wo es um die Erstellung geht."
      fi
    done <<HW_PAIRS
$hw_pairs
HW_PAIRS
  fi
else
  fail no-ssot "$create_playbook, $hw_ssot oder $matrix_doc fehlt; die Hardware-Version ist nicht gegen die Support-Matrix pruefbar."
fi

# --- 16. vCenter bleibt Inventarquelle, nie Deploy-Ziel ------------------------
#
# Produktiv ist nur direktes Standalone-ESXi freigegeben. Ein vCenter liefert
# bewusst nur das partielle Read-only-Inventar (erstes Datacenter, VM-Suche im
# Root-Folder). Diese Supportgrenze darf weder zu "deploy yes" aufgeweicht noch
# durch das Entfernen der Matrixzeile still aus dem Handbuch verschwinden.
matrix_doc='docs/DEPLOYMENT.md'
if [ ! -f "$matrix_doc" ]; then
  fail no-ssot "$matrix_doc fehlt; die vCenter-Supportgrenze ist nicht pruefbar."
else
  vcenter_rows=$(grep -iE '^\|[^|]*vcenter[^|]*\|' "$matrix_doc" || true)
  if [ -z "$vcenter_rows" ]; then
    fail vcenter-deploy-boundary "$matrix_doc hat keine vCenter-Zeile in der Support-Matrix; deploy nein und die Read-only-Grenzen muessen ausdruecklich bleiben."
  else
    vcenter_contract_ok=1
    case "$vcenter_rows" in *'deploy **no**, partial read-only inventory'*) ;; *) vcenter_contract_ok=0 ;; esac
    case "$vcenter_rows" in *'first datacenter only'*) ;; *) vcenter_contract_ok=0 ;; esac
    case "$vcenter_rows" in *'folder `/`'*) ;; *) vcenter_contract_ok=0 ;; esac
    if [ "$vcenter_contract_ok" -ne 1 ]; then
      fail vcenter-deploy-boundary "$matrix_doc muss vCenter als deploy **no**, partielles Read-only-Inventar mit first-datacenter- und folder-/-Grenze ausweisen."
    fi
  fi
fi

# --- 9. Terminologie: SCCM ist ausgemustert, aktiver Text sagt MECM -------------
term_scope="$active_docs"
for p in Powershell-MECM tests/powershell PSScriptAnalyzerSettings.psd1 \
         scripts/run-pester.ps1 scripts/check-bounds-sync.php; do
  [ -e "$p" ] && term_scope="$term_scope $p"
done
# Word splitting is intentional: every scope path is repository-owned and has no spaces.
# shellcheck disable=SC2086
if grep -rinEI 'sccm|configmgr' $term_scope >&2; then
  fail sccm-terminology "aktiver Text verwendet den ausgemusterten Begriff SCCM/ConfigMgr; aktiver Text sagt MECM."
fi

if [ "$errors" -gt 0 ]; then
  echo "check-doc-semantics: $errors Fehler." >&2
  exit 1
fi
[ "$quiet" -eq 1 ] || echo "check-doc-semantics: Betriebsdoku behauptet keine veraltbaren Staende."
