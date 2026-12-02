"""The basics model: its labels from the Swift list, classes, the numbers at a bar, the fitted bar, and training,
fitting and tracing end to end on a tiny synthetic word run."""

import json

import numpy as np
import pytest

from signs import basics, train_basics, train_words
from signs.export_coreml import trace_checkpoint
from signs.training import load_checkpoint
from synthetic_signs import make_word_dataset


def test_basic_labels_come_from_the_swift_list():
    indian = basics.basic_labels_from_swift("isl")
    american = basics.basic_labels_from_swift("asl")
    assert "goodmorning" in indian and "computer" in indian and len(indian) == 12
    assert "thankyou" in american and "push" in american and "hello" in american
    assert indian == sorted(indian)


def test_every_other_word_is_not_basic_and_held_out_words_have_no_class():
    class_list = basics.basics_class_list(["hello", "good"])
    assert class_list == ["good", "hello", basics.NOT_BASIC_LABEL]
    mapping = basics.class_number_by_label(class_list, ["good", "hello", "summer", "mean", "other"], excluded_labels=["mean"])
    assert mapping == {"good": 0, "hello": 1, "summer": 2, "other": 2}


def test_a_row_counts_basic_answers_other_signs_called_basic_and_never_taught_ones():
    class_list = ["good", "hello", basics.NOT_BASIC_LABEL]
    probabilities = np.array([
        [0.9, 0.05, 0.05],   # good, right
        [0.6, 0.3, 0.1],     # hello read as good under the bar at 0.7: not answered
        [0.05, 0.9, 0.05],   # summer called hello: wrong
        [0.1, 0.1, 0.8],     # summer, not basic: fine
        [0.05, 0.85, 0.1],   # never-taught called hello: wrong
        [0.2, 0.2, 0.6],     # never-taught, not basic: fine
    ])
    true_labels = ["good", "hello", "summer", "summer", "secret", "secret"]
    row = basics.basics_table_row(probabilities, class_list, ["good", "hello"], true_labels, 0.7, never_taught_labels=["secret"])
    assert row["basicClips"] == 2 and row["basicAnswered"] == 0.5 and row["basicRightWhenAnswered"] == 1.0
    assert row["answered"] == 3 and row["wrongAnswers"] == 2 and row["rightWhenAnswered"] == pytest.approx(1 / 3)
    assert row["otherCalledBasic"] == 0.5 and row["neverTaughtCalledBasic"] == 0.5
    low = basics.basics_table_row(probabilities, class_list, ["good", "hello"], true_labels, 0.5, never_taught_labels=["secret"])
    assert low["basicAnswered"] == 1.0 and low["basicRightWhenAnswered"] == 0.5


def test_the_fitted_bar_is_the_lowest_meeting_both_limits():
    def row(bar, never_taught, right):
        return {"bar": bar, "neverTaughtClips": 10, "neverTaughtCalledBasic": never_taught, "rightWhenAnswered": right}

    rows = [row(0.0, 0.3, 0.8), row(0.5, 0.1, 0.9), row(0.8, 0.05, 0.99), row(0.9, 0.0, None)]
    assert basics.fitted_bar(rows)["bar"] == 0.5
    assert basics.fitted_bar(rows, least_right_when_answered=0.95)["bar"] == 0.8
    never = [row(0.0, 0.5, 0.5), row(0.9, 0.4, 0.6)]
    assert basics.fitted_bar(never) == {"bar": 0.9, "reached": False, "row": never[-1]}


def test_training_a_basics_model_fitting_its_bar_and_tracing_it(tmp_path):
    data_folder = make_word_dataset(tmp_path / "data", clips_per_word_per_signer=2, signer_count=8, seed=3)
    word_run = tmp_path / "words"
    train_words.main(["--data", str(data_folder), "--output", str(word_run), "--epochs", "1", "--workers", "0",
                      "--min-clips-per-word", "2", "--width", "32", "--device", "cpu", "--batch-size", "16"])
    for mode in ("head", "full"):
        basics_run = tmp_path / f"basics-{mode}"
        train_basics.main(["train", "--start-from", str(word_run / "checkpoint-best.pt"), "--output", str(basics_run),
                           "--mode", mode, "--epochs", "2", "--basic-labels", "circle,up", "--device", "cpu",
                           "--batch-size", "8", "--other-clips-per-basic-clip", "1"])
        checkpoint = load_checkpoint(basics_run / "checkpoint-last.pt")
        assert checkpoint["labels"] == ["circle", "up", basics.NOT_BASIC_LABEL]
        assert checkpoint["basics"]["mode"] == mode
        entries = [json.loads(line) for line in (basics_run / "log.jsonl").read_text().splitlines()]
        assert [entry["epoch"] for entry in entries] == [0, 1]
        assert entries[0]["gradient_norm_max"] >= entries[0]["gradient_norm_mean"] > 0
        assert entries[0]["weight_change"] > 0 and 0 < entries[0]["weight_change_relative"] < 1
    start_state = load_checkpoint(word_run / "checkpoint-best.pt")["ema_state"]["model"]
    head_state = load_checkpoint(tmp_path / "basics-head" / "checkpoint-last.pt")["model_state"]
    # head only: the encoder is the start model's, untouched (its averaged copy only differs by rounding)
    for name, value in start_state.items():
        if name.startswith("encoder."):
            assert np.array_equal(value.numpy(), head_state[name].numpy()), name

    calibration = train_basics.fit(str(tmp_path / "basics-full" / "checkpoint-best.pt"), device_choice="cpu")
    assert 0 <= calibration["leastWordProbability"] < 1 and calibration["temperature"] > 0
    traced, frame_count, output_names = trace_checkpoint(load_checkpoint(tmp_path / "basics-full" / "checkpoint-best.pt"))
    assert frame_count == 96 and output_names == ["scores", "description"]
    rows = train_basics.bar_table(str(tmp_path / "basics-full" / "checkpoint-best.pt"), "test", device_choice="cpu")
    assert len(rows) == 100 and rows[0]["bar"] == 0.0


def test_extra_datasets_need_their_own_splits_and_are_trained_on(tmp_path):
    import csv

    from signs.landmarks import pack

    data_folder = make_word_dataset(tmp_path / "data", clips_per_word_per_signer=2, signer_count=6, seed=4)
    word_run = tmp_path / "words"
    train_words.main(["--data", str(data_folder), "--output", str(word_run), "--epochs", "1", "--workers", "0",
                      "--min-clips-per-word", "2", "--width", "32", "--device", "cpu", "--batch-size", "16"])
    extra_folder = make_word_dataset(tmp_path / "extra", clips_per_word_per_signer=1, signer_count=4, seed=5)
    arguments = ["train", "--start-from", str(word_run / "checkpoint-best.pt"), "--output", str(tmp_path / "basics"),
                 "--mode", "head", "--epochs", "1", "--basic-labels", "circle,up", "--device", "cpu", "--batch-size", "8",
                 "--extra-data", str(extra_folder)]
    with pytest.raises(SystemExit):
        train_basics.main(arguments)  # its rows have no split: a seed must not decide who is trained on
    rows = list(csv.DictReader(open(extra_folder / "manifest.csv")))
    for row in rows:
        row["split"] = "val" if row["signer"] == rows[0]["signer"] else "train"
    with open(extra_folder / "manifest.csv", "w", newline="") as manifest_file:
        writer = csv.DictWriter(manifest_file, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    pack(extra_folder)
    train_basics.main(arguments)
    checkpoint = load_checkpoint(tmp_path / "basics" / "checkpoint-last.pt")
    assert checkpoint["data_folders"][-1] == str(extra_folder.resolve())
    assert len(checkpoint["signer_splits"]) == 2
    assert len(train_basics.bar_table(str(tmp_path / "basics" / "checkpoint-last.pt"), "val", device_choice="cpu")) == 100
