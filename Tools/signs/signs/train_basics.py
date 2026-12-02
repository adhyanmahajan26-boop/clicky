"""The basics model: one language's basic words plus "not basic", started from a trained word model's encoder.

    # head only, on the frozen encoder (fast)
    python -m signs.train_basics train --start-from runs/words-isl/checkpoint-best.pt --mode head --output runs/basics-isl-head
    # the whole model, fine-tuned
    python -m signs.train_basics train --start-from runs/words-isl/checkpoint-best.pt --mode full --output runs/basics-isl-full \
        --camera-changes framing,hold,gaps,lower_body --person-changes bones,hand_turn,perspective,time_warp
    # temperature on the validation signers, the bar (never-taught signs called basic at most 10%, right when answered
    # at least --least-right-when-answered), written next to the checkpoint for export_coreml
    python -m signs.train_basics fit --checkpoint runs/basics-isl-full/checkpoint-best.pt --least-right-when-answered 0.99
    # the numbers at every bar on one split (JSON)
    python -m signs.train_basics table --checkpoint runs/basics-isl-full/checkpoint-best.pt --split test

The data, signer split and seed come from the start checkpoint, so validation and test signers stay the ones the
encoder never trained on. Words the start model never learned (held out of its training) are never trained here
either: their validation and test clips are the never-taught signs the bar is fitted and measured on.

Each epoch reads every basic training clip `--basic-repeats` times and a fresh random draw of other signs'
training clips (`--other-clips-per-basic-clip` for each basic one), so a few hundred basic clips aren't drowned by
thousands of others. The checkpoint is a word checkpoint (task "words", labels = the classes), so evaluate and
export_coreml read it as they read any word model; `basics` in it says what it is.
"""

from __future__ import annotations

import argparse
import json
from dataclasses import asdict, dataclass
from pathlib import Path

import numpy as np
import torch
from torch import nn

from .augment import AugmentSettings
from .basics import (
    BAR_STEPS,
    NOT_BASIC_LABEL,
    basic_labels_from_swift,
    basics_class_list,
    basics_table_row,
    class_number_by_label,
    fitted_bar,
)
from .calibrate import calibration_path_for_checkpoint, fit_temperature, softmax_with_temperature, weights_fingerprint
from .data import WORD_MODEL_FRAME_COUNT, _ClipDatasetBase, assign_splits, load_sources, references_in_split
from .features import fit_to_frame_count
from .model import EncoderSettings, SignWordModel, count_parameters
from .splits import TEST_SPLIT, TRAIN_SPLIT, VALIDATION_SPLIT
from .training import (
    DEVICE_CHOICES,
    ExponentialMovingAverage,
    JsonLinesLog,
    Stopwatch,
    load_checkpoint,
    make_loader,
    move_to_device,
    pick_device,
    resolve_resume_path,
    save_checkpoint,
    seed_everything,
    warmup_then_cosine,
)

TASK_NAME = "words"


class BasicsClipDataset(_ClipDatasetBase):
    """Returns (features [96, 117], mask [96], class number); clips whose label has no class are left out."""

    def __init__(self, sources, sample_references, class_number_by_label: dict[str, int], augment_settings=None,
                 seed: int = 0, frame_count: int = WORD_MODEL_FRAME_COUNT):
        super().__init__(sources, [reference for reference in sample_references if reference.label in class_number_by_label],
                         augment_settings, seed)
        self.class_number_by_label = class_number_by_label
        self.frame_count = frame_count

    def __getitem__(self, sample_number: int):
        fitted_features, frame_mask = fit_to_frame_count(self.make_features(sample_number), self.frame_count)
        class_number = self.class_number_by_label[self.sample_references[sample_number].label]
        return torch.from_numpy(fitted_features), torch.from_numpy(frame_mask), torch.tensor(class_number)


class _LabelledClips(_ClipDatasetBase):
    """Any clips, for scoring: returns (features, mask, clip number); the true labels are read from the references."""

    def __init__(self, sources, sample_references, seed: int = 0, frame_count: int = WORD_MODEL_FRAME_COUNT):
        super().__init__(sources, sample_references, None, seed)
        self.frame_count = frame_count

    def __getitem__(self, sample_number: int):
        fitted_features, frame_mask = fit_to_frame_count(self.make_features(sample_number), self.frame_count)
        return torch.from_numpy(fitted_features), torch.from_numpy(frame_mask), torch.tensor(sample_number)


@dataclass
class BasicsTrainingSettings:
    start_from: str
    output_folder: str
    mode: str = "head"
    language: str | None = None
    basic_labels: str = ""
    epochs: int = 60
    batch_size: int = 64
    learning_rate: float = 2e-3
    encoder_learning_rate_scale: float = 0.15
    weight_decay: float = 0.05
    warmup_epochs: float = 2.0
    label_smoothing: float = 0.05
    gradient_clip_norm: float = 1.0
    ema_decay: float = 0.995
    basic_repeats: int = 2
    other_clips_per_basic_clip: float = 3.0
    seed: int = 11
    device: str = "auto"
    resume: str | None = None
    no_augment: bool = False
    person_changes: str = ""
    camera_changes: str = ""
    # More packed datasets (comma-separated), every row with its own split filled (train or val): words they add are
    # trained as basic words when listed in --basic-labels, else as "not basic".
    extra_data: str = ""


def parse_training_arguments(argument_list) -> BasicsTrainingSettings:
    defaults = BasicsTrainingSettings(start_from="", output_folder="")
    parser = argparse.ArgumentParser(description="Train a basics model from a word model's encoder.")
    parser.add_argument("--start-from", required=True, help="a word model checkpoint (its encoder, data and signer split)")
    parser.add_argument("--output", required=True, dest="output_folder")
    parser.add_argument("--mode", choices=("head", "full"), default=defaults.mode,
                        help="head: only the classifier, on the frozen encoder; full: everything")
    parser.add_argument("--language", default=None, help="asl or isl (default: the start checkpoint's)")
    parser.add_argument("--basic-labels", default="", help="comma-separated (default: SignBasicWords.swift's)")
    for name in ("epochs", "batch_size", "basic_repeats", "seed"):
        parser.add_argument("--" + name.replace("_", "-"), type=int, default=getattr(defaults, name))
    for name in ("learning_rate", "encoder_learning_rate_scale", "weight_decay", "warmup_epochs", "label_smoothing",
                 "gradient_clip_norm", "ema_decay", "other_clips_per_basic_clip"):
        parser.add_argument("--" + name.replace("_", "-"), type=float, default=getattr(defaults, name))
    parser.add_argument("--device", choices=DEVICE_CHOICES, default=defaults.device)
    parser.add_argument("--resume", default=None)
    parser.add_argument("--no-augment", action="store_true")
    parser.add_argument("--person-changes", default="")
    parser.add_argument("--camera-changes", default="", help="comma-separated, each name or name=probability")
    parser.add_argument("--extra-data", default="",
                        help="comma-separated packed datasets whose manifests fill every row's split (train or val)")
    return BasicsTrainingSettings(**vars(parser.parse_args(argument_list)))


def _start_model_state(start_checkpoint: dict) -> dict:
    return start_checkpoint["ema_state"]["model"]


def build_basics_model(start_checkpoint: dict, class_list: list[str]) -> SignWordModel:
    """The start model's encoder, and a classifier whose basic rows are the start classifier's rows for those words
    (so head training starts where the word model is) and whose "not basic" row is the mean of the other rows."""
    model = SignWordModel(EncoderSettings(**start_checkpoint["encoder_settings"]), len(class_list))
    start_state = _start_model_state(start_checkpoint)
    model.encoder.load_state_dict({name.removeprefix("encoder."): value for name, value in start_state.items()
                                   if name.startswith("encoder.")})
    start_labels = list(start_checkpoint["labels"])
    start_weight, start_bias = start_state["classifier.weight"], start_state["classifier.bias"]
    with torch.no_grad():
        other_rows = [number for number, label in enumerate(start_labels) if label not in class_list]
        for class_number, label in enumerate(class_list):
            if label in start_labels:
                model.classifier.weight[class_number] = start_weight[start_labels.index(label)]
                model.classifier.bias[class_number] = start_bias[start_labels.index(label)]
            elif label == NOT_BASIC_LABEL and other_rows:
                model.classifier.weight[class_number] = start_weight[other_rows].mean(dim=0)
                model.classifier.bias[class_number] = torch.logsumexp(start_bias[other_rows], dim=0)
    return model


def _references(start_checkpoint: dict, language: str, extra_data_folders=()):
    """Every clip of the checkpoint's datasets (and any extra ones) with the checkpoint's signer split. Extra datasets
    must fill every row's split themselves: a row left empty would otherwise be split by a seed here, so it stops."""
    extra_data_folders = [str(Path(folder).resolve()) for folder in extra_data_folders]
    sources = load_sources(list(start_checkpoint["data_folders"]) + extra_data_folders)
    for source, folder in zip(sources[len(start_checkpoint["data_folders"]):], extra_data_folders):
        unsplit = [record.clip_id for record in source.clip_records if record.split.strip().lower() not in ("train", "val")]
        if unsplit:
            raise SystemExit(f"{folder}: {len(unsplit)} rows without a train or val split (e.g. {unsplit[0]})")
    references, signer_splits = assign_splits(
        sources, start_checkpoint["seed"],
        saved_signer_splits=list(start_checkpoint["signer_splits"]) + [{} for _ in extra_data_folders], language=language)
    return sources, references, signer_splits


@torch.no_grad()
def score_clips(model: nn.Module, sources, references, device, batch_size: int = 128) -> np.ndarray:
    """Raw scores [clips, classes] for the references, in their order."""
    model.eval()
    dataset = _LabelledClips(sources, references)
    all_scores = np.zeros((len(references), model.classifier.out_features), dtype=np.float32)
    for features, frame_mask, clip_numbers in make_loader(dataset, batch_size, 0, shuffle=False, seed=0):
        features, frame_mask = move_to_device([features, frame_mask], device)
        scores, unused_description = model(features, frame_mask)
        all_scores[clip_numbers.numpy()] = scores.float().cpu().numpy()
    # Seen on the Studio (torch 2.7, MPS): one clip of a short last batch came back NaN on the GPU and fine on the CPU,
    # which made the temperature fit run to its edge. Any such clip is scored again on the CPU.
    broken = np.where(~np.isfinite(all_scores).all(axis=1))[0]
    if len(broken) and device.type != "cpu":
        import copy

        cpu_model = copy.deepcopy(model).to("cpu").eval()
        for start in range(0, len(broken), batch_size):
            chosen = broken[start:start + batch_size]
            features, frame_mask = zip(*[dataset[number][:2] for number in chosen])
            scores, unused_description = cpu_model(torch.stack(features), torch.stack(frame_mask))
            all_scores[chosen] = scores.float().numpy()
    return all_scores


def _validation_summary(probabilities: np.ndarray, class_numbers: np.ndarray, class_list: list[str]) -> dict:
    """Mean per-class accuracy at the top class (each basic word and "not basic" count alike), basic recall, and the
    share of other signs whose top class is a basic word."""
    top = probabilities.argmax(axis=1)
    not_basic = class_list.index(NOT_BASIC_LABEL)
    per_class = [float((top[class_numbers == number] == number).mean()) for number in range(len(class_list))
                 if (class_numbers == number).any()]
    is_basic = class_numbers != not_basic
    return {
        "validation_mean_class_accuracy": float(np.mean(per_class)) if per_class else 0.0,
        "validation_basic_top1": float((top[is_basic] == class_numbers[is_basic]).mean()) if is_basic.any() else None,
        "validation_other_top_basic": float((top[~is_basic] != not_basic).mean()) if (~is_basic).any() else None,
    }


def train(argument_list=None) -> None:
    settings = parse_training_arguments(argument_list)
    seed_everything(settings.seed)
    device = pick_device(settings.device)
    output_folder = Path(settings.output_folder)
    output_folder.mkdir(parents=True, exist_ok=True)

    resumed = load_checkpoint(resolve_resume_path(settings.resume)) if settings.resume else None
    start_checkpoint = load_checkpoint(resumed["basics"]["start_from"] if resumed else settings.start_from)
    language = (resumed["language"] if resumed else None) or settings.language or start_checkpoint["language"]
    basic_labels = (resumed["basics"]["basic_labels"] if resumed else
                    [label for label in settings.basic_labels.split(",") if label] or basic_labels_from_swift(language))
    class_list = basics_class_list(basic_labels)
    start_word_labels = list(start_checkpoint["labels"])
    extra_data_folders = [] if resumed else [folder for folder in settings.extra_data.split(",") if folder]
    if resumed:  # the resumed run's own datasets, the start model's first
        start_checkpoint = {**start_checkpoint, "data_folders": resumed["data_folders"], "signer_splits": resumed["signer_splits"]}
    sources, references, signer_splits = _references(start_checkpoint, language, extra_data_folders)
    data_folders = list(start_checkpoint["data_folders"]) + [str(Path(folder).resolve()) for folder in extra_data_folders]
    # Only words the start model learned are trained on; any other word's clips are never-taught signs.
    mapping = class_number_by_label(class_list, start_word_labels)
    never_taught = sorted({reference.label for reference in references} - set(start_word_labels) - set(basic_labels))

    training_references = [reference for reference in references_in_split(references, TRAIN_SPLIT) if reference.label in mapping]
    basic_training = [reference for reference in training_references if reference.label in set(basic_labels)]
    other_training = [reference for reference in training_references if reference.label not in set(basic_labels)]
    validation_references = [reference for reference in references_in_split(references, VALIDATION_SPLIT) if reference.label in mapping]
    validation_numbers = np.array([mapping[reference.label] for reference in validation_references])

    augment_settings = None if settings.no_augment else AugmentSettings()
    if augment_settings is not None and settings.person_changes:
        augment_settings = augment_settings.with_person_changes([name for name in settings.person_changes.split(",") if name])
    if augment_settings is not None and settings.camera_changes:
        # "name" turns a camera change on at its usual 0.5; "name=0.25" at that probability.
        for item in [item for item in settings.camera_changes.split(",") if item]:
            name, _, probability = item.partition("=")
            augment_settings = augment_settings.with_camera_changes([name], float(probability) if probability else 0.5)

    model = build_basics_model(start_checkpoint, class_list).to(device)
    trains_encoder = settings.mode == "full"
    for parameter in model.encoder.parameters():
        parameter.requires_grad_(trains_encoder)
    head_parameters = list(model.classifier.parameters())
    parameter_groups = [{"params": head_parameters, "lr": settings.learning_rate}]
    if trains_encoder:
        parameter_groups.append({"params": list(model.encoder.parameters()),
                                 "lr": settings.learning_rate * settings.encoder_learning_rate_scale})
    optimizer = torch.optim.AdamW(parameter_groups, weight_decay=settings.weight_decay)
    other_per_epoch = min(len(other_training), int(round(len(basic_training) * settings.basic_repeats * settings.other_clips_per_basic_clip)))
    clips_per_epoch = len(basic_training) * settings.basic_repeats + other_per_epoch
    steps_per_epoch = max(1, clips_per_epoch // settings.batch_size)
    scheduler = torch.optim.lr_scheduler.LambdaLR(
        optimizer, warmup_then_cosine(settings.epochs * steps_per_epoch, int(settings.warmup_epochs * steps_per_epoch)))
    exponential_moving_average = ExponentialMovingAverage(model, settings.ema_decay)
    first_epoch, best_score = 0, None
    if resumed:
        model.load_state_dict(resumed["model_state"])
        exponential_moving_average.load_state_dict(resumed["ema_state"])
        optimizer.load_state_dict(resumed["optimizer_state"])
        scheduler.load_state_dict(resumed["scheduler_state"])
        first_epoch, best_score = resumed["epoch"] + 1, resumed["best_validation_score"]
        print(f"resuming at epoch {first_epoch}", flush=True)
    print(f"device {device}; {language}; {len(class_list)} classes ({len(basic_labels)} basic + not basic); mode {settings.mode}; "
          f"training clips: {len(basic_training)} basic, {len(other_training)} other ({clips_per_epoch} an epoch); "
          f"validation clips {len(validation_references)}; never-taught words {len(never_taught)}; "
          f"parameters {count_parameters(model):,}", flush=True)
    (output_folder / "labels.json").write_text(json.dumps(class_list) + "\n")

    loss_function = nn.CrossEntropyLoss(label_smoothing=settings.label_smoothing)
    training_log = JsonLinesLog(output_folder / "log.jsonl")
    for epoch in range(first_epoch, settings.epochs):
        stopwatch = Stopwatch()
        draw = np.random.default_rng([settings.seed, epoch])
        chosen_other = [other_training[number] for number in draw.choice(len(other_training), other_per_epoch, replace=False)]
        epoch_dataset = BasicsClipDataset(sources, basic_training * settings.basic_repeats + chosen_other, mapping,
                                          augment_settings, settings.seed)
        epoch_dataset.set_epoch(epoch)
        model.train()
        if not trains_encoder:
            model.encoder.eval()  # frozen: no dropout or dropped paths in it
        loss_total, batch_count = 0.0, 0
        # What Addy asked to see: how big the gradients were (before clipping) and how far the weights moved.
        trained_parameters = [parameter for group in parameter_groups for parameter in group["params"]]
        weights_at_start = torch.cat([parameter.detach().flatten() for parameter in trained_parameters]).clone()
        gradient_norms = []
        for batch in make_loader(epoch_dataset, settings.batch_size, 0, shuffle=True, seed=settings.seed * 1000 + epoch, drop_last=True):
            features, frame_mask, class_numbers = move_to_device(batch, device)
            if trains_encoder:
                scores, unused_description = model(features, frame_mask)
            else:
                with torch.no_grad():
                    encoded, encoded_mask = model.encoder(features, frame_mask)
                    description = (encoded * encoded_mask.unsqueeze(-1)).sum(1) / encoded_mask.sum(1, keepdim=True).clamp(min=1)
                scores = model.classifier(model.head_dropout(description))
            loss = loss_function(scores, class_numbers)
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            gradient_norms.append(float(nn.utils.clip_grad_norm_(trained_parameters, settings.gradient_clip_norm)))
            optimizer.step()
            scheduler.step()
            exponential_moving_average.update(model)
            loss_total += float(loss.detach().cpu())
            batch_count += 1
        weights_now = torch.cat([parameter.detach().flatten() for parameter in trained_parameters])
        weight_change = float((weights_now - weights_at_start).norm())
        update_sizes = {"gradient_norm_mean": float(np.mean(gradient_norms)) if gradient_norms else None,
                        "gradient_norm_max": float(np.max(gradient_norms)) if gradient_norms else None,
                        "weight_change": weight_change,
                        "weight_change_relative": weight_change / max(float(weights_at_start.norm()), 1e-12)}
        validation_scores = score_clips(exponential_moving_average.averaged_model, sources, validation_references, device)
        summary = _validation_summary(softmax_with_temperature(validation_scores, 1.0), validation_numbers, class_list)
        validation_score = summary["validation_mean_class_accuracy"]
        entry = {"epoch": epoch, "train_loss": loss_total / max(batch_count, 1), "learning_rate": scheduler.get_last_lr()[0],
                 **summary, **update_sizes, "seconds": stopwatch.seconds()}
        training_log.write(entry)
        print(json.dumps(entry), flush=True)
        is_best = best_score is None or validation_score > best_score
        if is_best:
            best_score = validation_score
        checkpoint = {
            "task": TASK_NAME, "epoch": epoch, "labels": class_list,
            "encoder_settings": start_checkpoint["encoder_settings"], "frame_count": WORD_MODEL_FRAME_COUNT,
            "data_folders": data_folders, "signer_splits": signer_splits, "language": language,
            "seed": start_checkpoint["seed"], "settings": asdict(settings),
            "basics": {"basic_labels": sorted(basic_labels), "not_basic_label": NOT_BASIC_LABEL,
                       "start_from": str(Path(settings.start_from).resolve()) if not resumed else resumed["basics"]["start_from"],
                       "start_word_labels": start_word_labels, "never_taught_words": never_taught, "mode": settings.mode},
            "model_state": model.state_dict(), "ema_state": exponential_moving_average.state_dict(),
            "optimizer_state": optimizer.state_dict(), "scheduler_state": scheduler.state_dict(),
            "best_validation_score": best_score, "validation_score": validation_score,
        }
        save_checkpoint(checkpoint, output_folder / "checkpoint-last.pt")
        if is_best:
            save_checkpoint(checkpoint, output_folder / "checkpoint-best.pt")


# ---- measuring and fitting -----------------------------------------------------------------------------------------


def split_probabilities(checkpoint_path: str, split: str, temperature: float | None = None, device_choice: str = "auto"):
    """(probabilities, true labels, class list, basic labels, never-taught words, temperature) for one split's clips of
    every word (taught or not). The temperature is the checkpoint's fitted one unless given."""
    from .evaluate import load_evaluation_model

    checkpoint = load_checkpoint(checkpoint_path)
    device = pick_device(device_choice)
    model = load_evaluation_model(checkpoint).to(device)
    sources, references, unused_splits = _references(checkpoint, checkpoint["language"])
    chosen = references_in_split(references, split)
    if temperature is None:
        calibration_path = calibration_path_for_checkpoint(checkpoint_path)
        temperature = json.loads(calibration_path.read_text())["temperature"] if calibration_path.exists() else 1.0
    probabilities = softmax_with_temperature(score_clips(model, sources, chosen, device), temperature)
    basics = checkpoint.get("basics")
    if basics:
        basic_labels, never_taught = basics["basic_labels"], basics["never_taught_words"]
    else:  # a plain word model read as a basics reader: its basic words, everything it never learned is never-taught
        basic_labels = sorted(set(basic_labels_from_swift(checkpoint["language"])) & set(checkpoint["labels"]))
        never_taught = sorted({reference.label for reference in chosen} - set(checkpoint["labels"]))
    return probabilities, [reference.label for reference in chosen], list(checkpoint["labels"]), basic_labels, never_taught, temperature


def bar_table(checkpoint_path: str, split: str, device_choice: str = "auto") -> list[dict]:
    probabilities, true_labels, class_list, basic_labels, never_taught, unused_temperature = split_probabilities(
        checkpoint_path, split, device_choice=device_choice)
    return [basics_table_row(probabilities, class_list, basic_labels, true_labels, bar, never_taught) for bar in BAR_STEPS]


def fit(checkpoint_path: str, most_never_taught_called_basic: float = 0.10, least_right_when_answered: float | None = None,
        bar: float | None = None, bar_source: str = "", device_choice: str = "auto") -> dict:
    """Temperature on the validation signers' clips of the classes; then the bar: given, or fitted on the validation
    signers (never-taught called basic at most the limit, and right when answered at least the wish). Writes the
    calibration file export_coreml reads."""
    from .evaluate import load_evaluation_model

    checkpoint = load_checkpoint(checkpoint_path)
    device = pick_device(device_choice)
    model = load_evaluation_model(checkpoint).to(device)
    sources, references, unused_splits = _references(checkpoint, checkpoint["language"])
    class_list = list(checkpoint["labels"])
    mapping = class_number_by_label(class_list, checkpoint["basics"]["start_word_labels"])
    validation = [reference for reference in references_in_split(references, VALIDATION_SPLIT) if reference.label in mapping]
    scores = score_clips(model, sources, validation, device)
    temperature = fit_temperature(scores, np.array([mapping[reference.label] for reference in validation]))
    probabilities, true_labels, unused, basic_labels, never_taught, unused_temperature = split_probabilities(
        checkpoint_path, VALIDATION_SPLIT, temperature, device_choice)
    rows = [basics_table_row(probabilities, class_list, basic_labels, true_labels, step, never_taught) for step in BAR_STEPS]
    if bar is None:
        chosen = fitted_bar(rows, most_never_taught_called_basic, least_right_when_answered)
        rule = (f"lowest bar on the validation signers where never-taught signs are called basic at most "
                f"{most_never_taught_called_basic:.0%}" + (f" and answers are right at least {least_right_when_answered:.0%}"
                                                           if least_right_when_answered else ""))
    else:
        chosen = {"bar": bar, "reached": True, "row": next(row for row in rows if abs(row["bar"] - bar) < 1e-9)}
        rule = f"given: {bar_source or 'by hand'}"
    row = chosen["row"]
    calibration = {
        "task": checkpoint["task"], "checkpoint": str(checkpoint_path), "epoch": checkpoint["epoch"],
        "weightsFingerprint": weights_fingerprint(checkpoint), "temperature": temperature,
        "leastWordProbability": chosen["bar"],
        "rightWhenAnsweredOnValidation": row["rightWhenAnswered"], "answeredOnValidation": row["basicAnswered"],
        "leastWordProbabilityChosenFrom": {
            "rule": rule, "reached": chosen["reached"], "notBasicLabel": NOT_BASIC_LABEL,
            "validationBasicClips": row["basicClips"], "validationBasicAnswered": row["basicAnswered"],
            "validationRightWhenAnswered": row["rightWhenAnswered"], "validationOtherCalledBasic": row["otherCalledBasic"],
            "validationNeverTaughtClips": row["neverTaughtClips"], "validationNeverTaughtCalledBasic": row["neverTaughtCalledBasic"],
        },
        "validationTable": rows,
    }
    calibration_path_for_checkpoint(checkpoint_path).write_text(json.dumps(calibration, indent=1) + "\n", encoding="utf-8")
    return calibration


def main(argument_list=None) -> None:
    import sys

    arguments = list(sys.argv[1:] if argument_list is None else argument_list)
    if not arguments or arguments[0] not in ("train", "fit", "table"):
        raise SystemExit("usage: python -m signs.train_basics train|fit|table ... (see the module notes)")
    command, rest = arguments[0], arguments[1:]
    if command == "train":
        train(rest)
        return
    parser = argparse.ArgumentParser()
    parser.add_argument("--checkpoint", required=True)
    parser.add_argument("--device", choices=DEVICE_CHOICES, default="auto")
    if command == "fit":
        parser.add_argument("--most-never-taught-called-basic", type=float, default=0.10)
        parser.add_argument("--least-right-when-answered", type=float, default=None)
        parser.add_argument("--bar", type=float, default=None, help="use this bar instead of fitting one")
        parser.add_argument("--bar-source", default="", help="where a given bar came from, kept in the file")
        options = parser.parse_args(rest)
        calibration = fit(options.checkpoint, options.most_never_taught_called_basic, options.least_right_when_answered,
                          options.bar, options.bar_source, options.device)
        print(json.dumps({key: value for key, value in calibration.items() if key != "validationTable"}, indent=1))
    else:
        parser.add_argument("--split", default=VALIDATION_SPLIT, choices=(VALIDATION_SPLIT, TEST_SPLIT))
        options = parser.parse_args(rest)
        print(json.dumps(bar_table(options.checkpoint, options.split, options.device), indent=1))


if __name__ == "__main__":
    main()
