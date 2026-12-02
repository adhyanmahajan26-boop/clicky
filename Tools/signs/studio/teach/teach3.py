"""Round 3 of "teach your own signs": which description vector should taught signs use, whatever the language
setting? A fair test on the same clips: one dataset's signs that the encoder never learned, read with
(a) the OTHER language's word model's description (it never learned any of the dataset's signs, nor saw its signers);
(b) the dataset's own language's word model that never learned those words: the threshold folds of a word-model run
    each hold out a tenth of the words, and each fold's model is used on its own held-out words only (it did see
    these signers, signing other words);
(c) both joined: each part L2-normalised, then concatenated (so the cosine distance is the mean of the two parts'
    cosine distances, and the app's reader stays as it is with a longer vector).
Every vector is read on the same episodes with the round-2 "ratio product" reader (description ratio x DTW ratio,
order by z-sum) and the round-2 leave-one-signer-out bars (other signers' untaught clips accepted at most 10%).

Episodes come from one fold at a time: N of the signer's held-out words with at least k+1 clips are taught, k clips
each. Untaught clips, two ways: "held-out" = the signer's clips of the fold's other held-out words (no encoder learned
any of them); "all" = every other clip of the signer (for (b) most of these are words its model learned). Each
signer's episodes from all folds are pooled before the bars are chosen.

Reads <folder>/<dataset>-fold<i>.npz (describe.py with --isl-checkpoint or --asl-checkpoint set to fold i's
checkpoint), the round-2 <dataset>-dtw.npz and the folds' folds.json (held_out_words). Run from Tools/signs with
PYTHONPATH=.:studio/teach :

    python studio/teach/teach3.py ~/sign-data/access/teach-cam-lb/folds include isl \\
        ~/sign-data/access/teach/include-dtw.npz ~/sign-data/runs/words-isl-include-cam-lb-folds/folds.json
    python studio/teach/teach3.py ~/sign-data/access/teach-cam-lb/folds-asl popsign asl \\
        ~/sign-data/access/teach/popsign-dtw.npz ~/sign-data/runs/words-asl-popsign-s1-hp-folds/folds.json
"""
import json
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

from teach import make_episodes, unit
from teach2 import per_sign_minimum, readings, summarise

READER = "ratio product"
VECTORS = ("a: other-language encoder", "b: own-language fold encoder", "c: joined")
UNTAUGHT_KINDS = ("held-out", "all")
SIZES = {"include": ((5, 1), (8, 1), (10, 1), (5, 2), (8, 2), (5, 3), (8, 3)),  # a signer has ~10 held-out words
         "popsign": ((5, 1), (10, 1), (20, 1), (5, 2))}  # few PopSign signers have 3+ clips of a word


def fold_vectors(data, fold_encoder):
    other_encoder = "asl" if fold_encoder == "isl" else "isl"
    other = unit(data[f"{other_encoder}_descriptions"].astype(np.float64))
    own = unit(data[f"{fold_encoder}_descriptions"].astype(np.float64))
    return {VECTORS[0]: other, VECTORS[1]: own, VECTORS[2]: unit(np.concatenate([other, own], axis=1))}


def run(folds, dtw, fold_encoder, k, n):
    """folds: [(data, held-out words)] -> {(vector, untaught kind): summarise() results} and episode counts"""
    record = {key: defaultdict(lambda: defaultdict(lambda: defaultdict(list))) for key in
              [(vector, kind) for vector in VECTORS for kind in UNTAUGHT_KINDS]}
    episode_count = 0
    for fold_number, (data, held_out) in enumerate(folds):
        rng = np.random.default_rng(fold_number)
        labels, signers = data["labels"], data["signers"]
        named = sorted(s for s in set(signers) if f"index_{s}" in dtw and not s.startswith("s"))
        held = np.flatnonzero(np.isin(labels, held_out))
        vectors = fold_vectors(data, fold_encoder)
        position = {}
        for signer in named:
            for place, index in enumerate(dtw[f"index_{signer}"]):
                position[index] = place
        for signer, enrol, taught, untaught, chosen in make_episodes(labels[held], signers[held], named, k, n, rng):
            episode_count += 1
            enrol, taught, untaught = (held[np.asarray(part, dtype=int)] for part in (enrol, taught, untaught))
            everything_else = np.flatnonzero((signers == signer) & ~np.isin(labels, list(chosen)))
            matrix = dtw[f"dtw_{signer}"]
            signs = np.array(sorted(chosen))
            enrol_labels = labels[enrol]
            for kind, untaught_clips in (("held-out", untaught), ("all", everything_else)):
                for part, test in (("taught", taught), ("untaught", untaught_clips)):
                    if len(test) == 0:
                        continue
                    dtw_sign = per_sign_minimum(matrix[np.ix_([position[i] for i in test], [position[i] for i in enrol])],
                                                enrol_labels, signs)
                    truth = labels[test]
                    for vector, rows in vectors.items():
                        desc_sign = per_sign_minimum(1.0 - rows[test] @ rows[enrol].T, enrol_labels, signs)
                        score, order, offer = readings(desc_sign, dtw_sign)[READER]
                        bucket = record[(vector, kind)][READER][signer]
                        bucket[f"{part}_score"] += list(score)
                        bucket[f"{part}_offer"] += list(offer)
                        if part == "taught":
                            bucket["top1"] += list(signs[order[:, 0]] == truth)
                            bucket["top3"] += list((signs[order[:, :3]] == truth[:, None]).any(1))
    results = {}
    for key, by_reader in record.items():
        signers_with_untaught = {s: b for s, b in by_reader[READER].items() if b["untaught_score"]}
        if len(signers_with_untaught) < 2:
            continue
        summary = summarise({READER: signers_with_untaught})
        if summary is not None:
            results[key] = summary[READER]
    return results, episode_count


def mean(results, key):
    return float(np.mean([r[key] for r in results]))


def main():
    folder, dataset, fold_encoder = Path(sys.argv[1]).expanduser(), sys.argv[2], sys.argv[3]
    dtw_path, folds_path = Path(sys.argv[4]).expanduser(), Path(sys.argv[5]).expanduser()
    held_out_words = json.loads(folds_path.read_text())["held_out_words"]
    folds = [(dict(np.load(folder / f"{dataset}-fold{number}.npz")), words) for number, words in enumerate(held_out_words)]
    dtw = dict(np.load(dtw_path))
    other_encoder = "ASL" if fold_encoder == "isl" else "ISL"
    lines = [f"# Teach your own signs, round 3: which description vector ({dataset}; a = {other_encoder} encoder, "
             f"b = {fold_encoder.upper()} fold encoders)", "", __doc__.split("Reads <folder>")[0].strip(),
             "", f"Held-out words per fold: {[len(words) for words in held_out_words]}. All numbers are % of clips, "
             "means over signers.", ""]
    runs = {(n, k): run(folds, dtw, fold_encoder, k, n) for n, k in SIZES[dataset]}
    for kind in UNTAUGHT_KINDS:
        lines += [f"## Untaught clips: {kind}", "",
                  "| N | k | vector | signers | episodes | closed top-1 | top-1 @10% | untaught accepted | "
                  "offer top-3 @10% | untaught offered | bar |", "|---|---|---|---|---|---|---|---|---|---|---|"]
        for n, k in SIZES[dataset]:
            results, episode_count = runs[(n, k)]
            for vector in VECTORS:
                r = results.get((vector, kind))
                if r is None:
                    lines.append(f"| {n} | {k} | {vector} | fewer than 2 signers | {episode_count} | | | | | | |")
                    continue
                lines.append(
                    f"| {n} | {k} | {vector} | {len(r)} | {episode_count} | {100 * mean(r, 'closed'):.1f} | "
                    f"{100 * mean(r, 'top1'):.1f} | {100 * mean(r, 'score_untaught'):.1f} | {100 * mean(r, 'offer3'):.1f} | "
                    f"{100 * mean(r, 'offer_untaught'):.1f} | {mean(r, 'score_bar'):.3f} |")
                print(lines[-1], kind, flush=True)
        lines.append("")
    (folder / f"results-round3-{dataset}.md").write_text("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
