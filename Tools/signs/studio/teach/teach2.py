"""Round 2 of "teach your own signs": model-free DTW, DTW combined with the description vector, and k=5.
Same protocol as teach.py (episodes per signer, bar chosen leave-one-signer-out for at most 10% of the signer's
untaught clips accepted). Reads <folder>/{popsign,include}.npz (describe.py) and <folder>/{...}-dtw.npz (dtw.py).

Per test clip each taught sign gets a distance (its nearest stored example). Readers:
- desc ratio: cosine distance of description vectors; score = nearest / nearest other sign (round 1's best).
- dtw ratio: the DTW distance; same ratio score.
- z-sum: per clip, each distance is z-scored across the taught signs and the two are added; read = the lowest
  sum; score = lowest minus second lowest (more negative = clearer).
- ratio product: read = the lowest z-sum; score = desc ratio x dtw ratio of that sign (also with the dtw ratio
  square-rooted, so DTW counts half as much).
- rank-sum: read = the lowest sum of the two ranks (z-sum breaks ties); score = the z-sum gap.
Columns: top-1 = accepted and right; top-3 = accepted and the right sign among the 3 best; both at the bar where
the other signers' untaught clips are accepted at most 10% of the time. "offer top-3": the right sign among the
3 best for clips whose nearest raw distance is under a second bar (other signers' untaught clips offered at most
10%), i.e. what an unsure "X?" with three guesses would show.

Run from Tools/signs with PYTHONPATH=.:studio/teach :  python studio/teach/teach2.py ~/sign-data/access/teach
"""
import json
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

from teach import make_episodes, unit

LIMIT = 0.10
READERS = ("desc ratio", "dtw ratio", "z-sum", "ratio product", "ratio product, dtw^0.5", "rank-sum")


def per_sign_minimum(distance, enrol_labels, signs):
    return np.stack([distance[:, enrol_labels == sign].min(1) for sign in signs], axis=1)


def ratio_of(per_sign, read_index):
    rows = np.arange(len(per_sign))
    own = per_sign[rows, read_index]
    other = per_sign.copy()
    other[rows, read_index] = np.inf
    return own / np.maximum(other.min(1), 1e-9)


def zscore(per_sign):
    return (per_sign - per_sign.mean(1, keepdims=True)) / np.maximum(per_sign.std(1, keepdims=True), 1e-9)


def readings(desc_sign, dtw_sign):
    """-> {reader: (score [T], order [T, signs] best first, offer score [T])}"""
    out = {}
    for name, per_sign in (("desc ratio", desc_sign), ("dtw ratio", dtw_sign)):
        order = np.argsort(per_sign, axis=1)
        out[name] = (ratio_of(per_sign, order[:, 0]), order, per_sign.min(1))
    combined = zscore(desc_sign) + zscore(dtw_sign)
    order = np.argsort(combined, axis=1)
    rows = np.arange(len(combined))
    gap = combined[rows, order[:, 0]] - combined[rows, order[:, 1]]
    offer = desc_sign.min(1)
    out["z-sum"] = (gap, order, offer)
    out["ratio product"] = (ratio_of(desc_sign, order[:, 0]) * ratio_of(dtw_sign, order[:, 0]), order, offer)
    out["ratio product, dtw^0.5"] = (ratio_of(desc_sign, order[:, 0]) * np.sqrt(ratio_of(dtw_sign, order[:, 0])),
                                     order, offer)
    ranks = np.argsort(np.argsort(desc_sign, 1), 1) + np.argsort(np.argsort(dtw_sign, 1), 1)
    order = np.argsort(ranks + 0.001 * zscore(combined), axis=1)  # z-sum breaks rank ties
    out["rank-sum"] = (combined[rows, order[:, 0]] - combined[rows, order[:, 1]], order, offer)
    return out


def bar_from_others(curves, signer, grid):
    others = np.mean([curve for name, curve in curves.items() if name != signer], axis=0)
    allowed = np.flatnonzero(others <= LIMIT)
    return grid[allowed[-1]] if len(allowed) else grid[0] - 1


def run(data, dtw, encoder, signer_list, k, n, seed=0):
    rng = np.random.default_rng(seed)
    labels, signers = data["labels"], data["signers"]
    rows = unit(data[f"{encoder}_descriptions"].astype(np.float64))
    position = {}
    for signer in signer_list:
        if f"index_{signer}" in dtw:
            for place, index in enumerate(dtw[f"index_{signer}"]):
                position[index] = place
    record = defaultdict(lambda: defaultdict(lambda: defaultdict(list)))
    for signer, enrol, taught, untaught, chosen in make_episodes(labels, signers, signer_list, k, n, rng):
        matrix = dtw[f"dtw_{signer}"]
        signs = np.array(sorted(chosen))
        enrol_labels = labels[enrol]
        for part, test in (("taught", taught), ("untaught", untaught)):
            desc_sign = per_sign_minimum(1.0 - rows[test] @ rows[enrol].T, enrol_labels, signs)
            dtw_full = matrix[np.ix_([position[i] for i in test], [position[i] for i in enrol])]
            dtw_sign = per_sign_minimum(dtw_full, enrol_labels, signs)
            truth = labels[test]
            for reader, (score, order, offer) in readings(desc_sign, dtw_sign).items():
                bucket = record[reader][signer]
                bucket[f"{part}_score"] += list(score)
                bucket[f"{part}_offer"] += list(offer)
                if part == "taught":
                    bucket["top1"] += list(signs[order[:, 0]] == truth)
                    bucket["top3"] += list((signs[order[:, :3]] == truth[:, None]).any(1))
    if not record:
        return None
    return summarise(record)


def summarise(record):
    """{reader: {signer: {taught_score, untaught_score, taught_offer, untaught_offer, top1, top3: lists}}} ->
    {reader: [per-signer results at the leave-one-signer-out bars]}, or None with fewer than 2 signers"""
    results = {}
    for reader, by_signer in record.items():
        if len(by_signer) < 2:
            return None
        rows_out = []
        for kind in ("score", "offer"):
            values = np.concatenate([np.array(b[f"untaught_{kind}"]) for b in by_signer.values()]
                                    + [np.array(b[f"taught_{kind}"]) for b in by_signer.values()])
            grid = np.unique(np.quantile(values, np.linspace(0, 1, 4001)))
            curves = {s: np.searchsorted(np.sort(b[f"untaught_{kind}"]), grid, side="right")
                      / max(len(b[f"untaught_{kind}"]), 1) for s, b in by_signer.items()}
            for signer, b in by_signer.items():
                bar = bar_from_others(curves, signer, grid)
                taught_ok = np.array(b[f"taught_{kind}"]) <= bar
                entry = {"signer": signer, f"{kind}_bar": float(bar),
                         f"{kind}_untaught": float((np.array(b[f"untaught_{kind}"]) <= bar).mean())}
                if kind == "score":
                    entry.update(top1=float((taught_ok & np.array(b["top1"])).mean()),
                                 top3=float((taught_ok & np.array(b["top3"])).mean()),
                                 closed=float(np.mean(b["top1"])), closed3=float(np.mean(b["top3"])))
                else:
                    entry.update(offer3=float((taught_ok & np.array(b["top3"])).mean()))
                rows_out.append(entry)
        merged = defaultdict(dict)
        for entry in rows_out:
            merged[entry["signer"]].update(entry)
        results[reader] = list(merged.values())
    return results


def mean(results, key):
    return float(np.mean([r[key] for r in results]))


def main():
    folder = Path(sys.argv[1]).expanduser()
    popsign, include = dict(np.load(folder / "popsign.npz")), dict(np.load(folder / "include.npz"))
    popsign_dtw, include_dtw = dict(np.load(folder / "popsign-dtw.npz")), dict(np.load(folder / "include-dtw.npz"))
    include_named = sorted(s for s in set(include["signers"]) if not s.startswith("s"))
    popsign_test = sorted(set(popsign["signers"][popsign["splits"] == "test"]))
    cases = [
        ("2 novel: INCLUDE (ISL) signs, ASL encoder", include, include_dtw, "asl", include_named),
        ("2 novel: PopSign (ASL) signs, ISL encoder", popsign, popsign_dtw, "isl", sorted(set(popsign["signers"]))),
        ("1 seen words, unseen signers: PopSign test, ASL encoder", popsign, popsign_dtw, "asl", popsign_test),
        ("3 seen words, SEEN signers: INCLUDE, ISL encoder", include, include_dtw, "isl", include_named),
    ]
    lines = ["# Teach your own signs, round 2: DTW, DTW + description, k=5", "", __doc__.split("Run from")[0].strip(),
             "", "All numbers are % of clips, means over signers.", ""]
    raw = {}
    for name, data, dtw, encoder, signer_list in cases:
        lines += [f"## {name}", "", "| N | k | reader | signers | closed top-1 | closed top-3 | top-1 @10% | "
                  "top-3 @10% | untaught accepted | offer top-3 @10% | untaught offered | bar |",
                  "|---|---|---|---|---|---|---|---|---|---|---|---|"]
        for n in (20, 50):
            for k in (1, 3, 5):
                results = run(data, dtw, encoder, signer_list, k, n)
                if results is None:
                    lines.append(f"| {n} | {k} | any | fewer than 2 signers with {n} signs of >= {k + 1} clips "
                                 "| | | | | | | | |")
                    continue
                for reader in READERS:
                    r = results[reader]
                    raw[f"{name} | N={n} k={k} {reader}"] = r
                    lines.append(
                        f"| {n} | {k} | {reader} | {len(r)} | {100 * mean(r, 'closed'):.1f} | "
                        f"{100 * mean(r, 'closed3'):.1f} | {100 * mean(r, 'top1'):.1f} | {100 * mean(r, 'top3'):.1f} | "
                        f"{100 * mean(r, 'score_untaught'):.1f} | {100 * mean(r, 'offer3'):.1f} | "
                        f"{100 * mean(r, 'offer_untaught'):.1f} | {mean(r, 'score_bar'):.3f} |")
                    print(lines[-1], name, flush=True)
        lines.append("")
    (folder / "results-round2.md").write_text("\n".join(lines) + "\n")
    (folder / "raw-round2.json").write_text(json.dumps(raw, indent=1))


if __name__ == "__main__":
    main()
