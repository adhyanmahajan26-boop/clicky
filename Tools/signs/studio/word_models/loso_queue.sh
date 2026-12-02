#!/bin/zsh
# Leave-one-signer-out runs for several recipes on INCLUDE's 4 held-out signers (K, Q, W, N; validation signer X),
# two at a time. usage: loso_queue.sh <recipe name> "<train_words options>" [<recipe name> "<options>" ...]
HERE=${0:A:h}
jobs_list=()
while (( $# >= 2 )); do
  for signer in K Q W N; do jobs_list+="$signer|$1|$2"; done
  shift 2
done
running=0
for spec in $jobs_list; do
  signer=${spec%%|*}; rest=${spec#*|}; recipe=${rest%%|*}; train_options=${rest#*|}
  $HERE/run_loso_recipe.sh loso-$signer-$recipe $signer X 0.95 --epochs 120 ${=train_options} > ~/sign-data/logs/loso-$signer-$recipe.log 2>&1 &
  running=$((running+1)); if (( running % 2 == 0 )); then wait; fi
done
wait
echo "$(date '+%F %T') loso queue done"
