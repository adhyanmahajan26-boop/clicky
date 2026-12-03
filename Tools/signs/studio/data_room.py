"""Room left for raw videos under ~/sign-data, on top of sweep_guard's limits.

HELPER-RULES.md keeps ~/sign-data under 40 GB, which can't hold the 12 GB of raw video at a time Addy approved for the
3 Dec downloads, so for those the lead set a ceiling of 56 GB (38 GB at start + 12 GB raw + ~3 GB landmarks + margin).
A batch may be at most the smaller of 12 GB and what is left under the ceiling (less a margin for the landmarks it
writes). Every batch also checks that the installed extractor is still there: if it went missing (another job is
clearing old builds), the job stops instead of rebuilding anything by guesswork.
"""
from __future__ import annotations

import os
from pathlib import Path

SIGN_DATA = Path.home() / "sign-data"
SIGN_DATA_LIMIT_GB = 56.0
MARGIN_GB = 0.6
RAW_CAP_GB = 12.0
EXTRACTOR = SIGN_DATA / "tools/bin/sign-extract"


def folder_gb(folder) -> float:
    """Space the folder takes on disk, as `du` counts it (hard links once, clones and sparse files by their blocks),
    so the ceiling reads the same number a person checking with `du -sh ~/sign-data` sees."""
    import subprocess
    result = subprocess.run(["du", "-sk", str(folder)], capture_output=True, text=True)
    try:
        return int(result.stdout.split()[0]) * 1024 / 1e9
    except (IndexError, ValueError):
        return float("inf")


def batch_cap_gb(sign_data_gb: float, limit_gb: float = SIGN_DATA_LIMIT_GB, raw_cap_gb: float = RAW_CAP_GB,
                 margin_gb: float = MARGIN_GB) -> float:
    """The most raw video one batch may bring in now; 0 or less means no batch may start."""
    return min(raw_cap_gb, limit_gb - sign_data_gb - margin_gb)


def check_extractor() -> None:
    import sweep_guard
    if not (EXTRACTOR.exists() and os.access(EXTRACTOR, os.X_OK)):
        raise sweep_guard.StopJob(f"{EXTRACTOR} is gone; stopping (it is not rebuilt by this job)")
