#!/bin/sh
# Pruefsummen-Scrub der vorhandenen Backups (docs/operations/backup.md,
# Abschnitt "Pruefsummen-Scrub").
#
#   sudo sh scripts/backup-scrub.sh          # alle Saetze
#   sudo sh scripts/backup-scrub.sh --next   # genau ein aelterer Satz, reihum
#
# Liest Docker/backups/manifest-<ts>.sha256 und vergleicht die Ist-Hashes der
# gelisteten Archive mit den Hashes, die scripts/backup.sh beim Lauf geschrieben
# hat. Ein Satz gilt nur, wenn sein Manifest genau den Dump und das
# Konfigurationsarchiv desselben Zeitstempels nennt (wie im Restore-Drill).
#
# --next ruft scripts/backup.sh nach jedem erfolgreichen Lauf selbst auf (N2-A).
# Geprueft wird dann ein Satz neben dem neuesten, den backup.sh gerade gehasht
# hat: zuerst ein Satz ohne Ergebnis (der aelteste zuerst), sonst der am
# laengsten nicht gepruefte. Das Ergebnis je Satz steht in "results" und
# bleibt, bis der Satz wegrotiert oder neu geprueft ist; sets_checked,
# sets_failed und failed_sets fassen alle vorhandenen Saetze mit Ergebnis
# zusammen. Ein Lauf ohne --next prueft alle Saetze und setzt "results" neu.
#
# Nur lesend: kein Backup wird geaendert, verschoben oder geloescht, nichts wird
# entschluesselt (das Manifest hasht bei verschluesselten Saetzen die
# .cms-Dateien). Geschrieben wird nur das Ergebnis, atomar ersetzt, nach
# Docker/backups/status/backup-scrub.json. Das Portal zeigt es im Systemstatus
# unter "Host und Backup" (lib/backup_evidence.php).
#
# Keine Backup-Sperre: backup.sh bricht ab, wenn die Sperre belegt ist, und ein
# Scrub darf nie ein Backup verhindern. Rotiert backup.sh waehrend des Scrubs
# einen alten Satz weg, zaehlt dieser Satz nicht (Manifest ebenfalls weg). Aus
# backup.sh heraus laeuft der Scrub, solange dessen Sperre noch gehalten ist.
#
# Exitcodes: 0 alle Saetze mit Ergebnis stimmen; 1 mindestens ein Satz weicht
# ab oder ist unvollstaendig; 2 Umgebung unvollstaendig (kein Satz, mit --next
# kein aelterer Satz, sha256sum fehlt, Datei nicht lesbar, Ergebnis nicht
# schreibbar, unbekanntes Argument). Bei 2 bleibt das alte Ergebnis stehen.
set -eu
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname "$0")" && pwd -P)
cd "$SCRIPT_DIR/.."

BACKUP_DIR="Docker/backups"
STATUS_DIR="$BACKUP_DIR/status"
STATUS_FILE="$STATUS_DIR/backup-scrub.json"
# Das Ergebnis ist ein kleines Objekt; der Portal-Leser liest hoechstens so viel.
STATUS_MAX_BYTES=65536

envfail() {
  echo "FEHLER (Umgebung): $*" >&2
  exit 2
}

mode=all
case "${1:-}" in
  '') ;;
  --next) mode=next ;;
  *) envfail "[scrub.usage] Unbekanntes Argument '$1'. Aufruf: sh scripts/backup-scrub.sh [--next]" ;;
esac
[ "$#" -le 1 ] || envfail "[scrub.usage] Hoechstens ein Argument. Aufruf: sh scripts/backup-scrub.sh [--next]"

command -v sha256sum >/dev/null 2>&1 \
  || envfail "[scrub.sha256sum-missing] sha256sum fehlt; ohne Hash ist kein Satz pruefbar."
[ -d "$BACKUP_DIR" ] \
  || envfail "[scrub.no-backup] Backupverzeichnis fehlt: $BACKUP_DIR"

# Stempel aller Saetze mit Manifest, aufsteigend (der Glob sortiert, und der
# Stempel YYYYmmdd-HHMMSS sortiert wie die Zeit).
present_stamps() {
  for manifest in "$BACKUP_DIR"/manifest-*.sha256; do
    [ -e "$manifest" ] || continue
    stamp=$(basename "$manifest" .sha256)
    printf '%s\n' "${stamp#manifest-}"
  done
}

all_stamps=$(present_stamps)
[ -n "$all_stamps" ] \
  || envfail "[scrub.no-backup] Kein Manifest in $BACKUP_DIR; es gibt nichts zu pruefen."

# Ergebnisse frueherer Laeufe, je Zeile <stempel>:<epoche>:<ok|failed>. Nur
# --next baut darauf auf. Eine Datei ohne "results" (vor N2-A geschrieben)
# liefert ihre abweichenden Saetze, damit kein Befund verloren geht.
previous_results=""
if [ "$mode" = next ] && [ -f "$STATUS_FILE" ]; then
  [ -r "$STATUS_FILE" ] \
    || envfail "[scrub.unreadable] Voriges Ergebnis nicht lesbar: $STATUS_FILE (mit sudo starten)."
  previous_json=$(head -c "$STATUS_MAX_BYTES" "$STATUS_FILE" | tr -d '\r\n') \
    || envfail "[scrub.unreadable] Voriges Ergebnis nicht lesbar: $STATUS_FILE"
  case "$previous_json" in
    *'"results":['*)
      previous_results=$(printf '%s\n' "$previous_json" \
        | sed -n 's/.*"results":\[\([^]]*\)\].*/\1/p' | tr ',' '\n' | tr -d '" ' \
        | grep -E '^[0-9]{8}-[0-9]{6}:[0-9]{1,12}:(ok|failed)$' || true)
      ;;
    *)
      previous_ts=$(printf '%s\n' "$previous_json" | sed -n 's/^{"ts":\([0-9]\{1,12\}\),.*/\1/p')
      if [ -n "$previous_ts" ]; then
        previous_results=$(printf '%s\n' "$previous_json" \
          | sed -n 's/.*"failed_sets":\[\([^]]*\)\].*/\1/p' | tr ',' '\n' | tr -d '" ' \
          | grep -E '^[0-9]{8}-[0-9]{6}$' | sed "s/\$/:$previous_ts:failed/" || true)
      fi
      ;;
  esac
fi

# Letztes Ergebnis eines Stempels aus einer Ergebnisliste, sonst leer.
result_for() {
  printf '%s\n' "$2" | grep "^$1:" | tail -n 1 || true
}

if [ "$mode" = next ]; then
  newest=$(printf '%s\n' "$all_stamps" | tail -n 1)
  targets=""
  target_at=""
  for stamp in $all_stamps; do
    [ "$stamp" != "$newest" ] || continue
    entry=$(result_for "$stamp" "$previous_results")
    if [ -n "$entry" ]; then
      at=$(printf '%s' "$entry" | cut -d: -f2)
    else
      at=-1
    fi
    if [ -z "$targets" ] || [ "$at" -lt "$target_at" ]; then
      targets=$stamp
      target_at=$at
    fi
  done
  [ -n "$targets" ] \
    || envfail "[scrub.no-old-set] Neben dem neuesten Satz $newest gibt es keinen aelteren; es gibt nichts zu pruefen."
  total=1
  echo "[0/$total] Pruefsummen-Scrub reihum: Satz $targets in $BACKUP_DIR"
else
  targets=$all_stamps
  total=$(printf '%s\n' "$targets" | wc -l | tr -d ' ')
  echo "[0/$total] Pruefsummen-Scrub: $total Saetze in $BACKUP_DIR"
fi

start_epoch=$(date +%s)
position=0
checked=0
run_results=""

# Prueft einen Satz. Rueckgabe 0 stimmt, 1 Befund, 3 Satz waehrend des Laufs
# wegrotiert. Nicht lesbare Dateien enden sofort als Umgebungsfehler.
scrub_set() {
  manifest=$1
  set_ts=$2
  [ -e "$manifest" ] || return 3
  [ -r "$manifest" ] \
    || envfail "[scrub.unreadable] Manifest nicht lesbar: $manifest (mit sudo starten)."
  lines=0
  db_seen=0
  config_seen=0
  result=0
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    lines=$((lines + 1))
    expected=$(printf '%s' "$line" | cut -c1-64 | tr 'A-F' 'a-f')
    name=$(printf '%s' "$line" | cut -c67-)
    case "$expected" in
      *[!0-9a-f]*) echo "Satz $set_ts: Manifestzeile ohne SHA-256-Hash." >&2; result=1; continue ;;
    esac
    [ "${#expected}" -eq 64 ] || { echo "Satz $set_ts: Manifestzeile ohne SHA-256-Hash." >&2; result=1; continue; }
    case "$name" in
      "db-$set_ts.sql.gz" | "db-$set_ts.sql.gz.cms") db_seen=$((db_seen + 1)) ;;
      "config-$set_ts.tar.gz" | "config-$set_ts.tar.gz.cms") config_seen=$((config_seen + 1)) ;;
      *) echo "Satz $set_ts: Manifest nennt eine fremde Datei: $name" >&2; result=1; continue ;;
    esac
    path="$BACKUP_DIR/$name"
    if [ ! -e "$path" ]; then
      [ -e "$manifest" ] || return 3
      echo "Satz $set_ts: $name fehlt." >&2
      result=1
      continue
    fi
    [ -r "$path" ] \
      || envfail "[scrub.unreadable] Archiv nicht lesbar: $path (mit sudo starten)."
    actual=$(sha256sum < "$path" | cut -c1-64) \
      || envfail "[scrub.unreadable] Archiv nicht lesbar: $path"
    if [ "$actual" != "$expected" ]; then
      echo "Satz $set_ts: $name weicht vom Manifest ab." >&2
      result=1
    fi
  done < "$manifest"
  if [ "$lines" -ne 2 ] || [ "$db_seen" -ne 1 ] || [ "$config_seen" -ne 1 ]; then
    echo "Satz $set_ts: Manifest nennt nicht genau Dump und Konfigurationsarchiv." >&2
    result=1
  fi
  return "$result"
}

for set_ts in $targets; do
  position=$((position + 1))
  echo "[$position/$total] RUN $set_ts"
  rc=0
  scrub_set "$BACKUP_DIR/manifest-$set_ts.sha256" "$set_ts" || rc=$?
  case "$rc" in
    0)
      checked=$((checked + 1))
      run_results="$run_results$set_ts:$(date +%s):ok
"
      echo "[$position/$total] pass $set_ts"
      ;;
    3)
      echo "[$position/$total] skip $set_ts (waehrend des Laufs wegrotiert)"
      ;;
    *)
      checked=$((checked + 1))
      run_results="$run_results$set_ts:$(date +%s):failed
"
      echo "[$position/$total] fail $set_ts"
      ;;
  esac
done

[ "$checked" -gt 0 ] \
  || envfail "[scrub.no-backup] Alle Saetze wurden waehrend des Laufs wegrotiert; nichts geprueft."

# Zusammenfassung ueber die Saetze, die jetzt noch da sind: das Ergebnis dieses
# Laufs, mit --next sonst das letzte fruehere.
sets_checked=0
sets_failed=0
failed_sets=""
results_json=""
for stamp in $(present_stamps); do
  entry=$(result_for "$stamp" "$run_results")
  if [ -z "$entry" ] && [ "$mode" = next ]; then
    entry=$(result_for "$stamp" "$previous_results")
  fi
  [ -n "$entry" ] || continue
  sets_checked=$((sets_checked + 1))
  results_json="$results_json${results_json:+,}\"$entry\""
  case "$entry" in
    *:failed)
      sets_failed=$((sets_failed + 1))
      failed_sets="$failed_sets${failed_sets:+,}\"$stamp\""
      ;;
  esac
done

[ "$sets_checked" -gt 0 ] \
  || envfail "[scrub.no-backup] Alle geprueften Saetze wurden waehrend des Laufs wegrotiert; nichts zu melden."

status=ok
[ "$sets_failed" -eq 0 ] || status=failed
now=$(date +%s)
duration=$((now - start_epoch))

mkdir -p "$STATUS_DIR" || envfail "[scrub.status-write] Statusverzeichnis nicht anlegbar: $STATUS_DIR"
tmp=$(mktemp "$STATUS_DIR/.backup-scrub.XXXXXX") \
  || envfail "[scrub.status-write] Tempdatei im Statusverzeichnis nicht anlegbar: $STATUS_DIR"
printf '{"ts":%s,"status":"%s","mode":"%s","sets_checked":%s,"sets_failed":%s,"failed_sets":[%s],"results":[%s],"duration_s":%s}\n' \
  "$now" "$status" "$mode" "$sets_checked" "$sets_failed" "$failed_sets" "$results_json" "$duration" > "$tmp" \
  && chmod 0644 "$tmp" \
  && mv -f "$tmp" "$STATUS_FILE" \
  || { rm -f "$tmp"; envfail "[scrub.status-write] Ergebnis nicht schreibbar: $STATUS_FILE"; }

if [ "$status" = ok ]; then
  if [ "$mode" = next ]; then
    echo "Pruefsummen-Scrub OK: Satz $targets stimmt; $sets_checked Saetze mit Ergebnis, keiner weicht ab."
  else
    echo "Pruefsummen-Scrub OK: $sets_checked Saetze stimmen mit ihrem Manifest ueberein."
  fi
  exit 0
fi
echo "Pruefsummen-Scrub BEFUND: $sets_failed von $sets_checked Saetzen weichen ab ($(printf '%s' "$failed_sets" | tr -d '"')). Diese Saetze nicht fuer einen Restore verwenden." >&2
exit 1
