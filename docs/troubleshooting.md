# Troubleshooting

[← README](../README.md)

## Failures and resuming

- **One bad brain does not stop the batch.** A failed task is retried once and then ignored, so only that brain's later steps are dropped.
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
| `Parameters renamed in version 1.0.0` | `--user_name` and friends were replaced by `--outdir`, see [CHANGELOG](../CHANGELOG.md) |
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
| Fiji runs out of memory | Raise the task `memory` (Fiji gets 80 % of it) or `fusion_config.downsample` |
| Registration verdict `failed` / `catastrophic` on every brain | Usually orientation (`raw_orientation`) or voxel sizes, see [Your own data](your_own_data.md) |
| Every registration re-runs after updating to 1.0.0 | The container name changed; add `--python_container python:3.11` to resume older runs |
