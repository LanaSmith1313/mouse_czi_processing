# Detection

[← README](../README.md)

Cells are detected in the fused signal channel (`detection_signal_channel`, default ch1) by one or both detectors:

```bash
--detectors spotiflow              # default
--detectors cellfinder
--detectors spotiflow,cellfinder
```

| Detector | Method | GPU job |
|---|---|---|
| [Spotiflow](https://github.com/weigertlab/spotiflow) | Deep-learning spot detection, with a model trained on our annotated light-sheet data | 2× H100, 32 CPUs, 180 GB, up to 2 days ([`bin/sbatch_spotiflow.batch`](../bin/sbatch_spotiflow.batch)) |
| [cellfinder](https://brainglobe.info/documentation/cellfinder/) | Candidate detection with a ball filter + ResNet classifier, run block by block over the whole brain ([`bin/cellfinder_detect.py`](../bin/cellfinder_detect.py)) | 1× H100, 16 CPUs, 90 GB, 3 days per job, resubmitted from a checkpoint after a time-out ([`bin/sbatch_cellfinder.batch`](../bin/sbatch_cellfinder.batch)) |

## How it runs

1. The fused signal channel is converted to a 6-level OME-Zarr on the shared storage (the background channel too for cellfinder).
2. A small Nextflow task submits the GPU job over SSH to `--kuma_host` and waits for it ([`bin/remote_sbatch.sh`](../bin/remote_sbatch.sh)). That task runs on a compute node, because the wait lasts hours.
3. The job writes `ch1.csv` (z, y, x in full-resolution voxels) and `detection_run.json` to `<shared outdir>/<brain>/detection/<version>/`.
4. After registration, the cells are mapped into atlas space through the chosen registration (points-to-atlas). The results are written next to them and copied to `<outdir>/<brain>/detection/<version>/`.

## On one machine (no GPU cluster)

With `-profile local` (`--detection_runner local`), Spotiflow runs on the machine itself, on the CPU: same model, arguments and outputs as on the cluster, then mapped into the atlas the same way. cellfinder needs the GPU cluster.

```bash
nextflow run main.nf -profile local --input /data/raw/brain1.czi --outdir /data/results --detectors spotiflow
```

- **Model:** downloaded on the first run into `<models_dir>/<spotiflow_model>/` (by default `./work/models/`), see [The Spotiflow model](#the-spotiflow-model).
- **Environment:** installed on the first run, in the Python container (`bin/requirements/spotiflow_cpu_env.txt`, CPU builds of PyTorch). Nothing to set up.
- **Time and memory:** CPU inference is much slower than the cluster's GPUs, and Spotiflow holds the whole channel in memory. For scale: a downsampled brain of 1.7 billion voxels (395 × 2363 × 1818) took about 1.5 h and 35 GB on a 24-core workstation. A full-resolution brain is many times larger. By default it uses every core; to limit it, set `process { withName: 'spotiflowDetectLocal' { cpus = 16 } }` in a config passed with `-c`.
- **Resolution:** the model was trained on full-resolution data (1.6 µm pixels). On downsampled volumes (`fusion_config.downsample` > 1, or a downsampled input) cells are smaller than it expects, and it finds fewer of them.

## Setup

Done once, on the GPU cluster (not needed for `--detection_runner local`). The environments and models must be on storage that the GPU nodes see at the same path as the main cluster (at EPFL: `/work/<group>/`).

**micromamba**, at the path the batch scripts expect (`~/.local/bin/micromamba`, root `~/micromamba`). Otherwise set `MAMBA_EXE` / `MAMBA_ROOT_PREFIX`:

```bash
ssh <user>@<gpu-login>
"${SHELL}" <(curl -L micro.mamba.pm/install.sh)     # accept the defaults
mkdir -p ~/logs                                       # Slurm logs; jobs fail at once without it
```

**Spotiflow**: create the environment (preferably from a GPU node, so the CUDA wheels are picked up). The model is downloaded by the pipeline ([below](#the-spotiflow-model)), or put it in `<models_dir>/<spotiflow_model>/` yourself if the compute nodes have no internet access:

```bash
micromamba create -y -p <env_cache_dir>/spotiflow_12 -f bin/spotiflow_env.yml
```

**cellfinder**:

```bash
micromamba create -y -p <env_cache_dir>/cellfinder -f bin/cellfinder_env.yml
```

The stock classifier weights are downloaded by cellfinder on its first run (into `~/.brainglobe`).

## The Spotiflow model

The model, trained on our annotated light-sheet data, is published as the asset `spotiflow_lsfm_v1.zip` of the GitHub release [`spotiflow_lsfm_v1`](https://github.com/LanaSmith1313/mouse_czi_processing/releases/tag/spotiflow_lsfm_v1). When `<models_dir>/<spotiflow_model>/` does not exist, the pipeline downloads it from `spotiflow_model_url`, checks it against `spotiflow_model_sha256` and unpacks it there, once. A model folder already in place is used as it is.

The download runs on a compute node like the atlas download. If your nodes have no internet access, download and unzip it into `models_dir` yourself:

```bash
wget https://github.com/LanaSmith1313/mouse_czi_processing/releases/download/spotiflow_lsfm_v1/spotiflow_lsfm_v1.zip
unzip spotiflow_lsfm_v1.zip -d <models_dir>
```

**Publishing a new model:** zip its folder (`best.pt`, `config.yaml`, `thresholds.yaml`, `train_config.yaml`), attach the zip to a new release (e.g. tag `spotiflow_lsfm_v2`), and set `spotiflow_model`, `spotiflow_model_url`, `spotiflow_model_sha256` (`sha256sum <zip>`) and a new `spotiflow_version` in `conf/detection.config`. Keep the old release, so earlier runs can be reproduced.

## Parameters

| Param | Default | Meaning |
|---|---|---|
| `detectors` | `spotiflow` | Comma-separated: `spotiflow`, `cellfinder` |
| `detection_signal_channel` | `1` | Channel the cells are detected in |
| `detection_background_channel` | `0` | Background channel (cellfinder) |
| `detection_runner` | `kuma` (`local` with `-profile local`) | Where the detectors run: `kuma` = GPU cluster over SSH, `local` = this machine, CPU, Spotiflow only |
| `kuma_host` | — | GPU cluster login, `user@host` |
| `spotiflow_model` | `spotiflow_scratch_annotated_clean_…` | Model folder under `models_dir` |
| `spotiflow_model_url` | release `spotiflow_lsfm_v1` | Zip of that folder, downloaded when it is missing (`null` = never download) |
| `spotiflow_model_sha256` | checksum of that zip | The download is refused if it differs |
| `spotiflow_version` | `spotiflow_lsfm_v6_scratch_preds` | Output folder name: `<brain>/detection/<spotiflow_version>/` |
| `spotiflow_env` | `<env_cache_dir>/spotiflow_12` | Environment |
| `spotiflow_sbatch` | `bin/sbatch_spotiflow.batch` | GPU batch script |
| `spotiflow_args` | tile 256³, zarr levels 0 / 3 | Extra `spotiflow-predict` arguments |
| `cellfinder.version` | `cellfinder_tuned_stock_v1` | Output folder name |
| `cellfinder.model` | stock ResNet50 | Or a `.keras` / `.h5` classifier |
| `cellfinder.threshold` | `0.24` | p(cell) needed to keep a candidate (cellfinder's own default: 0.5) |
| `cellfinder.detection.*` | soma 8 µm, ball 4 × 5 µm, overlap 0.5, 3 SD | Ball-filter settings |
| `cellfinder.env` | `<env_cache_dir>/cellfinder` | Environment |
| `cellfinder.sbatch` | `bin/sbatch_cellfinder.batch` | GPU batch script |
| `cellfinder.resubmits` | `3` | Resubmissions after a time-out |

**Change the version name whenever you change the model or settings**, so earlier detections are not overwritten and each folder describes one way of detecting.

The cellfinder defaults are the best settings from our detector benchmark: detection tuned on training crops, the stock classifier, and a threshold chosen on validation crops (F1 0.865 on held-out evaluation crops of Cre-reporter data). Retune them for other data.

## Provenance

Every detection folder records how its cells were found:

- `detection_run.json`, written by the detection job: detector, package versions, model and checksums, all parameters, input, GPU job ID (or host and CPUs for a local run) and run time;
- `detection_info.json`, after mapping to the atlas: the above, plus the atlas mapping and the registration used (with its QC verdict).

## Reusing detections

`--skip_detection` (or `--skip_spotiflow` / `--skip_cellfinder`) reuses the detections already in `<shared outdir>/<brain>/detection/<version>/` and only maps them into the atlas. Detections made before November 2026 were stored in `<shared outdir>/detection_results/<version>/<brain>/`, and the pipeline still finds them there.
