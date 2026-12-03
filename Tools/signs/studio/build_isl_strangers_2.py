#!/usr/bin/env python3
"""ISL stranger set, part 2: the in-vocabulary ISLRTC dictionary videos that build_strangers.py (2 Dec, 05:09) ran
before they had finished downloading. Measuring and tuning only, never training data.

Nothing is downloaded: every video is already in ~/sign-data/net-test (videos-invocab/ and videos/). The halves are
the ones fixed in ~/sign-data/access/stranger-split.tsv before any tuning (the same file the first 12 tuning and 8
final ISL clips came from), so nothing is re-drawn. Landmarks are extracted exactly like the first stranger sets: the
installed ~/sign-data/tools/bin/sign-extract, no --face, 4 jobs, into access/strangers/landmarks/ (a clip that
already has an .npy is skipped; extract.csv is appended to).

Writes, under ~/sign-data/access/strangers/:
- isl-tuning-2/, isl-final-2/: symlinks + manifest.csv for the new clips only (isl-tuning/, isl-final/ untouched);
- isl-tuning-merged/, isl-final-merged/: symlinks + manifest.csv for the old and new clips of each half together.

    /usr/bin/python3 Tools/signs/studio/build_isl_strangers_2.py
"""
import csv
import os
import subprocess
from pathlib import Path

HOME = Path.home()
NET = HOME / "sign-data/net-test"
STRANGERS = HOME / "sign-data/access/strangers"
LANDMARKS = STRANGERS / "landmarks"
EXTRACTOR = HOME / "sign-data/tools/bin/sign-extract"
MANIFEST_COLUMNS = ["clip_id", "dataset", "language", "label", "signer", "split", "fps", "width", "height", "frames", "source"]


def video_for(video_id):
    for path in (NET / f"videos-invocab/isl-{video_id}.mp4", NET / f"videos/isl-{video_id}-avc1.mp4", NET / f"videos/isl-{video_id}.mp4"):
        if path.exists():
            codec = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=codec_name", "-of", "csv=p=0", str(path)],
                                   capture_output=True, text=True).stdout.strip()
            if codec == "h264":
                return path
    return None


def read_manifest_ids(folder):
    path = folder / "manifest.csv"
    if not path.exists():
        return set()
    with open(path) as manifest_file:
        return {row["clip_id"] for row in csv.DictReader(manifest_file)}


def write_folder(folder, rows):
    folder.mkdir(parents=True, exist_ok=True)
    for row in rows:
        link = folder / f"{row['clip_id']}.npy"
        if not link.exists():
            os.symlink(LANDMARKS / f"{row['clip_id']}.npy", link)
    with open(folder / "manifest.csv", "w", newline="") as manifest_file:
        writer = csv.DictWriter(manifest_file, fieldnames=MANIFEST_COLUMNS)
        writer.writeheader()
        writer.writerows(rows)


def main():
    with open(HOME / "sign-data/access/stranger-split.tsv") as split_file:
        split = [row for row in csv.DictReader(split_file, delimiter="\t") if row["lang"] == "isl" and row["kind"] == "in_vocab"]
    already_used = read_manifest_ids(STRANGERS / "isl-tuning") | read_manifest_ids(STRANGERS / "isl-final")
    new_rows = [row for row in split if f"isl-{row['id']}" not in already_used]

    todo, missing = [], []
    for row in new_rows:
        clip_id = f"isl-{row['id']}"
        if (LANDMARKS / f"{clip_id}.npy").exists():
            continue
        video = video_for(row["id"])
        if video:
            todo.append(f"{clip_id}\t{video}\n")
        else:
            missing.append(clip_id)
    if todo:
        todo_path = STRANGERS / "todo-isl-2.tsv"
        todo_path.write_text("".join(todo))
        subprocess.run([str(EXTRACTOR), "videos", "--list", str(todo_path), "--out", str(LANDMARKS), "--jobs", "4"],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    with open(LANDMARKS / "extract.csv") as extract_file:
        extract = {row["clip_id"]: row for row in csv.DictReader(extract_file)}

    def manifest_row(row, half):
        clip_id = f"isl-{row['id']}"
        info = extract[clip_id]
        return dict(clip_id=clip_id, dataset="stranger-islrtc", language="isl", label=row["label"], signer="islrtc", split=half,
                    fps=info["fps"], width=info["width"], height=info["height"], frames=info["frames"], source="apple")

    def usable(row):
        clip_id = f"isl-{row['id']}"
        return clip_id in extract and int(extract[clip_id]["frames"]) > 0 and (LANDMARKS / f"{clip_id}.npy").exists()

    failed = [f"isl-{row['id']}" for row in new_rows if not usable(row)]
    for half in ("tuning", "final"):
        new_half = [manifest_row(row, half) for row in new_rows if row["half"] == half and usable(row)]
        write_folder(STRANGERS / f"isl-{half}-2", new_half)
        with open(STRANGERS / f"isl-{half}" / "manifest.csv") as old_file:
            old_half = list(csv.DictReader(old_file))
        write_folder(STRANGERS / f"isl-{half}-merged", old_half + new_half)
        labels = sorted({row["label"] for row in new_half})
        print(f"isl-{half}-2: {len(new_half)} clips, {len(labels)} signs; merged with isl-{half}: {len(old_half) + len(new_half)} clips")
        print(f"  signs: {', '.join(labels)}")
    print(f"no h264 video: {missing or 'none'}; no landmarks after extraction: {failed or 'none'}")


if __name__ == "__main__":
    main()
