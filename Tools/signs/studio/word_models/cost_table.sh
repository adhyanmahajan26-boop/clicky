#!/bin/zsh
# What a word bar and a sentence bar cost, through the app's guess-and-ask (sign-eval ask, the shipped ask setting):
# sent right alone, sent wrong, asked, right in the end. One line per set. Never a *-final* folder.
# usage: [LANGUAGE_CODE=asl] [EXTRA="--reading leastSpellingConfidence=0.95"] \
#        cost_table.sh <label> <models folder> <word bar> <sentence bar> <out tsv> <name>=<folder>[@<split>] ...
# (ASL has no sentence model: its sentence bar is ignored by the reader.)
set -u
E=${SIGN_EVAL:-$HOME/sign-data/access/train-dec2/words/sign-eval}
L=${LANGUAGE_CODE:-isl}; UPPER=${(U)L}; extra=(${=EXTRA:-})
label=$1; M=$2; word_bar=$3; sentence_bar=$4; out=$5; shift 5
for spec in "$@"; do [[ $spec == *final* ]] && { echo "refusing $spec"; exit 1 }; done
folder=$(mktemp -d ~/sign-data/access/train-dec2/words/cost.XXXX)/models; cp -R $M $folder
/usr/bin/python3 -c "import json; p='$folder/SignWords$UPPER.reading.json'; d=json.load(open(p)); d['leastWordProbability']=$word_bar; json.dump(d,open(p,'w'),indent=1)"
for spec in "$@"; do (
  name=${spec%%=*}; rest=${spec#*=}; clips=${rest%@*}; split_arguments=()
  [[ $rest == *@* ]] && split_arguments=(--split ${rest#*@})
  manifest=$clips/manifest.csv
  for attempt in 1 2 3; do
    a=$($E ask --manifest $manifest --clips $clips --models $folder --language $L --least-sentence-confidence $sentence_bar $split_arguments $extra 2>&1)
    line=$(echo "$a" | grep '^top 0.5 gap 0.25 offer 0.12	' | head -1); [[ -n $line ]] && break
  done
  # setting, clips, sent%, sent right%, sent wrong%, asked%, asked right first%, asked right offered%, nothing%, right in the end%
  echo "$line" | awk -F'\t' -v l=$label -v w=$word_bar -v s=$sentence_bar -v n=$name 'BEGIN{OFS="\t"} {print l, w, s, n, $2, $4, $5, $6, $10}' >> $out ) &
done
wait
rm -rf ${folder:h}
