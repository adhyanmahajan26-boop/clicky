"""A Core ML word model's size and time to score one stretch on the CPU only (96 frames, float16 export as shipped).
usage: python cpu_latency.py <SignWords*.mlpackage> [...]"""
import json
import statistics
import subprocess
import sys
import time
from pathlib import Path

import coremltools
import numpy as np

for package in sys.argv[1:]:
    model = coremltools.models.MLModel(package, compute_units=coremltools.ComputeUnit.CPU_ONLY)
    spec = model.get_spec()
    frame_count = spec.description.input[0].type.multiArrayType.shape[1]
    features = np.random.default_rng(0).normal(size=(1, frame_count, 117)).astype(np.float32)
    mask = np.ones((1, frame_count), dtype=np.float32)
    for _ in range(5):
        model.predict({"features": features, "mask": mask})
    times = []
    for _ in range(50):
        started = time.perf_counter()
        model.predict({"features": features, "mask": mask})
        times.append((time.perf_counter() - started) * 1000)
    size = int(subprocess.run(["du", "-sk", package], capture_output=True, text=True).stdout.split()[0]) / 1024
    print(json.dumps({"model": package, "megabytes": round(size, 1), "cpu_ms_median": round(statistics.median(times), 2),
                      "cpu_ms_p90": round(sorted(times)[44], 2)}))
