#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Snow Board Championship (Pocket): the save states' proofs, in simulation.
# From the repository root, with the harness built at the Pocket's timing
# (PIX=pocket OBJ=build/obj_ss sim/snowboar/build.sh: a save lets go at a
# clock of the frame, which the MAME timing's frame of no whole number of
# clocks only comes near) and the ROM images in build/pocket:
#
#   tools/pocket/state_test.sh set <set> [first every last [frames]]
#       One run plays the inputs and never saves. Another, on the same inputs,
#       saves from frame <first> to <last> at every <every>: its pictures,
#       samples (to the clock) and 68000 accesses must be the first's. Then every file is
#       loaded into a board that has only run its start-up, read back (the
#       same file), let go, and held to the run that never saved for
#       <frames> (300). The board clocks lost must be the first's too, frame
#       for frame, and each save must freeze in the frame it was asked in.
#       SPREAD=<lines> asks each time that many lines further round the frame
#       (they come with IRQ 6 otherwise).
#   tools/pocket/state_test.sh refuse <set> <another set>
#       Files of the other set, of this one with another ROM sum, size or
#       version, and of zeros: each refused, the game's pictures, samples and
#       accesses those of a run that was sent nothing.
#   tools/pocket/state_test.sh pocket <set> <frame>
#       A saving run and one loaded from its file, the same. Then through
#       pocket_state.sv with the bridge's clock: the same file as the board's
#       own window gives, a save with the Pocket's menu open, loads at the
#       bridge's fastest, a wake (the file under the Pocket's reset), each
#       held to the run that never saved.
#   tools/pocket/state_test.sh still <set> <frame>
#       A save read out at the pace the Pocket reads one (about 159 KB a
#       second, 83 pictures): every picture shown meanwhile must be the same
#       still, as the screen shows them.
#
# INPUTS= the input plan (build/sim/race.txt; "none" for none), EEPROM= an
# EEPROM image to boot from (MAME's nvram file), OUT= where the runs go
# (build/state/runs), BIN= the harness, JOBS= runs at a time (2), KEEP_REF=1
# keeps a set's run that never saved from before (a change only a save reaches).
set -uo pipefail
BIN="${BIN:-build/obj_ss/tb_snowboar}"; OUT="${OUT:-build/state/runs}"
INPUTS="${INPUTS:-build/sim/race.txt}"; JOBS="${JOBS:-2}"; EEPROM="${EEPROM:-}"
CMP="python3 -I tools/pocket/state_compare.py"
fails=0
game() { case $1 in snowboar) echo 0 ;; snowboara) echo 1 ;; *) echo "no set $1" >&2; exit 2 ;; esac; }
run() { # dir set frames [args]: one run, its log in dir/log
    local d=$1 s=$2 n=$3; shift 3; mkdir -p "$d"
    local in=(); [ "$INPUTS" != none ] && in=(--inputs "$INPUTS")
    local ee=(); [ -n "$EEPROM" ] && ee=(--eeprom "$EEPROM")
    "$BIN" "build/pocket/$s.rom" "$n" "$d" --game "$(game "$s")" --crc ${in[@]+"${in[@]}"} ${ee[@]+"${ee[@]}"} "$@" \
        2>&1 | grep -v '^frame ' > "$d/log"
}
slot() { while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do sleep 0.5; done; }
ok()  { if [ "$1" = 0 ]; then echo "PASS  $2"; else echo "FAIL  $2"; fails=$((fails + 1)); fi; }
same() { # what, reference, run, [args]
    local w=$1 t rc; shift
    t=$($CMP "$@"); rc=$?; ok $rc "$w: $(echo "$t" | grep -v -E '^(PASS|FAIL)$' | paste -sd';' -)"
}
# the file apart from its count of frames since power-on (bytes 28 to 31)
samefile() { cmp -s <(head -c 28 "$1") <(head -c 28 "$2") && cmp -s <(tail -c +33 "$1") <(tail -c +33 "$2"); }
froze() { grep -h "froze in frame" "$1" | sed 's/.*froze/      froze/'; }

cmd=${1:-}; shift || true
case "$cmd" in
set)
    s=$1; first=${2:-400}; every=${3:-350}; last=${4:-1450}; n=${5:-300}
    d=$OUT/$s
    if [ -n "${KEEP_REF:-}" ] && [ -s "$d/ref/board.txt" ]; then
        find "$d" -mindepth 1 -maxdepth 1 ! -name ref -exec rm -rf {} +     # the run that never saved, kept
    else
        rm -rf "$d"; mkdir -p "$d"; run "$d/ref" "$s" $((last + n + 20)) & slot
    fi
    run "$d/sav" "$s" $((last + 5)) --state-save "$first" "$d/s" --save-every "$every" ${SPREAD:+--save-spread "$SPREAD"} &
    wait
    # (each save leaves out the picture it froze in)
    same "$s saving against never saving" "$d/ref" "$d/sav" --clock --min $((last - 5 - (last - first) / every - 1))
    t=$(awk -F, 'FNR == 1 { next } FNR == NR { r[$1] = $10; next }
        { n++; a += r[$1]; b += $10; if (r[$1] != $10) { d++; if (d == 1) f = $1 } }
        END { printf "%d frames, %d lost never saving, %d saving", n, a, b; if (d) printf ", %d frames differ, the first %d", d, f; exit !(n && !d) }' \
        "$d/ref/stats.csv" "$d/sav/stats.csv"); ok $? "$s board clocks lost: $t"
    t=$(sed -n 's/.*asked in \([0-9]*\) at line [0-9-]*, at \([0-9]*\) \([0-9]*\) clocks on, IPL \([0-7]\) sampled \([0-7]\) \([0-7]\).*/\1 \2 \3 \4 \5 \6/p' "$d/sav/log" |
        awk '{ n++; if ($1 != $2) l++; if ($3 > m) m = $3; if ($4 != $5 || $5 != $6) i++ }
        END { printf "%d saves, %d late, %d clocks to the freeze at most, %d with the IPL samples unsettled", n, l, m, i; exit !(n && !l) }')
    ok $? "$s each save froze in its frame: $t"
    files=("$d"/s_*.sta); i=0
    for f in "${files[@]}"; do
        slot; b=$(basename "$f" .sta)
        run "$d/$b" "$s" 100000 --state-load "$f" --load-at 20 --resave "$d/$b.again" --after "$n" &
        i=$((i + 1)); echo "$i of ${#files[@]}"
    done
    wait
    for f in "${files[@]}"; do
        b=$(basename "$f" .sta)
        samefile "$f" "$d/$b.again"; ok $? "$s $b read back"
        same "$s $b loaded against never saving" "$d/ref" "$d/$b" --min $((n - 5))
        grep -h "froze in frame" "$d/sav/log" | grep "/$b.sta" | sed 's/.*froze/      froze/'
    done ;;
refuse)
    s=$1; o=$2; d=$OUT/refuse-$s; rm -rf "$d"; mkdir -p "$d"
    run "$d/ref" "$s" 130 & slot
    run "$d/mine" "$s" 100000 --state-save 60 "$d/mine.sta" --after 2 & slot
    run "$d/other" "$o" 100000 --state-save 60 "$d/other.sta" --after 2 & wait
    python3 -I - "$d" <<'P'
import sys
d = sys.argv[1]; b = bytearray(open(d + "/mine.sta", "rb").read())
def out(n, at, v):
    c = bytearray(b); c[at] ^= v; open(f"{d}/{n}.sta", "wb").write(c)
out("magic", 0, 1); out("version", 5, 1); out("set", 7, 1); out("size", 9, 1); out("words", 15, 1); out("sum", 18, 1)
open(d + "/zeros.sta", "wb").write(bytes(len(b)))
P
    for k in other magic version set size words sum zeros; do
        slot; run "$d/r_$k" "$s" 130 --state-load "$d/$k.sta" --load-at 40 --pocket &
    done; wait
    for k in other magic version set size words sum zeros; do
        grep -q "answered an error; the game goes on" "$d/r_$k/log"; ok $? "a file of wrong $k: refused"
        same "a file of wrong $k: the game" "$d/ref" "$d/r_$k" --min 100
    done ;;
pocket)
    s=$1; f=$2; n=60; d=$OUT/pocket-$s; rm -rf "$d"; mkdir -p "$d"
    run "$d/ref" "$s" $((f + n + 20)) & slot
    run "$d/win" "$s" 100000 --state-save "$f" "$d/win.sta" --after "$n" & slot
    run "$d/br" "$s" 100000 --state-save "$f" "$d/br.sta" --after "$n" --pocket & slot
    run "$d/menu" "$s" 100000 --state-save "$f" "$d/menu.sta" --after "$n" --pocket --pocket-menu & wait
    froze "$d/win/log"; froze "$d/menu/log"
    samefile "$d/win.sta" "$d/br.sta"; ok $? "the bridge's file is the window's"
    same "saving through the bridge" "$d/ref" "$d/br" --min $((n - 5))
    same "saving with the menu open" "$d/ref" "$d/menu" --min $((n - 5))
    run "$d/lwin" "$s" 100000 --state-load "$d/win.sta" --load-at 20 --after "$n" & slot
    L="--state-load $d/br.sta --load-at 20 --pocket --after $n"
    run "$d/l" "$s" 100000 $L --resave "$d/br.again" & slot
    run "$d/wake" "$s" 100000 $L --pocket-reset & slot
    run "$d/lmenu" "$s" 100000 --state-load "$d/menu.sta" --load-at 20 --pocket --after "$n" & wait
    same "saved beside loaded" "$d/win" "$d/lwin" --min $((n - 1))
    samefile "$d/br.sta" "$d/br.again"; ok $? "loaded through the bridge and read back"
    for k in l wake lmenu; do same "loaded ($k)" "$d/ref" "$d/$k" --min $((n - 5)); done ;;
still)
    s=$1; f=$2; d=$OUT/still-$s-$f; rm -rf "$d"; mkdir -p "$d"
    run "$d" "$s" 100000 --state-save "$f" "$d/s.sta" --after 3 --pocket --pocket-period 1870 --held-dump
    froze "$d/log"
    n=$(wc -l < "$d/held.txt" | tr -d ' '); u=$(awk '{print $3}' "$d/held.txt" | sort -u | wc -l | tr -d ' ')
    [ "$n" -ge 60 ] && [ "$u" = 1 ]; ok $? "$s at $f: $n pictures shown while the state was read, all one still ($u)" ;;
*)  sed -n '4,34p' "$0"; exit 2 ;;
esac
echo; [ $fails = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
