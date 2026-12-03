#!/bin/zsh
# A models folder like the shipped one with a run's float16 word model in place of the shipped one (compiled), its
# labels and reading files, and the shipped sentence and spelling models next to it.
# usage: make_models_folder.sh <run name, or a run folder> <asl|isl>  -> ~/sign-data/access/train-dec2/words/models/<run name>
set -eu
NAME=${1:t}; UPPER=${(U)2}
SHIPPED=${0:A:h:h:h:h:h}/Resources/SignModels
RUN=~/sign-data/runs/$NAME; [[ -d $1 ]] && RUN=${1:A}
OUT=~/sign-data/access/train-dec2/words/models/$NAME
[[ -e $RUN/export16/SignWords$UPPER.mlpackage ]] || { cd ${0:A:h:h:h}; mkdir -p $RUN/export16
  ~/sign-data/venv/bin/python -m signs.export_coreml --checkpoint $RUN/checkpoint-best.pt --output $RUN/export16/SignWords$UPPER.mlpackage --float16 2>&1 | grep -v -i warn || true; }
rm -rf $OUT; mkdir -p $OUT
for f in $SHIPPED/*(N); do base=${f:t}; [[ $base == SignWords$UPPER.* || $base == README.md ]] && continue; cp -R $f $OUT/; done
xcrun coremlcompiler compile $RUN/export16/SignWords$UPPER.mlpackage $OUT >/dev/null
cp $RUN/export16/SignWords$UPPER.labels.json $RUN/export16/SignWords$UPPER.reading.json $OUT/
echo $OUT
