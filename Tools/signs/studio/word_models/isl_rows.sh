#!/bin/zsh
# Every ISL row for one models folder, through the app's own reader (sign-eval), into a tsv. Never a *-final* folder.
# usage: isl_rows.sh <models folder> <out tsv>
# Rows: dataset variants (INCLUDE test list: same signers as training, other takes), strangers' tuning halves
# (isl-tuning, and isl-tuning-2 when it exists) and their variants, never-taught signs, guess-and-ask, built streams.
set -u
E=${SIGN_EVAL:-$HOME/sign-data/access/train-dec2/words/sign-eval}; M=$1; out=$2
A=~/sign-data/access; X=~/sign-data/access/train-dec2/words/cross
[[ -x $E ]] || { echo "sign-eval missing: $E"; exit 1; }
clips_row() {  # <row name> <folder>: clips, answered, right when answered, right overall, 2+ signs
  local r attempt
  for attempt in 1 2 3; do  # many readers at once now and then lose one; read it again
    r=$($E clips --manifest $2/manifest.csv --clips $2 --models $M --language isl 2>&1)
    echo "$r" | grep -q 'right overall' && break
  done
  g() { echo "$r" | grep "$1" | head -1 | awk '{print $NF}' }
  printf "clips\t%s\t%s\tanswered %s\tright-when %s\tright %s\t2+ %s\n" $1 "$(g 'clips read')" "$(g 'read as a word')" "$(g 'right when')" "$(g 'right overall')" "$(g 'more than one')"; }
ask_row() {  # <row name> <folder>: the shipped ask setting and the shipped pick row
  local a attempt
  for attempt in 1 2 3; do
    a=$($E ask --manifest $2/manifest.csv --clips $2 --models $M --language isl 2>&1)
    echo "$a" | grep -q '^top 0.5 gap 0.25 offer 0.12	' && break
  done
  printf "ask\t%s\t%s\n" $1 "$(echo "$a" | grep '^top 0.5 gap 0.25 offer 0.12	' | head -1)"
  printf "pick\t%s\t%s\n" $1 "$(echo "$a" | grep '^0.05, up to 4	' | head -1)"; }
strangers=(isl-tuning); [[ -e $A/strangers/isl-tuning-2/manifest.csv ]] && strangers+=(isl-tuning-2)
for s in $strangers; do [[ $s == *final* ]] && { echo "refusing $s"; exit 1 }; done
{
for v in base mirror fps15 fps10 gaps hold laptop-tight laptop-loose laptop-back; do clips_row include-$v $A/p1/include-$v & done; wait
for s in $strangers; do clips_row $s $A/strangers/$s & ask_row $s $A/strangers/$s & done
for v in mirror fps15 fps10 gaps hold; do [[ -e $A/p1s/isl-tuning-$v ]] && clips_row isl-tuning-$v $A/p1s/isl-tuning-$v & done
ask_row include-base $A/p1/include-base & ask_row include-laptop-loose $A/p1/include-laptop-loose &
wait
for oov in isl-tuning-oov isl-tuning-2-oov; do
  [[ -e $A/strangers/$oov/manifest.csv ]] || continue
  r=$($E clips --manifest $A/strangers/$oov/manifest.csv --clips $A/strangers/$oov --models $M --language isl | grep 'read as a word' | awk '{print $NF}'); printf "oov\t%s answered(wrong)\t%s\n" $oov $r
done
r=$($E clips --manifest $X/popsign-as-isl.csv --clips $A/p1/popsign-base --models $M --language isl | grep 'read as a word' | awk '{print $NF}'); printf "oov\tpopsign-as-isl answered(wrong)\t%s\n" $r
stream_wer() {  # <manifest> <clips> <seed> [more]: word error rate, read again if a reader was lost
  local m=$1 c=$2 seed=$3 attempt r; shift 3
  for attempt in 1 2 3; do
    r=$($E stream --manifest $m --clips $c --models $M --language isl --streams 100 --seed $seed "$@" 2>&1)
    echo "$r" | grep -qE 'word error rate|^never-taught' && break
  done
  echo "$r"; }
for s in 1 2 3; do (
  i=$(stream_wer $A/p1/include-base/manifest.csv $A/p1/include-base $s | grep 'word error rate' | sed 's/.*: //')
  t=$(stream_wer $A/strangers/isl-tuning-merged/manifest.csv $A/strangers/isl-tuning-merged $s | grep 'word error rate' | sed 's/.*: //')
  n=$(stream_wer $X/popsign-as-isl.csv $A/p1/popsign-base $s --never-taught | grep '^never-taught' | sed -E 's/.*signs with a word read during them [0-9]+ = ([0-9.]+%)/\1/')
  printf "stream\tseed %s\tinclude WER %s\tstrangers-merged WER %s\tnever-taught popsign-as-isl %s\n" $s "$i" "$t" "$n" ) & done; wait
} > $out
cat $out
