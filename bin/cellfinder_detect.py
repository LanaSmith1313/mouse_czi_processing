#!/usr/bin/env python3
"""Whole-brain cellfinder detection + classification on OME-Zarr, block by block.

    cellfinder_detect.py --signal <brain>/ch1.ome.zarr --background <brain>/ch0.ome.zarr \
        --voxel-sizes Z Y X --out <brain>/detection/<version> [--model default|<file.keras>] ...

Runs cellfinder's own detection (ball filter, cellfinder.core.detect) and classifier (resnet50,
cellfinder.core.classify cube generator + keras model): the same calls as `cellfinder` /
`brainmapper`, without brainmapper's registration (brainreg already ran in the pipeline).

A whole brain does not fit in memory (about 160 GB per channel), so the volume is cut into core
blocks (default 128 x 1024 x 1024 z,y,x). Each block is read from level 0 with a halo of real
data, at least big enough for the classifier cubes, and a cell is kept by the block whose core
contains it, so every cell is reported once. Blocks whose signal is all zero (outside the
stitched volume) are skipped. Progress is checkpointed in <out>/.cellfinder_blocks/: a job that
times out is resubmitted and continues where it stopped.

Writes to --out:
  <signal-name>.csv      kept cells: z,y,x (full-resolution voxels) and p_cell
  detection_run.json     detector, package versions, model, every parameter, counts, jobs, timings
  cellfinder_blocks.csv  per-block timings and counts
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import shutil
import time
from pathlib import Path

os.environ.setdefault("KERAS_BACKEND", "torch")

import numpy as np
import zarr

import detection_info

PACKAGES = ["cellfinder", "brainglobe-utils", "keras", "torch", "numpy", "zarr"]


def open_level0(path: Path):
    """Level-0 array of an OME-Zarr and the index prefix that drops its leading t, c axes."""
    a = zarr.open(str(path / "0"), mode="r")
    if a.ndim == 5:
        if a.shape[:2] != (1, 1):
            raise SystemExit(f"{path}: expected one timepoint and one channel, got shape {a.shape}")
        return a, (0, 0)
    if a.ndim == 3:
        return a, ()
    raise SystemExit(f"{path}: unsupported array shape {a.shape}")


def block_grid(shape, core):
    out = []
    for z in range(0, shape[0], core[0]):
        for y in range(0, shape[1], core[1]):
            for x in range(0, shape[2], core[2]):
                lo = np.array([z, y, x])
                out.append((lo, np.minimum(lo + core, shape)))
    return out


def load_model(path):
    """'default' = cellfinder's stock resnet50_tv weights (as cellfinder does with trained_model=None)."""
    from cellfinder.core.classify.tools import get_model
    from cellfinder.core.tools.prep import prep_model_weights
    from cellfinder.core.train.train_yml import models

    if path in (None, "", "default"):
        weights = prep_model_weights(None, None, "resnet50_tv")
        return get_model(model_weights=weights, network_depth=models["50"], inference=True), str(weights)
    return get_model(existing_model=Path(path), inference=True), str(path)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--signal", required=True, type=Path, help="signal channel OME-Zarr")
    ap.add_argument("--background", required=True, type=Path, help="background channel OME-Zarr")
    ap.add_argument("--voxel-sizes", required=True, type=float, nargs=3, metavar=("Z", "Y", "X"),
                    help="voxel size of level 0 in um, z y x")
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--signal-name", default="ch1", help="output csv name (<name>.csv)")
    ap.add_argument("--model", default="default", help="'default' (stock resnet50_tv) or a .keras/.h5 model")
    ap.add_argument("--threshold", type=float, default=0.5, help="p(cell) needed to keep a candidate")
    # detection (cellfinder.core.detect.detect.main)
    ap.add_argument("--soma-diameter", type=float, default=16)
    ap.add_argument("--ball-xy-size", type=float, default=6)
    ap.add_argument("--ball-z-size", type=float, default=15)
    ap.add_argument("--ball-overlap-fraction", type=float, default=0.6)
    ap.add_argument("--log-sigma-size", type=float, default=0.2)
    ap.add_argument("--n-sds-above-mean-thresh", type=float, default=10)
    ap.add_argument("--soma-spread-factor", type=float, default=1.4)
    ap.add_argument("--max-cluster-size", type=float, default=100000)
    ap.add_argument("--n-free-cpus", type=int, default=2)
    # classification
    ap.add_argument("--batch-size", type=int, default=64)
    ap.add_argument("--network-voxel-sizes", type=float, nargs=3, default=[5, 1, 1])
    ap.add_argument("--cube-width", type=int, default=50)
    ap.add_argument("--cube-height", type=int, default=50)
    ap.add_argument("--cube-depth", type=int, default=20)
    # blocks
    ap.add_argument("--core", type=int, nargs=3, default=[128, 1024, 1024], help="block core z y x")
    ap.add_argument("--halo", type=int, nargs=3, default=[16, 32, 32],
                    help="minimum halo z y x (raised to fit the classifier cubes)")
    ap.add_argument("--max-blocks", type=int, default=0,
                    help="test only: stop after this many non-empty blocks, nearest the centre first")
    args = ap.parse_args()

    t_start = time.time()
    out = args.out
    out_csv = out / f"{args.signal_name}.csv"
    if out_csv.exists() and (out / "detection_run.json").exists():
        print(f"already complete: {out_csv} (move it away to run again)")
        return
    work = out / ".cellfinder_blocks"
    (work / "parts").mkdir(parents=True, exist_ok=True)

    from brainglobe_utils.cells.cells import Cell
    from cellfinder.core.classify.cube_generator import CubeGeneratorFromFile
    from cellfinder.core.detect import detect as cf_detect

    sig_arr, sig_lead = open_level0(args.signal)
    bg_arr, bg_lead = open_level0(args.background)
    shape = np.array(sig_arr.shape[-3:])
    if tuple(bg_arr.shape[-3:]) != tuple(shape):
        raise SystemExit(f"signal {sig_arr.shape} and background {bg_arr.shape} differ in shape")
    voxel = tuple(args.voxel_sizes)

    # the halo must hold half a classifier cube around any core cell (cube size is in network voxels)
    cube_um = np.array([args.cube_depth, args.cube_height, args.cube_width]) * np.array(args.network_voxel_sizes)
    need = np.ceil(cube_um / 2 / np.array(voxel)).astype(int) + 2
    core, halo = np.array(args.core), np.maximum(np.array(args.halo), need)

    detect_params = dict(
        soma_diameter=args.soma_diameter, max_cluster_size=args.max_cluster_size,
        ball_xy_size=args.ball_xy_size, ball_z_size=args.ball_z_size,
        ball_overlap_fraction=args.ball_overlap_fraction, soma_spread_factor=args.soma_spread_factor,
        n_free_cpus=args.n_free_cpus, log_sigma_size=args.log_sigma_size,
        n_sds_above_mean_thresh=args.n_sds_above_mean_thresh,
    )
    classify_params = dict(
        model=args.model, threshold=args.threshold, batch_size=args.batch_size,
        network_voxel_sizes=list(args.network_voxel_sizes), cube_width=args.cube_width,
        cube_height=args.cube_height, cube_depth=args.cube_depth,
    )
    model, weights = load_model(args.model)
    grid = block_grid(shape, core)
    order = list(range(len(grid)))
    if args.max_blocks:
        centre = shape / 2
        order.sort(key=lambda i: np.linalg.norm((grid[i][0] + grid[i][1]) / 2 - centre))
    print(f"cellfinder: shape {shape.tolist()} voxel {voxel} um, {len(grid)} blocks, core {core.tolist()} "
          f"halo {halo.tolist()}, model {weights}, threshold {args.threshold}", flush=True)

    # resume: blocks already in the checkpoint are skipped (only with the same settings)
    config = {"shape": shape.tolist(), "core": core.tolist(), "halo": halo.tolist(),
              "detect": detect_params, "classify": classify_params}
    config_file = work / "config.json"
    if config_file.exists() and json.loads(config_file.read_text()) != config:
        raise SystemExit(f"{work} holds a checkpoint made with other settings; move it away to start over")
    config_file.write_text(json.dumps(config, indent=1))
    blocks_csv = work / "blocks.csv"
    done = {int(r["block"]) for r in csv.DictReader(open(blocks_csv))} if blocks_csv.exists() else set()
    fields = ["block", "z0", "y0", "x0", "z1", "y1", "x1", "skipped", "read_s", "detect_s", "classify_s",
              "n_candidates", "n_cells", "job"]
    new_file = not blocks_csv.exists()
    fh = open(blocks_csv, "a", newline="")
    writer = csv.DictWriter(fh, fieldnames=fields)
    if new_file:
        writer.writeheader()

    job = os.environ.get("SLURM_JOB_ID", "local")
    n_processed = 0
    for step, n in enumerate(order):
        if n in done:
            continue
        if args.max_blocks and n_processed >= args.max_blocks:
            break
        lo, hi = grid[n]
        plo, phi = np.maximum(lo - halo, 0), np.minimum(hi + halo, shape)
        sl = tuple(slice(a, b) for a, b in zip(plo, phi))
        row = {"block": n, **dict(zip(["z0", "y0", "x0"], lo.tolist())), **dict(zip(["z1", "y1", "x1"], hi.tolist())),
               "skipped": 0, "read_s": 0.0, "detect_s": 0.0, "classify_s": 0.0, "n_candidates": 0,
               "n_cells": 0, "job": job}
        t0 = time.perf_counter()
        sig = np.asarray(sig_arr[sig_lead + sl])
        if not sig.any():
            row["skipped"] = 1
            row["read_s"] = time.perf_counter() - t0
        else:
            n_processed += 1
            bg = np.asarray(bg_arr[bg_lead + sl])
            row["read_s"] = time.perf_counter() - t0
            t0 = time.perf_counter()
            cells = cf_detect.main(sig, 0, -1, voxel, **detect_params)
            row["detect_s"] = time.perf_counter() - t0
            # classify only candidates in the core: halo candidates belong to the neighbouring block
            core_lo, core_hi = lo - plo, hi - plo
            cand = []
            for c in cells:
                p = np.array([c.z, c.y, c.x])
                if np.all((p >= core_lo) & (p < core_hi)):
                    cand.append(Cell([c.x, c.y, c.z], Cell.UNKNOWN))
            row["n_candidates"] = len(cand)
            result = np.zeros((0, 4), np.float32)
            t0 = time.perf_counter()
            if cand:
                gen = CubeGeneratorFromFile(
                    cand, sig, bg, voxel, tuple(args.network_voxel_sizes), batch_size=args.batch_size,
                    cube_width=args.cube_width, cube_height=args.cube_height, cube_depth=args.cube_depth)
                if gen.ordered_points:
                    prob = np.asarray(model.predict(gen, verbose=0))[:, 1]
                    pts = np.array([[c.z, c.y, c.x] for c in gen.ordered_points], float) + plo
                    keep = prob >= args.threshold
                    result = np.column_stack([pts[keep], prob[keep]]).astype(np.float32)
            row["classify_s"] = time.perf_counter() - t0
            row["n_cells"] = len(result)
            np.save(work / "parts" / f"{n:05d}.npy", result)
        writer.writerow(row)
        fh.flush()
        print(f"[{step + 1}/{len(grid)}] block {n}{' skipped' if row['skipped'] else ''}: "
              f"{row['n_candidates']} candidates, {row['n_cells']} cells, "
              f"detect {row['detect_s']:.0f}s classify {row['classify_s']:.0f}s", flush=True)
    fh.close()

    rows = list(csv.DictReader(open(blocks_csv)))
    if args.max_blocks:
        print(f"test run: {n_processed} non-empty blocks done; checkpoint in {work}, no csv written")
        return
    if len({int(r["block"]) for r in rows}) < len(grid):
        raise SystemExit("not all blocks are done; run again to continue")
    parts = sorted((work / "parts").glob("*.npy"))
    cells = np.concatenate([np.load(p) for p in parts]) if parts else np.zeros((0, 4), np.float32)
    tmp = out / f".{out_csv.name}.tmp"
    np.savetxt(tmp, cells, delimiter=",", header="z,y,x,p_cell", comments="",
               fmt=["%.2f", "%.2f", "%.2f", "%.4f"])
    tmp.replace(out_csv)
    shutil.copy(blocks_csv, out / "cellfinder_blocks.csv")

    def total(k):
        return float(sum(float(r[k]) for r in rows))

    record = {
        "detector": "cellfinder",
        "packages": detection_info.package_versions(PACKAGES),
        "model": {**detection_info.model_record(None if args.model == "default" else args.model),
                  "weights_used": weights},
        "inputs": {"signal": str(args.signal), "background": str(args.background), "level": 0,
                   "shape_zyx": shape.tolist(), "voxel_sizes_zyx_um": list(voxel)},
        "parameters": {"detection": detect_params, "classification": classify_params,
                       "blocks": {"core_zyx": core.tolist(), "halo_zyx": halo.tolist(), "n_blocks": len(grid)}},
        "counts": {"n_candidates": int(total("n_candidates")), "n_cells": int(len(cells)),
                   "n_blocks_skipped": int(total("skipped"))},
        "timings_s": {k: round(total(k), 1) for k in ("read_s", "detect_s", "classify_s")},
        "slurm_jobs": sorted({r["job"] for r in rows}),
        "run": detection_info.run_record(t_start, time.time()),
        "arguments": {k: (str(v) if isinstance(v, Path) else v) for k, v in vars(args).items()},
        "output": out_csv.name,
    }
    (out / "detection_run.json").write_text(json.dumps(record, indent=2))
    for p in parts:  # the checkpoint parts are no longer needed once the csv is written
        p.unlink()
    print(f"{len(cells)} cells -> {out_csv}", flush=True)


if __name__ == "__main__":
    main()
