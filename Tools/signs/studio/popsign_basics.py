#!/usr/bin/env python3
"""PopSign ASL v2.1 (CC BY 4.0, https://signdata.cc.gatech.edu/view/datasets/popsign_v2_1/) clips of the basic and
command words (SignBasicWords.americanLabels, read from the Swift file), beyond those landmarks/popsign already has.
They feed the basics and word-model retrains.

Order (lead, 3 Dec): one sign at a time, most useful first (SIGN_PRIORITY), all of its train and val clips; then the
test clips, sign by sign in the same order. Each split goes round the participants in turn. The budget for tonight
is 60 GB, so the signs at the end of the list may be left out; the log and STATUS.md say which. Batches are cut as they go to what fits
(data_room: at most 12 GB, and ~/sign-data under the 56 GB ceiling; listing sizes are rounded, so counted 1.3 times over).
Each batch: download (12 connections), extract with the installed sign-extract (--face, 4 x 4 jobs, like
landmarks/popsign), manifest rows, videos deleted, then STATUS.md's progress block is rewritten.

PopSign's own test signers never become training data: test-split clips go to landmarks/popsign-basics-test, apart
from train/val in landmarks/popsign-basics (both manifests carry the source's signer and split).

Limits (sweep_guard): stops under 60 GB free; no batch while an earlier batch's videos are on disk; --max-download-gb
is required and the job stops before a batch would pass it; --plan-only writes the plan and stops. Resumable: clips
in logs/popsign-state/read.tsv (landmarks/popsign) or logs/popsign-basics-state/read.tsv are never fetched again.

    /usr/bin/python3 popsign_basics.py --plan-only --max-download-gb 60
    nohup /usr/bin/python3 popsign_basics.py --max-download-gb 60 > ~/sign-data/logs/popsign-basics.log 2>&1 &
    /usr/bin/python3 popsign_basics.py --finish-batch      # no download: closes a batch left on disk
"""
import argparse, os, re, shutil, sys, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import data_room  # noqa: E402
import popsign_sweeps as popsign  # noqa: E402
import sweep_guard  # noqa: E402

DATA = Path.home() / "sign-data"
SWIFT_BASICS = Path.home() / "Projects/clicky-wt-data/Packages/ClickyCore/Sources/ClickyCore/SignLanguage/SignBasicWords.swift"
OUT_TRAIN = DATA / "landmarks/popsign-basics"
OUT_TEST = DATA / "landmarks/popsign-basics-test"
WORK = DATA / "downloads/popsign-basics"
STATE = DATA / "logs/popsign-basics-state"
STATUS = DATA / "access/train-dec2/STATUS.md"
PER_ROUND = {"train": 24, "val": 4, "test": 8}
# Commands and the core replies first, filler words last. A basic label missing here goes at the end.
SIGN_PRIORITY = ["yes", "no", "please", "help", "stop", "open", "close", "find", "look", "push", "up", "down", "write", "read",
                 "what", "where", "how", "hello", "thankyou", "hi", "good", "morning", "that", "are"]
BLOCK_START, BLOCK_END = "<!-- popsign-basics progress -->", "<!-- end popsign-basics progress -->"


def log(message):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), message, flush=True)


def basic_labels():
    text = SWIFT_BASICS.read_text()
    block = text.split("americanLabels: [String: String] = [", 1)[1].split("]", 1)[0]
    return sorted(set(re.findall(r'"([^"]+)":', block)))


def plan_jobs(files, labels):
    """[(split, sign, name, size GB)] not read yet, round by round."""
    signs = {key.split("/", 1)[1].lower(): key.split("/", 1)[1] for key in files}
    missing = [label for label in labels if label not in signs]
    if missing:
        log(f"not in PopSign v2.1: {', '.join(missing)}")
    main_ledger, _ = popsign.existing_ledger()
    own_ledger = sweep_guard.ReadLedger(STATE / "read.tsv")
    queues = {}
    for label in labels:
        if label not in signs:
            continue
        for split in PER_ROUND:
            ordered = popsign.round_robin_order(files.get(f"{split}/{signs[label]}", []))
            queues[(signs[label], split)] = [(split, signs[label], name, size) for name, size in ordered
                                             if popsign.key_for(split, signs[label], name) not in main_ledger
                                             and popsign.key_for(split, signs[label], name) not in own_ledger]
    ordered_labels = [label for label in SIGN_PRIORITY if label in labels] + [label for label in labels if label not in SIGN_PRIORITY]
    jobs = []
    for splits in (("train", "val"), ("test",)):
        for label in ordered_labels:
            if label in signs:
                for split in splits:
                    jobs += queues.get((signs[label], split), [])
    return jobs


def check_test_signers_apart(files, labels):
    participants = {split: set() for split in PER_ROUND}
    for key, names in files.items():
        split, sign = key.split("/", 1)
        if sign.lower() in labels:
            participants[split].update(name.split("-")[0] for name, _ in names)
    overlap = participants["test"] & (participants["train"] | participants["val"])
    log(f"signers: train {len(participants['train'])}, val {len(participants['val'])}, test {len(participants['test'])}; "
        f"test signers also in train/val: {sorted(overlap) or 'none'}")
    if overlap:
        raise sweep_guard.StopJob("PopSign test signers overlap train/val for these signs; stopping so they can't leak")


def close_batch(folder: Path, batch_name: str):
    """Extracts what is on disk (train/val and test apart), records it, deletes the videos. Returns (videos, rows)."""
    total_videos = total_rows = 0
    for part, out in (("trainval", OUT_TRAIN), ("test", OUT_TEST)):
        part_folder = folder / part
        if not part_folder.exists():
            continue
        popsign.OUT, popsign.STATE = out, STATE
        videos, rows = popsign.extract_and_record(part_folder, f"{batch_name}-{part}")
        total_videos += videos
        total_rows += rows
    shutil.rmtree(folder, ignore_errors=True)
    return total_videos, total_rows


def manifest_counts(out: Path):
    import csv
    from collections import Counter
    if not (out / "manifest.csv").exists():
        return 0, Counter()
    with open(out / "manifest.csv") as manifest_file:
        rows = list(csv.DictReader(manifest_file))
    return len(rows), Counter(row["label"] for row in rows)


def write_status(used_gb, budget_gb, remaining_jobs, note):
    left_jobs, left_gb = len(remaining_jobs), sum(size for *_, size in remaining_jobs)
    train_count, train_labels = manifest_counts(OUT_TRAIN)
    left_signs = sorted({sign.lower() for split, sign, *_ in remaining_jobs if split != "test"})
    left_test = sorted({sign.lower() for split, sign, *_ in remaining_jobs if split == "test"})
    test_count, _ = manifest_counts(OUT_TEST)
    free = sweep_guard.free_gb(Path.home())
    per_sign = ", ".join(f"{label} {count}" for label, count in sorted(train_labels.items()))
    block = (f"{BLOCK_START}\n**T6a PopSign basics, {time.strftime('%Y-%m-%d %H:%M')}**: {used_gb:.1f} GB downloaded this run "
             f"(budget {budget_gb:.0f} GB); landmarks/popsign-basics {train_count} clips (train+val), "
             f"landmarks/popsign-basics-test {test_count} clips (PopSign test signers, never training); "
             f"{left_jobs} clips (~{left_gb:.1f} GB) still to fetch; {free:.0f} GB free. {note}\n"
             f"Train+val clips per sign: {per_sign or 'none yet'}.\n"
             f"Signs with train/val clips not fetched yet: {', '.join(left_signs) or 'none'}; test clips not fetched yet: {', '.join(left_test) or 'none'}.\n"
             f"Log ~/sign-data/logs/popsign-basics.log, pid in logs/popsign-basics.pid. Resume: `nohup /usr/bin/python3 "
             f"~/sign-data/tools/popsign_basics.py --max-download-gb <GB left> >> ~/sign-data/logs/popsign-basics.log 2>&1 &`\n{BLOCK_END}")
    text = STATUS.read_text()
    if BLOCK_START in text and BLOCK_END in text:
        before, rest = text.split(BLOCK_START, 1)
        text = before + block + rest.split(BLOCK_END, 1)[1]
    else:
        text = text.rstrip("\n") + "\n\n" + block + "\n"
    temporary = STATUS.with_suffix(".md.popsign-tmp")
    temporary.write_text(text)
    os.replace(temporary, STATUS)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--max-download-gb", type=float)
    parser.add_argument("--plan-only", action="store_true")
    parser.add_argument("--finish-batch", action="store_true", help="close batches left on disk, no download")
    arguments = parser.parse_args()
    for folder in (OUT_TRAIN, OUT_TEST, WORK, STATE):
        folder.mkdir(parents=True, exist_ok=True)
    if arguments.finish_batch:
        for folder in sorted(path for path in WORK.iterdir() if path.is_dir()):
            log(f"{folder.name}: finished from disk: {close_batch(folder, folder.name)}")
        return
    if not arguments.max_download_gb:
        parser.error("--max-download-gb is required (there is no 'all')")
    budget = sweep_guard.DownloadBudget(arguments.max_download_gb)
    (DATA / "logs/popsign-basics.pid").write_text(str(os.getpid()))
    jobs = []
    try:
        labels = basic_labels()
        files = popsign.load_listing()
        log(f"{len(labels)} basic labels: {', '.join(labels)}")
        check_test_signers_apart(files, set(labels))
        jobs = plan_jobs(files, labels)
        planned_gb = sum(size for *_, size in jobs) * sweep_guard.ESTIMATE_SAFETY
        log(sweep_guard.plan_line("popsign-basics", 1, len(jobs), planned_gb, arguments.max_download_gb, exact=False))
        sweep_guard.write_plan(STATE, "popsign-basics", {"videos": len(jobs), "planned_gb_with_safety": round(planned_gb, 1),
                                                         "listing_gb": round(planned_gb / sweep_guard.ESTIMATE_SAFETY, 1),
                                                         "budget_gb": arguments.max_download_gb, "labels": labels})
        if arguments.plan_only:
            log("plan only: nothing downloaded")
            return
        number = len([path for path in STATE.glob("batch*.done")])
        while jobs:
            data_room.check_extractor()
            sweep_guard.check_free_space(sweep_guard.free_gb(Path.home()))
            sweep_guard.check_no_raw_videos_left(sweep_guard.folder_gb(WORK))
            cap = data_room.batch_cap_gb(data_room.folder_gb(DATA))
            if cap < 0.5:
                raise sweep_guard.StopJob(f"~/sign-data would pass the {data_room.SIGN_DATA_LIMIT_GB:.0f} GB ceiling; stopping")
            batch = sweep_guard.cut_into_batches(jobs, [size * 1000 for *_, size in jobs], cap_gb=cap, exact_sizes=False)[0]
            batch_gb = sum(size for *_, size in batch) * sweep_guard.ESTIMATE_SAFETY
            if not budget.allows(batch_gb):
                raise sweep_guard.StopJob(f"the next batch (~{batch_gb:.1f} GB) would pass the budget ({budget.used_gb:.1f} of {budget.limit_gb:.0f} GB)")
            batch_name = f"batch{number:03d}"
            folder = WORK / batch_name
            started = time.time()
            for part, chosen in (("trainval", [job for job in batch if job[0] != "test"]), ("test", [job for job in batch if job[0] == "test"])):
                if chosen:
                    popsign.WORK = folder
                    popsign.download_batch(part, chosen)
            downloaded_gb = sweep_guard.folder_gb(folder)
            budget.spend(downloaded_gb)
            downloaded = time.time()
            videos, rows = close_batch(folder, batch_name)
            (STATE / f"{batch_name}.done").touch()
            jobs = jobs[len(batch):]
            log(f"{batch_name}: {len(batch)} videos asked, {videos} downloaded ({downloaded_gb:.2f} GB; {budget.used_gb:.1f} GB this run), "
                f"{rows} with landmarks; cap {cap:.1f} GB; download {downloaded - started:.0f} s, extract {time.time() - downloaded:.0f} s; videos deleted")
            write_status(budget.used_gb, budget.limit_gb, jobs, "Running.")
            number += 1
        log("every basic clip in the listing is read")
        write_status(budget.used_gb, budget.limit_gb, [], "Done: every basic clip in the listing is read.")
    except sweep_guard.StopJob as stop:
        log(f"stopped: {stop}")
        if not arguments.plan_only:
            write_status(budget.used_gb, budget.limit_gb, jobs, f"Stopped: {stop}")
    finally:
        (DATA / "logs/popsign-basics.pid").unlink(missing_ok=True)


if __name__ == "__main__":
    main()
