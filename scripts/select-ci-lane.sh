#!/bin/sh
# scripts/select-ci-lane.sh - waehlt die CI-Lane fuer einen Push auf main (AU3).
#
# Ein Push, dessen ganze Spanne nur Dateien unter docs/register/ aendert, faehrt
# die Fast-Lane: alle Gates, die das Register lesen, laufen in jeder Lane. Jeder
# andere Push faehrt voll (Integration-Lane und Windows PowerShell 5.1).
#
# Im Zweifel voll: anderer Ausloeser, keine Commit-IDs, unbekannter Vorgaenger,
# Vorgaenger kein Vorfahr (Force-Push), flacher Checkout, leere Spanne, Git-Fehler.
#
# Geprueft werden zwei Pfadmengen ohne Umbenennungserkennung (eine Umbenennung
# zaehlt damit mit beiden Seiten, eine Loeschung mit ihrem Pfad):
#   1. der Unterschied zwischen Anfang und Ende der Spanne,
#   2. je Commit der Spanne seine Aenderungen, bei einem Merge nur die Dateien,
#      die von allen Eltern abweichen. So zaehlt auch eine Aenderung, die
#      derselbe Push wieder zuruecknimmt; was ein Merge nur von main mitbringt,
#      zaehlt nicht.
#
# Eingaben nur ueber die Umgebung (ci.yml setzt sie, nie in eine Shellzeile):
#   CI_EVENT_NAME   Ausloeser, nur "push" ist waehlbar
#   CI_BEFORE       github.event.before
#   CI_AFTER        github.sha
# VIRTUSPHERE_CHECK_ROOT uebersteuert das Repo-Root (Tests).
#
# Ausgabe: genau eine Zeile "lane=fast" oder "lane=full" auf stdout (fuer
# GITHUB_OUTPUT), die Begruendung auf stderr. Exit 0. Bricht das Skript ab, fehlt
# die Zeile, und der Workflow faehrt voll.
set -eu
export LC_ALL=C

scope='docs/register/'

choose() { # choose <lane> <grund>
  echo "select-ci-lane: $1 ($2)" >&2
  echo "lane=$1"
  exit 0
}

# Nur volle Objekt-IDs, nie ein Refname und nie eine Option.
is_object_id() {
  case "$1" in
    ''|*[!0-9a-f]*) return 1 ;;
  esac
  [ "${#1}" -eq 40 ] || [ "${#1}" -eq 64 ]
}

event=${CI_EVENT_NAME:-}
before=${CI_BEFORE:-}
after=${CI_AFTER:-}

[ "$event" = push ] || choose full 'Ausloeser ist kein Push'
is_object_id "$before" || choose full 'Vorgaenger ist keine Commit-ID'
is_object_id "$after" || choose full 'Ende der Spanne ist keine Commit-ID'

cd "${VIRTUSPHERE_CHECK_ROOT:-$(dirname "$0")/..}" || choose full 'Repo-Root nicht erreichbar'
shallow=$(git rev-parse --is-shallow-repository 2>/dev/null) || choose full 'kein Git-Arbeitsbaum oder git fehlt'
[ "$shallow" = false ] || choose full 'flacher Checkout'
git cat-file -e "$before^{commit}" 2>/dev/null || choose full 'Vorgaenger ist im Checkout unbekannt'
git cat-file -e "$after^{commit}" 2>/dev/null || choose full 'Ende der Spanne ist im Checkout unbekannt'
git merge-base --is-ancestor "$before" "$after" 2>/dev/null || choose full 'Vorgaenger ist kein Vorfahr'

tmp=$(mktemp -d "${TMPDIR:-/tmp}/select-ci-lane.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

# Jeder Git-Schritt in eine eigene Datei: in einer Pipe ginge sein Exitcode verloren.
git diff --name-only -z --no-renames --ignore-submodules=none "$before" "$after" > "$tmp/span" \
  || choose full 'git diff gescheitert'
git rev-list "$before..$after" > "$tmp/commits" \
  || choose full 'git rev-list gescheitert'
git diff-tree --stdin --no-commit-id -r --root -c --name-only -z --no-renames --ignore-submodules=none \
  < "$tmp/commits" > "$tmp/each" || choose full 'git diff-tree gescheitert'

# NUL-getrennt lesen, damit Git keinen Namen in Anfuehrungszeichen setzt. Ein
# Zeilenumbruch im Namen ergibt zwei Zeilen; liegt eine ausserhalb, gilt voll.
tr '\000' '\n' < "$tmp/span" > "$tmp/lines"
tr '\000' '\n' < "$tmp/each" >> "$tmp/lines"
sort -u "$tmp/lines" > "$tmp/paths"

total=$(awk '$0 != "" { n++ } END { print n + 0 }' "$tmp/paths")
[ "$total" -gt 0 ] || choose full 'leere Spanne'
outside=$(awk -v scope="$scope" '$0 != "" && index($0, scope) != 1 { n++ } END { print n + 0 }' "$tmp/paths")
[ "$outside" -eq 0 ] || choose full "$outside von $total Pfad(en) ausserhalb von $scope"
choose fast "alle $total Pfad(e) unter $scope"
