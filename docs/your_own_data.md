# Your own data

[← README](../README.md)

This page is for running the pipeline on data that is not on the LSENS NAS: data from another microscope, another lab, or your own disk.

## 1. Check that your data fits

The pipeline expects **one file per brain** that holds every tile and channel, **with the tile positions in its metadata**:

- Zeiss `.czi` (read with BIOP's CZI reader)
- any single file that Bio-Formats opens as several series with stage positions: `.lif`, `.nd2`, `.ims`, `.ome.tiff`, `.vsi`, … (read with BigStitcher's Bio-Formats loader)

Not supported as-is:

- **already-stitched volumes.** Skip stitching and run brainreg / detection on them directly.
- **a folder of separate tile files** (e.g. one TIFF per tile and plane). Build a BigStitcher dataset first (Fiji › BigStitcher › Define dataset), resave it as N5 or OME-Zarr, then stitch it by hand.

Quick check: open the file in Fiji with Bio-Formats (or in BigStitcher with "Automatic Loader"). If the tiles appear in the right places, the pipeline can read it.

File names (without extension) become the brain IDs, so they must be unique within a run. Use letters, digits, `-` and `_`. Avoid names ending in `_C<number>`, `_tile`, `_aligned` or `_asr`: the pipeline uses those suffixes internally.

## 2. Orientation: how the brain lies in the microscope

`bigstitcher.reorientation.raw_orientation` gives the anatomical direction of each image axis of the raw data: **1st letter = Z, 2nd = Y, 3rd = X**, from A/P (anterior/posterior), S/I (superior/inferior), R/L (right/left), in [BrainGlobe's convention](https://brainglobe.info/documentation/setting-up/image-definition.html). The default `IPR` fits how our brains are mounted. Yours may well be different.

To find it, open the raw file (or the fused `ch0` after a `--skip_registration` run), and note where each axis points at its first slice / first column. A wrong orientation gives a failed registration (the QC verdict is `failed` or `catastrophic`, see [Registration and its QC](registration_qc.md)).

Also check `brainreg.channel_used_for_registration` (autofluorescence channel) and `detection_signal_channel`.

## 3. Check voxel sizes before a long run

```bash
nextflow run main.nf -profile local --input /data/raw/brain1.czi --check_voxels
```

This prints the voxel size the pipeline reads from the metadata, the anisotropy and the fused voxel size. If the metadata is wrong, the registration is wrong too, so fix the metadata before going further.

## 4. Get the data to where it is processed

There are three ways, from simplest to most flexible:

| Your data is… | Do this |
|---|---|
| on the machine (or cluster filesystem) that runs the pipeline | `--input /path/brain1.czi`: read in place, nothing is copied |
| on a server you reach by SSH from the cluster | `--input user@server:/path/brain1.czi`: each file is copied to the work directory when its brain starts. Needs passwordless SSH (`ssh -o BatchMode=yes user@server hostname` must work from the login and compute nodes) |
| somewhere the cluster cannot reach (a laptop, a USB disk, another institute) | copy it to cluster storage first (see below), then use a local `--input` |

Copying to the cluster:

```bash
# from your machine, resumable, shows progress
rsync -av --partial --progress /data/raw/brain1.czi <user>@<cluster-login>:/scratch/<user>/raw/

# very large or many files between institutes: use Globus if both sides have an endpoint
```

Check the copy before running: compare sizes (`ls -l`) or checksums (`sha256sum`) on both sides. A truncated file fails late, at fusion.

With `--brain_id`, the pipeline builds paths as `<input_base_path>/<id>/Anatomy/<id>.<input_extension>`. If your data follows another layout, use `--input` with explicit paths.

## 5. Choose where results go

`--outdir` can be local (`/data/results`) or remote (`user@server:/path/results`); each brain gets `<outdir>/<brain>/`.

- With a **local** `--outdir`, everything (including OME-Zarr and detections) goes there.
- With a **remote** `--outdir` on a cluster, also set `--shared_base` or `--shared_outdir` to storage the compute and GPU nodes share, otherwise OME-Zarr and detection are skipped.

## 6. Check the run, then scale up

```bash
# paths only
nextflow run main.nf -profile local --input /data/raw/brain1.czi --outdir /data/results --dry_run

# one brain, stitching and fusion only
nextflow run main.nf -profile local --input /data/raw/brain1.czi --outdir /data/results --skip_registration

# then everything, with -resume so the fused data is reused
nextflow run main.nf -resume -profile local --input /data/raw/brain1.czi --outdir /data/results
```

Look at the fused `ch*/` volume (stitching seams, channel offsets) and at `best_registration/<brain>_registration_best.png` before processing a cohort.

## Settings tuned to our data

Some defaults were tuned on our data (cleared whole mouse brains in Zeiss CZI files, cFos and Cre-reporter signal) and may need changing for yours:

| Setting | Why |
|---|---|
| `bigstitcher.reorientation.raw_orientation` | depends on how the sample is mounted |
| `bigstitcher.*.filter_min_r` | lower for dim or sparse data (the demo uses 0.5) |
| `brainreg.atlas` | e.g. `allen_mouse_25um` instead of the light-sheet Perens atlas |
| `registration_qc.prior_median`, `prior_mad` | the quality levels come from our 21-brain cohort; with another atlas or protocol, recompute them from a few brains you checked by eye |
| `spotiflow_model`, `cellfinder.*` | trained / tuned on our signal; retrain or retune ([Detection](detection.md)) |
