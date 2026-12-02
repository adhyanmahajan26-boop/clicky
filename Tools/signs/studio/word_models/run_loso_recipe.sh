#!/bin/zsh
# One leave-one-signer-out INCLUDE word run with a given training recipe, then its held-out signer read in Python:
# top-1 / top-5, and answered / right when answered at a "not sure" bar (temperature fitted on the validation signer).
# usage: run_loso_recipe.sh <run name> <test signer> <validation signer> <bar> [train_words options...]
# Runs land in ~/sign-data/experiments/loso-runs/<run name>; split folders (symlinks + packed copy) are shared.
set -eu
NAME=$1; TEST=$2; VAL=$3; BAR=$4; shift 4
HERE=${0:A:h}
SIGNERS=$HERE/../include_signers
REPO=${HERE:h:h}
PY=~/sign-data/venv/bin/python
DATA=~/sign-data/experiments/loso-data/$TEST-$VAL
RUN=~/sign-data/experiments/loso-runs/$NAME
mkdir -p ${DATA:h} ${RUN:h}
cd $REPO
[[ -e $DATA/packed.json ]] || { /usr/bin/python3 $SIGNERS/make_split.py $TEST $VAL $DATA; $PY -m signs.landmarks pack $DATA; }
echo "$(date '+%F %T') training $NAME"
if [[ -e $RUN/checkpoint-last.pt ]]; then
  $PY -m signs.train_words --data ignored --output $RUN --resume $RUN "$@"
else
  $PY -m signs.train_words --data $DATA --language isl --output $RUN "$@"
fi
$PY -m signs.calibrate --checkpoint $RUN/checkpoint-best.pt --source apple > $RUN/calibrate.txt
$PY -m signs.evaluate --checkpoint $RUN/checkpoint-best.pt --split test > $RUN/test.json
$PY $HERE/held_out_reading.py $RUN/checkpoint-best.pt test $BAR > $RUN/held-out-reading.json
echo "$(date '+%F %T') done $NAME: $(cat $RUN/held-out-reading.json)"
