# Pipeline steps

[← README](../README.md)

## Overview

| # | Stage | Process(es) | Tool |
|---|---|---|---|
| 1 | **Stage input**: copy a remote file to the work directory (or reuse a copy in `--prestage_dir`). Local files are read in place | `stageFilesRSyncSSH` | rsync |
| 2 | **Create the BigStitcher dataset**: `.czi` with BIOP's reader, other formats with BigStitcher's Bio-Formats loader | `makeCziDatasetForBigstitcher`, `makeBioformatsDatasetForBigstitcher` | Fiji |
| 3 | **Align channels → align tiles → ICP refinement** | `alignChannelsWithBigstitcher`, `alignTilesWithBigstitcher`, `icpRefinementWithBigstitcher` | BigStitcher |
| 4 | *(optional)* **Reorient to ASR** | `reorientToASRWithBigstitcher` | BigStitcher |
| 5 | **Fuse** into one TIFF per channel | `fuseBigStitcherDataset` | BigStitcher |
| 6 | **Publish** the XMLs and fused channels to `--outdir` | `publishInitialXmlToSource`, `publishStitchedXmlToSource`, `publishFusedChannelsToSource` | rsync |
| 7 | **Convert to OME-Zarr** (6-level pyramid) on the shared storage: the signal channel, plus the background channel when cellfinder is used | `convertTiffToOmeZarr`, `publishOmeZarr` | iohub |
| 8 | **Detect cells** on the OME-Zarr(s) on a GPU cluster | `spotiflowDetectKuma`, `cellfinderDetectKuma` | Spotiflow, cellfinder |
| 9 | **Register to a BrainGlobe atlas**: one brainreg run per combination of the sweep parameters | `organizeChannelsForBrainreg`, `brainregRunRegistration` | brainreg (NiftyReg) |
| 10 | **Publish every registration run** | `copyResultsToImageFolder` | rsync |
| 11 | **Pick the best registration**: QC scores, figures, `best_registration/` | `selectBestRegistration`, `recordBestRegistration` | [Registration QC](registration_qc.md) |
| 12 | **Map the detections into the atlas** through the chosen registration, per detector | `transformPointsToAtlas` | brainglobe-utils |

Also run:

- `getOriginalVoxelSizes` / `getVoxelSizes`: read the voxel size of the raw and fused data (used by fusion, brainreg and cellfinder).
- `writePipelineInfo`: records the parameters and software versions of the run in `<outdir>/pipeline_info/`.
- `setupFiji`, `brainregEnvInstall`, `omeZarrEnvInstall`, `regQcEnvInstall`, `downloadAtlas`: install the tools on the first run and cache them (see [Configuration › caches](configuration.md#software-and-caches)).

Brains are processed in parallel and independently. A brain moves to the next stage as soon as its own previous stage is done.

## Stage details

**Input formats.** A `.czi` is opened with BIOP's "Make CZI Dataset for BigStitcher". Other files use BigStitcher's "Automatic Loader (Bioformats based)": series are read as tiles, channels as channels, tile positions come from the metadata, and the raw data is read in place (no resaving). Bio-Formats is slower than the CZI reader on very large files. `--input_format czi|bioformats` overrides the choice made from the extension.

**Alignment.** Channels are aligned first (phase correlation on downsampled data, links below `filter_min_r` or above `filter_max_shift` px are dropped and that channel falls back to the stage metadata), then tiles (on `tile_alignment.use_channel`), then refined with ICP on interest points. Settings: [`conf/bigstitcher.config`](../conf/bigstitcher.config).

**Orientation.** `bigstitcher.reorientation.raw_orientation` (default `IPR`: 1st letter = Z, 2nd = Y, 3rd = X) describes how the brain lies in **your** microscope's raw data. brainreg uses it to orient the brain to the atlas. Set it for your setup ([Your own data](your_own_data.md#2-orientation-how-the-brain-lies-in-the-microscope)).

**Fusion.** `fusion_config.downsample` (default 1, full resolution) and `fusion_method` (`SMOOTH AVERAGE`). The fused voxel size is the raw voxel size × `downsample`. `--check_voxels` prints both before you commit to a run.

**Registration.** See [Registration and its QC](registration_qc.md).

**Detection.** See [Detection](detection.md).

## Skip flags

Every stage runs by default.

| Flag | Skips |
|---|---|
| `--skip_results_transfer` | Publishing the XMLs and fused channel TIFFs (and the detections) |
| `--skip_ome_zarr` | The OME-Zarr conversion. Detection then runs on the zarr(s) already there |
| `--skip_detection` | Running every detector. Points-to-atlas then uses existing detections |
| `--skip_spotiflow` / `--skip_cellfinder` | Running that detector only (its existing detections are still mapped) |
| `--skip_registration` | brainreg and everything after it (stops after fusion) |
| `--skip_registration_transfer` | Publishing the registration runs, registration_qc and best_registration |
| `--skip_registration_selection` | Choosing the best run (and with it `best_registration/` and points-to-atlas) |
| `--skip_points_to_atlas` | Mapping the detections into the atlas |

Examples:

```bash
# Stitch + fuse only
nextflow run main.nf -resume -profile epfl -c user.config --brain_id MS181 \
    --skip_ome_zarr --skip_registration

# Re-run only Spotiflow on an OME-Zarr that already exists
nextflow run main.nf -resume -profile epfl -c user.config --brain_id MS181 \
    --skip_ome_zarr --skip_registration --skip_results_transfer

# Add cellfinder to a processed brain (its ch0.ome.zarr is created the first time)
nextflow run main.nf -resume -profile epfl -c user.config --brain_id MS181 \
    --detectors spotiflow,cellfinder --skip_spotiflow
```

## Other modes

| Flag | Does |
|---|---|
| `--dry_run` | Prints every input and output path, runs nothing |
| `--check_voxels` | Stages the input, prints raw / post-ASR / fused voxel sizes and anisotropy, exits |
| `--ome_zarr_only` | Converts fused ch1 TIFFs already in `<outdir>/<brain>/ch1/` to OME-Zarr (needs `--brain_id`) |

## Resources and run times

Slurm requests (from [`conf/slurm.config`](../conf/slurm.config)) and run times measured on Jed for whole brains (CZI files of several hundred GB, ~40 brains):

| Process | Memory | CPUs | Typical run time |
|---|---|---|---|
| Stage input (download) | 8 GB | 2 | ~1.2 h |
| Align channels | 480 GB | 40 | ~0.6 h |
| Align tiles | 480 GB | 40 | ~0.8 h |
| ICP refinement | 96 GB | 16 | ~1.8 h |
| Fuse | 480 GB | 40 | ~3.2 h |
| Publish fused channels | 8 GB | 2 | ~0.5 h (up to ~1.7 h) |
| OME-Zarr conversion | 480 GB | 40 | ~0.1 h |
| brainreg, per sweep run | 150 GB | 32 | ~0.2 h |
| Select best registration | 54 GB | 8 | minutes |
| Points to atlas | 24 GB | 4 | minutes |
| Spotiflow (GPU job, 2× H100) | 180 GB | 32 | ~4.5–8 h |
| Cellfinder (GPU job, 1× H100) | — | — | up to several 3-day jobs, with checkpoints |

Without queue waits, one brain takes about 8 hours of compute from raw file to best registration. On smaller machines, raise `fusion_config.downsample` or lower the `memory` of the heavy steps (Fiji gets 80 % of the task memory).
