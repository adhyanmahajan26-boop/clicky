"""The basics model's pure pieces: which words are basic, how a clip's label becomes a class, and the numbers a bar
gives (answered, right when answered, other signs called basic, never-taught signs called basic).

A basics model reads only the basic words of one language (ClickyCore `SignBasicWords.swift`, the one list both
sides read) plus one class, `NOT_BASIC_LABEL`, trained on every other sign of the word list. It answers a basic word
only when that word is its top class and at least the fitted bar likely; "not basic" winning is never an answer.
"""

from __future__ import annotations

import re
from pathlib import Path

import numpy as np

# Not a word of either dataset ("other" is a PopSign sign), and read as "not basic" by SignWordNames.displayText.
NOT_BASIC_LABEL = "not-basic"

SWIFT_BASIC_WORDS_PATH = Path(__file__).resolve().parents[3] / "Packages/ClickyCore/Sources/ClickyCore/SignLanguage/SignBasicWords.swift"
_SWIFT_LIST_NAME = {"asl": "americanLabels", "isl": "indianLabels"}


def basic_labels_from_swift(language: str, swift_path: str | Path = SWIFT_BASIC_WORDS_PATH) -> list[str]:
    """The model labels that are basics in `language`, read from the Swift dictionary literal (its keys), sorted."""
    source = Path(swift_path).read_text(encoding="utf-8")
    list_name = _SWIFT_LIST_NAME[language]
    match = re.search(rf"static let {list_name}: \[String: String\] = \[(.*?)\]\n", source, re.DOTALL)
    if match is None:
        raise ValueError(f"no {list_name} dictionary in {swift_path}")
    keys = re.findall(r'"([^"]+)"\s*:', match.group(1))
    if not keys:
        raise ValueError(f"{list_name} in {swift_path} is empty")
    return sorted(set(keys))


def basics_class_list(basic_labels: list[str]) -> list[str]:
    """The model's classes: the basic labels sorted, then "not basic" last."""
    return sorted(set(basic_labels)) + [NOT_BASIC_LABEL]


def class_number_by_label(class_list: list[str], all_word_labels: list[str], excluded_labels=()) -> dict[str, int]:
    """Every word label of the word list mapped to its class: a basic label to its own, any other word to "not basic".
    `excluded_labels` (never-taught words held out of training) are left out, so they are never trained on."""
    own_number = {label: number for number, label in enumerate(class_list)}
    not_basic_number = own_number[NOT_BASIC_LABEL]
    excluded = set(excluded_labels)
    mapping = {}
    for label in all_word_labels:
        if label in excluded:
            continue
        mapping[label] = own_number.get(label, not_basic_number)
    for label in class_list:
        if label != NOT_BASIC_LABEL:
            mapping.setdefault(label, own_number[label])
    return mapping


def answered_basic(probabilities: np.ndarray, class_list: list[str], basic_labels, bar: float) -> tuple[np.ndarray, np.ndarray]:
    """(answered, top label) per clip: answered when the top class is a basic word at least `bar` likely."""
    basic_set = set(basic_labels)
    top_numbers = probabilities.argmax(axis=1)
    top_labels = np.array([class_list[number] for number in top_numbers], dtype=object)
    top_is_basic = np.array([label in basic_set for label in top_labels], dtype=bool)
    return top_is_basic & (probabilities.max(axis=1) >= bar), top_labels


def _share(count: int, total: int) -> float | None:
    return count / total if total else None


def basics_table_row(probabilities: np.ndarray, class_list: list[str], basic_labels, true_labels, bar: float,
                     never_taught_labels=()) -> dict:
    """The numbers at one bar, for clips with their true labels:

    - basic clips: share answered, share right when answered, share right overall;
    - every clip: share right when answered (a basic word said for another sign counts as wrong);
    - clips of other taught signs: share called basic (each one wrong);
    - clips of never-taught signs (`never_taught_labels`): share called basic (each one wrong).
    """
    basic_set = set(basic_labels)
    never_taught_set = set(never_taught_labels)
    true_labels = np.asarray(true_labels, dtype=object)
    answered, top_labels = answered_basic(probabilities, class_list, basic_set, bar)
    right = answered & (top_labels == true_labels)
    is_basic = np.array([label in basic_set for label in true_labels], dtype=bool)
    is_never_taught = np.array([label in never_taught_set for label in true_labels], dtype=bool)
    is_other_taught = ~is_basic & ~is_never_taught
    return {
        "bar": bar,
        "basicClips": int(is_basic.sum()),
        "basicAnswered": _share(int((answered & is_basic).sum()), int(is_basic.sum())),
        "basicRightWhenAnswered": _share(int((right & is_basic).sum()), int((answered & is_basic).sum())),
        "basicRightOverall": _share(int((right & is_basic).sum()), int(is_basic.sum())),
        "answered": int(answered.sum()),
        "rightWhenAnswered": _share(int(right.sum()), int(answered.sum())),
        "wrongAnswers": int((answered & ~right).sum()),
        "otherClips": int(is_other_taught.sum()),
        "otherCalledBasic": _share(int((answered & is_other_taught).sum()), int(is_other_taught.sum())),
        "neverTaughtClips": int(is_never_taught.sum()),
        "neverTaughtCalledBasic": _share(int((answered & is_never_taught).sum()), int(is_never_taught.sum())),
    }


BAR_STEPS = [round(step * 0.01, 2) for step in range(100)]


def lowest_bar(rows: list[dict], is_good) -> dict | None:
    """The first row (rows in rising bar order) that `is_good` accepts, or None."""
    for row in rows:
        if is_good(row):
            return row
    return None


def fitted_bar(rows: list[dict], most_never_taught_called_basic: float = 0.10, least_right_when_answered: float | None = None) -> dict:
    """The lowest bar where never-taught signs are called basic at most `most_never_taught_called_basic` of the time
    (when there are never-taught clips) and, when asked, answers are right at least `least_right_when_answered` of the
    time (over every clip, so other signs called basic count against it). Returns {"bar", "reached", "row"}; when no
    bar reaches both, the highest bar with `reached` False."""
    def is_good(row):
        if row["neverTaughtClips"] and row["neverTaughtCalledBasic"] is not None and row["neverTaughtCalledBasic"] > most_never_taught_called_basic:
            return False
        if least_right_when_answered is not None:
            return row["rightWhenAnswered"] is None or row["rightWhenAnswered"] >= least_right_when_answered
        return True

    chosen = lowest_bar(rows, is_good)
    if chosen is None:
        return {"bar": rows[-1]["bar"], "reached": False, "row": rows[-1]}
    return {"bar": chosen["bar"], "reached": True, "row": chosen}
