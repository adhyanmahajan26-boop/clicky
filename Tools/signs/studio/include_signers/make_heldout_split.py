"""An INCLUDE copy for measuring on people and signs a model never saw: some signers are test, some validation, the
rest train, and a seeded share of the words (never a basic word) is held out of training altogether, so its clips by
validation and test signers are never-taught signs. Clips are symlinked; the manifest has `signer` filled from
sessions → signers (signers.json) and the split written out. Clips of sessions with no signer are left out.

usage: make_heldout_split.py --test K,Q,W,N --validation X,C --held-out-share 0.1 --seed 0 \
           --keep-words hello,good,... <out folder>
Writes <out>/manifest.csv and <out>/heldout.json (signers and words held out)."""
import argparse
import csv
import json
import os
import random
from pathlib import Path

HERE = Path(__file__).parent

arguments = argparse.ArgumentParser()
arguments.add_argument("--test", required=True)
arguments.add_argument("--validation", required=True)
arguments.add_argument("--held-out-share", type=float, default=0.1)
arguments.add_argument("--seed", type=int, default=0)
arguments.add_argument("--keep-words", default="", help="words never held out (the basic words)")
arguments.add_argument("--source", default=str(Path.home() / "sign-data/landmarks/include"))
arguments.add_argument("output")
options = arguments.parse_args()

test_signers = set(options.test.split(","))
validation_signers = set(options.validation.split(","))
sessions = json.load(open(HERE / "sessions.json"))
signers = json.load(open(HERE / "signers.json"))
signer_of_clip = {clip: signers[str(number)] for number, session in enumerate(sessions) if str(number) in signers
                  for clip in session["clips"]}
source = Path(options.source)
output = Path(options.output)
output.mkdir(parents=True, exist_ok=True)
with open(source / "manifest.csv") as manifest_in:
    reader = csv.DictReader(manifest_in)
    field_names = reader.fieldnames
    rows = [row for row in reader if row["language"] == "isl"]
kept_words = set(word for word in options.keep_words.split(",") if word)
candidate_words = sorted({row["label"] for row in rows} - kept_words)
held_out_words = sorted(random.Random(options.seed).sample(candidate_words, round(len(candidate_words) * options.held_out_share)))
held_out_set = set(held_out_words)
counts = {"train": 0, "val": 0, "test": 0, "dropped held-out train": 0}
with open(output / "manifest.csv", "w", newline="") as manifest_out:
    writer = csv.DictWriter(manifest_out, fieldnames=field_names)
    writer.writeheader()
    for row in rows:
        signer = signer_of_clip.get(row["clip_id"])
        if signer is None:
            continue
        split = "test" if signer in test_signers else "val" if signer in validation_signers else "train"
        if split == "train" and row["label"] in held_out_set:
            counts["dropped held-out train"] += 1
            continue
        row["signer"], row["split"] = signer, split
        counts[split] += 1
        link = output / f"{row['clip_id']}.npy"
        if not link.exists():
            os.symlink(source / f"{row['clip_id']}.npy", link)
        writer.writerow(row)
(output / "heldout.json").write_text(json.dumps({
    "test_signers": sorted(test_signers), "validation_signers": sorted(validation_signers),
    "held_out_words": held_out_words, "seed": options.seed, "counts": counts}, indent=1) + "\n")
print(output.name, counts, f"{len(held_out_words)} words held out")
