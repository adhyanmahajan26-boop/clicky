#!/bin/zsh
# The word model's "not sure" bar swept on tuning sets only, through the app's own reader: for each bar, a copy of the
# models folder with that bar in SignWords<LANG>.reading.json, then sign-eval clips and ask on each set.
# usage: bar_sweep.sh <models folder> <asl|isl> <out tsv> "<bars>" <set folder> [<set folder> ...]   (never *-final*)
set -u
# EXTRA: more sign-eval options for every read, e.g. EXTRA="--least-sentence-confidence 0.99"
extra=(${=EXTRA:-})
E=${SIGN_EVAL:-$HOME/sign-data/access/train-dec2/words/sign-eval}; M=$1; L=$2; out=$3; bars=(${=4}); shift 4
UPPER=${(U)L}
for s in "$@"; do [[ $s == *final* ]] && { echo "refusing $s"; exit 1 }; done
work=$(mktemp -d ~/sign-data/access/train-dec2/words/sweep.XXXX)
: > $out
for bar in $bars; do
  folder=$work/bar-$bar; cp -R $M $folder
  /usr/bin/python3 -c "import json,sys; p='$folder/SignWords$UPPER.reading.json'; d=json.load(open(p)); d['leastWordProbability']=$bar; json.dump(d,open(p,'w'),indent=1)"
  for s in "$@"; do (
    r=$($E clips --manifest $s/manifest.csv --clips $s --models $folder --language $L $extra 2>&1)
    g() { echo "$r" | grep "$1" | head -1 | awk '{print $NF}' }
    a=$($E ask --manifest $s/manifest.csv --clips $s --models $folder --language $L $extra 2>&1)
    printf "%s\t%s\tclips %s\tanswered %s\tright-when %s\tright %s\t2+ %s\task %s\tpick %s\n" $bar ${s:t} "$(g 'clips read')" "$(g 'read as a word')" "$(g 'right when')" "$(g 'right overall')" "$(g 'more than one')" \
      "$(echo "$a" | grep '^top 0.5 gap 0.25 offer 0.12	' | head -1 | cut -f2-)" "$(echo "$a" | grep '^0.05, up to 4	' | head -1 | cut -f2-)" >> $out ) &
  done
done
wait
rm -rf $work
sort $out -o $out; cat $out
