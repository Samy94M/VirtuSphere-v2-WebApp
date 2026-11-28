#!/bin/sh
# Pruefstand der Fast-Gates ueber das Seed-Volume dieses Checkouts (N1c VOLKOPIE,
# QA1, 28.11.2026). Laeuft nur aus scripts/lib/check/runtime.ps1
# (Invoke-FastSourceCopy mit -Seed), im selben abgeschotteten Einmal-Container
# wie Docker/qa/qa-source-sync.sh.
#
# Die Kopie aus dem Checkout liest ueber die 9p-Freigabe von Docker Desktop und
# kostete 38 bis 205 s je Lauf. Das Seed-Volume (eins je Checkout) behaelt den
# letzten Stand. Dieses Skript gleicht es mit der Pruefsummenliste des Runners
# ab und liest aus dem Checkout nur, was fehlt oder anders ist; Ueberzaehliges
# loescht es. Danach kopiert es den Seed in das Volume dieses Laufs und schreibt
# dessen Pruefsummen. Ob das dem Checkout entspricht, entscheidet wie bisher der
# Runner aus seiner eigenen Liste (Compare-QaSourceHashes): der Seed ist kein
# Nachweis, nur eine Abkuerzung fuer das Lesen.
#
# Mounts: /qa-source Checkout (nur lesend), /qa-seed Seed-Volume, /qa-repo
# Volume dieses Laufs, /qa-evidence Laufverzeichnis/fast-source.
set -eu
# sort und comm muessen dieselbe Ordnung sehen.
LC_ALL=C
export LC_ALL

evidence=/qa-evidence
list=$evidence/qa-source.files
want=$evidence/qa-source.checkout.sha256
origin=$evidence/qa-source.origin.json
out=$evidence/qa-source.volume.sha256

if [ ! -s "$list" ] || [ ! -s "$want" ] || [ ! -s "$origin" ]; then
    echo "fast-source-seed: Dateiliste, Pruefsummen oder Herkunft fehlt unter $evidence" >&2
    exit 2
fi
if [ ! -d /qa-repo ] || [ ! -d /qa-seed ] || [ ! -d /qa-source ]; then
    echo "fast-source-seed: /qa-repo, /qa-seed oder /qa-source ist nicht gemountet" >&2
    exit 2
fi

# Zwei Laeufe aus demselben Checkout teilen den Seed: Abgleich und Kopie in
# den Lauf laufen unter einem Lock, das Lesen der Gates danach nicht mehr.
exec 9>/qa-seed/.lock
flock 9
mkdir -p /qa-seed/tree

cd /qa-seed/tree
find . -type f -print0 | sort -z | xargs -0 -r sha256sum > /tmp/seed.sha256

# Der Modus (etwa das Ausfuehrungsbit) steckt in keinem Inhalts-Hash. Er wird
# je Eintrag der Liste im Checkout gelesen (nur stat ueber 9p, kein Inhalt) und
# im Seed; eine Datei mit anderem Modus wird neu gelesen, ein Ordner bekommt
# seinen Modus per chmod. Am Ende vergleicht das Skript die Modi des
# Laufvolumes mit dem Checkout (Q2 der Koordination, 28.11.2026).
# Jedes stat ueber 9p wartet auf eine Antwort; acht Prozesse nebeneinander
# verkuerzen das. Jeder Teil schreibt in eine eigene Datei, damit sich keine
# Zeilen mischen; die Reihenfolge spielt keine Rolle (sortiert wird spaeter).
cd /qa-source
mkdir /tmp/modes
# shellcheck disable=SC2016
xargs -0 -r -P 8 -n 256 sh -c 'stat -c "%a %n" "$@" > "$(mktemp /tmp/modes/part.XXXXXX)"' stat-part < "$list"
cat /tmp/modes/part.* > /tmp/source.modes
cd /qa-seed/tree
find . -mindepth 1 \( -type f -o -type d \) -exec stat -c '%a %n' {} + | sed 's|^\([0-7]*\) \./|\1 |' > /tmp/seed.modes

# Abgleich: C <pfad> fehlt oder anders, M <pfad> nur der Modus anders,
# D <pfad> nur im Seed, P <modus> <ordner> Ordnermodus anders. Pfade aus
# qa-source.files, die keine Datei der Liste sind, sind die Ordner; sie
# kommen mit in die Kopie, damit ihr Modus stimmt (wie in qa-source-sync.sh).
tr '\0' '\n' < "$list" > /tmp/entries
awk '
    FILENAME == ARGV[1] { sub(/\r$/, ""); want[substr($0, 67)] = substr($0, 1, 64); next }
    FILENAME == ARGV[2] { p = substr($0, 67); sub(/^\.\//, "", p); have[p] = substr($0, 1, 64); next }
    FILENAME == ARGV[3] { sub(/\r$/, ""); if ($0 != "" && !($0 in want)) dirs[$0] = 1; next }
    FILENAME == ARGV[4] { i = index($0, " "); smode[substr($0, i + 1)] = substr($0, 1, i - 1); next }
    { i = index($0, " "); dmode[substr($0, i + 1)] = substr($0, 1, i - 1) }
    END {
        for (p in have) if (!(p in want)) print "D " p
        for (p in want) {
            if (!(p in have) || have[p] != want[p]) print "C " p
            else if (smode[p] != dmode[p]) print "M " p
        }
        for (d in dirs) {
            print "O " d
            if ((d in dmode) && smode[d] != dmode[d]) print "P " smode[d] " " d
        }
    }
' "$want" /tmp/seed.sha256 /tmp/entries /tmp/source.modes /tmp/seed.modes > /tmp/delta

modeonly=$(grep -c '^M ' /tmp/delta || true)
changed=$(grep -c '^[CM] ' /tmp/delta || true)
removed=$(grep -c '^D ' /tmp/delta || true)

{ grep '^D ' /tmp/delta || true; } | cut -c3- > /tmp/remove
while IFS= read -r path; do
    rm -f -- "./$path"
done < /tmp/remove
# Ordner, die der Checkout nicht mehr hat, gehen mit, auch einer, an dessen
# Stelle jetzt eine Datei steht.
{ grep '^O ' /tmp/delta || true; } | cut -c3- | sort > /tmp/dirs
find . -mindepth 1 -type d | sed 's|^\./||' | sort > /tmp/seed-dirs
comm -13 /tmp/dirs /tmp/seed-dirs > /tmp/remove-dirs
while IFS= read -r path; do
    rm -rf -- "./$path"
done < /tmp/remove-dirs

if [ "$changed" -gt 0 ]; then
    { cat /tmp/dirs; grep '^[CM] ' /tmp/delta | cut -c3-; } | tr '\n' '\0' > /tmp/copy
    cd /qa-source
    tar --create --file=- --null --verbatim-files-from --no-recursion --files-from=/tmp/copy \
        | tar --extract --file=- --directory=/qa-seed/tree
fi
{ grep '^P ' /tmp/delta || true; } | cut -c3- > /tmp/chmod-dirs
cd /qa-seed/tree
while IFS=' ' read -r mode path; do
    chmod "$mode" "./$path"
done < /tmp/chmod-dirs

# Das Volume dieses Laufs: erst leeren, dann aus dem Seed fuellen.
find /qa-repo -mindepth 1 -delete
mkdir /qa-repo/tree /qa-repo/meta
cp -a /qa-seed/tree/. /qa-repo/tree/
exec 9>&-

cd /qa-repo/tree
find . -type f -print0 | sort -z | xargs -0 -r sha256sum > /qa-repo/meta/qa-source.sha256
# Modi des Laufvolumes gegen den Checkout; der Runner vergleicht nur Inhalte.
find . -mindepth 1 \( -type f -o -type d \) -exec stat -c '%a %n' {} + | sed 's|^\([0-7]*\) \./|\1 |' | sort > /tmp/run.modes
sort /tmp/source.modes > /tmp/source.modes.sorted
cp /tmp/source.modes.sorted "$evidence/qa-source.modes"
if ! cmp -s /tmp/source.modes.sorted /tmp/run.modes; then
    echo "fast-source-seed: Modi in qa-repo/tree weichen vom Checkout ab:" >&2
    diff /tmp/source.modes.sorted /tmp/run.modes | head -20 >&2 || true
    exit 3
fi
cp "$origin" /qa-repo/meta/qa-source.origin.json
cp /qa-repo/meta/qa-source.sha256 "$out.tmp"
mv "$out.tmp" "$out"
echo "fast-source-seed: $changed aus dem Checkout gelesen (davon $modeonly nur Modus), $removed entfernt, $(wc -l < "$out") Dateien in qa-repo/tree"
