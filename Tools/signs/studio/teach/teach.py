"""Does "teach your own signs" work? A person signs a word k times; the word model's pooled description of each
example is stored; a later sign is read as the nearest stored example (cosine distance), accepted only under a
distance bar. Reads the vectors describe.py saved (no model runs here).

Run from Tools/signs with PYTHONPATH=. :  python studio/teach/teach.py ~/sign-data/access/teach

Protocol (per case = dataset x encoder):
- An episode is one signer: N signs drawn from the signs that signer has at least k+1 clips of; k clips of each are
  enrolled, the signer's other clips of those signs are the taught test, and the signer's clips of every sign NOT
  enrolled are the untaught test (should not be accepted). Web clips of other people (net-test strangers) whose
  label is not enrolled are a second untaught set. REPEATS episodes per signer.
- The distance bar is chosen leave-one-signer-out: for each signer, the largest bar at which the untaught clips of
  all the OTHER signers (mean of per-signer rates) are accepted at most 10% of the time; the signer's own numbers
  are then read at that bar. Numbers are means over signers.
- Readers: nearest single example vs nearest per-sign mean (prototype), each with a plain distance bar or a
  ratio bar (nearest distance / distance to the nearest other taught sign); vectors: description (pooled, before
  the classifier) vs the calibrated probability vector. (Centring the descriptions on the encoder's training mean
  was tried and moved every number by about a point or less, so it is no longer in the tables.)
"""
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np

UNTAUGHT_LIMIT = 0.10
SAFER_LIMIT = 0.08  # the same rule with a margin, as one would ship it
REPEATS = 5
GRID = np.linspace(0.0, 2.0, 8001)


def unit(rows):
    return rows / np.maximum(np.linalg.norm(rows, axis=1, keepdims=True), 1e-9)


def vectors(data, encoder, kind, centre):
    if kind == "prob":
        return unit(data[f"{encoder}_probabilities"].astype(np.float64))
    rows = data[f"{encoder}_descriptions"].astype(np.float64)
    if kind == "centred":
        rows = rows - centre[encoder]
    return unit(rows)


def make_episodes(labels, signers, signer_list, k, n, rng):
    episodes = []
    for signer in signer_list:
        mine = np.flatnonzero(signers == signer)
        by_sign = defaultdict(list)
        for index in mine:
            by_sign[labels[index]].append(index)
        eligible = sorted(sign for sign, clips in by_sign.items() if len(clips) >= k + 1)
        if len(eligible) < n:
            continue
        for _ in range(REPEATS):
            chosen = set(rng.choice(eligible, n, replace=False))
            enrol, taught = [], []
            for sign in sorted(chosen):
                clips = rng.permutation(by_sign[sign])
                enrol += list(clips[:k])
                taught += list(clips[k:])
            untaught = [index for index in mine if labels[index] not in chosen]
            episodes.append((signer, np.array(enrol), np.array(taught), np.array(untaught), chosen))
    return episodes


def read(test_rows, enrol_rows, enrol_labels, method):
    """-> (distance to the nearest stored example or sign mean, label read); for the ratio readers the first value
    is that distance divided by the distance to the nearest example (or mean) of a different taught sign"""
    if method in ("mean", "mean-ratio"):
        signs = sorted(set(enrol_labels))
        enrol_rows = unit(np.stack([enrol_rows[enrol_labels == sign].mean(0) for sign in signs]))
        enrol_labels = np.array(signs)
    distance = 1.0 - test_rows @ enrol_rows.T
    best = distance.argmin(1)
    nearest, label = distance[np.arange(len(test_rows)), best], enrol_labels[best]
    if method in ("ratio", "mean-ratio"):
        # the nearest distance over the nearest distance to any OTHER taught sign (0 to 1; small = clear-cut)
        other = np.where(enrol_labels[None, :] == label[:, None], np.inf, distance).min(1)
        return np.where(np.isfinite(other), nearest / np.maximum(other, 1e-9), 1.0), label
    return nearest, label


def accepted_rate(sorted_distances):
    """fraction accepted (distance <= bar) at every bar of GRID"""
    if len(sorted_distances) == 0:
        return np.zeros_like(GRID)
    return np.searchsorted(sorted_distances, GRID, side="right") / len(sorted_distances)


def run_case(data, strangers, encoder, signer_list, k, n, kind, method, centre, rng_seed=0):
    rng = np.random.default_rng(rng_seed)
    labels, signers = data["labels"], data["signers"]
    rows = vectors(data, encoder, kind, centre)
    stranger_rows = vectors(strangers, encoder, kind, centre)
    per_signer = defaultdict(lambda: {"taught_d": [], "taught_ok": [], "untaught_d": [], "stranger_d": []})
    for signer, enrol, taught, untaught, chosen in make_episodes(labels, signers, signer_list, k, n, rng):
        enrol_labels = labels[enrol]
        record = per_signer[signer]
        distance, label = read(rows[taught], rows[enrol], enrol_labels, method)
        record["taught_d"] += list(distance)
        record["taught_ok"] += list(label == labels[taught])
        record["untaught_d"] += list(read(rows[untaught], rows[enrol], enrol_labels, method)[0])
        outside = np.array([label not in chosen for label in strangers["labels"]])
        record["stranger_d"] += list(read(stranger_rows[outside], rows[enrol], enrol_labels, method)[0])
    if len(per_signer) < 2:
        return None
    curves = {s: accepted_rate(np.sort(r["untaught_d"])) for s, r in per_signer.items()}
    results = []
    for signer, record in per_signer.items():
        others = np.mean([curves[s] for s in per_signer if s != signer], axis=0)
        bar = GRID[np.flatnonzero(others <= UNTAUGHT_LIMIT)[-1]]
        safer_bar = GRID[np.flatnonzero(others <= SAFER_LIMIT)[-1]]
        taught_d, taught_ok = np.array(record["taught_d"]), np.array(record["taught_ok"])
        accepted = taught_d <= bar
        results.append({
            "bars": {limit: float(GRID[np.flatnonzero(others <= limit)[-1]]) for limit in (0.10, 0.05, 0.02)},
            "right_safer": ((taught_d <= safer_bar) & taught_ok).mean(),
            "untaught_safer": (np.array(record["untaught_d"]) <= safer_bar).mean(),
            "signer": signer, "bar": bar,
            "closed": taught_ok.mean(),
            "right": (accepted & taught_ok).mean(),
            "wrong": (accepted & ~taught_ok).mean(),
            "untaught": (np.array(record["untaught_d"]) <= bar).mean(),
            "strangers": (np.array(record["stranger_d"]) <= bar).mean(),
            "taught_clips": len(taught_d), "untaught_clips": len(record["untaught_d"]),
        })
    return results


def summary(results):
    keys = ("closed", "right", "wrong", "untaught", "strangers", "bar", "right_safer", "untaught_safer")
    mean = {key: float(np.mean([r[key] for r in results])) for key in keys}
    mean["signers"] = len(results)
    mean["right_min"] = float(min(r["right"] for r in results))
    mean["right_max"] = float(max(r["right"] for r in results))
    mean["signers_meeting_bar"] = sum(r["right"] >= 0.9 and r["untaught"] <= 0.1 for r in results)
    mean["taught_clips"] = sum(r["taught_clips"] for r in results)
    mean["meets"] = mean["right"] >= 0.9 and mean["untaught"] <= 0.1
    mean["meets_safer"] = mean["right_safer"] >= 0.9 and mean["untaught_safer"] <= 0.1
    return mean


POLICIES = {
    # name: (reader, which LOSO bar, nearest or mean)
    "taught first, nearest example, bar@10%": ("taught_first", 0.10, "nearest"),
    "taught first, nearest example, bar@2%": ("taught_first", 0.02, "nearest"),
    "taught first, per-sign mean, bar@10%": ("taught_first", 0.10, "mean"),
    "taught first, nearest example ratio, bar@10%": ("taught_first", 0.10, "ratio"),
    "dictionary first, nearest example ratio, bar@10%": ("dictionary_first", 0.10, "ratio"),
    "dictionary first, nearest example, bar@10%": ("dictionary_first", 0.10, "nearest"),
    "dictionary first, nearest example, bar@2%": ("dictionary_first", 0.02, "nearest"),
    "bias adapter (one weight per dictionary word)": ("bias_adapter", None, None),
}


def bias_adapter(log_probabilities, stored_classes, steps=200, step_size=0.5, weight_decay=0.1):
    """A shift per dictionary word, added to the calibrated log-probabilities, fitted to the corrections by
    gradient descent on summed cross-entropy (with an L2 pull back to 0)."""
    shift = np.zeros(log_probabilities.shape[1])
    if len(stored_classes) == 0:
        return shift
    target = np.zeros_like(log_probabilities)
    target[np.arange(len(stored_classes)), stored_classes] = 1.0
    for _ in range(steps):
        scores = log_probabilities + shift
        scores = np.exp(scores - scores.max(1, keepdims=True))
        scores /= scores.sum(1, keepdims=True)
        shift -= step_size * ((scores - target).sum(0) + weight_decay * shift)
    return shift


def corrections(data, signer_list, bars_for, threshold, policy, rng_seed=0, checkpoints=(0, 10, 25, 50, 100)):
    """Item C: a held-out signer uses the reader; every wrong or unsure reading is corrected, which stores that
    clip (its description, or a training example for the bias adapter). Held back: one clip of each sign the
    signer made at least twice (A) and every clip of a sign they made once (B, so corrections can never cover
    it). The stream is the rest, shuffled (same shuffle for every policy)."""
    kind, limit, method = POLICIES[policy]
    rng = np.random.default_rng(rng_seed)
    labels, signers = data["labels"], data["signers"]
    rows = unit(data["asl_descriptions"].astype(np.float64))
    vocabulary = list(data["asl_vocabulary"])
    class_of = {word: index for index, word in enumerate(vocabulary)}
    probabilities = data["asl_probabilities"].astype(np.float64)
    log_probabilities = np.log(probabilities + 1e-12)
    vocabulary = np.array(vocabulary)
    out = []
    for signer in signer_list:
        bar = bars_for[method][signer][limit] if limit else None
        mine = rng.permutation(np.flatnonzero(signers == signer))
        counts = Counter(labels[mine])
        held_a, held_b, stream, seen = [], [], [], set()
        for index in mine:
            if counts[labels[index]] == 1:
                held_b.append(index)
            elif labels[index] not in seen:
                held_a.append(index)
                seen.add(labels[index])
            else:
                stream.append(index)
        state = {"shift": np.zeros(len(vocabulary))}

        def reader(indices, store):
            if kind == "bias_adapter":
                adapted = log_probabilities[indices] + state["shift"]
                adapted = np.exp(adapted - adapted.max(1, keepdims=True))
                adapted /= adapted.sum(1, keepdims=True)
                return np.where(adapted.max(1) >= threshold, vocabulary[adapted.argmax(1)], "")
            dictionary_sure = probabilities[indices].max(1) >= threshold
            words = np.where(dictionary_sure, vocabulary[probabilities[indices].argmax(1)], "")
            if store:
                stored = np.array(store)
                distance, label = read(rows[indices], rows[stored], labels[stored], method)
                use_taught = distance <= bar
                if kind == "dictionary_first":
                    use_taught &= ~dictionary_sure
                words = np.where(use_taught, label, words)
            return words

        def measure(indices, store):
            """(clips, right, wrong-accepted) counts for held-back clips whose sign is / isn't stored yet"""
            indices = np.array(indices)
            words, truth = reader(indices, store), labels[indices]
            covered = np.isin(truth, labels[np.array(store, dtype=int)]) if store else np.zeros(len(indices), bool)
            right, wrong = words == truth, (words != "") & (words != truth)
            return {name: (int(part.sum()), int((right & part).sum()), int((wrong & part).sum()))
                    for name, part in (("covered", covered), ("uncovered", ~covered))}

        store, made, position = [], 0, 0
        for checkpoint in checkpoints:
            while made < checkpoint and position < len(stream):
                index = stream[position]
                position += 1
                if reader(np.array([index]), store)[0] != labels[index]:
                    store.append(index)
                    made += 1
                    if kind == "bias_adapter":
                        stored = np.array(store)
                        state["shift"] = bias_adapter(log_probabilities[stored],
                                                      np.array([class_of[label] for label in labels[stored]]))
            if made < checkpoint:
                break
            out.append({"policy": policy, "signer": signer, "corrections": checkpoint, "stream_used": position,
                        **measure(held_a + held_b, store)})
    return out


def parameter_counts():
    import torch  # noqa: F401  (load_checkpoint needs it)
    from signs.evaluate import load_evaluation_model
    from signs.model import count_parameters
    from signs.training import load_checkpoint

    runs = Path.home() / "sign-data/runs"
    found = {}
    for run in ("words-asl-popsign-s1", "words-isl-include", "sentences-isl-include-v2", "spell-asl-fsboard-s1",
                "letters-isl-all"):
        path = runs / run / "checkpoint-best.pt"
        if not path.exists():
            found[run] = "no checkpoint-best.pt"
            continue
        try:
            found[run] = count_parameters(load_evaluation_model(load_checkpoint(str(path))))
        except Exception as error:  # a checkpoint the evaluation loader can't build
            found[run] = f"could not load: {error}"
    return found


def pct(value):
    return "-" if value != value else f"{100 * value:.1f}"


def main():
    folder = Path(sys.argv[1]).expanduser()
    popsign = dict(np.load(folder / "popsign.npz"))
    include = dict(np.load(folder / "include.npz"))
    strangers = dict(np.load(folder / "strangers.npz"))
    centre = {"asl": popsign["asl_descriptions"][popsign["splits"] == "train"].mean(0),
              "isl": include["isl_descriptions"][include["splits"] == "train"].mean(0)}
    popsign_test = sorted(set(popsign["signers"][popsign["splits"] == "test"]))
    popsign_all = sorted(set(popsign["signers"]))
    include_named = sorted(s for s in set(include["signers"]) if not s.startswith("s"))
    cases = [
        ("1 seen words, unseen signers", "PopSign test signers", popsign, "asl", popsign_test),
        ("2 novel gestures", "PopSign (ASL) in the ISL encoder, all signers", popsign, "isl", popsign_all),
        ("2 novel gestures", "INCLUDE (ISL) in the ASL encoder", include, "asl", include_named),
        ("3 seen words, SEEN signers", "INCLUDE in the ISL encoder (trained on these signers)", include, "isl",
         include_named),
    ]
    table, raw = [], {}
    for case, name, data, encoder, signer_list in cases:
        for n in (20, 50):
            for k in (1, 3, 5):
                for kind in ("desc", "prob"):
                    for method in ("nearest", "mean", "ratio", "mean-ratio"):
                        if method.startswith("mean") and k == 1:
                            continue  # one example: the mean is the example
                        results = run_case(data, strangers, encoder, signer_list, k, n, kind, method, centre)
                        key = f"{name} | N={n} k={k} {kind} {method}"
                        if results is None:
                            table.append((case, name, n, k, kind, method, None))
                            continue
                        raw[key] = results
                        table.append((case, name, n, k, kind, method, summary(results)))
                        s = table[-1][-1]
                        print(f"{key}: signers {s['signers']} closed {pct(s['closed'])} right {pct(s['right'])} "
                              f"wrong {pct(s['wrong'])} untaught {pct(s['untaught'])} web {pct(s['strangers'])}",
                              flush=True)

    # Item C on PopSign test signers with the ASL dictionary: bar per signer = LOSO bar of k=1 N=50 desc nearest
    signers_c = [s for s in popsign_test if sum(c >= 2 for c in Counter(popsign["labels"][popsign["signers"] == s]).values()) >= 50]
    reading = json.loads((Path.home() / "Projects/clicky-wt-access/Resources/SignModels/SignWordsASL.reading.json").read_text())
    threshold = reading["leastWordProbability"]
    bars_for = {method: {r["signer"]: r["bars"] for r in raw[f"PopSign test signers | N=50 k=1 desc {source}"]}
                for method, source in (("nearest", "nearest"), ("mean", "nearest"), ("ratio", "ratio"))}
    correction_rows = []
    for policy in POLICIES:
        correction_rows += corrections(popsign, signers_c, bars_for, threshold, policy)
    counts = parameter_counts()
    write_results(folder / "results.md", table, correction_rows, threshold, counts, signers_c,
                  len(popsign["asl_vocabulary"]))
    (folder / "raw.json").write_text(json.dumps({"per_signer": raw, "corrections": correction_rows,
                                                  "parameters": counts}, default=float, indent=1))


def write_results(path, table, correction_rows, threshold, counts, signers_c, word_count):
    lines = ["# Teach your own signs: measurements", "",
             "Reader: stored pooled description (or probability) vectors; a sign is read as the nearest stored "
             "example (or per-sign mean) by cosine distance, accepted only at or under a bar. reader nearest / mean: "
             "the bar is on the cosine distance; ratio / mean-ratio: the bar is on nearest distance / distance to "
             "the nearest example (or mean) of a different taught sign.", "",
             f"Bar: leave-one-signer-out, the largest bar at which the other signers' untaught clips are accepted "
             f"at most {int(UNTAUGHT_LIMIT * 100)}% of the time (mean of per-signer rates); the signer is then read "
             f"at that bar. {REPEATS} random episodes per signer. All numbers are % of clips, means over signers.",
             "", "Columns: closed = right with no bar (nearest of the N taught signs, always answers); right = "
             "accepted and right / taught test clips; wrong = accepted and wrong / taught test clips; untaught = "
             "the signer's clips of signs not taught that are accepted; web = net-test web clips (other people) "
             "of signs not taught that are accepted; min/max right = worst and best signer; meet = signers "
             "individually at >=90% right and <=10% untaught; @8% = the same numbers with the bar chosen for at most 8% untaught on the other signers (a margin).", "",
             "Success bar: 3 examples of 20 signs, >=90% right with <=10% of untaught signs accepted.", "",
             "Data limits: PopSign test signers made almost every sign at most twice (signers with 20+ signs of 4+ "
             "clips: none), so PopSign gives k=1 only. INCLUDE signers (recovered from sessions, "
             "studio/include_signers) give k=3 for 9 signers at N=20 and 5 at N=50, and k=5 for only 2 signers "
             "(P, T) at N=20, where each signer's bar comes from the one other signer. The shipped ISL model was "
             "trained on every INCLUDE signer's train-split clips, so case 3 is NOT unseen-signer data. The ASL "
             "model never saw ISL and the ISL model never saw ASL, which is what case 2 uses.", "",
             "## Verdict against the bar (N=20, k=3)", ""]
    for case, name in dict.fromkeys((c, nm) for c, nm, *_ in table):
        rows = [(kind, method, s) for c, nm, n, k, kind, method, s in table
                if (c, nm) == (case, name) and n == 20 and k == 3]
        if not any(s for *_, s in rows):
            best_k1 = [(kind, method, s) for c, nm, n, k, kind, method, s in table
                       if (c, nm) == (case, name) and n == 20 and k == 1 and s]
            kind, method, s = max(best_k1, key=lambda row: row[2]["right"])
            lines.append(f"- {case}, {name}: k=3 not measurable (too few repeats per signer). Best k=1: {kind} "
                         f"{method} {pct(s['right'])}% right, {pct(s['untaught'])}% untaught accepted "
                         f"(closed-set {pct(s['closed'])}%).")
            continue
        kind, method, s = max(((k_, m_, s_) for k_, m_, s_ in rows if s_), key=lambda row: row[2]["right"])
        lines.append(f"- {case}, {name}: best reader {kind} {method}: {pct(s['right'])}% right, "
                     f"{pct(s['untaught'])}% untaught accepted (bar met: {'yes' if s['meets'] else 'no'}); with the "
                     f"8% margin bar {pct(s['right_safer'])}% / {pct(s['untaught_safer'])}% (bar met: "
                     f"{'yes' if s['meets_safer'] else 'no'}). Plain-distance reader: "
                     + ", ".join(f"{k_} {m_} {pct(s_['right'])}%" for k_, m_, s_ in rows
                                 if s_ and m_ in ("nearest", "mean")) + ".")
    lines.append("")
    current, infeasible = None, set()
    for case, name, n, k, kind, method, s in table:
        if (case, name) != current:
            current = (case, name)
            lines += ["", f"## {case}: {name}", "",
                      "| N | k | vector | reader | signers | closed | right | wrong | untaught | web | bar | "
                      "right min-max | meet | bar met | right @8% | untaught @8% | bar met @8% |",
                      "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
        if s is None:
            if (case, name, n, k) in infeasible:
                continue
            infeasible.add((case, name, n, k))
            lines.append(f"| {n} | {k} | any | any | <2 signers with {n} signs of >= {k + 1} clips | "
                         "| | | | | | | | | | | |")
            continue
        lines.append(f"| {n} | {k} | {kind} | {method} | {s['signers']} | {pct(s['closed'])} | {pct(s['right'])} | "
                     f"{pct(s['wrong'])} | {pct(s['untaught'])} | {pct(s['strangers'])} | {s['bar']:.3f} | "
                     f"{pct(s['right_min'])}-{pct(s['right_max'])} | {s['signers_meeting_bar']}/{s['signers']} | "
                     f"{'yes' if s['meets'] else 'no'} | {pct(s['right_safer'])} | {pct(s['untaught_safer'])} | "
                     f"{'yes' if s['meets_safer'] else 'no'} |")
    lines += ["", "## C: learning from corrections (PopSign test signers, ASL dictionary + taught examples)", "",
              f"Every policy starts as the dictionary alone (answers when its top probability >= {threshold}, the "
              f"shipped SignWordsASL.reading.json threshold; else unsure). Each wrong or unsure reading of a stream "
              f"clip is corrected, which stores the clip. Taught first: a stored example (or per-sign mean) within "
              f"the signer's bar wins over the dictionary. Dictionary first: a stored example is used only when the "
              f"dictionary is unsure. Bars are the signer's LOSO bars from case 1 N=50 k=1 desc nearest (or "
              f"ratio for the ratio readers), chosen for at most 10% or 2% untaught accepted with 50 stored examples "
              f"(the per-sign mean reader uses the nearest-example bar). Bias adapter: one additive weight per "
              f"dictionary word ({word_count} weights) on the calibrated log-probabilities, refitted "
              f"after every correction, same {threshold} threshold. Held back = one clip of each sign the signer "
              f"made at least twice plus every clip of a sign they made once; covered = held-back clips whose sign "
              f"has a stored correction at that point, uncovered = the rest (corrections can only hurt these); "
              f"percentages are pooled over clips. 'reached 100' rows use only "
              f"the signers whose stream gave 100 corrections, so the rows of that block compare the same people. "
              f"Signers tried: {', '.join(signers_c)}.", ""]
    for policy in POLICIES:
        rows_of_policy = [r for r in correction_rows if r["policy"] == policy]
        reached = {r["signer"] for r in rows_of_policy if r["corrections"] == 100}
        lines += [f"### {policy}", "",
                  "| signers | corrections | n | covered clips | covered right | covered wrong-accepted | "
                  "uncovered clips | uncovered right | uncovered wrong-accepted | all right | all wrong-accepted |",
                  "|---|---|---|---|---|---|---|---|---|---|---|"]
        for block, keep in (("every signer that got this far", lambda r: True),
                            (f"reached 100 ({', '.join(sorted(reached))})", lambda r: r["signer"] in reached)):
            by_count = defaultdict(list)
            for row in rows_of_policy:
                if keep(row):
                    by_count[row["corrections"]].append(row)
            for count in sorted(by_count):
                rows = by_count[count]
                total = {part: np.sum([r[part] for r in rows], axis=0) for part in ("covered", "uncovered")}
                every = total["covered"] + total["uncovered"]
                share = lambda t, i: t[i] / t[0] if t[0] else float("nan")
                lines.append(f"| {block} | {count} | {len(rows)} | {total['covered'][0]} | "
                             f"{pct(share(total['covered'], 1))} | {pct(share(total['covered'], 2))} | "
                             f"{total['uncovered'][0]} | {pct(share(total['uncovered'], 1))} | "
                             f"{pct(share(total['uncovered'], 2))} | {pct(share(every, 1))} | {pct(share(every, 2))} |")
        lines.append("")
    lines += ["", "## Parameter counts", "", "| run | parameters |", "|---|---|"]
    lines += [f"| {run} | {value:,} |" if isinstance(value, int) else f"| {run} | {value} |"
              for run, value in counts.items()]
    path.write_text("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
