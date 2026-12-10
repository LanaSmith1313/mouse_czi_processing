# Changelog

## 1.0.0 (unreleased)

First release for publication.

### Breaking changes

- **`--outdir` replaces `--user_name`, `--analysis_subfolder` and `output_base_path`.** Give the full results folder, local or remote:
  ```bash
  # before
  --user_name Lana_Smith --analysis_subfolder cohort1
  # now
  --outdir <gaspar>@haas056.rcp.epfl.ch:/mnt/lsens-analysis/Lana_Smith/cohort1
  ```
  Each brain still goes to `<outdir>/<brain_id>/`. The old flags now stop the run with a message.
- **`ssh_host` is now `input_host`.** It is only used to build `--brain_id` paths.
- **`ome_zarr_output_base` is now `shared_base`.** OME-Zarr, registration_qc and detections go to `<shared_base>/<last folder name of outdir>/<brain_id>/`, so `--outdir …/Lana_Smith` still uses `/work/lsens/Lana_Smith/`. `--shared_outdir` sets this folder directly.
- **Profiles:** lab members use `-profile epfl` (Jed + Kuma + LSENS NAS). `-profile slurm` now holds only generic Slurm resources, with no EPFL paths.
- **No personal defaults:** `input_host`, `kuma_host` and `notify_email` are empty by default. Put them in `user.config` (copy `conf/user.config.example`) and pass it with `-c user.config`.

### New

- **Local runs work end to end.** Results are published to a local `--outdir` as well as to a remote one. Local inputs are published too. Remote inputs are staged with every profile, not only `slurm`.
- `--prestage_dir` (set by `-profile epfl`) replaces the hard-coded `/scratch/$USER/czi_prestage`.
- `<outdir>/pipeline_info/<run name>/` holds `params.json` and `software_versions.txt` (pipeline commit, Nextflow, container, Fiji plugin jars, Python packages).
- Python steps run in a pinned image (`python:3.11.13-trixie`, the same Python and Debian as before), set with `--python_container`. Every package of the brainreg, OME-Zarr and registration-QC environments is pinned (`bin/requirements/*.txt`, taken from the environments the pipeline was validated with). Before this, a fresh install could pick up newer packages: a new pandas, for example, broke the atlas download. Existing cached environments are not reinstalled.
- The configuration is split by topic into `conf/`. The documentation is split into `docs/`.

### Fixed

- **Fiji is installed with Java 21.** The `stable` Fiji download bundles Java 8, which the current PTBIOP and BigStitcher plugins no longer run on, so every stitching step of a new installation failed (`UnsupportedClassVersionError`). New installations use the `latest` distribution and its `fiji-linux-x64` launcher. Fiji is started through `bin/run_fiji.sh`, so cached installations with `ImageJ-linux64` keep running as before.
- **Fusion works with current Fiji.** bigdataviewer-biop-tools 0.16.0 needs a class from the AWS SDK v1, which Fiji no longer ships; `setupFiji` adds `aws-java-sdk-core` and `aws-java-sdk-kms`.
- **The atlas is downloaded once.** brainreg and points-to-atlas looked for the atlas in the work directory of the download task, which storeDir had moved, so every run of the sweep downloaded it again into the same folder at once, and some failed. Each task now points brainglobe at the cache where it is.
- **The demo fails loudly.** `-profile test` stops at the first failed step instead of ignoring it and ending with exit status 0, and uses channel 0, the demo's only channel. Other runs end with a warning that names the failed tasks.
- **The demo fits in 32 GB.** `-profile test` gives Fiji 16 GB and runs two registrations at a time. The documentation now states the disk space the demo needs (about 65 GB).
- Registration verdicts and script comments no longer refer to scripts that are not part of this repository.

### Resuming runs started before 1.0.0

The container name is part of each task's cache key. To `-resume` a run started with an older version without redoing its registrations, add `--python_container python:3.11`. Publish steps run once more either way, because their scripts changed. So do the Fiji steps, brainreg and points-to-atlas: the way they start Fiji and find the atlas changed.
