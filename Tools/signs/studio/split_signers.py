#!/usr/bin/env python3
"""Holds whole signers of a landmark set out for measuring, with a fixed seed, before anyone tunes or trains on it.

The held-out signers' clips leave the training folder: their .npy files move to
~/sign-data/access/strangers/<set>-tuning/ and <set>-final/ (half of the held-out signers each, also by the seed), each
with its own manifest.csv; landmarks/<set>/manifest.csv keeps only the signers that may be trained on. The choice is
written to landmarks/<set>/signer-split.tsv. Running it again with the split file present changes nothing.

    /usr/bin/python3 split_signers.py --set isl-emergency --held-out 6 --seed 20261203
"""
import argparse, csv, random, shutil
from pathlib import Path

DATA = Path.home() / "sign-data"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--set", required=True)
    parser.add_argument("--held-out", type=int, required=True, help="how many signers to hold out (split between tuning and final)")
    parser.add_argument("--seed", type=int, default=20261203)
    arguments = parser.parse_args()
    folder = DATA / "landmarks" / arguments.set
    split_path = folder / "signer-split.tsv"
    if split_path.exists():
        print(f"{split_path} exists; nothing changed")
        return
    with open(folder / "manifest.csv") as manifest_file:
        reader = csv.DictReader(manifest_file)
        columns, rows = reader.fieldnames, list(reader)
    signers = sorted({row["signer"] for row in rows})
    if any(not signer for signer in signers) or len(signers) < arguments.held_out + 2:
        raise SystemExit(f"{arguments.set}: {len(signers)} signer ids; too few (or blank) to hold out {arguments.held_out}")
    chosen = random.Random(arguments.seed).sample(signers, arguments.held_out)
    halves = {signer: ("tuning" if index % 2 == 0 else "final") for index, signer in enumerate(chosen)}
    split_path.write_text("signer\tuse\n" + "".join(f"{signer}\t{halves.get(signer, 'train')}\n" for signer in signers))
    keep = [row for row in rows if row["signer"] not in halves]
    for half in ("tuning", "final"):
        out = DATA / "access/strangers" / f"{arguments.set}-{half}"
        out.mkdir(parents=True, exist_ok=True)
        moved = []
        for row in rows:
            if halves.get(row["signer"]) == half:
                shutil.move(str(folder / f"{row['clip_id']}.npy"), str(out / f"{row['clip_id']}.npy"))
                moved.append(dict(row, split=half))
        with open(out / "manifest.csv", "w", newline="") as manifest_file:
            writer = csv.DictWriter(manifest_file, fieldnames=columns)
            writer.writeheader()
            writer.writerows(moved)
        print(f"{out.name}: {len(moved)} clips, signers {sorted(s for s, h in halves.items() if h == half)}")
    with open(folder / "manifest.csv", "w", newline="") as manifest_file:
        writer = csv.DictWriter(manifest_file, fieldnames=columns)
        writer.writeheader()
        writer.writerows(keep)
    print(f"{arguments.set}: {len(keep)} clips of {len(signers) - len(halves)} signers left for training")


if __name__ == "__main__":
    main()
