#!/usr/bin/env python3
"""Write registration_choice.json: which run of the registration sweep was chosen, why, and where it is.

    registration_record.py --brain MS214 --registration <chosen brainreg output dir> \
        --qc <registration_qc dir> --out registration_choice.json \
        [--published-root <ssh host>:<brain folder>] [--run-name <nextflow run>] ...

The record holds the chosen run (name, its folder in registration/, the best_registration/
copy), the QC verdict and scores (evaluation.json), the scores of every run of the sweep
(scores.csv), the registration settings from brainreg.json (atlas, orientation, voxel sizes,
parameters), and the pipeline version (git commit) and Nextflow run. It is published in
<brain>/best_registration/ and copied into every <brain>/detection/<version>/detection_info.json
by points_to_atlas.py.
"""

from __future__ import annotations

import argparse
import csv
import json
import subprocess
import time
from pathlib import Path


def git_info(repo: Path | None) -> dict:
    if repo is None:
        return {}

    def git(*cmd):
        try:
            out = subprocess.run(["git", "-C", str(repo), *cmd], capture_output=True, text=True, timeout=30)
            return out.stdout.strip() if out.returncode == 0 else None
        except Exception:  # noqa: BLE001 - git may be missing in the container
            return None

    status = git("status", "--porcelain", "--untracked-files=no")
    return {"git_commit": git("rev-parse", "HEAD"), "git_branch": git("rev-parse", "--abbrev-ref", "HEAD"),
            "uncommitted_changes": bool(status) if status is not None else None}


def pipeline_info(args) -> dict:
    return {"name": "mouse_czi_processing", "nextflow_run_name": args.run_name,
            "nextflow_version": args.nextflow_version,
            "project_dir": str(args.pipeline_dir) if args.pipeline_dir else None,
            **git_info(args.pipeline_dir)}


def build(args) -> dict:
    evaluation = json.loads((args.qc / "evaluation.json").read_text())
    with open(args.qc / "scores.csv") as f:
        scores = list(csv.DictReader(f))
    brainreg = json.loads((args.registration / "brainreg.json").read_text())
    name = evaluation["selected_variant"]
    record = {
        "brain": args.brain,
        "selected_variant": name,
        "selected_label": evaluation.get("selected_label"),
        "quality": evaluation.get("quality"),
        "verdict": evaluation.get("verdict"),
        "evaluation": evaluation,
        "all_variants": scores,
        "brainreg_settings": brainreg,
        "pipeline": pipeline_info(args),
        "recorded_at": time.strftime("%Y-%m-%d %H:%M:%S"),
    }
    if args.published_root:
        root = args.published_root.rstrip("/")
        record["published"] = {
            "variant_folder": f"{root}/registration/{name}",
            "best_registration_folder": f"{root}/best_registration",
            "qc_folder": f"{root}/registration/registration_qc",
        }
    return record


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--brain", required=True)
    ap.add_argument("--registration", required=True, type=Path, help="chosen brainreg output folder")
    ap.add_argument("--qc", required=True, type=Path, help="registration_qc folder (evaluation.json, scores.csv)")
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--published-root", default=None, help="brain folder on the NAS, host:/path")
    ap.add_argument("--run-name", default=None)
    ap.add_argument("--nextflow-version", default=None)
    ap.add_argument("--pipeline-dir", type=Path, default=None, help="pipeline checkout, for the git commit")
    args = ap.parse_args()
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(build(args), indent=2))
    print(f"registration record -> {args.out}")


if __name__ == "__main__":
    main()
