"""Training volume of word runs: training clips, mean frames per clip (packed, 30 a second), total training frames,
and frames seen over the run (total frames x epochs). Each clip is cut or padded to 96 frames for the model, so
model frames seen = clips x 96 x epochs is given too.
usage: python studio/word_models/training_volume.py <run folder> [...]   (run from Tools/signs)"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from signs.data import assign_splits, load_sources, references_in_split  # noqa: E402
from signs.splits import TRAIN_SPLIT  # noqa: E402
from signs.training import load_checkpoint  # noqa: E402

print("| run | epochs | training clips | mean frames a clip | training frames | frames seen (x epochs) | model frames seen (96 a clip) |")
print("|---|---|---|---|---|---|---|")
for run in sys.argv[1:]:
    checkpoint = load_checkpoint(str(Path(run) / "checkpoint-last.pt"))
    labels = set(checkpoint["labels"])
    sources = load_sources(checkpoint["data_folders"])
    references, _ = assign_splits(sources, checkpoint["seed"], saved_signer_splits=checkpoint["signer_splits"], language=checkpoint["language"])
    training = [reference for reference in references_in_split(references, TRAIN_SPLIT) if reference.label in labels]
    lengths = [sources[r.source_number].clip(r.clip_number).shape[0] for r in training]
    epochs = checkpoint["settings"]["epochs"]
    total = sum(lengths)
    print(f"| {Path(run).name} | {epochs} | {len(training):,} | {total / len(training):.1f} | {total:,} | {total * epochs:,} | {len(training) * 96 * epochs:,} |")
