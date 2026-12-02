"""Score every clip of a dataset with both shipped word models and keep each model's calibrated probabilities and
pooled description vector, so the "teach your own signs" measurements (teach.py) never run a model again.

Run from Tools/signs with PYTHONPATH=. :

    python studio/teach/describe.py popsign  ~/sign-data/landmarks/popsign  ~/sign-data/access/teach/popsign.npz
    python studio/teach/describe.py include  ~/sign-data/landmarks/include  ~/sign-data/access/teach/include.npz
    python studio/teach/describe.py strangers ~/sign-data/net-test         ~/sign-data/access/teach/strangers.npz

To measure another word model (same width) pass its checkpoint with --isl-checkpoint / --asl-checkpoint, e.g. a
retrain or a threshold fold that held words out:

    python studio/teach/describe.py include ~/sign-data/landmarks/include ~/sign-data/access/teach-cam-lb/include.npz \
        --isl-checkpoint ~/sign-data/runs/words-isl-include-cam-lb/checkpoint-best.pt

The output (never committed) holds clip ids, labels, signers and, per model (asl, isl), `<model>_probabilities`
[N, words] and `<model>_descriptions` [N, width]. INCLUDE has no signer column; the signer comes from
studio/include_signers (session -> signer letter; a session with no letter is "s<number>").
"""
import argparse
import csv
import json
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import torch

from signs.evaluate import load_evaluation_model
from signs.features import compute_features, fit_to_frame_count, trim_frames_without_hands
from signs.frame_rate import resample_clip_to_30_per_second
from signs.landmarks import read_clip
from signs.training import load_checkpoint

RUNS = Path.home() / "sign-data/runs"
MODELS = {
    "asl": RUNS / "words-asl-popsign-s1/checkpoint-best.pt",
    "isl": RUNS / "words-isl-include/checkpoint-best.pt",
}
INCLUDE_SIGNERS = Path(__file__).resolve().parent.parent / "include_signers"


class WordScorer:
    def __init__(self, checkpoint_path: Path):
        checkpoint = load_checkpoint(str(checkpoint_path))
        self.model = load_evaluation_model(checkpoint)
        self.labels = checkpoint["labels"]
        self.frame_count = checkpoint["frame_count"]
        calibration = json.loads(Path(str(checkpoint_path).replace(".pt", ".calibration.json")).read_text())
        self.temperature = calibration["temperature"]

    def score(self, feature_list):
        """[features [T, 117]] -> (calibrated probabilities [N, words], descriptions [N, width])."""
        fitted = [fit_to_frame_count(features, self.frame_count) for features in feature_list]
        probabilities, descriptions = [], []
        with torch.no_grad():
            for start in range(0, len(fitted), 256):
                batch = fitted[start:start + 256]
                features = torch.from_numpy(np.stack([item[0] for item in batch]))
                masks = torch.from_numpy(np.stack([item[1] for item in batch]))
                scores, description = self.model(features, masks)
                probabilities.append(torch.softmax(scores / self.temperature, dim=1).numpy())
                descriptions.append(description.numpy())
        return np.concatenate(probabilities), np.concatenate(descriptions)


def clip_features(job):
    path, fps, width, height = job
    clip = resample_clip_to_30_per_second(read_clip(path), float(fps))
    return compute_features(trim_frames_without_hands(clip), float(width), float(height)).astype(np.float32)


def dataset_rows(kind: str, folder: Path):
    """[(path, fps, width, height, clip id, label, signer, split)]"""
    if kind in ("popsign", "include"):
        with open(folder / "manifest.csv") as manifest_file:
            manifest = list(csv.DictReader(manifest_file))
        signer_of_clip = {}
        if kind == "include":
            sessions = json.loads((INCLUDE_SIGNERS / "sessions.json").read_text())
            letters = json.loads((INCLUDE_SIGNERS / "signers.json").read_text())
            for number, session in enumerate(sessions):
                for clip_id in session["clips"]:
                    signer_of_clip[clip_id] = letters.get(str(number), f"s{number}")
        return [
            (folder / f"{row['clip_id']}.npy", row["fps"] or 0, row["width"] or 0, row["height"] or 0,
             row["clip_id"], row["label"], signer_of_clip.get(row["clip_id"], row["signer"]), row["split"])
            for row in manifest
        ]
    rows = []  # strangers: one web clip each, labels and frame rate from the net-test score sheets
    for language in ("asl", "isl"):
        with open(folder / f"scores-{language}.tsv") as sheet:
            for row in csv.DictReader(sheet, delimiter="\t"):
                path = folder / "results/landmarks" / f"{language}-{row['id']}.npy"
                if not path.exists() or not row["label"]:
                    continue
                width, height = (row["size"].split("x") + ["0", "0"])[:2] if row["size"] else ("0", "0")
                rows.append((path, row["fps"] or 0, width, height, f"{language}-{row['id']}", row["label"],
                             f"web-{language}-{row['id']}", row["kind"]))
    return rows


def main():
    parser = argparse.ArgumentParser(description="Score a dataset with both word models for the teach measurements.")
    parser.add_argument("kind", choices=("popsign", "include", "strangers"))
    parser.add_argument("folder", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--isl-checkpoint", type=Path, default=MODELS["isl"],
                        help="ISL word model checkpoint (default: the shipped words-isl-include)")
    parser.add_argument("--asl-checkpoint", type=Path, default=MODELS["asl"],
                        help="ASL word model checkpoint (default: the shipped words-asl-popsign-s1)")
    arguments = parser.parse_args()
    kind, folder, output = arguments.kind, arguments.folder.expanduser(), arguments.output.expanduser()
    models = {"asl": arguments.asl_checkpoint.expanduser(), "isl": arguments.isl_checkpoint.expanduser()}
    for name, checkpoint_path in models.items():
        print(f"{name}: {checkpoint_path}")
    rows = dataset_rows(kind, folder)
    with ProcessPoolExecutor(max_workers=12) as pool:
        features = list(pool.map(clip_features, [row[:4] for row in rows], chunksize=64))
    kept = [index for index, item in enumerate(features) if len(item) > 0]
    print(f"{kind}: {len(rows)} clips, {len(rows) - len(kept)} with no hand dropped")
    saved = {
        "clip_ids": np.array([rows[i][4] for i in kept]),
        "labels": np.array([rows[i][5] for i in kept]),
        "signers": np.array([rows[i][6] for i in kept]),
        "splits": np.array([rows[i][7] for i in kept]),
    }
    for name, checkpoint_path in models.items():
        scorer = WordScorer(checkpoint_path)
        probabilities, descriptions = scorer.score([features[i] for i in kept])
        saved[f"{name}_probabilities"] = probabilities.astype(np.float32)
        saved[f"{name}_descriptions"] = descriptions.astype(np.float32)
        saved[f"{name}_vocabulary"] = np.array(scorer.labels)
        print(f"  {name}: descriptions {descriptions.shape}")
    output.parent.mkdir(parents=True, exist_ok=True)
    np.savez(output, **saved)


if __name__ == "__main__":
    main()
