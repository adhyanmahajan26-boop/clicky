"""A word model's reading of one split at "not sure" bars: top-1, and for each bar the share answered and the share
right when answered (temperature from the checkpoint's calibration file, fitted on validation signers only).
usage: python held_out_reading.py <checkpoint> <split: val|test> <bar> [<bar> ...]   (run from Tools/signs)"""
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from signs.calibrate import CALIBRATION_FILE_SUFFIX, softmax_with_temperature  # noqa: E402
from signs.data import WordClipDataset, assign_splits, load_sources, references_in_split  # noqa: E402
from signs.evaluate import load_evaluation_model  # noqa: E402
from signs.training import load_checkpoint, pick_device  # noqa: E402
from signs.unknown_signs import _scores_and_descriptions  # noqa: E402

checkpoint_path, split = sys.argv[1], sys.argv[2]
bars = [float(value) for value in sys.argv[3:]]
checkpoint = load_checkpoint(checkpoint_path)
labels = list(checkpoint["labels"])
temperature = json.loads(Path(checkpoint_path.removesuffix(".pt") + CALIBRATION_FILE_SUFFIX).read_text())["temperature"]
device = pick_device("auto")
model = load_evaluation_model(checkpoint).to(device)
sources = load_sources(checkpoint["data_folders"])
references, _ = assign_splits(sources, checkpoint["seed"], saved_signer_splits=checkpoint["signer_splits"], language=checkpoint["language"])
chosen = [reference for reference in references_in_split(references, split) if reference.label in labels]
dataset = WordClipDataset(sources, chosen, labels, None, checkpoint["seed"], checkpoint["frame_count"])
scores, _ = _scores_and_descriptions(model, dataset, device)
probabilities = softmax_with_temperature(scores, temperature)
truth = np.array([labels.index(reference.label) for reference in dataset.sample_references])
right = probabilities.argmax(axis=1) == truth
top = probabilities.max(axis=1)
result = {"clips": int(len(truth)), "temperature": temperature, "top1": float(right.mean())}
for bar in bars:
    answered = top >= bar
    result[f"bar {bar:.2f}"] = {"answered": float(answered.mean()), "right_when_answered": float((answered & right).sum() / max(1, answered.sum())),
                                "wrong_sent": float((answered & ~right).mean())}
print(json.dumps(result))
