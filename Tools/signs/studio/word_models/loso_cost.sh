#!/bin/zsh
# Guess-and-ask cost on INCLUDE's held-out signers: each leave-one-signer-out run exported (float16, as shipped) and
# read through the app on its own held-out signer's clips, at the given word and sentence bars.
# usage: loso_cost.sh <recipe> <word bar> <sentence bar> <out tsv> <signer> [<signer> ...]
set -u
HERE=${0:A:h}; recipe=$1; word_bar=$2; sentence_bar=$3; out=$4; shift 4
for signer in "$@"; do
  run=~/sign-data/experiments/loso-runs/loso-$signer-$recipe
  [[ -e $run/held-out-reading.json ]] || { echo "loso-$signer-$recipe not finished"; continue; }
  [[ -d ~/sign-data/access/train-dec2/words/models/loso-$signer-$recipe ]] || $HERE/make_models_folder.sh $run isl > /dev/null 2>&1
  $HERE/cost_table.sh $recipe ~/sign-data/access/train-dec2/words/models/loso-$signer-$recipe $word_bar $sentence_bar $out \
    "loso-$signer=$HOME/sign-data/experiments/loso-data/$signer-X@test"
done
