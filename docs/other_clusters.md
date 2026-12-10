# Other clusters

[← README](../README.md)

Nothing in the pipeline depends on EPFL. Site settings go in a config file of your own, passed with `-c`, so the repository stays untouched and `git pull` keeps working.

## A Slurm cluster

```groovy
// conf/mysite.config (any name and location)
params {
    // where results go; remote (user@host:/path) or a path the cluster mounts
    outdir          = '/project/mygroup/results'

    // storage that compute and GPU nodes share: OME-Zarr, registration QC, detections
    shared_base     = '/project/mygroup/shared'

    // caches, shared by the group
    fiji_cache_dir  = '/project/mygroup/cache/fiji_mouse_czi_processing'
    env_cache_dir   = '/project/mygroup/cache/envs'
    atlas_cache_dir = '/project/mygroup/cache/atlas'
    models_dir      = '/project/mygroup/cache/models'

    // optional: --brain_id paths <input_base_path>/<id>/Anatomy/<id>.czi
    // input_base_path = '/project/mygroup/raw'
}

workDir            = '/scratch/me/nf'
apptainer.cacheDir = '/project/mygroup/cache/apptainer'

process {
    queue = 'normal'
    withName: 'alignChannelsWithBigstitcher|alignTilesWithBigstitcher|fuseBigStitcherDataset|convertTiffToOmeZarr|brainregRunRegistration' {
        queue = 'highmem'
    }
}
```

```bash
nextflow run main.nf -resume -profile slurm -c conf/mysite.config --input /project/mygroup/raw/brain1.czi
```

`-profile slurm` holds the resources per process ([`conf/slurm.config`](../conf/slurm.config)). Lower `memory` / `cpus` in `withName` blocks if your nodes are smaller, or raise `bigstitcher.fusion_config.downsample`.

Nextflow itself and the light publish steps run where you launch it (usually the login node), for hours. If your cluster does not allow that, launch Nextflow from a long-running job.

## Another scheduler (PBS, LSF, SGE, …)

Nextflow supports [many executors](https://www.nextflow.io/docs/latest/executor.html). Start from `-profile slurm` and override the executor. `conf/slurm.config` sets `executor = 'slurm'` in several `withName` blocks, so override those too. Leave the publish steps on `local`:

```groovy
process {
    executor = 'pbspro'
    withName: 'stageFilesRSyncSSH|publishFusedChannelsToSource|alignChannelsWithBigstitcher|alignTilesWithBigstitcher|fuseBigStitcherDataset|convertTiffToOmeZarr|icpRefinementWithBigstitcher|selectBestRegistration|transformPointsToAtlas|brainregRunRegistration|spotiflowDetectKuma|cellfinderDetectKuma' {
        executor = 'pbspro'
    }
}
```

## Data on a remote server

Inputs (`user@host:/path/file`) and `--outdir` (`user@host:/path`) can be on any server you reach by **passwordless SSH from both the login and the compute nodes**. Check with `ssh -o BatchMode=yes user@host hostname` from each.

## Compute nodes without internet

These steps download software on their first run:

| Process | Downloads |
|---|---|
| `setupFiji` | Fiji + update sites (needs `wget`, `unzip`) |
| `brainregEnvInstall`, `omeZarrEnvInstall`, `regQcEnvInstall` | Python packages from PyPI |
| `downloadAtlas` | The BrainGlobe atlas |

Run them on the login node:

```groovy
process {
    withName: 'setupFiji|brainregEnvInstall|omeZarrEnvInstall|regQcEnvInstall|downloadAtlas' { executor = 'local' }
}
```

Or copy filled cache folders from a machine that has them. The container image (`params.python_container`) must also be pullable, or already in `apptainer.cacheDir`.

## Detection on another GPU cluster

The detectors submit a Slurm job over SSH ([`bin/remote_sbatch.sh`](../bin/remote_sbatch.sh)). This works if:

1. `--kuma_host` is a login node where `sbatch`, `squeue` and `sacct` work (on a cluster with its own GPU partitions, its own login node), reachable by passwordless SSH;
2. the GPU nodes see the shared storage (`shared_base`), `models_dir` and `env_cache_dir` **at the same paths** as the main cluster.

Then edit the `#SBATCH` lines (partition, QOS, GPUs, memory, time, log folder) in [`bin/sbatch_spotiflow.batch`](../bin/sbatch_spotiflow.batch) and [`bin/sbatch_cellfinder.batch`](../bin/sbatch_cellfinder.batch), or point `--spotiflow_sbatch` / `--cellfinder.sbatch` at your own copies. Set up the environments as in [Detection › Setup](detection.md#setup).

If this is not possible, use `--skip_detection` and run the detector by hand on the OME-Zarr. Put its `ch1.csv` (z,y,x in full-resolution voxels) in `<shared outdir>/<brain>/detection/<version>/`, then run again with `--skip_detection` to map it into the atlas.

## Checklist for a new site

1. `--dry_run` prints the paths you expect.
2. `--check_voxels` stages one file and installs Fiji.
3. A run with `--skip_registration --skip_detection` produces fused TIFFs in `--outdir`.
4. Turn on registration, then OME-Zarr and detection, one at a time.
