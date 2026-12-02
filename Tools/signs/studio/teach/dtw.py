"""Dynamic time warping between one signer's own clips, with no model: per frame, both hands' shape (joints relative
to the wrist over hand size, features 0-83) and both wrists relative to the shoulders over body size (84-87), the
clip cut to its frames with a hand and resampled to FRAMES frames. Saves, per signer, the DTW distance between
every pair of that signer's clips, which teach.py reads (taught examples only ever come from the same person).

Run from Tools/signs with PYTHONPATH=. :
    python studio/teach/dtw.py ~/sign-data/access/teach popsign ~/sign-data/landmarks/popsign
    python studio/teach/dtw.py ~/sign-data/access/teach include ~/sign-data/landmarks/include
"""
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

from describe import clip_features, dataset_rows

FRAMES = 32
HAND_SHAPE_AND_WRISTS = slice(0, 88)
WRIST_WEIGHT = 2.0  # the 4 wrist numbers against 84 hand numbers: weighted so where the hands are still counts


def resampled_frames(features: np.ndarray, frame_count: int = FRAMES) -> np.ndarray:
    """[T, 117] -> [frame_count, 88] by linear interpolation in time."""
    chosen = features[:, HAND_SHAPE_AND_WRISTS].astype(np.float32).copy()
    chosen[:, 84:88] *= WRIST_WEIGHT
    if len(chosen) == 1:
        return np.repeat(chosen, frame_count, axis=0)
    positions = np.linspace(0, len(chosen) - 1, frame_count)
    below = np.floor(positions).astype(int)
    above = np.minimum(below + 1, len(chosen) - 1)
    fraction = (positions - below)[:, None]
    return chosen[below] * (1 - fraction) + chosen[above] * fraction


def dtw_distances(left: np.ndarray, right: np.ndarray, batch: int = 4096) -> np.ndarray:
    """left [A, L, D], right [B, L, D] -> [A, B] DTW cost (mean frame distance along the best path, steps
    right / down / diagonal)."""
    left_count, right_count = len(left), len(right)
    pairs_left, pairs_right = np.meshgrid(np.arange(left_count), np.arange(right_count), indexing="ij")
    pairs_left, pairs_right = pairs_left.ravel(), pairs_right.ravel()
    out = np.empty(len(pairs_left), np.float32)
    length = left.shape[1]
    for start in range(0, len(pairs_left), batch):
        a = left[pairs_left[start:start + batch]]
        b = right[pairs_right[start:start + batch]]
        squared = (a ** 2).sum(-1)[:, :, None] + (b ** 2).sum(-1)[:, None, :] - 2 * np.einsum("pid,pjd->pij", a, b)
        cost = np.sqrt(np.maximum(squared, 0))  # [P, L, L]
        total = np.full((len(a), length + 1, length + 1), np.inf, np.float32)
        total[:, 0, 0] = 0
        for i in range(1, length + 1):
            for j in range(1, length + 1):
                total[:, i, j] = cost[:, i - 1, j - 1] + np.minimum(
                    np.minimum(total[:, i - 1, j], total[:, i, j - 1]), total[:, i - 1, j - 1])
        out[start:start + batch] = total[:, length, length] / (2 * length)
    return out.reshape(left_count, right_count)


def signer_matrix(job):
    frames = job
    return dtw_distances(frames, frames)


def main():
    folder, kind, data_folder = Path(sys.argv[1]).expanduser(), sys.argv[2], Path(sys.argv[3]).expanduser()
    saved = np.load(folder / f"{kind}.npz")
    rows = {row[4]: row for row in dataset_rows(kind, data_folder)}
    clip_ids, signers = saved["clip_ids"], saved["signers"]
    with ProcessPoolExecutor(max_workers=12) as pool:
        features = list(pool.map(clip_features, [rows[c][:4] for c in clip_ids], chunksize=64))
    frames = np.stack([resampled_frames(item) for item in features])
    names = sorted(set(signers))
    groups = [np.flatnonzero(signers == name) for name in names]
    with ProcessPoolExecutor(max_workers=12) as pool:
        matrices = list(pool.map(signer_matrix, [frames[group] for group in groups]))
    out = {"frames": frames}
    for name, group, matrix in zip(names, groups, matrices):
        out[f"index_{name}"] = group
        out[f"dtw_{name}"] = matrix
    np.savez(folder / f"{kind}-dtw.npz", **out)
    print(kind, frames.shape, len(names), "signers")


if __name__ == "__main__":
    main()
