#!/usr/bin/env python3
"""Record how a set of detections was produced (detection_run.json).

Used two ways:
  * imported by bin/cellfinder_detect.py (package_versions(), model_record(), run_record());
  * as a CLI at the end of bin/sbatch_spotiflow.batch, which cannot write it itself:

    detection_info.py --out <det_dir>/detection_run.json --detector spotiflow \
        --model <model dir> --input <zarr> --packages spotiflow torch numpy \
        --start <unix s> --end <unix s> -- <spotiflow-predict arguments>

The record holds the detector, package versions, the model (path, file sizes, sha256 of the
weights and the content of its small config files), the exact arguments, and the job (host,
GPU, Slurm job id, start/end). bin/points_to_atlas.py merges it into detection_info.json.
Only the standard library is needed (torch is used for the GPU name when importable).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import socket
import sys
import time
from importlib import metadata
from pathlib import Path

SMALL_CONFIG = (".yaml", ".yml", ".json", ".txt")


def package_versions(names):
    versions = {}
    for name in names:
        try:
            versions[name] = metadata.version(name)
        except metadata.PackageNotFoundError:
            versions[name] = None
    versions["python"] = sys.version.split()[0]
    return versions


def gpu_names():
    try:
        import torch

        if torch.cuda.is_available():
            return [torch.cuda.get_device_name(i) for i in range(torch.cuda.device_count())]
    except Exception:  # noqa: BLE001 - informational only
        pass
    return []


def sha256(path: Path, chunk=1 << 24) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(chunk), b""):
            h.update(block)
    return h.hexdigest()


def model_record(path) -> dict:
    """Path, files (size + sha256) and small config files' content of a model file or folder."""
    if path in (None, "", "default"):
        return {"path": None, "note": "package default weights"}
    path = Path(path)
    record = {"path": str(path.resolve()) if path.exists() else str(path), "files": {}, "config": {}}
    if not path.exists():
        record["note"] = "model path not found when recording"
        return record
    files = [path] if path.is_file() else sorted(p for p in path.iterdir() if p.is_file())
    for f in files:
        record["files"][f.name] = {"bytes": f.stat().st_size, "sha256": sha256(f)}
        if f.suffix in SMALL_CONFIG and f.stat().st_size < 65536:
            record["config"][f.name] = f.read_text(errors="replace")
    return record


def run_record(start: float, end: float | None = None) -> dict:
    return {
        "host": socket.gethostname(),
        "gpus": gpu_names(),
        "cpus": len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else os.cpu_count(),
        "slurm_job_id": os.environ.get("SLURM_JOB_ID"),
        "slurm_cluster": os.environ.get("SLURM_CLUSTER_NAME"),
        "start": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(start)),
        "end": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(end)) if end else None,
        "wall_s": round(end - start, 1) if end else None,
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--detector", required=True)
    ap.add_argument("--model", default=None)
    ap.add_argument("--input", action="append", default=[], help="input image(s), repeatable")
    ap.add_argument("--packages", nargs="*", default=[])
    ap.add_argument("--start", type=float, required=True)
    ap.add_argument("--end", type=float, default=None)
    ap.add_argument("--detections", type=Path, default=None, help="output csv, to count rows")
    ap.add_argument("args", nargs=argparse.REMAINDER, help="detector arguments, after --")
    a = ap.parse_args()
    det_args = a.args[1:] if a.args[:1] == ["--"] else a.args

    record = {
        "detector": a.detector,
        "packages": package_versions(a.packages),
        "model": model_record(a.model),
        "inputs": a.input,
        "arguments": det_args,
        "run": run_record(a.start, a.end or time.time()),
    }
    if a.detections and a.detections.exists():
        with open(a.detections) as f:
            record["n_detections"] = max(sum(1 for _ in f) - 1, 0)
    a.out.parent.mkdir(parents=True, exist_ok=True)
    a.out.write_text(json.dumps(record, indent=2))
    print(f"detection record -> {a.out}")


if __name__ == "__main__":
    main()
