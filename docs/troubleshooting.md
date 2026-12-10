# Troubleshooting

[← README](../README.md)

## Failures and resuming

- **One bad brain does not stop the batch.** A failed task is retried once and then ignored, so only that brain's later steps are dropped. The run can therefore end with exit status 0 while results are missing: check the warning at the end of the log and the report below. The demo (`-profile local,test`) stops at the first failure instead.
- **At the end of each run**, `reports/pipeline_failures_<run name>.txt` lists each failed task: *which* (process + brain), *where* (work directory) and *why* (the last lines of its `.command.err`). It is also mailed to `notify_email`.
- **To resume**, run the same command again with `-resume`. Finished steps come from the cache.
- **To inspect a failed task**, `cd` into its work directory and read `.command.sh` (what ran), `.command.err` and `.command.log`.
- **Detection jobs** log on the GPU cluster in `~/logs/<jobid>.out` / `.err`. The job IDs are in the task's `remote_job_ids.txt`.

```bash
nextflow log                       # past runs
nextflow log <run name> -f name,status,workdir
```

## Common problems

| Symptom | Cause / fix |
|---|---|
| `Parameters renamed in version 1.0.0` | `--user_name` and friends were replaced by `--outdir`, see [Updating from a version before 1.0.0](#updating-from-a-version-before-100) |
| `Set --outdir` | Give the results folder (local or `user@host:/path`) |
| `Permission denied (publickey)`, or the run hangs at staging/publishing | Passwordless SSH to the server is not set up ([EPFL setup](running_on_epfl.md#1-passwordless-ssh)). It must work from compute nodes too |
| `Duplicate basenames found in input files` | Two inputs have the same file name. Rename them: names become brain IDs |
| `--brain_id needs --input_base_path` | Use `-profile epfl`, set the paths in your config, or use `--input` |
| OME-Zarr / detection skipped with a warning about shared storage | Remote `--outdir` without `--shared_base` / `--shared_outdir` |
| `Detection runs on a GPU cluster over SSH: set --kuma_host` | Set `kuma_host` in `user.config`, or use `--skip_detection` |
| Detection fails right away with no output | `~/logs` is missing on the GPU cluster, the environment is not where expected, or the model folder name is wrong ([Detection › Setup](detection.md#setup)) |
| `failed to submit … job after retries` | SSH to the GPU cluster is not passwordless, or it rate-limits SSH. Rerun with `-resume` |
| `ERROR: 'unzip' is not installed` | Install `wget` and `unzip`, or run `setupFiji` where they exist |
| `java: command not found` | Load Java (`module load openjdk/21.0.0_35-h27dssk` on Jed) |
| The run dies after a few hours on the login node | It was not started inside `screen`, or the SSH session dropped |
| Fiji steps fail with `UnsupportedClassVersionError` (`class file version 55.0` …) | The cached Fiji was installed with Java 8, which current plugins no longer run on. Delete `work/fiji_mouse_czi_processing` (or your `--fiji_cache_dir`): the next run installs Fiji with Java 21 |
| Fusion fails with `NoClassDefFoundError: com/amazonaws/services/kms/…` | A Fiji installed by hand or before this fix lacks the AWS SDK v1 jars that bigdataviewer-biop-tools 0.16.0 needs. Delete the cached Fiji as above, or add `aws-java-sdk-core` and `aws-java-sdk-kms` (1.12.x) to its `jars/` |
| brainreg fails with `FileNotFoundError: …/brainglobe_cache/atlas.tar.gz` | Runs before this fix downloaded the atlas again, all at once, into the work directory of the download task. Update the pipeline and rerun with `-resume` |
| Fiji runs out of memory | Raise the task `memory` (Fiji gets 80 % of it) or `fusion_config.downsample` |
| Registration verdict `failed` / `catastrophic` on every brain | Usually orientation (`raw_orientation`) or voxel sizes, see [Your own data](your_own_data.md) |
| Every registration re-runs after updating to 1.0.0 | The container name changed; add `--python_container python:3.11` to resume older runs (see [below](#updating-from-a-version-before-100)) |

## Updating from a version before 1.0.0

Parameters that changed (the old ones stop the run with a message):

- **`--outdir` replaces `--user_name`, `--analysis_subfolder` and `output_base_path`.** Give the full results folder, local or remote:
  ```bash
  # before
  --user_name Lana_Smith --analysis_subfolder cohort1
  # now
  --outdir <gaspar>@haas056.rcp.epfl.ch:/mnt/lsens-analysis/Lana_Smith/cohort1
  ```
  Each brain still goes to `<outdir>/<brain_id>/`.
- **`ssh_host` is now `input_host`.** It is only used to build `--brain_id` paths.
- **`ome_zarr_output_base` is now `shared_base`.** OME-Zarr, registration_qc and detections go to `<shared_base>/<last folder name of outdir>/<brain_id>/`, so `--outdir …/Lana_Smith` still uses `/work/lsens/Lana_Smith/`. `--shared_outdir` sets this folder directly.
- **Profiles:** lab members use `-profile epfl` (Jed + Kuma + LSENS NAS). `-profile slurm` now holds only generic Slurm resources, with no EPFL paths.
- **No personal defaults:** `input_host`, `kuma_host` and `notify_email` are empty by default. Put them in `user.config` (copy `conf/user.config.example`) and pass it with `-c user.config`.

Resuming a run started before 1.0.0: the container name is part of each task's cache key, so add `--python_container python:3.11` to `-resume` it without redoing its registrations. Publish steps, the Fiji steps, brainreg and points-to-atlas run once more either way, because their scripts changed.
