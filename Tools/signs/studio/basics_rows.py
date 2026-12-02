"""Basic-word rows through the app's own reader (sign-eval clips), for a basics model or a word model.

Each set is read once by `sign-eval clips --stretches`, whose rows give every stretch's top word and its probability.
A clip is answered with a basic word at bar b when one of its stretches has a basic word on top at least b likely;
it is right when every such stretch says the clip's own word. So one read (with the model's reading bar set low)
gives the numbers at every bar; read again at the chosen bar to confirm.

usage: basics_rows.py --sign-eval <bin> --models <folder> --language isl [--no-sentence-model] [--bars 0.5,0.9]
           [--basic-labels a,b] --out <file.json> name=<folder with manifest.csv>[:never-taught] ...
A set marked `:never-taught` holds only signs the model never learned (every basic answer there is wrong). The report
keeps every clip's stretches (kind, text, top word, its probability), so readers can be compared or combined later.
Never pass a *-final* folder: the script refuses.
"""
import argparse
import csv
import json
import re
import subprocess
import sys
import tempfile
from collections import defaultdict
from pathlib import Path

SWIFT = Path(__file__).resolve().parents[3] / "Packages/ClickyCore/Sources/ClickyCore/SignLanguage/SignBasicWords.swift"


def swift_basic_labels(language):
    source = SWIFT.read_text()
    name = "americanLabels" if language == "asl" else "indianLabels"
    body = re.search(rf"static let {name}: \[String: String\] = \[(.*?)\]\n", source, re.DOTALL).group(1)
    return sorted(set(re.findall(r'"([^"]+)"\s*:', body)))


def read_set(sign_eval, models, language, folder, use_sentence_model):
    with tempfile.TemporaryDirectory() as scratch:
        stretches_path = Path(scratch) / "stretches.tsv"
        command = [sign_eval, "clips", "--manifest", str(folder / "manifest.csv"), "--clips", str(folder), "--models", models,
                   "--language", language, "--stretches", str(stretches_path)]
        if not use_sentence_model:
            command.append("--no-sentence-model")
        output = subprocess.run(command, capture_output=True, text=True, check=True).stdout
        stretches = list(csv.DictReader(open(stretches_path), delimiter="\t"))
    summary = {}
    for key, pattern in (("readAsAWord", "read as a word"), ("rightWhenRead", "right when read"), ("rightOverall", "right overall"),
                         ("unclear", "unclear"), ("noSignFound", "no sign found"), ("moreThanOneSign", "more than one sign")):
        match = re.search(rf"^{re.escape(pattern)}[^:]*:\s+(\d+)\s+([\d.]+%|-)", output, re.MULTILINE)
        if match:
            summary[key] = match.group(2)
    return stretches, summary


def rows_at_bars(manifest_rows, stretches, basic_labels, bars, never_taught):
    basic_set = set(basic_labels)
    by_clip = defaultdict(list)
    for stretch in stretches:
        if stretch["kind"] != "spelled":
            by_clip[stretch["clip_id"]].append((stretch["top_word"], float(stretch["top_word_probability"])))
    results = []
    for bar in bars:
        counts = defaultdict(int)
        for row in manifest_rows:
            answers = [label for label, probability in by_clip.get(row["clip_id"], []) if label in basic_set and probability >= bar]
            answered = bool(answers)
            right = answered and all(label == row["label"] for label in answers)
            kind = "neverTaught" if never_taught else ("basic" if row["label"] in basic_set else "other")
            counts[kind + "Clips"] += 1
            counts[kind + "Answered"] += answered
            counts[kind + "Right"] += right
            counts["answered"] += answered
            counts["wrong"] += answered and not right
        share = lambda part, whole: round(part / whole, 4) if whole else None
        results.append({
            "bar": bar, "clips": len(manifest_rows),
            "basicClips": counts["basicClips"], "basicAnswered": share(counts["basicAnswered"], counts["basicClips"]),
            "basicRightWhenAnswered": share(counts["basicRight"], counts["basicAnswered"]),
            "basicRightOverall": share(counts["basicRight"], counts["basicClips"]),
            "otherClips": counts["otherClips"], "otherCalledBasic": share(counts["otherAnswered"], counts["otherClips"]),
            "neverTaughtClips": counts["neverTaughtClips"], "neverTaughtCalledBasic": share(counts["neverTaughtAnswered"], counts["neverTaughtClips"]),
            "answered": counts["answered"], "wrongAnswers": counts["wrong"],
            "rightWhenAnswered": share(counts["answered"] - counts["wrong"], counts["answered"]),
        })
    return results


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--sign-eval", required=True)
    parser.add_argument("--models", required=True)
    parser.add_argument("--language", required=True, choices=("asl", "isl"))
    parser.add_argument("--no-sentence-model", action="store_true")
    parser.add_argument("--bars", default=",".join(f"{step / 100:.2f}" for step in range(0, 100)))
    parser.add_argument("--basic-labels", default="")
    parser.add_argument("--out", required=True)
    parser.add_argument("sets", nargs="+", help="name=folder[:never-taught]")
    options = parser.parse_args()
    basic_labels = [label for label in options.basic_labels.split(",") if label] or swift_basic_labels(options.language)
    bars = [float(bar) for bar in options.bars.split(",")]
    report = {"models": options.models, "language": options.language, "sentenceModel": not options.no_sentence_model,
              "basicLabels": basic_labels, "sets": {}}
    for set_argument in options.sets:
        name, folder_text = set_argument.split("=", 1)
        never_taught = folder_text.endswith(":never-taught")
        folder = Path(folder_text.removesuffix(":never-taught")).expanduser()
        if "final" in folder.name:
            sys.exit(f"refusing {folder}: final halves are only for the last check")
        manifest_rows = [row for row in csv.DictReader(open(folder / "manifest.csv")) if row["language"] == options.language]
        stretches, summary = read_set(options.sign_eval, options.models, options.language, folder, not options.no_sentence_model)
        per_clip = {row["clip_id"]: {"label": row["label"], "stretches": []} for row in manifest_rows}
        for stretch in stretches:
            if stretch["clip_id"] in per_clip:
                per_clip[stretch["clip_id"]]["stretches"].append(
                    [stretch["kind"], stretch["text"], stretch["top_word"], float(stretch["top_word_probability"]),
                     stretch.get("guesses", "")])
        report["sets"][name] = {"folder": str(folder), "neverTaught": never_taught, "signEval": summary,
                                "rows": rows_at_bars(manifest_rows, stretches, basic_labels, bars, never_taught),
                                "clips": per_clip}
        print(name, summary, flush=True)
    Path(options.out).write_text(json.dumps(report, indent=1) + "\n")


if __name__ == "__main__":
    main()
