"""Taught signs with a small book (2 Dec 2026): with 3 taught signs an untaught sign ("pocket") was read as the taught
"white". The clear-cut test is relative (the nearest sign against the next nearest), so with few signs an untaught
stretch that is far from everything can still be "clearly" nearest one of them. This measures, for 3, 5 and 10 taught
signs, the shipped rule against the shipped rule plus an absolute bar on the nearest description distance, chosen
leave-one-signer-out so other signers' untaught clips are accepted at most 10% of the time.

Same protocol and data as teach2.py (INCLUDE signers, Indian signs read with the American model's descriptions, so
every sign is one the model never learned). CPU only, numbers on disk, no model runs.

Run from Tools/signs with PYTHONPATH=.:studio/teach :  python studio/teach/teach4.py ~/sign-data/access/teach
(add --fixed to check the shipped fixed bars on fresh episodes, seed 100, at 3, 4, 5, 7 and 10 signs)
"""
import json
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

from teach import make_episodes, unit
from teach2 import per_sign_minimum, ratio_of, zscore

LIMIT = 0.10


def shipped_accept_bar(n):
    return min(0.111 + 0.154 * np.log(min(max(n, 5), 50)), 0.55)


def run(data, dtw, encoder, signer_list, k, n, seed=0, repeats=4):
    labels, signers = data["labels"], data["signers"]
    rows = unit(data[f"{encoder}_descriptions"].astype(np.float64))
    position = {}
    for signer in signer_list:
        if f"index_{signer}" in dtw:
            for place, index in enumerate(dtw[f"index_{signer}"]):
                position[index] = place
    record = defaultdict(lambda: defaultdict(list))
    for repeat in range(repeats):
        rng = np.random.default_rng(seed + repeat)
        for signer, enrol, taught, untaught, chosen in make_episodes(labels, signers, signer_list, k, n, rng):
            matrix = dtw[f"dtw_{signer}"]
            signs = np.array(sorted(chosen))
            enrol_labels = labels[enrol]
            for part, test in (("taught", taught), ("untaught", untaught)):
                desc_sign = per_sign_minimum(1.0 - rows[test] @ rows[enrol].T, enrol_labels, signs)
                dtw_full = matrix[np.ix_([position[i] for i in test], [position[i] for i in enrol])]
                dtw_sign = per_sign_minimum(dtw_full, enrol_labels, signs)
                order = np.argsort(zscore(desc_sign) + zscore(dtw_sign), axis=1)
                ratio = ratio_of(desc_sign, order[:, 0]) * ratio_of(dtw_sign, order[:, 0])
                nearest = desc_sign[np.arange(len(desc_sign)), order[:, 0]]
                bucket = record[signer]
                bucket[f"{part}_ratio"] += list(ratio)
                bucket[f"{part}_nearest"] += list(nearest)
                if part == "taught":
                    bucket["right"] += list(signs[order[:, 0]] == labels[test])
    return record


def evaluate(record, n):
    """Shipped rule, and shipped rule + an absolute nearest-description bar chosen leave-one-signer-out."""
    signers = sorted(record)
    if len(signers) < 2:
        return None
    ratio_bar = shipped_accept_bar(n)
    every_nearest = np.concatenate([np.array(record[s]["untaught_nearest"] + record[s]["taught_nearest"]) for s in signers])
    grid = np.unique(np.quantile(every_nearest, np.linspace(0, 1, 2001)))
    out = {"shipped": defaultdict(list), "with absolute bar": defaultdict(list)}
    for signer in signers:
        b = {key: np.array(value) for key, value in record[signer].items()}
        shipped_taught = b["taught_ratio"] <= ratio_bar
        shipped_untaught = b["untaught_ratio"] <= ratio_bar
        out["shipped"]["right"].append(float((shipped_taught & b["right"]).mean()))
        out["shipped"]["untaught"].append(float(shipped_untaught.mean()))
        # The absolute bar from the other signers: the largest that keeps their untaught accepted at most 10%.
        curves = []
        for other in signers:
            if other == signer:
                continue
            o = {key: np.array(value) for key, value in record[other].items()}
            accepted = (o["untaught_ratio"][None, :] <= ratio_bar) & (o["untaught_nearest"][None, :] <= grid[:, None])
            curves.append(accepted.mean(1))
        allowed = np.flatnonzero(np.mean(curves, axis=0) <= LIMIT)
        bar = grid[allowed[-1]] if len(allowed) else 0.0
        taught_ok = shipped_taught & (b["taught_nearest"] <= bar)
        untaught_ok = shipped_untaught & (b["untaught_nearest"] <= bar)
        out["with absolute bar"]["right"].append(float((taught_ok & b["right"]).mean()))
        out["with absolute bar"]["untaught"].append(float(untaught_ok.mean()))
        out["with absolute bar"]["bar"].append(float(bar))
    pooled = []
    for signer in signers:
        b = {key: np.array(value) for key, value in record[signer].items()}
        pooled.append((b["untaught_ratio"], b["untaught_nearest"]))
    ratios = np.concatenate([p[0] for p in pooled]); nearests = np.concatenate([p[1] for p in pooled])
    accepted = (ratios[None, :] <= ratio_bar) & (nearests[None, :] <= grid[:, None])
    allowed = np.flatnonzero(accepted.mean(1) <= LIMIT)
    pooled_bar = float(grid[allowed[-1]]) if len(allowed) else 0.0
    return {name: {key: float(np.mean(values)) for key, values in result.items()} for name, result in out.items()} | {
        "signers": len(signers), "ratio bar": float(ratio_bar), "pooled absolute bar": pooled_bar}


def small_book_bar(n, k):
    """The absolute bar the Swift side ships (SignTaughtSignBars.nearestDescriptionBar): 0.33 under 5 taught signs,
    0.40 from 5 to 9, none from 10 on, each lowered by 0.0273 x ln(examples per sign) (0.03 at 3 examples: more
    examples put an untaught sign nearer one of them too). From the leave-one-signer-out bars above (N=3: 0.369 with 1
    example, 0.331 with 3; N=5 with 3 examples: 0.399; N=10: never binding), and a first fixed check on fresh episodes
    where 0.33 at N=3 with 3 examples still let in 11.1%."""
    lowered = 0.0273 * np.log(max(k, 1))
    if n < 5:
        return 0.33 - lowered
    if n < 10:
        return 0.40 - lowered
    return float("inf")


def evaluate_fixed(record, n, k):
    """Shipped ratio rule plus the fixed small-book bar, per signer and averaged (no fitting: the check of the rule)."""
    ratio_bar, bar = shipped_accept_bar(n), small_book_bar(n, k)
    right, untaught = [], []
    for signer in sorted(record):
        b = {key: np.array(value) for key, value in record[signer].items()}
        right.append(float(((b["taught_ratio"] <= ratio_bar) & (b["taught_nearest"] <= bar) & b["right"]).mean()))
        untaught.append(float(((b["untaught_ratio"] <= ratio_bar) & (b["untaught_nearest"] <= bar)).mean()))
    return {"fixed bar": bar, "right": float(np.mean(right)), "untaught": float(np.mean(untaught)),
            "worst signer untaught": float(np.max(untaught))}


def main_fixed(folder):
    include = dict(np.load(folder / "include.npz"))
    include_dtw = dict(np.load(folder / "include-dtw.npz"))
    include_named = sorted(s for s in set(include["signers"]) if not s.startswith("s"))
    results = {}
    for n in (3, 4, 5, 7, 10):
        for k in (1, 3):
            record = run(include, include_dtw, "asl", include_named, k, n, seed=100)
            summary = evaluate_fixed(record, n, k) | {"shipped": evaluate(record, n)["shipped"]}
            results[f"N={n} k={k}"] = summary
            print(f"N={n} k={k}", json.dumps(summary), flush=True)
    (folder / "results-round4-fixed-bar.json").write_text(json.dumps(results, indent=1))


def main():
    if len(sys.argv) > 2 and sys.argv[2] == "--fixed":
        main_fixed(Path(sys.argv[1]).expanduser())
        return
    folder = Path(sys.argv[1]).expanduser()
    include = dict(np.load(folder / "include.npz"))
    include_dtw = dict(np.load(folder / "include-dtw.npz"))
    include_named = sorted(s for s in set(include["signers"]) if not s.startswith("s"))
    results = {}
    for n in (3, 5, 10):
        for k in (1, 3):
            record = run(include, include_dtw, "asl", include_named, k, n)
            summary = evaluate(record, n)
            results[f"N={n} k={k}"] = summary
            print(f"N={n} k={k}", json.dumps(summary), flush=True)
    (folder / "results-round4-small-books.json").write_text(json.dumps(results, indent=1))


if __name__ == "__main__":
    main()
