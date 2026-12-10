# Configuration

[← README](../README.md)

## How settings are combined

Nextflow reads, in this order (later wins):

1. [`nextflow.config`](../nextflow.config), which includes the parameter files in [`conf/`](../conf)
2. the profiles you pick with `-profile` (comma-separated, e.g. `local,test`)
3. config files passed with `-c` (e.g. your `user.config`, or a site config)
4. `--name value` on the command line

Don't edit the files in `conf/` for your own runs. Put your settings in a `-c` file, so you can still `git pull` updates.

| File | Contents |
|---|---|
| [`conf/params.config`](../conf/params.config) | Input, output, run modes, skip flags, caches |
| [`conf/bigstitcher.config`](../conf/bigstitcher.config) | Stitching and fusion |
| [`conf/registration.config`](../conf/registration.config) | brainreg and the choice of the best run |
| [`conf/detection.config`](../conf/detection.config) | Spotiflow and cellfinder |
| [`conf/base.config`](../conf/base.config) | Error handling, trace, Apptainer |
| [`conf/slurm.config`](../conf/slurm.config) | Slurm resources per process |
| [`conf/epfl.config`](../conf/epfl.config) | EPFL / LSENS site settings |
| [`conf/local.config`](../conf/local.config) | One machine, no scheduler |
| [`conf/test.config`](../conf/test.config) | Demo dataset |
| [`conf/user.config.example`](../conf/user.config.example) | Template for your personal settings |

Nested parameters can be set on the command line with dots, e.g. `--bigstitcher.reorientation.raw_orientation ASR`. Lists (the sweep parameters) must be set in a `-c` file:

```groovy
// my_sweep.config
params.brainreg.bending_energy_weight = [0.8]
params.brainreg.grid_spacing = [-30]
```

## Profiles

| Profile | For | What it sets |
|---|---|---|
| `local` | One Linux machine | Local executor, caches in `./work/`, detection off unless `--detectors spotiflow` (then on this machine's CPU) |
| `test` | The demo dataset | `--input test_data/Small.czi --outdir results`, Spotiflow detection on `ch0`; combine with `local` |
| `slurm` | Any Slurm cluster | Resources per process ([`conf/slurm.config`](../conf/slurm.config)); add your site with `-c` ([Other clusters](other_clusters.md)) |
| `epfl` | LSENS lab on Jed + Kuma | `slurm` + partitions, `/work/<affiliation>` caches and shared storage, `/scratch` work dir, NAS paths ([Running at EPFL](running_on_epfl.md)) |

## Input and output

| Param | Default | Meaning |
|---|---|---|
| `input` | — | Input file(s), comma-separated: `/data/brain.czi` or `user@host:/data/brain.czi`. File names (without extension) must be unique; they become the brain IDs |
| `brain_id` | — | Shorthand for data laid out as `<input_base_path>/<id>/Anatomy/<id>.<input_extension>`, e.g. `MS181,LS010` |
| `input_host` | — | Server holding that tree (`user@host`); empty = `input_base_path` is local |
| `input_base_path` | — | Root of that tree |
| `input_extension` | `czi` | Extension used with `brain_id` |
| `input_format` | `auto` | `auto` (from the extension), `czi` or `bioformats` |
| `prestage_dir` | — | Folder of copies made in advance: `<prestage_dir>/<file name>` is used instead of downloading |
| `outdir` | — | **Required.** Results folder, local or `user@host:/path`. Relative local paths are relative to the launch directory |
| `shared_base` | — | Storage the compute and GPU nodes share. OME-Zarr, registration_qc and detections go to `<shared_base>/<last folder name of outdir>/` |
| `shared_outdir` | — | Or that folder, given directly |
| `report_dir` | `reports` | Run reports, relative to the launch directory |
| `notify_email` | — | End-of-run summary by Slurm job mail |
| `max_concurrent_transfers` | `1` | Server ↔ cluster copies running at once |

**Shared storage.** OME-Zarrs and detections must be on a filesystem that both the cluster and the GPU nodes can read, so they don't go to a remote `--outdir`. If neither `shared_base` nor `shared_outdir` is set:

- with a **local** `--outdir`, `--outdir` itself is used;
- with a **remote** `--outdir`, OME-Zarr, detection and points-to-atlas are skipped (with a warning).

## Software and caches

| Param | Default | Meaning |
|---|---|---|
| `fiji_cache_dir` | `<repo>/work/fiji_mouse_czi_processing` | Fiji install |
| `env_cache_dir` | `<repo>/work/envs` | Python environments (and the detector envs) |
| `atlas_cache_dir` | `<repo>/work/atlas` | BrainGlobe atlases |
| `models_dir` | `<repo>/work/models` | Spotiflow models |
| `python_container` | `python:3.11.13-trixie` | Image every Python step runs in |

Delete a cache folder to reinstall that tool on the next run.

## Stitching and fusion (`params.bigstitcher`)

| Setting | Default | Meaning |
|---|---|---|
| `channel_alignment.pairwise_shifts_downsamples` | 4/4/2 | Downsampling (x/y/z) for the channel shifts |
| `channel_alignment.filter_min_r` | `0.7` | Minimum correlation to keep a channel shift |
| `channel_alignment.filter_max_shift` | `50` | Largest channel shift kept (px); larger ones fall back to stage metadata |
| `tile_alignment.use_channel` | `0` | Channel used to align tiles |
| `tile_alignment.filter_min_r` | `0.7` | Minimum correlation to keep a tile shift |
| `icp_refinement.*` | Simple, 8/8/4, Average Threshold, <5 px | ICP refinement options (as named in BigStitcher's dialog) |
| `reorientation.raw_orientation` | `IPR` | Orientation of the raw data (1st letter = Z, 2nd = Y, 3rd = X) |
| `reorientation.reorient_to_asr` | `false` | Reorient to ASR before fusion |
| `fusion_config.downsample` | `1` | Downsampling applied at fusion |
| `fusion_config.fusion_method` | `SMOOTH AVERAGE` | Fusion method |

## Registration (`params.brainreg`, `params.registration_qc`)

| Setting | Default | Meaning |
|---|---|---|
| `brainreg.atlas` | `perens_lsfm_mouse_20um` | BrainGlobe atlas |
| `brainreg.channel_used_for_registration` | `0` | Channel registered to the atlas; the others are transformed with it |
| `brainreg.bending_energy_weight` | `[0.7, 0.8, 0.9]` | **Sweep** |
| `brainreg.grid_spacing` | `[-20, -30, -40]` | **Sweep** |
| `brainreg.smoothing_sigma_floating` | `['-1']` | **Sweep** |
| other `brainreg.*` | brainreg defaults | Passed to brainreg unchanged |
| `registration_qc.*` | see file | Priors and thresholds of the best-run choice, see [Registration and its QC](registration_qc.md) |

Every combination of the sweep lists is one registration: the defaults give 3 × 3 × 1 = 9 per brain.

## Detection

See [Detection](detection.md#parameters).

## Slurm resources

See [Pipeline steps › Resources](pipeline_steps.md#resources-and-run-times) and [`conf/slurm.config`](../conf/slurm.config). Override them per process in a `-c` file:

```groovy
process {
    withName: 'fuseBigStitcherDataset' { memory = '700 GB'; time = '12h' }
}
```
