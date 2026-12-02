#!/usr/bin/env python3
"""ISL video sets from Mendeley Data (CC BY 4.0, read on each set's own record), downloaded in batches, turned into
landmarks with the installed sign-extract (--face, 4 processes x 4 jobs, as INCLUDE and PopSign were) into
~/sign-data/landmarks/<set>/ with a manifest.csv like the other landmark folders, then the videos are deleted.

Sets:
- isl-emergency: "A Video Dataset of the Hand Gestures of Indian Sign Language Words used in Emergency Situations"
  (https://data.mendeley.com/datasets/2vfdm42337/1), 8 words x 26 signers x 2 takes, the *_Raw.zip files. AVI, so
  each video is turned into an H.264 mp4 (no audio) with ffmpeg before extraction.
- isl-islvt: "Indian Sign Language Video and Text dataset for sentences (ISLVT)" (https://data.mendeley.com/datasets/
  98mzk82wbb/1), sentences by one signer; the label is the file name's words joined with "|" (as isl-csltr). Exact
  " - Copy" duplicates (same size as a kept file of the same sentence) are skipped.

Neither set has its own split, so every row says split "train" and the signer column carries the source's signer id
(isl-emergency) or "islvt" (one signer); trainers hold signers out themselves.

Limits: sweep_guard (60 GB free, no batch while an earlier one's videos are on disk, a download budget that is
required, the plan written to logs/<set>-state/plan.json) and data_room (a batch is at most 12 GB and fits under
the 56 GB ceiling for all of ~/sign-data; the extractor must still be there). Resumable: read.tsv lists every source file read.

    /usr/bin/python3 mendeley_sets.py --set isl-emergency --plan-only --max-download-gb 4
    nohup /usr/bin/python3 mendeley_sets.py --set isl-emergency --max-download-gb 4 > ~/sign-data/logs/isl-emergency.log 2>&1 &
"""
import argparse, csv, json, re, shutil, subprocess, sys, time, urllib.request, zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import data_room  # noqa: E402
import sweep_guard  # noqa: E402

DATA = Path.home() / "sign-data"
FETCH = DATA / "tools/fetch.py"
API = "https://data.mendeley.com/public-api/datasets/"
MANIFEST_COLUMNS = ["clip_id", "dataset", "language", "label", "signer", "split", "fps", "width", "height", "frames", "source"]
VIDEO_SUFFIXES = {".avi", ".mov", ".mp4"}


def emergency_files(files):
    return [f for f in files if f["filename"].endswith("_Raw.zip")]


def emergency_clip(path: Path):
    """help_Raw/help_001_01.AVI -> (clip id, label, signer)."""
    match = re.match(r"^([a-z]+)_(\d+)_(\d+)$", path.stem.lower())
    if not match:
        return None
    word, signer, take = match.groups()
    return f"isl-emergency_{word}_{signer}_{take}", word, signer


def islvt_files(files):
    kept, seen = [], set()
    for f in sorted(files, key=lambda f: ("copy" in f["filename"].lower(), f["filename"])):
        number = f["filename"].split(" ", 1)[0]
        if (number, f["size"]) in seen:
            continue
        seen.add((number, f["size"]))
        kept.append(f)
    return kept


def islvt_clip(path: Path):
    name = re.sub(r"\(\d+\)|- copy.*$|-[A-Za-z0-9]{6}$", " ", path.stem.lower())
    words = name.split()
    if not words or not words[0].isdigit():
        return None
    number, words = words[0], [w for w in words[1:] if not (w.isdigit() and len(w) == 1)]
    slug = re.sub(r"[^a-z0-9]+", "-", path.stem.lower()).strip("-")
    return f"isl-islvt_{number}_{slug}", "|".join(words), "islvt"


SETS = {
    "isl-emergency": dict(dataset_id="2vfdm42337", choose=emergency_files, clip=emergency_clip, zip_factor=2.0),
    "isl-islvt": dict(dataset_id="98mzk82wbb", choose=islvt_files, clip=islvt_clip, zip_factor=1.0),
}


def log(message):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), message, flush=True)


def listing(dataset_id):
    request = urllib.request.Request(API + dataset_id, headers={"User-Agent": "sign-data-fetch/1.0"})
    with urllib.request.urlopen(request, timeout=120) as response:
        record = json.load(response)
    log(f"{record['name']}: licence {record['data_licence']['short_name']} ({record['data_licence']['url']})")
    if record["data_licence"]["short_name"] not in ("CC BY 4.0", "CC0 1.0"):
        raise sweep_guard.StopJob(f"licence is {record['data_licence']['short_name']}, not one that allows shipping; stopping")
    unique = {f["content_details"]["download_url"]: f for f in record["files"]}
    return list(unique.values())


def safe_unzip(zip_path: Path, folder: Path):
    with zipfile.ZipFile(zip_path) as archive:
        for member in archive.infolist():
            name = Path(member.filename)
            if member.is_dir() or name.is_absolute() or ".." in name.parts or name.suffix.lower() not in VIDEO_SUFFIXES:
                continue
            target = folder / name.name
            with archive.open(member) as source, open(target, "wb") as destination:
                shutil.copyfileobj(source, destination, 1 << 20)


def to_mp4(video: Path) -> Path:
    if video.suffix.lower() != ".avi":
        return video
    output = video.with_suffix(".mp4")
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(video), "-an", "-c:v", "libx264", "-preset", "veryfast",
                    "-crf", "18", "-pix_fmt", "yuv420p", str(output)], check=False)
    video.unlink(missing_ok=True)
    return output


def extract(videos, out: Path, state: Path, batch_name: str):
    lines = [f"{clip_id}\t{path}\n" for clip_id, path in videos if not (out / f"{clip_id}.npy").exists()]
    processes = []
    for index in range(4):
        if not lines[index::4]:
            continue
        slice_path = state / f"{batch_name}.slice{index}.tsv"
        slice_path.write_text("".join(lines[index::4]))
        processes.append(subprocess.Popen([str(data_room.EXTRACTOR), "videos", "--list", str(slice_path), "--out", str(out), "--face", "--jobs", "4"],
                                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
    for process in processes:
        process.wait()
    for path in state.glob(f"{batch_name}.slice*.tsv"):
        path.unlink()


def append_manifest(out: Path, set_name: str, rows):
    import numpy as np
    extract_rows = {}
    if (out / "extract.csv").exists():
        with open(out / "extract.csv") as extract_file:
            extract_rows = {row["clip_id"]: row for row in csv.DictReader(extract_file)}
    manifest_path = out / "manifest.csv"
    already = set()
    if manifest_path.exists():
        with open(manifest_path) as manifest_file:
            already = {row["clip_id"] for row in csv.DictReader(manifest_file)}
    written = 0
    with open(manifest_path, "a", newline="") as manifest_file:
        writer = csv.DictWriter(manifest_file, fieldnames=MANIFEST_COLUMNS)
        if not already and manifest_path.stat().st_size == 0:
            writer.writeheader()
        for clip_id, label, signer in rows:
            info = extract_rows.get(clip_id)
            if clip_id in already or info is None or not (out / f"{clip_id}.npy").exists():
                continue
            try:
                if np.load(out / f"{clip_id}.npy").shape[0] == 0:
                    continue
            except Exception:
                continue
            writer.writerow(dict(clip_id=clip_id, dataset=set_name, language="isl", label=label, signer=signer, split="train",
                                 fps=info["fps"], width=info["width"], height=info["height"], frames=info["frames"], source="apple"))
            already.add(clip_id)
            written += 1
    return written


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--set", required=True, choices=sorted(SETS))
    parser.add_argument("--max-download-gb", type=float, required=True)
    parser.add_argument("--plan-only", action="store_true")
    arguments = parser.parse_args()
    config = SETS[arguments.set]
    out, work, state = DATA / "landmarks" / arguments.set, DATA / "downloads" / arguments.set, DATA / "logs" / f"{arguments.set}-state"
    for folder in (out, work, state):
        folder.mkdir(parents=True, exist_ok=True)
    budget = sweep_guard.DownloadBudget(arguments.max_download_gb)
    try:
        ledger = sweep_guard.ReadLedger(state / "read.tsv")
        files = [f for f in config["choose"](listing(config["dataset_id"])) if f["filename"] not in ledger]
        planned_gb = sum(f["size"] for f in files) / 1e9
        log(sweep_guard.plan_line(arguments.set, 1, len(files), planned_gb, arguments.max_download_gb, exact=True))
        sweep_guard.write_plan(state, arguments.set, {"files": len(files), "planned_gb": round(planned_gb, 2), "budget_gb": arguments.max_download_gb})
        if arguments.plan_only:
            log("plan only: nothing downloaded")
            return
        sign_data_gb = data_room.folder_gb(DATA)
        cap = data_room.batch_cap_gb(sign_data_gb)
        if cap <= 0.2:
            raise sweep_guard.StopJob(f"~/sign-data is {sign_data_gb:.1f} GB; no room under the {data_room.SIGN_DATA_LIMIT_GB:.0f} GB ceiling for a batch")
        batches = sweep_guard.cut_into_batches(files, [f["size"] / 1e6 * config["zip_factor"] for f in files], cap_gb=cap)
        log(f"~/sign-data is {sign_data_gb:.1f} GB; batches of at most {cap:.1f} GB on disk: {len(batches)}")
        for number, batch in enumerate(batches):
            batch_name = f"batch{number:03d}"
            batch_gb = sum(f["size"] for f in batch) / 1e9
            data_room.check_extractor()
            sweep_guard.check_free_space(sweep_guard.free_gb(Path.home()))
            sweep_guard.check_no_raw_videos_left(sweep_guard.folder_gb(work))
            if data_room.batch_cap_gb(data_room.folder_gb(DATA)) < batch_gb * config["zip_factor"]:
                raise sweep_guard.StopJob(f"the next batch would take ~/sign-data past {data_room.SIGN_DATA_LIMIT_GB:.0f} GB; stopping")
            if not budget.allows(batch_gb):
                raise sweep_guard.StopJob(f"the next batch ({batch_gb:.2f} GB) would pass the budget ({budget.used_gb:.2f} of {budget.limit_gb} GB)")
            folder = work / batch_name
            folder.mkdir(parents=True, exist_ok=True)
            started = time.time()
            complete = []
            for f in batch:
                target = folder / f["filename"]
                subprocess.run([sys.executable, str(FETCH), f["content_details"]["download_url"], str(target), "--connections", "8"],
                               stdout=subprocess.DEVNULL)
                if not target.exists() or target.stat().st_size != f["size"]:
                    log(f"{f['filename']}: download incomplete, left for a rerun")
                    continue
                budget.spend(f["size"] / 1e9)
                complete.append(f["filename"])
                if target.suffix.lower() == ".zip":
                    safe_unzip(target, folder)
                    target.unlink()
            downloaded = time.time()
            videos, rows = [], []
            for video in sorted(p for p in folder.iterdir() if p.suffix.lower() in VIDEO_SUFFIXES):
                described = config["clip"](video)
                if not described:
                    log(f"{video.name}: name not understood, skipped")
                    continue
                video = to_mp4(video)
                videos.append((described[0], video))
                rows.append(described)
            extract(videos, out, state, batch_name)
            written = append_manifest(out, arguments.set, rows)
            ledger.add_all(complete)
            shutil.rmtree(folder, ignore_errors=True)
            log(f"{batch_name}: {len(batch)} files ({batch_gb:.2f} GB; {budget.used_gb:.2f} GB this run), {len(videos)} videos, "
                f"{written} new manifest rows; download {downloaded - started:.0f} s, extract {time.time() - downloaded:.0f} s; videos deleted")
        log("done")
    except sweep_guard.StopJob as stop:
        log(f"stopped: {stop}")


if __name__ == "__main__":
    main()
