#!/bin/zsh
# One word model start to finish, with its three held-out-word folds trained at the same time as it (the GPU has room):
# train, calibrate on validation (temperature), threshold from held-out words, evaluate once on test, export to Core ML
# (float32 and float16), check Core ML against PyTorch.
# usage: [PERSON_CHANGES=..] [CAMERA_CHANGES=..] [WIDTH=384] [STAGES=3] [HEADS=8] [SEED=7] \
#        run_words_recipe.sh <run name> <asl|isl> <epochs> <packed data folder> <folder holding fold0-data..fold2-data>
# The data folder is used as it is (an existing packed snapshot, so nothing is copied). The fold data folders are
# linked from an earlier run of the same data (held-out words depend only on the data's words and seed 0), so they
# aren't packed again; pass "new" to build them from this data. Resumable: run it again with the same arguments.
set -eu
NAME=$1; LANGUAGE=$2; EPOCHS=$3; DATA=$4; FOLD_DATA_FROM=$5
REPO=${0:A:h:h:h}
PY=~/sign-data/venv/bin/python
RUN=~/sign-data/runs/$NAME
FOLDS=$RUN-folds
echo $$ > ~/sign-data/logs/run-$NAME.pid
recipe=()
[[ -n ${PERSON_CHANGES:-} ]] && recipe+=(--person-changes $PERSON_CHANGES)
[[ -n ${CAMERA_CHANGES:-} ]] && recipe+=(--camera-changes $CAMERA_CHANGES)
[[ -n ${WIDTH:-} ]] && recipe+=(--width $WIDTH)
[[ -n ${STAGES:-} ]] && recipe+=(--stage-count $STAGES)
[[ -n ${HEADS:-} ]] && recipe+=(--head-count $HEADS)
seed_arguments=()
[[ -n ${SEED:-} ]] && seed_arguments=(--seed $SEED)
cd $REPO
mkdir -p $FOLDS
train() {  # <run folder> <data folder> [more]
  local run=$1 data=$2; shift 2
  if [[ -e $run/checkpoint-last.pt ]]; then
    local done_epoch=$($PY -c "import json; print(json.loads(open('$run/log.jsonl').read().splitlines()[-1])['epoch'])")
    (( done_epoch + 1 >= EPOCHS )) && return 0
    $PY -m signs.train_words --data ignored --output $run --resume $run --epochs $EPOCHS $recipe
  else
    $PY -m signs.train_words --data $data --language $LANGUAGE --output $run --epochs $EPOCHS $recipe "$@"
  fi
}
if [[ $FOLD_DATA_FROM == new ]]; then
  $PY -m signs.unknown_signs folds --data $DATA --language $LANGUAGE --output $FOLDS --prepare-only
  FOLD_DATA_FROM=$FOLDS
fi
echo "$(date '+%F %T') training $NAME and its 3 folds"
train $RUN $DATA $seed_arguments > $RUN.train.log 2>&1 &
for fold in 0 1 2; do
  [[ -e $FOLDS/fold$fold-data ]] || ln -s $FOLD_DATA_FROM/fold$fold-data $FOLDS/fold$fold-data
  train $FOLDS/fold$fold-run $FOLDS/fold$fold-data > $FOLDS/fold$fold.train.log 2>&1 &
done
wait
# A stopped training (killed to make room, or crashed) must not be calibrated as if finished: run this again to resume.
for run in $RUN $FOLDS/fold0-run $FOLDS/fold1-run $FOLDS/fold2-run; do
  last_epoch=$($PY -c "import json; print(json.loads(open('$run/log.jsonl').read().splitlines()[-1])['epoch'])")
  (( last_epoch + 1 >= EPOCHS )) || { echo "$run stopped at epoch $last_epoch of $EPOCHS; run this again to resume"; exit 1; }
done
tail -1 $RUN/log.jsonl
echo "$(date '+%F %T') calibrating"
$PY -m signs.calibrate --checkpoint $RUN/checkpoint-best.pt --source apple | tail -3
echo "$(date '+%F %T') threshold from held-out words"
fold_shape=()
[[ -n ${WIDTH:-} ]] && fold_shape+=(--width $WIDTH)
[[ -n ${STAGES:-} ]] && fold_shape+=(--stage-count $STAGES)
[[ -n ${HEADS:-} ]] && fold_shape+=(--head-count $HEADS)
$PY -m signs.unknown_signs folds --data $DATA --language $LANGUAGE --output $FOLDS --epochs $EPOCHS ${PERSON_CHANGES:+--person-changes} ${PERSON_CHANGES:-} ${CAMERA_CHANGES:+--camera-changes} ${CAMERA_CHANGES:-} $fold_shape | tail -2
$PY -m signs.unknown_signs apply --checkpoint $RUN/checkpoint-best.pt --folds $FOLDS/folds.json | tail -2
echo "$(date '+%F %T') evaluating on test"
$PY -m signs.evaluate --checkpoint $RUN/checkpoint-best.pt --split test > $RUN/test.json
$PY -c "import json; d=json.load(open('$RUN/test.json')); print({k: v for k, v in d.items() if not isinstance(v, (list, dict))})"
mkdir -p $RUN/export $RUN/export16
$PY -m signs.export_coreml --checkpoint $RUN/checkpoint-best.pt --output $RUN/export/SignWords${(U)LANGUAGE}.mlpackage 2>&1 | grep -v -i warn || true
$PY -m signs.export_coreml --checkpoint $RUN/checkpoint-best.pt --output $RUN/export16/SignWords${(U)LANGUAGE}.mlpackage --float16 2>&1 | grep -v -i warn || true
PYTHONPATH=$REPO $PY ~/sign-data/tools/coreml_check.py $RUN/checkpoint-best.pt $RUN/export/SignWords${(U)LANGUAGE}.mlpackage 40 2>&1 | grep -v -i warn | tail -1
echo "$(date '+%F %T') done"
rm -f ~/sign-data/logs/run-$NAME.pid
