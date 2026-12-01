#!/bin/sh
# scripts/lint-csp-patterns.sh — Forbidden-Pattern-Scan fuer PHP-Dateien.
#
# Modi (AP3: eindeutig getrennt):
#   --file <path>...      genau diese Dateien pruefen (Hooks, CI-Dateilisten)
#   --worktree            staged + unstaged + untracked First-Party-PHP-Dateien
#   --range <base> <head> zwischen zwei Commits geaenderte PHP-Dateien (CI)
#   --tree                alle First-Party-PHP-Dateien, unabhaengig von
#                         Aenderungen (Release-Lane, AU9); ohne php -l, das
#                         faehrt dort das Gate php-lint ueber dieselben Dateien
#   --all-changed         dokumentierter Alias fuer --worktree
#
# Harte Befunde melden "BLOCK: [csp.<id>] ..." und beenden mit Exit 2, weiche
# Befunde bleiben "WARN: [csp.<id>] ..."-Zeilen. Die IDs sind stabil und werden
# vom Guard-Harness (scripts/test-guards.ps1) als Diagnose-Vertrag geprueft.
# [csp.no-git], [csp.git-error], [csp.scan-error] und [csp.zero-match] (--tree
# ohne Datei) heissen: nicht geprueft. Ausser bei --file nennt die letzte Zeile
# auf stdout die Zahl der geprueften Dateien.
#
# Je Muster laeuft ein grep ueber alle Dateien statt einer je Datei; einzeln
# kostete der ganze Baum unter Windows 9:31 min statt 14 s (AU9).
#
# VIRTUSPHERE_CHECK_ROOT uebersteuert das Repo-Root (Guard-Fixtures).
set -eu

usage() {
  cat >&2 <<'USAGE'
Usage: scripts/lint-csp-patterns.sh --file <path>... | --worktree | --range <base> <head> | --tree | --all-changed
USAGE
  exit 2
}

stop() {
  echo "BLOCK: [csp.$1] $2" >&2
  exit 2
}

cd "${VIRTUSPHERE_CHECK_ROOT:-$(dirname "$0")/..}"

[ "$#" -gt 0 ] || usage
tmp=$(mktemp -d "${TMPDIR:-/tmp}/csp-patterns.XXXXXX") || stop scan-error 'temporaeres Verzeichnis nicht anlegbar'
trap 'rm -rf "$tmp"' EXIT
trap 'exit 2' HUP INT TERM
: > "$tmp/candidates"

mode=""
range_base=""
range_head=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --file)
      mode="file"
      shift
      [ "$#" -gt 0 ] || usage
      while [ "$#" -gt 0 ] && [ "${1#--}" = "$1" ]; do
        printf '%s\n' "$1" >> "$tmp/candidates"
        shift
      done
      ;;
    --worktree|--all-changed)
      mode="worktree"
      shift
      ;;
    --tree)
      mode="tree"
      shift
      ;;
    --range)
      mode="range"
      shift
      [ "$#" -ge 2 ] || usage
      range_base="$1"
      range_head="$2"
      shift 2
      ;;
    *)
      usage
      ;;
  esac
done

# Git-Modi duerfen ohne funktionierendes Git nie leer gruen werden (Zero-Match).
if [ "$mode" != "file" ] && ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  stop no-git "--$mode braucht ein Git-Repo und git im PATH"
fi

list() { # list <git-Argumente>: Dateiliste eines Git-Aufrufs, Fehler nie leer gruen
  git -c core.quotePath=false "$@" -- '*.php' >> "$tmp/candidates" 2>"$tmp/git.err" \
    || stop git-error "git $1 gescheitert: $(head -n 1 "$tmp/git.err")"
}

case "$mode" in
  worktree)
    # Staged, unstaged UND untracked: der fruehere --all-changed sah via
    # `git diff` nur unstaged Aenderungen und liess staged/neue Dateien durch.
    list diff --name-only
    list diff --cached --name-only
    list ls-files --others --exclude-standard
    ;;
  range)
    if ! git rev-parse --verify --quiet "$range_base^{commit}" >/dev/null 2>&1 \
      || ! git rev-parse --verify --quiet "$range_head^{commit}" >/dev/null 2>&1; then
      stop bad-range "--range braucht zwei aufloesbare Commits (base=$range_base head=$range_head)"
    fi
    list diff --name-only "$range_base" "$range_head"
    ;;
  tree)
    list ls-files --cached --others --exclude-standard
    ;;
esac

# Auswahl: vorhandene First-Party-PHP-Dateien ohne vendor/ und tests/.
: > "$tmp/files"
sort -u "$tmp/candidates" > "$tmp/sorted"
while IFS= read -r file; do
  case "$file" in
    */vendor/*|vendor/*|*/tests/*|tests/*) continue ;;
    *.php) ;;
    *) continue ;;
  esac
  [ -f "$file" ] || continue
  printf '%s\n' "$file" >> "$tmp/files"
done < "$tmp/sorted"
total=$(awk 'END { print NR }' "$tmp/files")

if [ "$total" -eq 0 ]; then
  [ "$mode" != tree ] || stop zero-match '--tree fand keine PHP-Datei'
  [ "$mode" = file ] || echo "0 PHP-Datei(en) geprueft (--$mode)"
  exit 0
fi

hard=0

has_allow() {
  check="$1"
  file="$2"
  grep -n "csp-allow: ${check}" "$file" >/dev/null 2>&1
}

warn() {
  check="$1"
  message="$2"
  printf 'WARN: [csp.%s] %s\n' "$check" "$message" >&2
}

block() {
  check="$1"
  file="$2"
  message="$3"
  if has_allow "$check" "$file"; then
    warn "$check" "$message (allowed by csp-allow: $check)"
    return
  fi
  hard=1
  printf 'BLOCK: [csp.%s] %s\n' "$check" "$message" >&2
}

# matches <liste> <grep-Argumente>: Treffer nach $tmp/out. xargs fasst den
# Exitcode von grep zusammen, deshalb entscheidet stderr ueber einen Lesefehler.
matches() {
  from="$1"
  shift
  : > "$tmp/out"
  [ -s "$from" ] || return 0
  tr '\n' '\000' < "$from" | xargs -0 grep "$@" > "$tmp/out" 2>"$tmp/grep.err" || true
  [ ! -s "$tmp/grep.err" ] || stop scan-error "$(head -n 1 "$tmp/grep.err")"
}

check_pattern() { # check_pattern <schwere> <id> <liste> <muster> <meldung vor dem Dateinamen>
  severity="$1"
  id="$2"
  matches "$3" -lE -e "$4"
  while IFS= read -r hit; do
    if [ "$severity" = "hard" ]; then
      block "$id" "$hit" "$5 in $hit"
    else
      warn "$id" "$5 in $hit"
    fi
  done < "$tmp/out"
}

if [ "$mode" != tree ] && command -v php >/dev/null 2>&1; then
  while IFS= read -r file; do
    if ! php -l "$file" >/dev/null </dev/null; then
      block php-l "$file" "php -l failed for $file"
    fi
  done < "$tmp/files"
fi

check_pattern hard interpolated-sql "$tmp/files" 'query\([^;]*"[^"]*\$[A-Za-z_]' 'possible interpolated SQL'
check_pattern hard interpolated-sql "$tmp/files" 'query\([^;]*'"'"'[^'"'"']*\$[A-Za-z_]' 'possible interpolated SQL'
check_pattern hard interpolated-sql "$tmp/files" 'mysqli_query\([^;]*"[^"]*\$[A-Za-z_]' 'possible interpolated mysqli_query SQL'
check_pattern hard interpolated-sql "$tmp/files" 'mysqli_query\([^;]*'"'"'[^'"'"']*\$[A-Za-z_]' 'possible interpolated mysqli_query SQL'
check_pattern hard mysqli-password "$tmp/files" 'new mysqli\([^)]*pass' 'possible hardcoded mysqli password'
check_pattern hard secret-fallback "$tmp/files" 'getenv\([^)]*\)[[:space:]]*\?:' 'secret fallback pattern'
check_pattern hard external-asset "$tmp/files" '(src|href)=["'"'"']https?://' 'external runtime asset'
check_pattern hard inline-handler "$tmp/files" '<[^>]+ on[a-zA-Z]+=' 'inline event handler'

# Zeilen mit script/style, aber ohne nonce.
matches "$tmp/files" -lE -e '<(script|style)([ >])'
cp "$tmp/out" "$tmp/tags"
while IFS= read -r file; do
  if grep -nE '<(script|style)([ >])' "$file" | grep -v 'nonce=' >/dev/null 2>&1; then
    block nonce "$file" "script/style without nonce in $file"
  fi
done < "$tmp/tags"

check_pattern soft short-tag "$tmp/files" '<\?([^p=]|$)' 'PHP short tag'
check_pattern soft inline-style "$tmp/files" '<[^>]+ style=' 'inline style attribute'

: > "$tmp/portal"
while IFS= read -r file; do
  case "$file" in
    Docker/WebAPI/portal/*.php|Docker/WebAPI/lib/layout.php) printf '%s\n' "$file" >> "$tmp/portal" ;;
  esac
done < "$tmp/files"
check_pattern soft raw-getmessage "$tmp/portal" 'flash_set\('"'"'error'"'"',[[:space:]]*\$exception->getMessage\(\)\)|form_remember\([^;]*\$exception->getMessage\(\)|\$error[[:space:]]*=[[:space:]]*\$exception->getMessage\(\)' 'raw exception message may be user-facing'
check_pattern soft hardcoded-text "$tmp/portal" 'layout_header\('"'"'[^'"'"']*[[:alpha:]][^'"'"']*'"'"'|flash_set\('"'"'(success|info)'"'"',[[:space:]]*'"'"'[^'"'"']*[[:alpha:]][^'"'"']*'"'"'|<h[1-6][^>]*>[[:alpha:]]|<label[^>]*>[[:alpha:]]|<button[^>]*>[[:alpha:]]' 'possible hardcoded visible portal text'

# Ueber 400 Zeilen: -c zaehlt Treffer je Datei, "datei:zahl" mit der Zahl hinten.
matches "$tmp/files" -Hc -e ''
awk '{ p = match($0, /:[0-9]+$/); n = substr($0, p + 1) + 0; if (p && n > 400) print n "\t" substr($0, 1, p - 1) }' "$tmp/out" > "$tmp/long"
while IFS="$(printf '\t')" read -r lines file; do
  warn line-budget "$file has $lines lines; consider extracting modules"
done < "$tmp/long"

[ "$mode" = file ] || echo "$total PHP-Datei(en) geprueft (--$mode)"
if [ "$hard" -ne 0 ]; then
  exit 2
fi
exit 0
